---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local wowEx = addon.Utils.WoWEx
local eventGate = addon.Core.EventGate
local frames = addon.Core.Frames
local glowStyles = addon.Core.GlowStyles
local pixels = addon.Core.Pixels
local classBuffs = addon.Core.ClassBuffs
local readableAuraIds = addon.Core.ReadableAuraIds
local spellRanks = addon.Core.SpellRanks
local moduleUtil = addon.Utils.ModuleUtil
local moduleName = addon.Utils.ModuleName

-- Marks a party or raid frame whose member is missing a group buff the player's class brings.
-- Each mark is the buff's own icon, drained of colour unless the player asks for full colour.

local FALLBACK_ICON_SIZE = 30
-- Trims the silver frame baked into the spell art, so the icon reaches the mark's own edge.
local ICON_CROP = 0.08
local DEFAULT_SIZE_PERCENT = 35
-- Pixels between two marks drawn side by side.
local MARK_GAP = 2
-- Only the 1.x client needs these. It may not have the restriction event, and registering an unknown
-- event throws, so each is registered on its own where a refusal is survivable.
local CLASSIC_EVENTS = {
	"SPELLS_CHANGED",
	"ADDON_RESTRICTION_STATE_CHANGED",
	"PLAYER_REGEN_DISABLED",
	"PLAYER_REGEN_ENABLED",
}
-- Fire as auras turn secret or readable, and the answers only settle once the event has been handled.
local DEFERRED_EVENTS = {
	ADDON_RESTRICTION_STATE_CHANGED = true,
	PLAYER_REGEN_DISABLED = true,
	PLAYER_REGEN_ENABLED = true,
}
-- Where the mark sits when a profile has never held a placement of its own. Top right is the
-- corner Blizzard leaves free on a compact frame.
local DEFAULT_ANCHOR = "TOPRIGHT"
local DEFAULT_OFFSET_X = -2
local DEFAULT_OFFSET_Y = -2
-- The points the mark may hang off. An imported or hand-edited profile can hold anything, and a
-- point the client does not know throws out of SetPoint and takes the module down with it.
local ANCHOR_POINTS = {
	TOPLEFT = true,
	TOP = true,
	TOPRIGHT = true,
	LEFT = true,
	CENTER = true,
	RIGHT = true,
	BOTTOMLEFT = true,
	BOTTOM = true,
	BOTTOMRIGHT = true,
}

addon.Modules.FrameAuras = addon.Modules.FrameAuras or {}

---@class FrameAurasClassBuff
local M = {}

addon.Modules.FrameAuras.ClassBuff = M

local active = false
local testModeActive = false
-- The buffs the player's class brings, in the order they are drawn. Each entry carries its buff,
-- the aura ids it can land as, and whether those are readable and the player can cast it. All of
-- it is worked out up front, since HasBuff reads it on the UNIT_AURA path.
---@type table[]
local playerBuffs = {}
-- The entries still missing on the frame being drawn, refilled for each frame.
local missingScratch = {}
-- Compact frame -> its holder, which carries one mark per buff. Frames are created once and
-- reused, so there is nothing to clear.
local marks = {}
-- Unit token -> the frames showing it, so UNIT_AURA does not walk forty frames to find one. The
-- main tank and assist frames can show a unit a second time, so this is a set per token.
local framesByUnit = {}
-- What each frame was last pointed at, so it can be taken out of that token's set when it moves.
local unitByFrame = {}
---@type EventGate?
local watcher
local eventsFrame
local hooked = false
-- Whether the 1.x client's extra events are registered on eventsFrame.
local classicEventsOn = false
-- Whether a deferred pass is already queued.
local applyQueued = false
-- Refilled per pass because the frame list is asked for on every refresh.
local frameScratch = {}
-- Last size measured per frame, so a frame the client can't measure right now keeps the size it
-- actually has instead of jumping to the fallback.
local lastIconSize = setmetatable({}, { __mode = "k" })

---@return FrameAurasClassBuffOptions?
local function Options()
	local db = mini:GetSavedVars()

	return db and db.Modules and db.Modules.FrameAuras
		and db.Modules.FrameAuras.ClassBuff or nil
end

---Blizzard's own party and raid member frames, and nothing else. Refilled in place.
---@return table[]
local function BlizzardFrames()
	for index = #frameScratch, 1, -1 do
		frameScratch[index] = nil
	end

	if wowEx:IsDandersEnabled() then
		return frameScratch
	end

	frames:BlizzardFrames(false, frameScratch)
	frames:BlizzardPartyFrames(false, frameScratch)

	-- The stand-ins test mode puts up for a solo player, so the preview has something to mark.
	if testModeActive then
		mini:Append(frames:GetTestFrames(), frameScratch)
	end

	return frameScratch
end

---The unit a frame is showing, or nil when the client will not say.
---@param frame table
---@return string?
local function UnitFor(frame)
	local unit = frame.unit or (frame.GetAttribute and frame:GetAttribute("unit"))

	if unit == nil or mini:IsSecret(unit) or type(unit) ~= "string" then
		return nil
	end

	return unit
end

---Files a frame under the token it is showing now, taking it out of whatever it was under before.
---@param frame table
---@param unit string?
local function Index(frame, unit)
	local previous = unitByFrame[frame]

	if previous == unit then
		return
	end

	if previous and framesByUnit[previous] then
		framesByUnit[previous][frame] = nil
	end

	unitByFrame[frame] = unit

	if not unit then
		return
	end

	framesByUnit[unit] = framesByUnit[unit] or {}
	framesByUnit[unit][frame] = true
end

---A group buff missing out in the world is nobody's problem, so the mark holds until there is
---something to pull.
---@param options FrameAurasClassBuffOptions
---@return boolean
local function InWantedPlace(options)
	if options.InstancesOnly ~= true then
		return true
	end

	-- A house is an instanced map with nothing in it to fight, so it counts as the open world.
	return moduleUtil:InstanceType() ~= "none" and not moduleUtil:IsInHousing()
end

---Whether a unit is a group member worth marking. Pets never get a class buff, and a frame with
---nobody on it has nothing to be missing.
---@param unit string?
---@return boolean
local function IsMarkable(unit)
	if not unit then
		return false
	end

	if not (unit == "player" or unit:match("^party%d+$") or unit:match("^raid%d+$")) then
		return false
	end

	local exists = UnitExists(unit)

	if mini:IsSecret(exists) or exists ~= true then
		return false
	end

	local dead = UnitIsDeadOrGhost and UnitIsDeadOrGhost(unit)

	-- A match keeps this read secret for its whole length. Counting that as up costs nothing, since
	-- a member is only ever down for a moment.
	if mini:IsSecret(dead) then
		return true
	end

	-- Nothing to remind anyone about until they are back up.
	return dead ~= true
end

---Whether the client still answers about one aura id while auras are secret. The 1.x client is
---asked per spell, and an answer it cannot give reads as unreadable. Retail keeps its tested list.
---@param spellId number
---@return boolean
local function AuraIsReadable(spellId)
	if not wowEx:IsClassic() then
		return readableAuraIds[spellId] == true
	end

	local secrecy = C_Secrets and C_Secrets.GetSpellAuraSecrecy

	if not secrecy then
		return false
	end

	local never = Enum and Enum.SecrecyLevel and Enum.SecrecyLevel.NeverSecret or 0

	return secrecy(spellId) == never
end

---Whether every id a buff can land as stays readable while auras are secret.
---@param auras table<number, boolean>
---@return boolean
local function AurasAreReadable(auras)
	for spellId in pairs(auras) do
		if not AuraIsReadable(spellId) then
			return false
		end
	end

	return true
end

---Whether the player can cast a buff, so a priest without Divine Spirit is not nagged for it.
---Only the 1.x client has spells to learn, and a client that cannot say counts as knowing.
---@param auras table<number, boolean>
---@return boolean
local function IsKnown(auras)
	local isKnown = C_SpellBook and C_SpellBook.IsSpellKnown

	if not wowEx:IsClassic() or not isKnown then
		return true
	end

	for spellId in pairs(auras) do
		if isKnown(spellId) then
			return true
		end
	end

	return false
end

---Reads the player's class buffs and what is known of each, ready for the aura path.
local function BuildPlayerBuffs()
	local _, class = UnitClass("player")
	local list = class and classBuffs[class] or nil
	local count = list and #list or 0

	for index = 1, count do
		local buff = list[index]
		local entry = playerBuffs[index] or { Expanded = {} }

		playerBuffs[index] = entry
		entry.Buff = buff
		entry.Auras = spellRanks:ExpandSet(buff.Auras, entry.Expanded)
		entry.Readable = AurasAreReadable(entry.Auras)
		entry.Known = IsKnown(entry.Auras)
	end

	for index = #playerBuffs, count + 1, -1 do
		playerBuffs[index] = nil
	end
end

---A learned spell changes which buffs the player can cast.
local function RefreshKnown()
	for _, entry in ipairs(playerBuffs) do
		entry.Known = IsKnown(entry.Auras)
	end
end

---Whether the unit already has the buff. Three answers, not two. A "no" the client never actually
---gave would put a mark on every frame in the group, so unknown reads the same as having it.
---@param unit string
---@param entry table One of playerBuffs.
---@return boolean? nil when the client will not say
local function HasBuff(unit, entry)
	if not C_UnitAuras or not C_UnitAuras.GetUnitAuraBySpellID then
		return nil
	end

	local secret = C_Secrets and C_Secrets.ShouldAurasBeSecret and C_Secrets.ShouldAurasBeSecret()

	if secret and not entry.Readable then
		return nil
	end

	for spellId in pairs(entry.Auras) do
		if C_UnitAuras.GetUnitAuraBySpellID(unit, spellId) then
			return true
		end
	end

	return false
end

---Builds a frame's holder the first time it needs one. Nothing is built for a frame that has never
---been missing a buff, which in a buffed group is all of them.
---@param frame table
---@return table
local function EnsureHolder(frame)
	local holder = marks[frame]

	if holder then
		return holder
	end

	holder = CreateFrame("Frame", nil, frame)
	holder.Slots = {}
	holder:Hide()

	marks[frame] = holder

	return holder
end

---One buff's mark inside a holder, built the first time that position is drawn.
---@param holder table
---@param index number
---@return table
local function EnsureSlot(holder, index)
	local slot = holder.Slots[index]

	if slot then
		return slot
	end

	slot = CreateFrame("Frame", nil, holder)

	local icon = slot:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints(slot)
	icon:SetTexCoord(ICON_CROP, 1 - ICON_CROP, ICON_CROP, 1 - ICON_CROP)

	slot.Icon = icon
	slot:Hide()

	holder.Slots[index] = slot

	return slot
end

---How far a mark hanging off a given point has to rise to clear the power bar. The client writes
---the height on each compact frame as it lays one out, and only a bottom point sits in that space.
---@param frame table
---@param point string
---@return number
local function PowerBarLift(frame, point)
	if not point:find("BOTTOM") then
		return 0
	end

	return pixels:Number(frame.powerBarUsedHeight) or 0
end

---Draws or hides the mark's glow. The overlay is built the first time it is wanted and re-skinned
---only when the saved style changes.
---@param mark table
---@param options FrameAurasClassBuffOptions
---@param size number
local function ApplyGlow(mark, options, size)
	local wanted = options.Glow == true

	-- The corner mask stacks if it is added twice, so it only moves when the state flips.
	if (mark.CornersRounded or false) ~= wanted then
		mark.CornersRounded = wanted
		mark.IconMask = glowStyles:SetIconCorners(mark, mark.Icon, nil, mark.IconMask, wanted)
	end

	if not wanted then
		if mark.Glow then
			mark.Glow:Hide()
		end

		return
	end

	local db = mini:GetSavedVars()
	local styleName = glowStyles:ResolveName(db and db.GlowType)
	local glow = mark.Glow

	if not glow then
		glow = glowStyles:BuildGlowFrame(mark, nil)
		mark.Glow = glow
	end

	if mark.GlowStyleName ~= styleName then
		mark.GlowStyleName = styleName
		glowStyles:ApplySpec(glow, glowStyles.Specs[styleName])
	end

	local padding = size * glow.PaddingFactor

	glow:ClearAllPoints()
	glow:SetPoint("TOPLEFT", mark, "TOPLEFT", -padding, padding)
	glow:SetPoint("BOTTOMRIGHT", mark, "BOTTOMRIGHT", padding, -padding)
	glow:Show()
end

---Pins a holder to its frame at the user's anchor, wide enough for the marks it carries.
---@param holder table
---@param frame table
---@param count number How many marks are drawn.
local function Place(holder, frame, count)
	local options = Options()

	if not options then
		return
	end

	local size = pixels:ShareOfHeight(frame, options.Size or DEFAULT_SIZE_PERCENT)

	if size then
		lastIconSize[frame] = size
	else
		size = lastIconSize[frame] or FALLBACK_ICON_SIZE
	end

	local anchor = ANCHOR_POINTS[options.Anchor] and options.Anchor or DEFAULT_ANCHOR
	local offset = options.Offset
	local offsetX = tonumber(offset and offset.X) or DEFAULT_OFFSET_X
	local offsetY = tonumber(offset and offset.Y) or DEFAULT_OFFSET_Y

	holder:SetSize(size * count + MARK_GAP * (count - 1), size)
	holder:ClearAllPoints()
	-- The same point on both sides, so a corner holds the marks inside the frame.
	holder:SetPoint(anchor, frame, anchor, offsetX, offsetY + PowerBarLift(frame, anchor))

	for index = 1, count do
		local slot = holder.Slots[index]

		slot:SetSize(size, size)
		slot:ClearAllPoints()
		slot:SetPoint("TOPLEFT", holder, "TOPLEFT", (index - 1) * (size + MARK_GAP), 0)
		ApplyGlow(slot, options, size)
	end
end

---@param frame table
local function ApplyToFrame(frame)
	if not frame or mini:IsSecret(frame) then
		return
	end

	local holder = marks[frame]

	if not active then
		if holder then
			holder:Hide()
		end

		return
	end

	local unit = UnitFor(frame)

	-- Not while previewing. The stand-ins answer party1..3, the same tokens the real frames hold,
	-- so filing them here would leave a later UNIT_AURA for a real member drawing onto a stand-in.
	if not testModeActive then
		Index(frame, unit)
	end

	local count = 0

	-- The preview marks every buff on every frame it walks and must not ask whether the unit has
	-- it, since a stand-in names a unit nobody is on.
	if testModeActive then
		for _, entry in ipairs(playerBuffs) do
			if entry.Known then
				count = count + 1
				missingScratch[count] = entry
			end
		end
	elseif IsMarkable(unit) then
		for _, entry in ipairs(playerBuffs) do
			if entry.Known and HasBuff(unit, entry) == false then
				count = count + 1
				missingScratch[count] = entry
			end
		end
	end

	if count == 0 then
		if holder then
			holder:Hide()
		end

		return
	end

	holder = EnsureHolder(frame)

	local options = Options()
	local grey = not options or options.Desaturate ~= false

	for index = 1, count do
		local slot = EnsureSlot(holder, index)
		local icon = missingScratch[index].Buff.Icon

		slot.Icon:SetDesaturated(grey)

		if slot.IconId ~= icon then
			slot.IconId = icon
			slot.Icon:SetTexture(C_Spell.GetSpellTexture(icon) or "")
		end

		slot:Show()
	end

	for index = count + 1, #holder.Slots do
		holder.Slots[index]:Hide()
	end

	Place(holder, frame, count)
	holder:Show()
end

local function ApplyToAll()
	for _, frame in ipairs(BlizzardFrames()) do
		ApplyToFrame(frame)
	end
end

---@param unit string?
local function ApplyToUnit(unit)
	local set = unit and framesByUnit[unit]

	if not set then
		return
	end

	for frame in pairs(set) do
		ApplyToFrame(frame)
	end
end

---Runs one pass on the next frame, however many events asked for it. The client announces a
---restriction before it enforces it, so a pass inside the handler would still read the old answers.
local function QueueApplyToAll()
	if applyQueued then
		return
	end

	applyQueued = true

	C_Timer.After(0, function()
		applyQueued = false

		if active then
			ApplyToAll()
		end
	end)
end

---@return EventGate
local function Watcher()
	if watcher then
		return watcher
	end

	-- UNIT_AURA is the busiest event the client has, so a player who never turns this on should
	-- not pay for the dispatch.
	eventsFrame = CreateFrame("Frame")
	eventsFrame:SetScript("OnEvent", function(_, event, unit)
		-- The aura event names the unit it is about, so a raid of forty is not re-checked because
		-- one person got a buff.
		if event == "UNIT_AURA" then
			ApplyToUnit(unit)

			return
		end

		if DEFERRED_EVENTS[event] then
			QueueApplyToAll()

			return
		end

		-- A learned or unlearned spell changes which buffs are worth marking.
		if event == "SPELLS_CHANGED" then
			RefreshKnown()
		end

		ApplyToAll()
	end)

	watcher = eventGate:New(eventsFrame, { "UNIT_AURA", "GROUP_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD" })

	return watcher
end

---Registers the 1.x client's extra events while the marks are on, and nothing anywhere else.
---@param wanted boolean
local function SyncClassicEvents(wanted)
	wanted = wanted and wowEx:IsClassic()

	if wanted == classicEventsOn then
		return
	end

	classicEventsOn = wanted

	for _, event in ipairs(CLASSIC_EVENTS) do
		if wanted then
			pcall(eventsFrame.RegisterEvent, eventsFrame, event)
		else
			pcall(eventsFrame.UnregisterEvent, eventsFrame, event)
		end
	end
end

---The frame hooks, which cannot be taken off again, so each gates itself on the mark being on.
local function InstallHooks()
	if hooked then
		return
	end

	hooked = true

	frames:InstallUnitFrameHooks(eventsFrame, {
		OnSetUnit = function(frame)
			if active then
				ApplyToFrame(frame)
			end
		end,
		OnUpdateVisible = function(frame)
			if active then
				ApplyToFrame(frame)
			end
		end,
		OnSorted = function()
			if active then
				ApplyToAll()
			end
		end,
		OnVisibilityChanged = function()
			if active then
				ApplyToAll()
			end
		end,
	})
end

---@param value boolean
function M:SetTestMode(value)
	testModeActive = value

	-- The stand-ins drop out of the frame list the moment this goes off, so the refresh that
	-- follows would never reach the marks drawn on them.
	if not value then
		for _, mark in pairs(marks) do
			mark:Hide()
		end
	end
end

---Re-reads the setting and marks every frame that needs it, or clears the lot when it has been
---switched off.
function M:Refresh()
	local options = Options()

	if not options then
		return
	end

	-- A player opening the preview in the open world asked to see the mark, so where they are
	-- standing is not the question.
	local allowed = moduleUtil:IsModuleEnabled(moduleName.FrameAuras)
	local wanted = options.Enabled == true and (testModeActive or (allowed and InWantedPlace(options)))

	if wanted then
		BuildPlayerBuffs()
	end

	-- A class with no buff of its own has nothing the mark could ever draw, so it never arms the
	-- watcher or the frame hooks. One that has not learned its buff yet still does, to see it arrive.
	active = wanted and #playerBuffs > 0

	-- The watcher owns the event frame the hooks are installed against, so it comes first.
	Watcher():SetActive(active)
	SyncClassicEvents(active)

	if active then
		InstallHooks()
	end

	ApplyToAll()
end

---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local moduleUtil = addon.Utils.ModuleUtil
local moduleName = addon.Utils.ModuleName
local units = addon.Utils.UnitUtil
local eventGate = addon.Core.EventGate
local unitStatePoller = addon.Core.UnitStatePoller
local auraContainerDisplay = addon.Core.AuraContainerDisplay
local auraFilters = addon.Core.AuraFilters
local iconSlotContainer = addon.Core.IconSlotContainer
local enemyDispels = addon.Core.EnemyDispels
local frames = addon.Core.Frames
local growAnchors = addon.Core.GrowAnchors
local pixels = addon.Core.Pixels
local testSpells = addon.Core.TestSpells
local spells = addon.Modules.FrameAuras.Spells

-- Stands in for Blizzard's own aura rows on the target and focus frames. Like Blizzard's, a friend
-- has its buffs nearest the frame and anyone else has its debuffs there.

local DEBUFF_GROUP = "TargetDebuffs"
local OTHER_DEBUFF_GROUP = "TargetOtherDebuffs"
-- Buttons cannot be restyled in combat, so the glow is fixed per group and only the budget moves.
-- Only one side is open at a time, which keeps a buff from drawing twice.
local FRIEND_BUFF_GROUP = "TargetFriendBuffs"
local FRIEND_OTHER_BUFF_GROUP = "TargetFriendOtherBuffs"
local ENEMY_BUFF_GROUP = "TargetEnemyBuffs"
local ENEMY_OTHER_BUFF_GROUP = "TargetEnemyOtherBuffs"
local OTHER_GROUPS = { OTHER_DEBUFF_GROUP, FRIEND_OTHER_BUFF_GROUP, ENEMY_OTHER_BUFF_GROUP }
-- Opposites, so an aura lands in one of a pair as long as the engine can tell who cast it.
local MY_DEBUFF_FILTER = "HARMFUL|PLAYER"
local OTHER_DEBUFF_FILTER = "HARMFUL|!PLAYER"
local MY_BUFF_FILTER = "HELPFUL|PLAYER"
local OTHER_BUFF_FILTER = "HELPFUL|!PLAYER"
local ALL_BUFF_FILTER = "HELPFUL"
local ALL_DEBUFF_FILTER = "HARMFUL"
-- What counts as a buff worth seeing on a target: anything the fight could plausibly turn on. Past
-- this it is a raid buff, a flask, or some other thing that is simply always there.
local SHORT_BUFF_SECONDS = 2 * 60
local ICON_SPACING = 2
local ROW_GAP = 6
-- Rows below the frame wrap downwards, and rows above it wrap upwards.
local ROW_GROW = "RIGHT"
local MIRRORED_ROW_GROW = "RIGHT_UP"
-- Where Blizzard's own rows sit. The frame's art runs wider and lower than the bars drawn on it,
-- so a row is pulled back up over the texture's bottom edge rather than hung below it.
local ROW_X = 5
local ROW_Y = 9
local MIRRORED_ROW_Y = -6
-- The cast bar normally sits where the auras now are, so it follows the lower row instead. It is
-- indented further than the rows are, the way Blizzard draws it.
local CASTBAR_X = 18
local CASTBAR_Y = -5
-- Where the client itself puts the bar below its aura container.
local CASTBAR_STOCK_Y = -10
local MASQUE_GROUP = "Target & Focus"
-- What a profile written before a key existed falls back to.
local DEFAULT_SIZE = 21
local DEFAULT_OTHER_SIZE = 17
local DEFAULT_FONT_SCALE = 1.0
local DEFAULT_PER_ROW = 6
local DEFAULT_MAX_ICONS = 16
local DEFAULT_TOT_ROW_WIDTH = 101
-- A 21 pixel icon leaves a count of eight points at the shared ratio.
local STACK_COEFFICIENT = 0.4
local DEFAULT_PURGE_COLOR = { R = 0.35, G = 0.7, B = 1 }
-- The two frames this stands in for, by the global the client publishes them under.
local HOST_SPECS = {
	{ Global = "TargetFrame", Unit = "target", Event = "PLAYER_TARGET_CHANGED" },
	{ Global = "FocusFrame", Unit = "focus", Event = "PLAYER_FOCUS_CHANGED" },
}

addon.Modules.TargetFocusAuras = addon.Modules.TargetFocusAuras or {}

---@class TargetFocusAurasDisplay
local M = {}

addon.Modules.TargetFocusAuras.Display = M

local active = false
local testModeActive = false
-- Host frame -> its two displays. The frames are Blizzard's own and live for the session, so there
-- is nothing to clear.
local hosts = {}
-- Frame -> its host entry, so discovery can tell a frame it already has from a new one.
local hostsByFrame = {}
---@type EventGate?
local watcher
local eventsFrame
---@type UnitStatePollerSubscriber?
local stateSub
-- Which hosts' own containers have been taken over, by frame. Only one that was suppressed is ever
-- handed back, so a profile that never switched the rows on leaves the client alone.
local suppressed = {}
-- Refilled per pass because Apply runs on every settings change.
local rowScratch = {}
-- Carries both spellings, because the preview row reads .r/.g/.b where the aura style reads [1..3].
local purgeColorScratch = {}
-- The preview's one lit buff, which stands in for one worth purging.
local purgePreviewSpells = {}
-- The dispel types the buttons were last styled with.
local dispelTypes

---@return TargetFocusAurasModuleOptions?
local function Options()
	local db = mini:GetSavedVars()

	return db and db.Modules and db.Modules.TargetFocusAuras or nil
end

---@param enabled table<string, boolean>
---@return boolean
local function EnabledSomewhere(enabled)
	for _, value in pairs(enabled) do
		if value then
			return true
		end
	end

	return false
end

---Adds any host frame that now exists and is not already tracked. Blizzard builds these with the
---world, so a refresh that runs before it has finished sees one of them or neither, and the ones
---it does see keep the displays they were given.
local function DiscoverHosts()
	for _, candidate in ipairs(HOST_SPECS) do
		local frame = _G[candidate.Global]

		if frame and not hostsByFrame[frame] then
			local host = {
				Frame = frame,
				Unit = candidate.Unit,
				Event = candidate.Event,
				Stock = frame.GetAuraContainer and frame:GetAuraContainer(),
			}

			hosts[#hosts + 1] = host
			hostsByFrame[frame] = host
		end
	end
end

---Whether the unit counts as friendly, or nil when the client will not say. An immune friend can
---fail the assist check, while a duel opponent is a friend who can be attacked.
---@param unit string
---@return boolean?
local function IsFriendly(unit)
	local assist = UnitCanAssist("player", unit)

	if not mini:IsSecret(assist) and assist == true then
		return true
	end

	local friend = UnitIsFriend("player", unit)
	local attack = UnitCanAttack("player", unit)
	local friendKnown = not mini:IsSecret(friend)
	local attackKnown = not mini:IsSecret(attack)

	if friendKnown and attackKnown and friend and not attack then
		return true
	end

	if mini:IsSecret(assist) or not friendKnown or not attackKnown then
		return nil
	end

	return false
end

---Whether the unit is the player, with an answer the client keeps secret counting as no.
---@param unit string
---@return boolean
local function IsPlayer(unit)
	local same = UnitIsUnit("player", unit)

	return not mini:IsSecret(same) and same == true
end

---Whether the buffs sit nearest the frame. An empty frame orders its rows as an enemy would.
---@param host table
---@return boolean
local function LeadsWithBuffs(host)
	return units:Exists(host.Unit) and IsFriendly(host.Unit) == true
end

---The filters one host's two rows currently want. Fresh tables every time, because the engine keeps
---whatever reference it is handed and these change with the target.
---
---"My buffs" only bites on a friendly unit and "my debuffs" only on any other, so an enemy
---still shows the buffs worth purging and a friend still shows every debuff on them.
---@param host table
---@return table? buffs, table? debuffs
local function Candidates(host)
	local options = Options()

	if not options then
		return nil, nil
	end

	local friendly = IsFriendly(host.Unit)
	local mapAllowed = auraFilters:CanFilterBySpellId(host.Unit, true)
	local buffs, debuffs

	-- Kept so a flags change can tell whether the unit actually moved sides.
	host.Friendly = friendly
	host.MapAllowed = mapAllowed
	host.IsPlayer = IsPlayer(host.Unit)
	host.Visible = units:IsVisible(host.Unit)

	-- The engine honours a spell-id map for a helpful aura on an assistable unit and rejects every
	-- buff elsewhere, so an enemy target keeps its whole buff row.
	if options.Filtered and mapAllowed then
		buffs = { includeSpellIDs = spells:BuildSpellMap() }
	end

	if options.ShortBuffsOnly then
		-- A bound on an aura's total duration, not what is left of it. Any value at all also drops
		-- auras with no duration, which is what makes it reach a permanent raid buff.
		buffs = buffs or {}
		buffs.maxDuration = SHORT_BUFF_SECONDS
	end

	if options.MyBuffs and friendly == true then
		buffs = buffs or {}
		buffs.isFromPlayerOrPlayerPet = true
	end

	if options.MyDebuffs and friendly == false then
		debuffs = { isFromPlayerOrPlayerPet = true }
	end

	return buffs, debuffs
end

---The part of the frame the auras should line up with. A unit frame's own bounds run wider than
---what it draws, so anchoring to the frame puts a row out past the art's left edge.
---@param frame table
---@return table
local function ArtOf(frame)
	local container = frame.TargetFrameContainer

	return container and container.FrameTexture or frame
end

---No setting turns Blizzard's own auras off. Its container stays live but invisible, because the
---client decides from its row count whether the cast bar moves below the auras.
---@param host table
local function SuppressBlizzardAuras(host)
	local container = host.Stock

	if not container then
		return
	end

	if active then
		suppressed[host.Frame] = true
		container:SetAlpha(0)
	elseif suppressed[host.Frame] then
		suppressed[host.Frame] = nil
		container:SetAlpha(1)
	end
end

---What the rows multiply their text size by.
---@return number
local function FontScale()
	local options = Options()

	return tonumber(options and options.FontScale) or DEFAULT_FONT_SCALE
end

---@return boolean
local function HidesBuffNumbers()
	local options = Options()
	local buffs = options and options.Buffs

	return buffs ~= nil and buffs.EnableNumbers == false
end

---@param options TargetFocusAurasModuleOptions
---@return number mine, number others
local function IconSizes(options)
	return options.Size or DEFAULT_SIZE, options.OtherSize or DEFAULT_OTHER_SIZE
end

---Icons per line, narrowed while the target of target frame takes the space beside the rows.
---@param frame table
---@param options table
---@return number
local function PerLine(frame, options)
	local perRow = options.PerRow or DEFAULT_PER_ROW
	local shown = frame.IsTargetOfTargetShown and frame:IsTargetOfTargetShown()

	if mini:IsSecret(shown) or shown ~= true then
		return perRow
	end

	local width = frame.TOT_AURA_ROW_WIDTH

	if mini:IsSecret(width) or not width then
		width = DEFAULT_TOT_ROW_WIDTH
	end

	-- A line can be all one size, so the larger one decides what is sure to fit.
	local widest = math.max(IconSizes(options))
	local fits = math.floor((width + ICON_SPACING) / (widest + ICON_SPACING))

	return math.max(1, math.min(perRow, fits))
end

---Where the rows go. Buffs on top puts them above the frame, clear of the threat number.
---@param frame table
---@return boolean mirrored, number offsetY
local function RowPlacement(frame)
	local onTop = frame.buffsOnTop

	if mini:IsSecret(onTop) or onTop ~= true then
		return false, ROW_Y
	end

	local offsetY = MIRRORED_ROW_Y
	local threat = frame.threatNumericIndicator
	local shown = threat and threat:IsShown()

	if not mini:IsSecret(shown) and shown then
		local height = threat:GetHeight()

		if not mini:IsSecret(height) then
			offsetY = offsetY + height
		end
	end

	return true, offsetY
end

---The colour the purge highlight is tinted with, or nil for the game's own gold.
---@return table?
local function PurgeTint()
	local options = Options()

	return options and options.PurgeCustomColor == true and purgeColorScratch or nil
end

---@param forBuffs boolean?
---@return AuraDisplayStyle
local function BuildStyle(forBuffs)
	local style = auraContainerDisplay:BuildStandardStyle(nil, FontScale())

	style.Stacks = true
	style.StackCoefficient = STACK_COEFFICIENT
	style.ReverseCooldown = true

	-- Debuffs always show their time, so only the buff row has a switch for it.
	if forBuffs then
		dispelTypes = enemyDispels:Get()
		style.HideNumbers = HidesBuffNumbers()
		style.GlowDispelTypes = dispelTypes
		style.PurgeArt = true
		style.StealableColor = PurgeTint()
	else
		-- The client rings every debuff on these frames, a typeless one in red.
		style.ColorByDispelType = true
		style.BorderWithoutDispelType = true
	end

	return style
end

---@param host table
local function Build(host)
	local options = Options()

	if not options then
		return
	end

	local size, otherSize = IconSizes(options)
	local otherScale = otherSize / size
	local perRow = options.PerRow or DEFAULT_PER_ROW
	local maxIcons = options.MaxIcons or DEFAULT_MAX_ICONS
	local purgeGlow = options.PurgeGlow == true
	local buffFilters, debuffFilters = Candidates(host)

	host.MyDebuffFilter = MY_DEBUFF_FILTER
	host.Debuffs = auraContainerDisplay:New(host.Frame, host.Unit, {
		{
			Key = DEBUFF_GROUP,
			FilterString = MY_DEBUFF_FILTER,
			MaxIcons = maxIcons,
			CandidateFilters = debuffFilters,
		},
		{
			Key = OTHER_DEBUFF_GROUP,
			FilterString = OTHER_DEBUFF_FILTER,
			MaxIcons = maxIcons,
			CandidateFilters = debuffFilters,
			SizeScale = otherScale,
		},
	}, size, ICON_SPACING, MASQUE_GROUP, {
		Style = BuildStyle(),
		StockIcons = true,
		MasqueGroup = MASQUE_GROUP,
		PerLine = perRow,
	})

	host.MyBuffFilter = MY_BUFF_FILTER
	host.Buffs = auraContainerDisplay:New(host.Frame, host.Unit, {
		{
			Key = FRIEND_BUFF_GROUP,
			FilterString = MY_BUFF_FILTER,
			MaxIcons = maxIcons,
			CandidateFilters = buffFilters,
			Glow = false,
		},
		{
			Key = FRIEND_OTHER_BUFF_GROUP,
			FilterString = OTHER_BUFF_FILTER,
			MaxIcons = maxIcons,
			CandidateFilters = buffFilters,
			Glow = false,
			SizeScale = otherScale,
		},
		{
			Key = ENEMY_BUFF_GROUP,
			FilterString = MY_BUFF_FILTER,
			MaxIcons = maxIcons,
			CandidateFilters = buffFilters,
			Glow = purgeGlow,
		},
		{
			Key = ENEMY_OTHER_BUFF_GROUP,
			FilterString = OTHER_BUFF_FILTER,
			MaxIcons = maxIcons,
			CandidateFilters = buffFilters,
			Glow = purgeGlow,
			SizeScale = otherScale,
		},
	}, size, ICON_SPACING, MASQUE_GROUP, {
		Style = BuildStyle(true),
		StockIcons = true,
		MasqueGroup = MASQUE_GROUP,
		PerLine = perRow,
	})
end

---Whether a frame may be anchored to a display's container at all. Declaring an aura group marks
---the container as running layout the client will not let untrusted code follow, and a frame
---outside that world anchored to one simply stops being positioned.
---@param frame table
---@param container table
---@return boolean
local function CanAnchorTo(frame, container)
	local aspect = Enum.ForbiddenAspect and Enum.ForbiddenAspect.UntrustedLayoutScriptExecution

	if not aspect or not container.HasAnyForbiddenAspects then
		return true
	end

	if not container:HasAnyForbiddenAspects(aspect) then
		return true
	end

	return frame.HasAnyForbiddenAspects ~= nil and frame:HasAnyForbiddenAspects(aspect) == true
end

---@param frame table
---@return boolean
local function HasTargetOfTarget(frame)
	local has = frame.haveToT

	return not mini:IsSecret(has) and has == true
end

---The client refuses secret values from an addon, and only after the old anchor is gone.
---@param points table[]
---@return boolean
local function AreReadablePoints(points)
	for _, point in ipairs(points) do
		if mini:IsSecret(point.Point) or mini:IsSecret(point.RelativeTo) or mini:IsSecret(point.RelativePoint)
			or mini:IsSecret(point.X) or mini:IsSecret(point.Y) then
			return false
		end
	end

	return true
end

---Hangs the bar where the client does when its own aura rows are out of the way.
---@param bar table
---@param frame table
local function AnchorByFrame(bar, frame)
	local small = frame.smallSize
	local y = small and 3 or 5

	if HasTargetOfTarget(frame) then
		y = small and -48 or -46
	end

	bar:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", small and 38 or 43, y)
end

---Hands the cast bar back where Blizzard last had it, if the rows moved it.
---@param host table
local function RestoreCastBar(host)
	local bar = host.Frame.spellbar
	local saved = host.BarPoints

	-- Clearing the bar's points and putting none back would leave it anchored nowhere at all.
	if not bar or not host.BarMoved or not saved or #saved < 1 then
		return
	end

	local readable = AreReadablePoints(saved)

	host.BarMoved = false
	host.Anchoring = true
	bar:ClearAllPoints()

	if readable then
		for _, point in ipairs(saved) do
			bar:SetPoint(point.Point, point.RelativeTo, point.RelativePoint, point.X, point.Y)
		end
	elseif host.Stock then
		bar:SetPoint("TOPLEFT", host.Stock, "BOTTOMLEFT", CASTBAR_X, CASTBAR_STOCK_Y)
	else
		AnchorByFrame(bar, host.Frame)
	end

	host.Anchoring = false
end

---Whether the rows should take the cast bar from where it was last put.
---@param host table
---@return boolean
local function WantsCastBar(host)
	-- The client never grants a bar the layout aspect with buffs on top.
	if RowPlacement(host.Frame) then
		return false
	end

	local point = host.BarPoints and host.BarPoints[1]
	local anchor = point and point.RelativeTo

	if mini:IsSecret(anchor) then
		anchor = nil
	end

	-- The client's spot by the frame already clears target of target.
	if not testModeActive and HasTargetOfTarget(host.Frame) then
		return anchor ~= nil and anchor == host.Stock
	end

	-- Any other anchor means another addon placed the bar.
	return anchor == nil or anchor == host.Stock or anchor == host.Frame
end

---Puts the cast bar under our aura rows, or hands it back.
---@param host table
local function AnchorCastBar(host)
	local bar = host.Frame.spellbar

	if not bar or host.Anchoring or not active then
		return
	end

	-- During a preview the live row is hidden and its height is whatever it was drawing before, so
	-- following it would leave the bar over the preview.
	local row = host.BuffsFirst and host.Debuffs or host.Buffs

	if testModeActive and host.TestDebuffs then
		row = host.BuffsFirst and host.TestDebuffs or host.TestBuffs
	end

	local trailing = row and row.Frame

	if not trailing or not WantsCastBar(host) or not CanAnchorTo(bar, trailing) then
		RestoreCastBar(host)
		return
	end

	-- The hook below fires on the calls made here too, so the flag is what stops it recurring.
	host.Anchoring = true

	bar:ClearAllPoints()
	bar:SetPoint("TOPLEFT", trailing, "BOTTOMLEFT", CASTBAR_X, CASTBAR_Y)

	host.Anchoring = false
	host.BarMoved = true
end

---Reads where Blizzard has the cast bar before anything of this module's has touched it.
---@param host table
---@param bar table
local function RememberCastBar(host, bar)
	local points = {}

	for index = 1, bar:GetNumPoints() do
		local point, relativeTo, relativePoint, x, y = bar:GetPoint(index)

		points[index] = {
			Point = point, RelativeTo = relativeTo, RelativePoint = relativePoint, X = x, Y = y,
		}
	end

	host.BarPoints = points
end

---Takes over the cast bar's anchoring for one host, once its bar exists. Blizzard builds the bar
---with the frame, but a client that has not yet would leave a hook that never installs, so this is
---asked on every pass rather than once at init.
---@param host table
local function HookCastBar(host)
	local bar = host.Frame.spellbar

	if host.BarHooked or not bar or type(bar.SetPoint) ~= "function" then
		return
	end

	host.BarHooked = true

	RememberCastBar(host, bar)

	-- Blizzard re-anchors the bar whenever it puts one up, so this has to be taken back every time.
	hooksecurefunc(bar, "SetPoint", function(_, point, relativeTo, relativePoint, x, y)
		if host.Anchoring then
			return
		end

		host.BarPoints = { {
			Point = point, RelativeTo = relativeTo, RelativePoint = relativePoint, X = x, Y = y,
		} }
		host.BarMoved = false
		AnchorCastBar(host)
	end)
end

---Pins the leading row to the frame's art and the other one beyond it.
---@param host table
---@param buffs table
---@param debuffs table
local function PinRows(host, buffs, debuffs)
	local frame = host.Frame
	local mirrored, offsetY = RowPlacement(frame)
	local pin = growAnchors:GetFlowPin(mirrored and MIRRORED_ROW_GROW or ROW_GROW)
	local edge = mirrored and "TOPLEFT" or "BOTTOMLEFT"
	local leading = host.BuffsFirst and buffs or debuffs
	local trailing = host.BuffsFirst and debuffs or buffs

	-- Both let go first, because the rows may be swapping and the client refuses an anchor cycle.
	leading:ClearAllPoints()
	trailing:ClearAllPoints()

	leading:SetPoint(pin, ArtOf(frame), edge, ROW_X, offsetY)
	-- An empty row still leaves its gap, because its height is secret.
	trailing:SetPoint(pin, leading, edge, 0, mirrored and ROW_GAP or -ROW_GAP)
end

---Swaps the rows over when the unit now wants the other one nearest the frame.
---@param host table
local function Reorder(host)
	local buffsFirst = LeadsWithBuffs(host)

	if host.BuffsFirst == buffsFirst then
		return
	end

	host.BuffsFirst = buffsFirst
	PinRows(host, host.Buffs.Frame, host.Debuffs.Frame)

	if host.TestDebuffs then
		PinRows(host, host.TestBuffs.Frame, host.TestDebuffs.Frame)
	end

	AnchorCastBar(host)
end

---Whether a row's candidate filters already leave it nothing but the player's own auras.
---@param filters table?
---@return boolean
local function OnlyMine(filters)
	return filters ~= nil and filters.isFromPlayerOrPlayerPet == true
end

---Moves the rows' order, filters, and open groups onto whoever is on the frame now.
---@param host table
---@param urgent boolean? Settle in combat, for a change of unit or side.
local function Refilter(host, urgent)
	if not host.Debuffs then
		return
	end

	Reorder(host)

	local buffFilters, debuffFilters = Candidates(host)

	local options = Options()
	local maxIcons = options and options.MaxIcons or DEFAULT_MAX_ICONS
	-- An unreadable side counts as an enemy.
	local friendly = host.Friendly == true
	local onlyMyBuffs, onlyMyDebuffs = OnlyMine(buffFilters), OnlyMine(debuffFilters)
	-- The engine cannot tell who cast an aura on a unit out of sight, so both halves would draw it.
	local unsplit = not host.Visible
	-- Two sizes in your own buff row look wrong, so there one group takes every buff.
	local allBuffs = (unsplit or host.IsPlayer) and not onlyMyBuffs
	local allDebuffs = unsplit and not onlyMyDebuffs
	local myBuffFilter = allBuffs and ALL_BUFF_FILTER or MY_BUFF_FILTER
	local myDebuffFilter = allDebuffs and ALL_DEBUFF_FILTER or MY_DEBUFF_FILTER
	local otherBuffs = (allBuffs or onlyMyBuffs) and 0 or maxIcons
	local otherDebuffs = (allDebuffs or onlyMyDebuffs) and 0 or maxIcons

	if host.MyBuffFilter ~= myBuffFilter then
		host.MyBuffFilter = myBuffFilter
		host.Buffs:SetFilterString(FRIEND_BUFF_GROUP, myBuffFilter)
		host.Buffs:SetFilterString(ENEMY_BUFF_GROUP, myBuffFilter)
	end

	if host.MyDebuffFilter ~= myDebuffFilter then
		host.MyDebuffFilter = myDebuffFilter
		host.Debuffs:SetFilterString(DEBUFF_GROUP, myDebuffFilter)
	end

	host.Buffs:SetMaxIcons(FRIEND_BUFF_GROUP, friendly and maxIcons or 0, urgent)
	host.Buffs:SetMaxIcons(FRIEND_OTHER_BUFF_GROUP, friendly and otherBuffs or 0, urgent)
	host.Buffs:SetMaxIcons(ENEMY_BUFF_GROUP, friendly and 0 or maxIcons, urgent)
	host.Buffs:SetMaxIcons(ENEMY_OTHER_BUFF_GROUP, friendly and 0 or otherBuffs, urgent)
	host.Debuffs:SetMaxIcons(DEBUFF_GROUP, maxIcons, urgent)
	host.Debuffs:SetMaxIcons(OTHER_DEBUFF_GROUP, otherDebuffs, urgent)

	host.Buffs:SetCandidateFilters(FRIEND_BUFF_GROUP, buffFilters)
	host.Buffs:SetCandidateFilters(FRIEND_OTHER_BUFF_GROUP, buffFilters)
	host.Buffs:SetCandidateFilters(ENEMY_BUFF_GROUP, buffFilters)
	host.Buffs:SetCandidateFilters(ENEMY_OTHER_BUFF_GROUP, buffFilters)
	host.Debuffs:SetCandidateFilters(DEBUFF_GROUP, debuffFilters)
	host.Debuffs:SetCandidateFilters(OTHER_DEBUFF_GROUP, debuffFilters)
end

---@param host table
local function AnchorRows(host)
	local frame = host.Frame
	local debuffs = host.Debuffs.Frame
	local buffs = host.Buffs.Frame

	for _, containerFrame in ipairs({ debuffs, buffs }) do
		-- Scales with the frame rather than the screen, like the group rows. It also puts these
		-- rows in the same coordinate space as the cast bar that anchors below them.
		containerFrame:SetIgnoreParentScale(false)
		containerFrame:SetFrameStrata(frames:GetNextStrata(frame:GetFrameStrata()))

		local hostLevel = pixels:Number(frame:GetFrameLevel())

		if hostLevel then
			containerFrame:SetFrameLevel(hostLevel + 1)
		end
	end

	PinRows(host, buffs, debuffs)
end

---@param container IconSlotContainer?
local function ClearTestRow(container)
	if not container then
		return
	end

	container:ResetAllSlots()
	container.Frame:Hide()
end

---Splits a preview row between the two sizes. A container can only lead with the larger icons, so
---those come first even when they stand for other people's.
---@param container IconSlotContainer
---@param options TargetFocusAurasModuleOptions
---@param maxIcons number
local function SizeTestRow(container, options, maxIcons)
	local size, otherSize = IconSizes(options)
	local mine = math.ceil(maxIcons / 2)
	local leading = size >= otherSize and mine or maxIcons - mine

	-- A budget of one leaves other people's auras nothing to lead with.
	if leading == 0 then
		otherSize = size
	end

	container:SetIconSize(math.min(size, otherSize))
	container:SetLeadScale(math.max(size, otherSize) / math.min(size, otherSize), leading)
end

---@param container IconSlotContainer
---@param options TargetFocusAurasModuleOptions
---@param perRow number
---@param forBuffs boolean?
local function FillTestRow(container, options, perRow, forBuffs)
	local fontScale = FontScale()
	local hideNumbers = forBuffs and HidesBuffNumbers()
	-- The whole budget, since the live row wraps onto a second line rather than dropping what
	-- will not fit on the first.
	local maxIcons = math.max(1, options.MaxIcons or DEFAULT_MAX_ICONS)

	SizeTestRow(container, options, maxIcons)
	container:SetCount(maxIcons)
	-- The grid sizes the row to its full column width, so a budget that never reaches one line
	-- would leave the frame wider than the icons in it.
	container:SetColumns(math.min(perRow, maxIcons), growAnchors:FillsLeftward(ROW_GROW))

	local previewSpells = forBuffs and testSpells.FrameAuras.Buffs or testSpells.FrameAuras.Debuffs
	local nextSlot = testSpells:FillContainer(container, previewSpells, 1, {
		ReverseCooldown = true,
		HideNumbers = hideNumbers,
		Glow = false,
		ColorByDispelType = not forBuffs,
		DispelColors = testSpells.FrameAuras.DispelColors,
		Border = not forBuffs,
		FontScale = fontScale,
		Stagger = true,
		Count = maxIcons,
		Repeat = true,
	})

	-- Second in the row, so the preview does not suggest that purgeable buffs come first.
	if forBuffs and options.PurgeGlow == true then
		purgePreviewSpells[1] = testSpells.FrameAuras.Purgeable

		testSpells:FillContainer(container, purgePreviewSpells, math.min(2, maxIcons), {
			ReverseCooldown = true,
			HideNumbers = hideNumbers,
			Glow = true,
			PurgeArt = true,
			Color = PurgeTint(),
			FontScale = fontScale,
		})
	end

	for spare = nextSlot, container.Count do
		container:SetSlotUnused(spare)
	end
end

---Puts one preview row in the host's own coordinate space and over its art, the way the live rows
---sit.
---@param containerFrame table
---@param frame table
local function ParentTestRow(containerFrame, frame)
	containerFrame:SetIgnoreParentScale(false)
	containerFrame:SetFrameStrata(frames:GetNextStrata(frame:GetFrameStrata()))

	local hostLevel = pixels:Number(frame:GetFrameLevel())

	if hostLevel then
		containerFrame:SetFrameLevel(hostLevel + 1)
	end
end

---Draws the preview rows where the live ones go, or clears them. A switch the player never threw
---previews nothing, because it draws nothing in play either.
---@param host table
---@param options TargetFocusAurasModuleOptions
local function ApplyTestRows(host, options)
	if not testModeActive or not active then
		ClearTestRow(host.TestDebuffs)
		ClearTestRow(host.TestBuffs)

		return
	end

	local size = IconSizes(options)
	local maxIcons = math.max(1, options.MaxIcons or DEFAULT_MAX_ICONS)
	local perRow = math.max(1, PerLine(host.Frame, options))

	-- Nothing can put a fake aura in front of the engine, so the preview draws its own icons.
	if not host.TestDebuffs then
		host.TestDebuffs = iconSlotContainer:New(host.Frame, maxIcons, size, ICON_SPACING, MASQUE_GROUP, nil,
			MASQUE_GROUP)
		host.TestBuffs = iconSlotContainer:New(host.Frame, maxIcons, size, ICON_SPACING, MASQUE_GROUP, nil,
			MASQUE_GROUP)
		host.TestDebuffs:SetStockIcons()
		host.TestBuffs:SetStockIcons()
	end

	-- A wrapped line carries on away from the frame.
	local mirrored = RowPlacement(host.Frame)

	for _, row in ipairs({ host.TestDebuffs, host.TestBuffs }) do
		if mirrored then
			row:SetGrowUp(true)
		else
			row:SetGrowDown(true)
		end
	end

	FillTestRow(host.TestDebuffs, options, perRow)
	FillTestRow(host.TestBuffs, options, perRow, true)

	local frame = host.Frame
	local debuffs = host.TestDebuffs.Frame
	local buffs = host.TestBuffs.Frame

	ParentTestRow(debuffs, frame)
	ParentTestRow(buffs, frame)

	PinRows(host, buffs, debuffs)

	debuffs:Show()
	buffs:Show()
end

---Sets which way the live rows wrap and how many icons a line holds.
---@param host table
---@param options table
local function ShapeRows(host, options)
	local mirrored, offsetY = RowPlacement(host.Frame)

	host.Mirrored, host.OffsetY = mirrored, offsetY

	for _, display in ipairs({ host.Buffs, host.Debuffs }) do
		display:SetGrow(mirrored and MIRRORED_ROW_GROW or ROW_GROW)
		display:SetPerLine(PerLine(host.Frame, options))
	end
end

---Follows the client's own layout when target of target, buffs on top or the threat number change.
---@param host table
local function Relayout(host)
	local options = Options()

	if not active or not options or not host.Debuffs then
		return
	end

	local mirrored, offsetY = RowPlacement(host.Frame)

	if host.Mirrored == mirrored and host.OffsetY == offsetY
		and host.Debuffs.PerLine == PerLine(host.Frame, options) then
		return
	end

	ShapeRows(host, options)
	AnchorRows(host)
	ApplyTestRows(host, options)
	AnchorCastBar(host)

	-- The engine only lays out again after a bounce, and this one cannot wait out combat.
	host.Buffs:RequestRefresh()
	host.Debuffs:RequestRefresh()
end

---@param host table
local function HookLayout(host)
	if host.LayoutHooked then
		return
	end

	host.LayoutHooked = true

	for _, method in ipairs({ "ConfigureAuraContainer", "UpdateAuraContainerAnchors" }) do
		if type(host.Frame[method]) == "function" then
			hooksecurefunc(host.Frame, method, function()
				Relayout(host)
			end)
		end
	end
end

---@param host table
local function Apply(host)
	local options = Options()

	if not options then
		return
	end

	SuppressBlizzardAuras(host)
	-- The preview reads both of these too, so they have to be settled before it draws.
	host.BuffsFirst = LeadsWithBuffs(host)
	moduleUtil:FillColor(purgeColorScratch, options.PurgeColor, DEFAULT_PURGE_COLOR)
	ApplyTestRows(host, options)

	if not host.Debuffs then
		if not active then
			return
		end

		Build(host)
	end

	local size, otherSize = IconSizes(options)

	ShapeRows(host, options)
	rowScratch[1], rowScratch[2] = host.Debuffs, host.Buffs

	for _, display in ipairs(rowScratch) do
		display:SetGroupSizeScale(OTHER_GROUPS, otherSize / size, true)
		display:ApplyConfig(size, ICON_SPACING, BuildStyle(display == host.Buffs))
		-- The live rows go dark for the preview, or the two would sit on top of each other.
		display:SetShown(active and not testModeActive)
	end

	host.Buffs:SetGroupGlow(ENEMY_BUFF_GROUP, options.PurgeGlow == true)
	host.Buffs:SetGroupGlow(ENEMY_OTHER_BUFF_GROUP, options.PurgeGlow == true)
	AnchorRows(host)
	Refilter(host)
	HookLayout(host)
	HookCastBar(host)
	AnchorCastBar(host)
end

local function ApplyToAll()
	for _, host in ipairs(hosts) do
		Apply(host)
	end
end

---Whether the host's unit now answers any question the filters rest on differently from its last
---refilter.
---@param host table
---@return boolean
local function SideChanged(host)
	return IsFriendly(host.Unit) ~= host.Friendly
		or IsPlayer(host.Unit) ~= host.IsPlayer
		or units:IsVisible(host.Unit) ~= host.Visible
		or auraFilters:CanFilterBySpellId(host.Unit, true) ~= host.MapAllowed
end

---Restyles the buff rows once the player's dispels change. Displays queue it in combat.
local function RefreshDispelTypes()
	if enemyDispels:Get() == dispelTypes then
		return
	end

	local options = Options()

	if not options then
		return
	end

	local size = IconSizes(options)

	for _, host in ipairs(hosts) do
		if host.Buffs then
			host.Buffs:ApplyConfig(size, ICON_SPACING, BuildStyle(true))
		end
	end
end

---Moves the rows onto the unit as it is now, in combat too.
---@param host table
local function Reread(host)
	-- The refresh is what makes the display re-read the unit, so its filters have to be in place
	-- first.
	Refilter(host, true)
	host.Debuffs:RequestRefresh()
	host.Buffs:RequestRefresh()
end

---A unit walking in or out of sight has no event.
local function WatchUnitStates()
	if not active then
		if stateSub then
			stateSub:ClearAll()
		end

		return
	end

	stateSub = stateSub or unitStatePoller:Register(function()
		return active
	end, function(unitToken)
		for _, host in ipairs(hosts) do
			-- The poller also reports a change of target, which its event has already dealt with.
			if host.Unit == unitToken and host.Debuffs and SideChanged(host) then
				Reread(host)
			end
		end
	end)

	for _, host in ipairs(hosts) do
		stateSub:Seed(host.Unit)
	end
end

---Switching target keeps the token, so the display has to be told.
---@return EventGate
local function Watcher()
	if watcher then
		return watcher
	end

	eventsFrame = CreateFrame("Frame")
	eventsFrame:SetScript("OnEvent", function(_, event, unit)
		if event == "SPELLS_CHANGED" or event == "UNIT_PET" then
			if event == "SPELLS_CHANGED" or unit == "player" then
				RefreshDispelTypes()
			end

			return
		end

		for _, host in ipairs(hosts) do
			-- A duel fires only UNIT_FLAGS, which every combat toggle fires too, so the side must change.
			local moved = (event == "UNIT_FACTION" and host.Unit == unit)
				or ((event == "UNIT_FACTION" or event == "UNIT_FLAGS")
					and (host.Unit == unit or unit == "player") and SideChanged(host))

			if (moved or host.Event == event) and host.Debuffs then
				Reread(host)

				if not moved then
					AnchorCastBar(host)
				end
			end
		end
	end)

	watcher = eventGate:New(eventsFrame, {
		"PLAYER_TARGET_CHANGED", "PLAYER_FOCUS_CHANGED", "UNIT_FACTION", "UNIT_FLAGS",
		"SPELLS_CHANGED", "UNIT_PET",
	})

	return watcher
end

---@param value boolean
function M:SetTestMode(value)
	testModeActive = value
end

---Re-reads the settings and redraws, or hands the frames back to Blizzard when switched off.
function M:Refresh()
	local options = Options()

	if not options then
		return
	end

	local allowed = moduleUtil:IsModuleEnabled(moduleName.TargetFocusAuras)

	-- A preview shows anywhere, but only once the module is switched on for somewhere.
	active = EnabledSomewhere(options.Enabled) and (testModeActive or allowed)

	DiscoverHosts()
	Watcher():SetActive(active)
	ApplyToAll()
	WatchUnitStates()

	if not active then
		for _, host in ipairs(hosts) do
			RestoreCastBar(host)
		end
	end
end

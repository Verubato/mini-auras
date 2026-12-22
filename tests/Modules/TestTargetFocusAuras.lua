-- The Target & Focus module: the aura rows it draws on the target and focus frames, and what it
-- does to the client's own rows and cast bar there.

local fw = require("Framework")
local moduleEnv = require("ModuleEnv")
local acm = require("AuraContainerMock")
-- For marking a value secret, which is how the client answers about units mid-loading-screen.
local wow = require("WowApi")

local env = moduleEnv.build()
local db = env.db


-- What the client has its own container set to, and what it has to be left holding again.
local BLIZZARD_MAX_BUFFS = 4
local BLIZZARD_MAX_DEBUFFS = 3

-- Blizzard's own aura container on the target frame. The counts and the unit are modelled although
-- the module has no business writing them, because a test that only watched the switch it is
-- allowed to throw would not notice it throwing the others.
local blizzardAuras = {}

function blizzardAuras:Reset()
	self._enabled = true
	self._shown = true
	self._maxBuffs = BLIZZARD_MAX_BUFFS
	self._maxDebuffs = BLIZZARD_MAX_DEBUFFS
	self._unit = "target"
	self._alpha = 1
end

function blizzardAuras:SetAlpha(alpha)
	self._alpha = alpha
end

function blizzardAuras:SetEnabled(enabled)
	self._enabled = enabled
end

function blizzardAuras:SetMaxBuffs(count)
	self._maxBuffs = count
end

function blizzardAuras:SetMaxDebuffs(count)
	self._maxDebuffs = count
end

function blizzardAuras:SetUnit(unit)
	self._unit = unit
end

function blizzardAuras:IsEnabled()
	return self._enabled
end

function blizzardAuras:SetShown(shown)
	self._shown = shown
end

function blizzardAuras:Show()
	self._shown = true
end

function blizzardAuras:Hide()
	self._shown = false
end

function blizzardAuras:IsShown()
	return self._shown
end

blizzardAuras:Reset()

-- Where the client itself hangs the cast bar, which the rows take over and have to give back.
local CASTBAR_HOME = { Point = "TOP", RelativePoint = "BOTTOM", X = 0, Y = -5 }

-- The target frame, carrying the two things the rows take over: the client's aura container and its
-- cast bar.
local targetFrame = _G.CreateFrame("Frame", "TargetFrame", _G.UIParent)

targetFrame.GetAuraContainer = function()
	return blizzardAuras
end

targetFrame.ConfigureAuraContainer = function() end
targetFrame.UpdateAuraContainerAnchors = function() end
targetFrame.IsTargetOfTargetShown = function(self)
	return self.totShown == true
end
targetFrame.threatNumericIndicator = {
	Shown = false,
	IsShown = function(self)
		return self.Shown
	end,
	GetHeight = function()
		return 18
	end,
}
targetFrame.spellbar = _G.CreateFrame("Frame", nil, targetFrame)

-- The client's own calls may carry secrets, where the same call from an addon is refused.
local clientAnchoring = false
local realBarSetPoint = targetFrame.spellbar.SetPoint

targetFrame.spellbar.SetPoint = function(self, ...)
	local fromClient = clientAnchoring

	clientAnchoring = false

	for index = 1, select("#", ...) do
		assert(fromClient or not issecretvalue((select(index, ...))), "SetPoint refuses a secret value")
	end

	return realBarSetPoint(self, ...)
end

-- The client grants the bar its layout aspect only when it hangs it from its own aura container.
targetFrame.spellbar.HasAnyForbiddenAspects = function(self)
	return self.layoutAspect == true
end

Enum.ForbiddenAspect = { UntrustedLayoutScriptExecution = 8 }
blizzardAuras.HasAnyForbiddenAspects = function()
	return true
end

_G.UnitIsFriend = function(_, unit)
	return env.enemies[unit] ~= true
end
_G.UnitCanAttack = function(_, unit)
	return env.enemies[unit] == true
end

targetFrame.spellbar:SetPoint(CASTBAR_HOME.Point, targetFrame, CASTBAR_HOME.RelativePoint,
	CASTBAR_HOME.X, CASTBAR_HOME.Y)

_G.TargetFrame = targetFrame

-- The env's hooksecurefunc does nothing, and the rows follow the client through its hooks.
local stubHook = _G.hooksecurefunc

_G.hooksecurefunc = function(target, name, hook)
	if target ~= targetFrame.spellbar and target ~= targetFrame then
		return stubHook(target, name, hook)
	end

	local original = target[name]

	target[name] = function(...)
		original(...)
		hook(...)
	end
end

---An anchor made by the client, which may carry values addons cannot read.
local function ClientAnchorsBar(...)
	targetFrame.spellbar:ClearAllPoints()
	clientAnchoring = true
	targetFrame.spellbar:SetPoint(...)
end

---Anchors the cast bar the way the client does once its own aura rows reach down to it.
local function ClientHangsBarBelowAuras()
	targetFrame.spellbar.layoutAspect = true
	ClientAnchorsBar("TOPLEFT", blizzardAuras, "BOTTOMLEFT", 18, -10)
end

local function ClientHangsBarBelowFrame()
	ClientAnchorsBar(CASTBAR_HOME.Point, targetFrame, CASTBAR_HOME.RelativePoint,
		CASTBAR_HOME.X, CASTBAR_HOME.Y)
end
env.loadModule("src/Core/Display/Pixels.lua")
env.loadModule("src/Core/Auras/TrackedBuffs.lua")
env.loadModule("src/Core/Auras/ClassBuffs.lua")
env.loadModule("src/Core/Auras/EnemyDispels.lua")
env.loadModule("src/Modules/FrameAuras/Spells.lua")
env.loadModule("src/Modules/FrameAuras/PartyAuras.lua")
env.loadModule("src/Modules/FrameAuras/ClassBuff.lua")
env.loadModule("src/Modules/FrameAuras/Module.lua")
env.loadModule("src/Modules/TargetFocusAuras/Display.lua")
env.loadModule("src/Modules/TargetFocusAuras/Module.lua")

local spells = env.addon.Modules.FrameAuras.Spells
local module = env.addon.Modules.TargetFocusAurasModule
local frameModule = env.addon.Modules.FrameAurasModule
local testSpells = env.addon.Core.TestSpells
local options = db.Modules.TargetFocusAuras
local frameOptions = db.Modules.FrameAuras
local dbDefaults = env.addon.Config.Defaults
local auraContainerDisplay = env.addon.Core.AuraContainerDisplay

-- Every display the rows build, kept as it is made. The module holds them privately, and the style
-- one was built with can only be read off the display itself.
local builtDisplays = {}
local realNewDisplay = auraContainerDisplay.New

auraContainerDisplay.New = function(self, ...)
	local display = realNewDisplay(self, ...)

	builtDisplays[#builtDisplays + 1] = display

	return display
end

---Switches the module on or off everywhere it can be.
---@param on boolean
local function Enable(on)
	for place in pairs(options.Enabled) do
		options.Enabled[place] = on
	end
end

---Fires one event at the frames listening for it. A refresh would carry a settings change with it.
---@param event string
local function Fire(event)
	for _, frame in ipairs(acm.frames) do
		local listening = frame._events and frame._events[event]
		local handler = frame._scripts and frame._scripts.OnEvent

		if listening and handler then
			handler(frame, event)
		end
	end
end

---Fires a unit event at every frame listening for it.
---@param event string
---@param unit string
local function FireUnit(event, unit)
	for _, frame in ipairs(acm.frames) do
		local listening = frame._events and frame._events[event]
		local handler = frame._scripts and frame._scripts.OnEvent

		if listening and handler then
			handler(frame, event, unit)
		end
	end
end

local fills = {}
local originalFill = testSpells.FillContainer

testSpells.FillContainer = function(self, container, previewSpells, startSlot, fillOptions)
	-- Copied, not kept: the module builds each preview list in a scratch table it refills per
	-- call, so holding the reference would leave every capture showing the last row drawn.
	local captured = {}

	for index, spellId in ipairs(previewSpells) do
		captured[index] = spellId
	end

	fills[#fills + 1] = {
		Container = container,
		Spells = captured,
		Frame = container.Frame,
		Lead = fillOptions.LeadCount,
		StartSlot = startSlot,
		Glow = fillOptions.Glow,
		PurgeArt = fillOptions.PurgeArt,
		Color = fillOptions.Color,
		Count = fillOptions.Count,
		HideNumbers = fillOptions.HideNumbers,
		FontScale = fillOptions.FontScale,
		CenterStackText = fillOptions.CenterStackText,
		ReverseCooldown = fillOptions.ReverseCooldown,
		ColorByDispelType = fillOptions.ColorByDispelType,
	}

	return originalFill(self, container, previewSpells, startSlot, fillOptions)
end

---The display behind one of those containers, which is where its style is kept.
---@param container table?
---@return table?
local function DisplayBehind(container)
	for index = #builtDisplays, 1, -1 do
		if builtDisplays[index].Frame == container then
			return builtDisplays[index]
		end
	end

	return nil
end

---Whether a captured preview list holds a spell id.
---@param list number[]
---@param spellId number
---@return boolean
local function Includes(list, spellId)
	for _, id in ipairs(list) do
		if id == spellId then
			return true
		end
	end

	return false
end

local function ResetFills()
	for index = #fills, 1, -1 do
		fills[index] = nil
	end
end

---How many lines a preview row's icons ended up on, counted by the distinct heights of their top
---edges. The two sizes on one line share an edge and not a centre.
---@param container IconSlotContainer
---@return number
local function LinesIn(container)
	local heights = {}
	local lines = 0

	for index = 1, container.Count do
		local slot = container.Slots[index]

		if slot and slot.IsUsed then
			local _, _, _, _, y = slot.Frame:GetPoint(1)

			-- Rounded, because the two sizes reach the same edge by different sums.
			y = math.floor((y + slot.DrawnSize / 2) * 100 + 0.5)

			if not heights[y] then
				heights[y] = true
				lines = lines + 1
			end
		end
	end

	return lines
end

---The left and right edge of each of a preview row's lines, keyed by the height of the line's top
---edge. A row that hugs the edge it grows from shares one of the two across every line.
---@param container IconSlotContainer
---@return table<number, { Min: number, Max: number }>
local function LineSpansIn(container)
	local spans = {}

	for index = 1, container.Count do
		local slot = container.Slots[index]

		if slot and slot.IsUsed then
			local _, _, _, x, y = slot.Frame:GetPoint(1)
			local half = slot.DrawnSize / 2
			local top = math.floor((y + half) * 100 + 0.5)
			local span = spans[top]

			if span then
				span.Min = math.min(span.Min, x - half)
				span.Max = math.max(span.Max, x + half)
			else
				spans[top] = { Min = x - half, Max = x + half }
			end
		end
	end

	return spans
end

---The x offset each line of a preview row starts at, taken from the edge the row grows from.
---@param container IconSlotContainer
---@param leftward boolean Whether the row fills leftwards, so its icons pile up on the right.
---@return number[]
local function StartsIn(container, leftward)
	local starts = {}

	for _, span in pairs(LineSpansIn(container)) do
		starts[#starts + 1] = leftward and span.Max or span.Min
	end

	return starts
end

---@param starts number[]
---@return string
local function Listed(starts)
	return table.concat(starts, ", ")
end

---The preview row drawn on a given frame, or nil when nothing was drawn there.
---@param frame table
---@return IconSlotContainer?
local function RowOn(frame)
	for _, fill in ipairs(fills) do
		if fill.Frame:GetParent() == frame then
			return fill.Container
		end
	end

	return nil
end

-- FontUtil's shared stack ratio, which every other module's icons are large enough for.
local SHARED_STACK_RATIO = 0.38

---The share of the icon one row draws its count at, off the same button.
---@param row table An aura container.
---@param groupKey string
---@return number?
local function StackRatioOn(row, groupKey)
	local button = assert(row._groups[groupKey].buttons[1], "the group built a button")
	local stacks = assert(button._lastArgs.SetApplicationCount, "the button was given a count")[1]

	return stacks._stackRatio
end

local STEALABLE_ART = "Interface\\TargetingFrame\\UI-TargetingFrame-Stealable"

---The buff groups the target and focus rows draw through, one for each side the unit can be on.
local FRIEND_BUFF_GROUP = "TargetFriendBuffs"
local ENEMY_BUFF_GROUP = "TargetEnemyBuffs"
local TARGET_DEBUFF_GROUP = "TargetDebuffs"
-- The other half of each pair, which draws what somebody else cast.
local FRIEND_OTHER_BUFF_GROUP = "TargetFriendOtherBuffs"
local ENEMY_OTHER_BUFF_GROUP = "TargetEnemyOtherBuffs"
local OTHER_DEBUFF_GROUP = "TargetOtherDebuffs"

---The container carrying the buff groups on a target or focus frame.
---@param frame table
---@return table?
local function BuffContainer(frame)
	for _, candidate in ipairs(acm.frames) do
		if candidate._type == "AuraContainer" and candidate:GetParent() == frame
			and candidate._groups[FRIEND_BUFF_GROUP] then
			return candidate
		end
	end

	return nil
end

---The container carrying the debuff group on a target or focus frame.
---@param frame table
---@return table?
local function DebuffContainer(frame)
	for _, candidate in ipairs(acm.frames) do
		if candidate._type == "AuraContainer" and candidate:GetParent() == frame
			and candidate._groups[TARGET_DEBUFF_GROUP] then
			return candidate
		end
	end

	return nil
end

---The glow overlay on a group's first button, which is where the purge colour lands. Found by the
---texture field rather than by name: it is the only child frame the display builds one on.
---@param container table
---@param groupKey string
---@return table?
local function GlowOn(container, groupKey)
	local group = container._groups[groupKey]
	local button = group and group.buttons[1]

	if not button then
		return nil
	end

	for _, candidate in ipairs(acm.frames) do
		if candidate._parent == button and candidate.Texture then
			return candidate
		end
	end

	return nil
end

---Checks which row sits nearest the frame, and the gap to the one beyond it.
---@param leading table
---@param trailing table
---@param onTop boolean
---@param offsetY number
local function CheckPins(leading, trailing, onTop, offsetY)
	local pin = onTop and "BOTTOMLEFT" or "TOPLEFT"
	local edge = onTop and "TOPLEFT" or "BOTTOMLEFT"
	local point, relativeTo, relativePoint, _, y = leading:GetPoint(1)

	assert(relativeTo == targetFrame, "the leading row hangs off the frame")
	fw.eq(leading:GetNumPoints(), 1)
	fw.eq(point, pin)
	fw.eq(relativePoint, edge)
	fw.eq(y, offsetY)

	point, relativeTo, relativePoint, _, y = trailing:GetPoint(1)

	assert(relativeTo == leading, "the other row hangs off the leading one")
	fw.eq(trailing:GetNumPoints(), 1)
	fw.eq(point, pin)
	fw.eq(relativePoint, edge)
	fw.eq(y, onTop and 6 or -6, "a gap keeps the two apart")
end

-- This one has to come first, because a container is never destroyed, so once a later describe
-- has built the rows once, "nothing is built" could not be told from "something was built
-- earlier".
fw.describe("Target & Focus - the target rows switched off", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(false)

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("ships that way", function()
		for place, on in pairs(dbDefaults.Modules.TargetFocusAuras.Enabled) do
			fw.eq(on, false, "the player has to ask for them: " .. place)
		end
	end)

	fw.it("builds nothing and leaves the client's own rows and cast bar alone", function()
		ClientHangsBarBelowAuras()

		local _, relativeTo = targetFrame.spellbar:GetPoint(1)

		assert(not BuffContainer(targetFrame) and not DebuffContainer(targetFrame), "no row is built")
		assert(blizzardAuras._alpha == 1, "the client's rows stay on screen")
		assert(relativeTo == blizzardAuras, "and the cast bar stays where the client put it")

		ClientHangsBarBelowFrame()
	end)
end)

---Runs the body with the client answering the three side questions as given, after a refresh.
---@param assist any
---@param friend any
---@param attack any
---@param body fun()
local function WithAnswers(assist, friend, attack, body)
	local realAssist, realFriend, realAttack = _G.UnitCanAssist, _G.UnitIsFriend, _G.UnitCanAttack

	_G.UnitCanAssist = function()
		return assist
	end
	_G.UnitIsFriend = function()
		return friend
	end
	_G.UnitCanAttack = function()
		return attack
	end

	local ok, err = pcall(function()
		module:Refresh()
		body()
	end)

	_G.UnitCanAssist, _G.UnitIsFriend, _G.UnitCanAttack = realAssist, realFriend, realAttack

	assert(ok, err)
end

---A describe's own `fw.it`, which puts the world back even when the test fails.
---@param cleanup fun()
---@return fun(name: string, body: fun())
local function CleanedUp(cleanup)
	return function(name, body)
		fw.it(name, function()
			local ok, err = pcall(body)

			cleanup()

			assert(ok, err)
		end)
	end
end

---The budget the engine holds for each of the two buff groups.
---@return number friend, number enemy
local function Budgets()
	local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")

	return container._groups[FRIEND_BUFF_GROUP].maxFrameCount,
		container._groups[ENEMY_BUFF_GROUP].maxFrameCount
end

---@param groupKey string
---@return table
local function BuffButton(groupKey)
	local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")

	return assert(container._groups[groupKey].buttons[1], "the group has buttons")
end

---The dispel types the enemy glow was last registered for.
---@return table<string, boolean>
local function GlowTypes()
	local args = assert(BuffButton(ENEMY_BUFF_GROUP)._lastArgs.AddDispelTypeTexture, "the glow registers")
	local types = {}

	assert(args[2].style == Enum.CustomAuraButtonDispelTypeTextureStyle.CustomAsset,
		"only a custom asset map hides the types left out of it")

	for key in pairs(args[2].customDispelAssetMap) do
		types[#types + 1] = key
	end

	table.sort(types)

	return table.concat(types, ",")
end

fw.describe("Target & Focus - the purge glow on the target row", function()
	local known = {}
	local realSpellBook

	fw.before_each(function()
		realSpellBook = _G.C_SpellBook
		_G.C_SpellBook = {
			IsSpellKnown = function(spellId)
				return known[spellId] == true
			end,
		}
		known = { [528] = true }

		module:StopTesting()
		env.enemies.target = nil
		Enable(true)
		options.PurgeGlow = true

		module:Refresh()
		acm.tickAll(400)
	end)

	local it = CleanedUp(function()
		env.enemies.target = nil
		env.inCombat = false
		_G.C_SpellBook = realSpellBook
		options.PurgeGlow = true
		options.PurgeCustomColor = false
		db.GlowType = nil
		Enable(false)
		module:Refresh()
	end)

	it("declares every buff group with the whole budget", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")

		for _, key in ipairs({
			FRIEND_BUFF_GROUP, FRIEND_OTHER_BUFF_GROUP, ENEMY_BUFF_GROUP, ENEMY_OTHER_BUFF_GROUP,
		}) do
			local group = container._groups[key]

			fw.eq(group.maxFrameCountAtCreation, options.MaxIcons, key .. " is born open")
		end
	end)

	it("opens only the friendly group on a friend", function()
		local friend, enemy = Budgets()

		fw.eq(friend, options.MaxIcons, "the friendly group draws the row")
		fw.eq(enemy, 0, "and the enemy group draws nothing")
	end)

	it("opens only the enemy group on an enemy", function()
		env.enemies.target = true
		module:Refresh()

		local friend, enemy = Budgets()

		fw.eq(friend, 0, "the friendly group draws nothing")
		fw.eq(enemy, options.MaxIcons, "and the enemy group draws the row")
	end)

	it("counts a unit the client will not describe as an enemy", function()
		local secret = wow.markSecret({})

		WithAnswers(secret, secret, secret, function()
			local friend, enemy = Budgets()

			fw.eq(friend, 0, "the friendly group draws nothing")
			fw.eq(enemy, options.MaxIcons, "and the enemy group draws the row")
		end)
	end)

	it("counts a friend it cannot assist as friendly", function()
		options.MyBuffs = true
		options.MyDebuffs = true

		WithAnswers(false, true, false, function()
			local friend, enemy = Budgets()
			local filters = BuffContainer(targetFrame)._groups[FRIEND_BUFF_GROUP].candidateFilters
			local debuffs = DebuffContainer(targetFrame)._groups[TARGET_DEBUFF_GROUP].candidateFilters

			fw.eq(friend, options.MaxIcons, "no glow for an immune friend")
			fw.eq(enemy, 0)
			assert(filters and filters.isFromPlayerOrPlayerPet, "my buffs applies to a friend")
			assert(not (debuffs and debuffs.isFromPlayerOrPlayerPet), "and my debuffs does not")
		end)
	end)

	it("counts a duel opponent as an enemy", function()
		WithAnswers(false, true, true, function()
			local friend, enemy = Budgets()

			fw.eq(friend, 0)
			fw.eq(enemy, options.MaxIcons)
		end)
	end)

	it("counts a friend as an enemy while either friendship answer is unreadable", function()
		local secret = wow.markSecret({})

		for _, answers in ipairs({ { secret, false }, { true, secret } }) do
			WithAnswers(false, answers[1], answers[2], function()
				fw.eq((Budgets()), 0)
			end)
		end
	end)

	it("moves the budget when an immune friend turns on the player", function()
		WithAnswers(false, true, false, function()
			_G.UnitCanAttack = function()
				return true
			end

			FireUnit("UNIT_FLAGS", "target")

			fw.eq((Budgets()), 0, "the friendly group closed")
		end)
	end)

	it("moves the budget on a target switch in combat", function()
		env.inCombat = true
		env.enemies.target = true
		Fire("PLAYER_TARGET_CHANGED")

		local friend, enemy = Budgets()

		fw.eq(friend, 0, "the friendly group closed")
		fw.eq(enemy, options.MaxIcons, "and the enemy group opened")
	end)

	it("moves the budget when a duel is announced for the player alone", function()
		env.enemies.target = true
		FireUnit("UNIT_FLAGS", "player")

		local friend, enemy = Budgets()

		fw.eq(friend, 0, "the friendly group closed")
		fw.eq(enemy, options.MaxIcons, "and the enemy group opened")
	end)

	it("never lights a friend's buffs", function()
		assert(not GlowOn(BuffContainer(targetFrame), FRIEND_BUFF_GROUP):IsShown(), "no glow")
		fw.is_nil(BuffButton(FRIEND_BUFF_GROUP)._calls.AddDispelTypeTexture,
			"and nothing for the engine to light")
	end)

	it("lights only the types the player knows a spell for", function()
		fw.eq(GlowTypes(), "Magic")
		assert(GlowOn(BuffContainer(targetFrame), ENEMY_BUFF_GROUP):IsShown(), "on a shown overlay")
	end)

	---Checks the highlight on both halves of an enemy's buffs.
	---@param r number
	---@param g number
	---@param b number
	---@param desaturated boolean
	local function CheckHighlight(r, g, b, desaturated)
		for _, key in ipairs({ ENEMY_BUFF_GROUP, ENEMY_OTHER_BUFF_GROUP }) do
			local button = BuffButton(key)
			local glow = GlowOn(BuffContainer(targetFrame), key)
			local texture = glow.Texture
			local registered = button._lastArgs.AddDispelTypeTexture[2]
			local gotR, gotG, gotB = registered.customDispelColorMap.Magic:GetRGBA()

			fw.eq(registered.customDispelAssetMap.Magic.asset, STEALABLE_ART)
			fw.eq(texture._lastArgs.SetTexture[1], STEALABLE_ART)
			fw.eq(texture._lastArgs.SetBlendMode[1], "ADD")
			fw.eq(texture._lastArgs.SetDesaturated[1], desaturated)
			assert(gotR == r and gotG == g and gotB == b, "tinted " .. gotR .. "/" .. gotG .. "/" .. gotB)

			local _, _, _, x = glow:GetPoint(1)
			local width = button:GetWidth()

			assert(math.abs((width - 2 * x) / width - 24 / 17) < 0.001, key .. " is sized like the game's")
		end
	end

	it("wears the game's own gold highlight, whatever the glow type", function()
		CheckHighlight(1, 1, 1, false)

		db.GlowType = "Static Pixel Border"
		module:Refresh()
		CheckHighlight(1, 1, 1, false)
	end)

	it("takes the chosen colour only while it is asked for", function()
		local color = options.PurgeColor

		options.PurgeCustomColor = true
		module:Refresh()
		CheckHighlight(color.R, color.G, color.B, true)

		options.PurgeCustomColor = false
		module:Refresh()
		CheckHighlight(1, 1, 1, false)
	end)

	it("lights the preview the same way as the live row", function()
		ResetFills()
		module:StartTesting()

		local ok, err = pcall(function()
			for _, custom in ipairs({ false, true, false }) do
				options.PurgeCustomColor = custom
				ResetFills()
				module:Refresh()

				local lit

				for _, fill in ipairs(fills) do
					if fill.Glow and fill.Frame:GetParent() == targetFrame then
						lit = fill
					end
				end

				local slot = assert(lit, "one buff is lit").Container.Slots[lit.StartSlot]
				local glow = assert(slot.Container.Frame["_StaticGlow_Purge Highlight"], "in the game's art")
				local texture = glow.Texture
				local tint = texture._lastArgs.SetVertexColor
				local color = custom and options.PurgeColor or { R = 1, G = 1, B = 1 }

				assert(glow:IsShown(), "and it is up")
				fw.eq(texture._lastArgs.SetTexture[1], STEALABLE_ART)
				fw.eq(texture._lastArgs.SetBlendMode[1], "ADD")
				fw.eq(texture._lastArgs.SetDesaturated[1], custom)
				assert(tint[1] == color.R and tint[2] == color.G and tint[3] == color.B, "in the live colour")
			end
		end)

		module:StopTesting()

		assert(ok, err)
	end)

	it("lights nothing for a player with no purge", function()
		known = {}
		Fire("SPELLS_CHANGED")

		fw.eq(GlowTypes(), "")
	end)

	it("counts a pet's spell only from the pet's book", function()
		local realBank = Enum.SpellBookSpellBank
		Enum.SpellBookSpellBank = { Player = 0, Pet = 1 }
		local petBank = 0

		_G.C_SpellBook.IsSpellKnown = function(spellId, bank)
			return spellId == 19505 and bank == petBank
		end

		local ok, err = pcall(function()
			Fire("SPELLS_CHANGED")
			fw.eq(GlowTypes(), "", "the player's own book does not count")

			petBank = 1
			FireUnit("UNIT_PET", "player")
			fw.eq(GlowTypes(), "Magic", "the pet's does")
		end)

		Enum.SpellBookSpellBank = realBank

		assert(ok, err)
	end)

	it("registers again only when the set of types changes", function()
		local button = BuffButton(ENEMY_BUFF_GROUP)
		local before = button._calls.AddDispelTypeTexture

		Fire("SPELLS_CHANGED")
		fw.eq(button._calls.AddDispelTypeTexture, before, "the same spells change nothing")

		known[2908] = true
		FireUnit("UNIT_PET", "party1")
		fw.eq(button._calls.AddDispelTypeTexture, before, "another player's pet is no concern")

		Fire("SPELLS_CHANGED")
		fw.eq(GlowTypes(), ",Enrage,Magic", "a soothe adds both names for an enrage")
	end)

	it("lights the icons again when the glow is switched back on", function()
		options.PurgeGlow = false
		module:Refresh()
		options.PurgeGlow = true
		module:Refresh()

		assert(GlowOn(BuffContainer(targetFrame), ENEMY_BUFF_GROUP):IsShown(), "lit again")
		fw.eq(GlowTypes(), "Magic")
	end)

	it("turns the glow off without moving an icon", function()
		env.enemies.target = true
		options.PurgeGlow = false
		module:Refresh()

		local friend, enemy = Budgets()

		assert(not GlowOn(BuffContainer(targetFrame), ENEMY_BUFF_GROUP):IsShown(), "nothing is lit")
		fw.eq(friend, 0, "the friendly group stays closed")
		fw.eq(enemy, options.MaxIcons, "and the enemy group keeps the row")
	end)

	it("filters both buff groups alike", function()
		options.ShortBuffsOnly = true
		module:Refresh()

		local groups = BuffContainer(targetFrame)._groups
		local friend = groups[FRIEND_BUFF_GROUP].candidateFilters
		local enemy = groups[ENEMY_BUFF_GROUP].candidateFilters

		options.ShortBuffsOnly = false

		assert(friend and friend.maxDuration and enemy and enemy.maxDuration, "neither is left unfiltered")
	end)
end)

---Whether a buff or debuff button draws a countdown, by either of the two things that can.
---@param container table
---@param groupKey string
---@return boolean
local function DrawsNumbers(container, groupKey)
	local button = assert(container._groups[groupKey].buttons[1], "the group has buttons")
	local widgets = assert(DisplayBehind(container).ButtonWidgets[button], "the button was styled")

	return widgets.CooldownHideNumbers ~= true or widgets.DurationTextAlpha == 1
end

fw.describe("Target & Focus - the countdown on the target buffs", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)
		options.Buffs = { EnableNumbers = false }

		module:Refresh()
		acm.tickAll(400)
		ResetFills()
	end)

	local it = CleanedUp(function()
		module:StopTesting()
		options.Buffs = { EnableNumbers = true }
		Enable(false)
		module:Refresh()
	end)

	it("goes from both buff groups and stays on the debuffs", function()
		module:Refresh()

		local buffs = BuffContainer(targetFrame)

		assert(not DrawsNumbers(buffs, FRIEND_BUFF_GROUP), "no countdown on a friend's buffs")
		assert(not DrawsNumbers(buffs, ENEMY_BUFF_GROUP), "nor on an enemy's")
		assert(DrawsNumbers(DebuffContainer(targetFrame), TARGET_DEBUFF_GROUP), "debuffs keep theirs")
	end)

	it("shows for a profile saved before the switch existed", function()
		options.Buffs = nil
		module:Refresh()

		assert(DrawsNumbers(BuffContainer(targetFrame), FRIEND_BUFF_GROUP), "a missing key is shown")
	end)

	it("goes from the preview buffs and stays on the preview debuffs", function()
		module:StartTesting()

		local hidden, shown = 0, 0

		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == targetFrame then
				if fill.HideNumbers then
					hidden = hidden + 1
					assert(not Includes(fill.Spells, testSpells.FrameAuras.Debuffs[1]), "buffs only")
				else
					shown = shown + 1
				end
			end
		end

		assert(hidden > 0, "the preview buffs are bare")
		assert(shown > 0, "and the preview debuffs are not")
	end)
end)

fw.describe("Target & Focus - the cast bar under the target rows", function()
	local rows = {}
	local iconSlotContainer = env.addon.Core.IconSlotContainer
	local realGrowUp = iconSlotContainer.SetGrowUp

	fw.before_each(function()
		module:StopTesting()
		targetFrame.spellbar.layoutAspect = nil
		ClientHangsBarBelowFrame()
		Enable(true)

		module:Refresh()
		acm.tickAll(400)
	end)

	local it = CleanedUp(function()
		module:StopTesting()
		env.inCombat = false
		targetFrame.haveToT = nil
		targetFrame.buffsOnTop = nil
		targetFrame.threatNumericIndicator.Shown = false
		Enable(false)
		module:Refresh()
		targetFrame.spellbar.layoutAspect = nil
		ClientHangsBarBelowFrame()
	end)

	---@return table
	local function BarAnchor()
		local _, relativeTo = targetFrame.spellbar:GetPoint(1)

		return relativeTo
	end

	---The client's usual way to a bar that carries the aspect and sits by the frame.
	local function ClientReturnsBarToFrame()
		ClientHangsBarBelowAuras()
		ClientHangsBarBelowFrame()
	end

	it("takes a bar the client hangs below its own rows", function()
		ClientHangsBarBelowAuras()

		assert(BarAnchor() == DebuffContainer(targetFrame), "it follows the lower of our rows")
	end)

	it("leaves a bar that has never gained the layout aspect", function()
		assert(BarAnchor() == targetFrame, "the client would ignore an anchor on our rows")
	end)

	it("takes a bar by the frame once it carries the aspect the rows carry", function()
		ClientReturnsBarToFrame()

		assert(BarAnchor() == DebuffContainer(targetFrame), "our rows are below the frame either way")
	end)

	it("takes a bar whose client anchor is secret", function()
		targetFrame.spellbar.layoutAspect = true
		ClientAnchorsBar("TOPLEFT", wow.markSecret({}), "BOTTOMLEFT", 0, 0)

		assert(BarAnchor() == DebuffContainer(targetFrame), "nothing about the anchor was needed")
	end)

	it("leaves a bar another addon has placed", function()
		ClientHangsBarBelowAuras()
		targetFrame.spellbar:ClearAllPoints()
		targetFrame.spellbar:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 0)

		assert(BarAnchor() == _G.UIParent, "the foreign anchor stands")

		module:Refresh()
		assert(BarAnchor() == _G.UIParent, "through a settings change")

		module:StartTesting()
		assert(BarAnchor() == _G.UIParent, "and through the preview")
	end)

	it("leaves a bar by the frame while target of target shows", function()
		targetFrame.haveToT = true
		ClientReturnsBarToFrame()

		assert(BarAnchor() == targetFrame, "the client's spot clears that frame")

		ClientAnchorsBar("TOPLEFT", wow.markSecret({}), "BOTTOMLEFT", 0, 0)

		assert(BarAnchor() ~= DebuffContainer(targetFrame), "and an anchor it cannot read stays too")
	end)

	it("takes a bar from below the client's rows while target of target shows", function()
		targetFrame.haveToT = true
		ClientHangsBarBelowAuras()

		assert(BarAnchor() == DebuffContainer(targetFrame), "that spot is where our rows are")
	end)

	it("hands a moved bar back when target of target appears", function()
		ClientReturnsBarToFrame()
		targetFrame.haveToT = true
		module:Refresh()

		assert(BarAnchor() == targetFrame, "back at the client's last spot")
	end)

	it("hands back a bar the preview moved", function()
		module:StartTesting()

		assert(BarAnchor() ~= targetFrame, "the preview has to be cleared by the bar")

		module:StopTesting()
		module:Refresh()

		assert(BarAnchor() == targetFrame, "a bar that cannot follow the live row goes back")
	end)

	it("gives the bar back when the rows are switched off", function()
		ClientReturnsBarToFrame()
		Enable(false)
		module:Refresh()

		assert(BarAnchor() == targetFrame, "at the client's own spot")
	end)

	it("gives a bar with a secret anchor back to the client's rows", function()
		targetFrame.spellbar.layoutAspect = true
		ClientAnchorsBar("TOPLEFT", wow.markSecret({}), "BOTTOMLEFT", 0, 0)
		Enable(false)
		module:Refresh()

		local point, relativeTo, relativePoint, x, y = targetFrame.spellbar:GetPoint(1)

		assert(relativeTo == blizzardAuras, "below the client's own container")
		fw.eq(point, "TOPLEFT")
		fw.eq(relativePoint, "BOTTOMLEFT")
		fw.eq(x, 18)
		fw.eq(y, -10)

		ClientHangsBarBelowFrame()
		assert(BarAnchor() == targetFrame, "and the hook is not left stuck")
	end)

	it("puts the rows above the frame with buffs on top, in combat too", function()
		local buffs, debuffs = BuffContainer(targetFrame), DebuffContainer(targetFrame)
		local shows = buffs._calls.Show

		ClientReturnsBarToFrame()
		env.inCombat = true
		targetFrame.buffsOnTop = true
		targetFrame:ConfigureAuraContainer()
		acm.tickAll(400)

		CheckPins(buffs, debuffs, true, -6)
		fw.eq(buffs._flowAnchorPoint, "BOTTOMLEFT")
		fw.eq(buffs._flowGrowth.v, AnchorUtil.FlowDirection.Up)
		fw.eq(debuffs._flowGrowth.v, AnchorUtil.FlowDirection.Up)
		assert(buffs._calls.Show > shows, "bounced without waiting for combat to end")
		assert(BarAnchor() == targetFrame, "the bar goes back to the client's spot")

		ClientHangsBarBelowFrame()
		assert(BarAnchor() == targetFrame, "and stays there")

		targetFrame.buffsOnTop = false
		targetFrame:ConfigureAuraContainer()

		CheckPins(buffs, debuffs, false, 9)
		fw.eq(buffs._flowGrowth.v, AnchorUtil.FlowDirection.Down)
	end)

	it("clears the threat number above the frame", function()
		local buffs, debuffs = BuffContainer(targetFrame), DebuffContainer(targetFrame)
		local indicator = targetFrame.threatNumericIndicator

		targetFrame.buffsOnTop = true
		targetFrame:ConfigureAuraContainer()
		indicator.Shown = true
		targetFrame:UpdateAuraContainerAnchors()

		CheckPins(buffs, debuffs, true, 12)

		local shows = buffs._calls.Show

		targetFrame:UpdateAuraContainerAnchors()
		acm.tickAll(400)
		fw.eq(buffs._calls.Show, shows, "nothing moved")

		local realHeight = indicator.GetHeight
		local secret = wow.markSecret({})

		indicator.GetHeight = function()
			return secret
		end

		local ok, err = pcall(function()
			targetFrame:UpdateAuraContainerAnchors()
			CheckPins(buffs, debuffs, true, -6)
		end)

		indicator.GetHeight = realHeight

		assert(ok, err)
	end)

	it("previews the rows above the frame with buffs on top", function()
		iconSlotContainer.SetGrowUp = function(row, enabled)
			realGrowUp(row, enabled)
			rows[row.Frame] = row
		end

		local ok, err = pcall(function()
			module:StartTesting()

			local debuffs = BarAnchor()
			local _, buffs = debuffs:GetPoint(1)

			CheckPins(buffs, debuffs, false, 9)

			targetFrame.buffsOnTop = true
			targetFrame:ConfigureAuraContainer()

			CheckPins(buffs, debuffs, true, -6)

			-- The preview rows are built once per frame, so they are found by the calls made on them.
			assert(rows[buffs] and rows[buffs].GrowUp, "a wrapped buff line carries on upwards")
			assert(rows[debuffs] and rows[debuffs].GrowUp, "and so does a debuff line")

			assert(BarAnchor() == targetFrame, "and the bar is left to the client")

			targetFrame.buffsOnTop = false
			targetFrame:ConfigureAuraContainer()

			assert(rows[buffs].GrowDown and not rows[buffs].GrowUp, "and it wraps downwards again after")
		end)

		iconSlotContainer.SetGrowUp = realGrowUp

		assert(ok, err)
	end)
end)

fw.describe("Target & Focus - the target rows beside target of target", function()
	fw.before_each(function()
		module:StopTesting()
		targetFrame.totShown = false
		Enable(true)

		module:Refresh()
		acm.tickAll(400)
	end)

	local it = CleanedUp(function()
		env.inCombat = false
		targetFrame.totShown = false
		targetFrame.TOT_AURA_ROW_WIDTH = nil
		Enable(false)
		module:Refresh()
	end)

	---@return number buffs, number debuffs
	local function PerLines()
		return DisplayBehind(BuffContainer(targetFrame)).PerLine, DisplayBehind(DebuffContainer(targetFrame)).PerLine
	end

	it("narrows both rows as it appears in combat, and widens them as it leaves", function()
		local buffs = BuffContainer(targetFrame)
		local wide, shows = buffs._flowMaxLineSize, buffs._calls.Show

		env.inCombat = true
		targetFrame.totShown = true
		targetFrame:ConfigureAuraContainer()
		acm.tickAll(400)

		local narrowBuffs, narrowDebuffs = PerLines()

		fw.eq(narrowBuffs, 4, "what fits 101 pixels at 21 each")
		fw.eq(narrowDebuffs, 4)
		assert(buffs._flowMaxLineSize < wide, "the engine was told")
		assert(buffs._calls.Show > shows, "and bounced without waiting for combat to end")

		targetFrame.totShown = false
		targetFrame:ConfigureAuraContainer()

		fw.eq((PerLines()), options.PerRow, "the player's own count is back")
	end)

	it("goes by the larger of the two sizes", function()
		local realOther, realMyBuffs, realMyDebuffs = options.OtherSize, options.MyBuffs, options.MyDebuffs

		-- Both filters off, so other people's icons are really on the lines being measured.
		options.OtherSize, options.MyBuffs, options.MyDebuffs = 30, false, false
		targetFrame.totShown = true

		local ok, err = pcall(function()
			module:Refresh()

			fw.eq((PerLines()), 3, "what fits 101 pixels at 30 each")

			for _, container in ipairs({ BuffContainer(targetFrame), DebuffContainer(targetFrame) }) do
				-- Three of the larger icon and their gaps, inside the frame's 101.
				assert(math.abs(container._flowMaxLineSize - 96) < 0.001,
					"a full line stays clear of target of target, got " .. container._flowMaxLineSize)
			end
		end)

		options.OtherSize, options.MyBuffs, options.MyDebuffs = realOther, realMyBuffs, realMyDebuffs

		assert(ok, err)
	end)

	it("bounces nothing when the answer has not moved", function()
		local buffs = BuffContainer(targetFrame)
		local shows = buffs._calls.Show

		targetFrame:ConfigureAuraContainer()
		targetFrame:UpdateAuraContainerAnchors()
		acm.tickAll(400)

		fw.eq(buffs._calls.Show, shows)
	end)

	it("goes by the frame's own width, and never below one icon", function()
		targetFrame.TOT_AURA_ROW_WIDTH = 10
		targetFrame.totShown = true
		targetFrame:UpdateAuraContainerAnchors()

		fw.eq((PerLines()), 1)
	end)

	it("keeps the player's count when the client will not say", function()
		local real = targetFrame.IsTargetOfTargetShown
		local secret = wow.markSecret({})

		targetFrame.IsTargetOfTargetShown = function()
			return secret
		end

		local ok, err = pcall(function()
			module:Refresh()
			fw.eq((PerLines()), options.PerRow)
		end)

		targetFrame.IsTargetOfTargetShown = real

		assert(ok, err)
	end)
end)

fw.describe("Target & Focus - the tracked buff list on an enemy target", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)
		options.Filtered = true
		env.enemies.target = nil

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("narrows a friendly target's buffs to the tracked list", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local filters = container._groups[FRIEND_BUFF_GROUP].candidateFilters

		assert(filters and filters.includeSpellIDs, "the row filters by spell id")
	end)

	fw.it("leaves the list off an enemy target, where it would reject every buff", function()
		env.enemies.target = true
		module:Refresh()

		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local buff = next(spells:BuildSpellMap())

		assert(acm.passesSpellIdFilters(container, ENEMY_BUFF_GROUP, { spellId = buff, isHelpful = true }),
			"a tracked buff on an enemy still shows")

		env.enemies.target = nil
		module:Refresh()
	end)

	fw.it("takes the list off when a duel turns the target hostile", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")

		env.enemies.target = true
		FireUnit("UNIT_FLAGS", "target")
		env.enemies.target = nil

		fw.is_nil(container._groups[FRIEND_BUFF_GROUP].candidateFilters, "the row drops the list it cannot use")
		module:Refresh()
	end)

	fw.it("ignores a flags change that leaves the target on the same side", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local setUnits = container._calls.SetUnit or 0

		FireUnit("UNIT_FLAGS", "target")

		fw.eq(container._calls.SetUnit or 0, setUnits, "a combat toggle re-reads nothing")
	end)
end)

fw.describe("Target & Focus - how the target rows stack", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("drops the cast bar under the lower of the two rows", function()
		ClientHangsBarBelowAuras()

		local debuffs = assert(DebuffContainer(targetFrame), "the target frame got a debuff row")
		local _, relativeTo = targetFrame.spellbar:GetPoint(1)

		assert(relativeTo == debuffs, "the bar follows the bottom row, so it cannot cover it")

		ClientHangsBarBelowFrame()
	end)

	fw.it("holds both rows to the corner they hang off", function()
		local buffs = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local debuffs = assert(DebuffContainer(targetFrame), "and a debuff row")

		-- A container sizes itself to its icons, so anything but the pinned corner drops the whole
		-- row the moment a second line appears.
		assert(buffs._flowAnchorPoint == "TOPLEFT",
			"every buff icon hangs off the row's own corner, got " .. tostring(buffs._flowAnchorPoint))
		assert(debuffs._flowAnchorPoint == "TOPLEFT",
			"and every debuff icon too, got " .. tostring(debuffs._flowAnchorPoint))
		assert(buffs:GetPoint(1) == "TOPLEFT" and debuffs:GetPoint(1) == "TOPLEFT",
			"and each row hangs by that same corner, got " .. tostring(buffs:GetPoint(1)))
	end)
end)

fw.describe("Target & Focus - which row sits nearest the frame", function()
	fw.before_each(function()
		module:StopTesting()
		env.enemies.target = nil
		Enable(true)
		module:Refresh()
		acm.tickAll(400)
		ResetFills()
	end)

	local it = CleanedUp(function()
		module:StopTesting()
		env.enemies.target = nil
		env.missingUnits.target = nil
		env.inCombat = false
		targetFrame.buffsOnTop = nil
		Enable(false)
		module:Refresh()
		targetFrame.spellbar.layoutAspect = nil
		ClientHangsBarBelowFrame()
	end)

	---@return table buffs, table debuffs
	local function LiveRows()
		return BuffContainer(targetFrame), DebuffContainer(targetFrame)
	end

	---The two preview rows, told apart by what they were filled with.
	---@return table buffs, table debuffs
	local function PreviewRows()
		local buffs, debuffs

		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == targetFrame then
				if Includes(fill.Spells, testSpells.FrameAuras.Debuffs[1]) then
					debuffs = fill.Frame
				else
					buffs = fill.Frame
				end
			end
		end

		return assert(buffs, "a buff row is previewed"), assert(debuffs, "and a debuff row")
	end

	---Runs the body with the two rows refusing an anchor cycle, as the client does.
	---@param body fun()
	---@return number pins How many anchors the two rows were given.
	local function RefusingCycles(body)
		local buffs, debuffs = LiveRows()
		local real = {}
		local pins = 0

		for _, row in ipairs({ buffs, debuffs }) do
			real[row] = row.SetPoint
			row.SetPoint = function(self, point, relativeTo, ...)
				local above = relativeTo

				while above do
					assert(above ~= self, "SetPoint would make an anchor cycle")
					above = above.GetPoint and select(2, above:GetPoint(1)) or nil
				end

				pins = pins + 1

				return real[self](self, point, relativeTo, ...)
			end
		end

		local ok, err = pcall(body)

		for row, setPoint in pairs(real) do
			row.SetPoint = setPoint
		end

		assert(ok, err)

		return pins
	end

	it("puts the buffs there on a friend and the debuffs on an enemy", function()
		local buffs, debuffs = LiveRows()

		CheckPins(buffs, debuffs, false, 9)

		env.enemies.target = true
		module:Refresh()
		CheckPins(debuffs, buffs, false, 9)

		targetFrame.buffsOnTop = true
		targetFrame:ConfigureAuraContainer()
		CheckPins(debuffs, buffs, true, -6)
	end)

	it("orders a unit the client will not describe as an enemy", function()
		local buffs, debuffs = LiveRows()
		local secret = wow.markSecret({})

		WithAnswers(secret, secret, secret, function()
			CheckPins(debuffs, buffs, false, 9)
		end)
	end)

	it("swaps both ways in combat without an anchor cycle", function()
		local buffs, debuffs = LiveRows()

		env.inCombat = true

		RefusingCycles(function()
			env.enemies.target = true
			Fire("PLAYER_TARGET_CHANGED")
			CheckPins(debuffs, buffs, false, 9)

			env.enemies.target = nil
			Fire("PLAYER_TARGET_CHANGED")
			CheckPins(buffs, debuffs, false, 9)
		end)
	end)

	it("moves nothing on a change of target that keeps the order", function()
		fw.eq(RefusingCycles(function()
			Fire("PLAYER_TARGET_CHANGED")
		end), 0)
	end)

	it("takes the cast bar along, by an event or with none", function()
		local buffs, debuffs = LiveRows()

		---@param row table
		local function CheckBar(row)
			local point, relativeTo, relativePoint, _, y = targetFrame.spellbar:GetPoint(1)

			assert(relativeTo == row, "the bar hangs off the outer row")
			fw.eq(point, "TOPLEFT")
			fw.eq(relativePoint, "BOTTOMLEFT")
			fw.eq(y, -5, "with no gap of its own")
		end

		ClientHangsBarBelowAuras()
		CheckBar(debuffs)

		env.inCombat = true
		env.enemies.target = true
		FireUnit("UNIT_FLAGS", "player")
		CheckPins(debuffs, buffs, false, 9)
		CheckBar(buffs)

		env.enemies.target = nil
		acm.tickAll(1)
		CheckPins(buffs, debuffs, false, 9)
		CheckBar(debuffs)
	end)

	it("previews the order of the unit on the frame, and an enemy's with none", function()
		module:StartTesting()

		local buffs, debuffs = PreviewRows()

		CheckPins(buffs, debuffs, false, 9)

		env.enemies.target = true
		Fire("PLAYER_TARGET_CHANGED")
		CheckPins(debuffs, buffs, false, 9)

		env.enemies.target = nil
		Fire("PLAYER_TARGET_CHANGED")
		CheckPins(buffs, debuffs, false, 9)

		env.missingUnits.target = true
		module:Refresh()
		CheckPins(debuffs, buffs, false, 9)
	end)

	it("hangs the cast bar off the preview's outer row", function()
		env.enemies.target = true
		module:StartTesting()

		local buffs = PreviewRows()
		local _, relativeTo = targetFrame.spellbar:GetPoint(1)

		assert(relativeTo == buffs, "the preview buffs are the outer row on an enemy")
	end)
end)

fw.describe("Target & Focus - how big the count on the target row is", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("draws it at the row's own share of the icon, like the group rows do", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local ratio = StackRatioOn(container, FRIEND_BUFF_GROUP)

		assert(ratio and ratio > SHARED_STACK_RATIO,
			"these icons are small enough to need their own ratio too, got " .. tostring(ratio))
	end)

	fw.it("scales the text by the target row's own setting, not a group row's", function()
		options.FontScale = 1.5
		frameOptions.Buffs.FontScale = 0.5

		module:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(BuffContainer(targetFrame)), "the target frame got a row")

		fw.eq(display.Style.FontScale, 1.5, "the target row follows its own text size")

		options.FontScale = 1
		frameOptions.Buffs.FontScale = 1
	end)
end)

fw.describe("Target & Focus - the target preview rows", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)
		options.PurgeGlow = false

		module:Refresh()
		acm.tickAll(400)
		ResetFills()
	end)

	fw.it("previews the text at the target row's own size", function()
		options.FontScale = 1.5
		frameOptions.Buffs.FontScale = 0.5

		module:StartTesting()

		local target

		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == targetFrame then
				target = fill
			end
		end

		assert(target, "the target frame previews something")
		fw.eq(target.FontScale, 1.5, "the stand-in icons follow the target row's own slider")

		module:StopTesting()
		options.FontScale = 1
		frameOptions.Buffs.FontScale = 1
	end)

	fw.it("draws the whole icon budget, wrapped at the icons per row", function()
		options.MaxIcons = 10
		options.PerRow = 4

		module:StartTesting()

		local row = assert(RowOn(targetFrame), "the target frame got a preview row")

		assert(row:GetUsedSlotCount() == 10,
			"the budget above the line width still draws every icon, got " .. row:GetUsedSlotCount())
		assert(LinesIn(row) == 3, "and wraps them four to a line, got " .. LinesIn(row))

		module:StopTesting()
		options.MaxIcons = 6
		options.PerRow = 6
	end)

	fw.it("hangs every line off the left, the edge both live rows grow from", function()
		options.MaxIcons = 10
		options.PerRow = 4

		module:StartTesting()

		local row = assert(RowOn(targetFrame), "the target frame got a preview row")
		local starts = StartsIn(row, false)
		local _, _, _, firstX = row.Slots[1].Frame:GetPoint(1)

		assert(#starts == 3, "the budget wrapped onto three lines, got " .. #starts)
		assert(math.abs(starts[1] - starts[2]) < 0.001 and math.abs(starts[2] - starts[3]) < 0.001,
			"every line starts on the same edge, got " .. Listed(starts))
		assert(math.abs(firstX - row.Slots[1].DrawnSize / 2 - starts[1]) < 0.001, "and slot 1 is the icon on it, got " .. firstX)

		module:StopTesting()
		options.MaxIcons = 6
		options.PerRow = 6
	end)

	---The preview row on the target frame that was handed a given spell, so the buff row can be
	---told from the debuff row beside it.
	---@param spellId number
	---@return IconSlotContainer?
	local function TargetRowWith(spellId)
		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == targetFrame and Includes(fill.Spells, spellId) then
				return fill.Container
			end
		end

		return nil
	end

	fw.it("lights one buff that does not lead the row, inside the budget", function()
		options.MaxIcons = 9
		options.PerRow = 9
		options.PurgeGlow = true

		module:StartTesting()

		local buffs = assert(TargetRowWith(testSpells.FrameAuras.Purgeable),
			"the buff row holds a purgeable buff")
		local lit

		for _, fill in ipairs(fills) do
			if fill.Glow and fill.Frame:GetParent() == targetFrame then
				lit = fill
			end
		end

		fw.eq(lit and lit.StartSlot, 2, "one icon in, so nothing suggests an order")

		assert(buffs:GetUsedSlotCount() == 9,
			"the row ends on the icon the slider promised, got " .. buffs:GetUsedSlotCount())

		module:StopTesting()
		options.PurgeGlow = false
		options.MaxIcons = 6
		options.PerRow = 6
	end)
end)

fw.describe("Target & Focus - handing the target frame back", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(false)
		module:Refresh()

		blizzardAuras:Reset()
		ClientHangsBarBelowFrame()
	end)

	fw.it("hides the client's rows and leaves them running while ours are up", function()
		Enable(true)
		module:Refresh()

		assert(blizzardAuras._alpha == 0, "nothing of the client's is seen")
		assert(blizzardAuras:IsEnabled() and blizzardAuras:IsShown(),
			"but it keeps counting rows, which is what places the cast bar")
		assert(blizzardAuras._maxBuffs == BLIZZARD_MAX_BUFFS, "its buff count is left alone")
		assert(blizzardAuras._maxDebuffs == BLIZZARD_MAX_DEBUFFS, "so is its debuff count")
		assert(blizzardAuras._unit == "target", "and so is the unit it was pointed at")
	end)

	fw.it("shows them again the moment the rows are switched off", function()
		Enable(true)
		module:Refresh()
		Enable(false)
		module:Refresh()

		assert(blizzardAuras._alpha == 1, "on this pass rather than on the next target change")
	end)

	fw.it("leaves a container alone that it never took over", function()
		blizzardAuras._alpha = 0.5

		module:Refresh()

		assert(blizzardAuras._alpha == 0.5, "whatever another addon set stays")
	end)

	fw.it("puts the cast bar back under the client's rows", function()
		local bar = targetFrame.spellbar

		Enable(true)
		module:Refresh()
		ClientHangsBarBelowAuras()

		local _, followed = bar:GetPoint(1)

		assert(followed == DebuffContainer(targetFrame), "the bar follows the rows while they are up")

		-- A second pass over a bar this module has already moved must not remember our own anchor.
		module:Refresh()

		Enable(false)
		module:Refresh()

		local point, relativeTo, relativePoint, x, y = bar:GetPoint(1)

		assert(bar:GetNumPoints() == 1, "one anchor, not the row's left sitting under the client's")
		assert(relativeTo == blizzardAuras, "hung off the client's rows again")
		assert(point == "TOPLEFT" and relativePoint == "BOTTOMLEFT" and x == 18 and y == -10,
			"at the client's own offset")
	end)
end)

fw.describe("Target & Focus - the target rows on a target switch", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("re-reads both rows mid-fight, since the token never changes", function()
		local buffs = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local debuffs = assert(DebuffContainer(targetFrame), "and a debuff row")
		local buffSetUnits, buffShows = buffs._calls.SetUnit or 0, buffs._calls.Show or 0
		local debuffSetUnits, debuffShows = debuffs._calls.SetUnit or 0, debuffs._calls.Show or 0

		env.inCombat = true
		Fire("PLAYER_TARGET_CHANGED")
		env.inCombat = false

		Enable(false)
		module:Refresh()

		assert((buffs._calls.SetUnit or 0) > buffSetUnits and (buffs._calls.Show or 0) > buffShows,
			"the buff row kept the last target's auras")
		assert((debuffs._calls.SetUnit or 0) > debuffSetUnits and (debuffs._calls.Show or 0) > debuffShows,
			"and so did the debuff row")
	end)
end)

fw.describe("Target & Focus - the target row when the client will not say what the target is", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)
		options.MyDebuffs = true
		env.enemies.target = nil

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("narrows the debuff row by the caster on a target the player cannot help", function()
		env.enemies.target = true
		module:Refresh()

		local debuffs = assert(DebuffContainer(targetFrame), "the target frame got a debuff row")
		local filters = debuffs._groups[TARGET_DEBUFF_GROUP].candidateFilters

		env.enemies.target = nil

		assert(filters and filters.isFromPlayerOrPlayerPet == true,
			"the my-debuffs switch bites on a unit the player cannot help")
	end)

	fw.it("narrows it by nothing at all when the client answers secretly", function()
		local realCanAssist = _G.UnitCanAssist
		-- An arena keeps this secret for the whole match, and a row that read it would take the
		-- handler drawing it down with it.
		local secret = wow.markSecret({})

		_G.UnitCanAssist = function()
			return secret
		end

		local ok, err = pcall(function()
			module:Refresh()

			local debuffs = assert(DebuffContainer(targetFrame), "the target frame got a debuff row")

			assert(debuffs._groups[TARGET_DEBUFF_GROUP].candidateFilters == nil,
				"an unreadable answer is not a no, so the caster switch stays out of it")
		end)

		_G.UnitCanAssist = realCanAssist
		Enable(false)
		module:Refresh()

		assert(ok, err)
	end)
end)

fw.describe("Target & Focus - standing apart from Frame Auras", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(false)
		module:Refresh()

		frameOptions.Buffs.Enabled = false
		frameOptions.Debuffs.Enabled = false
		frameOptions.ClassBuff.Enabled = false

		for place in pairs(frameOptions.Enabled) do
			frameOptions.Enabled[place] = false
		end

		frameModule:Refresh()
		blizzardAuras:Reset()
		ResetFills()
	end)

	local it = CleanedUp(function()
		module:StopTesting()
		Enable(false)
		module:Refresh()
	end)

	it("draws with every Frame Auras part switched off", function()
		Enable(true)
		module:Refresh()

		fw.eq(blizzardAuras._alpha, 0, "the rows took the frame over")
		fw.eq((Budgets()), options.MaxIcons, "and the buff row is open")
	end)

	it("is not started, refreshed, or previewed by Frame Auras", function()
		Enable(true)

		frameModule:Refresh()
		frameModule:StartTesting()

		local previewed = RowOn(targetFrame)
		local alpha = blizzardAuras._alpha

		frameModule:StopTesting()

		fw.eq(alpha, 1, "the client's rows are left alone")
		assert(not previewed or previewed:GetUsedSlotCount() == 0, "and nothing is previewed there")
	end)

	it("previews only once it is switched on somewhere", function()
		module:StartTesting()

		fw.eq(#fills, 0, "switched off everywhere, it shows nothing")

		options.Enabled.Arena = true
		module:Refresh()

		assert(#fills > 0, "switched on for arenas, the preview shows out in the world")

		module:StopTesting()

		fw.eq(blizzardAuras._alpha, 1, "while the live rows stay off out here")
	end)
end)

-- With no aura container of its own, so the cast bar has only the frame to fall back on.
local focusFrame = _G.CreateFrame("Frame", "FocusFrame", _G.UIParent)

focusFrame.spellbar = _G.CreateFrame("Frame", nil, focusFrame)
focusFrame.spellbar.HasAnyForbiddenAspects = function()
	return true
end
focusFrame.spellbar:SetPoint("TOPLEFT", focusFrame, "BOTTOMLEFT", wow.markSecret({}), 0)

local plainSetPoint = focusFrame.spellbar.SetPoint

focusFrame.spellbar.SetPoint = function(self, ...)
	for index = 1, select("#", ...) do
		assert(not issecretvalue((select(index, ...))), "SetPoint refuses a secret value")
	end

	return plainSetPoint(self, ...)
end

fw.describe("Target & Focus - the focus frame", function()
	fw.before_each(function()
		_G.FocusFrame = focusFrame
		module:StopTesting()
		env.enemies.focus = nil
		Enable(true)

		module:Refresh()
		acm.tickAll(400)
	end)

	local it = CleanedUp(function()
		env.enemies.focus = nil
		focusFrame.smallSize, focusFrame.haveToT = nil, nil
		Enable(false)
		module:Refresh()
	end)

	it("gets both rows, and re-reads them when the focus changes", function()
		local buffs = assert(BuffContainer(focusFrame), "the focus frame got a buff row")

		assert(DebuffContainer(focusFrame), "and a debuff row")

		local shows = buffs._calls.Show or 0

		env.enemies.focus = true
		Fire("PLAYER_FOCUS_CHANGED")

		fw.eq(buffs._groups[FRIEND_BUFF_GROUP].maxFrameCount, 0, "the new focus moved the budget")
		assert((buffs._calls.Show or 0) > shows, "and the row was re-read")
	end)

	it("hands an unreadable cast bar back to the client's spot by the frame", function()
		local bar = focusFrame.spellbar

		local _, taken = bar:GetPoint(1)

		assert(taken == DebuffContainer(focusFrame), "the rows took the bar")

		Enable(false)
		module:Refresh()

		local point, relativeTo, relativePoint, x, y = bar:GetPoint(1)

		assert(relativeTo == focusFrame, "anchored to the frame, not to nothing")
		assert(point == "TOPLEFT" and relativePoint == "BOTTOMLEFT" and x == 43 and y == 5,
			"at the client's own offsets, got " .. x .. ", " .. y)
	end)
end)

fw.describe("Target & Focus - icons shaped like the game's own", function()
	fw.it("keeps the live and the preview rows whole and square", function()
		module:StopTesting()
		Enable(true)
		options.PurgeGlow = true
		module:Refresh()
		acm.tickAll(400)

		for _, container in ipairs({ BuffContainer(targetFrame), DebuffContainer(targetFrame) }) do
			local display = assert(DisplayBehind(container), "the row has a display")
			local widgets = assert(select(2, next(display.ButtonWidgets)), "and buttons")

			fw.eq(table.concat(widgets.Icon._lastArgs.SetTexCoord, ","), "0,1,0,1", "live art is whole")
			assert(widgets.CornersRounded == false, "and square, with the purge glow on")
		end

		ResetFills()
		module:StartTesting()

		local rows = 0

		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == targetFrame then
				rows = rows + 1
				assert(fill.Container.StockIcons == true, "the preview promises the same icons")
			end
		end

		assert(rows >= 2, "both rows were previewed, got " .. rows)

		module:StopTesting()
		options.PurgeGlow = false
	end)
end)

fw.describe("Target & Focus - the ring on the debuffs", function()
	fw.before_each(function()
		module:StopTesting()
		Enable(true)
		options.PurgeGlow = false
		module:Refresh()
		acm.tickAll(400)
		ResetFills()
	end)

	local it = CleanedUp(function()
		module:StopTesting()
		Enable(false)
		module:Refresh()
	end)

	it("goes round every live debuff in the game's own colours, a typeless one included", function()
		local groups = DebuffContainer(targetFrame)._groups

		for _, key in ipairs({ TARGET_DEBUFF_GROUP, OTHER_DEBUFF_GROUP }) do
			local args = assert(groups[key].buttons[1]._lastArgs.AddDispelTypeTexture, key .. " is ringed")

			assert(args[2].showWithoutDispelType == true, key .. " rings a debuff with no type")
			fw.is_nil(args[2].customDispelColorMap, key .. " leaves the colours to the game")
		end
	end)

	it("stays off the live buffs", function()
		for _, key in ipairs({ FRIEND_BUFF_GROUP, FRIEND_OTHER_BUFF_GROUP }) do
			fw.is_nil(BuffButton(key)._calls.AddDispelTypeTexture, key .. " registers nothing")
		end

		for _, key in ipairs({ ENEMY_BUFF_GROUP, ENEMY_OTHER_BUFF_GROUP }) do
			local calls = BuffButton(key)._calls
			local before = calls.AddDispelTypeTexture or 0

			options.PurgeGlow = true
			module:Refresh()
			fw.eq(calls.AddDispelTypeTexture, before + 1, key .. " registers its glow alone")

			options.PurgeGlow = false
			module:Refresh()
			fw.eq(calls.AddDispelTypeTexture, before + 1, key .. " registers nothing without it")
		end
	end)

	it("shows on the preview debuffs and not on the preview buffs", function()
		module:StartTesting()

		local ringed, plain = 0, 0

		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == targetFrame then
				local isDebuffs = Includes(fill.Spells, testSpells.FrameAuras.Debuffs[1])

				for index = 1, fill.Container.Count do
					local border = fill.Container.Slots[index].Container.Border

					if isDebuffs then
						local color = testSpells.FrameAuras.DispelColors[
							fill.Spells[(index - 1) % #fill.Spells + 1]]
						local args = border._lastArgs.SetVertexColor

						assert(border:IsShown(), "debuff " .. index .. " is ringed")
						assert(args[1] == color.r and args[2] == color.g and args[3] == color.b,
							"debuff " .. index .. " takes its type's colour")
						ringed = ringed + 1
					else
						assert(not border:IsShown(), "buff " .. index .. " is not ringed")
						plain = plain + 1
					end
				end
			end
		end

		assert(ringed > 0 and plain > 0, "both rows were looked at")
	end)
end)

fw.describe("Target & Focus - your own auras and other people's", function()
	local realUnitIsUnit = _G.UnitIsUnit

	---@param same any What the client answers when asked whether the target is the player.
	local function TargetIsPlayer(same)
		_G.UnitIsUnit = function()
			return same
		end
	end

	---@param container table
	---@param groupKey string
	---@return number
	local function DrawnSize(container, groupKey)
		return container._groups[groupKey].buttons[1]:GetWidth()
	end

	---@param actual number
	---@param expected number
	---@param message string
	local function Near(actual, expected, message)
		assert(math.abs(actual - expected) < 0.001, message .. ", got " .. tostring(actual))
	end

	---@param groupKey string
	---@return number
	local function Budget(groupKey)
		return (BuffContainer(targetFrame)._groups[groupKey]
			or DebuffContainer(targetFrame)._groups[groupKey]).maxFrameCount
	end

	---@param groupKey string
	---@return string
	local function Filter(groupKey)
		return (BuffContainer(targetFrame)._groups[groupKey]
			or DebuffContainer(targetFrame)._groups[groupKey]).filterString
	end

	---@param base string
	---@return string
	local function Canonical(base)
		return env.addon.Core.AuraFilters:Canonical(base)
	end

	fw.before_each(function()
		module:StopTesting()
		env.enemies.target = nil
		Enable(true)
		options.Size = 24
		options.OtherSize = 18
		options.MaxIcons = 6
		options.PerRow = 6
		options.PurgeGlow = false
		options.Filtered = false

		module:Refresh()
		acm.tickAll(400)
		ResetFills()
	end)

	local it = CleanedUp(function()
		module:StopTesting()
		_G.UnitIsUnit = realUnitIsUnit
		env.enemies.target = nil
		env.phased.target = nil
		env.inCombat = false
		options.Size = dbDefaults.Modules.TargetFocusAuras.Size
		options.OtherSize = dbDefaults.Modules.TargetFocusAuras.OtherSize
		options.MyBuffs = false
		options.MyDebuffs = false
		Enable(false)
		module:Refresh()
	end)

	it("splits every row with opposite filters", function()
		for _, pair in ipairs({
			{ FRIEND_BUFF_GROUP, FRIEND_OTHER_BUFF_GROUP, "HELPFUL" },
			{ ENEMY_BUFF_GROUP, ENEMY_OTHER_BUFF_GROUP, "HELPFUL" },
			{ TARGET_DEBUFF_GROUP, OTHER_DEBUFF_GROUP, "HARMFUL" },
		}) do
			fw.eq(Filter(pair[1]), Canonical(pair[3] .. "|PLAYER"), pair[1] .. " takes what you cast")
			fw.eq(Filter(pair[2]), Canonical(pair[3] .. "|!PLAYER"), pair[2] .. " takes the rest")
		end
	end)

	it("puts yours first", function()
		for container, pair in pairs({
			[BuffContainer(targetFrame)] = { FRIEND_BUFF_GROUP, FRIEND_OTHER_BUFF_GROUP },
			[DebuffContainer(targetFrame)] = { TARGET_DEBUFF_GROUP, OTHER_DEBUFF_GROUP },
		}) do
			local places = {}

			for index, group in ipairs(DisplayBehind(container).Groups) do
				places[group.Key] = index
			end

			assert(places[pair[1]] < places[pair[2]], pair[1] .. " leads")
		end
	end)

	it("draws the two at the two sizes, and follows both settings", function()
		---@param mine number
		---@param others number
		local function CheckSizes(mine, others)
			local buffs, debuffs = BuffContainer(targetFrame), DebuffContainer(targetFrame)

			Near(DrawnSize(buffs, FRIEND_BUFF_GROUP), mine, "your buffs on a friend")
			Near(DrawnSize(buffs, ENEMY_BUFF_GROUP), mine, "your buffs on an enemy")
			Near(DrawnSize(debuffs, TARGET_DEBUFF_GROUP), mine, "your debuffs")
			Near(DrawnSize(buffs, FRIEND_OTHER_BUFF_GROUP), others, "other buffs on a friend")
			Near(DrawnSize(buffs, ENEMY_OTHER_BUFF_GROUP), others, "other buffs on an enemy")
			Near(DrawnSize(debuffs, OTHER_DEBUFF_GROUP), others, "other debuffs")
		end

		CheckSizes(24, 18)

		options.OtherSize = 30
		module:Refresh()
		CheckSizes(24, 30)

		options.Size = 36
		module:Refresh()
		CheckSizes(36, 30)
	end)

	it("falls back to the game's own size for a profile without the second one", function()
		options.OtherSize = nil
		module:Refresh()

		Near(DrawnSize(BuffContainer(targetFrame), FRIEND_BUFF_GROUP), 24, "the saved size stays")
		Near(DrawnSize(BuffContainer(targetFrame), FRIEND_OTHER_BUFF_GROUP), 17, "and the rest take 17")

		module:StartTesting()
		Near(assert(RowOn(targetFrame)).Size, 17, "in the preview too")
	end)

	it("opens both groups of one side and moves them together", function()
		---@param friend number
		---@param enemy number
		local function CheckBudgets(friend, enemy)
			fw.eq(Budget(FRIEND_BUFF_GROUP), friend, "yours on a friend")
			fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), friend, "others' on a friend")
			fw.eq(Budget(ENEMY_BUFF_GROUP), enemy, "yours on an enemy")
			fw.eq(Budget(ENEMY_OTHER_BUFF_GROUP), enemy, "others' on an enemy")
			fw.eq(Budget(TARGET_DEBUFF_GROUP), 6, "your debuffs stay open")
			fw.eq(Budget(OTHER_DEBUFF_GROUP), 6, "and so do the others'")
		end

		CheckBudgets(6, 0)

		env.inCombat = true
		env.enemies.target = true
		FireUnit("UNIT_FLAGS", "target")
		CheckBudgets(0, 6)

		env.enemies.target = nil
		Fire("PLAYER_TARGET_CHANGED")
		CheckBudgets(6, 0)
	end)

	it("draws every buff on the player at one size", function()
		TargetIsPlayer(true)
		env.inCombat = true
		Fire("PLAYER_TARGET_CHANGED")

		fw.eq(Filter(FRIEND_BUFF_GROUP), "HELPFUL", "one group takes them all")
		fw.eq(Budget(FRIEND_BUFF_GROUP), 6)
		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), 0, "and nothing is left to draw twice")
		fw.eq(Budget(ENEMY_BUFF_GROUP), 0)
		fw.eq(Budget(ENEMY_OTHER_BUFF_GROUP), 0)
		fw.eq(Budget(OTHER_DEBUFF_GROUP), 6, "the debuffs keep their two sizes")

		TargetIsPlayer(false)
		Fire("PLAYER_TARGET_CHANGED")

		fw.eq(Filter(FRIEND_BUFF_GROUP), Canonical("HELPFUL|PLAYER"), "the next target splits again")
		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), 6)
	end)

	it("keeps the two sizes while the client will not say who the target is", function()
		TargetIsPlayer(wow.markSecret({}))
		module:Refresh()

		fw.eq(Filter(FRIEND_BUFF_GROUP), Canonical("HELPFUL|PLAYER"))
		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), 6)
	end)

	it("closes the other group while a row shows only yours", function()
		options.MyBuffs = true
		options.MyDebuffs = true
		module:Refresh()

		fw.eq(Budget(FRIEND_BUFF_GROUP), 6)
		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), 0, "my buffs on a friend")
		fw.eq(Budget(OTHER_DEBUFF_GROUP), 6, "a friend still shows every debuff")

		env.enemies.target = true
		module:Refresh()

		fw.eq(Budget(ENEMY_OTHER_BUFF_GROUP), 6, "an enemy still shows every buff")
		fw.eq(Budget(TARGET_DEBUFF_GROUP), 6)
		fw.eq(Budget(OTHER_DEBUFF_GROUP), 0, "my debuffs on an enemy")

		env.enemies.target = nil
		TargetIsPlayer(true)
		module:Refresh()

		fw.eq(Filter(FRIEND_BUFF_GROUP), Canonical("HELPFUL|PLAYER"), "my buffs still holds on yourself")
	end)

	---@param split boolean
	local function CheckSplit(split)
		fw.eq(Filter(FRIEND_BUFF_GROUP), split and Canonical("HELPFUL|PLAYER") or "HELPFUL")
		fw.eq(Filter(TARGET_DEBUFF_GROUP), split and Canonical("HARMFUL|PLAYER") or "HARMFUL")
		fw.eq(Budget(FRIEND_BUFF_GROUP), 6, "one buff group is always open")
		fw.eq(Budget(TARGET_DEBUFF_GROUP), 6, "and one debuff group")
		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), split and 6 or 0, "others' buffs")
		fw.eq(Budget(OTHER_DEBUFF_GROUP), split and 6 or 0, "others' debuffs")
		fw.eq(Budget(ENEMY_BUFF_GROUP), 0)
		fw.eq(Budget(ENEMY_OTHER_BUFF_GROUP), 0)
	end

	it("draws a unit out of sight from one group a row, so nothing doubles", function()
		env.phased.target = true
		env.inCombat = true
		Fire("PLAYER_TARGET_CHANGED")
		CheckSplit(false)

		env.phased.target = nil
		Fire("PLAYER_TARGET_CHANGED")
		CheckSplit(true)

		env.phased.target = true
		module:Refresh()
		CheckSplit(false)
	end)

	it("follows the target in and out of sight with no event to say so", function()
		local buffs, debuffs = BuffContainer(targetFrame), DebuffContainer(targetFrame)

		env.inCombat = true
		env.phased.target = true

		local buffShows, debuffShows = buffs._calls.Show, debuffs._calls.Show

		acm.tickAll(1)
		CheckSplit(false)
		assert(buffs._calls.Show > buffShows, "the buffs are re-read in combat")
		assert(debuffs._calls.Show > debuffShows, "and so are the debuffs")

		env.phased.target = nil
		acm.tickAll(1)
		CheckSplit(true)
	end)

	it("stops watching the target once it is switched off", function()
		Enable(false)
		module:Refresh()
		env.phased.target = true
		acm.tickAll(1)

		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), 6, "nothing moved while it was off")

		Enable(true)
		module:Refresh()
		CheckSplit(false)

		env.phased.target = nil
		acm.tickAll(1)
		CheckSplit(true)
	end)

	it("keeps to your own filter out of sight while a row shows only yours", function()
		options.MyBuffs = true
		env.phased.target = true
		module:Refresh()

		fw.eq(Filter(FRIEND_BUFF_GROUP), Canonical("HELPFUL|PLAYER"))
		fw.eq(Budget(FRIEND_OTHER_BUFF_GROUP), 0)
		fw.eq(Filter(TARGET_DEBUFF_GROUP), "HARMFUL", "the debuffs have no such filter on a friend")
		fw.eq(Budget(OTHER_DEBUFF_GROUP), 0)
	end)

	it("filters and lights both halves of a row alike", function()
		options.ShortBuffsOnly = true
		options.PurgeGlow = true
		module:Refresh()
		options.ShortBuffsOnly = false

		local container = BuffContainer(targetFrame)

		for _, key in ipairs({ FRIEND_OTHER_BUFF_GROUP, ENEMY_OTHER_BUFF_GROUP }) do
			local filters = container._groups[key].candidateFilters

			assert(filters and filters.maxDuration, key .. " takes the filter")
		end

		assert(GlowOn(container, ENEMY_OTHER_BUFF_GROUP):IsShown(), "an enemy's own buffs glow")
		assert(not GlowOn(container, FRIEND_OTHER_BUFF_GROUP):IsShown(), "a friend's never do")

		options.PurgeGlow = false
		module:Refresh()
		assert(not GlowOn(container, ENEMY_OTHER_BUFF_GROUP):IsShown(), "and the switch reaches them")
	end)

	it("previews both sizes inside the budget", function()
		---@return table<number, number> sizes
		local function SizesDrawn()
			local row = assert(RowOn(targetFrame), "the target frame got a preview row")
			local sizes = {}

			for index = 1, row.Count do
				if row.Slots[index].IsUsed then
					local size = math.floor(row.Slots[index].DrawnSize + 0.5)

					sizes[size] = (sizes[size] or 0) + 1
				end
			end

			fw.eq(row:GetUsedSlotCount(), options.MaxIcons, "no more than the slider promises")

			return sizes
		end

		options.MaxIcons = 5
		module:StartTesting()

		local sizes = SizesDrawn()

		fw.eq(sizes[24], 3)
		fw.eq(sizes[18], 2)

		options.OtherSize = 30
		module:Refresh()
		sizes = SizesDrawn()

		fw.eq(sizes[24], 3)
		fw.eq(sizes[30], 2)

		options.MaxIcons = 1
		module:Refresh()

		fw.eq(SizesDrawn()[24], 1, "a single icon is yours")
	end)
end)

-- The Frame Auras module: the buff whitelist it filters on, and the one thing it does to the
-- client outside its own frames, switching Blizzard's raid frame aura rows off while it draws
-- its own. A row is only handed back where this hid it, so a player who turned one off themselves
-- never has it switched on.

local fw = require("Framework")
local moduleEnv = require("ModuleEnv")
-- The sweep only moves on a frame of its own, so a test that waits on it has to pump it by hand.
local acm = require("AuraContainerMock")
-- For marking a value secret, which is how the client answers about units mid-loading-screen.
local wow = require("WowApi")

local env = moduleEnv.build()
local db = env.db

-- Written by SetCVar so a test can see what reached the client, and when nothing did. The store
-- behind it is real, so a value the module puts back can be read for what it actually is.
local cvarWrites = {}
local cvars = { raidFramesDisplayBuffs = "1", raidFramesDisplayDebuffs = "1" }

_G.SetCVar = function(name, value)
	cvars[name] = value
	cvarWrites[#cvarWrites + 1] = { Name = name, Value = value }
end

_G.GetCVar = function(name)
	return cvars[name]
end

-- The client's own "can I dispel this" classification, which the debuff row asks for by value. The
-- mock does not model AuraUtil, and the number itself is opaque to everything but the engine.
local DISPEL_TYPE = 2

_G.AuraUtil = { AuraUpdateChangedType = { Dispel = DISPEL_TYPE } }

-- The client's aura classification policies, as AuraContainerMock publishes them.
local PROCESS_AURA_POLICY = 1
local NO_PROCESS_POLICY = 0
-- The engine's default sort, which compares nothing the classification pass may leave unset.
local DEFAULT_SORT = 0

-- One of Blizzard's party member frames, which the rows collect through Core/Frames. The lookup
-- reads the globals by name and the mock's CreateFrame does not publish one, so it is set by hand.
local partyContainer = _G.CreateFrame("Frame", "CompactPartyFrame", _G.UIParent)
local memberFrame = _G.CreateFrame("Frame", "CompactPartyFrameMember1", partyContainer)
memberFrame.healthBar = _G.CreateFrame("Frame", nil, memberFrame)
memberFrame.unit = "party1"
memberFrame.GetAttribute = function(_, key)
	return key == "unit" and memberFrame.unit or nil
end

_G.CompactPartyFrame = partyContainer
_G.CompactPartyFrameMember1 = memberFrame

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
-- cast bar. Set up by hand for the same reason the party frame above is.
local targetFrame = _G.CreateFrame("Frame", "TargetFrame", _G.UIParent)

targetFrame.GetAuraContainer = function()
	return blizzardAuras
end

targetFrame.ConfigureAuraContainer = function() end
targetFrame.spellbar = _G.CreateFrame("Frame", nil, targetFrame)
targetFrame.spellbar:SetPoint(CASTBAR_HOME.Point, targetFrame, CASTBAR_HOME.RelativePoint,
	CASTBAR_HOME.X, CASTBAR_HOME.Y)

_G.TargetFrame = targetFrame

env.loadModule("src/Core/Display/Pixels.lua")
env.loadModule("src/Core/Auras/TrackedBuffs.lua")
env.loadModule("src/Core/Auras/ClassBuffs.lua")
env.loadModule("src/Modules/FrameAuras/Spells.lua")
env.loadModule("src/Modules/FrameAuras/PartyAuras.lua")
env.loadModule("src/Modules/FrameAuras/ClassBuff.lua")
env.loadModule("src/Modules/FrameAuras/TargetAuras.lua")
env.loadModule("src/Modules/FrameAuras/Module.lua")

local spells = env.addon.Modules.FrameAuras.Spells
local partyAuras = env.addon.Modules.FrameAuras.PartyAuras
local targetAuras = env.addon.Modules.FrameAuras.TargetAuras
-- Read before any describe switches it on, so the shipped answer is what gets asserted.
local TARGET_ROWS_SHIPPED = targetAuras.Available
local module = env.addon.Modules.FrameAurasModule
local testSpells = env.addon.Core.TestSpells
local trackedBuffs = env.addon.Core.TrackedBuffs
local classBuffs = env.addon.Core.ClassBuffs
local readableAuraIds = env.addon.Core.ReadableAuraIds
local options = db.Modules.FrameAuras
local dbDefaults = env.addon.Config.Defaults
local moduleUtil = env.addon.Utils.ModuleUtil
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

---The lowest curated buff id, picked by value so the assertions survive a change to the list.
---@return number
local function CuratedId()
	local lowest

	for spellId in pairs(trackedBuffs.ById) do
		if not lowest or spellId < lowest then
			lowest = spellId
		end
	end

	return assert(lowest, "the tracked buff list ships no spells")
end

local CURATED = CuratedId()
-- An id the curated list will never hold, for the hand-added cases.
local CUSTOM = 99000001
-- The second Lifebloom, which the client names after the spell it copies.
local FULL_BLOOM = 290754
-- Rejuvenation, which ships tracked, and its second rank on the 1.x client.
local REJUVENATION = 774
local REJUVENATION_RANK_2 = 1058
-- Power Word: Fortitude on the 1.x client, at its first rank and its third.
local FORTITUDE_RANK_1 = 1243
local FORTITUDE_RANK_3 = 1245
-- The 1.x client's build, where every rank of a spell has an id of its own.
local RANKED_BUILD = 16001
local RETAIL_BUILD = 120100
-- The aura groups the rows draw through. Boss and role auras lead the debuff row, then crowd
-- control, both drawn larger than the rest of it.
local PARTY_BUFF_GROUP = "FrameBuffs"
local DEBUFF_GROUP = "FrameDebuffs"
local DEBUFF_CROWD_CONTROL_GROUP = "FrameDebuffsCrowdControl"
local DEBUFF_DISPEL_GROUP = "FrameDebuffsDispel"
local DEBUFF_ROLE_GROUP = "FrameDebuffsRole"
-- What the front of the row is drawn at, as a share of the rest of it.
local LEAD_SCALE = 1.4
-- The cap each of the two groups at the front of the row carries, whatever the row's own budget
-- is.
local LEAD_MAX_ICONS = 3
-- The gap the rows ship with between one icon and the next, and the ends of the range the slider
-- behind it offers.
local ICON_SPACING = 1
local MIN_PADDING = 0
local MAX_PADDING = 5
-- What an icon falls back to only when its frame has never once been measured successfully.
local FALLBACK_ICON_SIZE = 30

local function ResetSpells()
	options.Spells.Disabled = {}
	options.Spells.Custom = {}
end

local function ResetCVars()
	for index = #cvarWrites, 1, -1 do
		cvarWrites[index] = nil
	end
end

---@param name string
---@return string? value The last value written for this cvar, or nil if it was never written.
local function LastWrite(name)
	local found

	for _, write in ipairs(cvarWrites) do
		if write.Name == name then
			found = write.Value
		end
	end

	return found
end

---What this character has hidden, as the module records it.
---@return table<string, string|false>
local function Held()
	return (db.FrameAuraCVars or {})[_G.UnitGUID("player")] or {}
end

---@param record table?
local function SetHeld(record)
	db.FrameAuraCVars = db.FrameAuraCVars or {}
	db.FrameAuraCVars[_G.UnitGUID("player")] = record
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

---Switches every part off, clears the record, and puts the client's two rows back on. The sides
---settle as handed back, so a first refresh is not simulated.
local function SettleCVars()
	env.inCombat = false
	Fire("PLAYER_REGEN_ENABLED")
	module:StopTesting()

	for key in pairs(options.Enabled) do
		options.Enabled[key] = true
	end

	options.Buffs.Enabled = false
	options.Debuffs.Enabled = false
	env.isRaid = false
	env.inInstance = false
	env.instanceType = "none"
	env.invalidateWorldState()
	partyAuras:Refresh()
	-- Lets the cvars count as loaded for every test after this.
	Fire("VARIABLES_LOADED")

	SetHeld({ Buffs = false, Debuffs = false })
	cvars.raidFramesDisplayBuffs = "1"
	cvars.raidFramesDisplayDebuffs = "1"
	ResetCVars()
end

---Moves the player and refreshes the party rows.
---@param instanceType string
---@param isRaid boolean
local function Zone(instanceType, isRaid)
	env.inInstance = instanceType ~= "none"
	env.instanceType = instanceType
	env.isRaid = isRaid
	env.invalidateWorldState()
	partyAuras:Refresh()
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

fw.describe("Frame Auras - the tracked buff list", function()
	fw.it("tracks every curated spell out of the box", function()
		ResetSpells()

		assert(spells:IsCurated(CURATED), "the sample id should be curated")
		assert(spells:IsTracked(CURATED), "a curated spell starts tracked")
		assert(not spells:IsTracked(CUSTOM), "an id nobody added is not tracked")
	end)

	fw.it("ships Full Bloom under a label of its own", function()
		ResetSpells()

		assert(spells:IsCurated(FULL_BLOOM), "Full Bloom ships tracked")
		assert(trackedBuffs.Names[FULL_BLOOM] == "Full Bloom",
			"and the list names it, because the client calls it Lifebloom")
	end)

	fw.it("switches a curated spell off without forgetting it", function()
		ResetSpells()
		spells:SetTracked(CURATED, false)

		assert(not spells:IsTracked(CURATED), "the spell is off")
		assert(options.Spells.Disabled[CURATED], "and the override says so")
		assert(options.Spells.Custom[CURATED] == nil, "a curated id never lands in Custom")
	end)

	fw.it("switching a curated spell back on clears the override rather than adding one", function()
		ResetSpells()
		spells:SetTracked(CURATED, false)
		spells:SetTracked(CURATED, true)

		assert(spells:IsTracked(CURATED), "the spell is back")
		assert(options.Spells.Disabled[CURATED] == nil, "and nothing is left saying otherwise")
		assert(options.Spells.Custom[CURATED] == nil, "a curated id never lands in Custom")
	end)

	fw.it("adds and forgets a hand-added spell", function()
		ResetSpells()
		spells:SetTracked(CUSTOM, true)

		assert(spells:IsTracked(CUSTOM), "the added spell is tracked")
		assert(options.Spells.Custom[CUSTOM], "and it is stored as a custom id")

		spells:Forget(CUSTOM)

		assert(not spells:IsTracked(CUSTOM), "forgetting drops it")
		assert(options.Spells.Custom[CUSTOM] == nil, "leaving nothing behind")
	end)

	fw.it("lists a hand-added spell in its own section", function()
		ResetSpells()
		spells:SetTracked(CUSTOM, true)

		local custom

		for _, group in ipairs(spells:SpellGroups()) do
			if group.Key == spells.CustomGroupKey then
				custom = group
			end
		end

		assert(custom, "there is always a custom section, even when empty")
		assert(custom.Ids[1] == CUSTOM, "and the added id is in it")
	end)

	fw.it("leaves out a curated spell the client lacks", function()
		ResetSpells()

		_G.C_Spell.DoesSpellExist = function(spellId)
			return spellId ~= FULL_BLOOM
		end

		local druid
		for _, group in ipairs(spells:SpellGroups()) do
			if group.Key == "DRUID" then
				druid = group
			end
		end

		_G.C_Spell.DoesSpellExist = nil

		assert(druid, "the druid section still exists")

		local hasFullBloom, hasRejuvenation = false, false
		for _, spellId in ipairs(druid.Ids) do
			hasFullBloom = hasFullBloom or spellId == FULL_BLOOM
			hasRejuvenation = hasRejuvenation or spellId == 774
		end

		assert(not hasFullBloom, "the client denies it exists")
		assert(hasRejuvenation, "another druid spell it does have is still listed")
	end)

	fw.it("leaves out a class none of whose spells exist", function()
		ResetSpells()

		local evokerIds = {}
		for _, group in ipairs(trackedBuffs.Groups) do
			if group.Class == "EVOKER" then
				for _, spellId in ipairs(group.Ids) do
					evokerIds[spellId] = true
				end
			end
		end

		_G.C_Spell.DoesSpellExist = function(spellId)
			return not evokerIds[spellId]
		end

		local groups = spells:SpellGroups()

		_G.C_Spell.DoesSpellExist = nil

		for _, group in ipairs(groups) do
			assert(group.Key ~= "EVOKER", "no evoker spell exists on this client")
		end

		assert(groups[#groups].Key == spells.CustomGroupKey, "the custom section is still last")
	end)

	fw.it("never hands the engine an empty spell-id map", function()
		ResetSpells()

		-- An empty map reads to the engine as "no ids required", which would match every buff on
		-- the unit rather than none of them, so both sets always carry something.
		for spellId in pairs(trackedBuffs.ById) do
			options.Spells.Disabled[spellId] = true
		end

		local pandemic, plain = spells:BuildSpellSets()

		assert(next(pandemic) ~= nil, "the glow set is never empty")
		assert(next(plain) ~= nil, "and neither is the plain one")

		ResetSpells()
	end)

	fw.it("puts a refresh-window spell in the glow set only while the glow is on", function()
		ResetSpells()

		local glowing = next(trackedBuffs.Pandemic)

		if not glowing then
			return
		end

		options.Buffs.PandemicGlow = true

		local pandemic = spells:BuildSpellSets()
		assert(pandemic[glowing], "the spell is in the glow set")

		options.Buffs.PandemicGlow = false

		local off, plain = spells:BuildSpellSets()
		assert(not off[glowing], "with the glow off it is not")
		assert(plain[glowing], "it draws through the plain group instead")

		options.Buffs.PandemicGlow = true
	end)
end)

---The spell maps the buff rows hand the engine, built on a client reporting `buildNumber`.
---@param buildNumber number
---@return table<number, boolean> map, table<number, boolean> plain
local function SpellMapsOn(buildNumber)
	wow.setBuildNumber(buildNumber)

	local ok, map, plain = pcall(function()
		local built = spells:BuildSpellMap()
		local _, plainSet = spells:BuildSpellSets()

		return built, plainSet
	end)

	wow.setBuildNumber(RETAIL_BUILD)
	assert(ok, map)

	return map, plain
end

fw.describe("Frame Auras - the ranks of a tracked buff", function()
	fw.it("lets every rank of a tracked spell through on the 1.x client", function()
		ResetSpells()
		spells:SetTracked(FORTITUDE_RANK_1, true)

		local map, plain = SpellMapsOn(RANKED_BUILD)

		ResetSpells()

		assert(map[REJUVENATION] and map[REJUVENATION_RANK_2], "a lower rank of a curated spell matches")
		assert(plain[REJUVENATION_RANK_2], "in the set the party rows draw from too")
		assert(map[FORTITUDE_RANK_3], "and a hand-added spell brings its other ranks with it")
	end)

	fw.it("matches only the id itself on retail", function()
		ResetSpells()
		spells:SetTracked(FORTITUDE_RANK_1, true)

		local map, plain = SpellMapsOn(RETAIL_BUILD)

		ResetSpells()

		assert(map[REJUVENATION] and not map[REJUVENATION_RANK_2], "retail has no ranks to add")
		assert(not plain[REJUVENATION_RANK_2], "in either set")
		assert(map[FORTITUDE_RANK_1] and not map[FORTITUDE_RANK_3], "a hand-added id stays exact")
	end)
end)

fw.describe("Frame Auras - the rank family of one spell", function()
	local spellRanks = env.addon.Core.SpellRanks

	fw.it("lists the family from any rank on the 1.x client", function()
		wow.setBuildNumber(RANKED_BUILD)

		local family = spellRanks:FamilyOf(REJUVENATION_RANK_2)

		wow.setBuildNumber(RETAIL_BUILD)

		assert(family and family[1] == REJUVENATION and #family > 2, "the whole family, lowest first")
	end)

	fw.it("is nil for an unknown spell and on retail", function()
		wow.setBuildNumber(RANKED_BUILD)

		local unknown = spellRanks:FamilyOf(1)

		wow.setBuildNumber(RETAIL_BUILD)

		assert(unknown == nil, "no family in the data")
		assert(spellRanks:FamilyOf(REJUVENATION) == nil, "retail has no ranks")
	end)
end)

fw.describe("Frame Auras - Blizzard's own aura rows", function()
	fw.it("reads and writes nothing before the variables load", function()
		-- Nothing has fired VARIABLES_LOADED yet in this file, so the cvars still hold another
		-- character's values. The frame is emptied so nothing is built for a later test to count.
		ResetCVars()
		memberFrame.unit = nil
		options.Buffs.Enabled = true
		partyAuras:Refresh()
		partyAuras:Refresh()

		local writes = #cvarWrites
		local showing = cvars.raidFramesDisplayBuffs

		options.Buffs.Enabled = false
		partyAuras:Refresh()
		memberFrame.unit = "party1"

		assert(writes == 0, "the cvar was written before the character's own had loaded")
		assert(showing == "1", "so the row is still showing")
	end)

	fw.it("settles both sides once the variables load", function()
		-- Both sides carry a legacy record. Buffs is live and Debuffs is off.
		memberFrame.unit = nil
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = false
		cvars.raidFramesDisplayBuffs = "1"
		cvars.raidFramesDisplayDebuffs = "0"
		SetHeld(nil)
		db.FrameAuraCVars.Buffs = "2"
		db.FrameAuraCVars.Debuffs = "1"
		partyAuras:Refresh()
		ResetCVars()

		Fire("VARIABLES_LOADED")

		local hidden = LastWrite("raidFramesDisplayBuffs")
		local recorded = Held().Buffs
		local legacyBuffs = db.FrameAuraCVars.Buffs
		local handed = LastWrite("raidFramesDisplayDebuffs")
		local cleared = Held().Debuffs
		local legacyDebuffs = db.FrameAuraCVars.Debuffs

		options.Buffs.Enabled = false
		partyAuras:Refresh()
		SetHeld(nil)
		cvars.raidFramesDisplayBuffs = "1"
		cvars.raidFramesDisplayDebuffs = "1"
		memberFrame.unit = "party1"

		assert(hidden == "0", "the live side is hidden at the load")
		assert(recorded == "1", "and records the character's value, got " .. tostring(recorded))
		assert(legacyBuffs == nil, "a legacy value for a row that was showing is dropped")
		assert(handed == "1", "an off side with a claimed record is handed back")
		assert(cleared == false, "and its record is cleared")
		assert(legacyDebuffs == nil, "the legacy key is gone once claimed")
	end)

	fw.it("does nothing for a character the client cannot name", function()
		SettleCVars()
		db.FrameAuraCVars = {}

		local real = _G.UnitGUID

		_G.UnitGUID = function()
			return nil
		end

		options.Buffs.Enabled = true
		partyAuras:Refresh()
		FireUnit("CVAR_UPDATE", "raidFramesDisplayBuffs")

		local writes = #cvarWrites
		local keys = next(db.FrameAuraCVars)

		_G.UnitGUID = real
		options.Buffs.Enabled = false
		partyAuras:Refresh()
		SetHeld(nil)

		assert(writes == 0, "a row was hidden for a character nothing could be recorded against")
		assert(keys == nil, "and a record was kept for it")
	end)

	fw.it("keeps one character's record out of another's release", function()
		wow.setUnitGUID("player", "Player-A")
		SettleCVars()
		memberFrame.unit = nil
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		assert(Held().Buffs == "1", "the first character took the row")

		wow.setUnitGUID("player", "Player-B")
		-- The second character hid the row themselves.
		cvars.raidFramesDisplayBuffs = "0"
		ResetCVars()
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		local owed = db.FrameAuraCVars["Player-A"].Buffs
		local writes = #cvarWrites
		local gained = db.FrameAuraCVars["Player-B"]

		memberFrame.unit = "party1"
		wow.setUnitGUID("player", nil)
		db.FrameAuraCVars["Player-A"] = nil
		db.FrameAuraCVars["Player-B"] = nil
		cvars.raidFramesDisplayBuffs = "1"

		assert(owed == "1", "the first character's record was cleared, got " .. tostring(owed))
		assert(writes == 0, "a row the second character hid was given back")
		assert(gained == nil, "and a character that held nothing gained a record by releasing")
	end)

	fw.it("leaves the cvars alone for a side that was already off at login", function()
		SettleCVars()
		ResetCVars()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false

		partyAuras:Refresh()

		assert(#cvarWrites == 0, "an off side has never touched the setting, so it hands nothing back")
		assert(#env.containersForUnit("party1") == 0, "and nothing is built for a side nobody asked for")
	end)

	fw.it("switches Blizzard's row off when a side is enabled", function()
		SettleCVars()
		ResetCVars()
		options.Buffs.Enabled = true

		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayBuffs") == "0", "the buff row is switched off")
		assert(LastWrite("raidFramesDisplayDebuffs") == nil, "and the debuff row is left alone")
		assert(Held().Buffs == "1", "the value it found is what is held")
		-- The frames are reached through the compact-frame walk, so this is also what proves the
		-- walk found the party frame at all.
		assert(#env.containersForUnit("party1") == 1, "and the row itself reached the party frame")
	end)

	fw.it("writes nothing on a refresh that changed nothing", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		ResetCVars()
		partyAuras:Refresh()

		assert(#cvarWrites == 0, "a level-triggered refresh is not an edge")
	end)

	fw.it("writes nothing when the client already holds the value", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		-- What the client carries into a session that follows one with this side switched on.
		cvars.raidFramesDisplayBuffs = "0"
		ResetCVars()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local written = #cvarWrites

		-- The tests after this one build on the state a session with this side on leaves behind.
		cvars.raidFramesDisplayBuffs = "0"
		SetHeld(nil)

		assert(written == 0, "writing what the client holds rebuilds every raid frame for nothing")
	end)

	fw.it("takes the row again when the client reports one of the two cvars changing", function()
		SettleCVars()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		cvars.raidFramesDisplayBuffs = "1"
		cvars.raidFramesDisplayDebuffs = "1"
		Held().Buffs = false
		ResetCVars()
		FireUnit("CVAR_UPDATE", "somethingUnrelated")

		assert(#cvarWrites == 0, "a cvar this module does not own is none of its business")

		FireUnit("CVAR_UPDATE", "raidFramesDisplayBuffs")

		assert(LastWrite("raidFramesDisplayBuffs") == "0", "the buff row is hidden again")
		assert(Held().Buffs == "1", "and the value it had is recorded")
	end)

	fw.it("takes the row again on a refresh that finds it restored", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		cvars.raidFramesDisplayBuffs = "1"
		ResetCVars()
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayBuffs") == "0", "a refresh while live re-checks the row")
	end)

	fw.it("never writes a row that is already hidden when an event arrives", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		ResetCVars()
		env.inCombat = true
		FireUnit("CVAR_UPDATE", "raidFramesDisplayBuffs")
		partyAuras:Refresh()

		local queued = env.addon.Framework:HasPendingCombatWork()

		env.inCombat = false

		assert(#cvarWrites == 0, "a write makes the client rebuild the raid frames for nothing")
		assert(not queued, "and a no-op job was queued behind the fight")
	end)

	fw.it("listens for the cvars only while a side is live", function()
		SettleCVars()

		local function Listening()
			for _, frame in ipairs(acm.frames) do
				for _, event in ipairs({ "VARIABLES_LOADED", "CVAR_UPDATE" }) do
					if frame._events and frame._events[event] then
						return true
					end
				end
			end

			return false
		end

		assert(not Listening(), "both sides off registers nothing")

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		assert(Listening(), "a live side listens")

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(not Listening(), "and stops once none is live")
	end)

	fw.it("hands Blizzard's row back when a side is switched off", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		ResetCVars()
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayBuffs") == "1", "the row goes back to the client's default")
	end)

	fw.it("holds the flag from the switch going on until the hand-back reaches the client", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local taken = Held().Buffs

		env.inCombat = true

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		-- What a reload landing here would leave for the next login to hand back.
		local owed = Held().Buffs

		env.inCombat = false
		Fire("PLAYER_REGEN_ENABLED")

		local settled = Held().Buffs

		SetHeld(nil)
		cvars.raidFramesDisplayBuffs = "1"

		assert(taken == "1", "the switch going on records the row as taken, got " .. tostring(taken))
		assert(owed == "1", "it is still owed while the write waits on the fight, got " .. tostring(owed))
		assert(settled == false, "the write landing lets it go, got " .. tostring(settled))
	end)

	fw.it("never turns on a row the player had off, on a gate-off", function()
		SettleCVars()

		-- A player who had already turned Blizzard's debuffs off themselves.
		cvars.raidFramesDisplayDebuffs = "0"
		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayDebuffs") == nil, "a row already off is not ours to take")
		assert(Held().Debuffs == false, "and nothing is recorded for it")

		options.Enabled.Raid = false
		Zone("none", true)

		assert(LastWrite("raidFramesDisplayDebuffs") == nil, "the gate going off wrote to a row it never hid")
		assert(cvars.raidFramesDisplayDebuffs == "0", "so the player's own off stands")
		assert(Held().Debuffs == false, "and there is still nothing recorded")

		Zone("none", false)
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayDebuffs") == nil, "switching the side off wrote to it either")
		assert(cvars.raidFramesDisplayDebuffs == "0", "the player's own off stands there too")
	end)

	fw.it("gives back what it hid when the gate goes off", function()
		SettleCVars()

		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayDebuffs") == "0", "the row is hidden while it draws")
		assert(Held().Debuffs == "1", "and the value it had is held")

		options.Enabled.Raid = false
		Zone("none", true)

		assert(LastWrite("raidFramesDisplayDebuffs") == "1", "the gate going off hands the row back")
		assert(cvars.raidFramesDisplayDebuffs == "1", "and the client holds it")
		assert(Held().Debuffs == false, "and nothing is owed any more")
	end)

	fw.it("never takes the row over where it starts gated off", function()
		SettleCVars()

		options.Enabled.Raid = false
		Zone("none", true)
		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		assert(#cvarWrites == 0, "a gated-off module wrote to Blizzard's rows")
		assert(Held().Debuffs == false, "and recorded nothing")
	end)

	fw.it("gives back the value it found, not a constant", function()
		SettleCVars()

		cvars.raidFramesDisplayDebuffs = "2"
		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		assert(Held().Debuffs == "2", "the record holds what the client had")

		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(cvars.raidFramesDisplayDebuffs == "2", "the hand-back writes the record, not a literal")
	end)

	fw.it("leaves a row the player turned on when the side is switched off", function()
		SettleCVars()

		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		cvars.raidFramesDisplayDebuffs = "1"
		ResetCVars()

		options.Enabled.Raid = false
		Zone("none", true)

		assert(#cvarWrites == 0, "a row the player already turned on was written to")
		assert(Held().Debuffs == false, "and the record is cleared")
	end)

	fw.it("collapses an off and on inside one fight to nothing", function()
		SettleCVars()

		options.Debuffs.Enabled = true
		partyAuras:Refresh()
		ResetCVars()

		env.inCombat = true

		options.Enabled.Raid = false
		Zone("none", true)

		options.Enabled.Raid = true
		Zone("none", true)

		env.inCombat = false
		Fire("PLAYER_REGEN_ENABLED")

		assert(#cvarWrites == 0, "the churn inside the fight reached the client")
		assert(cvars.raidFramesDisplayDebuffs == "0", "the row stays ours")
		assert(Held().Debuffs == "1", "and the record stays")
	end)

	fw.it("releases after the fight", function()
		SettleCVars()

		options.Debuffs.Enabled = true
		partyAuras:Refresh()
		ResetCVars()

		env.inCombat = true

		options.Enabled.Raid = false
		Zone("none", true)

		assert(#cvarWrites == 0, "the client was written to mid-fight")

		env.inCombat = false
		Fire("PLAYER_REGEN_ENABLED")

		assert(LastWrite("raidFramesDisplayDebuffs") == "1", "the row comes back when the fight ends")
		assert(Held().Debuffs == false, "and the record is cleared")
	end)

	fw.it("tracks the two sides separately", function()
		SettleCVars()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		ResetCVars()
		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayDebuffs") == "0", "the debuff row is switched off")
		assert(LastWrite("raidFramesDisplayBuffs") == nil, "the buff side is untouched by it")

		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	fw.it("keeps the row hidden when a side goes off and back on inside one fight", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		env.inCombat = true

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		env.inCombat = false
		Fire("PLAYER_REGEN_ENABLED")

		local held = cvars.raidFramesDisplayBuffs

		options.Buffs.Enabled = false
		partyAuras:Refresh()
		SetHeld(nil)
		cvars.raidFramesDisplayBuffs = "1"

		assert(held == "0", "the hand-back queued behind the switch ran anyway, got " .. tostring(held))
	end)

	fw.it("hands the row back when a side ends a fight switched off", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		env.inCombat = true

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		env.inCombat = false
		Fire("PLAYER_REGEN_ENABLED")

		local held = cvars.raidFramesDisplayBuffs

		SetHeld(nil)
		cvars.raidFramesDisplayBuffs = "1"

		assert(held == "1", "a side that ends a fight switched off keeps the row, got " .. tostring(held))
	end)

	fw.it("hands the row back for a side that has been on since login", function()
		SettleCVars()

		-- What the last session left: the row hidden, and the record that owes it back.
		SetHeld({ Buffs = "1", Debuffs = false })
		cvars.raidFramesDisplayBuffs = "0"
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		assert(#cvarWrites == 0, "a row already ours is not written again")

		options.Enabled.Raid = false
		Zone("none", true)

		assert(LastWrite("raidFramesDisplayBuffs") == "1", "the recorded value comes back")
		assert(Held().Buffs == false, "and the record is cleared")
	end)

	fw.it("hides a row again when a record is held but the client shows it", function()
		SettleCVars()

		-- A stranded record, an options reset, or another character's cvar leave both drawing.
		SetHeld({ Buffs = "1", Debuffs = false })
		cvars.raidFramesDisplayBuffs = "1"
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		assert(LastWrite("raidFramesDisplayBuffs") == "0", "the row is hidden again")
		assert(Held().Buffs == "1", "and the value it found is held")
	end)

	fw.it("hands the row back long after a side was switched off and on in one fight", function()
		SettleCVars()
		options.Buffs.Enabled = true
		partyAuras:Refresh()

		env.inCombat = true

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		env.inCombat = false
		Fire("PLAYER_REGEN_ENABLED")

		-- Long after the fight, so the churn inside it cannot strand the flag that owes the write.
		ResetCVars()
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		local handed = LastWrite("raidFramesDisplayBuffs")

		SetHeld(nil)
		cvars.raidFramesDisplayBuffs = "1"

		assert(handed == "1", "the churn inside the fight stranded the hand-back, got " .. tostring(handed))
	end)
end)

-- The preview draws through TestSpells:FillContainer, so recording the calls says which sides
-- reached the screen and which container each row landed in.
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
		Count = fillOptions.Count,
		HideNumbers = fillOptions.HideNumbers,
		FontScale = fillOptions.FontScale,
		CenterStackText = fillOptions.CenterStackText,
		ReverseCooldown = fillOptions.ReverseCooldown,
	}

	return originalFill(self, container, previewSpells, startSlot, fillOptions)
end

---A Blizzard party member frame the client has just put up, for a test that needs a frame with
---nothing built on it yet: a display is created once per frame and kept for the session.
---@param index number
---@return table
local function NewPartyFrame(index)
	local name = "CompactPartyFrameMember" .. index
	local frame = _G.CreateFrame("Frame", name, _G.UIParent)

	frame.healthBar = _G.CreateFrame("Frame", nil, frame)
	frame.unit = "party" .. index
	frame.GetAttribute = function(_, key)
		return key == "unit" and frame.unit or nil
	end

	_G[name] = frame

	return frame
end

---@param index number
local function DropPartyFrame(index)
	_G["CompactPartyFrameMember" .. index] = nil
end

---The same for one of Blizzard's forty raid frames. The party frames only run to five, so a test
---needing its own frame past that takes a raid one.
---@param index number
---@return table
local function NewRaidFrame(index)
	local name = "CompactRaidFrame" .. index
	local frame = _G.CreateFrame("Frame", name, _G.UIParent)

	frame.healthBar = _G.CreateFrame("Frame", nil, frame)
	frame.unit = "raid" .. index
	frame.GetAttribute = function(_, key)
		return key == "unit" and frame.unit or nil
	end

	_G[name] = frame

	return frame
end

---@param index number
local function DropRaidFrame(index)
	_G["CompactRaidFrame" .. index] = nil
end

---How many aura containers are parented to a frame.
---@param frame table
---@return number
local function ContainersOn(frame)
	local count = 0

	for _, candidate in ipairs(acm.frames) do
		if candidate._type == "AuraContainer" and candidate:GetParent() == frame then
			count = count + 1
		end
	end

	return count
end

---The aura container carrying a given group on a frame, or nil where nothing built one.
---@param frame table
---@param groupKey string
---@return table?
local function GroupRowOn(frame, groupKey)
	for _, candidate in ipairs(acm.frames) do
		if candidate._type == "AuraContainer" and candidate:GetParent() == frame
			and candidate._groups[groupKey] then
			return candidate
		end
	end

	return nil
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

---How many lines a preview row's icons ended up on, counted by the distinct heights they were
---placed at. A row that never wrapped puts every icon at one height.
---@param container IconSlotContainer
---@return number
local function LinesIn(container)
	local heights = {}
	local lines = 0

	for index = 1, container.Count do
		local slot = container.Slots[index]

		if slot and slot.IsUsed then
			local _, _, _, _, y = slot.Frame:GetPoint(1)

			if not heights[y] then
				heights[y] = true
				lines = lines + 1
			end
		end
	end

	return lines
end

---The leftmost and rightmost x offset on each of a preview row's lines, keyed by the height the
---line sits at. A row that hugs the edge it grows from shares one of the two across every line.
---@param container IconSlotContainer
---@return table<number, { Min: number, Max: number }>
local function LineSpansIn(container)
	local spans = {}

	for index = 1, container.Count do
		local slot = container.Slots[index]

		if slot and slot.IsUsed then
			local _, _, _, x, y = slot.Frame:GetPoint(1)
			local span = spans[y]

			if span then
				span.Min = math.min(span.Min, x)
				span.Max = math.max(span.Max, x)
			else
				spans[y] = { Min = x, Max = x }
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

fw.describe("Frame Auras - what one frame costs", function()
	fw.before_each(function()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	---Every aura group on the containers parented to a frame, and the buttons they were declared
	---with. The engine hands out a group's buttons from that count, so it is what a frame costs.
	---@param frame table
	---@return number groups, number buttons
	local function CostOf(frame)
		local groups, buttons = 0, 0

		for _, candidate in ipairs(acm.frames) do
			if candidate._type == "AuraContainer" and candidate:GetParent() == frame then
				for _, group in pairs(candidate._groups) do
					groups = groups + 1
					buttons = buttons + (group.maxFrameCountAtCreation or 0)
				end
			end
		end

		return groups, buttons
	end

	fw.it("declares one group per row, and one batch of buttons per group", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local fresh = NewPartyFrame(3)

		partyAuras:Refresh()
		acm.tickAll(400)

		local groups, buttons = CostOf(fresh)
		local expected = options.Buffs.MaxIcons + options.Debuffs.MaxIcons
			+ math.min(options.Debuffs.MaxIcons, LEAD_MAX_ICONS) + 1

		-- Buffs are two groups only while the refresh-window reveal is on: the plain row plus one
		-- button for the single spell that carries it. Debuffs are two, because the boss and role
		-- auras always lead the row in a group of their own, even with crowd control off.
		assert(groups == 4, "four groups on a frame, got " .. groups)
		assert(buttons == expected,
			"the row budgets are what a frame costs, expected " .. expected .. " got " .. buttons)

		DropPartyFrame(3)
	end)

	fw.it("budgets the dispel group its own batch of buttons while Dispellable by me is off", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = false

		local fresh = NewPartyFrame(3)

		partyAuras:Refresh()
		acm.tickAll(400)

		local groups, buttons = CostOf(fresh)
		local expected = 2 * options.Debuffs.MaxIcons + math.min(options.Debuffs.MaxIcons, LEAD_MAX_ICONS)

		options.Debuffs.DispellableByMe = true
		DropPartyFrame(3)

		assert(groups == 3, "the role, dispel, and plain groups, got " .. groups)
		assert(buttons == expected,
			"and it costs the row's budget over again, expected " .. expected .. " got " .. buttons)
	end)

	fw.it("drops the glow group entirely when the reveal is off", function()
		options.Buffs.Enabled = true
		options.Buffs.PandemicGlow = false

		-- Its own frame: a display is built once and kept, so a frame that already has one was
		-- built under whatever the settings were then.
		local fresh = NewPartyFrame(4)

		partyAuras:Refresh()
		acm.tickAll(400)

		local groups, buttons = CostOf(fresh)

		assert(groups == 1, "one group for the buff row, got " .. groups)
		assert(buttons == options.Buffs.MaxIcons,
			"and no batch of buttons for a reveal nothing can trigger, got " .. buttons)

		options.Buffs.PandemicGlow = true
		DropPartyFrame(4)
	end)

	fw.it("hands the reveal to the glow group's buttons and no others", function()
		options.Buffs.Enabled = true
		options.Buffs.PandemicGlow = true

		local fresh = NewPartyFrame(5)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs

		for _, candidate in ipairs(acm.frames) do
			if candidate._type == "AuraContainer" and candidate:GetParent() == fresh then
				buffs = candidate
			end
		end

		assert(buffs, "the buff row was built")

		local glowing = buffs._groups["FrameBuffsPandemic"].buttons
		local plainRow = buffs._groups["FrameBuffs"].buttons

		-- Both loops below pass over an empty list, so the counts are what keeps them honest.
		assert(#glowing > 0 and #plainRow > 0, "both groups built buttons")

		for _, button in ipairs(glowing) do
			assert(button._calls.AddPandemicRegion == 1, "the glow group's buttons carry a region")
		end

		-- The engine lights every region it is handed, so a region here would put the cue on any
		-- heal over time in the row rather than the one spell that asked for it.
		for _, button in ipairs(plainRow) do
			assert((button._calls.AddPandemicRegion or 0) == 0, "the plain group's buttons carry none")
		end

		DropPartyFrame(5)
	end)
end)

fw.describe("Frame Auras - the icon size measured off the frame", function()
	fw.before_each(function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	fw.it("keeps the size it last measured when the frame stops answering, not the fallback", function()
		-- The mock's UIParent carries no size until told, which always fails the measurement and
		-- hides a real one behind the fallback. Give the screen a real height so this test can
		-- tell the two apart.
		local screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
		local fresh, realGetHeight

		_G.UIParent:SetSize(1920, 1080)

		-- Every other test in this file measures against a sizeless screen, so the two changes
		-- above have to come back however this one ends.
		local ok, err = pcall(function()
			fresh = NewRaidFrame(39)
			fresh:SetSize(100, 200)

			partyAuras:Refresh()
			acm.tickAll(400)

			local row = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
			local measured = row._groups[PARTY_BUFF_GROUP].layout.elementHeight

			assert(measured > 0 and measured ~= FALLBACK_ICON_SIZE,
				"measured against the frame's real height, got " .. tostring(measured))

			realGetHeight = fresh.GetHeight
			fresh.GetHeight = function() return 0 end

			partyAuras:Refresh()
			acm.tickAll(400)

			assert(row._groups[PARTY_BUFF_GROUP].layout.elementHeight == measured,
				"kept the size it last measured rather than the fallback, got "
				.. tostring(row._groups[PARTY_BUFF_GROUP].layout.elementHeight))
		end)

		if realGetHeight then
			fresh.GetHeight = realGetHeight
		end

		_G.UIParent:SetSize(screenWidth, screenHeight)
		DropRaidFrame(39)

		assert(ok, err)
	end)

	fw.it("takes the real height at the moment the walker declares the first group, not when the display was built", function()
		local screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
		local fresh, realGetHeight

		_G.UIParent:SetSize(1920, 1080)

		local ok, err = pcall(function()
			fresh = NewRaidFrame(39)
			realGetHeight = fresh.GetHeight
			fresh.GetHeight = function() return 0 end

			partyAuras:Refresh()

			-- The frame settles between the build and the walker reaching it, the way a reload
			-- settles a frame after the module has already built its display.
			fresh.GetHeight = realGetHeight
			fresh:SetSize(100, 200)

			acm.tickAll(400)

			local row = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
			local measured = row._groups[PARTY_BUFF_GROUP].layout.elementHeight

			assert(measured ~= FALLBACK_ICON_SIZE and measured > 0,
				"measured off the real height at declare time, got " .. tostring(measured))
		end)

		if realGetHeight then
			fresh.GetHeight = realGetHeight
		end

		_G.UIParent:SetSize(screenWidth, screenHeight)
		DropRaidFrame(39)

		assert(ok, err)
	end)

	fw.it("lands the real height at declare time even while aura styling is restricted, since the display has no buttons yet", function()
		local screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
		local fresh, realGetHeight

		_G.UIParent:SetSize(1920, 1080)
		acm.restricted = true

		local ok, err = pcall(function()
			fresh = NewRaidFrame(39)
			realGetHeight = fresh.GetHeight
			fresh.GetHeight = function() return 0 end

			partyAuras:Refresh()

			fresh.GetHeight = realGetHeight
			fresh:SetSize(100, 200)

			acm.tickAll(400)

			local row = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
			local measured = row._groups[PARTY_BUFF_GROUP].layout.elementHeight

			assert(measured ~= FALLBACK_ICON_SIZE and measured > 0,
				"measured off the real height at declare time, got " .. tostring(measured))
		end)

		acm.restricted = false

		if realGetHeight then
			fresh.GetHeight = realGetHeight
		end

		_G.UIParent:SetSize(screenWidth, screenHeight)
		DropRaidFrame(39)

		assert(ok, err)
	end)

	fw.it("does not resize buttons already built when a later group is declared while restricted", function()
		local screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()

		options.Debuffs.Enabled = true

		_G.UIParent:SetSize(1920, 1080)

		local fresh = NewRaidFrame(39)
		fresh:SetSize(100, 200)

		acm.restricted = true

		local resized = false

		-- Fires the moment the role group's own buttons are already built, which is the earliest
		-- point a resize squeezed in between two groups can be tested against.
		acm.onAddAuraGroup = function(_, groupKey)
			if groupKey == DEBUFF_ROLE_GROUP and not resized then
				resized = true
				fresh:SetSize(100, 2000)
			end
		end

		local ok, err = pcall(function()
			partyAuras:Refresh()
			acm.tickAll(400)

			local row = assert(GroupRowOn(fresh, DEBUFF_ROLE_GROUP), "the frame got a debuff row")
			local display = assert(DisplayBehind(row), "and its display")
			local plain = assert(row._groups[DEBUFF_GROUP], "and the plain group behind it")

			assert(plain.layout.elementHeight == display.Size,
				"the plain group's buttons carry the size the row was already built at, got "
				.. tostring(plain.layout.elementHeight) .. " vs " .. tostring(display.Size))
			assert(display.PendingSize > display.Size,
				"the re-measure after the resize still reached the display, only withheld from its "
				.. "buttons, got pending " .. tostring(display.PendingSize) .. " vs committed "
				.. tostring(display.Size))
		end)

		acm.onAddAuraGroup = nil
		acm.restricted = false
		_G.UIParent:SetSize(screenWidth, screenHeight)
		DropRaidFrame(39)

		assert(ok, err)
	end)
end)

fw.describe("Frame Auras - the icon size when only the frame's height changes", function()
	local screenWidth, screenHeight

	fw.before_each(function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		partyAuras:Refresh()

		screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
		_G.UIParent:SetSize(1920, 1080)
	end)

	---Builds a row at one height, then resizes the frame without touching any setting.
	---@param newHeight number
	---@param wake fun(frame: table)
	---@return table frame, number before, number after, table buffDisplay, table debuffDisplay, table debuffRow
	local function ResizeAndWake(newHeight, wake)
		local fresh = NewRaidFrame(38)

		fresh:SetSize(100, 100)
		partyAuras:Refresh()
		acm.tickAll(400)

		local buffRow = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
		local debuffRow = assert(GroupRowOn(fresh, DEBUFF_ROLE_GROUP), "and a debuff row")
		local before = buffRow._groups[PARTY_BUFF_GROUP].layout.elementHeight

		fresh:SetSize(100, newHeight)
		wake(fresh)
		acm.tickAll(400)

		return fresh, before, buffRow._groups[PARTY_BUFF_GROUP].layout.elementHeight,
			assert(DisplayBehind(buffRow)), assert(DisplayBehind(debuffRow)), debuffRow
	end

	---@param fn fun()
	local function Guarded(fn)
		local ok, err = pcall(fn)

		_G.UIParent:SetSize(screenWidth, screenHeight)
		acm.restricted = false
		DropRaidFrame(38)

		assert(ok, err)
	end

	fw.it("resizes both rows when the frame is re-laid out with no setting changed", function()
		Guarded(function()
			local _, before, after, buffs, debuffs, debuffRow = ResizeAndWake(50, function(frame)
				env.unitFrameHooks.OnUpdateVisible(frame)
			end)

			assert(before > 0 and after > 0 and after < before,
				"the buff row followed the height down, got " .. before .. " then " .. after)
			assert(buffs.Size == after, "and so did its display")

			local lead = debuffRow._groups[DEBUFF_ROLE_GROUP].layout.elementHeight
			local plain = debuffRow._groups[DEBUFF_GROUP].layout.elementHeight

			assert(debuffs.Size == plain, "the debuff display took the new size, got " .. tostring(debuffs.Size))
			assert(lead == plain * (debuffs:GetGroupSizeScale(DEBUFF_ROLE_GROUP) or 1),
				"with the lead group still at its scale, got " .. tostring(lead) .. " over " .. tostring(plain))
		end)
	end)

	fw.it("resizes the rows on a roster pass too", function()
		Guarded(function()
			local _, before, after = ResizeAndWake(50, function()
				acm.lastFrameForEvent("GROUP_ROSTER_UPDATE"):TriggerEvent("GROUP_ROSTER_UPDATE")
			end)

			assert(after > 0 and after < before, "the row followed the height, got " .. before .. " then " .. after)
		end)
	end)

	fw.it("holds the resize while styling is restricted and settles it when that lifts", function()
		Guarded(function()
			local fresh = NewRaidFrame(38)

			fresh:SetSize(100, 100)
			partyAuras:Refresh()
			acm.tickAll(400)

			local row = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
			local display = assert(DisplayBehind(row))
			local before = row._groups[PARTY_BUFF_GROUP].layout.elementHeight

			acm.restricted = true
			fresh:SetSize(100, 50)
			env.unitFrameHooks.OnUpdateVisible(fresh)

			assert(display.PendingSize < display.Size, "the new size was recorded")
			assert(row._groups[PARTY_BUFF_GROUP].layout.elementHeight == before, "the buttons held")

			acm.restricted = false
			acm.tickAll(400)

			assert(row._groups[PARTY_BUFF_GROUP].layout.elementHeight < before, "and settled afterwards")
			assert(display.Size == display.PendingSize, "the display caught up")
		end)
	end)

	fw.it("restyles nothing for a pass at an unchanged height", function()
		Guarded(function()
			local fresh = NewRaidFrame(38)

			fresh:SetSize(100, 100)
			partyAuras:Refresh()
			acm.tickAll(400)

			local display = assert(DisplayBehind(assert(GroupRowOn(fresh, PARTY_BUFF_GROUP))))
			local restyles = 0
			local restyle = display.RestyleButtons

			display.RestyleButtons = function(self, ...)
				restyles = restyles + 1

				return restyle(self, ...)
			end

			env.unitFrameHooks.OnUpdateVisible(fresh)
			env.unitFrameHooks.OnUpdateVisible(fresh)

			display.RestyleButtons = nil

			fw.eq(restyles, 0, "the same height reached no restyle")
		end)
	end)
end)

fw.describe("Frame Auras - clearing the raid frame power bar", function()
	fw.before_each(function()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	---How far off the bottom of its frame a side's row was pinned.
	---@param frame table
	---@param groupKey string
	---@return number
	local function RowHeightOn(frame, groupKey)
		local row = GroupRowOn(frame, groupKey)

		assert(row, "the row was built")

		local _, _, _, _, y = row:GetPoint(1)

		return y
	end

	fw.it("lifts both rows clear of the bar the client made room for", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local plain = NewRaidFrame(6)
		local powered = NewRaidFrame(7)

		-- What the client writes on a frame it has just laid a power bar out on. Every one of its
		-- own bottom-anchored pieces adds the same number.
		powered.powerBarUsedHeight = 8

		partyAuras:Refresh()
		acm.tickAll(400)

		local plainBuffs = RowHeightOn(plain, PARTY_BUFF_GROUP)
		local plainDebuffs = RowHeightOn(plain, DEBUFF_GROUP)

		assert(RowHeightOn(powered, PARTY_BUFF_GROUP) == plainBuffs + 8,
			"the buff row sits above the bar, got " .. RowHeightOn(powered, PARTY_BUFF_GROUP))
		assert(RowHeightOn(powered, DEBUFF_GROUP) == plainDebuffs + 8,
			"and so does the debuff row, got " .. RowHeightOn(powered, DEBUFF_GROUP))

		DropRaidFrame(6)
		DropRaidFrame(7)
	end)

	fw.it("moves the rows when the bar is switched on behind its back", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(8)

		partyAuras:Refresh()
		acm.tickAll(400)

		local seated = RowHeightOn(frame, PARTY_BUFF_GROUP)

		-- The player throws the client's own switch, so nothing this module owns has moved and the
		-- roster pass is what carries the frame back through.
		frame.powerBarUsedHeight = 8

		local events = acm.lastFrameForEvent("GROUP_ROSTER_UPDATE")

		assert(events, "the module registered for the roster")
		events:TriggerEvent("GROUP_ROSTER_UPDATE")

		assert(RowHeightOn(frame, PARTY_BUFF_GROUP) == seated + 8,
			"the row followed the bar up, got " .. RowHeightOn(frame, PARTY_BUFF_GROUP))

		DropRaidFrame(8)
	end)

	fw.it("puts the rows back down when the bar goes away", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(9)
		frame.powerBarUsedHeight = 8

		partyAuras:Refresh()
		acm.tickAll(400)

		local lifted = RowHeightOn(frame, PARTY_BUFF_GROUP)

		frame.powerBarUsedHeight = 0

		local events = acm.lastFrameForEvent("GROUP_ROSTER_UPDATE")
		events:TriggerEvent("GROUP_ROSTER_UPDATE")

		assert(RowHeightOn(frame, PARTY_BUFF_GROUP) == lifted - 8,
			"the row came back down, got " .. RowHeightOn(frame, PARTY_BUFF_GROUP))

		DropRaidFrame(9)
	end)

	fw.it("leaves a frame alone where the client says nothing about a bar", function()
		options.Buffs.Enabled = true

		-- Frames from other addons carry no such field, and they place their own bars.
		local frame = NewRaidFrame(10)

		partyAuras:Refresh()
		acm.tickAll(400)

		assert(RowHeightOn(frame, PARTY_BUFF_GROUP) == 2,
			"the shipped inset and nothing else, got " .. RowHeightOn(frame, PARTY_BUFF_GROUP))

		DropRaidFrame(10)
	end)
end)

local PLACED_SIDES = { "Buffs", "Debuffs" }

---Puts both rows back on the placement the addon ships, so a test that moves one cannot leave it
---moved for the sections after it.
local function ResetPlacement()
	for _, side in ipairs(PLACED_SIDES) do
		local shipped = dbDefaults.Modules.FrameAuras[side]

		options[side].Anchor = shipped.Anchor
		options[side].Grow = shipped.Grow
		options[side].Offset.X = shipped.Offset.X
		options[side].Offset.Y = shipped.Offset.Y
	end
end

fw.describe("Frame Auras - where the player puts each row", function()
	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		ResetPlacement()
		ResetFills()
		partyAuras:Refresh()
	end)

	fw.it("ships the corners Blizzard drew its own rows in", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local frame = NewRaidFrame(11)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the buff row was built")
		local debuffs = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")
		local point, _, relativePoint, x, y = buffs:GetPoint(1)

		assert(point == "BOTTOMRIGHT" and relativePoint == "BOTTOMRIGHT",
			"the buff row takes the bottom right, got " .. tostring(point) .. " on " .. tostring(relativePoint))
		assert(x == -2 and y == 2, "held in off the frame's own edge, got " .. x .. ", " .. y)
		assert(buffs._flowAnchorPoint == "BOTTOMRIGHT",
			"and wraps its second line upwards, got " .. tostring(buffs._flowAnchorPoint))

		point, _, relativePoint, x, y = debuffs:GetPoint(1)

		assert(point == "BOTTOMLEFT" and relativePoint == "BOTTOMLEFT",
			"the debuff row takes the other bottom corner, got " .. tostring(point))
		assert(x == 2 and y == 2, "held in off that edge, got " .. x .. ", " .. y)
		assert(debuffs._flowAnchorPoint == "BOTTOMLEFT",
			"and wraps upwards too, got " .. tostring(debuffs._flowAnchorPoint))

		DropRaidFrame(11)
	end)

	fw.it("pins a row to the point and the offset the settings name", function()
		options.Buffs.Enabled = true
		options.Buffs.Anchor = "TOPLEFT"
		options.Buffs.Grow = "RIGHT"
		options.Buffs.Offset.X = 7
		options.Buffs.Offset.Y = -9

		local frame = NewRaidFrame(12)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the buff row was built")
		local point, _, relativePoint, x, y = row:GetPoint(1)

		assert(point == "TOPLEFT" and relativePoint == "TOPLEFT",
			"the row moved to the corner asked for, got " .. tostring(point))
		assert(x == 7 and y == -9, "at the offset asked for, got " .. x .. ", " .. y)

		DropRaidFrame(12)
	end)

	fw.it("runs a row the way its grow says", function()
		options.Debuffs.Enabled = true
		options.Debuffs.Grow = "LEFT_UP"

		local frame = NewRaidFrame(13)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")

		assert(row._flowAnchorPoint == "BOTTOMRIGHT",
			"the row fills the other way now, got " .. tostring(row._flowAnchorPoint))

		DropRaidFrame(13)
	end)

	fw.it("stands the preview exactly where the live row goes", function()
		options.Buffs.Enabled = true
		options.Buffs.Anchor = "TOP"
		options.Buffs.Offset.X = 3
		options.Buffs.Offset.Y = -4

		partyAuras:Refresh()
		acm.tickAll(400)

		local live = assert(GroupRowOn(memberFrame, PARTY_BUFF_GROUP), "the live row was built")
		local livePoint, _, liveRelative, liveX, liveY = live:GetPoint(1)

		-- Pinned before the two are compared, or a preview and a live row both stuck on the
		-- shipped corner would agree and say nothing.
		assert(liveRelative == "TOP",
			"the live row took the point asked for, got " .. tostring(liveRelative))
		assert(liveX == 3 and liveY == -4,
			"at the offset asked for, got " .. tostring(liveX) .. ", " .. tostring(liveY))

		module:StartTesting()

		local preview = assert(RowOn(memberFrame), "the party frame got a preview row")
		local point, _, relativePoint, x, y = preview.Frame:GetPoint(1)

		assert(point == livePoint and relativePoint == liveRelative,
			"the preview takes the live row's corner, got " .. tostring(point))
		assert(x == liveX and y == liveY,
			"and its offset, got " .. tostring(x) .. ", " .. tostring(y))

		module:StopTesting()
	end)

	fw.it("stands the debuff preview where the debuff row is set to go", function()
		options.Debuffs.Enabled = true
		options.Debuffs.Anchor = "RIGHT"
		options.Debuffs.Offset.X = -6
		options.Debuffs.Offset.Y = 5

		module:StartTesting()

		local preview = assert(RowOn(memberFrame), "the party frame got a preview row")
		local point, _, relativePoint, x, y = preview.Frame:GetPoint(1)

		-- The shipped debuff grow runs right and up, so the row hangs its bottom left corner off
		-- the frame's right edge and runs out from there.
		assert(point == "BOTTOMLEFT" and relativePoint == "RIGHT",
			"the preview took the point asked for, got " .. tostring(point))
		assert(x == -6 and y == 5, "at the offset asked for, got " .. x .. ", " .. y)

		module:StopTesting()
	end)

	fw.it("leaves a row away from the bottom edge clear of the power bar rule", function()
		options.Buffs.Enabled = true
		options.Buffs.Anchor = "TOPRIGHT"
		options.Buffs.Offset.X = -2
		options.Buffs.Offset.Y = -2

		local frame = NewRaidFrame(14)

		-- The lift exists to clear the bar at the bottom of the frame, and this row is nowhere
		-- near it.
		frame.powerBarUsedHeight = 8

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the buff row was built")
		local _, _, relativePoint, x, y = row:GetPoint(1)

		assert(relativePoint == "TOPRIGHT", "the row stayed at the top, got " .. tostring(relativePoint))
		assert(x == -2 and y == -2, "with nothing added for the bar, got " .. x .. ", " .. y)

		DropRaidFrame(14)
	end)

	fw.it("leaves the preview clear of it too", function()
		options.Buffs.Enabled = true
		options.Buffs.Anchor = "CENTER"
		options.Buffs.Offset.X = 0
		options.Buffs.Offset.Y = 0

		memberFrame.powerBarUsedHeight = 8

		module:StartTesting()

		local preview = assert(RowOn(memberFrame), "the party frame got a preview row")
		local _, _, relativePoint, x, y = preview.Frame:GetPoint(1)

		-- The party frame is shared with every section after this one, so the field comes off
		-- before anything can fail.
		memberFrame.powerBarUsedHeight = nil
		module:StopTesting()

		assert(relativePoint == "CENTER", "the preview stayed centred, got " .. tostring(relativePoint))
		assert(x == 0 and y == 0, "with nothing added for the bar, got " .. x .. ", " .. y)
	end)

	fw.it("falls back to the shipped corner for a point the client would refuse", function()
		options.Buffs.Enabled = true
		-- What an imported or hand-edited profile can carry. Handed straight to SetPoint it
		-- throws, and the module is out for the session.
		options.Buffs.Anchor = "MIDDLE"

		local frame = NewRaidFrame(15)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the buff row was built")
		local _, _, relativePoint = row:GetPoint(1)

		assert(relativePoint == "BOTTOMRIGHT",
			"the row goes back to what it ships in, got " .. tostring(relativePoint))

		DropRaidFrame(15)
	end)

	fw.it("falls back to the shipped grow for a vertical one the preview cannot draw", function()
		options.Debuffs.Enabled = true
		-- A real GrowAnchors key, so nothing throws. It runs the live row down a column while the
		-- preview fills across, which is why the page stopped offering it.
		options.Debuffs.Grow = "UP"

		local frame = NewRaidFrame(16)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")

		assert(row._flowAnchorPoint == "BOTTOMLEFT",
			"the row goes back to the grow it ships with, got " .. tostring(row._flowAnchorPoint))

		DropRaidFrame(16)
	end)

	fw.it("wraps the preview the way the grow says", function()
		options.Buffs.Enabled = true
		options.Buffs.Anchor = "TOPRIGHT"
		options.Buffs.Grow = "LEFT"

		module:StartTesting()

		local preview = assert(RowOn(memberFrame), "the party frame got a preview row")

		assert(preview.GrowDown == true and preview.GrowUp == false,
			"a plain grow drops its second line, got up " .. tostring(preview.GrowUp))

		module:StopTesting()

		options.Buffs.Grow = "LEFT_UP"
		module:StartTesting()

		preview = assert(RowOn(memberFrame), "the party frame got a preview row again")

		assert(preview.GrowUp == true and preview.GrowDown == false,
			"a corner grow lifts it, got down " .. tostring(preview.GrowDown))

		module:StopTesting()
	end)

	fw.it("stacks a wrapped line the way the grow says, whichever edge the row is on", function()
		options.Debuffs.Enabled = true
		options.Debuffs.Anchor = "TOPLEFT"
		options.Debuffs.Grow = "RIGHT"

		local frame = NewRaidFrame(18)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")

		assert(row._flowAnchorPoint == "TOPLEFT",
			"a plain grow drops its second line, got " .. tostring(row._flowAnchorPoint))

		options.Debuffs.Grow = "RIGHT_UP"

		partyAuras:Refresh()
		acm.tickAll(400)

		assert(row._flowAnchorPoint == "BOTTOMLEFT",
			"and a corner grow lifts it, got " .. tostring(row._flowAnchorPoint))

		DropRaidFrame(18)
	end)

	fw.it("hangs a row off its anchor so the icons run away from the frame", function()
		options.Debuffs.Enabled = true
		options.Debuffs.Anchor = "LEFT"
		options.Debuffs.Grow = "LEFT"

		local frame = NewRaidFrame(19)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")
		local point, _, relativePoint = row:GetPoint(1)

		-- Held by the corner the icons start from, so a row growing left off the left edge sits
		-- outside the frame instead of over it.
		assert(point == "TOPRIGHT" and relativePoint == "LEFT",
			"the row hangs off its own top right, got " .. tostring(point))

		DropRaidFrame(19)
	end)

	fw.it("hangs a centred row by its edge so it spreads both ways", function()
		options.Debuffs.Enabled = true
		options.Debuffs.Anchor = "TOPRIGHT"
		options.Debuffs.Grow = "CENTER"

		local frame = NewRaidFrame(30)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")
		local point, _, relativePoint = row:GetPoint(1)

		assert(point == "TOP" and relativePoint == "TOPRIGHT",
			"a centred row takes no corner of its own, got " .. tostring(point))

		DropRaidFrame(30)
	end)

	fw.it("adds no power bar lift to a row that hangs below the bar", function()
		options.Buffs.Enabled = true
		options.Buffs.Anchor = "BOTTOMRIGHT"
		options.Buffs.Grow = "LEFT"
		options.Buffs.Offset.Y = 2

		local frame = NewRaidFrame(31)

		frame.powerBarUsedHeight = 8

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the buff row was built")
		local point, _, relativePoint, _, y = row:GetPoint(1)

		-- The row drops away from the bottom corner rather than sitting on it, so it is already
		-- clear of the bar.
		assert(point == "TOPRIGHT" and relativePoint == "BOTTOMRIGHT" and y == 2,
			"the row kept its own offset, got " .. tostring(point) .. " at " .. tostring(y))

		DropRaidFrame(31)
	end)

	fw.it("holds a wrapped row to the corner it hangs off", function()
		options.Debuffs.Enabled = true
		options.Debuffs.Anchor = "TOPRIGHT"
		options.Debuffs.Grow = "LEFT"

		local frame = NewRaidFrame(17)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, DEBUFF_GROUP), "the debuff row was built")

		-- The container sizes itself to its icons, so anything but the pinned corner drops the
		-- whole row down the moment a second line appears.
		assert(row._flowAnchorPoint == "TOPRIGHT",
			"every icon hangs off the corner the row does, got " .. tostring(row._flowAnchorPoint))

		DropRaidFrame(17)
	end)
end)

ResetPlacement()

fw.describe("Frame Auras - test mode", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		-- The tests that throw these leave them thrown when they fail part way.
		options.Debuffs.ShowCrowdControl = false
		options.Buffs.ShowDefensives = false
		-- A test that raises the screen and then fails would otherwise leave it up for every test
		-- after it.
		env.loadingScreenUp = false
		ResetFills()
	end)

	fw.it("draws a preview row on the party frame for a side that is on", function()
		options.Buffs.Enabled = true

		module:StartTesting()

		local row = RowOn(memberFrame)

		assert(row, "the party frame got a preview row")
		assert(row:GetUsedSlotCount() > 0, "with icons in it")
		assert(row.Frame:IsShown(), "and it is on screen")
	end)

	fw.it("clears the preview when test mode stops", function()
		options.Buffs.Enabled = true

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")

		module:StopTesting()

		assert(row:GetUsedSlotCount() == 0, "the fake icons are gone")
		assert(not row.Frame:IsShown(), "and so is the row itself")
	end)

	fw.it("previews nothing for a side that is switched off", function()
		options.Debuffs.Enabled = true

		module:StartTesting()

		assert(#fills > 0, "the enabled side previews something")

		for _, fill in ipairs(fills) do
			assert(Includes(fill.Spells, testSpells.FrameAuras.Debuffs[1]), "only the debuff side draws")
		end
	end)

	fw.it("captions no preview row", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		module:StartTesting()

		assert(#fills > 0, "the preview drew something")

		for _, fill in ipairs(fills) do
			assert(not fill.Frame.MiniAurasTestLabel, "a preview row got a caption")
		end
	end)

	fw.it("builds through the login layout pass", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(20)

		-- Blizzard shows all forty raid frames and five party frames pointed at "player" while it
		-- lays them out at login, so a row is ready on each before a group can turn up.
		env.loadingScreenUp = true

		partyAuras:Refresh()

		local built = ContainersOn(frame)

		env.loadingScreenUp = false

		DropRaidFrame(20)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(built > 0, "the layout pass built nothing")
	end)

	fw.it("stops the client tracking a row the layout pass built on an empty frame", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(24)
		local realExists = _G.UnitExists

		-- Forty-five containers the client still weighs auras against is the cost this is here to
		-- catch.
		env.loadingScreenUp = true

		partyAuras:Refresh()

		-- The groups only declare once the screen is off the walker's way.
		env.loadingScreenUp = false

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = GroupRowOn(frame, PARTY_BUFF_GROUP)

		assert(row, "the layout pass built the row")

		_G.UnitExists = function()
			return false
		end

		partyAuras:Refresh()

		local tracking = row._enabled

		_G.UnitExists = realExists
		DropRaidFrame(24)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(tracking == false, "the client is still weighing every aura against an empty row")
	end)

	fw.it("measures a row built behind the screen again once it lifts", function()
		options.Debuffs.Enabled = true
		options.Debuffs.MaxIcons = 3

		local frame = NewRaidFrame(21)

		env.loadingScreenUp = true

		partyAuras:Refresh()

		-- No refresh behind it, because the pass the screen lifting runs carries none either. An
		-- entry stamped as settled behind the screen would keep the geometry it read mid-layout.
		options.Debuffs.MaxIcons = 2
		env.loadingScreenUp = false

		Fire("LOADING_SCREEN_DISABLED")
		acm.tickAll(400)

		local row = GroupRowOn(frame, DEBUFF_GROUP)
		local budget = row and row._groups[DEBUFF_GROUP].maxFrameCount

		DropRaidFrame(21)
		options.Debuffs.MaxIcons = 3
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(budget == 2, "the pass after the screen never measured the row again, got " .. tostring(budget))
	end)

	fw.it("waits for a definite answer before building a frame's rows", function()
		options.Buffs.Enabled = true

		local frame = NewPartyFrame(5)
		local realExists = _G.UnitExists

		-- What a loading screen looks like: the client answers about units secretly. Not falsely,
		-- because a secret answer reads as "maybe" and the show path deliberately treats it as
		-- occupied. Building is a batch of buttons the engine can never free, so it has to mean
		-- "not yet".
		local secret = wow.markSecret({})

		_G.UnitExists = function()
			return secret
		end

		partyAuras:Refresh()

		assert(ContainersOn(frame) == 0, "nothing is built while the client will not answer")

		_G.UnitExists = realExists
		partyAuras:Refresh()

		assert(ContainersOn(frame) > 0, "and the pass after it builds what was skipped")

		DropPartyFrame(5)
		options.Buffs.Enabled = false
		partyAuras:Refresh()
	end)

	fw.it("builds nothing for a frame the client is not showing", function()
		options.Buffs.Enabled = true

		-- A compact frame still carrying the unit it last held, which is what a spare raid frame
		-- looks like after the group it belonged to broke up.
		local hidden = _G.CreateFrame("Frame", "CompactRaidFrame2", _G.UIParent)
		hidden.healthBar = _G.CreateFrame("Frame", nil, hidden)
		hidden.unit = "party1"
		hidden.GetAttribute = function(_, key)
			return key == "unit" and hidden.unit or nil
		end
		hidden:Hide()
		_G.CompactRaidFrame2 = hidden

		partyAuras:Refresh()

		assert(ContainersOn(hidden) == 0,
			"a hidden frame costs no display, however occupied its token says it is")

		-- Put it on screen and it gets one, so the walk defers the work rather than losing it.
		hidden:Show()
		partyAuras:Refresh()

		assert(ContainersOn(hidden) > 0, "showing the frame is what builds its rows")

		options.Buffs.Enabled = false
		_G.CompactRaidFrame2 = nil
	end)

	fw.it("puts a stun in the debuff preview only while crowd control is let in", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = false

		module:StartTesting()

		local stun = testSpells.FrameAuras.CrowdControl

		assert(#fills > 0, "the debuff row previews something")
		assert(not Includes(fills[1].Spells, stun), "with crowd control kept out, no stun is shown")

		module:StopTesting()
		ResetFills()
		options.Debuffs.ShowCrowdControl = true
		module:StartTesting()

		assert(Includes(fills[1].Spells, stun), "letting it in puts one in the row")
		assert(fills[1].Spells[2] == stun,
			"behind the boss and role stand-in, the way the live groups line up")

		options.Debuffs.ShowCrowdControl = false
	end)

	fw.it("rings each stand-in on the debuff preview with its own dispel colour", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.ColorByDispelType = true
		-- Room for both stand-ins and every plain debuff behind them.
		options.Debuffs.MaxIcons = 7

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")
		local debuffs = testSpells.FrameAuras.Debuffs
		local dispelColors = testSpells.FrameAuras.DispelColors
		local none = _G.DEBUFF_TYPE_NONE_COLOR
		local magic = _G.DEBUFF_TYPE_MAGIC_COLOR
		local role = row.Slots[1].Container.Border
		local roleTint = role._lastArgs.SetVertexColor
		local stun = row.Slots[2].Container.Border
		local stunTint = stun._lastArgs.SetVertexColor

		-- The loop below compares against the map itself, so the types it holds are pinned here or a
		-- wrong one would render consistently and pass.
		assert(dispelColors[115804] == none, "Mortal Wounds carries no dispel type at all")
		assert(dispelColors[34914] == _G.DEBUFF_TYPE_MAGIC_COLOR, "Vampiric Touch is Magic")
		assert(dispelColors[589] == _G.DEBUFF_TYPE_MAGIC_COLOR, "Shadow Word: Pain is Magic")
		assert(dispelColors[980] == _G.DEBUFF_TYPE_CURSE_COLOR, "Agony is Curse")
		assert(dispelColors[146739] == _G.DEBUFF_TYPE_MAGIC_COLOR, "Corruption is Magic")

		assert(role._shown, "the boss and role stand-in leading the row is ringed")
		assert(roleTint[1] == magic.r and roleTint[2] == magic.g and roleTint[3] == magic.b,
			"in Magic, which is what Unstable Affliction is")
		assert(stun._shown, "the stun behind it is still ringed")
		assert(stunTint[1] == none.r and stunTint[2] == none.g and stunTint[3] == none.b,
			"in the colour the game gives a stun, which carries no dispel type")

		for index, spellId in ipairs(debuffs) do
			local border = row.Slots[index + 2].Container.Border
			local expected = dispelColors[spellId]
			local color = border._lastArgs.SetVertexColor

			assert(border._shown, "debuff " .. spellId .. " is ringed too, not left plain behind the stun")
			assert(color[1] == expected.r and color[2] == expected.g and color[3] == expected.b,
				"debuff " .. spellId .. " takes its own dispel colour")
		end

		module:StopTesting()
		ResetFills()
		options.Debuffs.ColorByDispelType = false
		module:StartTesting()

		local plain = assert(RowOn(memberFrame), "the frame still gets a preview row")

		for index = 1, #debuffs + 2 do
			assert(plain.Slots[index].Container.Border._shown == false,
				"and switching the colours off takes every ring off the preview")
		end

		module:StopTesting()
		ResetFills()
		options.Debuffs.ColorByDispelType = true
		options.Debuffs.ShowCrowdControl = false
		module:StartTesting()

		local withoutCC = assert(RowOn(memberFrame), "the row still previews without crowd control leading")

		for index, spellId in ipairs(debuffs) do
			local border = withoutCC.Slots[index + 1].Container.Border
			local expected = dispelColors[spellId]
			local color = border._lastArgs.SetVertexColor

			assert(border._shown, "debuff " .. spellId .. " still rings without crowd control at the head")
			assert(color[1] == expected.r and color[2] == expected.g and color[3] == expected.b,
				"and keeps its own colour, which used to depend on crowd control leading the row")
		end

		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.ColorByDispelType = true
		options.Debuffs.MaxIcons = 3
	end)

	fw.it("rounds the debuff preview's corners while the ring is on it", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ColorByDispelType = true

		module:StartTesting()

		local ringed = assert(RowOn(memberFrame), "the frame gets a preview row")

		assert(ringed.Slots[1].Container.CornersRounded == true,
			"the ringed stand-in is trimmed the way the live button is")

		module:StopTesting()
		ResetFills()
		options.Debuffs.ColorByDispelType = false
		module:StartTesting()

		local square = assert(RowOn(memberFrame), "the frame still gets a preview row")

		assert(square.Slots[1].Container.CornersRounded == false,
			"and the corners go back to square with no ring to fit")

		module:StopTesting()
		options.Debuffs.ColorByDispelType = true
		options.Debuffs.Enabled = false
	end)

	fw.it("draws the preview's lead stand-ins at the lead size setting, on a row already built", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.MaxIcons = 3

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")
		local plain = row.Slots[3].Frame:GetWidth()

		options.Debuffs.LeadScale = 1.8
		module:Refresh()

		assert(math.abs(row.Slots[1].Frame:GetWidth() - plain * 1.8) < 0.01,
			"the boss and role stand-in follows the setting, got " .. row.Slots[1].Frame:GetWidth())
		assert(math.abs(row.Slots[2].Frame:GetWidth() - plain * 1.8) < 0.01,
			"and so does the stun behind it, got " .. row.Slots[2].Frame:GetWidth())

		options.Debuffs.LeadScale = dbDefaults.Modules.FrameAuras.Debuffs.LeadScale
		module:StopTesting()
		ResetFills()
		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.MaxIcons = dbDefaults.Modules.FrameAuras.Debuffs.MaxIcons
	end)

	fw.it("draws the stand-ins leading the debuff preview 40% larger than the rest", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.MaxIcons = 3

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")
		local plain = row.Slots[3].Frame:GetWidth()

		assert(plain > 0, "the row has a size to be measured against")
		assert(math.abs(row.Slots[1].Frame:GetWidth() - plain * LEAD_SCALE) < 0.01,
			"the boss and role stand-in leading the row is drawn larger, got " .. row.Slots[1].Frame:GetWidth())
		assert(math.abs(row.Slots[2].Frame:GetWidth() - plain * LEAD_SCALE) < 0.01,
			"and so is the stun behind it, got " .. row.Slots[2].Frame:GetWidth())

		module:StopTesting()
		ResetFills()
		options.Debuffs.ShowCrowdControl = false
		module:StartTesting()

		local roleOnly = assert(RowOn(memberFrame), "the frame still gets a preview row")

		assert(math.abs(roleOnly.Slots[1].Frame:GetWidth() - plain * LEAD_SCALE) < 0.01,
			"with crowd control kept out the boss and role stand-in still leads larger, got "
			.. roleOnly.Slots[1].Frame:GetWidth())
		assert(roleOnly.Slots[2].Frame:GetWidth() == roleOnly.Slots[3].Frame:GetWidth(),
			"and the plain debuffs behind it are drawn at one size, got "
			.. roleOnly.Slots[2].Frame:GetWidth())

		module:StopTesting()
		ResetFills()
		options.Debuffs.MaxIcons = 1
		module:StartTesting()

		local single = assert(RowOn(memberFrame), "a budget of one still gets a preview row")

		assert(single.Slots[1].Frame:GetWidth() == single.Size,
			"and with no room for a stand-in its one icon is drawn at the row's own size, got "
			.. single.Slots[1].Frame:GetWidth())

		options.Debuffs.MaxIcons = 3
	end)

	fw.it("counts the stand-ins at the head of the list, so a repeat does not draw one again", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		options.Debuffs.MaxIcons = 3

		module:StartTesting()

		assert(fills[1].Lead == 2,
			"the boss and role stand-in and the stun leading the list are both marked, got "
			.. tostring(fills[1].Lead))

		module:StopTesting()
		ResetFills()
		options.Debuffs.ShowCrowdControl = false
		module:StartTesting()

		assert(fills[1].Lead == 1,
			"with crowd control kept out only the boss and role stand-in is, got " .. tostring(fills[1].Lead))

		module:StopTesting()
		ResetFills()
		options.Debuffs.MaxIcons = 1
		module:StartTesting()

		assert(fills[1].Lead == 0,
			"and a row leading with nothing marks nothing, got " .. tostring(fills[1].Lead))

		options.Debuffs.MaxIcons = 3
	end)

	-- The live row always lets the boss and role auras in, so the preview has a stand-in for them.
	fw.it("leads the debuff preview with Unstable Affliction for the boss and role auras", function()
		options.Debuffs.Enabled = true

		module:StartTesting()

		local role = testSpells.FrameAuras.Role
		local row = assert(RowOn(memberFrame), "the party frame got a preview row")

		assert(role.SpellId == 1259790, "the stand-in is Unstable Affliction, got " .. tostring(role.SpellId))
		assert(fills[1].Spells[1] == role, "and it leads the list")
		assert(row.Slots[1].Container.Icon:GetTexture() == "tex:1259790",
			"drawn with that spell's own icon, got " .. tostring(row.Slots[1].Container.Icon:GetTexture()))
	end)

	-- One slot is kept for a plain debuff.
	fw.it("hands the debuff preview's budget out to the stand-ins and keeps one plain debuff", function()
		local set = testSpells.FrameAuras
		local plain = "tex:" .. set.Debuffs[1]
		local cases = {
			{ MaxIcons = 6, CrowdControl = true, Lead = { set.Role, set.CrowdControl } },
			{ MaxIcons = 3, CrowdControl = true, Lead = { set.Role, set.CrowdControl } },
			{ MaxIcons = 2, CrowdControl = true, Lead = { set.CrowdControl } },
			{ MaxIcons = 1, CrowdControl = true, Lead = {} },
			{ MaxIcons = 2, CrowdControl = false, Lead = { set.Role } },
		}

		options.Debuffs.Enabled = true

		for _, case in ipairs(cases) do
			local label = case.MaxIcons .. " icons with crowd control " .. (case.CrowdControl and "on" or "off")

			module:StopTesting()
			ResetFills()
			options.Debuffs.MaxIcons = case.MaxIcons
			options.Debuffs.ShowCrowdControl = case.CrowdControl
			module:StartTesting()

			local fill = assert(fills[1], label .. ": the debuff row previews something")
			local row = assert(RowOn(memberFrame), label .. ": the party frame got a preview row")
			local leading = #case.Lead

			assert(fill.Lead == leading, label .. ": " .. leading .. " stand-ins lead, got " .. tostring(fill.Lead))

			for index, standIn in ipairs(case.Lead) do
				assert(fill.Spells[index] == standIn, label .. ": stand-in " .. index .. " is in the live order")
			end

			assert(row:GetUsedSlotCount() == case.MaxIcons,
				label .. ": the whole budget is drawn, got " .. row:GetUsedSlotCount())
			assert(row.Slots[leading + 1].Container.Icon:GetTexture() == plain,
				label .. ": a plain debuff follows them, got "
				.. tostring(row.Slots[leading + 1].Container.Icon:GetTexture()))
		end

		options.Debuffs.MaxIcons = 3
		options.Debuffs.ShowCrowdControl = false
	end)

	fw.it("puts a defensive in the buff preview only while defensives are let in", function()
		options.Buffs.Enabled = true
		options.Buffs.ShowDefensives = false

		module:StartTesting()

		local defensive = testSpells.FrameAuras.Defensive

		assert(#fills > 0, "the buff row previews something")
		assert(not Includes(fills[1].Spells, defensive), "with defensives kept out, none is shown")

		module:StopTesting()
		ResetFills()
		options.Buffs.ShowDefensives = true
		module:StartTesting()

		assert(Includes(fills[1].Spells, defensive), "letting them in puts one in the row")

		options.Buffs.ShowDefensives = false
	end)

	fw.it("previews the heal-over-times and the plain debuffs its rows are for", function()
		local hots = { 8936, 155777, 48438 }
		local corruption = 146739

		options.Buffs.Enabled = true

		module:StartTesting()

		local buffs = assert(fills[1], "the buff row previews something").Spells

		for _, spellId in ipairs(hots) do
			assert(Includes(buffs, spellId), "heal-over-time " .. spellId .. " reached the row")
		end

		module:StopTesting()
		ResetFills()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = true
		module:StartTesting()

		local debuffs = assert(fills[1], "the debuff row previews something").Spells

		assert(Includes(debuffs, corruption), "Corruption reached the row")

		options.Debuffs.Enabled = false
	end)

	---Checks a previewed row against the order its spells are meant to draw in.
	---@param row number[]
	---@param expected number[]
	local function AssertOrder(row, expected)
		assert(#row == #expected, "the row draws every spell in the list, got " .. #row)

		for index, spellId in ipairs(expected) do
			assert(row[index] == spellId,
				"slot " .. index .. " is " .. spellId .. ", got " .. tostring(row[index]))
		end
	end

	fw.it("draws the heal-over-times in the order the buff row lists them", function()
		options.Buffs.Enabled = true

		module:StartTesting()

		local row = assert(fills[1], "the buff row previews something").Spells

		-- Lifebloom, Rejuvenation, Germination, Regrowth, Wild Growth, Renew, Riptide.
		AssertOrder(row, { 33763, 774, 155777, 8936, 48438, 139, 61295 })

		options.Buffs.Enabled = false
	end)

	fw.it("draws the debuffs in the order the debuff row lists them", function()
		options.Debuffs.Enabled = true

		module:StartTesting()

		local row = {}

		-- A stand-in is listed as a table carrying its spell id.
		for index, spell in ipairs(assert(fills[1], "the debuff row previews something").Spells) do
			row[index] = type(spell) == "table" and spell.SpellId or spell
		end

		-- Unstable Affliction for the boss and role auras, then Mortal Wounds, Vampiric Touch,
		-- Shadow Word: Pain, Agony, Corruption.
		AssertOrder(row, { testSpells.FrameAuras.Role.SpellId, 115804, 34914, 589, 980, 146739 })

		options.Debuffs.Enabled = false
	end)

	fw.it("draws the whole icon budget, wrapped at the icons per row", function()
		options.Buffs.Enabled = true
		options.Buffs.MaxIcons = 8
		options.Buffs.PerRow = 3

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")

		assert(row:GetUsedSlotCount() == 8,
			"the budget above the line width still draws every icon, got " .. row:GetUsedSlotCount())
		assert(LinesIn(row) == 3, "and wraps them three to a line, got " .. LinesIn(row))

		options.Buffs.MaxIcons = 6
		options.Buffs.PerRow = 3
		options.Buffs.Enabled = false
	end)

	fw.it("hangs every buff line off the right, the corner the live row grows from", function()
		options.Buffs.Enabled = true
		options.Buffs.MaxIcons = 5
		options.Buffs.PerRow = 3

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")
		local starts = StartsIn(row, true)
		local _, _, _, firstX = row.Slots[1].Frame:GetPoint(1)

		assert(#starts == 2, "the budget wrapped onto a second line, got " .. #starts)
		assert(starts[1] == starts[2], "both lines end on the same edge, got " .. Listed(starts))
		assert(firstX == starts[1], "and slot 1 is the icon on it, got " .. firstX)

		options.Buffs.MaxIcons = 6
		options.Buffs.PerRow = 3
		options.Buffs.Enabled = false
	end)

	fw.it("hangs every debuff line off the left, the corner that row grows from", function()
		options.Debuffs.Enabled = true
		options.Debuffs.MaxIcons = 5
		options.Debuffs.PerRow = 3

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")
		-- The boss and role stand-in leads this row larger, so lines and starts are read off the
		-- icons' edges rather than their centres.
		local startByLine = {}

		for index = 1, row.Count do
			local slot = row.Slots[index]

			if slot.IsUsed then
				local _, _, _, x, y = slot.Frame:GetPoint(1)
				local bottom = y - slot.Frame:GetHeight() / 2
				local left = x - slot.Frame:GetWidth() / 2

				startByLine[bottom] = math.min(startByLine[bottom] or left, left)
			end
		end

		local starts = {}

		for _, start in pairs(startByLine) do
			starts[#starts + 1] = start
		end

		local _, _, _, firstX = row.Slots[1].Frame:GetPoint(1)
		local firstLeft = firstX - row.Slots[1].Frame:GetWidth() / 2

		assert(#starts == 2, "the budget wrapped onto a second line, got " .. #starts)
		assert(starts[1] == starts[2], "both lines start on the same edge, got " .. Listed(starts))
		assert(firstLeft == starts[1], "and slot 1 is the icon on it, got " .. firstLeft)

		options.Debuffs.MaxIcons = 3
		options.Debuffs.PerRow = 3
		options.Debuffs.Enabled = false
	end)

	fw.it("keeps a budget narrower than the line width at its own width", function()
		options.Buffs.Enabled = true
		options.Buffs.MaxIcons = 2
		options.Buffs.PerRow = 6

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")
		local expected = 2 * row.Size + row.Spacing

		assert(row:GetUsedSlotCount() == 2, "the budget is what draws, got " .. row:GetUsedSlotCount())
		assert(row.Frame:GetWidth() == expected,
			"and the row is no wider than the icons in it, got " .. row.Frame:GetWidth())

		options.Buffs.MaxIcons = 6
		options.Buffs.PerRow = 3
		options.Buffs.Enabled = false
	end)

	fw.it("draws the spells round again rather than stopping short of the budget", function()
		options.Debuffs.Enabled = true
		options.Debuffs.MaxIcons = 9
		options.Debuffs.PerRow = 3

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")

		assert(#testSpells.FrameAuras.Debuffs < 9, "the debuff list is shorter than this budget")
		assert(row:GetUsedSlotCount() == 9,
			"so it repeats to fill the row, got " .. row:GetUsedSlotCount())

		options.Debuffs.MaxIcons = 3
		options.Debuffs.PerRow = 3
		options.Debuffs.Enabled = false
	end)

	fw.it("previews nothing at all while both sides are off", function()
		module:StartTesting()

		assert(#fills == 0, "a page nobody switched on shows an empty frame, as it does in play")
	end)

	fw.it("leaves nothing behind on the spare frames a raid never fills", function()
		options.Buffs.Enabled = true

		-- One of Blizzard's forty raid frames with nobody on it, which is what the client leaves
		-- sitting hidden for most of a session.
		local spare = _G.CreateFrame("Frame", "CompactRaidFrame1", _G.UIParent)
		spare.healthBar = _G.CreateFrame("Frame", nil, spare)
		spare.GetAttribute = function() end
		spare:Hide()
		_G.CompactRaidFrame1 = spare

		module:StartTesting()
		module:StopTesting()
		partyAuras:Refresh()

		-- A preview that let every empty frame through would leave an entry for each, and every
		-- refresh after it would build that entry a display and its batch of buttons.
		assert(not RowOn(spare), "the empty frame never got a preview row")
		assert(ContainersOn(spare) == 0, "nor a live display once the preview ended")

		_G.CompactRaidFrame1 = nil
	end)

	fw.it("reaches the stand-in frames a solo player sees", function()
		options.Buffs.Enabled = true

		module:StartTesting()

		local drawn = 0

		for _, standIn in ipairs(env.testFrames) do
			if RowOn(standIn) then
				drawn = drawn + 1
			end
		end

		assert(drawn == #env.testFrames, "every stand-in got a row, whether or not its unit exists")

		local standIn = assert(RowOn(env.testFrames[1]))

		module:StopTesting()

		-- The stand-ins leave the frame list with test mode, so the refresh that follows never
		-- walks them: whatever cleared this row did it without being handed the frame.
		assert(standIn:GetUsedSlotCount() == 0, "the stand-in row is cleared too")
	end)
end)

-- The frame hooks the rows install, taken here because the missing buff mark installs its own set
-- later in this file and the environment only remembers the last one.
local partyHooks

---@return table
local function PartyHooks()
	if not partyHooks then
		options.Buffs.Enabled = true
		partyAuras:Refresh()
		partyHooks = assert(env.unitFrameHooks, "the rows installed no frame hooks")
		options.Buffs.Enabled = false
		partyAuras:Refresh()
	end

	return partyHooks
end

fw.describe("Frame Auras - pet frames", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	fw.it("builds nothing on a frame showing a pet", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local frame = NewRaidFrame(36)

		frame.unit = "raidpet36"
		partyAuras:Refresh()

		local built = ContainersOn(frame)

		DropRaidFrame(36)
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(built == 0, "a pet frame was given aura rows, got " .. built)
	end)

	fw.it("leaves a pet frame bare in test mode and once it ends", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local member = NewRaidFrame(38)
		local pet = NewRaidFrame(39)

		pet.unit = "raidpet39"
		module:StartTesting()

		local memberPreview = RowOn(member)
		local petPreview = RowOn(pet)
		local petDuring = ContainersOn(pet)

		module:StopTesting()
		partyAuras:Refresh()

		local petAfter = ContainersOn(pet)

		DropRaidFrame(38)
		DropRaidFrame(39)
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(memberPreview, "the member frame got no preview row")
		assert(petPreview == nil, "the pet frame got a preview row")
		assert(petDuring == 0, "the pet frame got containers during test mode, got " .. petDuring)
		assert(petAfter == 0, "the pet frame got containers after test mode, got " .. petAfter)
	end)

	fw.it("drops the rows on a frame that flips to a pet", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local frame = NewRaidFrame(37)

		partyAuras:Refresh()

		local before = ContainersOn(frame)

		frame.unit = "raidpet37"
		hooks.OnSetUnit(frame)

		local shown = 0

		for _, candidate in ipairs(acm.frames) do
			if candidate._type == "AuraContainer" and candidate:GetParent() == frame
				and candidate:IsShown() then
				shown = shown + 1
			end
		end

		DropRaidFrame(37)
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(before > 0, "the member frame never got rows")
		assert(shown == 0, "the frame kept " .. shown .. " rows after it turned into a pet")
	end)
end)

fw.describe("Frame Auras - frames the client has not shown yet", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	---One of Blizzard's raid frames, off screen, which is how a battleground hands them over
	---before the gates open.
	---@param index number
	---@return table
	local function NewHiddenRaidFrame(index)
		local frame = NewRaidFrame(index)

		frame:Hide()

		return frame
	end

	fw.it("builds on a hidden frame the client has pointed at somebody", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local hidden = NewHiddenRaidFrame(30)

		hooks.OnSetUnit(hidden)
		acm.tickAll(400)

		local built = ContainersOn(hidden)

		DropRaidFrame(30)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(built > 0, "a hidden frame with a real unit on it was turned away, got " .. built)
	end)

	fw.it("draws nothing on it while it is off screen", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local hidden = NewHiddenRaidFrame(31)

		hooks.OnSetUnit(hidden)
		acm.tickAll(400)

		local row = GroupRowOn(hidden, PARTY_BUFF_GROUP)
		local tracking = row and row._enabled

		DropRaidFrame(31)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(row, "the row was built for the frame")
		assert(tracking == false, "the client is weighing every aura against a row nobody can see")
	end)

	fw.it("still waits for a definite answer about who is on a hidden frame", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local hidden = NewHiddenRaidFrame(32)
		local realExists = _G.UnitExists
		-- Building is a batch of buttons the engine can never free, so an answer the client will
		-- not give has to mean "not yet" here as much as it does on a frame that is on screen.
		local secret = wow.markSecret({})

		_G.UnitExists = function()
			return secret
		end

		hooks.OnSetUnit(hidden)

		local built = ContainersOn(hidden)

		_G.UnitExists = realExists
		DropRaidFrame(32)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(built == 0, "a row was built for a unit the client never answered for, got " .. built)
	end)

	fw.it("builds for a unit the client only answers for once it comes into view", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(33)
		local realExists = _G.UnitExists
		local secret = wow.markSecret({})

		-- A battleground before the gates open, with the frame up and pointed at somebody outside
		-- the player's visible world.
		env.phased["raid33"] = true

		_G.UnitExists = function(unit)
			if unit == "raid33" then
				return secret
			end

			return realExists(unit)
		end

		partyAuras:Refresh()

		local beforeView = ContainersOn(frame)

		-- Into view, which the client announces with nothing at all.
		env.phased["raid33"] = nil
		_G.UnitExists = realExists

		acm.tickAll(1)

		local afterView = ContainersOn(frame)

		DropRaidFrame(33)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(beforeView == 0, "the row was built before the client would say who was there")
		assert(afterView > 0, "and coming into view never built it, got " .. afterView)
	end)

	fw.it("watches the unit on a frame that comes on screen between passes", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local frame = NewHiddenRaidFrame(34)
		local realExists = _G.UnitExists
		local secret = wow.markSecret({})

		env.phased["raid34"] = true

		_G.UnitExists = function(unit)
			if unit == "raid34" then
				return secret
			end

			return realExists(unit)
		end

		hooks.OnSetUnit(frame)

		-- On screen, still outside the player's visible world. Nothing has walked this frame since
		-- it appeared, so the only thing that can hand its token to the poller is this hook.
		frame:Show()
		hooks.OnUpdateVisible(frame)
		acm.tickAll(1)

		env.phased["raid34"] = nil
		_G.UnitExists = realExists

		acm.tickAll(1)

		local built = ContainersOn(frame)

		DropRaidFrame(34)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(built > 0, "coming into view never built the row, got " .. built)
	end)

	fw.it("drops the rows on a frame a parent hid", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local frame = NewRaidFrame(35)

		hooks.OnSetUnit(frame)
		acm.tickAll(400)

		local row = GroupRowOn(frame, PARTY_BUFF_GROUP)
		local before = row and row._enabled
		local shownBefore = row and row._shown

		-- A container toggled off in Edit Mode takes its members with it, and none of them get a
		-- hook of their own for that.
		frame:Hide()
		hooks.OnSorted()

		local after = row and row._enabled
		local shownAfter = row and row._shown

		DropRaidFrame(35)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(before == true, "the row never tracked the unit while the frame was up")
		assert(after == false, "the client is still weighing auras for a frame nobody can see")
		assert(shownBefore == true, "the row never went up while the frame was there")
		assert(shownAfter == false, "and it stayed up after the frame went, got " .. tostring(shownAfter))
	end)

	fw.it("zeroes the crowd control budget for a unit outside the visible world", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local frame = NewRaidFrame(36)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = GroupRowOn(frame, DEBUFF_CROWD_CONTROL_GROUP)
		local group = row and row._groups[DEBUFF_CROWD_CONTROL_GROUP]
		local before = group and group.maxFrameCount

		-- Out of the visible world the token is the group's only filter and the engine stops
		-- weighing it, so the head of the row fills with whatever else the unit has.
		env.phased["raid36"] = true

		acm.tickAll(400)

		local after = group and group.maxFrameCount

		env.phased["raid36"] = nil
		DropRaidFrame(36)
		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(group, "the crowd control group was built")
		assert(before > 0, "the group never got a budget while the unit was in view, got " .. tostring(before))
		assert(after == 0, "the group kept its budget out of view, got " .. tostring(after))
	end)
end)

---The debuff group on the container built for a frame, so a test can read what the module handed
---the engine. Nil when the frame has no debuff row at all, which a nil filter set does not mean.
---@param frame table
---@return table?
local function DebuffGroup(frame)
	for _, candidate in ipairs(acm.frames) do
		if candidate._type == "AuraContainer" and candidate:GetParent() == frame then
			local group = candidate._groups[DEBUFF_GROUP]

			if group then
				return group
			end
		end
	end

	return nil
end

fw.describe("Frame Auras - a new player behind a token the frame keeps", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	---Both rows on a fresh raid frame, built and settled.
	---@param index number
	---@return table frame, table buffs, table debuffs
	local function SeatedFrame(index)
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local frame = NewRaidFrame(index)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the frame got a buff row")
		local debuffs = assert(GroupRowOn(frame, DEBUFF_GROUP), "and a debuff row")

		return frame, buffs, debuffs
	end

	---How often a row has been pointed at a unit, and shown. A re-read points it at nobody and
	---back, and the show is the bounce that makes the engine act on it.
	---@param row table
	---@return number setUnits, number shows
	local function Counts(row)
		return row._calls.SetUnit or 0, row._calls.Show or 0
	end

	local function Teardown(index)
		env.inCombat = false
		DropRaidFrame(index)
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end

	fw.it("re-reads both rows on every event that can seat someone new, even mid-fight", function()
		local frame, buffs, debuffs = SeatedFrame(36)
		local failure

		-- Mid-fight, because a parked bounce would leave the last player's icons up until regen.
		env.inCombat = true

		for _, event in ipairs({ "GROUP_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD", "LOADING_SCREEN_DISABLED" }) do
			for _, row in ipairs({ buffs, debuffs }) do
				local setUnits, shows = Counts(row)

				Fire(event)

				local afterSetUnits, afterShows = Counts(row)

				if not failure and (afterSetUnits <= setUnits or afterShows <= shows
					or row:GetUnit() ~= frame.unit) then
					failure = event .. " left a row holding the last player's auras"
				end
			end
		end

		Teardown(36)

		assert(not failure, failure)
	end)

	fw.it("re-reads both rows when the client re-points a frame at the token it already holds", function()
		local hooks = PartyHooks()
		local frame, buffs, debuffs = SeatedFrame(37)
		local buffSetUnits = Counts(buffs)
		local debuffSetUnits = Counts(debuffs)

		hooks.OnSetUnit(frame)

		local buffAfter = Counts(buffs)
		local debuffAfter = Counts(debuffs)

		Teardown(37)

		assert(buffAfter > buffSetUnits, "the buff row kept the last player's auras")
		assert(debuffAfter > debuffSetUnits, "and so did the debuff row")
	end)

	fw.it("re-reads a row whose token moved at once, even mid-fight", function()
		local hooks = PartyHooks()
		local frame, buffs = SeatedFrame(38)

		env.inCombat = true
		frame.unit = "party2"

		local _, shows = Counts(buffs)

		-- A visibility pass queues no re-read of its own, so only the token change can bounce.
		hooks.OnUpdateVisible(frame)

		local unit = buffs:GetUnit()
		local _, afterShows = Counts(buffs)

		Teardown(38)

		assert(unit == "party2", "the row never followed the token, got " .. tostring(unit))
		assert(afterShows > shows, "the bounce was parked until the fight ended")
	end)

	fw.it("leaves the rows alone on a pass that cannot seat anyone new", function()
		local hooks = PartyHooks()
		local frame, buffs, debuffs = SeatedFrame(39)
		local buffSetUnits = Counts(buffs)
		local debuffSetUnits = Counts(debuffs)

		-- A raid fires these constantly, and forty frames re-read on each would be a parse per
		-- frame for nothing.
		hooks.OnUpdateVisible(frame)
		hooks.OnSorted()
		acm.tickAll(1)

		local buffAfter = Counts(buffs)
		local debuffAfter = Counts(debuffs)

		Teardown(39)

		assert(buffAfter == buffSetUnits, "the buff row was re-read for nothing")
		assert(debuffAfter == debuffSetUnits, "and so was the debuff row")
	end)
end)

---The plain group is always the false half of the boss and role partition, whatever the two
---switches on the page are set to, since the game never negates that flag in a filter string.
---@param filters table
local function AssertRestHalf(filters)
	assert(filters.isBossOrRoleAura == false, "the plain group is the half without the boss and role auras")
end

fw.describe("Frame Auras - what the debuff row lets through", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		partyAuras:Refresh()
	end)

	fw.it("narrows the row by the boss and role partition alone with neither switch on", function()
		options.Debuffs.Enabled = true

		-- Its own frame, like the cost tests: a display is built once per frame and kept, so one that
		-- already exists was built under whatever the settings were then.
		local fresh = NewRaidFrame(21)

		partyAuras:Refresh()
		acm.tickAll(400)

		local group = assert(DebuffGroup(fresh), "the frame got a debuff row")
		local filters = assert(group.candidateFilters,
			"the partition is on the group whatever the switches say, since the row always has both halves")

		AssertRestHalf(filters)
		assert(filters.maxDuration == nil and filters.processedAuraType == nil,
			"and with neither switch on there is nothing else to narrow by")

		DropRaidFrame(21)
	end)

	fw.it("asks for a duration bound when the player wants the short ones only", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShortOnly = true

		local fresh = NewRaidFrame(22)

		partyAuras:Refresh()
		acm.tickAll(400)

		local group = assert(DebuffGroup(fresh), "the frame got a debuff row")
		local filters = assert(group.candidateFilters, "the switch put a filter set on the group")

		assert(filters.maxDuration == 60,
			"under a minute is a bound on the whole duration, got " .. tostring(filters.maxDuration))
		AssertRestHalf(filters)

		options.Debuffs.ShortOnly = false
		DropRaidFrame(22)
	end)

	fw.it("asks for the dispel classification when the player wants only what they can take off", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = true

		local fresh = NewRaidFrame(23)

		partyAuras:Refresh()
		acm.tickAll(400)

		local group = assert(DebuffGroup(fresh), "the frame got a debuff row")
		local filters = assert(group.candidateFilters, "the switch put a filter set on the group")

		assert(filters.processedAuraType == DISPEL_TYPE,
			"the engine's own dispel classification is what it filters on")
		AssertRestHalf(filters)

		options.Debuffs.DispellableByMe = false
		DropRaidFrame(23)
	end)

	fw.it("asks for that bound out of the box, which is what the row ships doing", function()
		options.Debuffs.Enabled = true
		-- Back to the shipped answer, which the before_each clears for the tests around this one.
		options.Debuffs.ShortOnly = dbDefaults.Modules.FrameAuras.Debuffs.ShortOnly

		local fresh = NewRaidFrame(25)

		partyAuras:Refresh()
		acm.tickAll(400)

		local group = assert(DebuffGroup(fresh), "the frame got a debuff row")
		local filters = assert(group.candidateFilters,
			"a fresh profile narrows the row without the player touching anything")

		assert(filters.maxDuration == 60,
			"under a minute out of the box, got " .. tostring(filters.maxDuration))
		AssertRestHalf(filters)

		options.Debuffs.ShortOnly = false
		DropRaidFrame(25)
	end)

	fw.it("asks for the dispel classification out of the box, which is what the row ships doing", function()
		options.Debuffs.Enabled = true
		-- Back to the shipped answer, which the before_each clears for the tests around this one.
		options.Debuffs.DispellableByMe = dbDefaults.Modules.FrameAuras.Debuffs.DispellableByMe

		local fresh = NewRaidFrame(28)

		partyAuras:Refresh()
		acm.tickAll(400)

		local group = assert(DebuffGroup(fresh), "the frame got a debuff row")
		local filters = assert(group.candidateFilters,
			"a fresh profile narrows the row without the player touching anything")

		assert(filters.processedAuraType == DISPEL_TYPE,
			"dispel classification out of the box, got " .. tostring(filters.processedAuraType))
		AssertRestHalf(filters)

		options.Debuffs.DispellableByMe = false
		DropRaidFrame(28)
	end)
end)

fw.describe("Frame Auras - what the buff row lets through", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Buffs.Mine = true
		partyAuras:Refresh()
	end)

	fw.it("narrows the row by its own switches alone, whoever cast the buff", function()
		options.Buffs.Enabled = true

		local fresh = NewRaidFrame(26)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
		local group = row._groups[PARTY_BUFF_GROUP]

		assert(group.filterString:find("PLAYER", 1, true),
			"the mine switch reaches the group, got " .. group.filterString)

		-- The engine's own combat narrowing drops buffs the switches above it allow.
		assert(not group.filterString:find("RAID_IN_COMBAT", 1, true),
			"and a fight takes nothing out of the row, got " .. group.filterString)

		-- The "mine" half is a spelling of its own, so a token on one and not the other goes
		-- missing for everyone who turns that switch off.
		options.Buffs.Mine = false
		partyAuras:Refresh()

		-- Losing PLAYER is what proves the refresh published the other spelling.
		assert(not group.filterString:find("PLAYER", 1, true),
			"the switch reached the group, got " .. group.filterString)

		assert(not group.filterString:find("RAID_IN_COMBAT", 1, true),
			"on the everyone-else spelling too, got " .. group.filterString)

		-- Alongside the negation the defensive switch adds, or a defensive would be drawn both here
		-- and on the Important Auras row.
		assert(group.filterString:find("!BIG_DEFENSIVE", 1, true)
			and group.filterString:find("!EXTERNAL_DEFENSIVE", 1, true),
			"without letting the defensives back in, got " .. group.filterString)

		options.Buffs.Mine = true
		DropRaidFrame(26)
	end)
end)

fw.describe("Frame Auras - the font scale and the stack count on each row", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Buffs.FontScale = 1
		options.Debuffs.FontScale = 1
		options.Buffs.CenterStacks = false
		options.Debuffs.CenterStacks = false
		ResetFills()
		partyAuras:Refresh()
	end)

	fw.it("carries both settings into a row that is already on screen", function()
		options.Buffs.Enabled = true

		local fresh = NewRaidFrame(30)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		fw.eq(display.Style.FontScale, 1, "the shipped scale draws the text at its own size")

		-- Dragging either control while the options window is open reaches a display already on
		-- screen, not a freshly built one.
		options.Buffs.FontScale = 2
		options.Buffs.CenterStacks = true
		partyAuras:Refresh()
		acm.tickAll(400)

		fw.eq(display.Style.FontScale, 2, "the display it already had picked the new text size up")
		assert(display.Style.CenterStacks == true, "and the centred count with it")

		options.Buffs.FontScale = 1
		options.Buffs.CenterStacks = false
		DropRaidFrame(30)
	end)

	fw.it("scales each row's text by its own setting", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		options.Buffs.FontScale = 2
		options.Debuffs.FontScale = 0.5

		local fresh = NewRaidFrame(5)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)), "the frame got a buff row")
		local debuffs = assert(DisplayBehind(GroupRowOn(fresh, DEBUFF_GROUP)), "and a debuff row")

		fw.eq(buffs.Style.FontScale, 2, "double the text on the row set that way")
		fw.eq(debuffs.Style.FontScale, 0.5, "and half of it on the row set the other")

		options.Buffs.FontScale = 1
		options.Debuffs.FontScale = 1
		DropRaidFrame(5)
	end)

	fw.it("centres the stack count on the row that asked for it and no other", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		options.Buffs.CenterStacks = true

		local fresh = NewRaidFrame(4)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)), "the frame got a buff row")
		local debuffs = assert(DisplayBehind(GroupRowOn(fresh, DEBUFF_GROUP)), "and a debuff row")

		assert(buffs.Style.CenterStacks == true, "the switch reached the buff row's style")
		assert(debuffs.Style.CenterStacks == false, "and left the debuff row's countdown where it was")

		options.Buffs.CenterStacks = false
		DropRaidFrame(4)
	end)

	fw.it("shows both of them in the preview they are read against", function()
		options.Buffs.Enabled = true
		-- The countdown has to be on, or there is nothing for the centred count to displace.
		options.Buffs.EnableNumbers = true

		module:StartTesting()

		assert(#fills > 0, "the buff row previews something")
		fw.eq(fills[1].FontScale, 1, "the preview starts at the row's own text size")
		assert(fills[1].CenterStackText == nil, "and leaves the count out while the switch is off")
		assert(fills[1].HideNumbers == false, "so the countdown is what the stand-ins draw")

		module:StopTesting()
		ResetFills()
		options.Buffs.FontScale = 2
		options.Buffs.CenterStacks = true
		module:StartTesting()

		fw.eq(fills[1].FontScale, 2, "the preview scales its text with the row")
		assert(fills[1].CenterStackText ~= nil, "and stands a count in the middle of each icon")
		-- The live display folds this in for itself, so only the stand-ins have to be told.
		assert(fills[1].HideNumbers == true, "which takes the countdown's place rather than joining it")

		module:StopTesting()
		options.Buffs.EnableNumbers = false
		options.Buffs.FontScale = 1
		options.Buffs.CenterStacks = false
	end)
end)

fw.describe("Frame Auras - the gap between one icon and the next", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Buffs.Padding = ICON_SPACING
		options.Debuffs.Padding = ICON_SPACING
		ResetFills()
		partyAuras:Refresh()
	end)

	fw.it("ships at the gap the rows were drawn with before the slider existed", function()
		local shipped = dbDefaults.Modules.FrameAuras

		fw.eq(shipped.Buffs.Padding, ICON_SPACING, "the buff row ships at the old gap")
		fw.eq(shipped.Debuffs.Padding, ICON_SPACING, "and so does the debuff row")

		options.Buffs.Enabled = true

		local fresh = NewRaidFrame(31)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		fw.eq(display.Spacing, ICON_SPACING, "and the row is built with it")

		DropRaidFrame(31)
	end)

	fw.it("carries a changed gap into a row already on screen", function()
		options.Buffs.Enabled = true

		local fresh = NewRaidFrame(32)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		-- Dragging the slider while the options window is open reaches a display already on
		-- screen, not a freshly built one.
		options.Buffs.Padding = 4
		partyAuras:Refresh()
		acm.tickAll(400)

		fw.eq(display.Spacing, 4, "the display it already had picked the new gap up")

		DropRaidFrame(32)
	end)

	fw.it("spaces each row by its own setting", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		options.Buffs.Padding = MAX_PADDING
		options.Debuffs.Padding = MIN_PADDING

		local fresh = NewRaidFrame(33)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)), "the frame got a buff row")
		local debuffs = assert(DisplayBehind(GroupRowOn(fresh, DEBUFF_GROUP)), "and a debuff row")

		fw.eq(buffs.Spacing, MAX_PADDING, "the top of the range on the row set that way")
		fw.eq(debuffs.Spacing, MIN_PADDING, "and no gap at all on the row set the other")

		DropRaidFrame(33)
	end)

	fw.it("holds a hand-edited profile inside the range the slider offers", function()
		options.Buffs.Enabled = true
		options.Buffs.Padding = 99

		local fresh = NewRaidFrame(34)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		fw.eq(display.Spacing, MAX_PADDING, "a gap past the top of the range comes back to it")

		options.Buffs.Padding = -8
		partyAuras:Refresh()
		acm.tickAll(400)

		fw.eq(display.Spacing, MIN_PADDING, "and a negative one comes back to the bottom")

		DropRaidFrame(34)
	end)

	fw.it("falls back to the shipped gap for a value that is not a number", function()
		options.Buffs.Enabled = true
		options.Buffs.Padding = "wide"

		local fresh = NewRaidFrame(35)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		fw.eq(display.Spacing, ICON_SPACING, "the row draws at the gap it ships with")

		DropRaidFrame(35)
	end)

	fw.it("spaces the preview exactly as the live row is spaced", function()
		options.Buffs.Enabled = true

		module:StartTesting()

		local row = assert(RowOn(memberFrame), "the party frame got a preview row")

		fw.eq(row.Spacing, ICON_SPACING, "the preview starts at the row's own gap")

		-- The container is built once and kept, so a slider the player drags afterwards only
		-- reaches it through the refresh rather than through a fresh build.
		module:StopTesting()
		ResetFills()
		options.Buffs.Padding = MAX_PADDING
		module:StartTesting()

		local again = assert(RowOn(memberFrame), "the preview row is still there")

		assert(again == row, "and it is the container the first pass built")
		fw.eq(again.Spacing, MAX_PADDING, "which now leaves the wider gap the row does")

		module:StopTesting()
	end)
end)

fw.describe("Frame Auras - the direction of the cooldown swipe", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Buffs.ReverseCooldown = true
		options.Debuffs.ReverseCooldown = true
		ResetFills()
		partyAuras:Refresh()
	end)

	fw.it("ships reversed on both rows, the way they were always drawn", function()
		local shipped = dbDefaults.Modules.FrameAuras

		assert(shipped.Buffs.ReverseCooldown == true, "the buff row ships reversed")
		assert(shipped.Debuffs.ReverseCooldown == true, "and so does the debuff row")
	end)

	fw.it("turns the swipe round on the row that asked and no other", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		options.Buffs.ReverseCooldown = false

		local fresh = NewRaidFrame(31)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)), "the frame got a buff row")
		local debuffs = assert(DisplayBehind(GroupRowOn(fresh, DEBUFF_GROUP)), "and a debuff row")

		assert(buffs.Style.ReverseCooldown == false, "the switch reached the buff row's style")
		assert(debuffs.Style.ReverseCooldown == true, "and left the debuff row swiping the other way")

		options.Buffs.ReverseCooldown = true
		DropRaidFrame(31)
	end)

	fw.it("carries a changed direction into a row already on screen", function()
		options.Buffs.Enabled = true

		local fresh = NewRaidFrame(32)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		assert(display.Style.ReverseCooldown == true, "the row starts where it ships")

		options.Buffs.ReverseCooldown = false
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(display.Style.ReverseCooldown == false, "the display it already had turned round")

		options.Buffs.ReverseCooldown = true
		DropRaidFrame(32)
	end)

	fw.it("swipes the preview the way the live row will", function()
		options.Buffs.Enabled = true

		module:StartTesting()

		assert(#fills > 0, "the buff row previews something")
		assert(fills[1].ReverseCooldown == true, "the preview starts reversed like the row")

		module:StopTesting()
		ResetFills()
		options.Buffs.ReverseCooldown = false
		module:StartTesting()

		assert(fills[1].ReverseCooldown == false, "and follows the switch rather than staying put")

		options.Buffs.ReverseCooldown = true
		module:StopTesting()
	end)

	fw.it("leaves a profile written before the switch existed swiping as it did", function()
		options.Buffs.Enabled = true
		options.Buffs.ReverseCooldown = nil

		local fresh = NewRaidFrame(33)

		partyAuras:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(GroupRowOn(fresh, PARTY_BUFF_GROUP)),
			"the frame got a buff row")

		assert(display.Style.ReverseCooldown == true, "a missing key still draws the reversed swipe")

		options.Buffs.ReverseCooldown = true
		DropRaidFrame(33)
	end)
end)

---The container the debuff row draws through on a frame, found by the group every one of them
---carries whatever the switches say.
---@param frame table
---@return table?
local function DebuffRow(frame)
	return GroupRowOn(frame, DEBUFF_GROUP)
end

fw.describe("Frame Auras - crowd control at the head of the debuff row", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()
	end)

	fw.it("keeps crowd control out of the row until the player asks for it", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(31)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP] == nil,
			"a switch that is off builds no group, and a group is a batch of buttons")
		assert(row._groups[DEBUFF_GROUP].filterString:find("!CROWD_CONTROL", 1, true),
			"and the row negates it, which is what keeps one aura out of both halves")

		DropRaidFrame(31)
	end)

	fw.it("leads the row with a group of its own, drawn 40% larger than the rest", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(32)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the group")
		local plain = row._groups[DEBUFF_GROUP]

		assert(cc.filterString:find("CROWD_CONTROL", 1, true)
			and not cc.filterString:find("!CROWD_CONTROL", 1, true),
			"the head of the row is the crowd control half of it, got " .. tostring(cc.filterString))
		assert(cc.layout.layoutIndex < plain.layout.layoutIndex, "and it is laid out ahead of the rest")

		local size = plain.layout.elementHeight

		assert(size > 0, "the row has a size to be measured against")
		assert(math.abs(cc.layout.elementHeight - size * LEAD_SCALE) < 0.01,
			"the engine spaces the head of the row at the larger size, got " .. tostring(cc.layout.elementHeight))
		assert(math.abs(cc.buttons[1]:GetHeight() - size * LEAD_SCALE) < 0.01,
			"and the button is drawn at it, got " .. tostring(cc.buttons[1]:GetHeight()))
		assert(math.abs(plain.buttons[1]:GetHeight() - size) < 0.01,
			"while the rest of the row keeps the row's own size")

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(32)
	end)

	fw.it("draws the head of the row at the lead size setting, and moves a row already built", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(33)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = row._groups[DEBUFF_CROWD_CONTROL_GROUP]
		local role = row._groups[DEBUFF_ROLE_GROUP]
		local size = row._groups[DEBUFF_GROUP].layout.elementHeight

		assert(math.abs(cc.layout.elementHeight - size * LEAD_SCALE) < 0.01, "the setting ships at the old size")

		local line = row._flowMaxLineSize

		options.Debuffs.LeadScale = 1.8
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(math.abs(cc.layout.elementHeight - size * 1.8) < 0.01,
			"the crowd control group follows the setting, got " .. tostring(cc.layout.elementHeight))
		assert(math.abs(role.layout.elementHeight - size * 1.8) < 0.01,
			"and so does the boss and role group, got " .. tostring(role.layout.elementHeight))
		assert(math.abs(cc.buttons[1]:GetHeight() - size * 1.8) < 0.01,
			"down to the buttons already drawn, got " .. tostring(cc.buttons[1]:GetHeight()))
		assert(math.abs(row._groups[DEBUFF_GROUP].buttons[1]:GetHeight() - size) < 0.01,
			"while the rest of the row stays at the row's size")
		assert(row._flowMaxLineSize > line,
			"and the wrap cap grows with the scale, got " .. tostring(row._flowMaxLineSize) .. " from " .. tostring(line))

		options.Debuffs.LeadScale = dbDefaults.Modules.FrameAuras.Debuffs.LeadScale
		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(33)
	end)

	fw.it("holds three icons at the head of the row for each of crowd control and the boss and role auras", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.MaxIcons = 9

		local fresh = NewRaidFrame(34)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP].maxFrameCount == 3,
			"crowd control is capped at three, got " .. tostring(row._groups[DEBUFF_CROWD_CONTROL_GROUP].maxFrameCount))
		assert(row._groups[DEBUFF_ROLE_GROUP].maxFrameCount == 3,
			"and so are the boss and role auras, got " .. tostring(row._groups[DEBUFF_ROLE_GROUP].maxFrameCount))

		options.Debuffs.MaxIcons = dbDefaults.Modules.FrameAuras.Debuffs.MaxIcons
		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(34)
	end)

	fw.it("widens the line by exactly what its scaled groups claim, role and crowd control both", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		-- A row wide enough and deep enough for the scaled group to buy a whole extra icon, which
		-- is what a budget as big as the row's did.
		options.Debuffs.PerRow = 4
		options.Debuffs.MaxIcons = 4

		local fresh = NewRaidFrame(20)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the row carries the crowd control group")

		assert(cc.maxFrameCount == LEAD_MAX_ICONS,
			"the group takes its own cap, not the row's, got " .. tostring(cc.maxFrameCount))

		-- What a row of plain icons alone would wrap at.
		local size = row._groups[DEBUFF_GROUP].layout.elementHeight
		local plain = options.Debuffs.PerRow * (size + ICON_SPACING)
		-- The role group leads the row too, at the same scale and the same cap, so the row carries
		-- two claims rather than one.
		local scaledGroups = 2
		local claimed = scaledGroups * math.min(LEAD_MAX_ICONS, options.Debuffs.PerRow) * size * (LEAD_SCALE - 1)

		assert(math.floor(row._flowMaxLineSize / (size + ICON_SPACING)) == options.Debuffs.PerRow + 2,
			"the widened line now takes two more icons than PerRow asked for, which is the cost of the larger lead icons, got "
				.. tostring(row._flowMaxLineSize))
		assert(math.abs((row._flowMaxLineSize - plain) - claimed) < 0.01,
			"the widening is what the scaled groups claim, not a cap held under it, got "
				.. tostring(row._flowMaxLineSize - plain))

		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.PerRow = dbDefaults.Modules.FrameAuras.Debuffs.PerRow
		options.Debuffs.MaxIcons = dbDefaults.Modules.FrameAuras.Debuffs.MaxIcons
		DropRaidFrame(20)
	end)

	fw.it("gives the group to a row that was built before the switch was thrown", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(33)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP] == nil, "built without the group")

		local capped = row._flowMaxLineSize

		assert(capped and capped > 0, "and a line to wrap at")

		options.Debuffs.ShowCrowdControl = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(ContainersOn(fresh) == 1, "nothing built a second row for the frame")

		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP],
			"the row it already had grew the group, rather than waiting out a reload")

		assert(cc.maxFrameCount > 0, "with a budget to draw on")
		assert(row._flowMaxLineSize > capped,
			"and the line it wraps at made room for the larger icon, got " .. tostring(row._flowMaxLineSize))

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(33)
	end)

	fw.it("closes the group down again when the switch goes off", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(34)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the group is there while the switch is on")

		assert(cc.maxFrameCount > 0, "and drawing")

		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(cc.maxFrameCount == 0, "the switch closes the budget, which is all a group can be told")

		DropRaidFrame(34)
	end)

	-- The switch can move while a row is still being built.
	fw.it("hands the group to a row mid-build, and draws it first anyway", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(36)

		-- No pump: the row exists, but the walker has yet to declare a thing on it.
		partyAuras:Refresh()

		options.Debuffs.ShowCrowdControl = true
		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the group went in with the rest of the build")

		assert(cc.layout.layoutIndex < row._groups[DEBUFF_GROUP].layout.layoutIndex,
			"and leads the row, though it was declared after it")

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(36)
	end)

	fw.it("narrows the head of the row by whatever the rest of it is narrowed by", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.ShortOnly = true

		local fresh = NewRaidFrame(35)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the group")

		assert(cc.candidateFilters and cc.candidateFilters.maxDuration == 60,
			"the duration bound is about the row, not about one category of it")

		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.ShortOnly = false
		DropRaidFrame(35)
	end)

	fw.it("never narrows crowd control by the dispellable switch, unlike the rest of the row", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.DispellableByMe = true

		local fresh = NewRaidFrame(39)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the group")
		local plain = assert(row._groups[DEBUFF_GROUP], "and the plain group behind it")

		assert(cc.candidateFilters and cc.candidateFilters.processedAuraType == nil,
			"a spec's inability to dispel a stun is not a reason to hide it, got "
				.. tostring(cc.candidateFilters and cc.candidateFilters.processedAuraType))
		assert(plain.candidateFilters and plain.candidateFilters.processedAuraType == DISPEL_TYPE,
			"while the plain group behind it still narrows by it")

		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.DispellableByMe = false
		DropRaidFrame(39)
	end)

	fw.it("rings every group on the row whether or not the debuff carries a dispel type", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.ColorByDispelType = true

		local fresh = NewRaidFrame(37)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the group")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the role group always builds")
		local plain = assert(row._groups[DEBUFF_GROUP], "and the plain group behind it")

		assert((cc.buttons[1]._calls.AddDispelTypeTexture or 0) > 0,
			"the crowd control border is handed to the engine, which is the only thing that knows the type")
		assert((role.buttons[1]._calls.AddDispelTypeTexture or 0) > 0,
			"the row's one switch reaches the boss and role group too")
		assert((plain.buttons[1]._calls.AddDispelTypeTexture or 0) > 0,
			"and the plain group behind it")

		local ccRegistered = cc.buttons[1]._lastArgs.AddDispelTypeTexture
		local roleRegistered = role.buttons[1]._lastArgs.AddDispelTypeTexture
		local plainRegistered = plain.buttons[1]._lastArgs.AddDispelTypeTexture

		assert(ccRegistered[2].showWithoutDispelType == true,
			"a physical stun still gets a ring, having no dispel type to be coloured by")
		assert(roleRegistered[2].showWithoutDispelType == true,
			"and so does a boss or role debuff the game gives no type")
		assert(plainRegistered[2].showWithoutDispelType == true,
			"and a plain one, which is where a stun outside the crowd control group lands")

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(37)
	end)

	fw.it("takes the ring off a row that is already drawing when the switch goes off", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.ColorByDispelType = false

		local fresh = NewRaidFrame(38)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the group")

		assert((cc.buttons[1]._calls.AddDispelTypeTexture or 0) == 0, "nothing is registered with it off")

		options.Debuffs.ColorByDispelType = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert((cc.buttons[1]._calls.AddDispelTypeTexture or 0) > 0,
			"the buttons the row already had take the ring, rather than waiting out a reload")

		local cleared = cc.buttons[1]._calls.ClearDispelTypeTextures

		options.Debuffs.ColorByDispelType = false
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(cc.buttons[1]._calls.ClearDispelTypeTextures > cleared,
			"and switching it off again hands the border back")

		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.ColorByDispelType = true
		DropRaidFrame(38)
	end)
end)

fw.describe("Frame Auras - the boss and role auras leading the debuff row", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()
	end)

	fw.it("leads the row ahead of crowd control, whatever that switch says", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(11)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row always carries the role group")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the crowd control group")
		local plain = row._groups[DEBUFF_GROUP]

		assert(role.layout.layoutIndex < cc.layout.layoutIndex, "it leads crowd control")
		assert(cc.layout.layoutIndex < plain.layout.layoutIndex, "which leads the rest of the row")

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(11)
	end)

	fw.it("still leads the row with crowd control switched off", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(12)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group without being asked")
		local plain = row._groups[DEBUFF_GROUP]

		assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP] == nil, "crowd control is off")
		assert(role.layout.layoutIndex < plain.layout.layoutIndex, "and the role group still leads")

		DropRaidFrame(12)
	end)

	fw.it("takes the boss and role half of the partition, leaving crowd control and the rest without it", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(13)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "the switch built the crowd control group")
		local plain = row._groups[DEBUFF_GROUP]

		local roleFilters = assert(role.candidateFilters, "the role group is handed a filter set")
		local ccFilters = assert(cc.candidateFilters, "so is crowd control")
		local plainFilters = assert(plain.candidateFilters, "and so is the rest of the row")

		assert(roleFilters.isBossOrRoleAura == true, "the group takes the boss and role auras and nothing else")
		assert(ccFilters.isBossOrRoleAura == nil, "crowd control carries no boss and role flag of its own")
		AssertRestHalf(plainFilters)

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(13)
	end)

	fw.it("keeps crowd control out of the role group's filter string, whatever the switch says", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(40)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")

		assert(role.filterString:find("!CROWD_CONTROL", 1, true),
			"a crowd control debuff the game also flags as boss or role still has to land in its own group, got "
				.. tostring(role.filterString))

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(40)
	end)

	fw.it("negates crowd control with that switch off, so nothing on the row draws a stun", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(40)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")

		assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP] == nil, "crowd control has no group of its own")
		assert(role.filterString:find("!CROWD_CONTROL", 1, true),
			"and the one group that could still have drawn it keeps it out, got " .. tostring(role.filterString))

		DropRaidFrame(40)
	end)

	fw.it("keeps its filter string closed to crowd control on a row already built, whatever the switch does", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(40)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")

		assert(role.filterString:find("!CROWD_CONTROL", 1, true), "it starts closed to crowd control")

		options.Debuffs.ShowCrowdControl = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(role.filterString:find("!CROWD_CONTROL", 1, true),
			"the switch going on does not reopen it, got " .. tostring(role.filterString))

		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(role.filterString:find("!CROWD_CONTROL", 1, true),
			"and going off again leaves it exactly where it was, got " .. tostring(role.filterString))

		DropRaidFrame(40)
	end)

	fw.it("narrows by duration on both halves of the partition, and by dispellable on the plain half only", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShortOnly = true
		options.Debuffs.DispellableByMe = true

		local fresh = NewRaidFrame(14)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")
		local roleFilters = assert(role.candidateFilters, "with a filter set on it")
		local plainFilters = assert(row._groups[DEBUFF_GROUP].candidateFilters, "and on the rest of the row")

		assert(roleFilters.maxDuration == 60,
			"the duration switch narrows the role group too, not only the rest of the row")
		assert(roleFilters.processedAuraType == nil,
			"but the dispellable switch leaves it alone, got " .. tostring(roleFilters.processedAuraType))
		assert(plainFilters.maxDuration == 60 and plainFilters.processedAuraType == DISPEL_TYPE,
			"which the rest of the row still carries")
		assert(roleFilters.isBossOrRoleAura == true, "without losing the partition")

		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		DropRaidFrame(14)
	end)

	fw.it("caps its budget at the row's own slider where that is smaller", function()
		options.Debuffs.Enabled = true
		options.Debuffs.MaxIcons = 1

		local fresh = NewRaidFrame(15)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")

		assert(role.maxFrameCount == 1,
			"the row's slider wins under the group's own cap, got " .. tostring(role.maxFrameCount))

		options.Debuffs.MaxIcons = dbDefaults.Modules.FrameAuras.Debuffs.MaxIcons
		DropRaidFrame(15)
	end)

	fw.it("never needs the switch that gates crowd control, unlike the group ahead of it", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(16)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")

		assert(role.maxFrameCount == math.min(options.Debuffs.MaxIcons, LEAD_MAX_ICONS),
			"the budget is never zeroed by a switch, got " .. tostring(role.maxFrameCount))

		DropRaidFrame(16)
	end)

	fw.it("re-publishes the right filter set to each of the three groups when the switches flip", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(29)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "and the crowd control group")
		local plain = row._groups[DEBUFF_GROUP]

		assert(role.candidateFilters.maxDuration == nil, "nothing narrows the row yet")

		options.Debuffs.ShortOnly = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(role.candidateFilters.maxDuration == 60, "the role group picked up the new bound")
		assert(role.candidateFilters.isBossOrRoleAura == true, "without losing its own half of the partition")
		assert(cc.candidateFilters.maxDuration == 60 and cc.candidateFilters.isBossOrRoleAura == nil,
			"crowd control picked up the same bound, with no boss and role flag of its own")
		assert(plain.candidateFilters.maxDuration == 60 and plain.candidateFilters.isBossOrRoleAura == false,
			"and so did the plain group behind it")

		options.Debuffs.ShortOnly = false
		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(29)
	end)
end)

fw.describe("Frame Auras - how the debuff row ranks what it shows", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()
	end)

	fw.it("ranks every group by an order that cannot throw on an aura the classification skipped", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(17)

		partyAuras:Refresh()
		acm.tickAll(400)

		-- Switched on after the build, so the group added to a row already drawing is covered too.
		for _, dispellable in ipairs({ false, true }) do
			options.Debuffs.DispellableByMe = dispellable
			options.Debuffs.ShowCrowdControl = true
			partyAuras:Refresh()
			acm.tickAll(400)

			local row = assert(DebuffRow(fresh), "the frame got a debuff row")

			for _, key in ipairs({ DEBUFF_ROLE_GROUP, DEBUFF_CROWD_CONTROL_GROUP, DEBUFF_DISPEL_GROUP, DEBUFF_GROUP }) do
				local group = assert(row._groups[key], key .. " is on the row")

				assert(group.sortMethod == DEFAULT_SORT,
					"the raid frame order throws on a pair only one of which was classified, so "
						.. key .. " with the switch " .. tostring(dispellable) .. " got "
						.. tostring(group.sortMethod))
			end
		end

		options.Debuffs.DispellableByMe = false
		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(17)
	end)

	fw.it("asks the engine to classify every aura while the dispellable switch wants it", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = true

		local fresh = NewRaidFrame(18)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(row._processingPolicy == PROCESS_AURA_POLICY,
			"the switch filters on what that pass writes, got " .. tostring(row._processingPolicy))

		options.Debuffs.DispellableByMe = false
		DropRaidFrame(18)
	end)

	fw.it("leaves the classification off when nothing reads it", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(19)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(row._processingPolicy == NO_PROCESS_POLICY,
			"a pass per aura on every unit, for a field nothing reads, got "
				.. tostring(row._processingPolicy))

		DropRaidFrame(19)
	end)

	fw.it("draws the rest of the row in one group, so the whole budget is one pool", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = true
		options.Debuffs.MaxIcons = 4

		local fresh = NewRaidFrame(24)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local count = 0

		for _ in pairs(row._groups) do
			count = count + 1
		end

		-- The role group always leads the row, crowd control off or not, so "one pool" means the
		-- role group plus the one group everything else shares.
		assert(count == 2, "the row is the role group and one more, got " .. count)
		assert(row._groups[DEBUFF_GROUP].maxFrameCount == 4,
			"and it draws on the whole slider, got " .. tostring(row._groups[DEBUFF_GROUP].maxFrameCount))
		assert(row._groups[DEBUFF_ROLE_GROUP].maxFrameCount == LEAD_MAX_ICONS,
			"but the role group still takes its own cap, not the row's, got "
				.. tostring(row._groups[DEBUFF_ROLE_GROUP].maxFrameCount))

		options.Debuffs.DispellableByMe = false
		options.Debuffs.MaxIcons = dbDefaults.Modules.FrameAuras.Debuffs.MaxIcons
		DropRaidFrame(24)
	end)
end)

---Whether a filter string carries a token, exactly, and not as a stray substring of a longer or
---negated one. The engine sorts a filter string's tokens alphabetically before it ever reaches a
---container, so the token this looks for can land anywhere in it.
---@param filterString string
---@param token string
---@return boolean
local function HasFilterToken(filterString, token)
	return ("|" .. filterString .. "|"):find("|" .. token .. "|", 1, true) ~= nil
end

fw.describe("Frame Auras - the raid half of the dispellable switch", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		options.Debuffs.DispellableByRaid = false
		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()
	end)

	fw.it("narrows the plain group by what the raid can dispel, and leaves role and crowd control alone", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByRaid = true
		options.Debuffs.ShowCrowdControl = true

		local fresh = NewRaidFrame(4)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local role = assert(row._groups[DEBUFF_ROLE_GROUP], "the row carries the role group")
		local plain = assert(row._groups[DEBUFF_GROUP], "and the plain group behind it")
		local cc = assert(row._groups[DEBUFF_CROWD_CONTROL_GROUP], "and the crowd control group")

		assert(not HasFilterToken(role.filterString, "DISPELLABLE"),
			"an undispellable boss aura still shows, got " .. tostring(role.filterString))
		assert(HasFilterToken(plain.filterString, "DISPELLABLE"),
			"the plain group behind it narrows to what the raid can dispel, got " .. tostring(plain.filterString))
		assert(not HasFilterToken(cc.filterString, "DISPELLABLE"),
			"a spec's inability to dispel a stun is not a reason to hide it, got " .. tostring(cc.filterString))

		options.Debuffs.DispellableByRaid = false
		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(4)
	end)

	fw.it("stops narrowing per aura once the raid half carries it, whatever the by-me half says", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = true
		options.Debuffs.DispellableByRaid = true

		local fresh = NewRaidFrame(5)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local plain = assert(row._groups[DEBUFF_GROUP], "the row carries the plain group")

		assert(plain.candidateFilters and plain.candidateFilters.processedAuraType == nil,
			"the raid filter component narrows the plain group now, not the per-aura classification")
		assert(row._processingPolicy == NO_PROCESS_POLICY,
			"and nothing asks the engine to classify an aura nobody reads a classification for, got "
				.. tostring(row._processingPolicy))

		options.Debuffs.DispellableByMe = false
		options.Debuffs.DispellableByRaid = false
		DropRaidFrame(5)
	end)

	fw.it("republishes the plain group's filter when the switch flips on a row already built", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(6)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(DebuffRow(fresh), "the frame got a debuff row")
		local plain = assert(row._groups[DEBUFF_GROUP], "the row carries the plain group")

		assert(not HasFilterToken(plain.filterString, "DISPELLABLE"), "it starts with the switch off")

		options.Debuffs.DispellableByRaid = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(HasFilterToken(plain.filterString, "DISPELLABLE"),
			"the switch going on republishes the same group's filter, got " .. tostring(plain.filterString))

		options.Debuffs.DispellableByRaid = false
		DropRaidFrame(6)
	end)
end)

---What the engine was last told about one row's countdown numbers, read off the first button the
---row built. Every button on a row is styled from the one style, so the first speaks for the lot.
---@param row table An aura container.
---@param groupKey string
---@return boolean
local function NumbersHiddenOn(row, groupKey)
	local button = assert(row._groups[groupKey].buttons[1], "the group built a button")
	local cooldown = assert(button._lastArgs.SetDurationCooldown, "the button was given a cooldown")[1]

	return cooldown._lastArgs.SetHideCountdownNumbers[1]
end

---How visible one row's stack count is, read off the same button. The engine owns the text, so
---alpha is all the display gets to say about it.
---@param row table An aura container.
---@param groupKey string
---@return number
local function StackAlphaOn(row, groupKey)
	local button = assert(row._groups[groupKey].buttons[1], "the group built a button")
	local stacks = assert(button._lastArgs.SetApplicationCount, "the button was given a count")[1]

	return stacks._lastArgs.SetAlpha[1]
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

fw.describe("Frame Auras - debuffs you can dispel leading the plain group", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.ShortOnly = false
		options.Debuffs.DispellableByMe = false
		options.Debuffs.DispellableByRaid = false
		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.ColorByDispelType = false
		options.Debuffs.LeadNumbersOnly = false
		options.Debuffs.EnableNumbers = true
		db.DisableNumbers = false
		partyAuras:Refresh()
	end)

	---Builds a raid row for one frame under the current settings and walks it to completion.
	---@param index number
	---@return table frame
	---@return table row
	local function BuildRow(index)
		local frame = NewRaidFrame(index)

		partyAuras:Refresh()
		acm.tickAll(400)

		return frame, assert(DebuffRow(frame), "the frame got a debuff row")
	end

	fw.it("builds the dispel group between crowd control and the plain group", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true

		local _, row = BuildRow(1)
		local role = row._groups[DEBUFF_ROLE_GROUP]
		local cc = row._groups[DEBUFF_CROWD_CONTROL_GROUP]
		local dispel = assert(row._groups[DEBUFF_DISPEL_GROUP], "the row carries the dispel group")
		local plain = row._groups[DEBUFF_GROUP]

		assert(HasFilterToken(dispel.filterString, "RAID"),
			"it takes what the player can dispel, got " .. tostring(dispel.filterString))
		assert(HasFilterToken(dispel.filterString, "!CROWD_CONTROL"),
			"and never a stun, got " .. tostring(dispel.filterString))
		assert(HasFilterToken(plain.filterString, "!RAID"),
			"the plain group takes the rest, got " .. tostring(plain.filterString))
		assert(not HasFilterToken(plain.filterString, "RAID"), "and not the same debuffs twice")
		assert(role.layout.layoutIndex < cc.layout.layoutIndex, "role leads crowd control")
		assert(cc.layout.layoutIndex < dispel.layout.layoutIndex, "which leads the dispel group")
		assert(dispel.layout.layoutIndex < plain.layout.layoutIndex, "which leads the plain group")
		assert(dispel.maxFrameCount == options.Debuffs.MaxIcons,
			"the dispel group has the row's budget of its own, got " .. tostring(dispel.maxFrameCount))
		assert(dispel.candidateFilters and dispel.candidateFilters.isBossOrRoleAura == false,
			"and leaves the boss and role auras to their own group")

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(1)
	end)

	fw.it("builds no dispel group while Dispellable by me narrows the plain group already", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = true

		local _, row = BuildRow(2)

		assert(row._groups[DEBUFF_DISPEL_GROUP] == nil, "a group its own sibling would empty is a waste of buttons")
		assert(not HasFilterToken(row._groups[DEBUFF_GROUP].filterString, "RAID")
			and not HasFilterToken(row._groups[DEBUFF_GROUP].filterString, "!RAID"),
			"and the plain group is not split, got " .. tostring(row._groups[DEBUFF_GROUP].filterString))

		options.Debuffs.DispellableByMe = false
		DropRaidFrame(2)
	end)

	fw.it("adds the group to a row built without it, and closes it again", function()
		options.Debuffs.Enabled = true
		options.Debuffs.DispellableByMe = true

		local _, row = BuildRow(3)

		assert(row._groups[DEBUFF_DISPEL_GROUP] == nil, "it starts without the group")

		options.Debuffs.DispellableByMe = false
		partyAuras:Refresh()
		acm.tickAll(400)

		local dispel = assert(row._groups[DEBUFF_DISPEL_GROUP], "switching it off hands a built row the group")
		local plain = row._groups[DEBUFF_GROUP]

		assert(dispel.maxFrameCount == options.Debuffs.MaxIcons, "it takes the row's budget")
		assert(HasFilterToken(plain.filterString, "!RAID"),
			"and the plain group splits, got " .. tostring(plain.filterString))
		assert(dispel.layout.layoutIndex < plain.layout.layoutIndex, "though it was declared last, it leads")
		assert(dispel.sortMethod == DEFAULT_SORT,
			"and is ranked by the order that cannot throw, got " .. tostring(dispel.sortMethod))

		options.Debuffs.DispellableByMe = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(dispel.maxFrameCount == 0, "switching it back on closes the group, got " .. tostring(dispel.maxFrameCount))
		assert(not HasFilterToken(plain.filterString, "!RAID"),
			"and unsplits the plain group, got " .. tostring(plain.filterString))

		options.Debuffs.DispellableByMe = false
		DropRaidFrame(3)
	end)

	fw.it("splits the raid's dispellable debuffs the same way, and follows the switch", function()
		options.Debuffs.Enabled = true

		local _, row = BuildRow(4)
		local dispel = row._groups[DEBUFF_DISPEL_GROUP]
		local plain = row._groups[DEBUFF_GROUP]

		assert(not HasFilterToken(dispel.filterString, "DISPELLABLE"), "it starts without the raid half")

		options.Debuffs.DispellableByRaid = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(HasFilterToken(dispel.filterString, "DISPELLABLE") and HasFilterToken(dispel.filterString, "RAID"),
			"mine first within the raid's, got " .. tostring(dispel.filterString))
		assert(HasFilterToken(plain.filterString, "DISPELLABLE") and HasFilterToken(plain.filterString, "!RAID"),
			"then the raid's rest, got " .. tostring(plain.filterString))

		options.Debuffs.DispellableByRaid = false
		DropRaidFrame(4)
	end)

	fw.it("undoes the split for a unit outside the visible world", function()
		options.Debuffs.Enabled = true

		local _, row = BuildRow(5)
		local dispel = row._groups[DEBUFF_DISPEL_GROUP]
		local plain = row._groups[DEBUFF_GROUP]

		assert(dispel.maxFrameCount > 0 and HasFilterToken(plain.filterString, "!RAID"), "in view the split is on")

		env.phased["raid5"] = true
		acm.tickAll(400)

		local budgetOut = dispel.maxFrameCount
		local plainOut = plain.filterString

		env.phased["raid5"] = nil
		acm.tickAll(400)

		options.Debuffs.Enabled = false
		DropRaidFrame(5)

		assert(budgetOut == 0, "the dispel group keeps no budget out of view, got " .. tostring(budgetOut))
		assert(not HasFilterToken(plainOut, "!RAID") and not HasFilterToken(plainOut, "RAID"),
			"and the plain group takes everything, got " .. tostring(plainOut))
		assert(dispel.maxFrameCount > 0, "coming back restores the budget, got " .. tostring(dispel.maxFrameCount))
		assert(HasFilterToken(plain.filterString, "!RAID"),
			"and the plain filter, got " .. tostring(plain.filterString))
	end)

	fw.it("takes the countdown off the dispel group with the rest of the plain row", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.LeadNumbersOnly = true

		local _, row = BuildRow(6)

		assert(NumbersHiddenOn(row, DEBUFF_DISPEL_GROUP) == true, "the dispel group is part of the plain row")
		assert(NumbersHiddenOn(row, DEBUFF_CROWD_CONTROL_GROUP) == false, "crowd control keeps its own")

		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.LeadNumbersOnly = false
		DropRaidFrame(6)
	end)

	fw.it("rings the dispel group in the game's dispel colours", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ColorByDispelType = true

		local _, row = BuildRow(7)
		local dispel = row._groups[DEBUFF_DISPEL_GROUP]

		assert((dispel.buttons[1]._calls.AddDispelTypeTexture or 0) > 0,
			"the one switch on the row reaches the dispel group")

		options.Debuffs.ColorByDispelType = false
		DropRaidFrame(7)
	end)
end)

fw.describe("Frame Auras - the countdown numbers on one row", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Buffs.EnableNumbers = true
		options.Debuffs.EnableNumbers = true
		db.DisableNumbers = false
		ResetFills()
		partyAuras:Refresh()
	end)

	fw.it("drops them on the row that asked and leaves the other one counting", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true
		options.Buffs.EnableNumbers = false

		local fresh = NewRaidFrame(26)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
		local debuffs = assert(DebuffRow(fresh), "and a debuff row")

		assert(NumbersHiddenOn(buffs, PARTY_BUFF_GROUP) == true, "the row that asked loses its numbers")
		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == false,
			"and the row beside it keeps them, which is the whole point of a per-row switch")
		-- The switch is over the countdown alone. The count is a separate overlay, and a stack of
		-- three with no number on it says nothing.
		assert(StackAlphaOn(buffs, PARTY_BUFF_GROUP) == 1, "the stack count is still drawn")

		options.Buffs.EnableNumbers = true
		DropRaidFrame(26)
	end)

	fw.it("hides them whenever either switch says so", function()
		options.Debuffs.Enabled = true
		db.DisableNumbers = true

		local fresh = NewRaidFrame(27)

		partyAuras:Refresh()
		acm.tickAll(400)

		local debuffs = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(options.Debuffs.EnableNumbers == true, "the row asked for its numbers")
		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == true, "and the global switch takes them anyway")

		db.DisableNumbers = false
		options.Debuffs.EnableNumbers = false
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == true,
			"the row's own switch holds them off once the global one is gone")

		options.Debuffs.EnableNumbers = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == false, "and with neither set they come back")

		DropRaidFrame(27)
	end)

	fw.it("takes them out of the preview the switch is read against", function()
		options.Debuffs.Enabled = true

		module:StartTesting()

		assert(#fills > 0, "the debuff row previews something")
		assert(fills[1].HideNumbers == false, "the preview counts down like the live row")

		module:StopTesting()
		ResetFills()
		options.Debuffs.EnableNumbers = false
		module:StartTesting()

		assert(fills[1].HideNumbers == true, "and drops the numbers when the row does")

		options.Debuffs.EnableNumbers = true
		module:StopTesting()
	end)

	fw.it("keeps them on the head of the debuff row alone when asked, and the counts with them", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.LeadNumbersOnly = true

		local fresh = NewRaidFrame(29)

		partyAuras:Refresh()
		acm.tickAll(400)

		local debuffs = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == true, "the plain debuffs lose their countdown")
		assert(NumbersHiddenOn(debuffs, DEBUFF_CROWD_CONTROL_GROUP) == false, "crowd control keeps its own")
		assert(NumbersHiddenOn(debuffs, DEBUFF_ROLE_GROUP) == false, "and so do the boss and role auras")
		assert(StackAlphaOn(debuffs, DEBUFF_GROUP) == 1, "the plain debuffs still draw their stacks")

		options.Debuffs.LeadNumbersOnly = false
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == false,
			"switching it off gives a row already built its numbers back")

		options.Debuffs.ShowCrowdControl = false
		DropRaidFrame(29)
	end)

	fw.it("reaches a row built before the switch was flipped", function()
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(30)

		partyAuras:Refresh()
		acm.tickAll(400)

		local debuffs = assert(DebuffRow(fresh), "the frame got a debuff row")

		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == false, "the shipped row counts down")

		options.Debuffs.LeadNumbersOnly = true
		partyAuras:Refresh()
		acm.tickAll(400)

		assert(NumbersHiddenOn(debuffs, DEBUFF_GROUP) == true, "and the switch drops it without a rebuild")

		options.Debuffs.LeadNumbersOnly = false
		DropRaidFrame(30)
	end)

	fw.it("draws the preview's lead stand-ins with their numbers and the rest without", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.LeadNumbersOnly = true
		options.Debuffs.MaxIcons = 3

		module:StartTesting()

		local row = assert(fills[1], "the debuff row previews something")
		local lead = assert(fills[2], "and draws its head a second time")
		local drawn = assert(RowOn(memberFrame), "the party frame got a preview row")

		assert(row.HideNumbers == true, "the row's plain stand-ins drop their countdown")
		assert(lead.Container == row.Container, "the head is redrawn on the same row")
		assert(lead.HideNumbers == false, "with its countdown back")
		assert(lead.Count == row.Lead, "and only as far as the stand-ins leading it")

		assert(drawn.Slots[1].Container.Cooldown._lastArgs.SetHideCountdownNumbers[1] == false,
			"the boss and role stand-in keeps its countdown")
		assert(drawn.Slots[2].Container.Cooldown._lastArgs.SetHideCountdownNumbers[1] == false,
			"and so does the stun")
		assert(drawn.Slots[3].Container.Cooldown._lastArgs.SetHideCountdownNumbers[1] == true,
			"while the plain debuff behind them drops its own")

		module:StopTesting()
		options.Debuffs.LeadNumbersOnly = false
		options.Debuffs.ShowCrowdControl = false
	end)

	-- Either switch takes every number off the row, so the head must not get its countdown back.
	fw.it("gives the preview's lead stand-ins no numbers while the row shows none at all", function()
		options.Debuffs.Enabled = true
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.LeadNumbersOnly = true
		options.Debuffs.MaxIcons = 3

		local cases = {
			{ Label = "with the numbers switched off", EnableNumbers = false, CenterStacks = false },
			{ Label = "with the stacks centred where the countdown goes", EnableNumbers = true, CenterStacks = true },
		}

		for _, case in ipairs(cases) do
			module:StopTesting()
			ResetFills()
			options.Debuffs.EnableNumbers = case.EnableNumbers
			options.Debuffs.CenterStacks = case.CenterStacks
			module:StartTesting()

			local row = assert(fills[1], case.Label .. ": the debuff row previews something")
			local drawn = assert(RowOn(memberFrame), case.Label .. ": the party frame got a preview row")

			assert(fills[2] == nil or fills[2].Container ~= row.Container,
				case.Label .. ": the head is not drawn a second time")
			assert(drawn.Slots[1].Container.Cooldown._lastArgs.SetHideCountdownNumbers[1] == true,
				case.Label .. ": the boss and role stand-in stays without its countdown")
		end

		options.Debuffs.CenterStacks = false

		module:StopTesting()
		options.Debuffs.LeadNumbersOnly = false
		options.Debuffs.ShowCrowdControl = false
	end)

end)

fw.describe("Frame Auras - how big the count on one row is", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		partyAuras:Refresh()
	end)

	fw.it("draws it at the row's own share of the icon, the shared one being unreadable here", function()
		options.Buffs.Enabled = true
		options.Debuffs.Enabled = true

		local fresh = NewRaidFrame(28)

		partyAuras:Refresh()
		acm.tickAll(400)

		local buffs = assert(GroupRowOn(fresh, PARTY_BUFF_GROUP), "the frame got a buff row")
		local debuffs = assert(DebuffRow(fresh), "and a debuff row")
		local buffRatio = StackRatioOn(buffs, PARTY_BUFF_GROUP)
		local debuffRatio = StackRatioOn(debuffs, DEBUFF_GROUP)

		-- An icon here is a share of a party frame, so the shared ratio leaves a count of about six
		-- points.
		assert(buffRatio and buffRatio > SHARED_STACK_RATIO,
			"the buff row asks for a bigger count, got " .. tostring(buffRatio))
		assert(debuffRatio and debuffRatio > SHARED_STACK_RATIO,
			"and so does the debuff row, got " .. tostring(debuffRatio))

		DropRaidFrame(28)
	end)
end)

---The two buff groups the target and focus rows draw through. The purgeable ones lead so they can
---carry the glow: which icons light up is decided by which group they land in, an aura's own dispel
---type being unreadable.
local BUFF_GROUP = "TargetBuffs"
local BUFF_PURGE_GROUP = "TargetBuffsPurge"
local TARGET_DEBUFF_GROUP = "TargetDebuffs"
local PURGE_FILTER = "HELPFUL|RAID_PLAYER_DISPELLABLE"
local PLAIN_BUFF_FILTER = "HELPFUL|!RAID_PLAYER_DISPELLABLE"

---The container carrying the buff groups on a target or focus frame.
---@param frame table
---@return table?
local function BuffContainer(frame)
	for _, candidate in ipairs(acm.frames) do
		if candidate._type == "AuraContainer" and candidate:GetParent() == frame
			and candidate._groups[BUFF_GROUP] then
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

-- The target and focus rows are finished but held back until 12.1.5, when a container can carry
-- its own icon cap. The describes after this one switch them on to test what will ship then.
-- This one has to come first, because a container is never destroyed, so once a later describe
-- has built the rows once, "nothing is built" could not be told from "something was built
-- earlier".
fw.describe("Frame Auras - the target rows this build holds back", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = false
		options.TargetFocus.Enabled = true

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("draws nothing, even for a profile that saved the switch on", function()
		assert(not BuffContainer(targetFrame), "no buff row is built")
		assert(not DebuffContainer(targetFrame), "and no debuff row either")
	end)

	fw.it("leaves the client's own container and cast bar alone", function()
		local point, relativeTo, relativePoint = targetFrame.spellbar:GetPoint(1)

		assert(blizzardAuras:IsEnabled() and blizzardAuras:IsShown(),
			"Blizzard keeps drawing the auras it always did")
		assert(relativeTo == targetFrame and point == CASTBAR_HOME.Point
			and relativePoint == CASTBAR_HOME.RelativePoint, "and the cast bar stays where it was")
	end)
end)

fw.describe("Frame Auras - the purge glow on the target row", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = true
		options.TargetFocus.PurgeGlow = true

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("splits the buff row so the purgeable ones can be told apart", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local purge = assert(container._groups[BUFF_PURGE_GROUP], "and a group for the purgeable ones")

		assert(purge.filterString == PURGE_FILTER,
			"the purgeable group asks for what this player can remove, got " .. tostring(purge.filterString))
		assert(container._groups[BUFF_GROUP].filterString == PLAIN_BUFF_FILTER,
			"and the plain group gives them up, so no buff is drawn twice")
		assert(purge.maxFrameCount == options.TargetFocus.MaxIcons,
			"the purgeable group carries the row's own budget, got " .. tostring(purge.maxFrameCount))
	end)

	fw.it("lights the purgeable icons up in the chosen colour and leaves the rest plain", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local lit = assert(GlowOn(container, BUFF_PURGE_GROUP), "the purgeable buttons carry a glow")
		local plain = assert(GlowOn(container, BUFF_GROUP), "so do the plain ones, hidden")

		assert(lit:IsShown(), "the purgeable group's glow is on")
		assert(not plain:IsShown(), "the rest of the row stays plain")

		local color = options.TargetFocus.PurgeColor
		local applied = assert(lit.Texture._lastArgs.SetVertexColor, "the glow took a colour")

		assert(applied[1] == color.R and applied[2] == color.G and applied[3] == color.B,
			"and it is the one the player picked")
	end)

	fw.it("hands the purgeable buffs back to the plain group when the glow is switched off", function()
		options.TargetFocus.PurgeGlow = false
		module:Refresh()

		local container = assert(BuffContainer(targetFrame), "the target frame still has its buff row")

		assert(container._groups[BUFF_PURGE_GROUP].maxFrameCount == 0,
			"the purgeable group is closed rather than left drawing uncoloured icons")
		assert(container._groups[BUFF_GROUP].filterString == "HELPFUL",
			"and the plain group takes them back, so the row loses no icon")
		assert(not GlowOn(container, BUFF_PURGE_GROUP):IsShown(), "nothing is lit up")
	end)

	fw.it("opens the purgeable group again when the glow comes back", function()
		options.TargetFocus.PurgeGlow = false
		module:Refresh()
		options.TargetFocus.PurgeGlow = true
		module:Refresh()

		local container = assert(BuffContainer(targetFrame), "the target frame still has its buff row")
		local purge = container._groups[BUFF_PURGE_GROUP]

		-- The engine hands a group its buttons from the count it was declared with, so a group
		-- born closed could never open. This is what says it was born open.
		assert(purge.maxFrameCountAtCreation == options.TargetFocus.MaxIcons,
			"it was declared with the full budget, got " .. tostring(purge.maxFrameCountAtCreation))
		assert(purge.maxFrameCount == options.TargetFocus.MaxIcons, "and got it back")
		assert(GlowOn(container, BUFF_PURGE_GROUP):IsShown(), "with the glow on it again")
	end)

	fw.it("moves both buff groups onto the unit the frame now holds", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")

		options.TargetFocus.ShortBuffsOnly = true
		module:Refresh()

		local purge = container._groups[BUFF_PURGE_GROUP].candidateFilters
		local plain = container._groups[BUFF_GROUP].candidateFilters

		assert(purge and purge.maxDuration, "the purgeable group is filtered like the rest of the row")
		assert(plain and plain.maxDuration, "and so is the plain one")

		options.TargetFocus.ShortBuffsOnly = false
	end)
end)

fw.describe("Frame Auras - the tracked buff list on an enemy target", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = true
		options.TargetFocus.Filtered = true
		env.enemies.target = nil

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("narrows a friendly target's buffs to the tracked list", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local filters = container._groups[BUFF_GROUP].candidateFilters

		assert(filters and filters.includeSpellIDs, "the row filters by spell id")
	end)

	fw.it("leaves the list off an enemy target, where it would reject every buff", function()
		env.enemies.target = true
		module:Refresh()

		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local buff = next(spells:BuildSpellMap())

		assert(acm.passesSpellIdFilters(container, BUFF_GROUP, { spellId = buff, isHelpful = true }),
			"a tracked buff on an enemy still shows")

		env.enemies.target = nil
		module:Refresh()
	end)

	fw.it("takes the list off when a duel turns the target hostile", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")

		env.enemies.target = true
		FireUnit("UNIT_FLAGS", "target")
		env.enemies.target = nil

		fw.is_nil(container._groups[BUFF_GROUP].candidateFilters, "the row drops the list it cannot use")
		module:Refresh()
	end)

	fw.it("ignores a flags change that leaves the target on the same side", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local setUnits = container._calls.SetUnit or 0

		FireUnit("UNIT_FLAGS", "target")

		fw.eq(container._calls.SetUnit or 0, setUnits, "a combat toggle re-reads nothing")
	end)
end)

fw.describe("Frame Auras - how the target rows stack", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = true

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("puts the buffs above the debuffs", function()
		local buffs = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local debuffs = assert(DebuffContainer(targetFrame), "and a debuff row")
		local _, relativeTo = debuffs:GetPoint(1)

		assert(relativeTo == buffs, "the debuff row hangs off the buff row, not the other way round")
	end)

	fw.it("drops the cast bar under the lower of the two rows", function()
		local debuffs = assert(DebuffContainer(targetFrame), "the target frame got a debuff row")
		local _, relativeTo = targetFrame.spellbar:GetPoint(1)

		assert(relativeTo == debuffs, "the bar follows the bottom row, so it cannot cover it")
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

fw.describe("Frame Auras - how big the count on the target row is", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = true

		module:Refresh()
		acm.tickAll(400)
	end)

	fw.it("draws it at the row's own share of the icon, like the group rows do", function()
		local container = assert(BuffContainer(targetFrame), "the target frame got a buff row")
		local ratio = StackRatioOn(container, BUFF_GROUP)

		assert(ratio and ratio > SHARED_STACK_RATIO,
			"these icons are small enough to need their own ratio too, got " .. tostring(ratio))
	end)

	fw.it("scales the text by the target row's own setting, not a group row's", function()
		options.TargetFocus.FontScale = 1.5
		options.Buffs.FontScale = 0.5

		module:Refresh()
		acm.tickAll(400)

		local display = assert(DisplayBehind(BuffContainer(targetFrame)), "the target frame got a row")

		fw.eq(display.Style.FontScale, 1.5, "the target row follows its own text size")

		options.TargetFocus.FontScale = 1
		options.Buffs.FontScale = 1
	end)
end)

fw.describe("Frame Auras - the target preview rows", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = true
		options.TargetFocus.PurgeGlow = false

		module:Refresh()
		acm.tickAll(400)
		ResetFills()
	end)

	fw.it("previews the text at the target row's own size", function()
		options.TargetFocus.FontScale = 1.5
		options.Buffs.FontScale = 0.5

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
		options.TargetFocus.FontScale = 1
		options.Buffs.FontScale = 1
	end)

	fw.it("draws the whole icon budget, wrapped at the icons per row", function()
		options.TargetFocus.MaxIcons = 10
		options.TargetFocus.PerRow = 4

		module:StartTesting()

		local row = assert(RowOn(targetFrame), "the target frame got a preview row")

		assert(row:GetUsedSlotCount() == 10,
			"the budget above the line width still draws every icon, got " .. row:GetUsedSlotCount())
		assert(LinesIn(row) == 3, "and wraps them four to a line, got " .. LinesIn(row))

		module:StopTesting()
		options.TargetFocus.MaxIcons = 6
		options.TargetFocus.PerRow = 6
	end)

	fw.it("hangs every line off the left, the edge both live rows grow from", function()
		options.TargetFocus.MaxIcons = 10
		options.TargetFocus.PerRow = 4

		module:StartTesting()

		local row = assert(RowOn(targetFrame), "the target frame got a preview row")
		local starts = StartsIn(row, false)
		local _, _, _, firstX = row.Slots[1].Frame:GetPoint(1)

		assert(#starts == 3, "the budget wrapped onto three lines, got " .. #starts)
		assert(starts[1] == starts[2] and starts[2] == starts[3],
			"every line starts on the same edge, got " .. Listed(starts))
		assert(firstX == starts[1], "and slot 1 is the icon on it, got " .. firstX)

		module:StopTesting()
		options.TargetFocus.MaxIcons = 6
		options.TargetFocus.PerRow = 6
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

	fw.it("counts the purgeable buff leading the row against the budget", function()
		options.TargetFocus.MaxIcons = 9
		options.TargetFocus.PerRow = 9
		options.TargetFocus.PurgeGlow = true

		module:StartTesting()

		local buffs = assert(TargetRowWith(testSpells.FrameAuras.Purgeable),
			"the buff row leads with a purgeable buff")

		assert(buffs:GetUsedSlotCount() == 9,
			"the row ends on the icon the slider promised, got " .. buffs:GetUsedSlotCount())

		module:StopTesting()
		options.TargetFocus.PurgeGlow = false
		options.TargetFocus.MaxIcons = 6
		options.TargetFocus.PerRow = 6
	end)
end)

fw.describe("Frame Auras - handing the target frame back", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = false
		module:Refresh()

		blizzardAuras:Reset()
	end)

	fw.it("switches the client's own container off while the rows are up", function()
		options.TargetFocus.Enabled = true
		module:Refresh()

		assert(not blizzardAuras:IsEnabled(), "the client's container stops tracking")
		assert(not blizzardAuras:IsShown(), "and stops drawing what it already had")

		-- Those two and nothing else. There is no getter for either count or for the unit, so a
		-- module that emptied them could never fill them back in.
		assert(blizzardAuras._maxBuffs == BLIZZARD_MAX_BUFFS, "its buff count is left alone")
		assert(blizzardAuras._maxDebuffs == BLIZZARD_MAX_DEBUFFS, "so is its debuff count")
		assert(blizzardAuras._unit == "target", "and so is the unit it was pointed at")
	end)

	fw.it("hands the container back the moment the rows are switched off", function()
		options.TargetFocus.Enabled = true
		module:Refresh()
		options.TargetFocus.Enabled = false
		module:Refresh()

		-- On this pass rather than on the next target change: this is what the player is looking at
		-- when they throw the switch. Nothing else is written to the container, because nothing else
		-- could be read back to write again.
		assert(blizzardAuras:IsEnabled(), "the container is tracking again")
		assert(blizzardAuras:IsShown(), "and drawing again")
		assert(blizzardAuras._maxBuffs == BLIZZARD_MAX_BUFFS,
			"with room for the buffs it had, got " .. tostring(blizzardAuras._maxBuffs))
		assert(blizzardAuras._maxDebuffs == BLIZZARD_MAX_DEBUFFS,
			"and for the debuffs, got " .. tostring(blizzardAuras._maxDebuffs))
		assert(blizzardAuras._unit == "target",
			"still on the unit the frame holds, got " .. tostring(blizzardAuras._unit))
	end)

	fw.it("switches an already-off container back on", function()
		blizzardAuras._enabled = false
		blizzardAuras._shown = false

		options.TargetFocus.Enabled = true
		module:Refresh()
		options.TargetFocus.Enabled = false
		module:Refresh()

		assert(blizzardAuras:IsEnabled(), "the container is tracking again")
		assert(blizzardAuras:IsShown(), "rather than left dark by the value it was found at")
	end)

	fw.it("leaves a container alone that it never took over", function()
		blizzardAuras._enabled = false
		blizzardAuras._shown = false

		module:Refresh()

		assert(not blizzardAuras:IsEnabled(), "a player who switched these off keeps them off")
		assert(not blizzardAuras:IsShown(), "and gets back nothing the module never took")
	end)

	fw.it("puts the cast bar back where the client had it", function()
		local bar = targetFrame.spellbar

		options.TargetFocus.Enabled = true
		module:Refresh()

		local _, followed = bar:GetPoint(1)

		assert(followed and followed ~= targetFrame, "the bar follows the rows while they are up")

		-- A second pass over a bar this module has already moved. What gets handed back is what
		-- the client had, never the anchor the rows put there.
		module:Refresh()

		options.TargetFocus.Enabled = false
		module:Refresh()

		local point, relativeTo, relativePoint, x, y = bar:GetPoint(1)

		assert(bar:GetNumPoints() == 1, "one anchor, not the row's left sitting under the client's")
		assert(point == CASTBAR_HOME.Point and relativePoint == CASTBAR_HOME.RelativePoint,
			"the bar is back on the client's own anchor, got " .. tostring(point))
		assert(relativeTo == targetFrame, "hung off the frame again rather than off a row that is gone")
		assert(x == CASTBAR_HOME.X and y == CASTBAR_HOME.Y, "at the client's own offset")
	end)
end)

targetAuras.Available = TARGET_ROWS_SHIPPED

-- The missing class buff mark, on a raid frame built here so nothing an earlier section drew can
-- be mistaken for it. Priest, because Power Word: Fortitude lands as one aura rather than thirteen.
local MARK_CLASS = "PRIEST"
local MARK_SPELL = 21562
-- A second id the same buff could land as, standing for one the client keeps to itself while auras
-- are secret.
local HIDDEN_SPELL = 99000002
local MARK_UNIT = "raid40"
local markFrame = NewRaidFrame(40)
-- Units the client says already carry the buff.
local buffed = {}

_G.C_UnitAuras.GetUnitAuraBySpellID = function(unit, spellId)
	if buffed[unit] and spellId == MARK_SPELL then
		return {}
	end

	return nil
end

---The mark drawn on a frame, or nil when the module never built one there. Marks are created once
---and kept for the session, so a frame that has been marked before keeps its own.
---@param frame table
---@return table?
local function MarkOn(frame)
	for _, candidate in ipairs(acm.frames) do
		if candidate._type ~= "AuraContainer" and candidate.Slots and candidate:GetParent() == frame then
			return candidate
		end
	end

	return nil
end

---@param frame table
---@return boolean
local function Marked(frame)
	local mark = MarkOn(frame)

	return mark ~= nil and mark:IsShown() == true
end

---@param instanceType string
local function MoveTo(instanceType)
	env.instanceType = instanceType
	env.inInstance = instanceType ~= "none"
	moduleUtil:InvalidateWorldState()
end

---Whether the party frame's live row is on screen.
---@return boolean
local function PartyRowShown()
	for _, container in ipairs(env.containersForUnit("party1")) do
		if container:IsShown() then
			return true
		end
	end

	return false
end

fw.describe("Frame Auras - the Enable in gate", function()
	fw.before_each(function()
		SettleCVars()
		ResetFills()
	end)

	fw.it("draws the rows in a raid with every switch on", function()
		options.Debuffs.Enabled = true
		Zone("raid", true)

		assert(PartyRowShown(), "the defaults leave the module drawing everywhere")
	end)

	fw.it("hides the rows in a raid group with Raid off", function()
		options.Debuffs.Enabled = true
		Zone("none", false)

		assert(PartyRowShown(), "fixture: the rows draw in the open world")

		options.Enabled.Raid = false
		Zone("none", true)

		assert(not PartyRowShown(), "a raid group with Raid off still draws the rows")
	end)

	fw.it("hides the rows in a battleground with Battlegrounds off, whatever Raid says", function()
		options.Debuffs.Enabled = true
		options.Enabled.BattleGrounds = false
		Zone("pvp", true)

		assert(not PartyRowShown(), "Raid being on does not keep a battleground on")
	end)

	fw.it("previews in a gated-off place without touching Blizzard's rows", function()
		options.Debuffs.Enabled = true
		options.Enabled.Raid = false
		Zone("none", true)
		ResetCVars()

		module:StartTesting()

		local row = RowOn(memberFrame)

		module:StopTesting()

		assert(row, "the preview row is drawn where the module is off")
		assert(#cvarWrites == 0, "a preview must not hide Blizzard's rows")
	end)
end)

fw.describe("Frame Auras - where the missing class buff mark shows", function()
	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = true
		options.ClassBuff.InstancesOnly = true

		wow.setUnitClass("player", MARK_CLASS)
		buffed[MARK_UNIT] = nil
		-- Reset here so one failing case cannot poison the next.
		for key in pairs(options.Enabled) do
			options.Enabled[key] = true
		end

		env.isRaid = false
		acm.restricted = false
		_G.UnitIsDeadOrGhost = nil
		classBuffs[MARK_CLASS][1].Auras[HIDDEN_SPELL] = nil
		_G.C_Housing = nil
		MoveTo("none")

		module:Refresh()
	end)

	fw.it("leaves the open world unmarked", function()
		assert(not Marked(markFrame), "nobody is reminded about a group buff out in the world")
	end)

	fw.it("hides the mark where the module is gated off, even with Instances only off", function()
		options.ClassBuff.InstancesOnly = false
		MoveTo("party")
		env.isRaid = true
		moduleUtil:InvalidateWorldState()
		module:Refresh()

		local before = Marked(markFrame)

		options.Enabled.Raid = false
		module:Refresh()

		local after = Marked(markFrame)

		options.Enabled.Raid = true
		env.isRaid = false
		moduleUtil:InvalidateWorldState()

		assert(before, "fixture: the mark is up in the raid while the module is on there")
		assert(not after, "the gate has to take the mark away")
	end)

	fw.it("marks a member who is missing the buff inside a dungeon", function()
		MoveTo("party")
		module:Refresh()

		assert(Marked(markFrame), "the mark is up where the group is about to pull")
	end)

	fw.it("marks a member missing the buff a warrior brings", function()
		wow.setUnitClass("player", "WARRIOR")
		MoveTo("party")
		module:Refresh()

		assert(Marked(markFrame), "Battle Shout is a group buff like the rest, so a warrior is read")
	end)

	fw.it("counts a house as the open world", function()
		-- A house loads as an instanced map, so the instance type on its own would put the mark up
		-- in one.
		_G.C_Housing = {
			IsOnNeighborhoodMap = function()
				return false
			end,
			IsInsideHouseOrPlot = function()
				return true
			end,
		}

		MoveTo("party")
		module:Refresh()

		_G.C_Housing = nil

		assert(not Marked(markFrame), "there is nothing to pull in a house")
	end)

	fw.it("leaves a member who already has the buff alone inside a dungeon", function()
		buffed[MARK_UNIT] = true
		MoveTo("party")
		module:Refresh()

		assert(not Marked(markFrame), "a buffed member is not marked just because the zone changed")
	end)

	fw.it("takes the mark down again on the way out", function()
		MoveTo("party")
		module:Refresh()
		MoveTo("none")
		module:Refresh()

		assert(not Marked(markFrame), "the mark goes with the dungeon rather than sticking")
	end)

	fw.it("marks the open world when the player asks for it everywhere", function()
		options.ClassBuff.InstancesOnly = false
		module:Refresh()

		assert(Marked(markFrame), "the switch is what holds the mark back, not the module")
	end)

	fw.it("keeps the mark at the size it last measured when the frame stops answering", function()
		local screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
		local frameWidth, frameHeight = markFrame:GetWidth(), markFrame:GetHeight()
		local realGetHeight = markFrame.GetHeight

		-- Every other test in this file measures against a sizeless screen, so all three changes
		-- below have to come back however this one ends.
		_G.UIParent:SetSize(1920, 1080)
		markFrame:SetSize(100, 200)

		local ok, err = pcall(function()
			MoveTo("party")
			module:Refresh()

			local measured = MarkOn(markFrame):GetHeight()

			assert(measured > 0 and measured ~= FALLBACK_ICON_SIZE,
				"measured against the frame's real height, got " .. tostring(measured))

			markFrame.GetHeight = function()
				return 0
			end

			module:Refresh()

			assert(MarkOn(markFrame):GetHeight() == measured,
				"kept the size it last measured rather than the fallback, got "
				.. tostring(MarkOn(markFrame):GetHeight()))
		end)

		markFrame.GetHeight = realGetHeight
		markFrame:SetSize(frameWidth, frameHeight)
		_G.UIParent:SetSize(screenWidth, screenHeight)

		assert(ok, err)
	end)

	fw.it("previews the mark in the open world", function()
		module:StartTesting()

		assert(Marked(markFrame), "a player who opened the preview asked to see it where they stand")

		module:StopTesting()

		assert(not Marked(markFrame), "and the preview leaves nothing behind on the way out")
	end)

	fw.it("marks a member missing the buff inside an arena", function()
		acm.restricted = true
		MoveTo("arena")
		module:Refresh()

		assert(Marked(markFrame), "this buff stays readable all match, so the mark is drawn")
	end)

	fw.it("leaves a buffed member alone inside an arena", function()
		acm.restricted = true
		buffed[MARK_UNIT] = true
		MoveTo("arena")
		module:Refresh()

		assert(not Marked(markFrame), "the answer is read rather than assumed missing")
	end)

	fw.it("marks nobody in an arena when one of the buff's ids is hidden", function()
		classBuffs[MARK_CLASS][1].Auras[HIDDEN_SPELL] = true

		acm.restricted = true
		MoveTo("arena")
		module:Refresh()

		local marked = Marked(markFrame)

		classBuffs[MARK_CLASS][1].Auras[HIDDEN_SPELL] = nil

		assert(not marked, "silence the client never broke must not mark the whole group")
	end)

	fw.it("marks a member the client will not say is alive", function()
		-- Unit identity stays secret for the whole match, which is what this read comes back as.
		local secret = wow.markSecret({})

		_G.UnitIsDeadOrGhost = function()
			return secret
		end

		acm.restricted = true
		MoveTo("arena")
		module:Refresh()

		assert(Marked(markFrame), "one unreadable read must not cost the mark a whole match")
	end)

	fw.it("leaves a dead member unmarked", function()
		_G.UnitIsDeadOrGhost = function()
			return true
		end

		MoveTo("party")
		module:Refresh()

		assert(not Marked(markFrame), "a group buff is not what a corpse is short of")
	end)
end)

---Whether the mark goes up over a member carrying exactly one aura id, on a client reporting
---`buildNumber`.
---@param spellId number
---@param buildNumber number
---@return boolean
local function MarkedCarrying(spellId, buildNumber)
	local realGetAura = _G.C_UnitAuras.GetUnitAuraBySpellID

	_G.C_UnitAuras.GetUnitAuraBySpellID = function(unit, id)
		if unit == MARK_UNIT and id == spellId then
			return {}
		end

		return nil
	end

	-- What ClassBuffs adds for a priest when it loads on the 1.x client.
	classBuffs[MARK_CLASS][1].Auras[FORTITUDE_RANK_1] = true
	wow.setBuildNumber(buildNumber)

	local ok, marked = pcall(function()
		module:Refresh()

		return Marked(markFrame)
	end)

	wow.setBuildNumber(RETAIL_BUILD)
	classBuffs[MARK_CLASS][1].Auras[FORTITUDE_RANK_1] = nil
	_G.C_UnitAuras.GetUnitAuraBySpellID = realGetAura
	module:Refresh()
	assert(ok, marked)

	return marked
end

fw.describe("Frame Auras - the missing class buff mark and spell ranks", function()
	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = true
		options.ClassBuff.InstancesOnly = false

		wow.setUnitClass("player", MARK_CLASS)
		acm.restricted = false
		_G.UnitIsDeadOrGhost = nil
		MoveTo("none")
	end)

	fw.it("counts a lower rank of the buff as having it on the 1.x client", function()
		assert(not MarkedCarrying(FORTITUDE_RANK_3, RANKED_BUILD), "rank 3 is the same buff as rank 1")
		assert(MarkedCarrying(REJUVENATION, RANKED_BUILD), "while some other buff still is not")
	end)

	fw.it("matches only the ids the buff lists on retail", function()
		assert(MarkedCarrying(FORTITUDE_RANK_3, RETAIL_BUILD), "retail has no ranks to fold in")
		assert(not MarkedCarrying(FORTITUDE_RANK_1, RETAIL_BUILD), "the listed id itself still counts")
	end)
end)

local SHIPPED_MARK = dbDefaults.Modules.FrameAuras.ClassBuff

---Puts the mark back on the placement the addon ships, for the same reason ResetPlacement does it
---for the rows.
local function ResetMarkPlacement()
	options.ClassBuff.Anchor = SHIPPED_MARK.Anchor
	options.ClassBuff.Offset.X = SHIPPED_MARK.Offset.X
	options.ClassBuff.Offset.Y = SHIPPED_MARK.Offset.Y
end

fw.describe("Frame Auras - where the player puts the missing buff mark", function()
	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = true
		-- The mark has to be up for there to be anything to place, and where the player is
		-- standing is not what this section is about.
		options.ClassBuff.InstancesOnly = false
		ResetMarkPlacement()

		wow.setUnitClass("player", MARK_CLASS)
		buffed[MARK_UNIT] = nil
		acm.restricted = false
		_G.UnitIsDeadOrGhost = nil

		module:Refresh()
	end)

	fw.it("ships in the corner Blizzard leaves free", function()
		local mark = assert(MarkOn(markFrame), "the frame was marked")
		local point, _, relativePoint, x, y = mark:GetPoint(1)

		assert(point == "TOPRIGHT" and relativePoint == "TOPRIGHT",
			"the mark takes the top right, got " .. tostring(point))
		assert(x == -2 and y == -2, "held in off the frame's own edge, got " .. x .. ", " .. y)
	end)

	fw.it("moves the mark to the point and the offset the settings name", function()
		options.ClassBuff.Anchor = "BOTTOMLEFT"
		options.ClassBuff.Offset.X = 5
		options.ClassBuff.Offset.Y = 6

		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")
		local point, _, relativePoint, x, y = mark:GetPoint(1)

		assert(point == "BOTTOMLEFT" and relativePoint == "BOTTOMLEFT",
			"the mark moved to the corner asked for, got " .. tostring(point))
		assert(x == 5 and y == 6, "at the offset asked for, got " .. x .. ", " .. y)
	end)

	fw.it("puts the mark back where the settings say on the next pass", function()
		options.ClassBuff.Anchor = "CENTER"
		options.ClassBuff.Offset.X = 0
		options.ClassBuff.Offset.Y = 0

		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")

		assert(mark:GetNumPoints() == 1, "one anchor, not the old corner left under the new one")

		ResetMarkPlacement()
		module:Refresh()

		local point = mark:GetPoint(1)

		assert(point == SHIPPED_MARK.Anchor, "and it goes back, got " .. tostring(point))
	end)

	fw.it("lifts a mark in a bottom corner clear of the power bar", function()
		options.ClassBuff.Anchor = "BOTTOMLEFT"
		options.ClassBuff.Offset.X = 2
		options.ClassBuff.Offset.Y = 2

		-- What the client writes on a frame it has just laid a power bar out on.
		markFrame.powerBarUsedHeight = 8

		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")
		local point, _, _, x, y = mark:GetPoint(1)

		markFrame.powerBarUsedHeight = nil

		assert(point == "BOTTOMLEFT", "the mark took the corner asked for, got " .. tostring(point))
		assert(x == 2 and y == 10, "sitting above the bar, got " .. x .. ", " .. y)
	end)

	fw.it("leaves a mark away from the bottom edge where the player put it", function()
		markFrame.powerBarUsedHeight = 8

		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")
		local _, _, _, x, y = mark:GetPoint(1)

		markFrame.powerBarUsedHeight = nil

		assert(x == -2 and y == -2, "the top right corner never meets the bar, got " .. x .. ", " .. y)
	end)

	fw.it("stands the preview mark where the settings say", function()
		options.ClassBuff.Anchor = "BOTTOM"
		options.ClassBuff.Offset.X = 0
		options.ClassBuff.Offset.Y = 3
		markFrame.powerBarUsedHeight = 8

		module:StartTesting()

		local mark = assert(MarkOn(markFrame), "the preview marked the frame")
		local point, _, relativePoint, x, y = mark:GetPoint(1)

		markFrame.powerBarUsedHeight = nil
		module:StopTesting()

		assert(point == "BOTTOM" and relativePoint == "BOTTOM",
			"the preview mark took the point asked for, got " .. tostring(point))
		assert(x == 0 and y == 11, "rising clear of the bar, got " .. x .. ", " .. y)
	end)

	fw.it("falls back to the shipped corner for a point the client would refuse", function()
		-- An imported or hand-edited profile can carry anything, and SetPoint throws on it.
		options.ClassBuff.Anchor = "MIDDLE"

		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")
		local point = mark:GetPoint(1)

		assert(point == "TOPRIGHT", "the mark goes back to what it ships in, got " .. tostring(point))
	end)
end)

fw.describe("Frame Auras - the glow on the missing buff mark", function()
	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = true
		options.ClassBuff.InstancesOnly = false
		options.ClassBuff.Glow = false
		options.ClassBuff.Desaturate = true
		db.GlowType = dbDefaults.GlowType

		module:Refresh()
	end)

	---Whether the first icon on the frame is being drawn drained of colour.
	---@return boolean?
	local function Grey()
		local slot = assert(MarkOn(markFrame), "the frame was marked").Slots[1]

		return slot.Icon._lastArgs.SetDesaturated[1]
	end

	fw.it("draws the icon grey by default", function()
		fw.eq(dbDefaults.Modules.FrameAuras.ClassBuff.Desaturate, true, "the shipped value")
		fw.eq(Grey(), true, "drained of colour")
	end)

	fw.it("draws the icon grey when the setting is missing, and in colour only when it is false", function()
		options.ClassBuff.Desaturate = nil
		module:Refresh()
		fw.eq(Grey(), true, "a profile without the key stays grey")

		options.ClassBuff.Desaturate = false
		module:Refresh()
		fw.eq(Grey(), false, "an explicit false is full colour")
	end)

	fw.it("updates an icon that is already drawn when the switch flips, glow or not", function()
		fw.eq(Grey(), true, "fixture: drawn grey")

		options.ClassBuff.Desaturate = false
		module:Refresh()
		fw.eq(Grey(), false, "in colour straight away")

		options.ClassBuff.Glow = true
		module:Refresh()
		fw.eq(Grey(), false, "and still with the glow on")

		options.ClassBuff.Desaturate = true
		module:Refresh()
		fw.eq(Grey(), true, "and back to grey")
	end)

	fw.it("previews in full colour when the switch is off", function()
		options.ClassBuff.Desaturate = false

		module:StartTesting()

		fw.eq(Grey(), false, "the preview follows the setting")
	end)

	fw.it("ships off, so a mark is drawn bare", function()
		local mark = assert(MarkOn(markFrame), "the frame was marked")

		fw.eq(dbDefaults.Modules.FrameAuras.ClassBuff.Glow, false, "the shipped value")
		assert(not mark.Slots[1].Glow or not mark.Slots[1].Glow:IsShown(), "no glow without the switch")
	end)

	fw.it("shows a glow around the mark once the switch is on", function()
		options.ClassBuff.Glow = true
		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")

		assert(mark.Slots[1].Glow and mark.Slots[1].Glow:IsShown(), "the glow is up")
		fw.eq(mark.Slots[1].GlowStyleName, "Slot Glow", "in the saved style")
	end)

	fw.it("takes the glow down when the switch goes off", function()
		options.ClassBuff.Glow = true
		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")

		assert(mark.Slots[1].Glow:IsShown(), "fixture: the glow is up")

		options.ClassBuff.Glow = false
		module:Refresh()

		assert(not mark.Slots[1].Glow:IsShown(), "the switch took it down")
	end)

	fw.it("moves the icon's corner mask only when the glow turns on or off", function()
		local glowStyles = env.addon.Core.GlowStyles
		local realSetIconCorners = glowStyles.SetIconCorners
		local calls = {}

		glowStyles.SetIconCorners = function(self, parent, icon, cooldown, mask, rounded)
			if parent:GetParent() == MarkOn(markFrame) then
				calls[#calls + 1] = rounded
			end

			return realSetIconCorners(self, parent, icon, cooldown, mask, rounded)
		end

		local ok, err = pcall(function()
			module:Refresh()
			fw.eq(#calls, 0, "no glow, no mask")

			options.ClassBuff.Glow = true
			module:Refresh()
			module:Refresh()

			fw.eq(#calls, 1, "a second pass with the glow on adds no second mask")
			fw.eq(calls[1], true, "the first one rounds the corners")

			db.GlowType = "Static Pixel Border"
			module:Refresh()
			db.GlowType = "Slot Glow"
			module:Refresh()

			fw.eq(#calls, 1, "and a change of style leaves the mask alone")

			options.ClassBuff.Glow = false
			module:Refresh()
			module:Refresh()

			fw.eq(#calls, 2, "switching off squares the corners once")
			fw.eq(calls[2], false, "back to square")

			options.ClassBuff.Glow = true
			module:Refresh()

			fw.eq(#calls, 3, "and on again rounds them once more")
			fw.eq(calls[3], true, "rounded")
		end)

		glowStyles.SetIconCorners = realSetIconCorners
		assert(ok, err)
	end)

	fw.it("follows a change of the saved glow style", function()
		options.ClassBuff.Glow = true
		module:Refresh()

		local mark = assert(MarkOn(markFrame), "the frame was marked")

		db.GlowType = "Static Pixel Border"
		module:Refresh()

		fw.eq(mark.Slots[1].GlowStyleName, "Static Pixel Border", "the glow took the new style")

		db.GlowType = "Gone"
		module:Refresh()

		fw.eq(mark.Slots[1].GlowStyleName, "Slot Glow", "and a style that is gone falls back")
	end)

	fw.it("previews the glow in test mode", function()
		options.ClassBuff.Glow = true

		module:StartTesting()

		local mark = assert(MarkOn(markFrame), "the preview marked the frame")

		assert(mark.Slots[1].Glow and mark.Slots[1].Glow:IsShown(), "the preview carries the glow too")
	end)
end)

options.ClassBuff.Glow = false
options.ClassBuff.Desaturate = true
db.GlowType = dbDefaults.GlowType
module:StopTesting()

ResetMarkPlacement()

DropRaidFrame(40)

-- The mark gives up on a buff carrying an id off the readable list, so a class entry that forgets
-- one costs that class its mark for a whole match with nothing to show for it.
fw.describe("Frame Auras - the class buffs the mark reads", function()
	fw.it("keeps every id a class buff can land as on the readable list", function()
		for class, list in pairs(classBuffs) do
			for _, buff in ipairs(list) do
				for spellId in pairs(buff.Auras) do
					assert(readableAuraIds[spellId], "the " .. class .. " buff can land as " .. spellId
						.. ", which the client hides while auras are secret")
				end
			end
		end
	end)

	fw.it("adds Power Word: Fortitude to the priest buff on the 1.x client only", function()
		local function PriestAurasOn(buildNumber)
			local target = { Core = {}, Utils = { WoWEx = env.addon.Utils.WoWEx } }

			wow.setBuildNumber(buildNumber)

			local ok, err = pcall(assert(loadfile("src/Core/Auras/ClassBuffs.lua")), "MiniAuras", target)

			wow.setBuildNumber(RETAIL_BUILD)
			assert(ok, err)

			return target.Core.ClassBuffs.PRIEST[1].Auras
		end

		assert(PriestAurasOn(RANKED_BUILD)[FORTITUDE_RANK_1], "21562 is the group spell there")
		assert(not PriestAurasOn(RETAIL_BUILD)[FORTITUDE_RANK_1], "retail keeps the one id it lists")
	end)

	fw.it("brings a buff from exactly the classes that have one", function()
		local expected = { DRUID = true, EVOKER = true, MAGE = true, PRIEST = true, SHAMAN = true,
			WARRIOR = true }

		for class in pairs(classBuffs) do
			assert(expected[class], "an unexpected class buff snuck in for " .. class)
		end

		for class in pairs(expected) do
			assert(classBuffs[class], "the " .. class .. " class buff went missing")
		end
	end)
end)

local PALADIN_BUFF_IDS = {
	-- Blessing of Kings and its Greater version.
	20217, 25898,
	-- Blessing of Wisdom, all six ranks, then Greater Blessing of Wisdom, both.
	19742, 19850, 19852, 19853, 19854, 25290, 25894, 25918,
	-- Blessing of Might, all seven ranks, then Greater Blessing of Might, both.
	19740, 19834, 19835, 19836, 19837, 19838, 25291, 25782, 25916,
}
local FORTITUDE_BUFF_IDS = {
	-- Power Word: Fortitude, all six ranks, then Prayer of Fortitude, both.
	1243, 1244, 1245, 2791, 10937, 10938, 21562, 21564,
}
local SPIRIT_BUFF_IDS = {
	-- Divine Spirit, all four ranks, then Prayer of Spirit.
	14752, 14818, 14819, 27841, 27681,
}
local FOREVER_SHIPPED = {
	DRUID = { 1126, 5232, 6756, 5234, 8907, 9884, 9885, 21849, 21850 },
	MAGE = { 1459, 1460, 1461, 10156, 10157, 23028 },
	WARRIOR = { 6673, 5242, 6192, 11549, 11550, 11551, 25289 },
}

---A set holding every id in a list.
---@param ids number[]
---@return table<number, boolean>
local function SetOf(ids)
	local set = {}

	for _, id in ipairs(ids) do
		set[id] = true
	end

	return set
end

---The class buffs a client of one build ships, as ClassBuffs.lua builds them on load.
---@param buildNumber number
---@return table
local function ClassBuffsOn(buildNumber)
	local target = { Core = {}, Utils = { WoWEx = env.addon.Utils.WoWEx } }

	wow.setBuildNumber(buildNumber)

	local ok, err = pcall(assert(loadfile("src/Core/Auras/ClassBuffs.lua")), "MiniAuras", target)

	wow.setBuildNumber(RETAIL_BUILD)
	assert(ok, err)

	return target.Core.ClassBuffs
end

---Every id a buff counts as on the 1.x client, ranks included.
---@param buff table
---@return table<number, boolean>
local function ExpandedOnForever(buff)
	local wasForever = _G.WOW_PROJECT_ID == _G.WOW_PROJECT_CAMELOT

	wow.setBuildNumber(RANKED_BUILD)

	local expanded = env.addon.Core.SpellRanks:ExpandSet(buff.Auras, {})
	local copy = {}

	for id in pairs(expanded) do
		copy[id] = true
	end

	wow.setBuildNumber(wasForever and RANKED_BUILD or RETAIL_BUILD)

	return copy
end

---@param set table<number, boolean>
---@return number[]
local function SortedIds(set)
	local ids = {}

	for id in pairs(set) do
		ids[#ids + 1] = id
	end

	table.sort(ids)

	return ids
end

fw.describe("Frame Auras - the class buffs on the 1.x client", function()
	local shipped = {}

	for class, list in pairs(classBuffs) do
		shipped[class] = list
	end

	local forever = ClassBuffsOn(RANKED_BUILD)

	local carried = {}
	local known
	local readable

	local realAuraLookup = _G.C_UnitAuras.GetUnitAuraBySpellID

	---@param class string
	local function BecomeOnForever(class)
		for token in pairs(classBuffs) do
			classBuffs[token] = nil
		end

		for token, list in pairs(forever) do
			classBuffs[token] = list
		end

		wow.setUnitClass("player", class)
		wow.setBuildNumber(RANKED_BUILD)
	end

	---Slots drawn on the frame, which is how many icons the member is shown.
	---@return number
	local function ShownSlots()
		local holder = MarkOn(markFrame)
		local count = 0

		for _, slot in ipairs(holder and holder.Slots or {}) do
			if slot:IsShown() then
				count = count + 1
			end
		end

		return holder and holder:IsShown() and count or 0
	end

	fw.before_each(function()
		module:StopTesting()

		-- Put up again, since the section that owned it has taken it down.
		_G.CompactRaidFrame40 = markFrame

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = true
		options.ClassBuff.InstancesOnly = false
		options.ClassBuff.Glow = false

		for key in pairs(options.Enabled) do
			options.Enabled[key] = true
		end

		env.isRaid = false
		MoveTo("none")

		carried = {}
		known = nil
		readable = {}
		acm.restricted = false
		_G.UnitIsDeadOrGhost = nil

		_G.C_UnitAuras.GetUnitAuraBySpellID = function(unit, spellId)
			if unit == MARK_UNIT and carried[spellId] then
				return {}
			end

			return nil
		end

		_G.C_Secrets.GetSpellAuraSecrecy = function(spellId)
			return readable[spellId] and 0 or 2
		end

		_G.C_SpellBook = _G.C_SpellBook or {}
		_G.C_SpellBook.IsSpellKnown = function(spellId)
			return known == nil or known[spellId] == true
		end
	end)

	---Puts everything back as the other sections expect it.
	local function Restore()
		for token in pairs(classBuffs) do
			classBuffs[token] = nil
		end

		for token, list in pairs(shipped) do
			classBuffs[token] = list
		end

		wow.setUnitClass("player", MARK_CLASS)
		wow.setBuildNumber(RETAIL_BUILD)
		_G.C_UnitAuras.GetUnitAuraBySpellID = realAuraLookup
		_G.C_Secrets.GetSpellAuraSecrecy = function() return nil end
		_G.C_SpellBook.IsSpellKnown = nil
		acm.restricted = false
		options.ClassBuff.Glow = false
		module:StopTesting()
		DropRaidFrame(40)
		module:Refresh()
	end

	---Runs a body as a player of one class on the 1.x client, putting the section back afterwards.
	---@param class string
	---@param body fun()
	local function OnForever(class, body)
		BecomeOnForever(class)

		local ok, err = pcall(function()
			module:Refresh()
			body()
		end)

		Restore()
		assert(ok, err)
	end

	fw.it("ships a paladin one buff and a priest two, and no shaman or evoker", function()
		assert(forever.PALADIN and #forever.PALADIN == 1, "a paladin has the one blessing mark")
		assert(forever.PRIEST and #forever.PRIEST == 2, "a priest has Fortitude and Spirit")
		assert(forever.SHAMAN == nil and forever.EVOKER == nil, "Skyfury and Blessing of the Bronze do not exist there")
		assert(shipped.PALADIN == nil and #shipped.PRIEST == 1, "retail has no paladin and one priest buff")
		assert(shipped.SHAMAN and shipped.EVOKER, "and keeps its shaman and evoker")
	end)

	fw.it("counts exactly these ids, ranks included, for each buff", function()
		fw.eq(table.concat(SortedIds(ExpandedOnForever(forever.PALADIN[1])), ","),
			table.concat(SortedIds(SetOf(PALADIN_BUFF_IDS)), ","), "the paladin blessings")
		fw.eq(table.concat(SortedIds(ExpandedOnForever(forever.PRIEST[1])), ","),
			table.concat(SortedIds(SetOf(FORTITUDE_BUFF_IDS)), ","), "Fortitude")
		fw.eq(table.concat(SortedIds(ExpandedOnForever(forever.PRIEST[2])), ","),
			table.concat(SortedIds(SetOf(SPIRIT_BUFF_IDS)), ","), "Spirit")

		for class, ids in pairs(FOREVER_SHIPPED) do
			fw.eq(table.concat(SortedIds(ExpandedOnForever(forever[class][1])), ","),
				table.concat(SortedIds(SetOf(ids)), ","), "the " .. class .. " buff")
		end
	end)

	fw.it("clears the paladin mark with any one of Kings, Wisdom, or Might", function()
		OnForever("PALADIN", function()
			assert(ShownSlots() == 1, "a member with none of them is marked")

			for _, id in ipairs({ 20217, 19742, 19740, 19854, 25290, 25898, 25894, 25916, 19838 }) do
				carried = { [id] = true }
				module:Refresh()

				assert(ShownSlots() == 0, "id " .. id .. " clears it")
			end

			carried = { [1038] = true }
			module:Refresh()

			assert(ShownSlots() == 1, "Blessing of Salvation is not one of the three")
		end)
	end)

	fw.it("shows a priest two icons, then one, then none", function()
		OnForever("PRIEST", function()
			assert(ShownSlots() == 2, "missing Fortitude and Spirit")

			carried = { [1243] = true }
			module:Refresh()
			assert(ShownSlots() == 1, "Fortitude is on, so Spirit is left")

			local holder = MarkOn(markFrame)
			local size = holder:GetHeight()

			fw.eq(holder:GetWidth(), size, "one icon takes exactly its own width")

			carried = { [1243] = true, [27681] = true }
			module:Refresh()
			assert(ShownSlots() == 0, "Prayer of Spirit clears Spirit")

			carried = {}
			module:Refresh()

			holder = MarkOn(markFrame)
			assert(holder:GetWidth() > holder:GetHeight() * 2 - 1, "two icons make the holder wide enough for both")
		end)
	end)

	fw.it("only marks a buff the priest has learned, and picks up a new one on SPELLS_CHANGED", function()
		OnForever("PRIEST", function()
			known = { [1243] = true }
			module:Refresh()
			assert(ShownSlots() == 1, "Divine Spirit is not known yet")

			known = { [1243] = true, [14752] = true }
			acm.lastFrameForEvent("SPELLS_CHANGED"):TriggerEvent("SPELLS_CHANGED")

			assert(ShownSlots() == 2, "learning it brings its mark in")
		end)
	end)

	fw.it("hides marks while auras are secret, because every one of these ids is contextual", function()
		OnForever("PALADIN", function()
			acm.restricted = true
			module:Refresh()

			assert(ShownSlots() == 0, "a 2 from the client means unreadable in a match")

			for id in pairs(ExpandedOnForever(forever.PALADIN[1])) do
				readable[id] = true
			end

			module:Refresh()

			assert(ShownSlots() == 1, "an id the client calls never secret keeps the mark")
		end)
	end)

	fw.it("does not let one unreadable buff hide the other", function()
		OnForever("PRIEST", function()
			for id in pairs(ExpandedOnForever(forever.PRIEST[1])) do
				readable[id] = true
			end

			acm.restricted = true
			module:Refresh()

			assert(ShownSlots() == 1, "Fortitude is readable and missing, Spirit is not readable")
		end)
	end)

	fw.it("treats a client with no answer about secrecy as unreadable", function()
		OnForever("PALADIN", function()
			_G.C_Secrets.GetSpellAuraSecrecy = nil
			acm.restricted = true
			module:Refresh()

			assert(ShownSlots() == 0, "no answer is not a yes")
		end)
	end)

	fw.it("hides a warrior's Battle Shout mark while auras are secret", function()
		OnForever("WARRIOR", function()
			assert(ShownSlots() == 1, "out of combat it is marked")

			acm.restricted = true
			module:Refresh()

			assert(ShownSlots() == 0, "6673 is on the retail list but the 1.x client keeps it secret")
		end)
	end)

	fw.it("brings the marks back when the restriction lifts", function()
		OnForever("PALADIN", function()
			acm.restricted = true
			module:Refresh()
			assert(ShownSlots() == 0, "held back while restricted")

			acm.restricted = false
			acm.lastFrameForEvent("ADDON_RESTRICTION_STATE_CHANGED"):TriggerEvent("ADDON_RESTRICTION_STATE_CHANGED")

			assert(ShownSlots() == 1, "back without waiting for an aura change")
		end)
	end)

	---Holds C_Timer.After callbacks until the test runs them, as the client does for the next frame.
	---@return function[] queue
	---@return fun() run Runs and clears what is queued, then puts the timer back.
	local function HoldTimers()
		local queue = {}
		local real = _G.C_Timer.After

		_G.C_Timer.After = function(_, fn)
			queue[#queue + 1] = fn
		end

		return queue, function()
			_G.C_Timer.After = real

			local pending = {}

			for index, fn in ipairs(queue) do
				pending[index] = fn
				queue[index] = nil
			end

			for _, fn in ipairs(pending) do
				fn()
			end
		end
	end

	fw.it("reads the answers a frame after a restriction event, not inside it", function()
		OnForever("PALADIN", function()
			assert(ShownSlots() == 1, "fixture: marked while auras are not secret")

			local queue, run = HoldTimers()
			local frame = acm.lastFrameForEvent("SPELLS_CHANGED")

			frame:TriggerEvent("ADDON_RESTRICTION_STATE_CHANGED")
			assert(ShownSlots() == 1, "nothing is redrawn inside the handler")

			acm.restricted = true
			run()

			fw.eq(#queue, 0, "the pass ran")
			assert(ShownSlots() == 0, "the deferred pass saw the restriction and took the marks down")
		end)
	end)

	fw.it("brings the marks back when only combat ends", function()
		OnForever("PALADIN", function()
			acm.restricted = true
			module:Refresh()
			assert(ShownSlots() == 0, "held back while restricted")

			acm.restricted = false

			local _, run = HoldTimers()

			acm.lastFrameForEvent("SPELLS_CHANGED"):TriggerEvent("PLAYER_REGEN_ENABLED")
			run()

			assert(ShownSlots() == 1, "back without the restriction event")
		end)
	end)

	fw.it("queues one pass however many events arrive in a frame", function()
		OnForever("PALADIN", function()
			local queue, run = HoldTimers()
			local frame = acm.lastFrameForEvent("SPELLS_CHANGED")

			frame:TriggerEvent("PLAYER_REGEN_DISABLED")
			frame:TriggerEvent("ADDON_RESTRICTION_STATE_CHANGED")
			frame:TriggerEvent("PLAYER_REGEN_ENABLED")

			fw.eq(#queue, 1, "three events, one timer")

			run()
		end)
	end)

	fw.it("does nothing from a queued pass once the marks are switched off", function()
		OnForever("PALADIN", function()
			local _, run = HoldTimers()

			acm.lastFrameForEvent("SPELLS_CHANGED"):TriggerEvent("PLAYER_REGEN_ENABLED")

			options.ClassBuff.Enabled = false
			module:Refresh()
			run()

			assert(ShownSlots() == 0, "still down")
			options.ClassBuff.Enabled = true
		end)
	end)

	fw.it("registers the extra events on the 1.x client only", function()
		local events = { "SPELLS_CHANGED", "ADDON_RESTRICTION_STATE_CHANGED", "PLAYER_REGEN_DISABLED",
			"PLAYER_REGEN_ENABLED" }
		local frame

		OnForever("PRIEST", function()
			frame = acm.lastFrameForEvent("SPELLS_CHANGED")

			fw.not_nil(frame, "the marks listen on the 1.x client")

			for _, event in ipairs(events) do
				assert(frame._events[event], event .. " is registered there")
			end
		end)

		-- OnForever has put the section back on retail and refreshed.
		for _, event in ipairs(events) do
			assert(not frame._events[event], event .. " is not registered on retail")
		end

		assert(frame._events.UNIT_AURA, "while the marks themselves are still listening")
	end)

	fw.it("takes the glow down with an icon that is no longer drawn", function()
		options.ClassBuff.Glow = true

		OnForever("PRIEST", function()
			local holder = MarkOn(markFrame)

			assert(holder.Slots[2]:IsShown(), "fixture: both icons are drawn")

			carried = { [1243] = true }
			module:Refresh()

			assert(holder.Slots[1]:IsShown() and holder.Slots[1].Glow:IsShown(), "the icon left glows")
			assert(not holder.Slots[2]:IsShown(), "the other is gone, and its glow hangs off it")
		end)
	end)

	fw.it("draws both priest icons in full colour when the switch is off", function()
		options.ClassBuff.Desaturate = false

		OnForever("PRIEST", function()
			local holder = MarkOn(markFrame)

			assert(ShownSlots() == 2, "both are drawn")

			for index = 1, 2 do
				fw.eq(holder.Slots[index].Icon._lastArgs.SetDesaturated[1], false, "icon " .. index)
			end

			options.ClassBuff.Desaturate = true
			module:Refresh()

			for index = 1, 2 do
				fw.eq(holder.Slots[index].Icon._lastArgs.SetDesaturated[1], true, "icon " .. index .. " back to grey")
			end
		end)

		options.ClassBuff.Desaturate = true
	end)

	fw.it("glows every icon drawn, two at once", function()
		options.ClassBuff.Glow = true

		OnForever("PRIEST", function()
			local holder = MarkOn(markFrame)

			assert(ShownSlots() == 2, "both are drawn")

			for index = 1, 2 do
				local glow = holder.Slots[index].Glow

				assert(glow and glow:IsShown(), "icon " .. index .. " glows")
			end
		end)
	end)
end)

local classBuff = env.addon.Modules.FrameAuras.ClassBuff
-- A unit token the client hands over secret, which is a string the addon may pass back to the
-- engine but never read for itself.
local SECRET_UNIT = wow.markSecret("raid99")

---A value the client hands over where a frame belongs. Reading anything off one aborts the whole
---handler, so a guard that lets one through shows up here as an error rather than a wrong answer.
---@return table
local function SecretFrame()
	return wow.markSecret(setmetatable({}, {
		__index = function()
			error("read a value the client keeps secret")
		end,
	}))
end

fw.describe("Frame Auras - the rows when the client will not answer about a frame", function()
	fw.before_each(function()
		module:StopTesting()
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = false
		module:Refresh()
	end)

	fw.it("keeps a built row tracking while the client answers secretly about its unit", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(35)

		partyAuras:Refresh()
		acm.tickAll(400)

		local row = assert(GroupRowOn(frame, PARTY_BUFF_GROUP), "the frame got a buff row")
		local realExists = _G.UnitExists
		local secret = wow.markSecret({})

		local ok, err = pcall(function()
			assert(row._enabled == true, "the client is weighing auras against it to begin with")

			-- A loading screen, where the client answers about units secretly. A row switched off
			-- on that stops tracking a member who never went anywhere.
			_G.UnitExists = function()
				return secret
			end

			partyAuras:Refresh()

			assert(row._enabled == true, "an unreadable answer must not switch the row off")

			_G.UnitExists = function()
				return false
			end

			partyAuras:Refresh()

			assert(row._enabled == false, "an outright no does switch it off")
		end)

		_G.UnitExists = realExists
		DropRaidFrame(35)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(ok, err)
	end)

	fw.it("builds nothing for a frame whose unit the client keeps secret", function()
		options.Buffs.Enabled = true

		local frame = NewRaidFrame(36)

		-- Every token exists in this env, so the secret guard is the only thing that can stop the build.
		frame.unit = SECRET_UNIT

		partyAuras:Refresh()
		acm.tickAll(400)

		local skipped = ContainersOn(frame)

		frame.unit = "raid36"
		partyAuras:Refresh()
		acm.tickAll(400)

		local built = ContainersOn(frame)

		DropRaidFrame(36)
		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(skipped == 0, "a token nobody may read is no unit to build for, got " .. skipped)
		assert(built > 0, "and the pass after it builds what was skipped, got " .. built)
	end)

	fw.it("turns away a frame the client hands the row hooks secret", function()
		local hooks = PartyHooks()

		options.Buffs.Enabled = true
		partyAuras:Refresh()

		local ok = pcall(hooks.OnSetUnit, SecretFrame())

		options.Buffs.Enabled = false
		partyAuras:Refresh()

		assert(ok, "the hook read a frame it was never allowed to touch")
	end)
end)

fw.describe("Frame Auras - the target rows on a target switch", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.TargetFocus.Enabled = true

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

		options.TargetFocus.Enabled = false
		module:Refresh()

		assert((buffs._calls.SetUnit or 0) > buffSetUnits and (buffs._calls.Show or 0) > buffShows,
			"the buff row kept the last target's auras")
		assert((debuffs._calls.SetUnit or 0) > debuffSetUnits and (debuffs._calls.Show or 0) > debuffShows,
			"and so did the debuff row")
	end)
end)

fw.describe("Frame Auras - the target row when the client will not say what the target is", function()
	fw.before_each(function()
		module:StopTesting()
		targetAuras.Available = true
		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.ClassBuff.Enabled = false
		options.TargetFocus.Enabled = true
		options.TargetFocus.MyDebuffs = true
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
		options.TargetFocus.Enabled = false
		module:Refresh()

		assert(ok, err)
	end)
end)

targetAuras.Available = TARGET_ROWS_SHIPPED

-- A raid frame of its own, because a frame that has been marked before keeps its mark for the
-- session and a fresh mark could not be told from that one.
local secretMarkFrame = NewRaidFrame(40)

fw.describe("Frame Auras - the class buff mark when the client will not answer", function()
	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.TargetFocus.Enabled = false
		options.ClassBuff.Enabled = true
		options.ClassBuff.InstancesOnly = true

		wow.setUnitClass("player", MARK_CLASS)
		acm.restricted = false
		_G.UnitIsDeadOrGhost = nil
		buffed[MARK_UNIT] = nil
		secretMarkFrame.unit = MARK_UNIT
		MoveTo("party")

		module:Refresh()
	end)

	fw.it("marks a member the client answers plainly about", function()
		assert(Marked(secretMarkFrame), "the frame this section marks against does get a mark")
	end)

	fw.it("marks nothing on a frame whose unit the client keeps secret", function()
		-- Every token exists in this env, so the secret guard is the only thing that can stop the mark.
		secretMarkFrame.unit = SECRET_UNIT

		classBuff:Refresh()

		local marked = Marked(secretMarkFrame)

		secretMarkFrame.unit = MARK_UNIT

		assert(not marked, "a token nobody may read is no member to remind")
	end)

	fw.it("marks nobody while the client will only say secretly that a member is there", function()
		local realUnitExists = _G.UnitExists
		local realIsSecret = _G.issecretvalue
		local armed = false

		_G.UnitExists = function(unit)
			armed = true
			return realUnitExists(unit)
		end

		-- Consumed by the first secrecy check after a UnitExists call, so only the answer that
		-- call gave counts as secret and not some other true elsewhere in the refresh.
		_G.issecretvalue = function(value)
			if armed and value == true then
				armed = false
				return true
			end

			return realIsSecret(value)
		end

		local ok, err = pcall(function()
			classBuff:Refresh()

			assert(not Marked(secretMarkFrame), "an unreadable roster is nobody to remind")
		end)

		_G.UnitExists = realUnitExists
		_G.issecretvalue = realIsSecret

		assert(ok, err)
	end)

	fw.it("turns away a frame the client hands the mark's hooks secret", function()
		-- The mark installs its hooks after the rows do and the environment only remembers the
		-- last set, so this is the mark's own.
		local hooks = assert(env.unitFrameHooks, "the mark installed no frame hooks")

		assert(hooks ~= PartyHooks(), "the rows' hooks would prove nothing about the mark's")
		assert(pcall(hooks.OnSetUnit, SecretFrame()),
			"the hook read a frame it was never allowed to touch")
	end)
end)

DropRaidFrame(40)

-- The kick icon is a one-slot container the module builds itself, so the one a frame carries is
-- found by what was built on it.
local iconSlotContainer = env.addon.Core.IconSlotContainer
local kickSlot = env.addon.Core.KickSlot
local builtContainers = {}
local realNewContainer = iconSlotContainer.New

iconSlotContainer.New = function(self, ...)
	local container = realNewContainer(self, ...)

	builtContainers[#builtContainers + 1] = container

	return container
end

-- The numbers the kick was handed can only be read off the options KickSlot was given.
local kickHideNumbers = "unset"
local realKickSlotRender = kickSlot.Render

kickSlot.Render = function(self, container, kickEntry, slotOptions, previousTimer, onExpired)
	if kickEntry then
		kickHideNumbers = slotOptions.HideNumbers
	end

	return realKickSlotRender(self, container, kickEntry, slotOptions, previousTimer, onExpired)
end

local KICK_SPELL_ID = 1766

---The one-slot container a frame carries its kick icon in, nil where none was built.
---@param frame table
---@return IconSlotContainer?
local function KickContainerOn(frame)
	for index = #builtContainers, 1, -1 do
		local container = builtContainers[index]

		if container.Count == 1 and container.Frame:GetParent() == frame then
			return container
		end
	end

	return nil
end

---@param unit string
local function LandKick(unit)
	env.kicks[unit] = { Texture = "tex:kick", DurationObject = {}, StartTime = _G.GetTime(), Duration = 3 }
	env.fireKick(unit)
end

---How many times the tracker was asked for something about a unit.
---@param action string
---@param unit string
---@param since number
---@return number
local function KickCalls(action, unit, since)
	local count = 0

	for _, call in ipairs(env.kickCallsSince(since, unit)) do
		if call.Action == action then
			count = count + 1
		end
	end

	return count
end

fw.describe("Frame Auras - the kick icon leading the debuff row", function()
	local frame
	local unit
	local shippedSize = options.Debuffs.Size

	---A frame with a live debuff row, built on the current switches.
	---@param index number
	local function Build(index)
		frame = NewRaidFrame(index)
		unit = "raid" .. index
		options.Debuffs.Enabled = true

		partyAuras:Refresh()
		acm.tickAll(400)
	end

	local function Row()
		return assert(DebuffRow(frame), "the frame got a debuff row")
	end

	fw.before_each(function()
		module:StopTesting()

		options.Buffs.Enabled = false
		options.Debuffs.Enabled = false
		options.Debuffs.EnableNumbers = true
		options.Debuffs.LeadNumbersOnly = false
		options.Debuffs.ShowCrowdControl = false
		options.Debuffs.Padding = ICON_SPACING
		options.Debuffs.MaxIcons = 2
		options.Debuffs.Size = shippedSize
		options.Debuffs.LeadScale = dbDefaults.Modules.FrameAuras.Debuffs.LeadScale
		acm.restricted = false
		ResetPlacement()
		ResetFills()
		partyAuras:Refresh()

		for key in pairs(env.kicks) do
			env.kicks[key] = nil
		end

		kickHideNumbers = "unset"
	end)

	fw.it("builds no kick icon and holds no subscription while crowd control is off", function()
		local since = #env.kickCalls

		Build(1)

		assert(KickContainerOn(frame) == nil, "no container is built for a kick nobody asked for")
		assert(KickCalls("Watch", unit, since) == 0 and KickCalls("Subscribe", unit, since) == 0,
			"and the tracker is never asked to watch the unit")
	end)

	fw.it("watches the unit and draws a kick at the crowd control size once crowd control is on", function()
		options.Debuffs.ShowCrowdControl = true

		local since = #env.kickCalls

		Build(2)

		assert(KickCalls("Watch", unit, since) == 1 and KickCalls("Subscribe", unit, since) == 1,
			"the unit is watched and subscribed once")

		local container = assert(KickContainerOn(frame), "the kick got a container")

		assert(not container.Slots[1].IsUsed, "and it is empty until somebody is kicked")

		LandKick(unit)

		assert(container.Slots[1].IsUsed, "the kick fills the slot")

		local plain = Row()._groups[DEBUFF_GROUP].layout.elementHeight

		assert(plain > 0, "the row has a size to be measured against")
		assert(math.abs(container.Slots[1].Frame:GetWidth() - plain * LEAD_SCALE) < 0.01,
			"the icon is drawn at the size the crowd control group is, got " .. container.Slots[1].Frame:GetWidth())

		env.kicks[unit] = nil
		env.fireKick(unit)

		assert(not container.Slots[1].IsUsed, "the slot clears once the kick is gone")
	end)

	fw.it("draws the kick at the lead size setting", function()
		options.Debuffs.ShowCrowdControl = true

		Build(5)

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick(unit)

		local plain = Row()._groups[DEBUFF_GROUP].layout.elementHeight

		options.Debuffs.LeadScale = 1.8
		partyAuras:Refresh()

		assert(math.abs(container.Slots[1].Frame:GetWidth() - plain * 1.8) < 0.01,
			"the kick follows the setting, got " .. container.Slots[1].Frame:GetWidth())

		options.Debuffs.LeadScale = 1.2
		acm.restricted = true
		partyAuras:Refresh()

		assert(math.abs(container.Slots[1].Frame:GetWidth() - plain * 1.8) < 0.01,
			"while a restyle is held back the kick keeps the share the row's buttons carry, got "
				.. container.Slots[1].Frame:GetWidth())

		acm.restricted = false
		acm.tickAll(400)
		partyAuras:Refresh()

		assert(math.abs(container.Slots[1].Frame:GetWidth() - plain * 1.2) < 0.01,
			"and takes the new one once it lands, got " .. container.Slots[1].Frame:GetWidth())
	end)

	fw.it("takes the row's first corner and sends the row after it while a kick shows", function()
		options.Debuffs.ShowCrowdControl = true

		Build(3)

		local container = assert(KickContainerOn(frame), "the kick got a container")
		local row = Row()
		local rowPoint, rowTo, _, rowX, rowY = row:GetPoint(1)

		assert(rowTo == frame, "fixture: the row hangs off the frame until a kick lands")

		LandKick(unit)

		local kickPoint, kickTo, _, kickX, kickY = container.Frame:GetPoint(1)

		assert(kickPoint == rowPoint and kickTo == frame and kickX == rowX and kickY == rowY,
			"the kick sits exactly where the row's first icon did, got " .. tostring(kickPoint))

		local point, relativeTo, relativePoint, x = row:GetPoint(1)

		assert(relativeTo == container.Frame, "the row now hangs off the kick")
		assert(point == "BOTTOMLEFT" and relativePoint == "BOTTOMRIGHT",
			"from its far edge on the same line, got " .. tostring(point) .. " to " .. tostring(relativePoint))
		assert(x == ICON_SPACING, "a gap of the row's padding away, got " .. tostring(x))

		env.kicks[unit] = nil
		env.fireKick(unit)

		local _, backTo, _, backX, backY = row:GetPoint(1)

		assert(backTo == frame and backX == rowX and backY == rowY, "and goes home when the kick ends")
	end)

	fw.it("mirrors the chain for a row that fills leftwards", function()
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.Anchor = "BOTTOMRIGHT"
		options.Debuffs.Grow = "LEFT_UP"

		Build(4)

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick(unit)

		local point, relativeTo, relativePoint, x = Row():GetPoint(1)

		assert(relativeTo == container.Frame and point == "BOTTOMRIGHT" and relativePoint == "BOTTOMLEFT",
			"the row hangs off the kick's near side, got " .. tostring(point) .. " to " .. tostring(relativePoint))
		assert(x == -ICON_SPACING, "and the gap opens the other way, got " .. tostring(x))
	end)

	fw.it("puts a centred row's kick left of the anchor and the row to its right", function()
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.Grow = "CENTER"

		Build(5)

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick(unit)

		assert(container.Frame:GetPoint(1) == "TOPRIGHT", "the kick is pinned by its right edge")

		local point, relativeTo, relativePoint = Row():GetPoint(1)

		assert(relativeTo == container.Frame and point == "TOPLEFT" and relativePoint == "TOPRIGHT",
			"and the row starts at its right, got " .. tostring(point) .. " to " .. tostring(relativePoint))
	end)

	fw.it("shows and hides with the crowd control switch while a kick is up", function()
		options.Debuffs.ShowCrowdControl = true

		local since = #env.kickCalls

		Build(6)

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick(unit)
		assert(container.Slots[1].IsUsed, "fixture: the kick is showing")

		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()

		assert(not container.Slots[1].IsUsed, "switching it off clears the icon")
		assert(KickCalls("Unsubscribe", unit, since) == 1, "and lets the subscription go")
		assert(select(2, Row():GetPoint(1)) == frame, "with the row back in its corner")

		env.fireKick(unit)

		options.Debuffs.ShowCrowdControl = true
		partyAuras:Refresh()

		assert(container.Slots[1].IsUsed, "switching it back on shows the kick that is still running")
		assert(KickCalls("Subscribe", unit, since) == 2, "on a fresh subscription")
		assert(KickCalls("Unwatch", unit, since) == 0, "and the tracker is never told to stop watching")
	end)

	fw.it("moves its subscription to the unit a frame is re-pointed at", function()
		options.Debuffs.ShowCrowdControl = true

		local since = #env.kickCalls

		Build(7)

		frame.unit = "raid8"
		PartyHooks().OnSetUnit(frame)

		assert(KickCalls("Unsubscribe", "raid7", since) == 1, "the old unit's subscription is dropped")
		assert(KickCalls("Subscribe", "raid8", since) == 1 and KickCalls("Watch", "raid8", since) == 1,
			"and the new one is watched and subscribed")

		for _, call in ipairs(env.kickCallsSince(since)) do
			assert(call.Action ~= "Unwatch", "nothing is ever unwatched, the tracker keeps no count")
		end

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick("raid8")

		assert(container.Slots[1].IsUsed, "a kick on the new unit draws")
	end)

	fw.it("hides the kick's numbers with the row's switch, and keeps them under the lead rule", function()
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.EnableNumbers = false

		Build(9)
		LandKick(unit)

		assert(kickHideNumbers == true, "the row's numbers switch off takes the kick's with it")

		options.Debuffs.EnableNumbers = true
		options.Debuffs.LeadNumbersOnly = true
		partyAuras:Refresh()
		LandKick(unit)

		assert(kickHideNumbers == false,
			"numbers kept to the head of the row keep the kick's, which is a lead, got " .. tostring(kickHideNumbers))
	end)

	fw.it("previews a kick ahead of the row, and only while crowd control is on", function()
		options.Debuffs.ShowCrowdControl = true
		options.Debuffs.MaxIcons = 3

		Build(10)
		ResetFills()
		module:StartTesting()

		local kickFill
		local rowFill

		for _, fill in ipairs(fills) do
			if fill.Frame:GetParent() == frame then
				if fill.Spells[1] == KICK_SPELL_ID then
					kickFill = fill
				else
					rowFill = fill
				end
			end
		end

		assert(kickFill, "the preview drew the kick stand-in")
		assert(rowFill and rowFill.Lead == 2, "the preview row's own stand-ins are as they were")
		assert(select(2, rowFill.Frame:GetPoint(1)) == kickFill.Frame, "and it is chained after the kick")

		local plain = rowFill.Container.Slots[3].Frame:GetWidth()

		assert(math.abs(kickFill.Container.Slots[1].Frame:GetWidth() - plain * LEAD_SCALE) < 0.01,
			"the stand-in is drawn at the lead size")

		options.Debuffs.ShowCrowdControl = false
		partyAuras:Refresh()

		assert(not kickFill.Container.Slots[1].IsUsed, "switching crowd control off mid-preview wipes the stand-in")

		ResetFills()
		module:StopTesting()
		module:StartTesting()

		for _, fill in ipairs(fills) do
			assert(fill.Spells[1] ~= KICK_SPELL_ID, "with crowd control off no kick is previewed")
		end
	end)

	fw.it("sizes the kick off the row's own size once a held-back restyle lands", function()
		-- The mock's screen carries no size until told, which hides a real size behind the fallback.
		local screenWidth, screenHeight = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()

		_G.UIParent:SetSize(1920, 1080)

		local ok, err = pcall(function()
			options.Debuffs.ShowCrowdControl = true
			frame = NewRaidFrame(11)
			frame:SetSize(100, 80)
			unit = "raid11"
			options.Debuffs.Enabled = true
			partyAuras:Refresh()
			acm.tickAll(400)

			local container = assert(KickContainerOn(frame), "the kick got a container")
			local before = Row()._groups[DEBUFF_GROUP].layout.elementHeight

			assert(before ~= FALLBACK_ICON_SIZE, "the row measured the frame, got " .. before)

			options.Debuffs.Size = shippedSize + 25
			acm.restricted = true
			partyAuras:Refresh()

			local held = Row()._groups[DEBUFF_GROUP].layout.elementHeight

			assert(math.abs(container.Slots[1].Frame:GetWidth() - held * LEAD_SCALE) < 0.01,
				"while a restyle is held back the kick keeps the size the row has, got "
					.. container.Slots[1].Frame:GetWidth())

			acm.restricted = false
			acm.tickAll(400)
			partyAuras:Refresh()

			local landed = Row()._groups[DEBUFF_GROUP].layout.elementHeight

			assert(landed > before, "the row took the new size")
			assert(math.abs(container.Slots[1].Frame:GetWidth() - landed * LEAD_SCALE) < 0.01,
				"and the kick follows it, got " .. container.Slots[1].Frame:GetWidth())
		end)

		_G.UIParent:SetSize(screenWidth, screenHeight)

		assert(ok, err)
	end)

	fw.it("clears a kick that ends while its frame is hidden, and puts the row back", function()
		options.Debuffs.ShowCrowdControl = true
		Build(12)

		local visible = true

		frame.IsVisible = function()
			return visible
		end

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick(unit)
		assert(select(2, Row():GetPoint(1)) == container.Frame, "the row is chained after the kick")

		visible = false
		env.kicks[unit] = nil
		acm.runTimers()

		assert(not container.Slots[1].IsUsed, "the slot cleared though nothing could be seen")
		assert(select(2, Row():GetPoint(1)) == frame, "and the row is back in its corner")
	end)

	fw.it("lets the subscription go and clears the kick when the debuff row is switched off", function()
		options.Debuffs.ShowCrowdControl = true
		Build(13)

		local container = assert(KickContainerOn(frame), "the kick got a container")

		LandKick(unit)
		assert(container.Slots[1].IsUsed, "the kick is up")

		local since = #env.kickCalls

		options.Debuffs.Enabled = false
		partyAuras:Refresh()

		assert(KickCalls("Unsubscribe", unit, since) == 1, "the subscription is let go")
		assert(KickCalls("Unwatch", unit, since) == 0, "without the tracker being told to stop watching")
		assert(not container.Slots[1].IsUsed, "and the slot is cleared")
	end)

	fw.it("never watches or subscribes for a pet frame", function()
		options.Debuffs.ShowCrowdControl = true
		env.pets.raidpet1 = true

		local since = #env.kickCalls

		frame = NewRaidFrame(14)
		frame.unit = "raidpet1"
		options.Debuffs.Enabled = true
		partyAuras:Refresh()
		env.pets.raidpet1 = nil

		assert(KickCalls("Watch", "raidpet1", since) == 0, "a pet is not watched")
		assert(KickCalls("Subscribe", "raidpet1", since) == 0, "nor subscribed to")
		assert(KickContainerOn(frame) == nil, "and gets no kick container")
	end)
end)

iconSlotContainer.New = realNewContainer
kickSlot.Render = realKickSlotRender

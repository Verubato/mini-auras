-- Tests for Core/Profiles/ProfileManager.lua against the real MiniFramework + Migrator (genuine
-- default db and merge semantics). The profile system's core contracts:
--   * switching swaps payload values while preserving table identities (config-UI closures
--     capture nested tables at Build time and must stay valid),
--   * profile data survives Migrator soft resets (opaque-cache round-trip),
--   * every payload key is healable from dbDefaults (FillDefaults),
--   * lifecycle operations (create/delete/rename/auto-switch) keep the db consistent,
--   * resetting the active profile touches only that profile's payload, leaving every other
--     profile, db.Modules' table identity, and everything outside PayloadKeys untouched.

local fw = require("Framework")
local wow = require("WowApi")
wow.setup()
local acm = require("AuraContainerMock")
acm.setup()
acm.reset()

local inCombat = false
_G.InCombatLockdown = function()
	return inCombat
end
_G.UnitName = function()
	return "Tester"
end
_G.GetRealmName = function()
	return "TestRealm"
end
local currentSpecId = nil
_G.GetSpecialization = function()
	return currentSpecId and 1 or nil
end
_G.GetSpecializationInfo = function()
	return currentSpecId
end
-- 12.1 reads the spec off C_SpecializationInfo, so point it at the same stubs. WoWEx prefers it
-- and falls back to the globals above on the classic clients.
_G.C_SpecializationInfo = {
	GetSpecialization = _G.GetSpecialization,
	GetSpecializationInfo = _G.GetSpecializationInfo,
}
_G.MiniAurasDB = nil

local refreshCount = 0
local addon = {
	Utils = {},
	Core = {},
	Modules = {},
	Config = {},
	L = setmetatable({}, {
		__index = function(_, key)
			return key
		end,
	}),
	Refresh = function()
		refreshCount = refreshCount + 1
	end,
}

local addonFiles = require("AddonFiles")
addonFiles.load(addonFiles.framework, addon)

-- ProfileManager reads the player's spec through WoWEx.
assert(loadfile("src/Utils/WoWEx.lua"))("MiniAuras", addon)

assert(loadfile("src/Core/Profiles/ProfileManager.lua"))("MiniAuras", addon)
addonFiles.load(addonFiles.migrator, addon)

local profileManager = addon.Core.ProfileManager
local migrator = addon.Config.Migrator

local db = migrator:GetAndUpgradeDb()
profileManager:Init()
local specEvents = acm.lastFrameForEvent("PLAYER_SPECIALIZATION_CHANGED")
assert(specEvents, "profile manager event frame")

fw.describe("ProfileManager - payload invariants", function()
	fw.it("every payload key exists in the default schema (FillDefaults can heal it)", function()
		_G.MiniAurasDB = nil
		local fresh = migrator:GetAndUpgradeDb()
		for _, key in ipairs(profileManager.PayloadKeys) do
			assert(fresh[key] ~= nil, "payload key missing from dbDefaults: " .. key)
		end
		_G.MiniAurasDB = db -- restore the live db for the remaining tests
	end)

	fw.it("Init seeded a complete Default profile", function()
		assert(db.ActiveProfile == "Default")
		local slot = db.Profiles.Default
		assert(slot, "Default profile exists")
		for _, key in ipairs(profileManager.PayloadKeys) do
			assert(slot[key] ~= nil, "snapshot missing payload key: " .. key)
		end
	end)
end)

fw.describe("ProfileManager - switching", function()
	fw.it("carries the auras module's tracked spell deltas per profile", function()
		-- These are spellId -> true hashes against an empty default schema, the same shape that
		-- CleanTable strips on a soft reset. Profiles copy them wholesale instead, so a custom
		-- spell added under one profile must not leak into another.
		local spells = db.Modules.ImportantAuras.Spells
		spells.Custom[123456] = true
		spells.Enabled[235313] = true
		spells.Disabled[45438] = true

		profileManager:CreateProfile("Spells", nil)
		profileManager:SwitchProfile("Spells")
		db.Modules.ImportantAuras.Spells.Custom[123456] = nil

		profileManager:SwitchProfile("Default")
		assert(db.Modules.ImportantAuras.Spells.Custom[123456],
			"the custom id came back with its own profile")
		assert(db.Modules.ImportantAuras.Spells.Disabled[45438],
			"and so did the disabled one")
		assert(db.Modules.ImportantAuras.Spells.Enabled[235313],
			"and the opt-in for an off-by-default spell")

		profileManager:SwitchProfile("Spells")
		assert(not db.Modules.ImportantAuras.Spells.Custom[123456],
			"the other profile kept its own removal")

		profileManager:SwitchProfile("Default")
		profileManager:DeleteProfile("Spells")
	end)

	fw.it("keeps the class a custom spell is filed under across a switch", function()
		db.Modules.ImportantAuras.Spells.Custom[123457] = "PALADIN"

		profileManager:CreateProfile("Tagged", nil)
		profileManager:SwitchProfile("Tagged")
		db.Modules.ImportantAuras.Spells.Custom[123457] = nil

		profileManager:SwitchProfile("Default")
		assert(db.Modules.ImportantAuras.Spells.Custom[123457] == "PALADIN",
			"the class tag came back with its own profile")

		db.Modules.ImportantAuras.Spells.Custom[123457] = nil
		profileManager:DeleteProfile("Tagged")
	end)

	fw.it("round-trips values and preserves nested table identities", function()
		-- Snapshot current state into a second profile, then diverge the live db.
		profileManager:CreateProfile("Alt", nil)
		db.GlowType = "Static Pixel Border"
		db.Modules.CrowdControl.Default.Icons.Size = 48

		-- References captured "at Build time" by config UI closures.
		local modulesRef = db.Modules
		local iconsRef = db.Modules.CrowdControl.Default.Icons

		profileManager:SwitchProfile("Alt")
		assert(db.ActiveProfile == "Alt")
		assert(db.GlowType ~= "Static Pixel Border", "Alt restored the pre-divergence glow type")
		assert(iconsRef.Size ~= 48, "Alt restored the pre-divergence icon size")
		assert(db.Modules == modulesRef, "db.Modules identity preserved")
		assert(db.Modules.CrowdControl.Default.Icons == iconsRef, "nested table identity preserved")

		-- Switching saved the divergent state into Default. Switching back restores it.
		profileManager:SwitchProfile("Default")
		assert(db.GlowType == "Static Pixel Border" and iconsRef.Size == 48, "Default kept the divergent values")
		assert(db.Modules == modulesRef and db.Modules.CrowdControl.Default.Icons == iconsRef, "identities stable across both switches")
	end)

	fw.it("fires callbacks and a refresh on switch", function()
		local firedWith
		profileManager:RegisterOnProfileChanged("test", function(name)
			firedWith = name
		end)
		local refreshesBefore = refreshCount
		profileManager:SwitchProfile("Alt")
		assert(firedWith == "Alt", "callback got the new profile name")
		assert(refreshCount > refreshesBefore, "addon refresh triggered")

		profileManager:UnregisterOnProfileChanged("test")
		firedWith = nil
		profileManager:SwitchProfile("Default")
		assert(firedWith == nil, "unregistered callback must not fire")
	end)

	fw.it("runs a runLast callback after every ordinary one", function()
		-- The config panels read group data a module fills in from its own callback, so they
		-- crash on a half-built group when the two fire the other way round.
		local order = {}
		profileManager:RegisterOnProfileChanged("ui", function()
			order[#order + 1] = "ui"
		end, true)
		for i = 1, 5 do
			profileManager:RegisterOnProfileChanged("module" .. i, function()
				order[#order + 1] = "module"
			end)
		end

		profileManager:SwitchProfile("Alt")
		assert(#order == 6, "every callback fired")
		assert(order[6] == "ui", "the runLast callback fired last")

		-- Re-registering under the same key moves it rather than leaving a copy behind.
		order = {}
		profileManager:RegisterOnProfileChanged("ui", function()
			order[#order + 1] = "ui"
		end)
		profileManager:SwitchProfile("Default")
		local uiCount = 0
		for _, entry in ipairs(order) do
			uiCount = uiCount + (entry == "ui" and 1 or 0)
		end
		assert(uiCount == 1, "the callback fires once after moving buckets")

		-- "ui" now sits in the ordinary bucket, so unregistering it proves nothing about the
		-- other one. "last" is here to be cleared out of that one.
		profileManager:RegisterOnProfileChanged("last", function()
			order[#order + 1] = "last"
		end, true)
		profileManager:UnregisterOnProfileChanged("last")
		profileManager:UnregisterOnProfileChanged("ui")
		for i = 1, 5 do
			profileManager:UnregisterOnProfileChanged("module" .. i)
		end
		order = {}
		profileManager:SwitchProfile("Alt")
		profileManager:SwitchProfile("Default")
		assert(#order == 0, "unregister clears both buckets")
	end)

	fw.it("switches immediately during combat", function()
		inCombat = true
		profileManager:SwitchProfile("Alt")
		assert(db.ActiveProfile == "Alt", "switch applied during combat")

		inCombat = false
		profileManager:SwitchProfile("Default")
	end)

	fw.it("heals payload keys missing from an old snapshot", function()
		-- Simulate a profile saved by an older addon version lacking a newer key.
		db.Profiles.Alt.FadeWithParent = nil
		profileManager:SwitchProfile("Alt")
		assert(db.FadeWithParent ~= nil, "FillDefaults restored the missing key")
		profileManager:SwitchProfile("Default")
	end)

	fw.it("fills a module the snapshot lacks in place, without writing to the snapshot", function()
		local alerts = db.Modules.Alerts
		local icons = alerts.Icons
		local stored = db.Profiles.Alt.Modules.Alerts

		db.Profiles.Alt.Modules.Alerts = nil
		profileManager:SwitchProfile("Alt")

		local snapshot = db.Profiles.Alt.Modules.Alerts
		local sameModule, sameIcons = db.Modules.Alerts == alerts, alerts.Icons == icons

		db.Profiles.Alt.Modules.Alerts = stored
		profileManager:SwitchProfile("Default")

		assert(sameModule and sameIcons, "an options page keeps the tables it was built with")
		assert(snapshot == nil, "the stored profile is only read")
	end)

	fw.it("keeps every value the snapshot does have", function()
		local modules = db.Profiles.Alt.Modules
		local storedSpells = modules.FrameAuras.Spells
		local storedPlace = modules.CrowdControl.Enabled.World

		modules.FrameAuras.Spells = { Disabled = {}, Custom = {} }
		modules.CrowdControl.Enabled.World = false
		db.Modules.FrameAuras.Spells.Custom[12345] = true
		profileManager:SwitchProfile("Alt")

		local spells = db.Modules.FrameAuras.Spells
		local place = db.Modules.CrowdControl.Enabled.World
		local empty = next(spells.Disabled) == nil and next(spells.Custom) == nil

		profileManager:SwitchProfile("Default")
		db.Modules.FrameAuras.Spells.Custom[12345] = nil
		db.Profiles.Alt.Modules.FrameAuras.Spells = storedSpells
		db.Profiles.Alt.Modules.CrowdControl.Enabled.World = storedPlace

		assert(place == false, "a switch that is off stays off")
		assert(empty, "an empty list stays empty")
	end)
end)

fw.describe("ProfileManager - lifecycle operations", function()
	fw.it("CreateProfile copies a source deeply (no shared tables)", function()
		profileManager:CreateProfile("Copy", "Alt")
		assert(db.Profiles.Copy, "copy created")
		db.Profiles.Copy.Modules.CrowdControl.Default.Icons.Size = 999
		assert(db.Profiles.Alt.Modules.CrowdControl.Default.Icons.Size ~= 999, "source unaffected by mutating the copy")
	end)

	fw.it("CreateProfile refuses duplicates and empty names", function()
		local before = #profileManager:GetProfileNames()
		profileManager:CreateProfile("Copy", nil)
		profileManager:CreateProfile("", nil)
		assert(#profileManager:GetProfileNames() == before, "no new profiles created")
	end)

	fw.it("RenameProfile moves the slot and updates active/auto-switch references", function()
		profileManager:SetAutoSwitchRule(250, "Copy")
		profileManager:RenameProfile("Copy", "Renamed")
		assert(db.Profiles.Renamed and db.Profiles.Copy == nil, "slot moved")
		assert(profileManager:GetAutoSwitchRule(250) == "Renamed", "auto-switch rule updated")

		-- Refuses to clobber an existing profile.
		profileManager:RenameProfile("Renamed", "Alt")
		assert(db.Profiles.Renamed and db.Profiles.Alt, "collision refused")
	end)

	fw.it("DeleteProfile clears auto-switch rules and refuses the last profile", function()
		profileManager:DeleteProfile("Renamed")
		assert(db.Profiles.Renamed == nil, "profile deleted")
		assert(profileManager:GetAutoSwitchRule(250) == nil, "auto-switch rule for deleted profile cleared")

		profileManager:DeleteProfile("Alt")
		assert(#profileManager:GetProfileNames() == 1, "one profile left")
		local last = profileManager:GetProfileNames()[1]
		profileManager:DeleteProfile(last)
		assert(db.Profiles[last], "the last profile cannot be deleted")
	end)

	fw.it("deleting the ACTIVE profile switches to a remaining one", function()
		profileManager:CreateProfile("Doomed", nil)
		profileManager:SwitchProfile("Doomed")
		db.IconZoom = false
		profileManager:DeleteProfile("Doomed")
		assert(db.Profiles.Doomed == nil, "active profile deleted")
		assert(db.ActiveProfile ~= "Doomed", "switched away")
		assert(db.IconZoom ~= false, "remaining profile's payload applied")
	end)

	fw.it("deleting the ACTIVE profile heals keys the survivor's snapshot predates", function()
		-- The survivor simulates a profile saved by an older addon version, named to sort
		-- first so the delete switchover lands on it. The profile-changed callbacks refresh
		-- the open config panels, so the heal has to happen on this path too. A hole in the
		-- payload is a nil-index in the first colour swatch a panel rebinds.
		profileManager:CreateProfile("AOld", nil)
		db.Profiles.AOld.FadeWithParent = nil
		db.Profiles.AOld.Modules.Alerts.Icons.ImportantColor = nil

		profileManager:CreateProfile("Doomed", nil)
		profileManager:SwitchProfile("Doomed")
		profileManager:DeleteProfile("Doomed")

		assert(db.ActiveProfile == "AOld", "switchover landed on the old snapshot")
		assert(db.FadeWithParent ~= nil, "missing top-level key healed")
		assert(db.Modules.Alerts.Icons.ImportantColor ~= nil, "missing nested key healed")

		profileManager:SwitchProfile("Default")
		profileManager:DeleteProfile("AOld")
	end)
end)

fw.describe("ProfileManager - auto switch", function()
	fw.it("spec change applies the matching per-character rule", function()
		profileManager:CreateProfile("PvPSpec", nil)
		profileManager:SetAutoSwitchRule(261, "PvPSpec")

		currentSpecId = 261
		specEvents:TriggerEvent("PLAYER_SPECIALIZATION_CHANGED")
		assert(db.ActiveProfile == "PvPSpec", "auto-switched to the rule's profile")

		-- No rule for this spec: stays put.
		currentSpecId = 262
		specEvents:TriggerEvent("PLAYER_SPECIALIZATION_CHANGED")
		assert(db.ActiveProfile == "PvPSpec", "no rule, no switch")
		currentSpecId = nil
	end)
end)

fw.describe("ProfileManager - Migrator interop", function()
	fw.it("profiles, active selection and auto-switch rules survive a soft reset", function()
		profileManager:SetAutoSwitchRule(263, "PvPSpec")
		local profileCountBefore = #profileManager:GetProfileNames()

		db.Version = db.Version + 100 -- future-version db forces the SoftReset path
		local healed = migrator:GetAndUpgradeDb()

		assert(healed.Profiles and healed.Profiles.PvPSpec, "profile slots survived")
		assert(#profileManager:GetProfileNames() == profileCountBefore, "no profiles lost")
		assert(healed.ActiveProfile == "PvPSpec", "active selection survived")
		assert(healed.AutoSwitch["Tester-TestRealm"][263] == "PvPSpec", "auto-switch rules survived")
	end)
end)

fw.describe("ProfileManager - ResetCurrentProfileToDefaults", function()
	-- The first case runs the one reset. The rest inspect what it left behind.
	local profilesRef, modulesRef, iconsRef, namesBefore

	fw.it("leaves other profiles' stored payloads untouched, nested tables included", function()
		profileManager:SwitchProfile("Default")
		profileManager:CreateProfile("ResetSiblingA", nil)
		profileManager:CreateProfile("ResetSiblingB", nil)

		-- Default is diverged and left inactive, so a reset that wrote the slot the defaults name
		-- rather than the active one shows up here.
		profileManager:SwitchProfile("Default")
		db.GlowType = "Static Pixel Border"
		db.Modules.CrowdControl.Default.Icons.Size = 99

		profileManager:SwitchProfile("ResetSiblingB")
		db.GlowType = "Static Pixel Border"
		db.Modules.CrowdControl.Default.Icons.Size = 55

		profileManager:SwitchProfile("ResetSiblingA")
		db.GlowType = "Static Pixel Border"
		db.IconZoom = false
		db.Modules.CrowdControl.Default.Icons.Size = 77
		profileManager:SetAutoSwitchRule(999, "ResetSiblingB")
		db.MillisecondsThreshold = 42

		profilesRef = db.Profiles
		modulesRef = db.Modules
		iconsRef = db.Modules.CrowdControl.Default.Icons
		namesBefore = profileManager:GetProfileNames()

		profileManager:ResetCurrentProfileToDefaults()

		assert(db.Profiles.Default.GlowType == "Static Pixel Border", "the inactive default slot is untouched")
		assert(db.Profiles.Default.Modules.CrowdControl.Default.Icons.Size == 99, "including its nested values")
		assert(db.Profiles.ResetSiblingB.GlowType == "Static Pixel Border", "sibling B top-level value untouched")
		assert(db.Profiles.ResetSiblingB.Modules.CrowdControl.Default.Icons.Size == 55, "sibling B nested value untouched")
	end)

	fw.it("restores the active profile's payload to factory defaults", function()
		assert(db.GlowType == "Slot Glow", "GlowType back to default")
		assert(db.IconZoom == true, "IconZoom back to default")
		assert(db.Modules.CrowdControl.Default.Icons.Size == 32, "nested module default restored")
	end)

	fw.it("writes the restored payload through to the active profile's stored slot", function()
		assert(db.Profiles.ResetSiblingA.GlowType == "Slot Glow", "the reset reached the stored slot")
		assert(db.Profiles.ResetSiblingA.Modules.CrowdControl.Default.Icons.Size == 32,
			"including its nested values")
	end)

	fw.it("does not replace or empty db.Profiles, and leaves the profile set and active selection unchanged", function()
		assert(db.Profiles == profilesRef, "db.Profiles table identity preserved")
		local namesAfter = profileManager:GetProfileNames()
		assert(#namesAfter == #namesBefore, "same number of profiles")
		for i, name in ipairs(namesBefore) do
			assert(namesAfter[i] == name, "profile name set unchanged: " .. name)
		end
		assert(db.ActiveProfile == "ResetSiblingA", "active profile selection unchanged")
	end)

	fw.it("leaves auto-switch rules in place", function()
		assert(profileManager:GetAutoSwitchRule(999) == "ResetSiblingB", "auto-switch rule survived the reset")
	end)

	fw.it("leaves non-payload top-level keys in place", function()
		assert(db.MillisecondsThreshold == 42, "a key outside PayloadKeys survived the reset")
	end)

	fw.it("preserves db.Modules table identity, and the identity of tables nested inside it", function()
		assert(db.Modules == modulesRef, "db.Modules identity preserved")
		assert(db.Modules.CrowdControl.Default.Icons == iconsRef, "nested Icons table identity preserved")

		profileManager:SwitchProfile("Default")
		profileManager:DeleteProfile("ResetSiblingA")
		profileManager:DeleteProfile("ResetSiblingB")
		db.MillisecondsThreshold = 5
	end)
end)

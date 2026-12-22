-- Tests for Config/Migrator.lua running against the real MiniFramework table utilities
-- (GetSavedVars/CopyTable/CleanTable), since the migration semantics live in that combination.
-- The black-box invariant is "any input produces a valid current-version db".

local fw = require("Framework")
local wow = require("WowApi")
wow.setup()
local acm = require("AuraContainerMock")
acm.setup()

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
}

local addonFiles = require("AddonFiles")
addonFiles.load(addonFiles.framework, addon)
-- ProfileManager before Migrator: UpgradeToVersion37 snapshots profiles via its PayloadKeys.
assert(loadfile("src/Core/Profiles/ProfileManager.lua"))("MiniAuras", addon)
addonFiles.load(addonFiles.migrator, addon)

local migrator = addon.Config.Migrator

local function deepEquals(a, b, path)
	path = path or "root"
	if type(a) ~= type(b) then
		return false, path .. " type mismatch"
	end
	if type(a) ~= "table" then
		if a ~= b then
			return false, path .. " " .. tostring(a) .. " ~= " .. tostring(b)
		end
		return true
	end
	for key, value in pairs(a) do
		local ok, why = deepEquals(value, b[key], path .. "." .. tostring(key))
		if not ok then
			return false, why
		end
	end
	for key in pairs(b) do
		if a[key] == nil then
			return false, path .. "." .. tostring(key) .. " only in second"
		end
	end
	return true
end

local function deepCopy(t)
	if type(t) ~= "table" then
		return t
	end
	local out = {}
	for key, value in pairs(t) do
		out[key] = deepCopy(value)
	end
	return out
end

-- The current schema version, discovered from a fresh install rather than hardcoded.
_G.MiniAurasDB = nil
local LATEST_VERSION = migrator:GetAndUpgradeDb().Version
assert(type(LATEST_VERSION) == "number" and LATEST_VERSION >= 55, "sane latest version")

local expectedModules = {
	"CrowdControl", "PetCrowdControl", "HealerCrowdControl", "Portrait", "Alerts",
	"Nameplates", "EnemyKickTracker", "AllyKickTracker", "Trinkets", "ImportantAuras",
	"FrameAuras", "PersonalAuras",
}

-- Modules the addon no longer ships. Their settings are not in dbDefaults any more, so the final
-- CleanTable must drop them outright rather than leaving orphaned tables behind.
local removedModules = {
	"FriendlyCooldownTrackerModule", "EnemyCooldownTrackerModule", "PrecogModule",
}

fw.describe("Migrator - fresh install", function()
	fw.before_each(function()
		_G.MiniAurasDB = nil
	end)

	fw.it("produces the full current-version schema", function()
		local db = migrator:GetAndUpgradeDb()
		assert(db.Version == LATEST_VERSION)
		for _, name in ipairs(expectedModules) do
			assert(type(db.Modules[name]) == "table", "missing module defaults: " .. name)
		end
		for _, name in ipairs(removedModules) do
			assert(db.Modules[name] == nil, "removed module still seeded: " .. name)
		end
		assert(type(db.Modules.CrowdControl.Default.Icons.Size) == "number", "representative nested default")
		assert(db.GlowType == "Slot Glow" and type(db.MillisecondsThreshold) == "number", "top-level defaults")
		assert(next(db.WhatsNew) == nil, "a first login has no release notes to catch up on")
	end)

	fw.it("is idempotent", function()
		local first = deepCopy(migrator:GetAndUpgradeDb())
		local second = migrator:GetAndUpgradeDb()
		local ok, why = deepEquals(first, second)
		assert(ok, "second run changed the db: " .. tostring(why))
	end)
end)

fw.describe("Migrator - the per-player caches", function()
	-- Every one of these is keyed by something the schema cannot list, so its default is an empty
	-- table and the login clean has to leave it whole.
	fw.it("keeps them through the clean the upgrade finishes with", function()
		_G.MiniAurasDB = {
			Version = LATEST_VERSION,
			SpecCache = { ["Player-1-ABC"] = { SpecId = 105 } },
			AutoSwitch = { arena = "PvP" },
			WhatsNew = { "5.19.0" },
			Profiles = { PvP = { GlowType = "Slot Glow" } },
			Pending = { SomeFutureMarker = true },
			FrameAuraCVars = { ["Player-1-ABC"] = { Buffs = "1" } },
		}

		local db = migrator:GetAndUpgradeDb()

		assert(db.FrameAuraCVars["Player-1-ABC"].Buffs == "1", "FrameAuraCVars")
		assert(db.SpecCache["Player-1-ABC"].SpecId == 105, "SpecCache")
		assert(db.AutoSwitch.arena == "PvP", "AutoSwitch")
		assert(db.WhatsNew[1] == "5.19.0", "WhatsNew")
		assert(db.Profiles.PvP.GlowType == "Slot Glow", "Profiles")
		assert(db.Pending.SomeFutureMarker == true, "Pending")
	end)
end)

fw.describe("Migrator - retired settings in stored profiles", function()
	-- CleanTable never recurses into Profiles, so a snapshot keeps whatever the addon had when it
	-- was saved. Switching to it writes the whole payload back over the live db, which is how a
	-- retired setting would otherwise round-trip forever.
	fw.it("prunes settings the addon no longer ships from every snapshot", function()
		_G.MiniAurasDB = {
			Version = LATEST_VERSION,
			Profiles = {
				Old = {
					GlowType = "Slot Glow",
					CCNativeOrder = true,
					Modules = {
						CrowdControl = { Default = { Grow = "LEFT" } },
						Alerts = {
							Icons = { Size = 60, ColorByClass = true },
							TTS = { VoicePack = "David", Volume = 100, SpeechRate = 3 },
						},
						FriendlyCooldownTrackerModule = { DisabledSpells = { [12345] = true } },
						EnemyCooldownTrackerModule = { DisplayMode = "Linear" },
					},
				},
				Empty = { Modules = {} },
				NoModules = {},
			},
		}

		local db = migrator:GetAndUpgradeDb()
		local old = db.Profiles.Old

		assert(old.Modules.CrowdControl.Default.Grow == "LEFT", "a shipped module's settings are untouched")
		assert(old.GlowType == "Slot Glow", "a shipped top-level payload key is untouched")
		assert(old.Modules.Alerts.Icons.Size == 60, "a shipped nested key is untouched")
		assert(old.Modules.Alerts.TTS.VoicePack == "David", "a shipped nested key is untouched")

		for _, name in ipairs(removedModules) do
			assert(old.Modules[name] == nil, "retired module survived in a snapshot: " .. name)
		end
		-- Retired keys nested inside a module that still ships, which a module-level sweep alone
		-- could never reach.
		assert(old.CCNativeOrder == nil, "retired top-level key survived")
		assert(old.Modules.Alerts.Icons.ColorByClass == nil, "retired icon key survived")
		assert(old.Modules.Alerts.TTS.Volume == nil, "retired TTS key survived")
		assert(old.Modules.Alerts.TTS.SpeechRate == nil, "retired TTS key survived")

		assert(db.Profiles.Empty ~= nil and db.Profiles.NoModules ~= nil, "odd-shaped profiles survive")
	end)

	fw.it("leaves user-authored tables whole", function()
		-- An empty table in the defaults means the user authors the contents, so every key in it is
		-- unknown to the schema and a blind prune would wipe the lot.
		_G.MiniAurasDB = {
			Version = LATEST_VERSION,
			Profiles = {
				Mine = {
					Modules = {
						PersonalAuras = { Groups = { { Id = "g1", Name = "Mine", SpellIds = { 123 } } } },
						ImportantAuras = { Spells = { Disabled = { [456] = true }, Custom = { [789] = true } } },
					},
				},
			},
		}

		local mine = migrator:GetAndUpgradeDb().Profiles.Mine.Modules

		assert(mine.PersonalAuras.Groups[1].Name == "Mine", "authored aura group kept")
		assert(mine.PersonalAuras.Groups[1].SpellIds[1] == 123, "authored group contents kept")
		assert(mine.ImportantAuras.Spells.Disabled[456] == true, "spell-id hash kept")
		assert(mine.ImportantAuras.Spells.Custom[789] == true, "spell-id hash kept")
	end)

	fw.it("keeps the TTS per-spell switches across a login", function()
		-- Both states matter: true is a spell switched off, false is one of the default-off
		-- spells switched on, and dropping either reverts the tab to its defaults every session.
		_G.MiniAurasDB = nil

		local db = migrator:GetAndUpgradeDb()
		db.Modules.Alerts.TTS.Important.MutedSpellIds[12472] = true
		db.Modules.Alerts.TTS.Defensive.MutedSpellIds[235313] = false

		local tts = migrator:GetAndUpgradeDb().Modules.Alerts.TTS

		assert(tts.Important.MutedSpellIds[12472] == true, "a muted spell stays muted")
		assert(tts.Defensive.MutedSpellIds[235313] == false, "and a default-off spell stays switched on")
	end)

	fw.it("keeps the tracked-spell deltas across a login", function()
		-- Each module stores its list as deltas against a curated set, keyed by spell id, so
		-- the schema has nothing to match them on.
		_G.MiniAurasDB = nil

		local db = migrator:GetAndUpgradeDb()
		db.Modules.ImportantAuras.Spells.Disabled[456] = true
		db.Modules.ImportantAuras.Spells.Custom[789] = true
		db.Modules.ImportantAuras.Spells.Enabled[101] = true
		db.Modules.FrameAuras.Spells.Disabled[222] = true
		db.Modules.FrameAuras.Spells.Custom[333] = true
		db.Modules.TargetFocusAuras.Spells.Disabled[444] = true
		db.Modules.TargetFocusAuras.Spells.Custom[555] = true

		local modules = migrator:GetAndUpgradeDb().Modules

		assert(modules.ImportantAuras.Spells.Disabled[456] == true, "a curated spell stays switched off")
		assert(modules.ImportantAuras.Spells.Custom[789] == true, "a hand-added spell survives")
		assert(modules.ImportantAuras.Spells.Enabled[101] == true, "a default-off spell stays switched on")
		assert(modules.FrameAuras.Spells.Disabled[222] == true, "the frame aura opt-outs survive")
		assert(modules.FrameAuras.Spells.Custom[333] == true, "and its hand-added spells")
		assert(modules.TargetFocusAuras.Spells.Disabled[444] == true, "the target and focus opt-outs survive")
		assert(modules.TargetFocusAuras.Spells.Custom[555] == true, "and their hand-added spells")
	end)

	fw.it("keeps the portrait's ticked buffs across a login", function()
		-- A spellId -> true hash against an empty schema, so the clean-up pass has nothing to
		-- match the keys on and would drop every one.
		_G.MiniAurasDB = nil

		local db = migrator:GetAndUpgradeDb()
		db.Modules.Portrait.CustomSpells[1966] = true
		db.Modules.Portrait.CustomSpells[79206] = true

		local spells = migrator:GetAndUpgradeDb().Modules.Portrait.CustomSpells

		assert(spells[1966] == true and spells[79206] == true, "the ticked buffs survive")
	end)

	fw.it("keeps the portrait's hand-added spells across a login", function()
		_G.MiniAurasDB = nil

		local db = migrator:GetAndUpgradeDb()
		db.Modules.Portrait.AddedSpells[424242] = true

		local spells = migrator:GetAndUpgradeDb().Modules.Portrait.AddedSpells

		assert(spells[424242] == true, "the added spell survives")
	end)
end)

fw.describe("Migrator - arbitrary input safety", function()
	local fixtures = {
		["empty table"] = {},
		["unknown garbage"] = { Foo = "bar", Nested = { Junk = true } },
		["mid-history version with junk"] = { Version = 3, Whatever = 1 },
	}

	for label, fixture in pairs(fixtures) do
		fw.it("recovers to a valid current db from " .. label, function()
			_G.MiniAurasDB = deepCopy(fixture)
			local db = migrator:GetAndUpgradeDb()
			assert(db.Version == LATEST_VERSION, label .. ": version healed")
			assert(type(db.Modules) == "table" and db.Modules.CrowdControl, label .. ": modules present")
			assert(db.Foo == nil and db.Whatever == nil, label .. ": unknown keys cleaned")
		end)
	end

	fw.it("a db from a NEWER version soft-resets but keeps recognized settings", function()
		_G.MiniAurasDB = { Version = LATEST_VERSION + 100, MillisecondsThreshold = 4, Garbage = "x" }
		local db = migrator:GetAndUpgradeDb()
		assert(db.Version == LATEST_VERSION, "version reset to current")
		assert(db.MillisecondsThreshold == 4, "recognized custom value preserved")
		assert(db.Garbage == nil, "unknown key cleaned")
	end)
end)

fw.describe("Migrator - upgrade chain completeness", function()
	fw.it("has an UpgradeToVersionN function for every version 1..latest", function()
		for n = 1, LATEST_VERSION do
			assert(type(migrator["UpgradeToVersion" .. n]) == "function", "missing UpgradeToVersion" .. n)
		end
	end)
end)

fw.describe("Migrator - the deferred v26 scale step", function()
	fw.it("carries its marker past the clean the upgrade finishes with", function()
		-- Pending is opaque to CleanTable, so the marker survives the clean the upgrade finishes
		-- with and login gets to read it.
		_G.MiniAurasDB = {
			Version = 25,
			WhatsNew = {},
			Modules = { CCModule = { Default = { Icons = { Size = 20 } } } },
		}

		local db = migrator:GetAndUpgradeDb()
		assert(db.Pending.ScaleMigration26 == true, "the marker reaches login")

		UIParent:SetScale(1.25)
		local applied = migrator:RunDeferredMigrations(db)
		UIParent:SetScale(1)

		assert(applied == true, "and login finds work to do")
		assert(db.Modules.CrowdControl.Default.Icons.Size == 25, "the saved size is scaled")
		assert(db.Pending.ScaleMigration26 == nil, "and the marker is spent")
	end)

	fw.it("invents no marker for a db that never passed through version 26", function()
		_G.MiniAurasDB = nil

		local db = migrator:GetAndUpgradeDb()

		assert(db.Pending.ScaleMigration26 == nil)
		assert(migrator:RunDeferredMigrations(db) == false)
	end)
end)

fw.describe("Migrator - full chain from a v1-era db", function()
	fw.it("walks an ancient realistic db through every version to a valid current db", function()
		-- A pre-versioning db as UpgradeToVersion1 expects (no Version key), with the fields
		-- that era actually had, some customized.
		_G.MiniAurasDB = {
			SimpleMode = { Enabled = true, Offset = { X = 7, Y = 3 } },
			AdvancedMode = { Enabled = false, Point = "TOPLEFT", RelativePoint = "TOPRIGHT", Offset = { X = 2, Y = 0 } },
			Icons = { Size = 64, Padding = { X = 2, Y = 0 } },
			Container = { Point = "TOPLEFT", RelativePoint = "TOPRIGHT", Offset = { X = 2, Y = 0 } },
			Anchor1 = "CompactPartyFrameMember1",
			Anchor2 = "MyCustomFrame2",
			Anchor3 = "CompactPartyFrameMember3",
			ArenaOnly = true,
		}

		local db = migrator:GetAndUpgradeDb()

		assert(db.Version == LATEST_VERSION, "reached the current version")
		for _, name in ipairs(expectedModules) do
			assert(type(db.Modules[name]) == "table", "missing module: " .. name)
		end
		for _, name in ipairs(removedModules) do
			assert(db.Modules[name] == nil, "removed module survived the chain: " .. name)
		end
		-- Every pre-module-refactor top-level structure must be consumed or cleaned.
		for _, legacyKey in ipairs({
			"SimpleMode", "AdvancedMode", "Container", "Icons",
			"Default", "Raid", "Arena", "BattleGrounds",
			"Alerts", "Healer", "Nameplates", "Portrait", "KickTimer", "Trinkets", "AllyIndicator",
		}) do
			assert(db[legacyKey] == nil, "legacy top-level key survived: " .. legacyKey)
		end
		-- The chain accumulates What's New entries and flags the notification.
		assert(type(db.WhatsNew) == "table" and #db.WhatsNew > 0, "WhatsNew accumulated")
		assert(db.NotifiedChanges == false, "user gets notified after an upgrade")
	end)
end)

fw.describe("Migrator - full chain from a v37-era db preserves settings", function()
	-- v37 is the profiles era: from here the db shape matches current dbDefaults closely
	-- enough that user customizations at current-schema paths must survive to the latest
	-- version (the v23 CleanTable-vs-current-defaults reset only affects older dbs).
	fw.it("carries customized values through every remaining migration", function()
		_G.MiniAurasDB = {
			Version = 37,
			WhatsNew = {},
			NotifiedChanges = true,
			GlowType = "Pixel Glow",
			IconSpacing = 5,
			Profiles = {
				Default = { Modules = { HealerCCModule = { Sound = { File = "夏一可.ogg" } } } },
			},
			ActiveProfile = "Default",
			AutoSwitch = {},
			Modules = {
				CCModule = {
					Enabled = { World = false, Arena = true, BattleGrounds = true, Dungeons = false, Raid = false },
					Default = {
						Grow = "LEFT",
						Offset = { X = 7, Y = 3 },
						Icons = { Size = 64, Glow = false, ReverseCooldown = true, ColorByDispelType = true },
					},
					Raid = { Grow = "CENTER", Offset = { X = 0, Y = 0 }, Icons = { Size = 45 } },
				},
				HealerCCModule = {
					Sound = { Enabled = true, Channel = "Master", File = "夏一可.ogg" },
					Icons = { Size = 48 },
				},
				AlertsModule = {
					Icons = { Size = 60, Glow = true, ReverseCooldown = true, ColorByClass = true, MaxIcons = 6 },
				},
				NameplatesModule = {
					ScaleWithNameplate = false,
					Enemy = {
						IgnorePets = true,
						CC = { Enabled = true, Grow = "RIGHT", Offset = { X = 2, Y = 0 }, Icons = { Size = 44, MaxIcons = 4 } },
						Important = { Enabled = false, Grow = "LEFT", Offset = { X = -2, Y = 0 }, Icons = { Size = 50 } },
						Combined = { Enabled = true, Grow = "RIGHT", Offset = { X = 2, Y = 0 }, Icons = { Size = 41 } },
					},
					Friendly = {
						IgnorePets = true,
						CC = { Enabled = false, Icons = { Size = 50 } },
						Important = { Enabled = false, Icons = { Size = 50 } },
						Combined = { Enabled = false, Icons = { Size = 50 } },
					},
				},
				KickTimerModule = {},
				EnemyCooldownTrackerModule = {
					DisplayMode = "Split",
					DisabledSpells = { [12345] = true },
				},
			},
		}

		local db = migrator:GetAndUpgradeDb()
		assert(db.Version == LATEST_VERSION)

		-- Untouched customizations survive the whole chain plus the final CleanTable.
		assert(db.GlowType == "Pixel Glow", "custom glow type kept")
		local cc = db.Modules.CrowdControl
		assert(cc.Default.Grow == "LEFT" and cc.Default.Offset.X == 7 and cc.Default.Icons.Size == 64, "CC customizations kept")
		assert(cc.Enabled.World == false and cc.Enabled.Arena == true and cc.Enabled.BattleGrounds == true, "CC enabled flags kept")
		assert(db.Modules.Alerts.Icons.Size == 60 and db.Modules.Alerts.Icons.MaxIcons == 6, "alerts icons kept")
		assert(db.Modules.Nameplates.ScaleWithNameplate == false, "nameplate scale opt-out kept")

		-- v40: legacy sound file renamed in the live db AND inside stored profiles.
		assert(db.Modules.HealerCrowdControl.Sound.File == "XiaYike.ogg", "sound renamed")
		assert(db.Profiles.Default.Modules.HealerCrowdControl.Sound.File == "XiaYike.ogg", "sound renamed inside profile")

		-- v38: existing installs get nameplate tooltips off (fresh installs default on).
		-- v49: CC -> Bar1 (ShowCrowdControl), Combined -> Bar2 (ShowDefensives), settings carried.
		local enemy = db.Modules.Nameplates.Enemy
		assert(enemy.CC == nil and enemy.Combined == nil, "old sections consumed")
		assert(enemy.Bar1.Icons.Size == 44 and enemy.Bar1.ShowCrowdControl == true and enemy.Bar1.ShowDefensives == false, "CC became Bar1")
		assert(enemy.Bar2.Icons.Size == 41 and enemy.Bar2.ShowCrowdControl == false and enemy.Bar2.ShowDefensives == true, "Combined became Bar2")
		assert(enemy.Bar1.ShowTooltips == false, "existing installs keep tooltips off")

		-- v52: ShowImportant lands on the enabled bar that shows defensives (enemy Bar2 here).
		assert(enemy.Bar2.ShowImportant == true, "important surfaced on the defensives bar")

		-- The cooldown trackers are gone, so their whole customized table is cleaned away rather
		-- than migrated. The v48 Split -> Linear step still runs against it. Nothing survives it.
		assert(db.Modules.EnemyCooldownTrackerModule == nil, "removed tracker settings cleaned away")

		-- v54/v55: per-module icon padding seeded from the old global IconSpacing.
		assert(db.Modules.Alerts.IconSpacing == 5, "alerts padding seeded")
		assert(enemy.Bar1.Icons.Spacing == 5 and enemy.Bar2.Icons.Spacing == 5, "nameplate bar padding seeded")
		assert(cc.Default.IconSpacing == 5 and cc.Raid.IconSpacing == 5, "CC padding seeded")
		assert(db.Modules.HealerCrowdControl.IconSpacing == 5, "healer padding seeded")
		assert(db.Modules.EnemyKickTracker.IconSpacing == 5, "kick timer padding seeded")
	end)
end)

fw.describe("Migrator - individual migrations", function()
	fw.it("v21 rewrites the removed Action Button Glow type", function()
		local vars = { Version = 20, GlowType = "Action Button Glow" }
		assert(migrator:UpgradeToVersion21(vars) == true)
		assert(vars.GlowType == "Proc Glow" and vars.Version == 21)
	end)

	fw.it("v21 leaves other glow types alone", function()
		local vars = { Version = 20, GlowType = "Pixel Glow" }
		assert(migrator:UpgradeToVersion21(vars) == true)
		assert(vars.GlowType == "Pixel Glow")
	end)

	fw.it("migrations refuse to run against the wrong source version", function()
		local vars = { Version = 5, GlowType = "Action Button Glow" }
		assert(migrator:UpgradeToVersion21(vars) == false, "wrong version must be rejected")
		assert(vars.GlowType == "Action Button Glow", "and must not mutate")
	end)

	fw.it("v5 renames Arena->Default and BattleGrounds->Raid", function()
		local vars = {
			Version = 4,
			Arena = { Enabled = true, SimpleMode = { Enabled = true, Offset = { X = 9, Y = 0 } }, AdvancedMode = {}, Icons = { Size = 61 } },
			BattleGrounds = { Enabled = false, SimpleMode = { Enabled = true, Offset = { X = 2, Y = 0 } }, AdvancedMode = {}, Icons = { Size = 33 } },
		}
		assert(migrator:UpgradeToVersion5(vars) == true)
		assert(vars.Default.Icons.Size == 61 and vars.Arena == nil, "Arena became Default")
		assert(vars.Raid.Icons.Size == 33 and vars.BattleGrounds == nil, "BattleGrounds became Raid")
	end)

	fw.it("v6 clears default anchors but keeps custom ones", function()
		local vars = { Version = 5, Anchor1 = "CompactPartyFrameMember1", Anchor2 = "MyFrame", Anchor3 = "CompactPartyFrameMember3" }
		assert(migrator:UpgradeToVersion6(vars) == true)
		assert(vars.Anchor1 == "" and vars.Anchor3 == "", "defaults cleared")
		assert(vars.Anchor2 == "MyFrame", "custom anchor kept")
	end)

	fw.it("v11 splits Nameplates.Enabled into Friendly/Enemy flags", function()
		local vars = { Version = 10, Nameplates = { Enabled = false } }
		assert(migrator:UpgradeToVersion11(vars) == true)
		assert(vars.Nameplates.FriendlyEnabled == false and vars.Nameplates.EnemyEnabled == false)
	end)

	fw.it("v18 moves per-section configs into Modules (name-matching modules keep values)", function()
		local vars = {
			Version = 17,
			Default = { Enabled = true, SimpleMode = { Grow = "LEFT", Offset = { X = 7, Y = 3 } }, Icons = { Size = 64 } },
			Raid = { Enabled = false, SimpleMode = { Grow = "CENTER", Offset = { X = 0, Y = 0 } }, Icons = { Size = 45 } },
			Alerts = { Enabled = true, Icons = { Size = 60, Glow = false, ReverseCooldown = true } },
			KickTimer = { AllEnabled = false, CasterEnabled = true, HealerEnabled = false, Icons = { Size = 51 } },
		}
		assert(migrator:UpgradeToVersion18(vars) == true)
		assert(vars.Default == nil and vars.Raid == nil and vars.Alerts == nil and vars.KickTimer == nil, "old sections consumed")
		-- Modules whose names match the v18 template carry their values across.
		assert(vars.Modules.AlertsModule.Icons.Size == 60 and vars.Modules.AlertsModule.Icons.Glow == false, "alerts values carried")
		assert(vars.Modules.AlertsModule.Enabled.Always == true, "alerts enabled mapped")
		assert(vars.Modules.KickTimerModule.Enabled.Caster == true and vars.Modules.KickTimerModule.Enabled.Healer == false, "kick timer enabled mapped")
		-- Historical quirk, asserted as-is: the v18 template names CC/Healer modules "CcModule"/
		-- "HealerCcModule", so the freshly built "CCModule" is stripped by CleanTable and CC
		-- customizations reset at this step (v19 renames the template-cased tables).
		assert(vars.Modules.CCModule == nil, "CCModule reset by the v18 template casing (historical behavior)")
	end)

	fw.it("v22 adds the healer warning-text flag", function()
		local vars = { Version = 21, Modules = { HealerCCModule = {} } }
		assert(migrator:UpgradeToVersion22(vars) == true)
		assert(vars.Modules.HealerCCModule.ShowWarningText == true)
	end)

	fw.it("v23 seeds the alerts Sound/TTS blocks", function()
		local vars = { Version = 22, WhatsNew = {}, Modules = { AlertsModule = {} } }
		assert(migrator:UpgradeToVersion23(vars) == true)
		assert(vars.Modules.AlertsModule.Sound.Important.File == "AirHorn.ogg")
		assert(vars.Modules.AlertsModule.TTS.Defensive.Enabled == false)
	end)

	fw.it("v23 cleans against its own defaults rather than today's", function()
		-- The step ends with a CleanTable, and against the live defaults every rename since would
		-- reach back and strip what this db still carries under the old name.
		local vars = {
			Version = 22,
			WhatsNew = {},
			Modules = {
				AlertsModule = { Icons = { Size = 60 } },
				KickTimerModule = { Icons = { Size = 44 } },
				FriendlyIndicatorModule = { Icons = { Size = 30 } },
			},
		}

		assert(migrator:UpgradeToVersion23(vars) == true)
		assert(vars.Modules.AlertsModule.Icons.Size == 60, "a key the suffix rename moved is kept")
		assert(vars.Modules.KickTimerModule.Icons.Size == 44, "so is one a later step renames")
		assert(vars.Modules.FriendlyIndicatorModule.Icons.Size == 30)
	end)

	fw.it("v25 renames Enabled.Raids->BattleGrounds and Dungeons->PvE", function()
		local vars = { Version = 24, Modules = { CCModule = { Enabled = { Always = true, Raids = false, Dungeons = true } } } }
		assert(migrator:UpgradeToVersion25(vars) == true)
		local enabled = vars.Modules.CCModule.Enabled
		assert(enabled.BattleGrounds == false and enabled.Raids == nil, "Raids renamed")
		assert(enabled.PvE == true and enabled.Dungeons == nil, "Dungeons renamed")
	end)

	fw.it("v27 expands Enabled.Always=true into every context", function()
		local vars = { Version = 26, Modules = { CCModule = { Enabled = { Always = true, Arena = false, BattleGrounds = false, PvE = false } } } }
		assert(migrator:UpgradeToVersion27(vars) == true)
		local enabled = vars.Modules.CCModule.Enabled
		assert(enabled.Always == nil and enabled.World and enabled.Arena and enabled.BattleGrounds and enabled.PvE, "Always overrode all contexts")
	end)

	fw.it("v27 maps Enabled.Always=false to World=false without touching others", function()
		local vars = { Version = 26, Modules = { CCModule = { Enabled = { Always = false, Arena = true } } } }
		assert(migrator:UpgradeToVersion27(vars) == true)
		local enabled = vars.Modules.CCModule.Enabled
		assert(enabled.Always == nil and enabled.World == false and enabled.Arena == true)
	end)

	fw.it("v30 splits the flat FriendlyIndicator options into Default/Raid instances", function()
		local vars = {
			Version = 29,
			Modules = {
				FriendlyIndicatorModule = {
					ExcludePlayer = true,
					ShowDefensives = true,
					ShowImportant = false,
					ShowCC = false,
					Offset = { X = 4, Y = 1 },
					Grow = "LEFT",
					Icons = { Size = 38 },
				},
			},
		}
		assert(migrator:UpgradeToVersion30(vars) == true)
		local fi = vars.Modules.FriendlyIndicatorModule
		assert(fi.Default.ExcludePlayer == true and fi.Default.Grow == "LEFT" and fi.Default.Icons.Size == 38, "values moved to Default")
		assert(fi.Raid.Icons.Size == 38 and fi.Raid.ShowCC == true, "Raid copy with CC forced on")
		assert(fi.Icons == nil and fi.Grow == nil and fi.ExcludePlayer == nil, "flat keys consumed")
	end)

	fw.it("v32 renames IncludeBigDefensives to IncludeDefensives", function()
		local vars = { Version = 31, Modules = { AlertsModule = { IncludeBigDefensives = false } } }
		assert(migrator:UpgradeToVersion32(vars) == true)
		local alerts = vars.Modules.AlertsModule
		assert(alerts.IncludeDefensives == false and alerts.IncludeBigDefensives == nil)
	end)

	fw.it("v33 disables indicator raid CC when the CC module already covers battlegrounds", function()
		local vars = {
			Version = 32,
			Modules = {
				CCModule = { Enabled = { BattleGrounds = true } },
				FriendlyIndicatorModule = { Raid = { ShowCC = true } },
			},
		}
		assert(migrator:UpgradeToVersion33(vars) == true)
		assert(vars.Modules.FriendlyIndicatorModule.Raid.ShowCC == false)
	end)

	fw.it("v35 splits Enabled.PvE into Dungeons + Raid", function()
		local vars = { Version = 34, Modules = { AlertsModule = { Enabled = { PvE = true } } } }
		assert(migrator:UpgradeToVersion35(vars) == true)
		local enabled = vars.Modules.AlertsModule.Enabled
		assert(enabled.Dungeons == true and enabled.Raid == true and enabled.PvE == nil)
	end)

	fw.it("v37 snapshots current settings into the Default profile", function()
		local vars = { Version = 36, GlowType = "Pixel Glow", Modules = { CCModule = { Default = { Grow = "LEFT" } } } }
		assert(migrator:UpgradeToVersion37(vars) == true)
		assert(vars.ActiveProfile == "Default")
		assert(vars.Profiles.Default.GlowType == "Pixel Glow", "payload snapshotted")
		assert(vars.Profiles.Default.Modules.CCModule.Default.Grow == "LEFT", "module settings snapshotted")
		assert(vars.Profiles.Default.Modules ~= vars.Modules, "snapshot is a copy, not a reference")
	end)

	fw.it("v49 maps nameplate CC/Combined sections onto Bar1/Bar2", function()
		local vars = {
			Version = 48,
			Modules = {
				NameplatesModule = {
					Enemy = {
						CC = { Enabled = true, Icons = { Size = 44 } },
						Combined = { Enabled = false, Icons = { Size = 41 } },
					},
					Friendly = {},
				},
			},
		}
		assert(migrator:UpgradeToVersion49(vars) == true)
		local enemy = vars.Modules.NameplatesModule.Enemy
		assert(enemy.Bar1.Icons.Size == 44 and enemy.Bar1.ShowCC == true and enemy.Bar1.ShowDefensives == false)
		assert(enemy.Bar2.Icons.Size == 41 and enemy.Bar2.ShowCC == false and enemy.Bar2.ShowDefensives == true)
		assert(enemy.CC == nil and enemy.Combined == nil)
	end)

	fw.it("v52 surfaces ShowImportant on the enabled bar that shows defensives", function()
		local vars = {
			Version = 51,
			Modules = {
				NameplatesModule = {
					Enemy = {
						Bar1 = { Enabled = true, ShowDefensives = false },
						Bar2 = { Enabled = true, ShowDefensives = true },
					},
					Friendly = {},
				},
			},
		}
		assert(migrator:UpgradeToVersion52(vars) == true)
		local enemy = vars.Modules.NameplatesModule.Enemy
		assert(enemy.Bar2.ShowImportant == true, "defensives bar preferred")
		assert(enemy.Bar1.ShowImportant == nil, "other bars untouched")
	end)

	fw.it("v52 falls back to the first enabled bar when none show defensives", function()
		local vars = {
			Version = 51,
			Modules = {
				NameplatesModule = {
					Enemy = { Bar1 = { Enabled = false }, Bar2 = { Enabled = false } },
					Friendly = { Bar1 = { Enabled = true, ShowDefensives = false } },
				},
			},
		}
		assert(migrator:UpgradeToVersion52(vars) == true)
		assert(vars.Modules.NameplatesModule.Friendly.Bar1.ShowImportant == true)
	end)

	fw.it("v54/v55 seed per-module icon padding from the old global IconSpacing", function()
		local vars = {
			Version = 53,
			IconSpacing = 9,
			Modules = {
				AlertsModule = {},
				NameplatesModule = { Enemy = { Bar1 = { Icons = {} } } },
				CCModule = { Default = {}, Raid = {} },
				HealerCCModule = {},
				KickTimerModule = {},
			},
		}
		assert(migrator:UpgradeToVersion54(vars) == true)
		assert(vars.Modules.AlertsModule.IconSpacing == 9)
		assert(vars.Modules.NameplatesModule.Enemy.Bar1.Icons.Spacing == 9)
		assert(migrator:UpgradeToVersion55(vars) == true)
		assert(vars.Modules.CCModule.Default.IconSpacing == 9 and vars.Modules.CCModule.Raid.IconSpacing == 9)
		assert(vars.Modules.HealerCCModule.IconSpacing == 9 and vars.Modules.KickTimerModule.IconSpacing == 9)
	end)

	fw.it("v56 seeds FriendlyIndicator ShowImportant from ShowDefensives", function()
		local vars = {
			Version = 55,
			Modules = {
				FriendlyIndicatorModule = {
					Default = { ShowDefensives = false },
					Raid = { ShowDefensives = true },
				},
			},
		}
		assert(migrator:UpgradeToVersion56(vars) == true)
		assert(vars.Modules.FriendlyIndicatorModule.Default.ShowImportant == false, "off follows off")
		assert(vars.Modules.FriendlyIndicatorModule.Raid.ShowImportant == true, "on follows on")
	end)

	fw.it("v57 turns off FriendlyIndicator kicks where the CC module already shows them", function()
		local vars = {
			Version = 56,
			Modules = {
				CCModule = { Enabled = { World = false, Arena = true } },
				FriendlyIndicatorModule = {
					Enabled = { World = true, Arena = true },
					Default = { ShowKicks = true },
					Raid = { ShowKicks = true },
				},
			},
			Profiles = {
				Other = {
					Modules = {
						CCModule = { Enabled = { Arena = false } },
						FriendlyIndicatorModule = {
							Enabled = { Arena = true },
							Default = { ShowKicks = true },
						},
					},
				},
			},
		}
		assert(migrator:UpgradeToVersion57(vars) == true)
		local fi = vars.Modules.FriendlyIndicatorModule
		assert(fi.Default.ShowKicks == false and fi.Raid.ShowKicks == false, "overlap in arena disables both profiles")
		assert(vars.Profiles.Other.Modules.FriendlyIndicatorModule.Default.ShowKicks == true, "no overlap, kicks kept")
	end)

	fw.it("v58 moves the precog settings onto the renamed module key", function()
		local kept = { Enabled = { Always = false }, Icons = { Size = 44 } }
		local vars = {
			Version = 57,
			Modules = { PrecogGuesserModule = kept },
			Profiles = {
				Other = { Modules = { PrecogGuesserModule = { Icons = { Size = 20 } } } },
				Untouched = { Modules = {} },
			},
		}

		assert(migrator:UpgradeToVersion58(vars) == true)
		assert(vars.Modules.PrecogModule == kept, "the saved table moves across intact")
		assert(vars.Modules.PrecogGuesserModule == nil, "and the old key is gone")
		assert(vars.Profiles.Other.Modules.PrecogModule.Icons.Size == 20, "profiles move too")
		assert(vars.Profiles.Untouched.Modules.PrecogModule == nil, "a profile without one is left alone")
	end)

	fw.it("v58 keeps an already-renamed key when both are present", function()
		local current = { Icons = { Size = 60 } }
		local vars = {
			Version = 57,
			Modules = { PrecogModule = current, PrecogGuesserModule = { Icons = { Size = 20 } } },
		}

		assert(migrator:UpgradeToVersion58(vars) == true)
		assert(vars.Modules.PrecogModule == current, "the newer key wins")
		assert(vars.Modules.PrecogGuesserModule == nil, "the stale one is cleared either way")
	end)

	fw.it("v59 moves the kick timer settings onto the renamed module key", function()
		local kept = { Enabled = { Caster = true }, Icons = { Size = 44 } }
		local vars = {
			Version = 58,
			Modules = { KickTimerModule = kept },
			Profiles = { Other = { Modules = { KickTimerModule = { Icons = { Size = 20 } } } } },
		}

		assert(migrator:UpgradeToVersion59(vars) == true)
		assert(vars.Modules.EnemyKickTrackerModule == kept, "the saved table moves across intact")
		assert(vars.Modules.KickTimerModule == nil, "and the old key is gone")
		assert(vars.Profiles.Other.Modules.EnemyKickTrackerModule.Icons.Size == 20, "profiles move too")
	end)

	fw.it("v60 moves the friendly indicator settings onto the auras module key", function()
		local kept = { Spells = { Custom = { [123456] = true } }, Default = { ShowKicks = true } }
		local vars = {
			Version = 59,
			Modules = { FriendlyIndicatorModule = kept },
			Profiles = { Other = { Modules = { FriendlyIndicatorModule = { Default = { ShowCC = true } } } } },
		}

		assert(migrator:UpgradeToVersion60(vars) == true)
		assert(vars.Modules.AurasModule == kept, "the saved table moves across intact")
		assert(vars.Modules.AurasModule.Spells.Custom[123456], "hand-added spells survive the move")
		assert(vars.Modules.FriendlyIndicatorModule == nil, "and the old key is gone")
		assert(vars.Profiles.Other.Modules.AurasModule.Default.ShowCC == true, "profiles move too")
	end)

	fw.it("v61 moves the auras settings onto the raid frame auras module key", function()
		local kept = { Spells = { Custom = { [123456] = true } }, Default = { ShowKicks = true } }
		local vars = {
			Version = 60,
			Modules = { AurasModule = kept },
			Profiles = { Other = { Modules = { AurasModule = { Default = { ShowCC = true } } } } },
		}

		assert(migrator:UpgradeToVersion61(vars) == true)
		-- The name version 61 wrote, which version 72 later renames again.
		assert(vars.Modules.RaidFrameAurasModule == kept, "the saved table moves across intact")
		assert(vars.Modules.RaidFrameAurasModule.Spells.Custom[123456], "hand-added spells survive the move")
		assert(vars.Modules.AurasModule == nil, "and the old key is gone")
		assert(vars.Profiles.Other.Modules.RaidFrameAurasModule.Default.ShowCC == true, "profiles move too")
	end)

	fw.it("v72 renames the raid frame auras module key to important auras", function()
		local kept = { Spells = { Custom = { [123456] = true } }, Default = { ShowCC = true } }
		local vars = {
			Version = 71,
			Modules = { RaidFrameAurasModule = kept },
			Profiles = { Other = { Modules = { RaidFrameAurasModule = { Default = { ShowKicks = true } } } } },
		}

		assert(migrator:UpgradeToVersion72(vars) == true)
		assert(vars.Modules.ImportantAurasModule == kept, "the saved table moves across intact")
		assert(vars.Modules.RaidFrameAurasModule == nil, "and the old key is gone")
		assert(vars.Profiles.Other.Modules.ImportantAurasModule.Default.ShowKicks == true, "profiles move too")
		assert(vars.Profiles.Other.Modules.RaidFrameAurasModule == nil, "and their old key goes too")
	end)

	fw.it("v72 keeps the settings already under the new key", function()
		local wanted = { Default = { ShowCC = true } }
		local vars = {
			Version = 71,
			Modules = { RaidFrameAurasModule = { Default = { ShowCC = false } }, ImportantAurasModule = wanted },
		}

		assert(migrator:UpgradeToVersion72(vars) == true)
		assert(vars.Modules.ImportantAurasModule == wanted, "the newer table wins")
		assert(vars.Modules.RaidFrameAurasModule == nil, "and the stale one is dropped")
	end)

	fw.it("v73 renames the custom aura module key to personal auras", function()
		local kept = { Groups = { { Id = "g1", Name = "Mine", Spells = { 123456 } } } }
		local vars = {
			Version = 72,
			Modules = { CustomAurasModule = kept },
			Profiles = { Other = { Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "Theirs" } } } } } },
		}

		assert(migrator:UpgradeToVersion73(vars) == true)
		assert(vars.Modules.PersonalAurasModule == kept, "the saved table moves across intact")
		assert(vars.Modules.CustomAurasModule == nil, "and the old key is gone")
		assert(vars.Profiles.Other.Modules.PersonalAurasModule.Groups[1].Name == "Theirs", "profiles move too")
		assert(vars.Profiles.Other.Modules.CustomAurasModule == nil, "and their old key goes too")
	end)

	fw.it("v73 keeps the settings already under the new key", function()
		local wanted = { Groups = { { Id = "g1", Name = "Mine" } } }
		local vars = {
			Version = 72,
			Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "Stale" } } }, PersonalAurasModule = wanted },
		}

		assert(migrator:UpgradeToVersion73(vars) == true)
		assert(vars.Modules.PersonalAurasModule == wanted, "the newer table wins")
		assert(vars.Modules.CustomAurasModule == nil, "and the stale one is dropped")
	end)

	fw.it("v74 drops the Module suffix from every module key, profiles included", function()
		local kept = { Default = { Grow = "LEFT" } }
		local vars = {
			Version = 73,
			Modules = {
				CCModule = kept,
				PetCCModule = { Icons = { Size = 30 } },
				HealerCCModule = { Icons = { Size = 48 } },
				PortraitModule = { CustomSpells = { [1966] = true } },
				AlertsModule = { Icons = { Size = 60 } },
				NameplatesModule = { ScaleWithNameplate = false },
				EnemyKickTrackerModule = { IconSpacing = 5 },
				AllyKickTrackerModule = { Grow = "RIGHT" },
				TrinketsModule = { Icons = { Size = 22 } },
				ImportantAurasModule = { Spells = { Custom = { [789] = true } } },
				FrameAurasModule = { Buffs = { Enabled = true } },
				PersonalAurasModule = { Groups = { { Id = "g1", Name = "Mine" } } },
			},
			Profiles = { Other = { Modules = { AlertsModule = { Icons = { Size = 41 } } } } },
		}

		assert(migrator:UpgradeToVersion74(vars) == true)

		local modules = vars.Modules
		assert(modules.CrowdControl == kept, "the saved table moves across intact")
		assert(modules.PetCrowdControl.Icons.Size == 30)
		assert(modules.HealerCrowdControl.Icons.Size == 48)
		assert(modules.Portrait.CustomSpells[1966] == true)
		assert(modules.Alerts.Icons.Size == 60)
		assert(modules.Nameplates.ScaleWithNameplate == false)
		assert(modules.EnemyKickTracker.IconSpacing == 5)
		assert(modules.AllyKickTracker.Grow == "RIGHT")
		assert(modules.Trinkets.Icons.Size == 22)
		assert(modules.ImportantAuras.Spells.Custom[789] == true)
		assert(modules.FrameAuras.Buffs.Enabled == true)
		assert(modules.PersonalAuras.Groups[1].Name == "Mine")

		for key in pairs(modules) do
			assert(not key:find("Module$"), "a suffixed key survived: " .. key)
		end

		assert(vars.Profiles.Other.Modules.Alerts.Icons.Size == 41, "profiles move too")
		assert(vars.Profiles.Other.Modules.AlertsModule == nil, "and their old key goes too")
	end)

	fw.it("v74 spells CC out in full wherever it was abbreviated", function()
		local vars = {
			Version = 73,
			Modules = {
				NameplatesModule = {
					CCColor = { R = 0.64, G = 0.21, B = 0.93, A = 1 },
					Enemy = { Bar1 = { ShowCC = true }, Bar2 = { ShowCC = false } },
					Friendly = { Bar1 = { ShowCC = false }, Bar2 = { ShowCC = true } },
				},
				ImportantAurasModule = { Default = { ShowCC = true }, Raid = { ShowCC = false } },
				FrameAurasModule = { Debuffs = { ShowCC = true } },
			},
		}

		assert(migrator:UpgradeToVersion74(vars) == true)

		local nameplates = vars.Modules.Nameplates
		assert(nameplates.CrowdControlColor.R == 0.64 and nameplates.CCColor == nil, "the tint is renamed")
		assert(nameplates.Enemy.Bar1.ShowCrowdControl == true and nameplates.Enemy.Bar1.ShowCC == nil)
		assert(nameplates.Enemy.Bar2.ShowCrowdControl == false)
		assert(nameplates.Friendly.Bar1.ShowCrowdControl == false)
		assert(nameplates.Friendly.Bar2.ShowCrowdControl == true)
		assert(vars.Modules.ImportantAuras.Default.ShowCrowdControl == true)
		assert(vars.Modules.ImportantAuras.Raid.ShowCrowdControl == false)
		assert(vars.Modules.FrameAuras.Debuffs.ShowCrowdControl == true)
	end)

	fw.it("v74 keeps the settings already under the new key", function()
		local wanted = { Default = { Grow = "LEFT" } }
		local vars = {
			Version = 73,
			Modules = {
				CCModule = { Default = { Grow = "RIGHT" } },
				CrowdControl = wanted,
				FrameAurasModule = { Debuffs = { ShowCC = true, ShowCrowdControl = false } },
			},
		}

		assert(migrator:UpgradeToVersion74(vars) == true)
		assert(vars.Modules.CrowdControl == wanted, "the newer table wins")
		assert(vars.Modules.CCModule == nil, "and the stale one is dropped")
		assert(vars.Modules.FrameAuras.Debuffs.ShowCrowdControl == false, "the same holds a level down")
		assert(vars.Modules.FrameAuras.Debuffs.ShowCC == nil)
	end)

	fw.it("v74 leaves a db carrying none of the old keys alone", function()
		local vars = { Version = 73, Modules = { CrowdControl = { Default = { Grow = "LEFT" } } } }

		assert(migrator:UpgradeToVersion74(vars) == true)
		assert(vars.Modules.CrowdControl.Default.Grow == "LEFT")
		assert(vars.Version == 74)
	end)

	fw.it("v62 pre-seeds the starter custom aura groups from the precog settings", function()
		local vars = {
			Version = 61,
			Modules = {
				PrecogModule = {
					Enabled = { Always = true },
					Sound = { Enabled = true, Channel = "SFX", File = "ElectricalSpark" },
					Point = "TOP",
					RelativeTo = "UIParent",
					RelativePoint = "TOP",
					Offset = { X = 12, Y = -80 },
					Icons = { Size = 44, Glow = false, Border = true, ReverseCooldown = false, Color = { R = 0.2, G = 0.4, B = 0.6, A = 1 } },
				},
			},
		}

		assert(migrator:UpgradeToVersion62(vars) == true)
		local customAuras = vars.Modules.CustomAurasModule
		assert(customAuras.SeededDefaults == true and customAuras.NextId == 4, "seeding stood down")

		local precogGroup, shroud, pi = customAuras.Groups[1], customAuras.Groups[2], customAuras.Groups[3]
		assert(precogGroup.Spells[1] == 377362 and shroud.Spells[1] == 378464 and pi.Spells[1] == 10060)
		-- Position and icon settings land on both precog-era groups.
		for _, group in ipairs({ precogGroup, shroud }) do
			assert(group.Position.Point == "TOP" and group.Position.X == 12 and group.Position.Y == -80, "position carried")
			assert(group.Icons.Size == 44 and group.Icons.Glow == false and group.Icons.Border == true, "icon settings carried")
			assert(group.Icons.ReverseCooldown == false and group.Icons.Color.B == 0.6, "cooldown and color carried")
			assert(group.Enabled == true, "enabled carried")
		end
		-- The module only ever sounded for precog.
		assert(precogGroup.Sound.Applied == "ElectricalSpark" and precogGroup.Sound.Channel == "SFX", "sound carried")
		assert(shroud.Sound == nil, "shroud stays silent")
		-- PI has no precog history, so it keeps the designed spot.
		assert(pi.Position.X == 0 and pi.Position.Y == 300 and pi.Sound.Applied == "BubblePop")
	end)

	fw.it("v62 seeds disabled groups from a disabled precog and skips already-seeded profiles", function()
		local vars = {
			Version = 61,
			Modules = {
				PrecogModule = { Enabled = { Always = false }, Sound = { Enabled = false } },
			},
			Profiles = {
				Seeded = { Modules = { CustomAurasModule = { SeededDefaults = true, NextId = 7, Groups = {} } } },
				Fresh = { Modules = {} },
			},
		}

		assert(migrator:UpgradeToVersion62(vars) == true)
		local groups = vars.Modules.CustomAurasModule.Groups
		assert(groups[1].Enabled == false and groups[2].Enabled == false, "precog off carries as disabled groups")
		assert(groups[3].Enabled == nil, "PI is untouched by the precog switch")
		assert(groups[1].Sound == nil, "disabled sound does not carry")
		-- The precog colour was left at its default white, so the designed tints land instead.
		assert(groups[1].Icons.Color.G == 1 and groups[3].Icons.Color.G == 0.82, "white precog, gold PI")
		assert(groups[2].Icons.Color.R == 0.64 and groups[2].Icons.Color.B == 0.93, "purple shroud")

		local seeded = vars.Profiles.Seeded.Modules.CustomAurasModule
		assert(seeded.NextId == 7 and seeded.Groups[1] == nil, "seeded profile left alone")
		-- A profile that predates the precog module still seeds, at the precog defaults.
		local fresh = vars.Profiles.Fresh.Modules.CustomAurasModule
		assert(fresh.SeededDefaults == true and fresh.Groups[1].Position.Y == 70, "ancient profile gets precog defaults")
	end)

	fw.it("v63 seeds the split defensives anchor from the main alerts anchor", function()
		local vars = {
			Version = 62,
			Modules = {
				AlertsModule = {
					Point = "LEFT",
					RelativePoint = "BOTTOMLEFT",
					RelativeTo = "UIParent",
					Offset = { X = 33, Y = -77 },
				},
			},
			Profiles = {
				Seeded = { Modules = { AlertsModule = { Defensives = { Offset = { X = 1, Y = 2 } } } } },
				Fresh = { Modules = { AlertsModule = { Offset = { X = 5, Y = -9 } } } },
			},
		}

		assert(migrator:UpgradeToVersion63(vars) == true)
		local defensives = vars.Modules.AlertsModule.Defensives
		assert(defensives.Point == "LEFT" and defensives.RelativePoint == "BOTTOMLEFT", "anchor point carried")
		assert(defensives.Offset.X == 33 and defensives.Offset.Y == -77,
			"an already-positioned split layout does not move")
		assert(vars.Profiles.Seeded.Modules.AlertsModule.Defensives.Offset.X == 1, "an existing anchor is kept")
		assert(vars.Profiles.Fresh.Modules.AlertsModule.Defensives.Offset.X == 5, "profiles seed too")
		assert(vars.Version == 63)
	end)

	fw.it("v65 turns on the enemy debuff announcement for anyone already hearing importants", function()
		local vars = {
			Version = 64,
			Modules = { AlertsModule = { TTS = { Important = { Enabled = true } } } },
			Profiles = {
				Quiet = { Modules = { AlertsModule = { TTS = { Important = { Enabled = false } } } } },
				Loud = { Modules = { AlertsModule = { TTS = { Important = { Enabled = true } } } } },
			},
		}

		assert(migrator:UpgradeToVersion65(vars) == true)
		assert(vars.Modules.AlertsModule.TTS.EnemyDebuff.Enabled == true, "the new half follows the old")
		assert(vars.Profiles.Loud.Modules.AlertsModule.TTS.EnemyDebuff.Enabled == true, "profiles too")
		assert(vars.Profiles.Quiet.Modules.AlertsModule.TTS.EnemyDebuff == nil,
			"a profile that wanted no announcements is left silent")
		assert(vars.Version == 65)
	end)

	fw.it("v66 turns the countdown colouring off everywhere, profiles included", function()
		local vars = {
			Version = 65,
			ColorCountdownByTime = true,
			Profiles = {
				On = { ColorCountdownByTime = true },
				Off = { ColorCountdownByTime = false },
			},
		}

		assert(migrator:UpgradeToVersion66(vars) == true)
		assert(vars.ColorCountdownByTime == false, "off for the live settings")
		assert(vars.Profiles.On.ColorCountdownByTime == false, "and for a profile that had it on")
		assert(vars.Profiles.Off.ColorCountdownByTime == false, "one that was already off stays off")
		assert(vars.Version == 66)
	end)

	fw.it("v67 shortens the starter precog group's name, leaving renamed ones alone", function()
		local vars = {
			Version = 66,
			Modules = {
				CustomAurasModule = {
					Groups = {
						{ Id = "g1", Name = "Precognition", Spells = { 377362 } },
						{ Id = "g2", Name = "Shroud", Spells = { 378464 } },
					},
				},
			},
			Profiles = {
				Starter = { Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "Precognition" } } } } },
				Renamed = { Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "My Precog" } } } } },
			},
		}

		assert(migrator:UpgradeToVersion67(vars) == true)
		assert(vars.Modules.CustomAurasModule.Groups[1].Name == "Precog", "the default name is shortened")
		assert(vars.Modules.CustomAurasModule.Groups[2].Name == "Shroud", "the other starters are untouched")
		assert(vars.Profiles.Starter.Modules.CustomAurasModule.Groups[1].Name == "Precog", "profiles too")
		assert(vars.Profiles.Renamed.Modules.CustomAurasModule.Groups[1].Name == "My Precog",
			"a name the user typed is left alone")
		assert(vars.Version == 67)
	end)

	fw.it("v68 re-pins the ally kick list to the edge it grows away from", function()
		local vars = {
			Version = 67,
			Modules = {
				AllyKickTrackerModule = {
					Point = "CENTER",
					RelativePoint = "CENTER",
					Offset = { X = -620, Y = 160 },
					Grow = "DOWN",
					Bars = { Width = 260, Height = 40 },
				},
			},
			Profiles = {
				Up = {
					Modules = {
						AllyKickTrackerModule = {
							Point = "BOTTOMLEFT",
							Offset = { X = 10, Y = 20 },
							Grow = "UP",
							Bars = { Width = 200, Height = 30 },
						},
					},
				},
				Pinned = {
					Modules = {
						AllyKickTrackerModule = {
							Point = "TOP",
							Offset = { X = 1, Y = 2 },
							Grow = "DOWN",
						},
					},
				},
			},
		}

		assert(migrator:UpgradeToVersion68(vars) == true)

		local tracker = vars.Modules.AllyKickTrackerModule
		assert(tracker.Point == "TOP", "a DOWN list pins by the top")
		assert(tracker.Offset.X == -620 and tracker.Offset.Y == 180,
			"the centre moves up to the one-row top edge, got " .. tracker.Offset.Y)

		local up = vars.Profiles.Up.Modules.AllyKickTrackerModule
		assert(up.Point == "BOTTOM", "an UP list pins by the bottom")
		assert(up.Offset.X == 110 and up.Offset.Y == 20,
			"a corner offset moves to mid-width and the bottom edge stays")

		local pinned = vars.Profiles.Pinned.Modules.AllyKickTrackerModule
		assert(pinned.Offset.X == 1 and pinned.Offset.Y == 2, "an already-pinned anchor is left alone")
		assert(vars.Version == 68)
	end)

	fw.it("v69 folds the nameplate colour booleans into one mode, profiles included", function()
		local function Bar(icons)
			return { Icons = icons }
		end

		local vars = {
			Version = 68,
			Modules = {
				NameplatesModule = {
					Enemy = {
						Bar1 = Bar({ ColorByCategory = true }),
						Bar2 = Bar({ ColorByCategory = false }),
					},
					Friendly = {
						Bar1 = Bar({ ColorByCategory = true, UseDispelColors = false }),
						Bar2 = Bar({}),
					},
				},
			},
			Profiles = {
				Plain = {
					Modules = {
						NameplatesModule = {
							Enemy = { Bar1 = Bar({ ColorByCategory = false }) },
						},
					},
				},
			},
		}

		assert(migrator:UpgradeToVersion69(vars) == true)

		local enemy = vars.Modules.NameplatesModule.Enemy
		local friendly = vars.Modules.NameplatesModule.Friendly
		assert(enemy.Bar1.Icons.ColorMode == "DISPEL", "colouring on with no override stays on the palette")
		assert(enemy.Bar2.Icons.ColorMode == "NONE", "colouring off becomes the None mode")
		assert(friendly.Bar1.Icons.ColorMode == "CUSTOM", "the dispel override becomes the Custom mode")
		assert(friendly.Bar2.Icons.ColorMode == "DISPEL", "a bar with neither key takes the shipped mode")
		assert(enemy.Bar1.Icons.ColorByCategory == nil and friendly.Bar1.Icons.UseDispelColors == nil,
			"the booleans they replaced are dropped")

		local profile = vars.Profiles.Plain.Modules.NameplatesModule.Enemy.Bar1
		assert(profile.Icons.ColorMode == "NONE", "a snapshot is folded the same way")
		assert(vars.Version == 69)
	end)

	fw.it("v70 switches class colours on only where the category tints were untouched", function()
		-- Class colouring throws the category scheme away, so someone who picked their own
		-- important and defensive colours keeps what they chose. Only the off case is written:
		-- leaving it nil is what lets the defaults fill it in as on.
		local function Icons(important, defensive)
			return { Icons = { ImportantColor = important, DefensiveColor = defensive } }
		end

		local shippedImportant = { R = 1, G = 0.2, B = 0.2, A = 1 }
		local shippedDefensive = { R = 0.2, G = 1, B = 0.2, A = 1 }

		local vars = {
			Version = 69,
			Modules = { AlertsModule = Icons(shippedImportant, shippedDefensive) },
			Profiles = {
				Custom = {
					Modules = { AlertsModule = Icons({ R = 0.9, G = 0.1, B = 0.8, A = 1 }, shippedDefensive) },
				},
				Bare = { Modules = { AlertsModule = { Icons = {} } } },
				OneCustom = {
					Modules = { AlertsModule = Icons(shippedImportant, { R = 0, G = 0, B = 1, A = 1 }) },
				},
			},
		}

		assert(migrator:UpgradeToVersion70(vars) == true)

		assert(vars.Modules.AlertsModule.Icons.ClassColors == nil,
			"the shipped colours are left for the defaults to switch on")
		assert(vars.Profiles.Custom.Modules.AlertsModule.Icons.ClassColors == false,
			"a custom important colour keeps its own scheme")
		assert(vars.Profiles.OneCustom.Modules.AlertsModule.Icons.ClassColors == false,
			"one custom colour out of the two is enough")
		assert(vars.Profiles.Bare.Modules.AlertsModule.Icons.ClassColors == nil,
			"a profile that never had the colours is running the shipped ones")
		assert(vars.Version == 70)
	end)

	fw.it("v70 leaves a choice that was already made alone", function()
		local vars = {
			Version = 69,
			Modules = {
				AlertsModule = {
					Icons = {
						ClassColors = false,
						ImportantColor = { R = 1, G = 0.2, B = 0.2, A = 1 },
						DefensiveColor = { R = 0.2, G = 1, B = 0.2, A = 1 },
					},
				},
			},
		}

		assert(migrator:UpgradeToVersion70(vars) == true)
		assert(vars.Modules.AlertsModule.Icons.ClassColors == false, "an existing answer wins")
	end)

	fw.it("v71 moves every dropped animated glow onto the slot glow", function()
		-- The animated styles were removed for their idle CPU cost. The catalog lookups already
		-- fall back on an unknown name, so this is about the stored value: a profile still holding
		-- one is written back over the live db wholesale on a switch.
		local vars = {
			Version = 70,
			GlowType = "Rotation Assist (Clockwise)",
			Profiles = {
				Twins = { GlowType = "Twins Mirror" },
				Ants = { GlowType = "Ants (Anti-Clockwise)" },
				Kept = { GlowType = "Static Pixel Border" },
				Bare = {},
			},
		}

		assert(migrator:UpgradeToVersion71(vars) == true)

		assert(vars.GlowType == "Slot Glow", "the live value is remapped")
		assert(vars.Profiles.Twins.GlowType == "Slot Glow", "so is a profile's")
		assert(vars.Profiles.Ants.GlowType == "Slot Glow", "every dropped name, not just the first")
		assert(vars.Profiles.Kept.GlowType == "Static Pixel Border", "a surviving style is left alone")
		assert(vars.Profiles.Bare.GlowType == nil, "a profile that never picked one stays unset")
		assert(vars.Version == 71)
	end)

	fw.it("v57 leaves kicks alone when the CC module is disabled everywhere", function()
		local vars = {
			Version = 56,
			Modules = {
				CCModule = { Enabled = { World = false, Arena = false } },
				FriendlyIndicatorModule = {
					Enabled = { World = true, Arena = true },
					Default = { ShowKicks = true },
					Raid = { ShowKicks = true },
				},
			},
		}
		assert(migrator:UpgradeToVersion57(vars) == true)
		assert(vars.Modules.FriendlyIndicatorModule.Default.ShowKicks == true)
		assert(vars.Modules.FriendlyIndicatorModule.Raid.ShowKicks == true)
	end)
end)

fw.describe("Migrator - opaque user data", function()
	-- Personal aura groups are authored entirely by the user, so the schema ships an empty array to
	-- compare them against, which is exactly the shape CleanTable strips everything out of.
	fw.it("keeps personal aura groups through the final CleanTable", function()
		_G.MiniAurasDB = nil

		local db = migrator:GetAndUpgradeDb()

		db.Modules.PersonalAuras.Groups[1] = {
			Id = "g1",
			Name = "Ice Block",
			Spells = { 45438 },
			Icons = { Size = 55 },
		}
		db.Modules.PersonalAuras.NextId = 2

		-- A soft reset runs the same clean the upgrade path finishes with.
		local cleaned = migrator:SoftReset()
		local groups = cleaned.Modules.PersonalAuras.Groups

		assert(groups[1], "the group survives")
		assert(groups[1].Name == "Ice Block", "with its name")
		assert(groups[1].Spells[1] == 45438, "and its spell list")
		assert(groups[1].Icons.Size == 55, "and its geometry")
	end)
end)

fw.describe("Migrator - adopting the MiniCC saved variable", function()
	fw.before_each(function()
		_G.MiniAurasDB = nil
		_G.MiniCCDB = nil
	end)

	fw.it("carries the old settings over on the first run under the new name", function()
		_G.MiniCCDB = { Version = LATEST_VERSION, MillisecondsThreshold = 3 }

		local db = migrator:GetAndUpgradeDb()

		assert(db.MillisecondsThreshold == 3, "the old value came across")
		assert(db.Version == LATEST_VERSION, "and lands on the current schema")
	end)

	fw.it("copies rather than adopts, so a rollback still finds the old table", function()
		_G.MiniCCDB = { Version = LATEST_VERSION, MillisecondsThreshold = 3 }

		local db = migrator:GetAndUpgradeDb()
		db.MillisecondsThreshold = 6

		assert(_G.MiniCCDB.MillisecondsThreshold == 3, "the old table is untouched")
		assert(_G.MiniAurasDB ~= _G.MiniCCDB, "and is a separate table")
	end)

	fw.it("leaves an existing MiniAurasDB alone", function()
		_G.MiniAurasDB = { Version = LATEST_VERSION, MillisecondsThreshold = 2 }
		_G.MiniCCDB = { Version = LATEST_VERSION, MillisecondsThreshold = 3 }

		local db = migrator:GetAndUpgradeDb()

		assert(db.MillisecondsThreshold == 2, "the new table wins once it exists")
	end)

	fw.it("still produces a fresh install when there is nothing to adopt", function()
		local db = migrator:GetAndUpgradeDb()

		assert(db.Version == LATEST_VERSION)
		assert(type(db.Modules.CrowdControl) == "table")
	end)

	fw.it("remembers when first-time setup ran without the old table", function()
		local db = migrator:GetAndUpgradeDb()

		-- Adoption is one-shot, so this flag is the only way a MiniCCDB that surfaces on a
		-- later login (bridge disabled or out of date on the first one) can still be offered.
		assert(db.MissedLegacyImport == true, "the miss is recorded")
	end)

	fw.it("records no miss when the old table was there to adopt", function()
		_G.MiniCCDB = { Version = LATEST_VERSION, MillisecondsThreshold = 3 }

		local db = migrator:GetAndUpgradeDb()

		assert(db.MissedLegacyImport == false, "adoption happened, nothing was missed")
	end)
end)

fw.describe("Migrator - imported profile payloads", function()
	fw.it("collapses a whole rename chain in one pass", function()
		local kept = { Default = { ShowCC = true } }
		local payload = { Modules = { FriendlyIndicatorModule = kept } }

		migrator:RenameLegacyModuleKeys(payload)
		assert(payload.Modules.ImportantAuras == kept, "it lands on the name in use today")
		assert(payload.Modules.FriendlyIndicatorModule == nil, "and none of the steps leave a key behind")
		assert(payload.Modules.AurasModule == nil and payload.Modules.RaidFrameAurasModule == nil)
		assert(payload.Modules.ImportantAurasModule == nil, "including the suffixed one v74 dropped")
	end)

	fw.it("spells out the CC keys nested inside a module", function()
		-- Every string exported before the version stamp lands here, and the prune on the next
		-- login drops whatever the rename leaves under the old name.
		local payload = {
			Modules = {
				NameplatesModule = {
					CCColor = { R = 0.64, G = 0.21, B = 0.93, A = 1 },
					Enemy = { Bar1 = { ShowCC = true } },
				},
				ImportantAurasModule = { Raid = { ShowCC = true } },
				FrameAurasModule = { Debuffs = { ShowCC = true } },
			},
		}

		migrator:RenameLegacyModuleKeys(payload)

		local nameplates = payload.Modules.Nameplates
		assert(nameplates.CrowdControlColor.R == 0.64 and nameplates.CCColor == nil)
		assert(nameplates.Enemy.Bar1.ShowCrowdControl == true and nameplates.Enemy.Bar1.ShowCC == nil)
		assert(payload.Modules.ImportantAuras.Raid.ShowCrowdControl == true)
		assert(payload.Modules.FrameAuras.Debuffs.ShowCrowdControl == true)
	end)

	fw.it("renames the personal aura module key", function()
		local kept = { Groups = { { Id = "g1", Name = "Mine" } } }
		local payload = { Modules = { CustomAurasModule = kept } }

		migrator:RenameLegacyModuleKeys(payload)
		assert(payload.Modules.PersonalAuras == kept, "the authored groups survive the import")
		assert(payload.Modules.CustomAurasModule == nil, "and the old key is gone")
	end)

	fw.it("keeps the settings already under the new key", function()
		local wanted = { Groups = { { Id = "g1", Name = "Mine" } } }
		local payload = {
			Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "Stale" } } }, PersonalAuras = wanted },
		}

		migrator:RenameLegacyModuleKeys(payload)
		assert(payload.Modules.PersonalAuras == wanted, "the newer table wins")
		assert(payload.Modules.CustomAurasModule == nil, "and the stale one is dropped")
		assert(payload.Modules.PersonalAurasModule == nil, "along with the step it passed through")
	end)

	fw.it("replays the migrations a stamped payload still needs", function()
		-- Version 48 predates the nameplate bar rework, which v49 maps onto Bar1 and Bar2. A
		-- key-rename repair cannot reach inside a module like this.
		local payload = {
			Modules = {
				NameplatesModule = {
					Enemy = { CC = { Enabled = true, Icons = { Size = 33 } } },
				},
			},
		}

		assert(migrator:MigrateProfilePayload(payload, 48) == true)
		local bar1 = payload.Modules.Nameplates.Enemy.Bar1
		assert(bar1 and bar1.Icons.Size == 33, "the old section lands on the bar that replaced it")
		assert(bar1.ShowCrowdControl == true, "with the toggle v49 gives it")
		assert(payload.Modules.Nameplates.Enemy.CC == nil, "and the old key is gone")
	end)

	fw.it("carries a stamped payload's module renames across as well", function()
		local payload = { Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "Mine" } } } } }

		assert(migrator:MigrateProfilePayload(payload, 72) == true)
		local groups = payload.Modules.PersonalAuras.Groups
		assert(groups and groups[1].Name == "Mine", "the authored groups reach the new key")
	end)

	fw.it("returns only payload keys, so nothing a step wrote outside one survives", function()
		-- v53 appends to WhatsNew and clears NotifiedChanges, neither of which a profile carries.
		local payload = { GlowType = "Slot Glow", Modules = {} }

		assert(migrator:MigrateProfilePayload(payload, 52) == true)
		assert(payload.Version == nil and payload.WhatsNew == nil and payload.NotifiedChanges == nil,
			"the stamp and the announcements are dropped")
		assert(payload.GlowType == "Slot Glow", "and the settings a profile does carry are kept")
	end)

	fw.it("reports a payload stamped ahead of the version we ship", function()
		local payload = { Modules = { CustomAurasModule = { Groups = {} } } }
		local applied, isNewer = migrator:MigrateProfilePayload(payload, 999)

		assert(applied == false and isNewer == true, "the caller can tell the user to update")
		assert(payload.Modules.CustomAurasModule ~= nil, "and it is left untouched")
	end)

	fw.it("refuses a version older than import and export existed", function()
		-- Version 12 rebinds to the live saved variables and cleans them against its own defaults,
		-- so entering the chain below 24 would wreck the db of whoever pasted the string.
		_G.MiniAurasDB = { Version = LATEST_VERSION, Modules = { CrowdControl = {} } }
		local payload = { Modules = {} }
		local applied, isNewer = migrator:MigrateProfilePayload(payload, 11)

		assert(applied == false and isNewer == false, "refused, and not as a future version")
		assert(_G.MiniAurasDB.Modules.CrowdControl ~= nil, "the live db is untouched")
	end)

	fw.it("applies the deferred scale migration instead of dropping it", function()
		-- The live db defers this because the UI scale is not readable at login. An import is not
		-- at login, and the flag is not a payload key, so it would be filtered away unapplied.
		UIParent:SetScale(1.25)
		local payload = { Modules = { CCModule = { Default = { Icons = { Size = 20 } } } } }
		local applied = migrator:MigrateProfilePayload(payload, 25)
		UIParent:SetScale(1)

		assert(applied == true)
		assert(payload.Pending == nil, "the flag does not reach the profile")
		assert(payload.Modules.CrowdControl.Default.Icons.Size == 25, "and the size it guards was scaled")
	end)

	fw.it("filters a whole saved-vars table down to a payload", function()
		-- A legacy string carries the whole table, and the steps read top-level keys off it that a
		-- profile does not carry.
		local vars = {
			IconSpacing = 6,
			SpecCache = { anything = true },
			GlowType = "Slot Glow",
			Modules = { AlertsModule = {} },
		}

		assert(migrator:MigrateProfilePayload(vars, 53) == true)
		assert(vars.Modules.Alerts.IconSpacing == 6, "v54 seeds the module padding from it")
		assert(vars.IconSpacing == nil and vars.SpecCache == nil, "and nothing outside a payload survives")
	end)

	fw.it("filters a payload already on the current version", function()
		local payload = { Modules = { PersonalAuras = { Groups = { { Id = "g1" } } } } }

		assert(migrator:MigrateProfilePayload(payload, LATEST_VERSION) == true)
		assert(payload.Modules.PersonalAuras.Groups[1].Id == "g1", "nothing is disturbed")
	end)

	fw.it("replays cleanly from every version a string can be stamped with", function()
		-- A step that throws is swallowed into the fallback, so a payload silently keeps an old
		-- shape. Walking every start version is what catches a step reaching outside a profile.
		for version = 24, LATEST_VERSION do
			local payload = { Modules = { CCModule = { Default = { Icons = { Size = 20 } } } } }
			assert(migrator:MigrateProfilePayload(payload, version) == true,
				"version " .. version .. " did not reach " .. LATEST_VERSION)
		end
	end)

	fw.it("refuses a payload with no version rather than guessing one", function()
		local payload = { Modules = {} }

		assert(migrator:MigrateProfilePayload(payload, nil) == false)
	end)

	fw.it("leaves a payload that carries no modules alone", function()
		local payload = { GlowType = "Slot Glow" }

		migrator:RenameLegacyModuleKeys(payload)
		assert(payload.Modules == nil, "nothing is invented for it")
	end)

	fw.it("survives the renamed keys reaching PruneRemovedSettingsFromProfiles", function()
		_G.MiniAurasDB = { Version = LATEST_VERSION, Profiles = {} }
		local payload = { Modules = { CustomAurasModule = { Groups = { { Id = "g1", Name = "Mine" } } } } }
		migrator:RenameLegacyModuleKeys(payload)
		_G.MiniAurasDB.Profiles.Imported = payload

		local db = migrator:GetAndUpgradeDb()
		local groups = db.Profiles.Imported.Modules.PersonalAuras.Groups
		assert(groups and groups[1].Name == "Mine", "the login prune keeps what the rename moved")
	end)
end)

fw.describe("Migrator - defaults helpers", function()
	fw.it("GetModuleDefaults returns isolated deep copies", function()
		local first = migrator:GetModuleDefaults()
		first.CrowdControl.Default.Icons.Size = 999
		local second = migrator:GetModuleDefaults()
		assert(second.CrowdControl.Default.Icons.Size ~= 999, "mutating one copy must not leak into the next")
	end)

	fw.it("FillDefaults adds missing keys without overwriting existing values", function()
		_G.MiniAurasDB = nil
		local db = migrator:GetAndUpgradeDb()
		db.MillisecondsThreshold = 3
		db.Modules.CrowdControl.Default.Icons.Size = 48
		migrator:FillDefaults()
		assert(db.MillisecondsThreshold == 3 and db.Modules.CrowdControl.Default.Icons.Size == 48, "existing values kept")
		assert(db.Modules.Alerts ~= nil, "missing keys restored")
	end)
end)

-- Every case names the client it runs on, so one failing part way through cannot leave a locale
-- behind for the next.
fw.describe("Migrator - the v75 voice pack notes", function()
	fw.it("points a Korean client at the new pack", function()
		wow.setLocale("koKR")

		local vars = { Version = 74, NotifiedChanges = true }

		assert(migrator:UpgradeToVersion75(vars) == true)
		assert(#vars.WhatsNew == 1, "one note queued")
		assert(vars.WhatsNew[1]:find("MiniAuras - Korean Voice Pack", 1, true), vars.WhatsNew[1])
		assert(vars.NotifiedChanges == false, "the dialog has to open again")
		assert(vars.Version == 75)
	end)

	fw.it("points a French client at the new pack", function()
		wow.setLocale("frFR")

		local vars = { Version = 74, NotifiedChanges = true }

		assert(migrator:UpgradeToVersion75(vars) == true)
		assert(#vars.WhatsNew == 1, "one note queued")
		assert(vars.WhatsNew[1]:find("MiniAuras - French Voice Pack", 1, true), vars.WhatsNew[1])
		assert(vars.NotifiedChanges == false, "the dialog has to open again")
		assert(vars.Version == 75)
	end)

	fw.it("points both Spanish clients at the new pack", function()
		for _, locale in ipairs({ "esES", "esMX" }) do
			wow.setLocale(locale)

			local vars = { Version = 74, NotifiedChanges = true }

			assert(migrator:UpgradeToVersion75(vars) == true)
			assert(#vars.WhatsNew == 1, locale .. " queued one note")
			assert(vars.WhatsNew[1]:find("MiniAuras - Spanish Voice Pack", 1, true), locale .. ": " .. vars.WhatsNew[1])
			assert(vars.NotifiedChanges == false, locale .. " has to open the dialog again")
		end
	end)

	fw.it("tells both Chinese clients where the Mandarin voices went", function()
		for _, locale in ipairs({ "zhCN", "zhTW" }) do
			wow.setLocale(locale)

			local vars = { Version = 74, NotifiedChanges = true }

			assert(migrator:UpgradeToVersion75(vars) == true)
			assert(#vars.WhatsNew == 1, locale .. " queued one note")
			assert(vars.WhatsNew[1]:find("MiniAuras - Chinese Voice Pack", 1, true), locale .. ": " .. vars.WhatsNew[1])
			assert(vars.NotifiedChanges == false, locale .. " has to open the dialog again")
		end
	end)

	fw.it("says nothing to a client offered no pack of its own", function()
		wow.setLocale("deDE")

		local vars = { Version = 74, NotifiedChanges = true }

		assert(migrator:UpgradeToVersion75(vars) == true)
		assert(vars.WhatsNew == nil, "no note queued")
		assert(vars.NotifiedChanges == true, "and no dialog waiting at the next login")
		assert(vars.Version == 75)
	end)

	fw.it("keeps the notes already waiting in the list", function()
		wow.setLocale("koKR")

		local vars = { Version = 74, NotifiedChanges = false, WhatsNew = { "an earlier note" } }

		assert(migrator:UpgradeToVersion75(vars) == true)
		assert(#vars.WhatsNew == 2, "appended rather than replaced")
		assert(vars.WhatsNew[1] == "an earlier note")
	end)

	fw.it("refuses to run against the wrong source version", function()
		wow.setLocale("koKR")

		local vars = { Version = 73, NotifiedChanges = true }

		assert(migrator:UpgradeToVersion75(vars) == false, "wrong version must be rejected")
		assert(vars.WhatsNew == nil, "and must queue nothing")
		assert(vars.Version == 73)
	end)
end)

fw.describe("Migrator - the v76 frame auras note", function()
	fw.it("queues the note whatever client it runs on", function()
		for _, locale in ipairs({ "enUS", "deDE", "koKR", "zhTW" }) do
			wow.setLocale(locale)

			local vars = { Version = 75, NotifiedChanges = true }

			assert(migrator:UpgradeToVersion76(vars) == true)
			assert(#vars.WhatsNew == 1, locale .. " queued one note")
			assert(vars.NotifiedChanges == false, locale .. " has to open the dialog again")
			assert(vars.Version == 76)
		end
	end)

	fw.it("names the module the player has to turn on", function()
		wow.setLocale("enUS")

		local vars = { Version = 75, NotifiedChanges = true }

		assert(migrator:UpgradeToVersion76(vars) == true)
		assert(vars.WhatsNew[1]:find("Frame Auras", 1, true), vars.WhatsNew[1])
	end)

	fw.it("keeps the notes already waiting in the list", function()
		wow.setLocale("enUS")

		local vars = { Version = 75, NotifiedChanges = false, WhatsNew = { "an earlier note" } }

		assert(migrator:UpgradeToVersion76(vars) == true)
		assert(#vars.WhatsNew == 2, "appended rather than replaced")
		assert(vars.WhatsNew[1] == "an earlier note")
	end)

	fw.it("refuses to run against the wrong source version", function()
		wow.setLocale("enUS")

		local vars = { Version = 74, NotifiedChanges = true }

		assert(migrator:UpgradeToVersion76(vars) == false, "wrong version must be rejected")
		assert(vars.WhatsNew == nil, "and must queue nothing")
		assert(vars.Version == 74)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		wow.setLocale("enUS")
		_G.MiniAurasDB = { Version = 75, NotifiedChanges = true }

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 76, "the shipped version has to be past this step")
		assert(#db.WhatsNew == 1, "the login path has to reach step 76")
		assert(db.WhatsNew[1]:find("Frame Auras", 1, true), db.WhatsNew[1])
		assert(db.NotifiedChanges == false, "the dialog has to open again")
	end)
end)

fw.describe("Migrator - the v77 centred alerts default", function()
	fw.it("moves a db still on the old shipped direction", function()
		local vars = {
			Version = 76,
			Modules = { Alerts = { Grow = "RIGHT" } },
		}

		assert(migrator:UpgradeToVersion77(vars) == true)
		assert(vars.Modules.Alerts.Grow == "CENTER", "the shipped default carries across")
		assert(vars.Version == 77)
	end)

	fw.it("leaves a direction the player picked alone", function()
		local vars = {
			Version = 76,
			Modules = { Alerts = { Grow = "LEFT" } },
		}

		assert(migrator:UpgradeToVersion77(vars) == true)
		assert(vars.Modules.Alerts.Grow == "LEFT", "a chosen direction is not the old default")
	end)

	fw.it("moves a stored profile too", function()
		-- A profile switch writes its snapshot back over the live db wholesale, so one left on
		-- RIGHT would undo the step the moment the player changed profile.
		local vars = {
			Version = 76,
			Modules = { Alerts = { Grow = "RIGHT" } },
			Profiles = {
				Arena = { Modules = { Alerts = { Grow = "RIGHT" } } },
				Mine = { Modules = { Alerts = { Grow = "LEFT" } } },
			},
		}

		assert(migrator:UpgradeToVersion77(vars) == true)
		assert(vars.Profiles.Arena.Modules.Alerts.Grow == "CENTER", "the snapshot moves as well")
		assert(vars.Profiles.Mine.Modules.Alerts.Grow == "LEFT", "and a chosen one still stands")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = { Version = 75, Modules = { Alerts = { Grow = "RIGHT" } } }

		assert(migrator:UpgradeToVersion77(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.Alerts.Grow == "RIGHT", "and must move nothing")
		assert(vars.Version == 75)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 76,
			Modules = { Alerts = { Grow = "RIGHT" } },
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 77, "the shipped version has to be past this step")
		assert(db.Modules.Alerts.Grow == "CENTER", "the login path has to reach step 77")
	end)
end)

-- A db left on the "None" entry would start playing the fallback, so the step switches it off.
fw.describe("Migrator - the v78 silent sound settings", function()
	---@param file string
	---@return table
	local function VarsWithSound(file)
		return {
			Version = 77,
			Modules = {
				Alerts = {
					Sound = {
						Important = { Enabled = true, File = file },
						Defensive = { Enabled = true, File = "AlertToastWarm" },
					},
				},
				HealerCrowdControl = { Sound = { Enabled = true, File = file } },
			},
		}
	end

	fw.it("turns an alert sound left on the media None entry off instead", function()
		local vars = VarsWithSound("None")

		assert(migrator:UpgradeToVersion78(vars) == true)

		local important = vars.Modules.Alerts.Sound.Important

		assert(important.Enabled == false, "silence is what the player picked, so it has to hold")
		assert(important.File == nil, "a name the list no longer offers is not worth keeping")
		assert(vars.Version == 78)
	end)

	fw.it("leaves a sound the player actually chose alone", function()
		local vars = VarsWithSound("None")

		assert(migrator:UpgradeToVersion78(vars) == true)

		local defensive = vars.Modules.Alerts.Sound.Defensive

		assert(defensive.Enabled == true, "a real file is not the entry being moved")
		assert(defensive.File == "AlertToastWarm")
	end)

	fw.it("covers the healer crowd control sound", function()
		-- It registers across the whole ~1k CC list per healer, so this is the loudest of them.
		local vars = VarsWithSound("None")

		assert(migrator:UpgradeToVersion78(vars) == true)
		assert(vars.Modules.HealerCrowdControl.Sound.Enabled == false)
		assert(vars.Modules.HealerCrowdControl.Sound.File == nil)
	end)

	fw.it("moves a personal aura group onto its own silent choice", function()
		local vars = {
			Version = 77,
			Modules = {
				PersonalAuras = {
					Groups = {
						{ Sound = { Applied = "None", Stacks = "Sonar", Removed = "" } },
						-- An old payload, whose one file Groups folds onto Applied later.
						{ Sound = { File = "None" } },
					},
				},
			},
		}

		assert(migrator:UpgradeToVersion78(vars) == true)

		local groups = vars.Modules.PersonalAuras.Groups

		assert(groups[1].Sound.Applied == "",
			"the group's own no-sound value, which the dropdown can show")
		assert(groups[1].Sound.Stacks == "Sonar", "a real file still stands")
		assert(groups[2].Sound.File == "", "or the fold would put the entry back")
	end)

	fw.it("moves a stored profile too", function()
		local vars = VarsWithSound("None")

		vars.Profiles = { Arena = VarsWithSound("None"), Mine = VarsWithSound("Sonar") }

		assert(migrator:UpgradeToVersion78(vars) == true)
		assert(vars.Profiles.Arena.Modules.Alerts.Sound.Important.Enabled == false,
			"a snapshot switched back in would undo the step")

		local mine = vars.Profiles.Mine.Modules.Alerts.Sound.Important

		assert(mine.Enabled == true and mine.File == "Sonar", "and a chosen sound still stands")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = VarsWithSound("None")

		vars.Version = 76

		assert(migrator:UpgradeToVersion78(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.Alerts.Sound.Important.Enabled == true, "and must move nothing")
		assert(vars.Version == 76)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = VarsWithSound("None")

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 78, "the shipped version has to be past this step")
		assert(db.Modules.Alerts.Sound.Important.Enabled == false,
			"the login path has to reach step 78")
	end)
end)

-- Every module grew a font scale of its own, so the one global value has to land on all of them.
fw.describe("Migrator - the v79 per-module font scale", function()
	local FONT_SCALE_MODULES = {
		"Nameplates",
		"PetCrowdControl",
		"Portrait",
		"Alerts",
		"Trinkets",
		"EnemyKickTracker",
		"AllyKickTracker",
		"HealerCrowdControl",
	}

	---@param scale number?
	---@return table
	local function VarsWithGlobal(scale)
		return {
			Version = 78,
			FontScale = scale,
			Modules = {
				Nameplates = { IconSize = 24 },
				FrameAuras = {
					Buffs = { TextScale = 100 },
					Debuffs = { TextScale = 80 },
					TargetFocus = { TextScale = 100 },
				},
				PersonalAuras = { Groups = { { Icons = { TextScale = 100 } } } },
				HealerCrowdControl = { Font = { Size = 32 } },
			},
		}
	end

	fw.it("hands the old global to every module that gained one", function()
		local vars = VarsWithGlobal(1.25)

		assert(migrator:UpgradeToVersion79(vars) == true)

		for _, name in ipairs(FONT_SCALE_MODULES) do
			assert(vars.Modules[name], name .. " needs a table to hold its own scale")
			assert(vars.Modules[name].FontScale == 1.25,
				name .. " has to keep the size the player was seeing")
		end

		assert(vars.Modules.Nameplates.IconSize == 24, "and nothing else on the table moves")
		assert(vars.Version == 79)
	end)

	fw.it("hands it to both instance tabs of the two modules that tab, one each", function()
		local vars = VarsWithGlobal(1.25)

		assert(migrator:UpgradeToVersion79(vars) == true)

		for _, name in ipairs({ "ImportantAuras", "CrowdControl" }) do
			local module = vars.Modules[name]

			assert(module.Default.FontScale == 1.25)
			assert(module.Raid.FontScale == 1.25)
			assert(module.FontScale == nil,
				name .. " never held one on the module table, so nothing goes there")
		end
	end)

	fw.it("holds a global past the new slider's range inside it", function()
		local vars = VarsWithGlobal(4)

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.Alerts.FontScale == 2.0, "clamped to the slider's top")
		assert(vars.Modules.ImportantAuras.Default.FontScale == 2.0)
	end)

	fw.it("clears the old root key", function()
		local vars = VarsWithGlobal(1.25)

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.FontScale == nil, "a leftover root key would multiply twice")
	end)

	fw.it("turns the percentages the other two modules kept into scales, global and all", function()
		local vars = VarsWithGlobal(1.25)

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.FontScale == 1.25)
		assert(vars.Modules.FrameAuras.Debuffs.FontScale == 1.0, "80% of the 1.25 it was drawn at")
		assert(vars.Modules.FrameAuras.TargetFocus.FontScale == 1.25)
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.FontScale == 1.25)
		-- The healer warning label is sized in points and never scaled by the global, so the
		-- step has to leave it alone.
		assert(vars.Modules.HealerCrowdControl.Font.Size == 32)
	end)

	fw.it("leaves no percentage behind, which would multiply a second time", function()
		local vars = VarsWithGlobal(1.25)

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.TextScale == nil)
		assert(vars.Modules.FrameAuras.Debuffs.TextScale == nil)
		assert(vars.Modules.FrameAuras.TargetFocus.TextScale == nil)
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.TextScale == nil)
	end)

	-- The widened slider is what makes the conversion lossless, so the biggest row anyone could
	-- have saved has to arrive whole.
	fw.it("carries a row saved at the old maximum all the way to the new one", function()
		local vars = VarsWithGlobal(1.0)

		vars.Modules.FrameAuras.Buffs.TextScale = 200
		vars.Modules.PersonalAuras.Groups[1].Icons.TextScale = 200

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.FontScale == 2.0, "200% is twice the size, not 1.5")
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.FontScale == 2.0)
	end)

	fw.it("holds a conversion inside the range its slider offers", function()
		local vars = VarsWithGlobal(1.5)

		vars.Modules.FrameAuras.Buffs.TextScale = 200
		vars.Modules.FrameAuras.TargetFocus.TextScale = 180
		vars.Modules.PersonalAuras.Groups[1].Icons.TextScale = 200

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.FontScale == 2.0, "clamped to the slider's top")
		assert(vars.Modules.FrameAuras.TargetFocus.FontScale == 2.0)
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.FontScale == 2.0)
	end)

	fw.it("holds a shrinking conversion off the bottom of the range too", function()
		local vars = VarsWithGlobal(0.5)

		vars.Modules.FrameAuras.Buffs.TextScale = 50
		vars.Modules.FrameAuras.TargetFocus.TextScale = 60
		vars.Modules.PersonalAuras.Groups[1].Icons.TextScale = 50

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.FontScale == 0.5)
		assert(vars.Modules.FrameAuras.TargetFocus.FontScale == 0.5, "clamped to the slider's floor")
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.FontScale == 0.5)
	end)

	fw.it("leaves a row that was never sized unsized when the global was never moved", function()
		local vars = VarsWithGlobal(1.0)

		vars.Modules.FrameAuras.Buffs.TextScale = nil
		vars.Modules.PersonalAuras.Groups[1].Icons.TextScale = nil

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.FontScale == nil, "1.0 is not a change to carry over")
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.FontScale == nil,
			"and a setting never written stays that way, so a later default can still reach it")
		assert(vars.Modules.Alerts.FontScale == 1.0, "but the copy still has to be made")
	end)

	fw.it("moves a stored profile too", function()
		local vars = VarsWithGlobal(1.25)

		vars.Profiles = { Arena = VarsWithGlobal(0.75) }

		assert(migrator:UpgradeToVersion79(vars) == true)

		local arena = vars.Profiles.Arena

		assert(arena.FontScale == nil, "a snapshot switched back in would undo the step")
		assert(arena.Modules.Trinkets.FontScale == 0.75)
		assert(arena.Modules.FrameAuras.Buffs.FontScale == 0.75)
	end)

	fw.it("reaches a blob holding none of the tables it writes into", function()
		-- A player who never opened Frame Auras, Personal Auras or the Important Auras tabs has
		-- nothing saved for any of them.
		local vars = { Version = 78, FontScale = 1.25, Modules = {} }

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.Alerts.FontScale == 1.25)
		assert(vars.Modules.ImportantAuras.Default.FontScale == 1.25,
			"the instance table has to be made rather than skipped")
		assert(vars.Modules.ImportantAuras.Raid.FontScale == 1.25)
		assert(vars.Modules.CrowdControl.Default.FontScale == 1.25)
		assert(vars.Modules.FrameAuras == nil,
			"and the conversion writes nothing where there was nothing")
		assert(vars.FontScale == nil)
		assert(vars.Version == 79)
	end)

	fw.it("leaves a half-written module table where the rest of it is missing", function()
		local vars = {
			Version = 78,
			FontScale = 1.25,
			Modules = {
				FrameAuras = { Buffs = { TextScale = 100 } },
				PersonalAuras = {},
				ImportantAuras = { Raid = { IconSpacing = 4 } },
			},
		}

		assert(migrator:UpgradeToVersion79(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.FontScale == 1.25)
		assert(vars.Modules.FrameAuras.Debuffs == nil, "a row never saved stays unsaved")
		assert(vars.Modules.ImportantAuras.Raid.IconSpacing == 4, "the instance it had is kept")
		assert(vars.Modules.ImportantAuras.Raid.FontScale == 1.25)
		assert(vars.Modules.ImportantAuras.Default.FontScale == 1.25, "and the one it lacked is made")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = VarsWithGlobal(1.25)

		vars.Version = 77

		assert(migrator:UpgradeToVersion79(vars) == false, "wrong version must be rejected")
		assert(vars.FontScale == 1.25, "and must move nothing")
		assert(vars.Version == 77)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = VarsWithGlobal(1.25)

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 79, "the shipped version has to be past this step")
		assert(db.Modules.Alerts.FontScale == 1.25, "the login path has to reach step 79")
	end)
end)

fw.describe("Migrator - the v80 dispellable split", function()
	fw.it("renames the debuff row's Dispellable switch to DispellableByMe", function()
		local vars = {
			Version = 79,
			Modules = { FrameAuras = { Debuffs = { Dispellable = false, ShortOnly = true } } },
			Profiles = { Other = { Modules = { FrameAuras = { Debuffs = { Dispellable = true } } } } },
		}

		assert(migrator:UpgradeToVersion80(vars) == true)
		assert(vars.Modules.FrameAuras.Debuffs.DispellableByMe == false, "the value moves across intact")
		assert(vars.Modules.FrameAuras.Debuffs.Dispellable == nil, "and the old key is gone")
		assert(vars.Modules.FrameAuras.Debuffs.ShortOnly == true, "the rest of the table is untouched")
		assert(vars.Profiles.Other.Modules.FrameAuras.Debuffs.DispellableByMe == true, "profiles move too")
		assert(vars.Profiles.Other.Modules.FrameAuras.Debuffs.Dispellable == nil, "and their old key goes too")
		assert(vars.Version == 80)
	end)

	fw.it("keeps the value already under the new key", function()
		local vars = {
			Version = 79,
			Modules = { FrameAuras = { Debuffs = { Dispellable = false, DispellableByMe = true } } },
		}

		assert(migrator:UpgradeToVersion80(vars) == true)
		assert(vars.Modules.FrameAuras.Debuffs.DispellableByMe == true, "the newer value wins")
		assert(vars.Modules.FrameAuras.Debuffs.Dispellable == nil, "and the stale one is dropped")
	end)

	fw.it("leaves a profile that never had a debuff table alone", function()
		local vars = {
			Version = 79,
			Modules = { FrameAuras = { Debuffs = { Dispellable = true } } },
			Profiles = { Other = { Modules = {} } },
		}

		assert(migrator:UpgradeToVersion80(vars) == true)
		assert(vars.Profiles.Other.Modules.FrameAuras == nil, "no table is built for a profile that never touched it")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 78,
			Modules = { FrameAuras = { Debuffs = { Dispellable = true } } },
		}

		assert(migrator:UpgradeToVersion80(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.FrameAuras.Debuffs.Dispellable == true, "and must move nothing")
		assert(vars.Version == 78)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 79,
			Modules = { FrameAuras = { Debuffs = { Dispellable = false } } },
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 80, "the shipped version has to be past this step")
		assert(db.Modules.FrameAuras.Debuffs.DispellableByMe == false, "the login path has to reach step 80")
	end)
end)

fw.describe("Migrator - the v81 frame aura placement keys", function()
	fw.it("seeds the corner each part already sat in", function()
		local vars = {
			Version = 80,
			Modules = {
				FrameAuras = {
					Buffs = { Size = 35 },
					Debuffs = {},
					ClassBuff = {},
				},
			},
		}

		assert(migrator:UpgradeToVersion81(vars) == true)

		local frameAuras = vars.Modules.FrameAuras

		assert(frameAuras.Buffs.Anchor == "BOTTOMRIGHT" and frameAuras.Buffs.Grow == "LEFT_UP",
			"the buff row keeps the corner it drew in")
		assert(frameAuras.Buffs.Offset.X == -2 and frameAuras.Buffs.Offset.Y == 2, "and its inset")
		assert(frameAuras.Buffs.Size == 35, "the rest of the table is untouched")
		assert(frameAuras.Debuffs.Anchor == "BOTTOMLEFT" and frameAuras.Debuffs.Grow == "RIGHT_UP",
			"the debuff row keeps the other corner")
		assert(frameAuras.Debuffs.Offset.X == 2 and frameAuras.Debuffs.Offset.Y == 2, "and its inset")
		assert(frameAuras.ClassBuff.Anchor == "TOPRIGHT", "the mark keeps the corner it sat in")
		assert(frameAuras.ClassBuff.Offset.X == -2 and frameAuras.ClassBuff.Offset.Y == -2, "and its inset")
		assert(frameAuras.ClassBuff.Grow == nil, "one mark per frame has nothing to grow")
		assert(vars.Version == 81)
	end)

	fw.it("seeds every stored profile too", function()
		local vars = {
			Version = 80,
			Modules = { FrameAuras = { Buffs = {}, Debuffs = {}, ClassBuff = {} } },
			Profiles = {
				Other = { Modules = { FrameAuras = { Buffs = {}, Debuffs = {}, ClassBuff = {} } } },
			},
		}

		assert(migrator:UpgradeToVersion81(vars) == true)

		local stored = vars.Profiles.Other.Modules.FrameAuras

		-- A switch writes the snapshot back over the live db, so a profile without these keys would
		-- nil them out and leave the offset sliders bound to a table nothing reads.
		assert(stored.Buffs.Anchor == "BOTTOMRIGHT" and stored.Buffs.Offset.Y == 2, "the buff row")
		assert(stored.Debuffs.Grow == "RIGHT_UP" and stored.Debuffs.Offset.X == 2, "the debuff row")
		assert(stored.ClassBuff.Anchor == "TOPRIGHT" and stored.ClassBuff.Offset.Y == -2, "the mark")
	end)

	fw.it("leaves a placement the player already moved alone", function()
		local vars = {
			Version = 80,
			Modules = {
				FrameAuras = {
					Buffs = { Anchor = "TOP", Grow = "RIGHT", Offset = { X = 9, Y = -9 } },
				},
			},
		}

		assert(migrator:UpgradeToVersion81(vars) == true)

		local buffs = vars.Modules.FrameAuras.Buffs

		assert(buffs.Anchor == "TOP" and buffs.Grow == "RIGHT", "what was already there wins")
		assert(buffs.Offset.X == 9 and buffs.Offset.Y == -9, "offsets included")
	end)

	fw.it("leaves a profile that never had a frame auras table alone", function()
		local vars = {
			Version = 80,
			Modules = { FrameAuras = { Buffs = {} } },
			Profiles = { Other = { Modules = {} } },
		}

		assert(migrator:UpgradeToVersion81(vars) == true)
		assert(vars.Profiles.Other.Modules.FrameAuras == nil, "no table is built for a profile that never touched it")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 79,
			Modules = { FrameAuras = { Buffs = {} } },
		}

		assert(migrator:UpgradeToVersion81(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.FrameAuras.Buffs.Anchor == nil, "and must seed nothing")
		assert(vars.Version == 79)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 80,
			Modules = { FrameAuras = { Buffs = {}, Debuffs = {}, ClassBuff = {} } },
			Profiles = {
				Other = { Modules = { FrameAuras = { Buffs = {}, Debuffs = {}, ClassBuff = {} } } },
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 81, "the shipped version has to be past this step")
		-- The live db takes these off the defaults whatever happens, so a stored profile is the
		-- only place the step itself shows.
		assert(db.Profiles.Other.Modules.FrameAuras.Buffs.Anchor == "BOTTOMRIGHT",
			"the login path has to reach step 81")
	end)
end)

fw.describe("Migrator - the v82 frame aura padding key", function()
	fw.it("seeds the gap the rows were already drawn with", function()
		local vars = {
			Version = 81,
			Modules = {
				FrameAuras = {
					Buffs = { Size = 35 },
					Debuffs = {},
					ClassBuff = {},
				},
			},
		}

		assert(migrator:UpgradeToVersion82(vars) == true)

		local frameAuras = vars.Modules.FrameAuras

		assert(frameAuras.Buffs.Padding == 1, "the buff row keeps the gap it drew with")
		assert(frameAuras.Debuffs.Padding == 1, "and so does the debuff row")
		assert(frameAuras.Buffs.Size == 35, "the rest of the table is untouched")
		assert(frameAuras.ClassBuff.Padding == nil, "one mark per frame has nothing to space")
		assert(vars.Version == 82)
	end)

	fw.it("seeds every stored profile too", function()
		local vars = {
			Version = 81,
			Modules = { FrameAuras = { Buffs = {}, Debuffs = {} } },
			Profiles = {
				Other = { Modules = { FrameAuras = { Buffs = {}, Debuffs = {} } } },
			},
		}

		assert(migrator:UpgradeToVersion82(vars) == true)

		local stored = vars.Profiles.Other.Modules.FrameAuras

		-- A switch writes the snapshot back over the live db key by key, so a profile without this
		-- would nil it out and leave the slider bound to a table nothing reads.
		assert(stored.Buffs.Padding == 1, "the buff row")
		assert(stored.Debuffs.Padding == 1, "the debuff row")
	end)

	fw.it("leaves a gap the player already set alone", function()
		local vars = {
			Version = 81,
			Modules = { FrameAuras = { Buffs = { Padding = 4 }, Debuffs = { Padding = 0 } } },
		}

		assert(migrator:UpgradeToVersion82(vars) == true)

		local frameAuras = vars.Modules.FrameAuras

		assert(frameAuras.Buffs.Padding == 4, "what was already there wins")
		assert(frameAuras.Debuffs.Padding == 0, "a gap of none included")
	end)

	fw.it("leaves a profile that never had a frame auras table alone", function()
		local vars = {
			Version = 81,
			Modules = { FrameAuras = { Buffs = {} } },
			Profiles = { Other = { Modules = {} } },
		}

		assert(migrator:UpgradeToVersion82(vars) == true)
		assert(vars.Profiles.Other.Modules.FrameAuras == nil, "no table is built for a profile that never touched it")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 80,
			Modules = { FrameAuras = { Buffs = {} } },
		}

		assert(migrator:UpgradeToVersion82(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.FrameAuras.Buffs.Padding == nil, "and must seed nothing")
		assert(vars.Version == 80)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 81,
			Modules = { FrameAuras = { Buffs = {}, Debuffs = {} } },
			Profiles = {
				Other = { Modules = { FrameAuras = { Buffs = {}, Debuffs = {} } } },
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 82, "the shipped version has to be past this step")
		-- The live db takes this off the defaults whatever happens, so a stored profile is the
		-- only place the step itself shows.
		assert(db.Profiles.Other.Modules.FrameAuras.Buffs.Padding == 1,
			"the login path has to reach step 82")
	end)
end)

fw.describe("Migrator - the v83 crowd control colour mode", function()
	fw.it("folds the CC/PetCC colour booleans into one mode across all three sites, profiles included", function()
		local vars = {
			Version = 82,
			Modules = {
				CrowdControl = {
					Default = { Icons = { ColorByDispelType = true } },
					Raid = { Icons = { ColorByDispelType = false } },
				},
				PetCrowdControl = { Icons = {} },
			},
			Profiles = {
				Plain = {
					Modules = {
						CrowdControl = { Default = { Icons = { ColorByDispelType = false } } },
					},
				},
			},
		}

		assert(migrator:UpgradeToVersion83(vars) == true)

		local modules = vars.Modules
		assert(modules.CrowdControl.Default.Icons.ColorMode == "DISPEL", "true becomes the Dispel mode")
		assert(modules.CrowdControl.Raid.Icons.ColorMode == "CUSTOM", "false becomes the Custom mode")
		assert(modules.PetCrowdControl.Icons.ColorMode == "DISPEL", "an absent flag takes the shipped mode")
		assert(modules.CrowdControl.Default.Icons.ColorByDispelType == nil, "the boolean it replaced is dropped")
		assert(modules.CrowdControl.Raid.Icons.ColorByDispelType == nil, "on every site")
		assert(modules.PetCrowdControl.Icons.ColorByDispelType == nil, "the pet site included")

		local profile = vars.Profiles.Plain.Modules.CrowdControl.Default.Icons
		assert(profile.ColorMode == "CUSTOM", "a snapshot is folded the same way")
		assert(vars.Version == 83)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 81,
			Modules = { CrowdControl = { Default = { Icons = { ColorByDispelType = true } } } },
		}

		assert(migrator:UpgradeToVersion83(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.CrowdControl.Default.Icons.ColorMode == nil, "and must fold nothing")
		assert(vars.Version == 81)
	end)

	fw.it("keeps a mode already set over the stale boolean sitting beside it", function()
		local vars = {
			Version = 82,
			Modules = {
				CrowdControl = {
					Default = { Icons = { ColorMode = "CUSTOM", ColorByDispelType = true } },
				},
			},
		}

		assert(migrator:UpgradeToVersion83(vars) == true)

		local icons = vars.Modules.CrowdControl.Default.Icons
		assert(icons.ColorMode == "CUSTOM", "an already-set mode must not be read off the stale boolean")
		assert(icons.ColorByDispelType == nil, "the stale boolean is still dropped")
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 82,
			Modules = {
				CrowdControl = { Default = { Icons = { ColorByDispelType = false } }, Raid = { Icons = {} } },
				PetCrowdControl = { Icons = { ColorByDispelType = true } },
			},
			Profiles = {
				Other = {
					Modules = {
						CrowdControl = { Default = { Icons = { ColorByDispelType = false } } },
					},
				},
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 83, "the shipped version has to be past this step")
		-- The live db takes this off the defaults whatever happens, so a stored profile is the
		-- only place the step itself shows.
		assert(db.Profiles.Other.Modules.CrowdControl.Default.Icons.ColorMode == "CUSTOM",
			"the login path has to reach step 83")
	end)
end)

fw.describe("Migrator - the v84 frame aura row pin", function()
	fw.it("swaps a top or bottom anchored grow for the twin that leaves the row where it was", function()
		local vars = {
			Version = 83,
			Modules = {
				FrameAuras = {
					Buffs = { Anchor = "BOTTOMRIGHT", Grow = "LEFT" },
					Debuffs = { Anchor = "TOPLEFT", Grow = "RIGHT_UP" },
				},
			},
			Profiles = {
				Plain = {
					Modules = { FrameAuras = { Buffs = { Anchor = "BOTTOMLEFT", Grow = "RIGHT" } } },
				},
			},
		}

		assert(migrator:UpgradeToVersion84(vars) == true)

		local frameAuras = vars.Modules.FrameAuras
		assert(frameAuras.Buffs.Grow == "LEFT_UP", "a bottom anchored row has to stack upwards to stay put")
		assert(frameAuras.Debuffs.Grow == "RIGHT", "a top anchored row has to stack downwards to stay put")
		assert(frameAuras.Buffs.Anchor == "BOTTOMRIGHT", "the anchor the player picked is left alone")
		assert(vars.Profiles.Plain.Modules.FrameAuras.Buffs.Grow == "RIGHT_UP",
			"a snapshot is swapped the same way")
		assert(vars.Version == 84)
	end)

	fw.it("leaves a pairing that already hangs where it did", function()
		local vars = {
			Version = 83,
			Modules = {
				FrameAuras = {
					-- What the addon ships, so nobody who left it alone has anything to put back.
					Buffs = { Anchor = "BOTTOMRIGHT", Grow = "LEFT_UP" },
					Debuffs = { Anchor = "TOPRIGHT", Grow = "RIGHT" },
				},
			},
		}

		assert(migrator:UpgradeToVersion84(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.Grow == "LEFT_UP")
		assert(vars.Modules.FrameAuras.Debuffs.Grow == "RIGHT")
		assert(vars.Version == 84)
	end)

	fw.it("leaves a centred row alone, there being no upward twin to swap it for", function()
		local vars = {
			Version = 83,
			Modules = { FrameAuras = { Buffs = { Anchor = "BOTTOMRIGHT", Grow = "CENTER" } } },
		}

		assert(migrator:UpgradeToVersion84(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.Grow == "CENTER")
		assert(vars.Version == 84)
	end)

	fw.it("leaves a mid-height anchor alone, having no grow that reproduces its old pin", function()
		local vars = {
			Version = 83,
			Modules = { FrameAuras = { Buffs = { Anchor = "LEFT", Grow = "LEFT" } } },
		}

		assert(migrator:UpgradeToVersion84(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.Grow == "LEFT")
		assert(vars.Version == 84)
	end)

	fw.it("leaves an anchor it does not recognise alone, the runtime falling back to another", function()
		local vars = {
			Version = 83,
			Modules = { FrameAuras = { Buffs = { Anchor = "TOPMIDDLE", Grow = "LEFT_UP" } } },
		}

		assert(migrator:UpgradeToVersion84(vars) == true)
		assert(vars.Modules.FrameAuras.Buffs.Grow == "LEFT_UP")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 82,
			Modules = { FrameAuras = { Buffs = { Anchor = "BOTTOMRIGHT", Grow = "LEFT" } } },
		}

		assert(migrator:UpgradeToVersion84(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.FrameAuras.Buffs.Grow == "LEFT", "and must swap nothing")
		assert(vars.Version == 82)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 83,
			Modules = { FrameAuras = { Buffs = { Anchor = "BOTTOMRIGHT", Grow = "LEFT" } } },
			Profiles = {
				Other = {
					Modules = { FrameAuras = { Debuffs = { Anchor = "BOTTOMLEFT", Grow = "RIGHT" } } },
				},
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 84, "the shipped version has to be past this step")
		assert(db.Profiles.Other.Modules.FrameAuras.Debuffs.Grow == "RIGHT_UP",
			"the login path has to reach step 84")
	end)
end)

fw.describe("Migrator - the v85 personal aura countdown switch", function()
	fw.it("turns the hide switch into the show one without changing what a group draws", function()
		local vars = {
			Version = 84,
			Modules = {
				PersonalAuras = {
					Groups = {
						{ Icons = { HideNumbers = true } },
						{ Icons = { Size = 32 } },
					},
				},
			},
			Profiles = {
				Plain = {
					Modules = { PersonalAuras = { Groups = { { Icons = { HideNumbers = true } } } } },
				},
			},
		}

		assert(migrator:UpgradeToVersion85(vars) == true)

		local groups = vars.Modules.PersonalAuras.Groups
		assert(groups[1].Icons.EnableNumbers == false, "a group that hid the countdown keeps it hidden")
		assert(groups[1].Icons.HideNumbers == nil, "and the old key goes")
		assert(groups[2].Icons.EnableNumbers == true, "a group that never touched it kept its countdown")
		assert(vars.Profiles.Plain.Modules.PersonalAuras.Groups[1].Icons.EnableNumbers == false,
			"a snapshot is converted the same way")
		assert(vars.Profiles.Plain.Modules.PersonalAuras.Groups[1].Icons.HideNumbers == nil)
		assert(vars.Version == 85)
	end)

	fw.it("leaves a group with no icons table alone", function()
		local vars = {
			Version = 84,
			Modules = { PersonalAuras = { Groups = { { Name = "Empty" } } } },
		}

		assert(migrator:UpgradeToVersion85(vars) == true)
		assert(vars.Modules.PersonalAuras.Groups[1].Icons == nil)
		assert(vars.Version == 85)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 83,
			Modules = { PersonalAuras = { Groups = { { Icons = { HideNumbers = true } } } } },
		}

		assert(migrator:UpgradeToVersion85(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.HideNumbers == true, "and must convert nothing")
		assert(vars.Version == 83)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 84,
			Modules = { PersonalAuras = { Groups = { { Icons = { HideNumbers = true } } } } },
			Profiles = {
				Other = {
					Modules = { PersonalAuras = { Groups = { { Icons = { HideNumbers = true } } } } },
				},
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 85, "the shipped version has to be past this step")
		assert(db.Profiles.Other.Modules.PersonalAuras.Groups[1].Icons.EnableNumbers == false,
			"the login path has to reach step 85")
	end)
end)

fw.describe("Migrator - the v86 personal aura swipe switch", function()
	fw.it("turns the hide switch into the show one without changing what a group draws", function()
		local vars = {
			Version = 85,
			Modules = {
				PersonalAuras = {
					Groups = {
						{ Icons = { HideSwipe = true } },
						{ Icons = { Size = 32 } },
					},
				},
			},
			Profiles = {
				Plain = {
					Modules = { PersonalAuras = { Groups = { { Icons = { HideSwipe = true } } } } },
				},
			},
		}

		assert(migrator:UpgradeToVersion86(vars) == true)

		local groups = vars.Modules.PersonalAuras.Groups
		assert(groups[1].Icons.EnableSwipe == false, "a group that hid the swipe keeps it hidden")
		assert(groups[1].Icons.HideSwipe == nil, "and the old key goes")
		assert(groups[2].Icons.EnableSwipe == true, "a group that never touched it kept its swipe")
		assert(vars.Profiles.Plain.Modules.PersonalAuras.Groups[1].Icons.EnableSwipe == false,
			"a snapshot is converted the same way")
		assert(vars.Profiles.Plain.Modules.PersonalAuras.Groups[1].Icons.HideSwipe == nil)
		assert(vars.Version == 86)
	end)

	fw.it("leaves a group with no icons table alone", function()
		local vars = {
			Version = 85,
			Modules = { PersonalAuras = { Groups = { { Name = "Empty" } } } },
		}

		assert(migrator:UpgradeToVersion86(vars) == true)
		assert(vars.Modules.PersonalAuras.Groups[1].Icons == nil)
		assert(vars.Version == 86)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 84,
			Modules = { PersonalAuras = { Groups = { { Icons = { HideSwipe = true } } } } },
		}

		assert(migrator:UpgradeToVersion86(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.PersonalAuras.Groups[1].Icons.HideSwipe == true, "and must convert nothing")
		assert(vars.Version == 84)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 85,
			Modules = { PersonalAuras = { Groups = { { Icons = { HideSwipe = true } } } } },
			Profiles = {
				Other = {
					Modules = { PersonalAuras = { Groups = { { Icons = { HideSwipe = true } } } } },
				},
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 86, "the shipped version has to be past this step")
		assert(db.Profiles.Other.Modules.PersonalAuras.Groups[1].Icons.EnableSwipe == false,
			"the login path has to reach step 86")
	end)
end)

fw.describe("Migrator - the v87 kick border switch", function()
	fw.it("puts back the border an old default had turned off", function()
		local vars = {
			Version = 86,
			Modules = { EnemyKickTracker = { Icons = { Border = false } } },
			Profiles = {
				Plain = { Modules = { EnemyKickTracker = { Icons = { Border = false } } } },
			},
		}

		assert(migrator:UpgradeToVersion87(vars) == true)

		assert(vars.Modules.EnemyKickTracker.Icons.Border == true, "the border everyone sees stays")
		assert(vars.Profiles.Plain.Modules.EnemyKickTracker.Icons.Border == true,
			"a snapshot is converted the same way")
		assert(vars.Version == 87)
	end)

	fw.it("leaves a db that never reached the module alone", function()
		local vars = { Version = 86, Modules = {} }

		assert(migrator:UpgradeToVersion87(vars) == true)
		assert(vars.Modules.EnemyKickTracker == nil)
		assert(vars.Version == 87)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = {
			Version = 85,
			Modules = { EnemyKickTracker = { Icons = { Border = false } } },
		}

		assert(migrator:UpgradeToVersion87(vars) == false, "wrong version must be rejected")
		assert(vars.Modules.EnemyKickTracker.Icons.Border == false, "and must convert nothing")
		assert(vars.Version == 85)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 86,
			Modules = { EnemyKickTracker = { Icons = { Border = false } } },
			Profiles = {
				Other = { Modules = { EnemyKickTracker = { Icons = { Border = false } } } },
			},
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 87, "the shipped version has to be past this step")
		assert(db.Profiles.Other.Modules.EnemyKickTracker.Icons.Border == true,
			"the login path has to reach step 87")
	end)
end)

fw.describe("Migrator - the v88 Frame Auras Enable in table", function()
	fw.it("adds the table to a snapshot that lacks it and leaves an existing one alone", function()
		local vars = {
			Version = 87,
			Modules = {},
			Profiles = {
				Old = { Modules = { FrameAuras = { Buffs = { Enabled = true } } } },
				New = { Modules = { FrameAuras = { Enabled = { Raid = false } } } },
			},
		}

		assert(migrator:UpgradeToVersion88(vars) == true)

		local added = vars.Profiles.Old.Modules.FrameAuras.Enabled

		assert(type(added) == "table", "the old snapshot gets a table")

		for _, key in ipairs({ "World", "Arena", "BattleGrounds", "Dungeons", "Raid" }) do
			assert(added[key] == true, key .. " starts on")
		end

		assert(vars.Profiles.New.Modules.FrameAuras.Enabled.Raid == false, "a stored table is untouched")
		assert(vars.Version == 88)
	end)

	fw.it("turns a legacy true cvar record into the value the old hand-back wrote", function()
		local vars = {
			Version = 87,
			Modules = {},
			FrameAuraCVars = { Buffs = true, Debuffs = false },
		}

		assert(migrator:UpgradeToVersion88(vars) == true)
		assert(vars.FrameAuraCVars.Buffs == "1", "a held row is owed the value one")
		assert(vars.FrameAuraCVars.Debuffs == false, "a side holding nothing is left alone")
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = { Version = 86, Modules = {}, FrameAuraCVars = { Buffs = true } }

		assert(migrator:UpgradeToVersion88(vars) == false, "wrong version must be rejected")
		assert(vars.FrameAuraCVars.Buffs == true, "and must convert nothing")
		assert(vars.Version == 86)
	end)

	fw.it("reaches a db logging in at the version before it", function()
		_G.MiniAurasDB = {
			Version = 87,
			Modules = {},
			FrameAuraCVars = { Buffs = true },
			Profiles = { Other = { Modules = { FrameAuras = { Buffs = { Enabled = true } } } } },
		}

		local db = migrator:GetAndUpgradeDb()

		assert(LATEST_VERSION >= 88, "the shipped version has to be past this step")
		assert(db.Profiles.Other.Modules.FrameAuras.Enabled ~= nil, "the login path has to reach step 88")
	end)
end)

fw.describe("Migrator - the v88 step on an imported payload", function()
	fw.it("adds the Enable in table to a payload carrying Modules at the top level", function()
		local payload = { Modules = { FrameAuras = { Buffs = { Enabled = true } } } }

		local applied = migrator:MigrateProfilePayload(payload, 87)

		assert(applied == true, "the payload migrates")
		assert(type(payload.Modules.FrameAuras.Enabled) == "table", "and gains the table")
		assert(payload.Modules.FrameAuras.Enabled.Raid == true, "all on")
	end)
end)

fw.describe("Migrator - the v89 Target & Focus move", function()
	---@param on boolean The old switch.
	local function Old(on)
		return {
			Modules = {
				FrameAuras = {
					Enabled = { World = true, Arena = false, BattleGrounds = true, Dungeons = true, Raid = true },
					TargetFocus = { Enabled = on, Size = 30, Buffs = { EnableNumbers = false } },
				},
			},
		}
	end

	fw.it("moves the settings and leaves no key behind", function()
		local vars = Old(true)
		vars.Version = 88

		assert(migrator:UpgradeToVersion89(vars) == true)

		local moved = vars.Modules.TargetFocusAuras

		fw.is_nil(vars.Modules.FrameAuras.TargetFocus, "no orphan")
		assert(moved.Size == 30 and moved.Buffs.EnableNumbers == false, "the settings came across")
		assert(moved.Enabled.World == true and moved.Enabled.Arena == false, "on where it could run")
		assert(vars.Version == 89)
	end)

	fw.it("stays off where the old switch was off", function()
		local vars = Old(false)
		vars.Version = 88

		migrator:UpgradeToVersion89(vars)

		assert(vars.Modules.TargetFocusAuras.Enabled.World == false)
	end)

	fw.it("moves every stored profile, including one that never held the part", function()
		local vars = { Version = 88, Modules = {}, Profiles = { Old = Old(true), Bare = { Modules = {} } } }

		migrator:UpgradeToVersion89(vars)

		assert(vars.Profiles.Old.Modules.TargetFocusAuras.Size == 30)
		fw.is_nil(vars.Profiles.Old.Modules.FrameAuras.TargetFocus)
		assert(vars.Profiles.Bare.Modules.TargetFocusAuras.Enabled.Raid == false, "the table is there to switch to")
		assert(vars.Profiles.Bare.Modules.TargetFocusAuras.Buffs.EnableNumbers == true)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = Old(true)
		vars.Version = 87

		assert(migrator:UpgradeToVersion89(vars) == false)
		assert(vars.Modules.FrameAuras.TargetFocus ~= nil, "and moves nothing")
	end)
end)

fw.describe("Migrator - the v89 step on an imported payload", function()
	fw.it("moves the settings in a payload carrying Modules at the top level", function()
		local payload = {
			Modules = { FrameAuras = { Enabled = { World = true }, TargetFocus = { Enabled = true, Size = 30 } } },
		}

		local applied = migrator:MigrateProfilePayload(payload, 88)

		assert(applied == true, "the payload migrates")
		assert(payload.Modules.TargetFocusAuras.Size == 30, "into the new module")
		assert(payload.Modules.TargetFocusAuras.Enabled.World == true, "still on where it was")
		fw.is_nil(payload.Modules.FrameAuras.TargetFocus, "no orphan")
	end)
end)

fw.describe("Migrator - the v90 Target & Focus filters", function()
	local FILTERS = { "Filtered", "ShortBuffsOnly", "MyBuffs", "MyDebuffs" }

	---@param maxIcons number
	local function Old(maxIcons)
		local options = { Enabled = { World = true }, Size = 30, MaxIcons = maxIcons }

		for _, key in ipairs(FILTERS) do
			options[key] = true
		end

		return { Modules = { TargetFocusAuras = options } }
	end

	---@param vars table
	local function AssertOpen(vars)
		for _, key in ipairs(FILTERS) do
			fw.eq(vars.Modules.TargetFocusAuras[key], false, key)
		end
	end

	fw.it("opens every filter and keeps the rest", function()
		local vars = Old(6)
		vars.Version = 89

		assert(migrator:UpgradeToVersion90(vars) == true)

		local options = vars.Modules.TargetFocusAuras

		AssertOpen(vars)
		fw.eq(options.MaxIcons, 16)
		assert(options.Enabled.World == true and options.Size == 30, "the player's own choices stay")
		fw.eq(vars.Version, 90)
	end)

	fw.it("never lowers the icon cap", function()
		local vars = Old(24)
		vars.Version = 89

		migrator:UpgradeToVersion90(vars)

		fw.eq(vars.Modules.TargetFocusAuras.MaxIcons, 24)
	end)

	fw.it("reaches every stored profile and passes over one without the module", function()
		local vars = { Version = 89, Modules = {}, Profiles = { Old = Old(6), Bare = { Modules = {} } } }

		migrator:UpgradeToVersion90(vars)

		AssertOpen(vars.Profiles.Old)
		fw.is_nil(vars.Profiles.Bare.Modules.TargetFocusAuras)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = Old(6)
		vars.Version = 88

		assert(migrator:UpgradeToVersion90(vars) == false)
		assert(vars.Modules.TargetFocusAuras.Filtered == true, "and changes nothing")
	end)

	fw.it("opens them for a tester logging in on 89", function()
		local saved = Old(6)
		saved.Version = 89
		_G.MiniAurasDB = saved

		local db = migrator:GetAndUpgradeDb()

		AssertOpen(db)
		assert(db.Modules.TargetFocusAuras.Enabled.World == true, "still switched on")
	end)
end)

fw.describe("Migrator - the v91 Target & Focus spell list", function()
	---@param disabled number
	---@param custom number
	local function Old(disabled, custom)
		return {
			Modules = {
				FrameAuras = { Spells = { Disabled = { [disabled] = true }, Custom = { [custom] = true } } },
				TargetFocusAuras = { Size = 30 },
			},
		}
	end

	---@param vars table
	---@param disabled number
	---@param custom number
	local function AssertCopied(vars, disabled, custom)
		local from = vars.Modules.FrameAuras.Spells
		local to = vars.Modules.TargetFocusAuras.Spells

		fw.eq(to.Disabled[disabled], true, "the opt-out came across")
		fw.eq(to.Custom[custom], true, "and the hand-added spell")
		fw.eq(from.Disabled[disabled], true, "Frame Auras keeps its own")
		fw.eq(from.Custom[custom], true)
		assert(to ~= from and to.Disabled ~= from.Disabled and to.Custom ~= from.Custom, "nothing is shared")
	end

	---@param vars table
	local function AssertEmpty(vars)
		local to = vars.Modules.TargetFocusAuras.Spells

		fw.is_nil(next(to.Disabled))
		fw.is_nil(next(to.Custom))
	end

	fw.it("copies the list the rows were reading", function()
		local vars = Old(774, 555)
		vars.Version = 90

		assert(migrator:UpgradeToVersion91(vars) == true)

		AssertCopied(vars, 774, 555)
		fw.eq(vars.Modules.TargetFocusAuras.Size, 30, "the other settings stay")
		fw.eq(vars.Version, 91)
	end)

	fw.it("gives every stored profile a copy of its own list", function()
		local vars = Old(1, 2)
		vars.Version = 90
		vars.Profiles = { A = Old(3, 4), B = Old(5, 6) }

		migrator:UpgradeToVersion91(vars)

		AssertCopied(vars, 1, 2)
		AssertCopied(vars.Profiles.A, 3, 4)
		AssertCopied(vars.Profiles.B, 5, 6)
		fw.is_nil(vars.Profiles.A.Modules.TargetFocusAuras.Spells.Disabled[1], "not the live one")
	end)

	fw.it("keeps the list of a profile that never held the module", function()
		local old = Old(3, 4)
		old.Modules.TargetFocusAuras = nil
		local vars = { Version = 90, Modules = {}, Profiles = { Old = old } }

		migrator:UpgradeToVersion91(vars)

		AssertCopied(old, 3, 4)
	end)

	fw.it("starts on an empty list where Frame Auras has none to copy", function()
		local profiles = {
			Bare = { Modules = {} },
			Broken = { Modules = { FrameAuras = "x", TargetFocusAuras = false } },
			NoList = { Modules = { FrameAuras = {}, TargetFocusAuras = {} } },
			BadMaps = { Modules = { FrameAuras = { Spells = { Disabled = 1 } }, TargetFocusAuras = {} } },
			NoModules = {},
			NotATable = "x",
		}
		local vars = { Version = 90, Profiles = profiles }

		assert(migrator:UpgradeToVersion91(vars) == true)

		for _, name in ipairs({ "Bare", "Broken", "NoList", "BadMaps" }) do
			AssertEmpty(profiles[name])
		end

		fw.is_nil(profiles.NoModules.Modules)
	end)

	fw.it("refuses to run against the wrong source version", function()
		local vars = Old(1, 2)
		vars.Version = 89

		assert(migrator:UpgradeToVersion91(vars) == false)
		fw.is_nil(vars.Modules.TargetFocusAuras.Spells, "and copies nothing")
	end)

	fw.it("copies the list on login, before the defaults can fill in an empty one", function()
		local saved = Old(774, 555)
		saved.Version = 90
		saved.Profiles = { Other = Old(3, 4) }
		_G.MiniAurasDB = saved

		local db = migrator:GetAndUpgradeDb()

		AssertCopied(db, 774, 555)
		AssertCopied(db.Profiles.Other, 3, 4)
	end)

	fw.it("copies the list in an imported payload", function()
		local payload = Old(774, 555)

		assert(migrator:MigrateProfilePayload(payload, 90) == true)
		AssertCopied(payload, 774, 555)
	end)
end)

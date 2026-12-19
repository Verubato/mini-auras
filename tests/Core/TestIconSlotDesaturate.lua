-- Swipe hiding and desaturation on an IconSlotContainer slot, and the Trinkets options that
-- feed them. The mock cooldown never shows itself, so a test says when the cooldown is running.

local fw = require("Framework")
local moduleEnv = require("ModuleEnv")

local env = moduleEnv.build()
local db = env.db
local wowEx = env.addon.Utils.WoWEx
local iconSlotContainer = env.addon.Core.IconSlotContainer

_G.C_PvP.GetArenaCrowdControlDuration = function()
	return nil
end

env.inInstance = true
env.instanceType = "arena"
env.invalidateWorldState()
env.setModuleEnabled("Trinkets", true)

env.loadModule("src/Core/Trinkets/TrinketsTracker.lua")
env.addon.Core.TrinketsTracker:Init()
env.loadModule("src/Modules/Trinkets/Display.lua")
env.loadModule("src/Modules/Trinkets/Module.lua")

local trinkets = env.addon.Modules.TrinketsModule
local containers = {}
local realNew = iconSlotContainer.New

iconSlotContainer.New = function(self, ...)
	local container = realNew(self, ...)
	containers[#containers + 1] = container

	return container
end

trinkets:Init()
env.addUnitFrame("party1", "TrinketSwipeAnchor")

local ICON = 134400

local function Duration()
	return wowEx:CreateDuration(GetTime(), 60)
end

---A slot whose cooldown is running, as the client shows it once it has been given a duration.
local function RunningSlot(options)
	local container = iconSlotContainer:New(_G.UIParent, 1, 30, 2, "DesaturateTest")

	container:SetSlot(1, { Texture = ICON })
	container.Slots[1].Container.Cooldown:Show()

	options.Texture = ICON
	options.DurationObject = Duration()
	container:SetSlot(1, options)

	return container, container.Slots[1].Container
end

local function SwipeDrawn(layer)
	return layer.Cooldown._lastArgs.SetDrawSwipe[1]
end

fw.describe("IconSlotContainer - desaturating on cooldown", function()
	fw.before_each(function()
		db.DisableSwipe = false
	end)

	fw.it("greys the icon while the cooldown runs", function()
		local _, layer = RunningSlot({ Desaturate = true })

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], true, "grey while on cooldown")
	end)

	-- A nil answer comes out as false if the code falls back on it, which a stand-in secret cannot
	-- show.
	fw.it("hands the cooldown's answer over untested, since it is secret in an arena", function()
		local container, layer = RunningSlot({ Desaturate = true })

		layer.Cooldown.IsShown = function()
			return nil
		end

		container:SetSlot(1, { Texture = ICON, DurationObject = Duration(), Desaturate = true })

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], nil, "the answer arrives as it was given")
	end)

	fw.it("leaves the icon alone without the option", function()
		local _, layer = RunningSlot({})

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], false, "colour when not asked for")
	end)

	fw.it("colours the icon again when the cooldown ends by itself", function()
		local _, layer = RunningSlot({ Desaturate = true })

		layer.Cooldown:GetScript("OnCooldownDone")(layer.Cooldown)

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], false, "colour again with no further SetSlot")
	end)

	fw.it("does not leave a reused slot grey", function()
		local container, layer = RunningSlot({ Desaturate = true })

		container:SetSlot(1, { Texture = ICON, DurationObject = Duration() })

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], false, "the second use never asked for grey")
	end)

	fw.it("clears the grey when the slot is cleared", function()
		local container, layer = RunningSlot({ Desaturate = true })

		container:ClearSlot(1)

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], false, "an emptied slot is not grey")
	end)
end)

fw.describe("IconSlotContainer - hiding the swipe", function()
	fw.before_each(function()
		db.DisableSwipe = false
	end)

	fw.it("draws the swipe by default", function()
		local _, layer = RunningSlot({})

		fw.eq(SwipeDrawn(layer), true, "swipe on")
	end)

	fw.it("drops the swipe for a slot that asks", function()
		local _, layer = RunningSlot({ HideSwipe = true })

		fw.eq(SwipeDrawn(layer), false, "swipe off")
	end)

	fw.it("keeps the global setting winning when the slot does not ask", function()
		db.DisableSwipe = true

		local _, layer = RunningSlot({ HideSwipe = false })

		fw.eq(SwipeDrawn(layer), false, "global off still wins")
	end)
end)

fw.describe("Trinkets - the swipe and grey options", function()
	fw.before_each(function()
		db.DisableSwipe = false
	end)

	local function TrinketLayer()
		trinkets:Refresh()

		return containers[#containers].Slots[1].Container
	end

	fw.it("hands the swipe option to the slot", function()
		db.Modules.Trinkets.Icons.HideSwipe = true

		fw.eq(SwipeDrawn(TrinketLayer()), false, "no swipe on the trinket")

		db.Modules.Trinkets.Icons.HideSwipe = false

		fw.eq(SwipeDrawn(TrinketLayer()), true, "and back on when the option is off")
	end)

	fw.it("hands the grey option to the slot", function()
		db.Modules.Trinkets.Icons.Desaturate = true

		local layer = TrinketLayer()
		layer.Cooldown:Show()
		trinkets:Refresh()

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], true, "grey while the trinket is on cooldown")

		db.Modules.Trinkets.Icons.Desaturate = false
		trinkets:Refresh()

		fw.eq(layer.Icon._lastArgs.SetDesaturated[1], false, "colour again once the option is off")
	end)
end)

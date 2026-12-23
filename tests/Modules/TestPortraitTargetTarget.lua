-- The target of target portrait, whose occupant changes without the player changing target.

local fw = require("Framework")
local acm = require("AuraContainerMock")
local moduleEnv = require("ModuleEnv")

local UNIT = "targettarget"
local PORTRAIT_SIZE = 37
local HOST_GLOBALS = {
	"PlayerFrame", "TargetFrame", "FocusFrame", "PetFrame", "TargetFrameToT",
	"ElvUF_TargetTarget", "EllesmereUIUnitFrames_TargetTarget", "SUFUnittargettarget", "MSUF_UnitFrames",
}

---@param name string
---@return table frame
---@return table portrait
local function NewUnitFrame(name)
	local frame = acm.NewFrame("Frame", name)
	frame:SetFrameLevel(505)
	local portrait = acm.NewFrame("Frame", name .. "Portrait", frame)
	portrait:SetSize(PORTRAIT_SIZE, PORTRAIT_SIZE)
	portrait:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)

	return frame, portrait
end

---@param test fun(world: table)
---@return fun()
local function InWorld(test)
	return function()
		local saved = {}

		for _, name in ipairs(HOST_GLOBALS) do
			saved[name] = _G[name]
			_G[name] = nil
		end

		local env = moduleEnv.build()
		env.setModuleEnabled("Portrait", true)

		local ok, err = pcall(test, { Env = env, Options = env.db.Modules.Portrait })

		-- Leaves nothing listening for the test files that follow.
		if env.addon.Modules.PortraitModule then
			env.setModuleEnabled("Portrait", false)
			env.addon.Modules.PortraitModule:Refresh()
		end

		for _, name in ipairs(HOST_GLOBALS) do
			_G[name] = saved[name]
		end

		if not ok then
			error(err, 0)
		end
	end
end

---@param world table
---@param on boolean?
local function Start(world, on)
	world.Options.Units.TargetTarget = on

	for _, name in ipairs({ "Observer", "Display", "Anchors", "Module" }) do
		world.Env.loadModule("src/Modules/Portrait/" .. name .. ".lua")
	end

	world.Module = world.Env.addon.Modules.PortraitModule
	world.Module:Init()
	world.Module:Refresh()
end

---@param world table
local function AddBlizzardFrame(world)
	local frame, portrait = NewUnitFrame("TargetFrameToT")
	frame.portrait = portrait
	frame.PortraitMask = frame:CreateMaskTexture()
	_G.TargetFrameToT = frame
	world.Frame, world.Portrait = frame, portrait
end

---@param world table
---@return table? container
local function ContainerOf(world)
	for _, container in ipairs(world.Module:GetContainers()) do
		if container.AuraUnit == UNIT then
			return container
		end
	end
end

---Counts how often the unit's icons are asked to re-read.
---@param world table
---@return fun(): number
local function CountRefreshes(world)
	local count = 0

	for _, display in ipairs(ContainerOf(world).AuraDisplay.Displays) do
		display.RequestRefresh = function()
			count = count + 1
		end
	end

	return function()
		local seen = count
		count = 0

		return seen
	end
end

---@param event string
---@return table? frame the frame listening to an event for the target of target.
local function ListenerFor(event)
	for _, frame in ipairs(acm.frames) do
		if frame._events and frame._events.UNIT_TARGET and frame._events[event] then
			return frame
		end
	end
end

fw.describe("Portrait - target of target", function()
	fw.it("ships off, and a missing switch reads as off", InWorld(function(world)
		assert(world.Env.addon.Config.Defaults.Modules.Portrait.Units.TargetTarget == false, "off by default")

		AddBlizzardFrame(world)
		Start(world, nil)
		assert(ContainerOf(world) == nil, "nothing built for a missing switch")
		assert(ListenerFor("UNIT_TARGET") == nil, "and nothing listening")

		world.Options.Units = nil
		world.Module:Refresh()
		assert(ContainerOf(world) == nil, "nor for a profile with no switches at all")
	end))

	fw.it("covers the small portrait without moving it", InWorld(function(world)
		AddBlizzardFrame(world)
		Start(world, true)

		local container = assert(ContainerOf(world), "the portrait has icons")

		assert(world.Portrait:GetParent() == world.Frame, "the portrait stays in its frame")
		assert(container.Frame:GetParent() == world.Frame, "the icons hide with the frame")
		assert(container.Size == PORTRAIT_SIZE - 4, "the icon fits inside the border art")
		assert(#container.AuraDisplay.Displays == 5, "one layer for each category")

		for _, display in ipairs(container.AuraDisplay.Displays) do
			assert(display.Frame:GetUnit() == UNIT, "tracking its own unit")
			assert(display.Frame:GetFrameLevel() > world.Frame:GetFrameLevel(), "above the unit frame")
		end
	end))

	fw.it("re-reads when the target changes and when the target picks a new target", InWorld(function(world)
		AddBlizzardFrame(world)
		Start(world, true)

		local refreshes = CountRefreshes(world)

		for _, event in ipairs({ "PLAYER_TARGET_CHANGED", "UNIT_TARGET" }) do
			local listener = assert(ListenerFor(event), event .. " is not registered")
			listener:TriggerEvent(event)
			assert(refreshes() == 5, event .. " re-reads every layer once")
		end

		assert(ListenerFor("UNIT_TARGET")._eventUnits.UNIT_TARGET[1] == "target",
			"only the target's own target matters")
	end))

	fw.it("stops listening once it is off, and starts again", InWorld(function(world)
		AddBlizzardFrame(world)
		Start(world, true)

		world.Options.Units.TargetTarget = false
		world.Module:Refresh()
		assert(ListenerFor("UNIT_TARGET") == nil, "still listening while off")
		assert(ContainerOf(world) == nil, "still rendering while off")

		world.Options.Units.TargetTarget = true
		world.Module:Refresh()
		assert(ListenerFor("UNIT_TARGET"), "listening again")
		assert(ContainerOf(world), "rendering again")
	end))

	fw.it("keeps hearing target changes with the target portrait off", InWorld(function(world)
		AddBlizzardFrame(world)
		Start(world, true)

		world.Options.Units.Target = false
		world.Module:Refresh()

		assert(ListenerFor("PLAYER_TARGET_CHANGED"), "the target's switch took the event away")
	end))

	fw.it("shows the preview", InWorld(function(world)
		AddBlizzardFrame(world)
		Start(world, true)

		world.Module:StartTesting()
		assert(ContainerOf(world).Slots[1].IsUsed, "the preview fills the slot")
	end))

	fw.it("subscribes to no interrupts, as only the target and focus show them", InWorld(function(world)
		AddBlizzardFrame(world)
		Start(world, true)

		assert(world.Env.fireKick(UNIT) == 0, "a kick subscription was made")
	end))
end)

fw.describe("Portrait - target of target on other unit frames", function()
	---Attaches third-party frames the way the first Refresh in the world does.
	---@param world table
	---@return table? container
	local function Attach(world)
		Start(world, true)

		return ContainerOf(world)
	end

	fw.it("finds every frame that has a target of target portrait", function()
		local providers = {
			ElvUF_TargetTarget = function(frame, portrait)
				frame.Portrait = portrait
				_G.ElvUF_TargetTarget = frame
			end,
			EllesmereUIUnitFrames_TargetTarget = function(frame, portrait)
				frame.Portrait = { backdrop = portrait }
				_G.EllesmereUIUnitFrames_TargetTarget = frame
			end,
			SUFUnittargettarget = function(frame, portrait)
				frame.portrait = portrait
				_G.SUFUnittargettarget = frame
			end,
			MSUF_UnitFrames = function(frame, portrait)
				frame.portrait = portrait
				_G.MSUF_UnitFrames = { [UNIT] = frame }
			end,
		}

		for name, install in pairs(providers) do
			InWorld(function(world)
				local frame, portrait = NewUnitFrame(name)
				install(frame, portrait)

				local container = assert(Attach(world), name .. ": no icons on its portrait")
				assert(container.Frame:GetParent() == frame, name .. ": the icons hide with the frame")
			end)()
		end
	end)

	fw.it("leaves a hidden portrait alone where its slot sits over the health bar", InWorld(function(world)
		local frame, portrait = NewUnitFrame("EllesmereUIUnitFrames_TargetTarget")
		frame.Portrait = { backdrop = portrait }
		portrait:Hide()
		_G.EllesmereUIUnitFrames_TargetTarget = frame

		assert(Attach(world) == nil, "icons were put over the health bar")
	end))

	fw.it("leaves a portrait switched off in the other addon alone", InWorld(function(world)
		local frame, portrait = NewUnitFrame("ElvUF_TargetTarget")
		frame.Portrait = portrait
		portrait:Hide()
		_G.ElvUF_TargetTarget = frame

		assert(Attach(world) == nil, "icons were put on a hidden portrait")
	end))
end)

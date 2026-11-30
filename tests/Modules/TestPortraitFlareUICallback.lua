-- FlareUI portraits driven by the provider's portrait callback.

local fw = require("Framework")
local acm = require("AuraContainerMock")
local moduleEnv = require("ModuleEnv")
local wow = require("WowApi")

local env = moduleEnv.build()

env.setModuleEnabled("Portrait", true)

-- Frames left behind by an earlier test file would attach alongside these.
_G.PlayerFrame = nil
_G.TargetFrame = nil
_G.FocusFrame = nil
_G.PetFrame = nil
_G.EllesmereUIUnitFrames_Target = nil
_G.EllesmereUIUnitFrames_Focus = nil

local OWNER = "MiniAuras"

---@param name string
---@return table frame
local function newFrame(name)
	local frame = acm.NewFrame("Frame", name)
	_G[name] = frame
	return frame
end

---@param frame table
---@return table portrait
local function newPortrait(frame)
	local portrait = acm.NewFrame("Frame", nil, frame)
	portrait:SetSize(50, 50)
	portrait:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)
	return portrait
end

local targetFrame = newFrame("FlareUI_UF_Target")
local focusFrame = newFrame("FlareUI_UF_Focus")
local playerFrame = newFrame("FlareUI_UF_Player")

local targetPortrait = newPortrait(targetFrame)
local ringMask = targetFrame:CreateMaskTexture()
ringMask:SetTexture("tex:ring_mask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")

-- Focus has no portrait at login and gains one later.
local focusPortrait = newPortrait(focusFrame)

local frames = { player = playerFrame, target = targetFrame, focus = focusFrame }
local shown = {
	target = { Portrait = targetPortrait, Mask = ringMask },
}

local callbacks = {}
local registerCalls = 0
local getFrameCalls = 0

_G.FlareUI_UnitFramesAPI = {
	version = 1,
	GetFrame = function(_, unit)
		getFrameCalls = getFrameCalls + 1
		return frames[unit]
	end,
	GetPortrait = function(_, unit)
		local entry = shown[unit]
		if entry then
			return entry.Portrait, entry.Mask
		end
	end,
	RegisterCallback = function(_, owner, fn)
		registerCalls = registerCalls + 1
		callbacks[owner] = fn
	end,
	UnregisterCallback = function(_, owner)
		callbacks[owner] = nil
	end,
}

env.loadModule("src/Modules/Portrait/Observer.lua")
env.loadModule("src/Modules/Portrait/Display.lua")
env.loadModule("src/Modules/Portrait/Anchors.lua")
env.loadModule("src/Modules/Portrait/Module.lua")
local module = env.addon.Modules.PortraitModule
local display = env.addon.Modules.Portrait.Display
local observer = env.addon.Modules.Portrait.Observer

-- The kick each container was last drawn with.
local kickRenders = {}
local kickSlot = env.addon.Core.KickSlot
local realKickRender = kickSlot.Render
kickSlot.Render = function(self, container, kickEntry, ...)
	kickRenders[container] = kickEntry or false
	return realKickRender(self, container, kickEntry, ...)
end

local createCalls = 0
local realCreateContainer = display.CreateContainer
display.CreateContainer = function(...)
	createCalls = createCalls + 1
	return realCreateContainer(...)
end

module:Init()
module:Refresh()

local function containerFor(unit)
	for _, container in ipairs(module:GetContainers()) do
		if container.AuraUnit == unit then
			return container
		end
	end
end

---Reports a portrait change the way the provider does, keeping GetPortrait in step.
local function fire(unit, portrait, mask)
	shown[unit] = portrait and { Portrait = portrait, Mask = mask } or nil
	callbacks[OWNER](unit, portrait, mask)
end

---@param container table
---@param mask table?
local function assertMask(container, mask)
	for _, auraDisplay in ipairs(container.AuraDisplay.Displays) do
		assert(auraDisplay.IconMask == mask, "display mask is " .. tostring(auraDisplay.IconMask))
	end
end

---@param container table
local function assertLive(container)
	for _, auraDisplay in ipairs(container.AuraDisplay.Displays) do
		assert(auraDisplay.Enabled == true, "an aura display was left switched off")
	end
end

fw.describe("Portrait FlareUI callback - registration", function()
	fw.it("registers one callback however many units and refreshes there are", function()
		module:Refresh()
		module:Refresh()
		assert(registerCalls == 1, "registered " .. registerCalls .. " times")
		assert(type(callbacks[OWNER]) == "function", "the callback is registered under the addon's name")
	end)

	fw.it("attaches the portrait showing at registration", function()
		local target = assert(containerFor("target"), "no container for target")
		assertMask(target, ringMask)
	end)
end)

fw.describe("Portrait FlareUI callback - portrait changes", function()
	local firstContainer

	fw.it("takes the icons off when the portrait hides", function()
		firstContainer = containerFor("target")
		fire("target", nil, nil)
		assert(containerFor("target") == nil, "a hidden portrait keeps no icons")
	end)

	fw.it("puts the same icons back when the portrait shows again", function()
		fire("target", targetPortrait, ringMask)
		local target = assert(containerFor("target"), "the portrait came back")
		assert(target == firstContainer, "the same portrait and mask reuse their container")
		assertMask(target, ringMask)
		assertLive(target)
	end)

	fw.it("drops the mask and keeps the inset when the ring turns square", function()
		local ringContainer = containerFor("target")
		fire("target", targetPortrait, nil)

		local square = assert(containerFor("target"), "the square portrait has icons")
		assert(square ~= ringContainer, "the square shape has its own container")
		assertMask(square, nil)
		assertLive(square)
		assert(square.Frame._points[1].point == "TOPLEFT", "a square portrait keeps the 2px inset")
		assert(#module:GetContainers() == 1, "only one target container renders")
	end)

	fw.it("puts the mask back and covers the portrait when the square turns round", function()
		fire("target", targetPortrait, ringMask)

		local ring = assert(containerFor("target"), "the ring portrait has icons")
		assertMask(ring, ringMask)
		local points = ring.Frame._points
		assert(#points == 1 and points[1].point == "ALL", "a ring portrait is covered exactly")
		assert(#module:GetContainers() == 1, "only one target container renders")
	end)

	fw.it("attaches a portrait that first shows after login", function()
		assert(containerFor("focus") == nil, "focus had no portrait at login")
		fire("focus", focusPortrait, nil)

		local focus = assert(containerFor("focus"), "the late portrait has icons")
		assert(focus.Frame._points[1].relativeTo == focusPortrait, "anchored to the new portrait")
	end)

	fw.it("follows a portrait that changes size", function()
		focusPortrait:SetSize(70, 80)
		fire("focus", focusPortrait, nil)

		local size = containerFor("focus").Size
		assert(size == 66, "the icon follows the short side less the inset, got " .. tostring(size))
	end)
end)

fw.describe("Portrait FlareUI callback - kick lockout", function()
	local KICK = { Texture = "tex:kick", DurationObject = {}, StartTime = 0, Duration = 3 }
	local ringContainer

	fw.it("draws no kick on icons that are off", function()
		ringContainer = containerFor("target")
		fire("target", nil, nil)

		env.kicks.target = KICK
		wipe(kickRenders)
		observer:FireUnitUpdate("target")

		assert(next(kickRenders) == nil, "a kick was drawn on a detached container")
	end)

	fw.it("draws a kick still running when the icons come back", function()
		fire("target", targetPortrait, ringMask)

		assert(containerFor("target") == ringContainer, "fixture: the ring container is back")
		assert(kickRenders[ringContainer] == KICK, "the running kick shows on the returned icons")

		env.kicks.target = nil
		observer:FireUnitUpdate("target")
	end)
end)

fw.describe("Portrait FlareUI callback - unit switched off", function()
	fw.it("takes up a portrait reported while the unit was off once it is back on", function()
		env.db.Modules.Portrait.Units.Focus = false
		module:Refresh()
		assert(containerFor("focus") == nil, "fixture: focus is off")

		local laterPortrait = newPortrait(focusFrame)
		fire("focus", laterPortrait, nil)
		assert(containerFor("focus") == nil, "a switched-off unit shows nothing")

		env.db.Modules.Portrait.Units.Focus = true
		module:Refresh()

		local focus = assert(containerFor("focus"), "focus is back on")
		assert(focus.Frame._points[1].relativeTo == laterPortrait, "anchored to the portrait reported while off")
	end)
end)

fw.describe("Portrait FlareUI callback - secret size", function()
	fw.it("builds nothing until the portrait's size can be read", function()
		local portrait = newPortrait(playerFrame)
		local realGetWidth = portrait.GetWidth
		local secretWidth = wow.markSecret({})
		portrait.GetWidth = function()
			return secretWidth
		end

		local before = createCalls
		fire("player", portrait, nil)
		fire("player", portrait, nil)
		module:Refresh()
		assert(createCalls == before, "built " .. (createCalls - before) .. " containers it could not size")
		assert(containerFor("player") == nil, "no icons on an unreadable portrait")

		portrait.GetWidth = realGetWidth
		fire("player", portrait, nil)
		assert(createCalls == before + 1, "built once the size could be read")
		assert(containerFor("player"), "icons once the size can be read")

		fire("player", nil, nil)
	end)
end)

fw.describe("Portrait FlareUI callback - module off", function()
	fw.it("unregisters and ignores a late callback while the module is off", function()
		local callback = callbacks[OWNER]
		env.setModuleEnabled("Portrait", false)
		module:Refresh()

		assert(callbacks[OWNER] == nil, "the callback is unregistered")
		assert(#module:GetContainers() == 0, "nothing renders while off")

		local before = getFrameCalls
		callback("player", newPortrait(playerFrame), nil)
		assert(getFrameCalls == before, "a disabled module built nothing")
		assert(#module:GetContainers() == 0, "nothing renders while off")
	end)

	fw.it("registers again and restores the icons when switched back on", function()
		env.setModuleEnabled("Portrait", true)
		module:Refresh()

		assert(type(callbacks[OWNER]) == "function", "the callback is registered again")
		assert(containerFor("target") and containerFor("focus"), "target and focus icons are back")
		assert(containerFor("player") == nil, "the ignored player portrait was never attached")
	end)

	fw.it("no misuse was reported anywhere in the module's lifecycle", function()
		assert(#env.notifications == 0, "unexpected warnings: " .. table.concat(env.notifications, "; "))
	end)
end)

_G.FlareUI_UnitFramesAPI = nil

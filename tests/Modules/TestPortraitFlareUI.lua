-- FlareUI portraits through the attach-once path, taken by versions without the portrait callback.

local fw = require("Framework")
local acm = require("AuraContainerMock")
local moduleEnv = require("ModuleEnv")

local env = moduleEnv.build()

env.setModuleEnabled("Portrait", true)

-- Frames left behind by an earlier test file would attach alongside these.
_G.PlayerFrame = nil
_G.TargetFrame = nil
_G.FocusFrame = nil
_G.PetFrame = nil
_G.EllesmereUIUnitFrames_Target = nil
_G.EllesmereUIUnitFrames_Focus = nil

local RING_MASK = "tex:ring_mask"

---@param name string
---@param hasMask boolean
---@return table frame
---@return table portrait
---@return table? mask
local function newFlareFrame(name, hasMask)
	local frame = acm.NewFrame("Frame", name)
	local portrait = acm.NewFrame("Frame", name .. "Portrait", frame)
	portrait:SetSize(50, 50)
	portrait:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)

	local mask
	if hasMask then
		mask = frame:CreateMaskTexture()
		mask:SetTexture(RING_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	end

	_G[name] = frame
	return frame, portrait, mask
end

local targetFrame, targetPortrait, targetMask = newFlareFrame("FlareUI_UF_Target", true)
local focusFrame, focusPortrait = newFlareFrame("FlareUI_UF_Focus", false)
-- The player frame shows no portrait, so the API hands back nil for it.
local playerFrame = newFlareFrame("FlareUI_UF_Player", false)

local byUnit = {
	player = { Frame = playerFrame },
	target = { Frame = targetFrame, Portrait = targetPortrait, Mask = targetMask },
	focus = { Frame = focusFrame, Portrait = focusPortrait },
}

_G.FlareUI_UnitFramesAPI = {
	version = 1,
	GetFrame = function(_, unit)
		return byUnit[unit] and byUnit[unit].Frame
	end,
	GetPortrait = function(_, unit)
		local entry = byUnit[unit]
		if entry then
			return entry.Portrait, entry.Mask
		end
	end,
}

env.loadModule("src/Modules/Portrait/Observer.lua")
env.loadModule("src/Modules/Portrait/Display.lua")
env.loadModule("src/Modules/Portrait/Anchors.lua")
env.loadModule("src/Modules/Portrait/Module.lua")
local module = env.addon.Modules.PortraitModule

module:Init()
module:Refresh()

local function containerFor(unit)
	for _, container in ipairs(module:GetContainers()) do
		if container.AuraUnit == unit then
			return container
		end
	end
end

fw.describe("Portrait FlareUI - attach", function()
	fw.it("covers the portrait the API hands back", function()
		local target = assert(containerFor("target"), "no container for target")
		local points = target.Frame._points
		assert(#points == 1 and points[1].point == "ALL" and points[1].relativeTo == targetPortrait,
			"a masked portrait is covered exactly")
	end)

	fw.it("insets a square portrait like the other providers", function()
		local focus = assert(containerFor("focus"), "no container for focus")
		assert(focus.Frame._points[1].relativeTo == focusPortrait, "anchored to the focus portrait")
		assert(focus.Frame._points[1].point == "TOPLEFT", "a square portrait keeps the 2px inset")
	end)

	fw.it("skips a unit whose portrait is not showing", function()
		assert(containerFor("player") == nil, "no portrait, so nothing to attach to")
	end)

	fw.it("sits above the portrait", function()
		local target = containerFor("target")
		assert(target.Frame:GetFrameLevel() == targetPortrait:GetFrameLevel() + 10,
			"container clears the portrait by ten levels")
	end)
end)

fw.describe("Portrait FlareUI - ring mask", function()
	fw.it("threads the ring mask onto every category display", function()
		for _, display in ipairs(containerFor("target").AuraDisplay.Displays) do
			assert(display.IconMask == targetMask, "every category display carries the ring mask")
		end
	end)

	fw.it("leaves a square portrait unmasked", function()
		for _, display in ipairs(containerFor("focus").AuraDisplay.Displays) do
			assert(display.IconMask == nil, "no mask, so none is threaded onto the display")
		end
	end)

	fw.it("clips the kick icon to the ring mask", function()
		module:StartTesting()

		local applied = containerFor("target").Slots[1].Container.Icon._lastArgs.AddMaskTexture
		assert(applied and applied[1] == targetMask, "the kick icon picks up the ring mask")

		local focusIcon = containerFor("focus").Slots[1].Container.Icon
		assert(focusIcon._lastArgs.AddMaskTexture == nil, "the square portrait's kick icon stays unmasked")

		module:StopTesting()
	end)

	fw.it("no misuse was reported anywhere in the module's lifecycle", function()
		assert(#env.notifications == 0, "unexpected warnings: " .. table.concat(env.notifications, "; "))
	end)
end)

fw.describe("Portrait FlareUI - container resize", function()
	local focus

	local function resizeTo(width, height)
		focus.Frame:SetSize(width, height)
		focus.Frame._scripts.OnSizeChanged(focus.Frame, width, height)
	end

	fw.it("starts at the portrait less the inset", function()
		focus = assert(containerFor("focus"), "no container for focus")
		assert(focus.Size == 46, "icon starts at 46, got " .. tostring(focus.Size))
	end)

	fw.it("resizes the kick icon and every aura display to the container's short side", function()
		resizeTo(56, 66)

		assert(focus.Size == 56, "kick icon follows the short side, got " .. tostring(focus.Size))
		for _, display in ipairs(focus.AuraDisplay.Displays) do
			assert(display.PendingSize == 56, "aura icon follows the short side, got " .. tostring(display.PendingSize))
		end
	end)

	fw.it("does no work when the size has not changed", function()
		local calls = 0
		local display = focus.AuraDisplay.Displays[1]
		local setIconSize = display.SetIconSize
		display.SetIconSize = function(...)
			calls = calls + 1
			return setIconSize(...)
		end

		resizeTo(56, 66)
		display.SetIconSize = setIconSize

		assert(calls == 0, "an unchanged size reached the display " .. calls .. " times")
	end)

	fw.it("keeps a used kick slot stretched over the portrait after a resize", function()
		focus:SetSlot(1, { Texture = "tex:kick", DurationObject = {}, Alpha = true })
		resizeTo(40, 40)

		-- The mock appends a point where the client replaces them all, so the last one decides.
		local points = focus.Slots[1].Frame._points
		local last = points[#points]
		assert(last.point == "ALL" and last.relativeTo == focusPortrait,
			"the slot frame was re-centred instead of covering the portrait")
	end)
end)

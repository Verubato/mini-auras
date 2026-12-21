-- ElvUI's group buttons are shown by a state driver, which can run after the roster refresh has
-- already walked the frames. These hooks are what makes the modules look again.

local fw = require("Framework")
local wow = require("WowApi")
wow.setup()

local addon = {
	Utils = {},
	Core = {},
	Modules = {},
	Config = {},
	Framework = {
		GetSavedVars = function()
			return {}
		end,
		NotifyWithPrefix = function() end,
	},
}

local function loadFile(path)
	assert(loadfile(path))("MiniAuras", addon)
end

local timers = {}
local initCallbacks
local oUF
local frames

local function RunTimers()
	local due = timers
	timers = {}

	for _, fn in ipairs(due) do
		fn()
	end
end

---@param parent table?
---@param attributes table?
---@return table
local function NewFrame(parent, attributes)
	local frame = { __attributes = attributes or {}, __scripts = {} }

	function frame:GetParent()
		return parent
	end

	function frame:GetAttribute(name)
		return self.__attributes[name]
	end

	function frame:HookScript(script, handler)
		local handlers = self.__scripts[script] or {}
		self.__scripts[script] = handlers
		handlers[#handlers + 1] = handler
	end

	function frame:Fire(script, ...)
		for _, handler in ipairs(self.__scripts[script] or {}) do
			handler(self, ...)
		end
	end

	function frame:SetAttribute(name, value)
		self.__attributes[name] = value
		self:Fire("OnAttributeChanged", name, value)
	end

	return frame
end

local function NewHeader()
	return NewFrame(nil, { ["oUF-headerType"] = "group" })
end

---Creates a frame the way oUF does, handing it to every init callback.
local function Spawn(parent, attributes)
	local frame = NewFrame(parent, attributes)
	oUF.objects[#oUF.objects + 1] = frame

	for _, callback in ipairs(initCallbacks) do
		callback(frame)
	end

	return frame
end

---@return fun(): number calls
local function Listen()
	local calls = 0

	frames:HookElvUIVisibility(function()
		calls = calls + 1
	end)

	return function()
		return calls
	end
end

local realAfter = _G.C_Timer.After

fw.describe("Frames - ElvUI visibility hooks", function()
	fw.before_each(function()
		_G.C_Timer.After = function(_, fn)
			timers[#timers + 1] = fn
		end
		timers = {}
		initCallbacks = {}
		oUF = { objects = {} }

		function oUF:RegisterInitCallback(callback)
			initCallbacks[#initCallbacks + 1] = callback
		end

		_G.ElvUI = { { oUF = oUF } }

		-- Loaded afresh, because the hooks go on once per session.
		loadFile("src/Utils/ModuleUtil.lua")
		loadFile("src/Core/Frames/Frames.lua")
		loadFile("src/Core/Frames/ElvUI.lua")
		frames = addon.Core.Frames
	end)

	fw.it("loads and registers without error when ElvUI is not there", function()
		_G.ElvUI = nil
		local calls = Listen()
		RunTimers()

		fw.eq(calls(), 0, "nothing is there to report")
	end)

	fw.it("tells its listeners once when a header shows all of its buttons", function()
		local calls = Listen()
		local header = NewHeader()
		local first = Spawn(header, { unit = "party1" })
		local second = Spawn(header, { unit = "party2" })

		first:Fire("OnShow")
		second:Fire("OnShow")
		fw.eq(calls(), 0, "deferred until the header has settled")

		RunTimers()
		fw.eq(calls(), 1, "one call for the burst")

		first:Fire("OnHide")
		RunTimers()
		fw.eq(calls(), 2, "and one for a button going away")
	end)

	fw.it("hooks buttons that were there before it, once for every listener", function()
		local button = Spawn(NewHeader(), { unit = "party1" })
		local first = Listen()
		local second = Listen()

		fw.eq(#button.__scripts.OnShow, 1, "one hook however many modules listen")

		button:Fire("OnShow")
		RunTimers()

		fw.eq(first(), 1, "the first listener heard it")
		fw.eq(second(), 1, "and so did the second")
	end)

	fw.it("reports a unit change, but not the same unit written again", function()
		local calls = Listen()
		local button = Spawn(NewHeader())

		button:SetAttribute("unit", "party1")
		RunTimers()
		fw.eq(calls(), 1, "a first unit is a change")

		button:SetAttribute("unit", "party1")
		button:SetAttribute("toggleForVehicle", true)
		RunTimers()
		fw.eq(calls(), 1, "neither of these moved the unit")

		button:SetAttribute("unit", nil)
		RunTimers()
		fw.eq(calls(), 2, "losing the unit is a change")
	end)

	fw.it("leaves nameplates and single unit frames alone", function()
		Listen()

		local player = Spawn(NewFrame(), { unit = "player" })
		local plate = NewFrame(NewHeader())
		plate.isNameplate = true
		initCallbacks[1](plate)

		fw.eq(player.__scripts.OnShow, nil, "the player frame is no group button")
		fw.eq(plate.__scripts.OnShow, nil, "and neither is a nameplate")
	end)

	fw.it("is wired up by the shared unit frame hooks", function()
		addon.Utils.WoWEx = { IsDandersEnabled = function() return true end }
		loadFile("src/Core/Frames/Frames.lua")
		loadFile("src/Core/Frames/ElvUI.lua")
		frames = addon.Core.Frames
		frames.HookCellSpotlightVisibility = function() end
		frames.HookNDuiVisibility = function() end
		frames.HookUUFPinnedVisibility = function() end

		local calls = 0
		frames:InstallUnitFrameHooks({}, {
			OnVisibilityChanged = function()
				calls = calls + 1
			end,
		})

		Spawn(NewHeader(), { unit = "party1" }):Fire("OnShow")
		RunTimers()

		fw.eq(calls, 1, "the module's own callback ran")
	end)
end)

_G.C_Timer.After = realAfter
_G.ElvUI = nil

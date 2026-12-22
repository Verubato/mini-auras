---@type string, Addon
local _, addon = ...

-- Loaded before this file in TOC order.
local display = addon.Modules.TargetFocusAuras.Display

-- No ModuleLifecycle. The display runs its own enable edges and asks ModuleUtil.

---@class TargetFocusAurasModule : IModule
local M = {}

addon.Modules.TargetFocusAuras.Module = M
addon.Modules.TargetFocusAurasModule = M

---@param value boolean
local function SetTestMode(value)
	display:SetTestMode(value)
	M:Refresh()
end

function M:StartTesting()
	SetTestMode(true)
end

function M:StopTesting()
	SetTestMode(false)
end

function M:Refresh()
	display:Refresh()
end

function M:Init()
	M:Refresh()
end

---@class TargetFocusAurasModule
---@field Init fun(self: TargetFocusAurasModule)
---@field Refresh fun(self: TargetFocusAurasModule)
---@field StartTesting fun(self: TargetFocusAurasModule)
---@field StopTesting fun(self: TargetFocusAurasModule)

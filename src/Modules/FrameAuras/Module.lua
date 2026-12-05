---@type string, Addon
local _, addon = ...

-- Loaded before this file in TOC order.
local partyAuras = addon.Modules.FrameAuras.PartyAuras
local classBuff = addon.Modules.FrameAuras.ClassBuff
local targetAuras = addon.Modules.FrameAuras.TargetAuras

-- The buff and debuff rows on the party and raid frames, the missing class buff mark on the same
-- frames, and the rows on the target and focus frames. Each carries its own switch.
--
-- No ModuleLifecycle. The parts run their own enable edges, and each asks ModuleUtil.
--
-- The missing buff mark also carries its own switch for where it shows, and the two combine.

---@class FrameAurasModule : IModule
local M = {}

addon.Modules.FrameAuras.Module = M
addon.Modules.FrameAurasModule = M

local parts = { partyAuras, classBuff, targetAuras }

---@param value boolean
local function SetTestMode(value)
	for _, part in ipairs(parts) do
		part:SetTestMode(value)
	end

	M:Refresh()
end

function M:StartTesting()
	SetTestMode(true)
end

function M:StopTesting()
	SetTestMode(false)
end

function M:Refresh()
	for _, part in ipairs(parts) do
		part:Refresh()
	end
end

function M:Init()
	M:Refresh()
end

---@class FrameAurasModule
---@field Init fun(self: FrameAurasModule)
---@field Refresh fun(self: FrameAurasModule)
---@field StartTesting fun(self: FrameAurasModule)
---@field StopTesting fun(self: FrameAurasModule)

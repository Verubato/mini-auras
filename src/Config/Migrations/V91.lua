---@diagnostic disable: unused-function
local _, addon = ...
local mini = addon.Framework
local M = addon.Config.Migrator

---@param map any
---@return table<number, boolean>
local function CopyMap(map)
	return type(map) == "table" and mini:CopyTable(map) or {}
end

---Gives the target and focus rows their own copy of the Frame Auras spell list they were reading.
---@param vars table The live saved variables, or one profile's snapshot of them.
local function CopySpells(vars)
	if type(vars) ~= "table" or type(vars.Modules) ~= "table" then
		return
	end

	local modules = vars.Modules
	local frameAuras = modules.FrameAuras
	local spells = type(frameAuras) == "table" and frameAuras.Spells

	if type(spells) ~= "table" then
		spells = {}
	end

	-- The defaults fill in the rest of a module the profile never had.
	if type(modules.TargetFocusAuras) ~= "table" then
		modules.TargetFocusAuras = {}
	end

	modules.TargetFocusAuras.Spells = {
		Disabled = CopyMap(spells.Disabled),
		Custom = CopyMap(spells.Custom),
	}
end

function M:UpgradeToVersion91(vars)
	if vars.Version ~= 90 then return false end

	CopySpells(vars)

	if vars.Profiles then
		for _, profile in pairs(vars.Profiles) do
			CopySpells(profile)
		end
	end

	vars.Version = 91
	return true
end

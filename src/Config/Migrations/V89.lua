---@diagnostic disable: unused-function
local _, addon = ...
local M = addon.Config.Migrator

---Moves the target and focus settings out of Frame Auras and into their own module.
---@param vars table The live saved variables, or one profile's snapshot of them.
local function MoveTargetFocus(vars)
	if type(vars) ~= "table" or type(vars.Modules) ~= "table" then
		return
	end

	local frameAuras = vars.Modules.FrameAuras
	local old = type(frameAuras) == "table" and frameAuras.TargetFocus
	local options = type(old) == "table" and old or {}
	local enabled = {}

	-- The old switch combined with where Frame Auras was allowed to run.
	for _, place in ipairs({ "World", "Arena", "BattleGrounds", "Dungeons", "Raid" }) do
		local allowed = type(frameAuras) == "table" and type(frameAuras.Enabled) == "table"
			and frameAuras.Enabled[place]

		enabled[place] = options.Enabled == true and allowed == true
	end

	options.Enabled = enabled
	-- A profile switch replaces the live tables, so every table the page holds has to be here.
	options.Buffs = options.Buffs or { EnableNumbers = true }
	vars.Modules.TargetFocusAuras = options

	if type(frameAuras) == "table" then
		frameAuras.TargetFocus = nil
	end
end

function M:UpgradeToVersion89(vars)
	if vars.Version ~= 88 then return false end

	MoveTargetFocus(vars)

	if vars.Profiles then
		for _, profile in pairs(vars.Profiles) do
			MoveTargetFocus(profile)
		end
	end

	vars.Version = 89
	return true
end

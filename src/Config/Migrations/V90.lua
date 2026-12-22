---@diagnostic disable: unused-function
local _, addon = ...
local M = addon.Config.Migrator

-- Held here so a later change to the defaults leaves this step alone.
local MAX_ICONS = 12

---Opens the target and focus filters. Their old defaults hid nearly every buff on a friend.
---@param vars table The live saved variables, or one profile's snapshot of them.
local function OpenFilters(vars)
	local options = type(vars) == "table" and type(vars.Modules) == "table" and vars.Modules.TargetFocusAuras

	if type(options) ~= "table" then
		return
	end

	options.Filtered = false
	options.ShortBuffsOnly = false
	options.MyBuffs = false
	options.MyDebuffs = false
	options.MaxIcons = math.max(tonumber(options.MaxIcons) or 0, MAX_ICONS)
end

function M:UpgradeToVersion90(vars)
	if vars.Version ~= 89 then return false end

	OpenFilters(vars)

	if vars.Profiles then
		for _, profile in pairs(vars.Profiles) do
			OpenFilters(profile)
		end
	end

	vars.Version = 90
	return true
end

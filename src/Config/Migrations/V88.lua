---@diagnostic disable: unused-function
local _, addon = ...
local M = addon.Config.Migrator

---@param profile table One profile's snapshot of the saved variables.
local function AddEnabled(profile)
	if type(profile) ~= "table" or type(profile.Modules) ~= "table" then
		return
	end

	local frameAuras = profile.Modules.FrameAuras

	if type(frameAuras) ~= "table" or type(frameAuras.Enabled) == "table" then
		return
	end

	-- A snapshot without the table would get a fresh one on switching to it, leaving the
	-- checkboxes holding a detached copy.
	frameAuras.Enabled = {
		World = true,
		Arena = true,
		BattleGrounds = true,
		Dungeons = true,
		Raid = true,
	}
end

---@param vars table The live saved variables.
local function ConvertCVarRecord(vars)
	local record = vars.FrameAuraCVars

	if type(record) ~= "table" then
		return
	end

	-- The old hand-back always wrote "1", so a held row owes exactly that.
	for side, value in pairs(record) do
		if value == true then
			record[side] = "1"
		end
	end
end

function M:UpgradeToVersion88(vars)
	if vars.Version ~= 87 then return false end

	ConvertCVarRecord(vars)
	-- An imported payload is one profile's keys at the top level.
	AddEnabled(vars)

	if vars.Profiles then
		for _, profile in pairs(vars.Profiles) do
			AddEnabled(profile)
		end
	end

	vars.Version = 88
	return true
end

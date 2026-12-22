---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local spellList = addon.Core.SpellList

addon.Modules.TargetFocusAuras = addon.Modules.TargetFocusAuras or {}

---@class TargetFocusAurasSpells : SpellList
local M = spellList:New(function()
	local db = mini:GetSavedVars()

	return db and db.Modules and db.Modules.TargetFocusAuras or nil
end)

addon.Modules.TargetFocusAuras.Spells = M

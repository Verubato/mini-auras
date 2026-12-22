---@type string, Addon
local _, addon = ...
local trackedBuffs = addon.Core.TrackedBuffs
local spellRanks = addon.Core.SpellRanks
local wowEx = addon.Utils.WoWEx

-- An id nothing will ever have, for a tracked set that comes out empty.
local NEVER_MATCHED_SPELL_ID = 2147483647
local EMPTY = {}
-- The section holding whatever the player added by hand. Always shown, even when empty, because
-- it is where the add box lives.
local CUSTOM_GROUP_KEY = "CUSTOM"

---@class SpellListFactory
local M = {}

addon.Core.SpellList = M

local List = {}
List.__index = List

---The two override maps, created on first read. A profile written before the module existed has
---neither, and the panel writes into them as soon as it is opened.
---@param list SpellList
---@return table? disabled, table? custom
local function Overrides(list)
	local options = list.GetOptions()

	if not options then
		return nil, nil
	end

	options.Spells = options.Spells or {}
	options.Spells.Disabled = options.Spells.Disabled or {}
	options.Spells.Custom = options.Spells.Custom or {}

	return options.Spells.Disabled, options.Spells.Custom
end

---A list of tracked buffs, kept as overrides on the curated ones in the owning module's settings.
---@param getOptions fun(): table? Asked on every call, since a profile switch can replace the tables.
---@return SpellList
function M:New(getOptions)
	return setmetatable({ GetOptions = getOptions, CustomGroupKey = CUSTOM_GROUP_KEY }, List)
end

---Makes an empty spell map match nothing. The engine reads an empty one as "no ids required", so
---the group would take every buff on the unit.
---@param map table<number, boolean> Changed in place.
---@return table<number, boolean> map
function M:NeverEmpty(map)
	if next(map) == nil then
		map[NEVER_MATCHED_SPELL_ID] = true
	end

	return map
end

---Whether a spell id is one the addon ships tracking.
---@param spellId number
---@return boolean
function List:IsCurated(spellId)
	return trackedBuffs.ById[spellId] == true
end

---Whether a spell id is tracked right now, curated or added by hand.
---@param spellId number
---@return boolean
function List:IsTracked(spellId)
	local disabled, custom = Overrides(self)

	if self:IsCurated(spellId) then
		return not (disabled and disabled[spellId])
	end

	return (custom and custom[spellId]) == true
end

---Tracks or stops tracking one spell id. A curated id is switched off rather than removed, and an
---added one is forgotten outright, so the overrides never grow entries that say nothing.
---@param spellId number
---@param tracked boolean
function List:SetTracked(spellId, tracked)
	local disabled, custom = Overrides(self)

	if not disabled then
		return
	end

	if self:IsCurated(spellId) then
		disabled[spellId] = not tracked or nil

		return
	end

	custom[spellId] = tracked or nil
end

---Forgets a hand-added spell outright, which is what the list's remove button does. A curated one
---is only ever switched off, and the list is where it gets switched back on.
---@param spellId number
function List:Forget(spellId)
	local _, custom = Overrides(self)

	if custom then
		custom[spellId] = nil
	end
end

---Every spell id tracked right now, in ascending order, for a list the player reads.
---@param out number[] Refilled in place.
---@return number[] out
function List:TrackedList(out)
	local disabled, custom = Overrides(self)

	disabled = disabled or EMPTY
	custom = custom or EMPTY

	for index = #out, 1, -1 do
		out[index] = nil
	end

	for spellId in pairs(trackedBuffs.ById) do
		if not disabled[spellId] then
			out[#out + 1] = spellId
		end
	end

	for spellId, tracked in pairs(custom) do
		if tracked == true and not trackedBuffs.ById[spellId] then
			out[#out + 1] = spellId
		end
	end

	table.sort(out)

	return out
end

---One section per class the addon ships spells for, then one for the ones the player added. A
---switched off spell is still listed, since the list is how it gets switched back on.
---@return { Key: string, Ids: number[], Custom: boolean? }[]
function List:SpellGroups()
	local out = {}

	for _, group in ipairs(trackedBuffs.Groups) do
		local ids = {}

		for _, spellId in ipairs(group.Ids) do
			if wowEx:SpellExists(spellId) then
				ids[#ids + 1] = spellId
			end
		end

		if #ids > 0 then
			out[#out + 1] = { Key = group.Class, Ids = ids }
		end
	end

	local _, custom = Overrides(self)
	local added = {}

	for spellId, tracked in pairs(custom or EMPTY) do
		if tracked == true and not trackedBuffs.ById[spellId] then
			added[#added + 1] = spellId
		end
	end

	table.sort(added)

	out[#out + 1] = { Key = CUSTOM_GROUP_KEY, Ids = added, Custom = true }

	return out
end

---Every tracked id as one map. A fresh table each time, since the engine keeps the reference it is
---handed and the player's edits change the list.
---@return table<number, boolean>
function List:BuildSpellMap()
	local map = {}

	for _, spellId in ipairs(self:TrackedList({})) do
		spellRanks:AddRanks(spellId, map)
	end

	return M:NeverEmpty(map)
end

---@class SpellList
---@field GetOptions fun(): table? The owning module's saved settings.
---@field CustomGroupKey string The SpellGroups key of the hand-added section.

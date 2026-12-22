---@type string, Addon
local _, addon = ...
local trackedBuffs = addon.Core.TrackedBuffs
local spellRanks = addon.Core.SpellRanks
local wowEx = addon.Utils.WoWEx

-- An id nothing will ever have, for a tracked set that comes out empty.
local NEVER_MATCHED_SPELL_ID = 2147483647
local EMPTY = {}
-- The section for hand-added spells that belong to no class. Shown even when empty, because a spell
-- can be added there.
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

	if disabled and disabled[spellId] then
		return false
	end

	return self:IsCurated(spellId) or (custom and custom[spellId]) and true or false
end

---Switches one listed spell on or off. An added spell keeps its entry while it is off, so its row
---and its class are still there to switch back on.
---@param spellId number
---@param tracked boolean
function List:SetTracked(spellId, tracked)
	local disabled = Overrides(self)

	if disabled then
		disabled[spellId] = not tracked or nil
	end
end

---Adds a spell and switches it on. Adding one again moves it to the class given.
---@param spellId number
---@param class string? The class page to file it on. Left out, it goes under Custom.
function List:Add(spellId, class)
	local _, custom = Overrides(self)

	if custom and not self:IsCurated(spellId) then
		custom[spellId] = class or true
	end

	self:SetTracked(spellId, true)
end

---Forgets a hand-added spell outright, which is what the list's remove button does. A curated one
---is only ever switched off, and the list is where it gets switched back on.
---@param spellId number
function List:Forget(spellId)
	local disabled, custom = Overrides(self)

	if custom then
		custom[spellId] = nil
		disabled[spellId] = nil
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
		if tracked and not disabled[spellId] and not trackedBuffs.ById[spellId] then
			out[#out + 1] = spellId
		end
	end

	table.sort(out)

	return out
end

---One section per class the client has, then one for added spells that belong to no class. A
---switched off spell is still listed, since the list is how it gets switched back on.
---@return { Key: string, Ids: number[] }[]
function List:SpellGroups()
	local classNames = LocalizedClassList() or EMPTY
	local out, byKey = {}, {}

	---@param key string
	local function AddGroup(key)
		byKey[key] = { Key = key, Ids = {} }
		out[#out + 1] = byKey[key]
	end

	for _, class in ipairs(wowEx.ClassOrder) do
		if classNames[class] then
			AddGroup(class)
		end
	end

	AddGroup(CUSTOM_GROUP_KEY)

	for _, group in ipairs(trackedBuffs.Groups) do
		local section = byKey[group.Class]

		for _, spellId in ipairs(section and group.Ids or EMPTY) do
			if wowEx:SpellExists(spellId) then
				section.Ids[#section.Ids + 1] = spellId
			end
		end
	end

	local _, custom = Overrides(self)
	local added = {}

	for spellId, tracked in pairs(custom or EMPTY) do
		if tracked and not trackedBuffs.ById[spellId] then
			added[#added + 1] = spellId
		end
	end

	table.sort(added)

	for _, spellId in ipairs(added) do
		-- A class the client lacks falls back to Custom, so the spell never vanishes.
		local section = byKey[custom[spellId]] or byKey[CUSTOM_GROUP_KEY]

		section.Ids[#section.Ids + 1] = spellId
	end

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
---@field CustomGroupKey string The SpellGroups key of the section for added spells with no class.

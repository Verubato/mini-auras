---@type string, Addon
local _, addon = ...
local wowEx = addon.Utils.WoWEx

-- The dispel types this player can take off an enemy, going by the spells they know.

local MAGIC = { "Magic" }
-- The client reports an enrage as either name.
local ENRAGE = { "Enrage", "" }
local BOTH = { "Magic", "Enrage", "" }
-- Every rank is listed because knowing a higher rank can stop the lower ones reading as known.
local FOREVER_SOURCES = {
	-- Priest Dispel Magic
	{ SpellIds = { 527, 988 }, Types = MAGIC },
	-- Shaman Purge
	{ SpellIds = { 370, 8012 }, Types = MAGIC },
	-- Warlock Devour Magic, cast by the Felhunter
	{ SpellIds = { 19505, 19731, 19734, 19736 }, Types = MAGIC, Pet = true },
	-- Hunter Tranquilizing Shot
	{ SpellIds = { 19801 }, Types = ENRAGE },
}
local RETAIL_SOURCES = {
	-- Priest Dispel Magic
	{ SpellIds = { 528 }, Types = MAGIC },
	-- Priest Mass Dispel
	{ SpellIds = { 32375 }, Types = MAGIC },
	-- Shaman Purge
	{ SpellIds = { 370 }, Types = MAGIC },
	-- Shaman Greater Purge
	{ SpellIds = { 378773 }, Types = MAGIC },
	-- Mage Spellsteal
	{ SpellIds = { 30449 }, Types = MAGIC },
	-- Demon Hunter Consume Magic
	{ SpellIds = { 278326 }, Types = MAGIC },
	-- Warlock Devour Magic, cast by the Felhunter
	{ SpellIds = { 19505 }, Types = MAGIC, Pet = true },
	-- Druid Soothe
	{ SpellIds = { 2908 }, Types = ENRAGE },
	-- Rogue Shiv
	{ SpellIds = { 5938 }, Types = ENRAGE },
	-- Hunter Tranquilizing Shot
	{ SpellIds = { 19801 }, Types = BOTH },
}

---@type table<string, boolean>?
local current

---@class EnemyDispels
local M = {}

addon.Core.EnemyDispels = M

local function IsKnown(source)
	local isKnown = C_SpellBook and C_SpellBook.IsSpellKnown

	if not isKnown then
		return false
	end

	local banks = Enum.SpellBookSpellBank
	local bank = banks and (source.Pet and banks.Pet or banks.Player)

	for _, spellId in ipairs(source.SpellIds) do
		if isKnown(spellId, bank) then
			return true
		end
	end

	local findSlot = C_SpellBook.FindSpellBookSlotForSpell
	-- A name search also finds ranks that are not in the list.
	local name = findSlot and C_Spell.GetSpellName(source.SpellIds[1])

	if not name then
		return false
	end

	local slot, slotBank = findSlot(name)

	return slot ~= nil and slotBank == bank
end

local function Matches(a, b)
	for key in pairs(a) do
		if not b[key] then
			return false
		end
	end

	for key in pairs(b) do
		if not a[key] then
			return false
		end
	end

	return true
end

---The same table for as long as the answer holds, and a new one when it changes. Styles compare it
---by reference and the engine may keep what it is handed, so it is never edited.
---@return table<string, boolean>
function M:Get()
	local types = {}

	for _, source in ipairs(wowEx:IsClassic() and FOREVER_SOURCES or RETAIL_SOURCES) do
		if IsKnown(source) then
			for _, dispelType in ipairs(source.Types) do
				types[dispelType] = true
			end
		end
	end

	if not current or not Matches(current, types) then
		current = types
	end

	return current
end

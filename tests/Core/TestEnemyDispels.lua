-- Which dispel types Core/Auras/EnemyDispels says the player can take off an enemy.

local fw = require("Framework")

---Loads a fresh copy against a spell book holding only what the test names.
---@param isClassic boolean
---@param known table<number, boolean>
---@param names table<number, string>?
---@param slots table<string, number>? Spell book slots by name.
local function Load(isClassic, known, names, slots)
	local addon = {
		Core = {},
		Utils = { WoWEx = { IsClassic = function()
			return isClassic
		end } },
	}

	_G.Enum = _G.Enum or {}
	_G.Enum.SpellBookSpellBank = { Player = 0, Pet = 1 }
	_G.C_Spell = { GetSpellName = function(spellId)
		return names and names[spellId]
	end }
	_G.C_SpellBook = {
		IsSpellKnown = function(spellId, bank)
			return bank == 0 and known[spellId] == true
		end,
		FindSpellBookSlotForSpell = function(name)
			if slots and slots[name] then
				return slots[name], 0
			end
		end,
	}

	assert(loadfile("src/Core/Auras/EnemyDispels.lua"))("MiniAuras", addon)

	return addon.Core.EnemyDispels
end

---@param types table<string, boolean>
---@return string
local function Listed(types)
	local keys = {}

	for key in pairs(types) do
		keys[#keys + 1] = key
	end

	table.sort(keys)

	return table.concat(keys, ",")
end

---Runs a body and puts the globals it replaced back.
local function WithGlobals(body)
	local spell, book, enum = _G.C_Spell, _G.C_SpellBook, _G.Enum
	local bank = enum and enum.SpellBookSpellBank
	local ok, err = pcall(body)

	_G.C_Spell, _G.C_SpellBook, _G.Enum = spell, book, enum

	if enum then
		enum.SpellBookSpellBank = bank
	end

	assert(ok, err)
end

local function It(name, body)
	fw.it(name, function()
		WithGlobals(body)
	end)
end

fw.describe("EnemyDispels - the types the player can take off", function()
	It("is empty for a player who knows nothing", function()
		fw.eq(Listed(Load(false, {}):Get()), "")
	end)

	It("reads the list of the client it runs on", function()
		fw.eq(Listed(Load(false, { [528] = true }):Get()), "Magic", "retail Dispel Magic")
		fw.eq(Listed(Load(true, { [528] = true }):Get()), "", "which Forever does not list")
		fw.eq(Listed(Load(true, { [988] = true }):Get()), "Magic", "a later rank on Forever")
		fw.eq(Listed(Load(false, { [988] = true }):Get()), "", "which retail does not list")
	end)

	It("gives an enrage both of the names the client reports", function()
		fw.eq(Listed(Load(false, { [2908] = true }):Get()), ",Enrage")
		fw.eq(Listed(Load(false, { [19801] = true }):Get()), ",Enrage,Magic", "retail Tranquilizing Shot")
		fw.eq(Listed(Load(true, { [19801] = true }):Get()), ",Enrage", "Forever's takes enrages alone")
	end)

	It("finds an unlisted rank by name", function()
		local dispels = Load(true, {}, { [527] = "Dispel Magic" }, { ["Dispel Magic"] = 4 })

		fw.eq(Listed(dispels:Get()), "Magic")
	end)

	It("answers with nothing on a client with no way to ask", function()
		local dispels = Load(false, {})

		_G.C_SpellBook = nil

		fw.eq(Listed(dispels:Get()), "")
	end)

	It("hands back one table until the answer changes, then a new one", function()
		local known = { [528] = true }
		local dispels = Load(false, known)
		local first = dispels:Get()

		assert(dispels:Get() == first, "the same spells are the same table")

		known[2908] = true

		local second = dispels:Get()

		assert(second ~= first, "a new spell is a new table")
		fw.eq(Listed(first), "Magic", "and the old one is left as it was")
		assert(dispels:Get() == second, "which then holds")
	end)
end)

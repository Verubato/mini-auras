---@type string, Addon
local _, addon = ...
local wowEx = addon.Utils.WoWEx

-- The group-wide buffs each class brings, keyed by the class that casts them. Only the classes
-- that have one are listed, and a class can bring several.
local buffs = {
	DRUID = {
		{
			-- Mark of the Wild
			Icon = 1126,
			Auras = { [1126] = true },
		},
	},
	EVOKER = {
		{
			-- Blessing of the Bronze
			Icon = 381748,
			Auras = {
				[381748] = true,
				[381732] = true,
				[381758] = true,
				[381741] = true,
				[381746] = true,
				[381749] = true,
				[381750] = true,
				[381751] = true,
				[381752] = true,
				[381753] = true,
				[381754] = true,
				[381756] = true,
				[381757] = true,
			},
		},
	},
	MAGE = {
		{
			-- Arcane Intellect
			Icon = 1459,
			Auras = { [1459] = true },
		},
	},
	PRIEST = {
		{
			-- Power Word: Fortitude
			Icon = 21562,
			Auras = { [21562] = true },
		},
	},
	SHAMAN = {
		{
			-- Skyfury
			Icon = 462854,
			Auras = { [462854] = true },
		},
	},
	WARRIOR = {
		{
			-- Battle Shout
			Icon = 6673,
			Auras = { [6673] = true },
		},
	},
}

-- The aura ids the client still answers about while auras are secret. Anything off this list comes
-- back nil whether the buff is there or not.
local readableIds = {
	[1126] = true, -- Mark of the Wild
	[1459] = true, -- Arcane Intellect
	[6673] = true, -- Battle Shout
	[21562] = true, -- Power Word: Fortitude
	[369459] = true, -- Source of Magic
	-- Blessing of the Bronze, which lands as one id per class.
	[381732] = true,
	[381741] = true,
	[381746] = true,
	[381748] = true,
	[381749] = true,
	[381750] = true,
	[381751] = true,
	[381752] = true,
	[381753] = true,
	[381754] = true,
	[381756] = true,
	[381757] = true,
	[381758] = true,
	[462854] = true, -- Skyfury
	[474754] = true, -- Symbiotic Relationship
}

-- Each buff's other half on the 1.x client.
local classicAuras = {
	DRUID = 21849, -- Gift of the Wild
	MAGE = 23028, -- Arcane Brilliance
	-- 21562 is the group Prayer of Fortitude there.
	PRIEST = 1243, -- Power Word: Fortitude
}

if wowEx:IsClassic() then
	for class, spellId in pairs(classicAuras) do
		buffs[class][1].Auras[spellId] = true
	end

	-- Skyfury and Blessing of the Bronze do not exist on the 1.x client.
	buffs.SHAMAN = nil
	buffs.EVOKER = nil

	-- Any one of the three clears the mark, each with its Greater version. The ranks come from
	-- SpellRanks when the buff is read.
	buffs.PALADIN = {
		{
			-- Blessing of Kings
			Icon = 20217,
			Alternatives = { 20217, 19742, 19740 },
			Auras = {
				[20217] = true, -- Blessing of Kings
				[25898] = true, -- Greater Blessing of Kings
				[19742] = true, -- Blessing of Wisdom
				[25894] = true, -- Greater Blessing of Wisdom
				[19740] = true, -- Blessing of Might
				[25782] = true, -- Greater Blessing of Might
			},
		},
	}

	table.insert(buffs.PRIEST, {
		-- Divine Spirit
		Icon = 14752,
		Auras = {
			[14752] = true,
			[27681] = true, -- Prayer of Spirit
		},
	})
end

addon.Core.ClassBuffs = buffs
addon.Core.ReadableAuraIds = readableIds

---@class ClassBuff
---@field Icon number The spell the caster knows it by, which is where the art comes from.
---@field Auras table<number, boolean> Every aura id it can land as, since some vary by target.
---@field Alternatives number[]? Set when any one of several different spells clears the buff, naming each.

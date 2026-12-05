-- Tests that the standard category maps cover every rank of a listed spell on the 1.x client.

local fw = require("Framework")
local moduleEnv = require("ModuleEnv")

local env = moduleEnv.build()

local POLYMORPH = { 118, 12824, 12825, 12826 }
local BLESSING_OF_PROTECTION = { 1022, 5599, 10278 }
local DIVINE_PROTECTION = { 498, 5573 }

---The id lists and the filters as the files build them for `projectId`.
---@param projectId number
---@return table categoryIds
---@return table auraFilters
local function LoadWith(projectId)
	local target = { Core = {}, Utils = { WoWEx = env.addon.Utils.WoWEx } }
	local previous = _G.WOW_PROJECT_ID

	_G.WOW_PROJECT_ID = projectId

	local ok, err = pcall(function()
		for _, path in ipairs({
			"src/Core/Auras/AuraCategoryIds.lua",
			"src/Core/Auras/SpellRanks.lua",
			"src/Core/Auras/AuraFilters.lua",
		}) do
			assert(loadfile(path))("MiniAuras", target)
		end
	end)

	_G.WOW_PROJECT_ID = previous
	assert(ok, err)

	return target.Core.AuraCategoryIds, target.Core.AuraFilters
end

---@param auraFilters table
---@param categoryKey string
---@return table<number, boolean>
local function MapOf(auraFilters, categoryKey)
	return auraFilters.CandidateFilters[categoryKey].includeSpellIDs
end

fw.describe("AuraFilters - spell ranks", function()
	fw.it("match every rank of a listed crowd control on the 1.x client", function()
		local categoryIds, auraFilters = LoadWith(_G.WOW_PROJECT_CAMELOT)

		assert(categoryIds.CC[118] and not categoryIds.CC[12826], "fixture: the list names rank 1 only")

		for _, rank in ipairs(POLYMORPH) do
			assert(MapOf(auraFilters, "CrowdControl")[rank], "Polymorph rank " .. rank)
		end
	end)

	fw.it("match every rank of a listed buff on the 1.x client", function()
		local _, auraFilters = LoadWith(_G.WOW_PROJECT_CAMELOT)

		for _, rank in ipairs(BLESSING_OF_PROTECTION) do
			assert(MapOf(auraFilters, "BigDefensive")[rank], "big defensive rank " .. rank)
			assert(MapOf(auraFilters, "ExternalDefensive")[rank], "external defensive rank " .. rank)
		end

		for _, rank in ipairs(DIVINE_PROTECTION) do
			assert(MapOf(auraFilters, "Important")[rank], "Divine Protection rank " .. rank)
		end
	end)

	fw.it("leave the lists the options read as one entry per spell", function()
		local categoryIds = LoadWith(_G.WOW_PROJECT_CAMELOT)

		assert(not categoryIds.CC[12826], "CC")
		assert(not categoryIds.Defensive[10278], "Defensive")
		assert(not categoryIds.Important[5573], "Important")
	end)

	fw.it("put no id in two categories the lists keep apart", function()
		local categoryIds, auraFilters = LoadWith(_G.WOW_PROJECT_CAMELOT)
		local keys = { CrowdControl = "CC", BigDefensive = "Defensive", Important = "Important" }

		for keyA, listA in pairs(keys) do
			for keyB, listB in pairs(keys) do
				if keyA ~= keyB then
					for spellId in pairs(MapOf(auraFilters, keyA)) do
						local shared = MapOf(auraFilters, keyB)[spellId]

						assert(not shared or (categoryIds[listA][spellId] and categoryIds[listB][spellId]),
							spellId .. " is in " .. keyA .. " and " .. keyB)
					end
				end
			end
		end
	end)

	fw.it("hand retail the lists themselves", function()
		local categoryIds, auraFilters = LoadWith(_G.WOW_PROJECT_MAINLINE)

		assert(not MapOf(auraFilters, "CrowdControl")[12826], "no higher Polymorph rank on retail")
		fw.eq(MapOf(auraFilters, "CrowdControl"), categoryIds.CC, "CC")
		fw.eq(MapOf(auraFilters, "BigDefensive"), categoryIds.Defensive, "big defensive")
		fw.eq(MapOf(auraFilters, "ExternalDefensive"), categoryIds.Defensive, "external defensive")
		fw.eq(MapOf(auraFilters, "Important"), categoryIds.Important, "Important")
	end)
end)

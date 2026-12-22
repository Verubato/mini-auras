---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local spellList = addon.Core.SpellList
local trackedBuffs = addon.Core.TrackedBuffs
local spellRanks = addon.Core.SpellRanks

addon.Modules.FrameAuras = addon.Modules.FrameAuras or {}

---@class FrameAurasSpells : SpellList
local M = spellList:New(function()
	local db = mini:GetSavedVars()

	return db and db.Modules and db.Modules.FrameAuras or nil
end)

addon.Modules.FrameAuras.Spells = M

---Whether the refresh-window reveal is switched on for the buff row.
---@return boolean
function M:IsPandemicEnabled()
	local options = M.GetOptions()

	return options ~= nil and options.Buffs ~= nil and options.Buffs.PandemicGlow == true
end

---Whether a spell lights up as it enters its refresh window. Which spells carry the cue is fixed
---in the tracked data, so the only thing a player moves is whether any of them do.
---@param spellId number
---@return boolean
function M:HasPandemic(spellId)
	return M:IsPandemicEnabled() and trackedBuffs.Pandemic[spellId] == true
end

---How many spells can light up on refresh at once, which is the most icons the glow group can ever
---need. The engine hands out a group's buttons from the count it was born with.
---@return number
function M:PandemicCount()
	local count = 0

	if not M:IsPandemicEnabled() then
		return 0
	end

	for _, spellId in ipairs(M:TrackedList({})) do
		if trackedBuffs.Pandemic[spellId] == true then
			count = count + 1
		end
	end

	return count
end

---The tracked ids as the engine wants them, split by whether they light up on refresh. Two sets
---because the reveal is registered on a button when it is built and the engine drives it from a
---window nothing can read, so the only way to pick which spells get one is to put them in their
---own group.
---
---Fresh tables each time, since the engine keeps whatever reference it is handed and these change
---as the player edits the list.
---@return table<number, boolean> pandemic, table<number, boolean> plain
function M:BuildSpellSets()
	local pandemic, plain = {}, {}
	-- Asked once because it reads the settings and the list runs to hundreds.
	local glowing = M:IsPandemicEnabled()

	for _, spellId in ipairs(M:TrackedList({})) do
		if glowing and trackedBuffs.Pandemic[spellId] == true then
			spellRanks:AddRanks(spellId, pandemic)
		else
			spellRanks:AddRanks(spellId, plain)
		end
	end

	return spellList:NeverEmpty(pandemic), spellList:NeverEmpty(plain)
end

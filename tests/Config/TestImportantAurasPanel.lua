-- The important auras options page. Its spells tab is a whitelist with a picker on top, and what
-- the picker writes depends on whether the shipped data already knows the spell.

local fw = require("Framework")
local harness = require("AddonHarness")
local WowMock = require("WowMock")

-- Past anything the shipped index carries, so the picker can only take it as typed.
local UNKNOWN_SPELL = 9999999

---@return table addon
local function Load()
	_G.MiniAurasDB = nil

	return harness.Run("MiniAuras", {}).Addon
end

---One curated spell the page ships tracked, picked by id so this survives a regeneration of the
---generated data.
---@param addon table
---@return number
local function CuratedId(addon)
	local categoryIds = addon.Core.AuraCategoryIds
	local lowest

	for spellId in pairs(categoryIds.Important) do
		if not categoryIds.DefaultOff[spellId] and (not lowest or spellId < lowest) then
			lowest = spellId
		end
	end

	return assert(lowest, "the curated list has no default-tracked spell")
end

---@param frame table
---@param page table
---@return boolean
local function Inside(frame, page)
	local parent = frame.GetParent and frame:GetParent()

	while parent do
		if parent == page then
			return true
		end

		parent = parent.GetParent and parent:GetParent()
	end

	return false
end

---Every switch on the page carrying a label. Both instance tabs are laid out at once and label
---their switches the same, so a lookup by label finds one per instance.
---@param addon table
---@param labelText string
---@return table[]
local function SwitchesFor(addon, labelText)
	local page = addon.Config.TabController:GetContent("ImportantAuras")
	local found = {}

	for _, frame in ipairs(WowMock.Frames) do
		if frame.__options and frame.__options.LabelText == labelText and Inside(frame, page) then
			found[#found + 1] = frame
		end
	end

	return found
end

---The sidebar button labelling a section, found by the text one of its regions carries.
---@param addon table
---@param text string
---@return table?
local function SidebarButton(addon, text)
	local page = addon.Config.TabController:GetContent("ImportantAuras")

	for _, frame in ipairs(WowMock.Frames) do
		if Inside(frame, page) then
			for index = 1, frame:GetNumRegions() do
				local region = select(index, frame:GetRegions())

				if region.GetText and region:GetText() == text then
					return frame
				end
			end
		end
	end

	return nil
end

---Toggles a checkbox the way a user does, flipping whatever the source currently says.
---@param chk table
local function Click(chk)
	chk:GetScript("OnClick")(chk)
end

---The picker's edit box on the spells tab, which is the only box on the page that hands a spell
---to a callback.
---@param addon table
---@return table?
local function Picker(addon)
	local page = addon.Config.TabController:GetContent("ImportantAuras")

	fw.not_nil(page, "the important auras tab exists")

	for _, frame in ipairs(WowMock.Frames) do
		if frame.OnAccept and frame:GetScript("OnArrowPressed") and Inside(frame, page) then
			return frame
		end
	end

	return nil
end

---@param box table
---@param query string
local function Type(box, query)
	box:SetText(query)
	box:GetScript("OnTextChanged")(box, true)
end

fw.describe("Important Auras page - the spell picker", function()
	fw.it("puts a spell the shipped data has never seen in the custom list", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local custom = SidebarButton(addon, "Custom")

		custom:GetScript("OnClick")(custom)

		local box = Picker(addon)

		fw.not_nil(box, "the spells tab offers the picker")

		Type(box, tostring(UNKNOWN_SPELL))
		box:GetScript("OnEnterPressed")(box)

		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells

		fw.eq(overrides.Custom[UNKNOWN_SPELL], true, "it was added as the player's own")
	end)

	fw.it("switches a curated spell back on rather than adding it again", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells
		local curated = CuratedId(addon)

		overrides.Disabled[curated] = true

		addon.Config:EnsureWindow()

		local box = Picker(addon)

		Type(box, tostring(curated))
		box:GetScript("OnEnterPressed")(box)

		fw.eq(overrides.Disabled[curated], nil, "the switch that had it off is cleared")
		fw.eq(overrides.Custom[curated], nil, "and it stays in the section that owns it")
	end)
end)

fw.describe("Important Auras page - spells this client does not have", function()
	fw.it("drops a spell the client lacks", function()
		local addon = Load()
		local categoryIds = addon.Core.AuraCategoryIds
		local dropped, kept

		for spellId in pairs(categoryIds.Defensive) do
			if not dropped or spellId < dropped then
				dropped = spellId
			end
		end

		fw.not_nil(dropped, "the fixture needs a defensive spell to drop")

		for spellId in pairs(categoryIds.Defensive) do
			if spellId ~= dropped then
				kept = spellId
				break
			end
		end

		fw.not_nil(kept, "the fixture needs a second defensive spell to keep")

		_G.C_Spell.DoesSpellExist = function(spellId)
			return spellId ~= dropped
		end

		addon.Config:EnsureWindow()

		local helpers = addon.Config.PanelHelpers
		local droppedLabel = helpers:SpellLabel(C_Spell.GetSpellName(dropped), dropped, 24)
		local keptLabel = helpers:SpellLabel(C_Spell.GetSpellName(kept), kept, 24)

		_G.C_Spell.DoesSpellExist = nil

		fw.eq(#SwitchesFor(addon, droppedLabel), 0, "the client denies it exists")
		assert(#SwitchesFor(addon, keptLabel) > 0, "another defensive spell still shows")
	end)

	fw.it("drops a class the client does not have", function()
		local addon = Load()
		local realList = _G.LocalizedClassList

		_G.LocalizedClassList = function()
			local list = realList()
			list.EVOKER = nil

			return list
		end

		addon.Config:EnsureWindow()
		_G.LocalizedClassList = realList

		fw.is_nil(SidebarButton(addon, "Evoker"), "this client has no evoker")
		assert(SidebarButton(addon, "Druid"), "a class the client has still has its section")
	end)

	fw.it("keeps a class whose spells do not exist, so it can still take an added spell", function()
		local addon = Load()
		local categoryIds = addon.Core.AuraCategoryIds

		_G.C_Spell.DoesSpellExist = function(spellId)
			return categoryIds.Classes[spellId] ~= "EVOKER"
		end

		addon.Config:EnsureWindow()
		_G.C_Spell.DoesSpellExist = nil

		assert(SidebarButton(addon, "Evoker"), "the client has the class, so it has a page")
	end)
end)

fw.describe("Important Auras page - the countdown numbers", function()
	fw.it("gives each instance a switch that writes its own settings", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switches = SwitchesFor(addon, addon.L["Show numbers"])

		fw.eq(#switches, 2, "one switch per instance tab")

		local importantAuras = addon.Framework:GetSavedVars().Modules.ImportantAuras

		assert(importantAuras.Default.Icons.EnableNumbers == true
			and importantAuras.Raid.Icons.EnableNumbers == true, "both instances ship counting down")

		---How many of the two instances are currently without their numbers.
		---@return number
		local function OffCount()
			return (importantAuras.Default.Icons.EnableNumbers == false and 1 or 0)
				+ (importantAuras.Raid.Icons.EnableNumbers == false and 1 or 0)
		end

		Click(switches[1])

		fw.eq(OffCount(), 1, "one switch took one instance's numbers off, and only that one")

		Click(switches[1])

		fw.eq(OffCount(), 0, "and a second click puts them back")

		Click(switches[2])
		Click(switches[1])

		fw.eq(OffCount(), 2, "the two switches write an instance each")
	end)
end)

---Whether a switch for the spell sits on the page that is open.
---@param addon table
---@param spellId number
---@return boolean
local function ListedOnOpenPage(addon, spellId)
	local label = addon.Config.PanelHelpers:SpellLabel(C_Spell.GetSpellName(spellId), spellId, 24)

	for _, chk in ipairs(SwitchesFor(addon, label)) do
		if chk:GetParent():IsShown() then
			return true
		end
	end

	return false
end

---@param addon table
---@param text string
local function OpenPage(addon, text)
	local button = SidebarButton(addon, text)

	fw.not_nil(button, "the " .. text .. " page exists")
	button:GetScript("OnClick")(button)
end

---@param addon table
---@param spellId number
local function AddSpell(addon, spellId)
	local box = Picker(addon)

	Type(box, tostring(spellId))
	box:GetScript("OnEnterPressed")(box)
end

---Records the remove buttons the page builds, so a test can press the one on the open page.
---@param addon table
---@return table[] built
local function CaptureRemoveButtons(addon)
	local built = {}
	local helpers = addon.Config.PanelHelpers
	local create = helpers.CreateRemoveButton

	helpers.CreateRemoveButton = function(self, parent, onClick)
		built[#built + 1] = { Parent = parent, OnClick = onClick }

		return create(self, parent, onClick)
	end

	return built
end

fw.describe("Important Auras page - custom spells on a class page", function()
	fw.it("files a spell added on the Paladin page under Paladin and not Custom", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells

		addon.Config:EnsureWindow()
		OpenPage(addon, "Paladin")
		AddSpell(addon, UNKNOWN_SPELL)

		fw.eq(overrides.Custom[UNKNOWN_SPELL], "PALADIN", "the class token is the value")
		assert(ListedOnOpenPage(addon, UNKNOWN_SPELL), "it is listed on the Paladin page")

		OpenPage(addon, "Custom")
		assert(not ListedOnOpenPage(addon, UNKNOWN_SPELL), "and not on the Custom page")
	end)

	fw.it("adds from the Custom page as a plain custom spell", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells

		addon.Config:EnsureWindow()
		OpenPage(addon, "Custom")
		AddSpell(addon, UNKNOWN_SPELL)

		fw.eq(overrides.Custom[UNKNOWN_SPELL], true, "Custom keeps the plain value")
	end)

	fw.it("leaves an existing entry in Custom", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells

		overrides.Custom[UNKNOWN_SPELL] = true

		addon.Config:EnsureWindow()
		OpenPage(addon, "Custom")
		assert(ListedOnOpenPage(addon, UNKNOWN_SPELL), "a true entry is a Custom entry")

		OpenPage(addon, "Paladin")
		assert(not ListedOnOpenPage(addon, UNKNOWN_SPELL), "and not a Paladin one")
	end)

	fw.it("moves an entry by typing its id on another page, in both directions", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells

		overrides.Custom[UNKNOWN_SPELL] = true

		addon.Config:EnsureWindow()
		OpenPage(addon, "Mage")
		AddSpell(addon, UNKNOWN_SPELL)

		fw.eq(overrides.Custom[UNKNOWN_SPELL], "MAGE", "Custom to Mage")

		OpenPage(addon, "Priest")
		AddSpell(addon, UNKNOWN_SPELL)

		fw.eq(overrides.Custom[UNKNOWN_SPELL], "PRIEST", "Mage to Priest")

		OpenPage(addon, "Custom")
		AddSpell(addon, UNKNOWN_SPELL)

		fw.eq(overrides.Custom[UNKNOWN_SPELL], true, "and back to Custom")
	end)

	fw.it("removes a tagged entry from its class page", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells
		local built = CaptureRemoveButtons(addon)

		overrides.Custom[UNKNOWN_SPELL] = "PALADIN"

		addon.Config:EnsureWindow()
		OpenPage(addon, "Paladin")

		local shown
		for _, entry in ipairs(built) do
			if entry.Parent:IsShown() then
				shown = entry
			end
		end

		fw.not_nil(shown, "the Paladin row carries a remove button")
		shown.OnClick()

		fw.eq(overrides.Custom[UNKNOWN_SPELL], nil, "the entry is gone")
		assert(not ListedOnOpenPage(addon, UNKNOWN_SPELL), "and so is its row")
	end)

	fw.it("lists an unknown token under Custom", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells

		overrides.Custom[UNKNOWN_SPELL] = "NOTACLASS"

		addon.Config:EnsureWindow()
		OpenPage(addon, "Custom")

		assert(ListedOnOpenPage(addon, UNKNOWN_SPELL), "it falls back to Custom instead of vanishing")
	end)

	fw.it("does not add an unflagged curated spell to Custom", function()
		local addon = Load()
		local overrides = addon.Framework:GetSavedVars().Modules.ImportantAuras.Spells
		local lowest

		for spellId in pairs(addon.Core.AuraCategoryIds.Unflagged) do
			if not lowest or spellId < lowest then
				lowest = spellId
			end
		end

		fw.not_nil(lowest, "the fixture needs an unflagged spell")

		addon.Config:EnsureWindow()
		OpenPage(addon, "Paladin")
		AddSpell(addon, lowest)

		fw.eq(overrides.Custom[lowest], nil, "the curated list already owns it")
	end)
end)

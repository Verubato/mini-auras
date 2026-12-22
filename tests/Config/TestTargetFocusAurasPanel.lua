-- The Target & Focus options page: that it is in the menu, that its controls reach its own
-- settings, and that its spell list is edited apart from the Frame Auras one.

local fw = require("Framework")
local harness = require("AddonHarness")
local WowMock = require("WowMock")

local REJUVENATION = 774

---@return table addon
local function Load()
	_G.MiniAurasDB = nil

	return harness.Run("MiniAuras", {}).Addon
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

---@param addon table
---@param key string
---@param labelText string
---@return table?
local function ControlOn(addon, key, labelText)
	local page = addon.Config.TabController:GetContent(key)

	fw.not_nil(page, "the " .. key .. " tab exists")

	for _, frame in ipairs(WowMock.Frames) do
		if frame.__options and frame.__options.LabelText == labelText and Inside(frame, page) then
			return frame
		end
	end

	return nil
end

---Flips a checkbox the way a click does.
---@param box table
local function Click(box)
	box:GetScript("OnClick")(box)
end

fw.describe("Target & Focus page", function()
	fw.it("has its own menu entry, and Frame Auras no longer offers its switches", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		fw.not_nil(ControlOn(addon, "TargetFocusAuras", addon.L["Show buff numbers"]), "on its own page")
		fw.is_nil(ControlOn(addon, "FrameAuras", addon.L["Show buff numbers"]), "and not on Frame Auras")
	end)

	fw.it("writes the buff switch and nothing else", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switch = ControlOn(addon, "TargetFocusAuras", addon.L["Show buff numbers"])

		fw.not_nil(switch, "the switch is on the page")

		local options = addon.Framework:GetSavedVars().Modules.TargetFocusAuras

		assert(options.Buffs.EnableNumbers == true, "it ships on")

		Click(switch)

		assert(options.Buffs.EnableNumbers == false, "and the switch turns it off")
	end)

	fw.it("keeps the debuff switch working after a switch to a profile saved without it", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switch = ControlOn(addon, "TargetFocusAuras", addon.L["Show debuff numbers"])
		local profiles = addon.Core.ProfileManager
		local vars = addon.Framework:GetSavedVars()

		fw.not_nil(switch, "the switch is on the page")
		profiles:CreateProfile("Old", nil)
		vars.Profiles.Old.Modules.TargetFocusAuras.ShowDebuffNumbers = nil
		profiles:SwitchProfile("Old")

		local options = vars.Modules.TargetFocusAuras

		fw.eq(options.ShowDebuffNumbers, true, "it ships on")
		Click(switch)
		fw.eq(options.ShowDebuffNumbers, false, "and the switch turns it off")
		fw.eq(options.Buffs.EnableNumbers, true, "without touching the buffs")
	end)

	fw.it("hides none of the game's own auras until a filter is ticked", function()
		local addon = Load()
		local options = addon.Framework:GetSavedVars().Modules.TargetFocusAuras

		for _, key in ipairs({ "Filtered", "ShortBuffsOnly", "MyBuffs", "MyDebuffs" }) do
			fw.eq(options[key], false, key .. " ships off")
		end
	end)

	fw.it("sizes your auras and other people's apart", function()
		local addon = Load()
		local realSlider = addon.Framework.Slider
		local sliders = {}

		-- A slider keeps no label of its own to be found by.
		addon.Framework.Slider = function(self, sliderOptions)
			sliders[sliderOptions.LabelText] = sliderOptions

			return realSlider(self, sliderOptions)
		end

		addon.Config:EnsureWindow()

		local options = addon.Framework:GetSavedVars().Modules.TargetFocusAuras
		local mine = sliders[addon.L["My aura size"]]
		local others = sliders[addon.L["Other aura size"]]

		fw.not_nil(mine, "one slider for yours")
		fw.not_nil(others, "and one for everyone else's")
		fw.eq(mine.GetValue(), 21, "the game's own large size")
		fw.eq(others.GetValue(), 17, "and its small one")
		fw.eq(others.Min, mine.Min)
		fw.eq(others.Max, mine.Max)

		others.SetValue(25)

		fw.eq(options.OtherSize, 25)
		fw.eq(options.Size, 21, "each slider moves only its own")
	end)

	fw.it("keeps a saved size and fills in the one the profile never had", function()
		local options = Load().Framework:GetSavedVars().Modules.TargetFocusAuras

		options.Size = 30
		options.OtherSize = nil

		options = harness.Run("MiniAuras", {}).Addon.Framework:GetSavedVars().Modules.TargetFocusAuras

		fw.eq(options.Size, 30)
		fw.eq(options.OtherSize, 17)
	end)

	fw.it("offers a colour for the purge glow only once one is asked for", function()
		local addon = Load()
		local realSwatch = addon.Framework.ColorSwatch
		local swatch

		addon.Framework.ColorSwatch = function(self, swatchOptions)
			local built = realSwatch(self, swatchOptions)

			if swatchOptions.LabelText == addon.L["Glow colour"] then
				swatch = built
			end

			return built
		end

		addon.Config:EnsureWindow()

		local options = addon.Framework:GetSavedVars().Modules.TargetFocusAuras
		local switch = assert(ControlOn(addon, "TargetFocusAuras", addon.L["Custom glow colour"]),
			"the switch is on the page")

		fw.eq(options.PurgeCustomColor, false, "it ships on the game's gold")
		assert(not swatch:IsShown() and not swatch.Label:IsShown(), "with no colour to pick")

		Click(switch)
		fw.eq(options.PurgeCustomColor, true)
		assert(swatch:IsShown() and swatch.Label:IsShown(), "the swatch follows the switch")

		options.PurgeCustomColor = false
		addon.Framework.GUI.RefreshPanelTree(addon.Config.TabController:GetContent("TargetFocusAuras"))
		assert(not swatch:IsShown(), "and a change of profile")
	end)

	fw.it("fills the colour switch in off for a profile that never had it", function()
		local options = Load().Framework:GetSavedVars().Modules.TargetFocusAuras

		options.PurgeCustomColor = nil

		options = harness.Run("MiniAuras", {}).Addon.Framework:GetSavedVars().Modules.TargetFocusAuras

		fw.eq(options.PurgeCustomColor, false)
	end)

	fw.it("switches the module on per place", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local box = ControlOn(addon, "TargetFocusAuras", addon.L["Arena"])

		fw.not_nil(box, "the page offers an Enable in row")

		Click(box)

		local enabled = addon.Framework:GetSavedVars().Modules.TargetFocusAuras.Enabled

		assert(enabled.Arena == true and enabled.World == false, "only the place clicked")
	end)
end)

fw.describe("Target & Focus page - the Spells tab", function()
	-- An id no list ships.
	local CUSTOM = 9999999
	local OTHER_CUSTOM = 9999998

	---@param addon table
	---@param key string
	---@return table? box The page's spell picker.
	local function PickerOn(addon, key)
		local page = addon.Config.TabController:GetContent(key)

		for _, frame in ipairs(WowMock.Frames) do
			if frame.OnAccept and frame:GetScript("OnArrowPressed") and Inside(frame, page) then
				return frame
			end
		end

		return nil
	end

	---Opens a section from the sidebar, by the name on its button.
	---@param addon table
	---@param key string
	---@param text string
	local function OpenSection(addon, key, text)
		local page = addon.Config.TabController:GetContent(key)
		local found

		for _, frame in ipairs(WowMock.Frames) do
			if frame:GetScript("OnClick") and Inside(frame, page) then
				for index = 1, frame:GetNumRegions() do
					local region = select(index, frame:GetRegions())

					-- A rebuilt sidebar leaves the old buttons behind, so the last one is live.
					if region.GetText and region:GetText() == text then
						found = frame
					end
				end
			end
		end

		assert(found, "the " .. text .. " section exists on " .. key)
		found:GetScript("OnClick")(found)
	end

	---@param addon table
	---@param key string
	---@param spellId number
	local function Pick(addon, key, spellId)
		local box = assert(PickerOn(addon, key), "the " .. key .. " spells tab offers the picker")

		box:SetText(tostring(spellId))
		box:GetScript("OnEnterPressed")(box)
	end

	---The spell list's own toggle for a spell, whose label ends in the id.
	---@param addon table
	---@param key string
	---@param spellId number
	---@return table
	local function SpellToggle(addon, key, spellId)
		local page = addon.Config.TabController:GetContent(key)

		for _, frame in ipairs(WowMock.Frames) do
			local label = frame.__options and frame.__options.LabelText

			if label and label:find(tostring(spellId), 1, true) and Inside(frame, page) then
				return frame
			end
		end

		error("no toggle for " .. spellId .. " on " .. key)
	end

	---Runs an edit and says which modules it redrew.
	---@param addon table
	---@param edit fun()
	---@return string[] applied
	local function Applied(addon, edit)
		local realApply = addon.Config.Apply
		local applied = {}

		addon.Config.Apply = function(self, settingsKey)
			applied[#applied + 1] = settingsKey or "everything"

			return realApply(self, settingsKey)
		end

		local ok, err = pcall(edit)

		addon.Config.Apply = realApply
		assert(ok, err)

		return applied
	end

	for _, case in ipairs({
		{ Key = "TargetFocusAuras", Other = "FrameAuras" },
		{ Key = "FrameAuras", Other = "TargetFocusAuras" },
	}) do
		fw.it("adds a picked spell to the " .. case.Key .. " list only", function()
			local addon = Load()

			addon.Config:EnsureWindow()

			local applied = Applied(addon, function()
				Pick(addon, case.Key, CUSTOM)
			end)

			fw.eq(addon.Modules[case.Key].Spells:IsTracked(CUSTOM), true)
			fw.eq(addon.Modules[case.Other].Spells:IsTracked(CUSTOM), false)
			fw.eq(table.concat(applied, ","), case.Key, "only its own module is redrawn")
		end)

		fw.it("switches a curated spell off on the " .. case.Key .. " list only", function()
			local addon = Load()

			addon.Config:EnsureWindow()

			local applied = Applied(addon, function()
				Click(SpellToggle(addon, case.Key, REJUVENATION))
			end)

			fw.eq(addon.Modules[case.Key].Spells:IsTracked(REJUVENATION), false)
			fw.eq(addon.Modules[case.Other].Spells:IsTracked(REJUVENATION), true)
			fw.eq(table.concat(applied, ","), case.Key, "only its own module is redrawn")
		end)
	end

	---Whether the open section has a row for a spell. A rebuilt section stays behind, so the live
	---one is told by the picker sitting on it.
	---@param addon table
	---@param key string
	---@param spellId number
	---@return boolean
	local function HasRow(addon, key, spellId)
		local section = assert(PickerOn(addon, key)):GetParent()

		for _, frame in ipairs(WowMock.Frames) do
			local label = frame.__options and frame.__options.LabelText

			if label and label:find(tostring(spellId), 1, true) and frame:GetParent() == section then
				return true
			end
		end

		return false
	end

	---The spells page itself, which is what the client shows when the tab is picked.
	---@param addon table
	---@param key string
	---@return table
	local function SpellsPage(addon, key)
		local page = addon.Config.TabController:GetContent(key)
		local frame = assert(PickerOn(addon, key)):GetParent()
		local found

		while frame and frame ~= page do
			if frame:GetScript("OnShow") then
				found = frame
			end

			frame = frame:GetParent()
		end

		return assert(found, "something on the page listens for being shown")
	end

	---Opens the spells page. The client runs OnShow on a page whose parent is shown and this mock
	---does not, so it is run by hand.
	---@param addon table
	---@param key string
	local function ShowSpellsPage(addon, key)
		local page = SpellsPage(addon, key)
		local frame = page

		while frame do
			frame:Show()
			frame = frame:GetParent()
		end

		page:GetScript("OnShow")(page)
		assert(page:IsVisible(), "the page is on screen")
	end

	for _, key in ipairs({ "TargetFocusAuras", "FrameAuras" }) do
		fw.it("shows the new profile's own spells on the " .. key .. " page after a switch", function()
			local addon = Load()
			local vars = addon.Framework:GetSavedVars()
			local profiles = addon.Core.ProfileManager

			addon.Config:EnsureWindow()
			profiles:CreateProfile("Other", nil)
			vars.Profiles.Other.Modules[key].Spells.Custom[OTHER_CUSTOM] = true
			OpenSection(addon, key, addon.L["Custom"])
			Pick(addon, key, CUSTOM)
			ShowSpellsPage(addon, key)
			assert(HasRow(addon, key, CUSTOM), "the picked spell has a row to begin with")

			profiles:SwitchProfile("Other")

			assert(HasRow(addon, key, OTHER_CUSTOM), "the new profile's spell has a row")
			assert(not HasRow(addon, key, CUSTOM), "and the old one's is gone")
		end)

		fw.it("opens the " .. key .. " page on a section that has spells in it", function()
			local addon = Load()

			addon.Config:EnsureWindow()

			assert(HasRow(addon, key, REJUVENATION), "the first classes have none, so it opens on Druid")
		end)

		fw.it("files a spell added on a class page of " .. key .. " under that class", function()
			local addon = Load()
			local custom = addon.Framework:GetSavedVars().Modules[key].Spells.Custom

			addon.Config:EnsureWindow()
			OpenSection(addon, key, "Mage")
			Pick(addon, key, CUSTOM)

			fw.eq(custom[CUSTOM], "MAGE")
			assert(HasRow(addon, key, CUSTOM), "it is listed on the Mage page")

			OpenSection(addon, key, addon.L["Custom"])
			assert(not HasRow(addon, key, CUSTOM), "and not on Custom")

			Pick(addon, key, CUSTOM)
			fw.eq(custom[CUSTOM], true, "adding it again moves it to Custom")
			assert(HasRow(addon, key, CUSTOM), "where it is now listed")

			OpenSection(addon, key, "Mage")
			assert(not HasRow(addon, key, CUSTOM), "and it has left the Mage page")
		end)

		fw.it("keeps an added " .. key .. " spell on its class page when it is switched off and on", function()
			local addon = Load()
			local custom = addon.Framework:GetSavedVars().Modules[key].Spells.Custom

			addon.Config:EnsureWindow()
			OpenSection(addon, key, "Mage")
			Pick(addon, key, CUSTOM)

			local toggle = SpellToggle(addon, key, CUSTOM)

			Click(toggle)
			assert(not addon.Modules[key].Spells:IsTracked(CUSTOM), "the first click switches it off")

			-- Another spell rebuilds the page, which must bring the switched off row back.
			Pick(addon, key, OTHER_CUSTOM)
			assert(HasRow(addon, key, CUSTOM), "its row is still on the page")
			Click(toggle)
			fw.eq(custom[CUSTOM], "MAGE", "and the second puts it back under Mage")
		end)

		fw.it("puts a remove button on an added " .. key .. " spell and not on a curated one", function()
			local addon = Load()
			local helpers = addon.Config.PanelHelpers
			local create = helpers.CreateRemoveButton
			local custom = addon.Framework:GetSavedVars().Modules[key].Spells.Custom
			local built = {}

			addon.Config:EnsureWindow()
			OpenSection(addon, key, "Druid")

			helpers.CreateRemoveButton = function(self, parent, onClick)
				built[#built + 1] = onClick

				return create(self, parent, onClick)
			end

			Pick(addon, key, CUSTOM)
			fw.eq(#built, 1, "only the added spell has one")
			built[1]()

			fw.is_nil(custom[CUSTOM], "the entry is gone")
			assert(not HasRow(addon, key, CUSTOM), "and so is its row")
			assert(HasRow(addon, key, REJUVENATION), "the curated spell stays")
		end)

		fw.it("moves a " .. key .. " spell the new profile files under another class", function()
			local addon = Load()
			local vars = addon.Framework:GetSavedVars()
			local profiles = addon.Core.ProfileManager

			addon.Config:EnsureWindow()
			profiles:CreateProfile("Other", nil)
			vars.Profiles.Other.Modules[key].Spells.Custom[CUSTOM] = "PRIEST"
			OpenSection(addon, key, "Mage")
			Pick(addon, key, CUSTOM)
			ShowSpellsPage(addon, key)

			profiles:SwitchProfile("Other")

			assert(not HasRow(addon, key, CUSTOM), "it has left the Mage page")
			OpenSection(addon, key, "Priest")
			assert(HasRow(addon, key, CUSTOM), "and is on the Priest one")
		end)

		fw.it("leaves a hidden " .. key .. " page alone until it is opened", function()
			local addon = Load()
			local vars = addon.Framework:GetSavedVars()
			local profiles = addon.Core.ProfileManager

			addon.Config:EnsureWindow()
			profiles:CreateProfile("Other", nil)
			vars.Profiles.Other.Modules[key].Spells.Custom[OTHER_CUSTOM] = true
			OpenSection(addon, key, addon.L["Custom"])
			Pick(addon, key, CUSTOM)
			addon.Config.Window:Hide()

			local section = PickerOn(addon, key):GetParent()

			profiles:SwitchProfile("Other")
			assert(PickerOn(addon, key):GetParent() == section, "a hidden page is not rebuilt")

			ShowSpellsPage(addon, key)

			assert(HasRow(addon, key, OTHER_CUSTOM), "the added spell has a row")
			assert(not HasRow(addon, key, CUSTOM), "and the removed one has none")
		end)

		fw.it("empties the " .. key .. " Custom section on a reset", function()
			local addon = Load()

			addon.Config:EnsureWindow()
			OpenSection(addon, key, addon.L["Custom"])
			Pick(addon, key, CUSTOM)
			ShowSpellsPage(addon, key)
			addon.Core.ProfileManager:ResetCurrentProfileToDefaults()
			addon.Framework.GUI.RefreshPanelTree(addon.Config.TabController:GetContent(key))

			assert(not HasRow(addon, key, CUSTOM), "the reset took the spell and its row")
		end)
	end

	for _, case in ipairs({
		{ Label = "without the module" },
		{ Label = "with only a spell list", Stored = { Spells = { Disabled = {}, Custom = {} } } },
	}) do
		for _, route in ipairs({ "switch", "delete" }) do
			fw.it("keeps the page working after a " .. route .. " to a profile " .. case.Label, function()
				local addon = Load()
				local vars = addon.Framework:GetSavedVars()
				local profiles = addon.Core.ProfileManager

				addon.Config:EnsureWindow()

				local place = ControlOn(addon, "TargetFocusAuras", addon.L["Arena"])
				local numbers = ControlOn(addon, "TargetFocusAuras", addon.L["Show buff numbers"])

				-- Named to sort first, which is where a delete lands.
				profiles:CreateProfile("AOld", nil)
				vars.Profiles.AOld.Modules.TargetFocusAuras = case.Stored

				if route == "switch" then
					profiles:SwitchProfile("AOld")
				else
					profiles:DeleteProfile(vars.ActiveProfile)
				end

				fw.eq(vars.ActiveProfile, "AOld")
				Click(place)
				Click(numbers)

				local options = vars.Modules.TargetFocusAuras

				fw.eq(options.Enabled.Arena, true, "the place switch reaches the live settings")
				fw.eq(options.Buffs.EnableNumbers, false, "and so does the numbers one")
			end)
		end
	end

	fw.it("starts clean on a profile saved without a list", function()
		local addon = Load()
		local vars = addon.Framework:GetSavedVars()
		local profiles = addon.Core.ProfileManager
		local spells = addon.Modules.TargetFocusAuras.Spells

		addon.Config:EnsureWindow()
		profiles:CreateProfile("Old", nil)
		vars.Profiles.Old.Modules.TargetFocusAuras.Spells = nil
		vars.Profiles.Old.Modules.FrameAuras.Spells.Custom[CUSTOM] = true
		spells:SetTracked(REJUVENATION, false)

		profiles:SwitchProfile("Old")

		fw.eq(spells:IsTracked(REJUVENATION), true, "nothing carries over from the last profile")
		fw.eq(spells:IsTracked(CUSTOM), false, "or from Frame Auras")

		Click(SpellToggle(addon, "TargetFocusAuras", REJUVENATION))
		fw.eq(vars.Modules.TargetFocusAuras.Spells.Disabled[REJUVENATION], true, "the tab edits the new table")
	end)
end)

-- The Target & Focus options page: that it is in the menu, that its controls reach its own
-- settings, and that the spell list it borrows from Frame Auras still reaches it.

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
		addon.Config.TabController:GetContent("TargetFocusAuras"):MiniRefresh()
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

	fw.it("is redrawn by an edit to the shared spell list", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local module = addon.Modules.TargetFocusAurasModule
		local realRefresh = module.Refresh
		local redrawn = 0

		module.Refresh = function(self, ...)
			redrawn = redrawn + 1

			return realRefresh(self, ...)
		end

		local page = addon.Config.TabController:GetContent("FrameAuras")
		local box

		for _, frame in ipairs(WowMock.Frames) do
			if frame.OnAccept and frame:GetScript("OnArrowPressed") and Inside(frame, page) then
				box = frame
			end
		end

		fw.not_nil(box, "the spells tab offers the picker")

		addon.Modules.FrameAuras.Spells:SetTracked(REJUVENATION, false)
		box:SetText(tostring(REJUVENATION))
		box:GetScript("OnEnterPressed")(box)

		module.Refresh = realRefresh

		fw.truthy(addon.Modules.FrameAuras.Spells:IsTracked(REJUVENATION), "the picker tracked it")
		assert(redrawn > 0, "and the target rows were redrawn")
	end)
end)

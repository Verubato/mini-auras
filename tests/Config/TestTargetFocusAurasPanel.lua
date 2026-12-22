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

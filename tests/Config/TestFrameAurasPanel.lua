-- The frame auras options page. Its switches are declared as a table of labels and keys, so the
-- only thing worth driving is that a switch actually reaches the setting it names.

local fw = require("Framework")
local harness = require("AddonHarness")
local WowMock = require("WowMock")
local wow = require("WowApi")

-- Two curated ids from the shipped list: one the row reads under the client's name, one the
-- addon renames because the client calls it the same thing as the spell it copies.
local REJUVENATION = 774
local GERMINATION = 155777
-- The only negative slider range on the page, which is what tells the offset pair from the rest.
local OFFSET_RANGE = 50
-- The top of the padding range, which is what tells that slider from the others on its row.
local PADDING_MAX = 5
-- The tops of the two sliders sharing the padding's row, and of the one on the row above it.
local PER_ROW_MAX = 6
local FONT_SCALE_MAX = 2
local SIZE_MAX = 50
local PET_SIZE_MAX = 100
local MAX_ICONS_MAX = 9

---@return table addon
local function Load()
	_G.MiniAurasDB = nil

	return harness.Run("MiniAuras", {}).Addon
end

---Whether a frame hangs off the page. Every module page carries a switch by this name, so the
---lookup below has to be scoped or it finds one of those first.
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

---The switch on the frame auras page carrying a given label. The panel keeps no references to
---them, so it is found the way a player reads it.
---@param addon table
---@param labelText string
---@return table?
local function SwitchFor(addon, labelText)
	local page = addon.Config.TabController:GetContent("FrameAuras")

	fw.not_nil(page, "the frame auras tab exists")

	for _, frame in ipairs(WowMock.Frames) do
		if frame.__options and frame.__options.LabelText == labelText and Inside(frame, page) then
			return frame
		end
	end

	return nil
end

---The switch carrying a label on one particular tab of the frame auras page. Both aura rows offer
---the countdown switch under the same label, so the tab is named by a switch only it has. Every
---switch on a tab is built as a direct child of that tab's own page.
---@param addon table
---@param labelText string
---@param tabLabel string A label carried by one tab and no other.
---@return table?
local function SwitchOnTabWith(addon, labelText, tabLabel)
	local page = addon.Config.TabController:GetContent("FrameAuras")
	local sibling = SwitchFor(addon, tabLabel)

	fw.not_nil(sibling, "the page offers " .. tabLabel .. ", which names the tab")

	for _, frame in ipairs(WowMock.Frames) do
		if frame.__options and frame.__options.LabelText == labelText and Inside(frame, page)
			and frame:GetParent() == sibling:GetParent()
		then
			return frame
		end
	end

	return nil
end

---A slider on one tab of the frame auras page, named by the top of its range, which tells the
---sliders apart on the three tabs below where their labels are shared.
---@param addon table
---@param tabLabel string A label carried by one tab and no other.
---@param top number
---@return table?
local function SliderOnTabWith(addon, tabLabel, top)
	local sibling = SwitchFor(addon, tabLabel)

	fw.not_nil(sibling, "the page offers " .. tabLabel .. ", which names the tab")

	for _, frame in ipairs(WowMock.Frames) do
		if frame.GetMinMaxValues and frame:GetParent() == sibling:GetParent() then
			local _, high = frame:GetMinMaxValues()

			if high == top then
				return frame
			end
		end
	end

	return nil
end

---The dropdown under a caption on one tab of the frame auras page. The builder hangs the caption
---off the control, which is the only thing telling one tab's dropdowns apart.
---@param addon table
---@param labelText string
---@param tabLabel string A label carried by one tab and no other.
---@return table?
local function DropdownOnTabWith(addon, labelText, tabLabel)
	local sibling = SwitchFor(addon, tabLabel)

	fw.not_nil(sibling, "the page offers " .. tabLabel .. ", which names the tab")

	for _, frame in ipairs(WowMock.Frames) do
		local label = frame.Label

		if label and label.GetText and label:GetText() == labelText
			and frame:GetParent() == sibling:GetParent()
		then
			return frame
		end
	end

	return nil
end

---The offset sliders on one tab, found by the range nothing else on the page uses.
---@param addon table
---@param tabLabel string A label carried by one tab and no other.
---@return table[]
local function OffsetSlidersOnTabWith(addon, tabLabel)
	local sibling = SwitchFor(addon, tabLabel)

	fw.not_nil(sibling, "the page offers " .. tabLabel .. ", which names the tab")

	local found = {}

	for _, frame in ipairs(WowMock.Frames) do
		if frame.GetMinMaxValues and frame:GetParent() == sibling:GetParent() then
			local low, high = frame:GetMinMaxValues()

			if low == -OFFSET_RANGE and high == OFFSET_RANGE then
				found[#found + 1] = frame
			end
		end
	end

	return found
end

---What a dropdown offers, collected by running its own menu generator against a stand-in that
---records each row. The mock throws the real menu away as soon as it is built.
---@param dropdown table
---@return string[]
local function ItemsIn(dropdown)
	local found = {}
	local description = {}

	function description.CreateRadio(_, text)
		found[#found + 1] = text

		return description
	end

	function description.SetGridMode() end

	function description.SetScrollMode() end

	dropdown.__menuGenerator(dropdown, description)

	return found
end

fw.describe("Frame Auras page - moving a row off the corner it ships in", function()
	fw.it("offers the anchor, the grow, and the offset pair on both aura rows", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local tabs = { addon.L["Mine"], addon.L["Dispellable by me"] }

		for _, tabLabel in ipairs(tabs) do
			fw.not_nil(DropdownOnTabWith(addon, addon.L["Anchor"], tabLabel),
				"the row named by " .. tabLabel .. " offers an anchor")
			fw.not_nil(DropdownOnTabWith(addon, addon.L["Grow"], tabLabel),
				"and a grow direction")
			fw.eq(#OffsetSlidersOnTabWith(addon, tabLabel), 2, "and both offsets")
		end
	end)

	fw.it("gives the missing buff mark a glow switch that writes its own setting", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local glow = SwitchOnTabWith(addon, addon.L["Glow icons"], addon.L["Instances only"])

		fw.not_nil(glow, "the missing buff tab offers the glow switch")

		local classBuff = addon.Framework:GetSavedVars().Modules.FrameAuras.ClassBuff

		fw.eq(classBuff.Glow, false, "it ships off")

		glow:GetScript("OnClick")(glow)

		fw.eq(classBuff.Glow, true, "the switch writes the mark's own setting")
	end)

	fw.it("gives the missing buff mark a grey switch that writes its own setting", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local grey = SwitchOnTabWith(addon, addon.L["Desaturate"], addon.L["Instances only"])

		fw.not_nil(grey, "the missing buff tab offers the grey switch")

		local classBuff = addon.Framework:GetSavedVars().Modules.FrameAuras.ClassBuff

		fw.eq(classBuff.Desaturate, true, "it ships on")

		grey:GetScript("OnClick")(grey)

		fw.eq(classBuff.Desaturate, false, "the switch writes the mark's own setting")
	end)

	fw.it("gives the missing buff mark everything but a grow", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local tabLabel = addon.L["Instances only"]

		fw.not_nil(DropdownOnTabWith(addon, addon.L["Anchor"], tabLabel),
			"the mark can be moved off its corner too")
		fw.eq(#OffsetSlidersOnTabWith(addon, tabLabel), 2, "with both offsets")
		fw.is_nil(DropdownOnTabWith(addon, addon.L["Grow"], tabLabel),
			"one mark per frame has no direction to run in")
	end)

	fw.it("offers no vertical grow, which the preview cannot draw", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local grow = DropdownOnTabWith(addon, addon.L["Grow"], addon.L["Mine"])

		fw.not_nil(grow, "the buff row offers a grow direction")

		local items = ItemsIn(grow)

		-- Counted first, because a generator that stopped handing rows back would leave the loop
		-- below with nothing to walk and the test passing on an empty list.
		fw.eq(#items, 5, "the five the preview can draw")

		for _, item in ipairs(items) do
			assert(item ~= "UP" and item ~= "DOWN",
				"a vertical grow fills the live row down its column and the preview across, so "
				.. item .. " must not be on offer")
		end
	end)
end)

fw.describe("Frame Auras page - the debuff row's switches", function()
	fw.it("offers the dispel colours, and writes them where the row reads them", function()
		local addon = Load()

		-- The window and its pages are built on the first ask, which for a player is opening the
		-- options. Nothing exists to drive before that.
		addon.Config:EnsureWindow()

		local switch = SwitchFor(addon, addon.L["Dispel colours"])

		fw.not_nil(switch, "the debuff row offers the dispel colours")

		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Debuffs

		assert(options.ColorByDispelType == true, "they ship on")

		switch:GetScript("OnClick")(switch)

		assert(options.ColorByDispelType == false, "and the switch turns them off")
	end)
end)

fw.describe("Frame Auras page - the countdown numbers on each row", function()
	fw.it("gives each tab a switch that writes its own row and not the other", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		-- Mine belongs to the buff tab and Dispellable by me to the debuff tab, so each names the
		-- tab its switch has to be sitting on.
		local buffs = SwitchOnTabWith(addon, addon.L["Show numbers"], addon.L["Mine"])
		local debuffs = SwitchOnTabWith(addon, addon.L["Show numbers"], addon.L["Dispellable by me"])

		fw.not_nil(buffs, "the buff tab offers the numbers switch")
		fw.not_nil(debuffs, "and so does the debuff tab")
		assert(buffs ~= debuffs, "each tab has one of its own")

		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		assert(frameAuras.Buffs.EnableNumbers == false and frameAuras.Debuffs.EnableNumbers == false,
			"both rows ship without their numbers")

		buffs:GetScript("OnClick")(buffs)

		assert(frameAuras.Buffs.EnableNumbers == true, "the buff tab's switch writes the buff row")
		assert(frameAuras.Debuffs.EnableNumbers == false, "and leaves the debuff row bare")

		debuffs:GetScript("OnClick")(debuffs)

		assert(frameAuras.Debuffs.EnableNumbers == true, "the debuff tab's switch writes the debuff row")
	end)

	fw.it("lets the debuff tab keep the numbers on crowd control alone", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switch = SwitchOnTabWith(addon, addon.L["CC numbers only"], addon.L["Dispellable by me"])

		fw.not_nil(switch, "the debuff tab offers the switch")
		fw.is_nil(SwitchOnTabWith(addon, addon.L["CC numbers only"], addon.L["Mine"]),
			"and the buff tab, which has no crowd control, does not")

		local debuffs = addon.Framework:GetSavedVars().Modules.FrameAuras.Debuffs

		assert(debuffs.LeadNumbersOnly == false, "it ships off, so every debuff keeps its numbers")

		switch:GetScript("OnClick")(switch)

		assert(debuffs.LeadNumbersOnly == true, "and the switch writes the key the row reads")
	end)
end)

fw.describe("Frame Auras page - the buff row's switches", function()
	fw.it("names the defensives switch in the plural, and writes it where the row reads it", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switch = SwitchFor(addon, addon.L["Defensives"])

		fw.not_nil(switch, "the buff row offers the defensives")

		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Buffs

		assert(options.ShowDefensives == false, "they ship off")

		switch:GetScript("OnClick")(switch)

		assert(options.ShowDefensives == true, "and the switch turns them on")
	end)
end)

fw.describe("Frame Auras page - the Enable in row", function()
	fw.it("writes the module-wide table and applies the module", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switch = SwitchFor(addon, addon.L["Raid"])

		fw.not_nil(switch, "the page offers a Raid switch")

		local enabled = addon.Framework:GetSavedVars().Modules.FrameAuras.Enabled
		local applied = {}
		local realApply = addon.Config.Apply

		addon.Config.Apply = function(self, key)
			applied[#applied + 1] = key
		end

		assert(enabled.Raid == true, "it ships on")

		switch:GetScript("OnClick")(switch)

		addon.Config.Apply = realApply

		assert(enabled.Raid == false, "and the switch turns it off")
		fw.eq(applied[#applied], addon.Utils.ModuleName.FrameAuras, "scoped to the one module")
	end)

	fw.it("offers four switches without arena, five with it", function()
		local addon = Load()

		_G.WOW_PROJECT_ID = _G.WOW_PROJECT_CAMELOT

		addon.Config:EnsureWindow()

		local without = SwitchFor(addon, addon.L["Arena"])
		local forever = SwitchFor(addon, addon.L["Raid"])

		_G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE

		local retail = Load()

		retail.Config:EnsureWindow()

		fw.eq(without, nil, "Forever has no arena to switch")
		fw.not_nil(forever, "but it keeps the rest")
		fw.not_nil(SwitchFor(retail, retail.L["Arena"]), "retail has the arena switch")
	end)
end)

fw.describe("Frame Auras page - the pandemic glow", function()
	fw.it("sits in the buff switch row and writes the setting it names", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local pandemic = SwitchFor(addon, addon.L["Pandemic glow"])
		-- Both aura rows offer a reverse swipe, so it is looked for on the pandemic switch's tab.
		local reverse = SwitchOnTabWith(addon, addon.L["Reverse swipe"], addon.L["Pandemic glow"])

		fw.not_nil(pandemic, "the switch is on the page")
		fw.not_nil(reverse, "next to the reverse swipe")
		fw.eq(pandemic:GetParent(), reverse:GetParent(), "on the buff tab")
		fw.eq(select(2, pandemic:GetPoint(1)), select(2, reverse:GetPoint(1)),
			"hung off the same first switch as the rest of the row")

		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Buffs

		assert(options.PandemicGlow == true, "it ships on")

		pandemic:GetScript("OnClick")(pandemic)

		assert(options.PandemicGlow == false, "and the switch turns it off")
	end)

	fw.it("carries the pandemic colour one switch column to its right", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local pandemic = SwitchFor(addon, addon.L["Pandemic glow"])
		local page = addon.Config.TabController:GetContent("FrameAuras")
		local swatch

		for _, frame in ipairs(WowMock.Frames) do
			if frame.MiniRefresh and frame.Label and frame.Label.GetText
				and frame.Label:GetText() == addon.L["Pandemic colour"] and Inside(frame, page)
			then
				swatch = frame
			end
		end

		fw.not_nil(swatch, "the colour swatch is on the page")

		local _, relative, _, x = swatch:GetPoint(1)

		fw.eq(relative, pandemic, "anchored to the switch")
		fw.eq(x, addon.Framework:ColumnWidth(4, 0, 0), "one switch column across")
	end)
end)

fw.describe("Frame Auras page - the spell list's rows", function()
	fw.it("puts each spell's id in brackets behind its name", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local named = _G.C_Spell.GetSpellName(REJUVENATION) .. " |cff888888(" .. REJUVENATION .. ")|r"

		fw.not_nil(SwitchFor(addon, named), "a row named by the client carries its id")
		fw.not_nil(SwitchFor(addon, "Germination |cff888888(" .. GERMINATION .. ")|r"),
			"and so does one the addon names itself")
	end)

	fw.it("still carries the id for a name the client has not loaded yet", function()
		local addon = Load()
		local realGetSpellName = _G.C_Spell.GetSpellName

		_G.C_Spell.GetSpellName = function()
			return nil
		end

		addon.Config:EnsureWindow()

		_G.C_Spell.GetSpellName = realGetSpellName

		fw.not_nil(SwitchFor(addon, "? |cff888888(" .. REJUVENATION .. ")|r"),
			"the row stands in a question mark and keeps the id")
	end)
end)

fw.describe("Frame Auras page - the spell picker", function()
	---The picker's edit box on the spells tab, which is the only box on the page that hands a
	---spell to a callback.
	---@param addon table
	---@return table?
	local function Picker(addon)
		local page = addon.Config.TabController:GetContent("FrameAuras")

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

	fw.it("puts a spell back on the list from its name alone", function()
		_G.MiniAurasDB = nil

		-- harness.Run's two halves, so a real name can be installed in between: the suggestions
		-- are named by the client, and login is already enough to build the search index.
		local context = harness.Load("MiniAuras", {})
		local realGetSpellName = _G.C_Spell.GetSpellName

		_G.C_Spell.GetSpellName = function(spellId)
			return spellId == REJUVENATION and "Rejuvenation" or realGetSpellName(spellId)
		end

		harness.Login(context)

		local addon = context.Addon
		local spells = addon.Modules.FrameAuras.Spells

		assert(spells:IsTracked(REJUVENATION), "the curated spell ships tracked")
		spells:SetTracked(REJUVENATION, false)

		addon.Config:EnsureWindow()

		local box = Picker(addon)

		fw.not_nil(box, "the spells tab offers the picker")

		Type(box, "rejuven")
		box:GetScript("OnEnterPressed")(box)

		fw.truthy(spells:IsTracked(REJUVENATION), "half its name was enough to track it")
	end)

	fw.it("tracks a typed id the client cannot even name", function()
		local addon = Load()
		local realGetSpellName = _G.C_Spell.GetSpellName
		-- Past anything the shipped index carries, and nameless on top of that, so no suggestion
		-- can be offered for it at all.
		local unknown = 9999999

		_G.C_Spell.GetSpellName = function(spellId)
			if spellId == unknown then
				return nil
			end

			return realGetSpellName(spellId)
		end

		addon.Config:EnsureWindow()

		local box = Picker(addon)

		Type(box, tostring(unknown))
		box:GetScript("OnEnterPressed")(box)

		_G.C_Spell.GetSpellName = realGetSpellName

		fw.truthy(addon.Modules.FrameAuras.Spells:IsTracked(unknown),
			"the id was taken as typed")
	end)

	fw.it("reads a typed id as digits, not as the number Lua would make of it", function()
		local addon = Load()
		local spells = addon.Modules.FrameAuras.Spells
		-- What tonumber makes of "0x10" and "1e3", neither of which anyone typing an id means.
		local hex, exponent = 16, 1000

		assert(not spells:IsTracked(hex) and not spells:IsTracked(exponent),
			"neither ships tracked, so tracking one can only have come from the box")

		addon.Config:EnsureWindow()

		local box = Picker(addon)

		for _, typed in ipairs({ "0x10", "1e3" }) do
			Type(box, typed)
			box:GetScript("OnEnterPressed")(box)
		end

		fw.falsy(spells:IsTracked(hex), "the hex form tracked nothing")
		fw.falsy(spells:IsTracked(exponent), "and neither did the exponent form")
	end)

	fw.it("hangs its suggestions outside the scroll frames that would cut them off", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local box = Picker(addon)
		local popup

		for _, frame in ipairs(WowMock.Frames) do
			if frame:GetNumPoints() > 0 then
				local _, relativeTo = frame:GetPoint(1)

				if relativeTo == box then
					popup = frame
				end
			end
		end

		fw.not_nil(popup, "the picker has a popup anchored under its box")

		local parent = popup:GetParent()

		while parent do
			fw.truthy(parent:GetObjectType() ~= "ScrollFrame",
				"nothing between the popup and the screen clips it")
			parent = parent:GetParent()
		end
	end)
end)

fw.describe("Frame Auras page - the icon size sliders", function()
	fw.it("lets every row sized against the frame go down to 15 percent of it", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		-- Each row's tab is named by a switch only it carries, since all three sliders share a label.
		local rows = {
			{ Tab = addon.L["Mine"], Part = "Buffs" },
			{ Tab = addon.L["Dispellable by me"], Part = "Debuffs" },
			{ Tab = addon.L["Instances only"], Part = "ClassBuff" },
		}
		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		for _, row in ipairs(rows) do
			local slider = SliderOnTabWith(addon, row.Tab, 50)

			fw.not_nil(slider, row.Part .. " offers a size slider")

			local low = slider:GetMinMaxValues()

			fw.eq(low, 15, row.Part .. " reaches down to 15 percent of the frame")

			slider:GetScript("OnValueChanged")(slider, 15, true)

			fw.eq(frameAuras[row.Part].Size, 15,
				row.Part .. " takes the smallest size it offers unclamped")
		end
	end)
end)

fw.describe("Frame Auras page - the pet icon size sliders", function()
	fw.it("gives each aura row one that writes its own size and leaves the member one alone", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local rows = {
			{ Tab = addon.L["Mine"], Part = "Buffs" },
			{ Tab = addon.L["Dispellable by me"], Part = "Debuffs" },
		}
		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		for _, row in ipairs(rows) do
			local slider = SliderOnTabWith(addon, row.Tab, PET_SIZE_MAX)

			fw.not_nil(slider, row.Part .. " offers a pet size slider")
			fw.eq(frameAuras[row.Part].PetSize, 60, row.Part .. " ships larger on pets")

			slider:GetScript("OnValueChanged")(slider, PET_SIZE_MAX, true)

			fw.eq(frameAuras[row.Part].PetSize, PET_SIZE_MAX, row.Part .. " takes the full height")
			fw.eq(frameAuras[row.Part].Size, 35, row.Part .. " keeps its member size")
		end
	end)
end)

fw.describe("Frame Auras page - the font scale sliders", function()
	fw.it("gives each aura row a slider of its own over the same range", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local rows = {
			{ Tab = addon.L["Mine"], Part = "Buffs" },
			{ Tab = addon.L["Dispellable by me"], Part = "Debuffs" },
		}
		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		for _, row in ipairs(rows) do
			local slider = SliderOnTabWith(addon, row.Tab, 2)

			fw.not_nil(slider, row.Part .. " offers a font scale slider")

			local low = slider:GetMinMaxValues()

			fw.eq(low, 0.5, row.Part .. " scales its text down to half")
			fw.eq(frameAuras[row.Part].FontScale, 1.0, row.Part .. " ships at the plain size")

			-- Dragged to a step off the whole numbers, which an integer clamp would round away.
			slider:GetScript("OnValueChanged")(slider, 1.45, true)

			fw.eq(frameAuras[row.Part].FontScale, 1.45,
				row.Part .. " takes what the slider was dragged to")
		end
	end)
end)

fw.describe("Frame Auras page - the lead size slider", function()
	---The slider on a tab with this exact range, which tells it from the font scale's 0.5 to 2.
	local function SliderOnTabRanged(addon, tabLabel, low, high)
		local sibling = SwitchFor(addon, tabLabel)

		fw.not_nil(sibling, "the page offers " .. tabLabel .. ", which names the tab")

		for _, frame in ipairs(WowMock.Frames) do
			if frame.GetMinMaxValues and frame:GetParent() == sibling:GetParent() then
				local min, max = frame:GetMinMaxValues()

				if min == low and max == high then
					return frame
				end
			end
		end

		return nil
	end

	fw.it("sits on the debuff tab alone, over one to two, shipping at 1.4", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local slider = SliderOnTabRanged(addon, addon.L["Dispellable by me"], 1, 2)

		fw.not_nil(slider, "the debuff tab offers a lead size slider")
		fw.is_nil(SliderOnTabRanged(addon, addon.L["Mine"], 1, 2), "the buff tab has none")

		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		fw.eq(frameAuras.Debuffs.LeadScale, 1.4, "it ships at the size the lead always drew with")

		-- A step off the whole numbers, which an integer clamp would round away.
		slider:GetScript("OnValueChanged")(slider, 1.45, true)

		fw.eq(frameAuras.Debuffs.LeadScale, 1.45, "it takes what the slider was dragged to")
	end)
end)

fw.describe("Frame Auras page - the icon padding sliders", function()
	fw.it("gives each aura row a gap slider of its own over the same range", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local rows = {
			{ Tab = addon.L["Mine"], Part = "Buffs" },
			{ Tab = addon.L["Dispellable by me"], Part = "Debuffs" },
		}
		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		for _, row in ipairs(rows) do
			local slider = SliderOnTabWith(addon, row.Tab, PADDING_MAX)

			fw.not_nil(slider, row.Part .. " offers a padding slider")

			local low, high = slider:GetMinMaxValues()

			fw.eq(low, 0, row.Part .. " reaches down to no gap at all")
			fw.eq(high, PADDING_MAX, row.Part .. " stops at five pixels")
			fw.eq(frameAuras[row.Part].Padding, 1, row.Part .. " ships at the gap it always drew with")

			slider:GetScript("OnValueChanged")(slider, PADDING_MAX, true)

			fw.eq(frameAuras[row.Part].Padding, PADDING_MAX,
				row.Part .. " takes the widest gap it offers")

			slider:GetScript("OnValueChanged")(slider, 0, true)

			fw.eq(frameAuras[row.Part].Padding, 0, row.Part .. " takes no gap at all unclamped")
		end
	end)

	fw.it("leaves the mark that has nothing to space without one", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		fw.is_nil(SliderOnTabWith(addon, addon.L["Instances only"], PADDING_MAX),
			"one mark per frame has no gap to set")
	end)

	fw.it("lays both slider rows on thirds of the page", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local size = SliderOnTabWith(addon, addon.L["Mine"], SIZE_MAX)
		local petSize = SliderOnTabWith(addon, addon.L["Mine"], PET_SIZE_MAX)
		local maxIcons = SliderOnTabWith(addon, addon.L["Mine"], MAX_ICONS_MAX)
		local perRow = SliderOnTabWith(addon, addon.L["Mine"], PER_ROW_MAX)
		local padding = SliderOnTabWith(addon, addon.L["Mine"], PADDING_MAX)
		local fontScale = SliderOnTabWith(addon, addon.L["Mine"], FONT_SCALE_MAX)

		fw.not_nil(size, "the row above the padding is there")
		fw.not_nil(perRow, "and all three on the padding's own row")
		fw.not_nil(padding, "the padding")
		fw.not_nil(fontScale, "the font scale")

		fw.eq(padding:GetWidth(), perRow:GetWidth(), "the three share one width")
		fw.eq(fontScale:GetWidth(), perRow:GetWidth(), "the font scale included")
		fw.eq(size:GetWidth(), perRow:GetWidth(), "and so does the row above")
		fw.eq(petSize:GetWidth(), perRow:GetWidth(), "with the pet size")
		fw.eq(maxIcons:GetWidth(), perRow:GetWidth(), "and the icon count")

		local _, _, _, paddingX = padding:GetPoint(1)
		local _, _, _, fontX = fontScale:GetPoint(1)
		local _, _, _, petX = petSize:GetPoint(1)
		local _, _, _, maxX = maxIcons:GetPoint(1)

		fw.eq(petX, paddingX, "the pet size lines up with the padding")
		fw.eq(maxX, fontX, "and the icon count with the font scale")

		-- The widths above hold even with the columns laid on the old half-page pitch, which walks
		-- the third one off the edge, so the step is what says the row was really re-gridded.
		fw.eq(fontX, paddingX * 2, "stepped evenly across the three")
		assert(paddingX * 2 + fontScale:GetWidth() <= addon.Framework.ContentWidth,
			"the last column stays on the page, got "
			.. (paddingX * 2 + fontScale:GetWidth()))
	end)
end)

fw.describe("Frame Auras page - centring the stack count", function()
	fw.it("gives each tab a switch that writes its own row and not the other", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local buffs = SwitchOnTabWith(addon, addon.L["Centre stacks"], addon.L["Mine"])
		local debuffs = SwitchOnTabWith(addon, addon.L["Centre stacks"], addon.L["Dispellable by me"])

		fw.not_nil(buffs, "the buff tab offers the switch")
		fw.not_nil(debuffs, "and so does the debuff tab")
		assert(buffs ~= debuffs, "each tab has one of its own")

		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		assert(frameAuras.Buffs.CenterStacks == false and frameAuras.Debuffs.CenterStacks == false,
			"both rows ship with the count in its own corner")

		buffs:GetScript("OnClick")(buffs)

		assert(frameAuras.Buffs.CenterStacks == true, "the buff tab's switch writes the buff row")
		assert(frameAuras.Debuffs.CenterStacks == false, "and leaves the debuff row alone")

		debuffs:GetScript("OnClick")(debuffs)

		assert(frameAuras.Debuffs.CenterStacks == true, "the debuff tab's switch writes the debuff row")
	end)
end)

fw.describe("Frame Auras page - the cooldown swipe direction", function()
	fw.it("gives each tab a switch that writes its own row and not the other", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local buffs = SwitchOnTabWith(addon, addon.L["Reverse swipe"], addon.L["Mine"])
		local debuffs = SwitchOnTabWith(addon, addon.L["Reverse swipe"], addon.L["Dispellable by me"])

		fw.not_nil(buffs, "the buff tab offers the switch")
		fw.not_nil(debuffs, "and so does the debuff tab")
		assert(buffs ~= debuffs, "each tab has one of its own")

		local frameAuras = addon.Framework:GetSavedVars().Modules.FrameAuras

		assert(frameAuras.Buffs.ReverseCooldown == true and frameAuras.Debuffs.ReverseCooldown == true,
			"both rows ship with the swipe the way they were always drawn")
		assert(buffs:GetChecked() == true, "which the buff switch paints ticked")
		assert(debuffs:GetChecked() == true, "and the debuff switch with it")

		buffs:GetScript("OnClick")(buffs)

		assert(frameAuras.Buffs.ReverseCooldown == false, "the buff tab's switch writes the buff row")
		assert(frameAuras.Debuffs.ReverseCooldown == true, "and leaves the debuff row alone")

		debuffs:GetScript("OnClick")(debuffs)

		assert(frameAuras.Debuffs.ReverseCooldown == false, "the debuff tab's switch writes the debuff row")
	end)
end)

fw.describe("Frame Auras page - the dispellable by me and by raid switches", function()
	fw.it("ticking by raid while by me is on clears by me and repaints its switch", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local byMe = SwitchFor(addon, addon.L["Dispellable by me"])
		local byRaid = SwitchFor(addon, addon.L["Dispellable by raid"])

		fw.not_nil(byMe, "the debuff row offers dispellable by me")
		fw.not_nil(byRaid, "and dispellable by raid")

		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Debuffs

		assert(options.DispellableByMe == true, "by me ships on")
		assert(options.DispellableByRaid == false, "by raid ships off")

		byRaid:GetScript("OnClick")(byRaid)

		assert(options.DispellableByRaid == true, "the click turns by raid on")
		assert(options.DispellableByMe == false, "and clears by me")
		assert(byMe:GetChecked() == false, "by me's own switch repaints unchecked")
	end)

	fw.it("ticking by me while by raid is on clears by raid and repaints its switch", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local byMe = SwitchFor(addon, addon.L["Dispellable by me"])
		local byRaid = SwitchFor(addon, addon.L["Dispellable by raid"])
		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Debuffs

		byRaid:GetScript("OnClick")(byRaid)

		assert(options.DispellableByRaid == true and options.DispellableByMe == false,
			"by raid is on, which is where this test starts")

		byMe:GetScript("OnClick")(byMe)

		assert(options.DispellableByMe == true, "the click turns by me on")
		assert(options.DispellableByRaid == false, "and clears by raid")
		assert(byRaid:GetChecked() == false, "by raid's own switch repaints unchecked")
	end)

	fw.it("leaves both off when the active one is unticked, rather than turning the other on", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local byMe = SwitchFor(addon, addon.L["Dispellable by me"])
		local byRaid = SwitchFor(addon, addon.L["Dispellable by raid"])
		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Debuffs

		assert(options.DispellableByMe == true, "by me ships on")

		byMe:GetScript("OnClick")(byMe)

		assert(options.DispellableByMe == false, "the click turns by me off")
		assert(options.DispellableByRaid == false, "and by raid stays off rather than taking over")
		assert(byRaid:GetChecked() == false, "so its switch paints unchecked too")
	end)

	fw.it("leaves a switch with no Excludes behaving exactly as before", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local switch = SwitchOnTabWith(addon, addon.L["Under 1min"], addon.L["Dispellable by me"])
		local options = addon.Framework:GetSavedVars().Modules.FrameAuras.Debuffs

		assert(options.ShortOnly == true, "it ships on")

		switch:GetScript("OnClick")(switch)

		assert(options.ShortOnly == false, "and the switch turns it off")
		assert(options.DispellableByMe == true, "without touching a switch it isn't paired with")
	end)
end)

---The class buffs a client of one build ships, as ClassBuffs.lua builds them on load.
---@param addon table
---@param buildNumber number
---@return table
local function ClassBuffsOn(addon, buildNumber)
	local target = { Core = {}, Utils = { WoWEx = addon.Utils.WoWEx } }

	wow.setBuildNumber(buildNumber)

	local ok, err = pcall(assert(loadfile("src/Core/Auras/ClassBuffs.lua")), "MiniAuras", target)

	wow.setBuildNumber(120100)
	assert(ok, err)

	return target.Core.ClassBuffs
end

---Whether any line of text on the missing buff tab contains a fragment.
---@param addon table
---@param fragment string
---@return boolean
local function PageSays(addon, fragment)
	local page = addon.Config.TabController:GetContent("FrameAuras")

	for _, frame in ipairs(WowMock.Frames) do
		if Inside(frame, page) then
			for index = 1, frame:GetNumRegions() do
				local region = select(index, frame:GetRegions())

				if region.GetText and (region:GetText() or ""):find(fragment, 1, true) then
					return true
				end
			end
		end
	end

	return false
end

---Builds the page as a player of one class on the 1.x client.
---@param class string
---@return table addon
local function LoadForever(class)
	local addon = Load()
	local live = addon.Core.ClassBuffs
	local forever = ClassBuffsOn(addon, 16001)
	local realUnitClass = _G.UnitClass

	for token in pairs(live) do
		live[token] = nil
	end

	for token, list in pairs(forever) do
		live[token] = list
	end

	_G.UnitClass = function()
		return class, class
	end

	local ok, err = pcall(function()
		addon.Config:EnsureWindow()
	end)

	_G.UnitClass = realUnitClass
	assert(ok, err)

	return addon
end

fw.describe("Frame Auras page - the Pets switch", function()
	fw.it("writes its own setting and redraws only this module", function()
		local addon = Load()

		addon.Config:EnsureWindow()

		local options = addon.Framework:GetSavedVars().Modules.FrameAuras
		local switch = assert(SwitchFor(addon, addon.L["Pets"]), "the switch is on the page")
		local realApply = addon.Config.Apply
		local applied = {}

		addon.Config.Apply = function(self, settingsKey)
			applied[#applied + 1] = settingsKey or "everything"

			return realApply(self, settingsKey)
		end

		fw.eq(options.ShowPets, false, "it ships off")
		switch:GetScript("OnClick")(switch)
		addon.Config.Apply = realApply

		fw.eq(options.ShowPets, true)
		fw.eq(table.concat(applied, ","), "FrameAuras")
	end)

	fw.it("sits on the Enable in row, clear of the label before it", function()
		local addon = Load()
		local realCheckbox = addon.Framework.Checkbox

		addon.Framework.Checkbox = function(self, options)
			local checkbox = realCheckbox(self, options)

			-- Wider than a column, as the longest translated labels are.
			if options.LabelText == addon.L["Raid"] then
				checkbox.Text.GetStringWidth = function() return 300 end
			end

			return checkbox
		end

		addon.Config:EnsureWindow()
		addon.Framework.Checkbox = realCheckbox

		local raid = SwitchFor(addon, addon.L["Raid"])
		local pets = SwitchFor(addon, addon.L["Pets"])
		local _, _, _, raidX = raid:GetPoint(1)
		local _, _, _, petsX = pets:GetPoint(1)
		local _, petsTop = pets:GetPoint(2)
		local _, raidTop = raid:GetPoint(2)

		fw.not_nil(raidTop, "the row hangs off its first switch")
		fw.eq(petsTop, raidTop, "both switches share a line")
		assert(petsX >= raidX + raid:GetWidth() + 300 + 18, "the long label keeps its gap")
	end)
end)

fw.describe("Frame Auras page - the missing buff blurb", function()
	fw.it("names every buff a priest can be missing on the 1.x client", function()
		local addon = LoadForever("PRIEST")

		assert(PageSays(addon, "missing Spell 21562, Spell 14752"), "Fortitude and Spirit are both named")
		assert(not PageSays(addon, "has none of"), "and neither is an any-of buff")
	end)

	fw.it("says a paladin is marked when a member has none of the three blessings", function()
		local addon = LoadForever("PALADIN")

		assert(PageSays(addon, "has none of Spell 20217, Spell 19742, Spell 19740"),
			"Kings, Wisdom, and Might are named")
		assert(not PageSays(addon, "brings no group buff"), "so the page does not claim there is nothing")
	end)
end)

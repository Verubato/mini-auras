---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local L = addon.L
local config = addon.Config
local helpers = addon.Config.PanelHelpers
local spellListPage = addon.Config.SpellListPage
local moduleName = addon.Utils.ModuleName
local dbDefaults = addon.Config.Defaults
local classBuffs = addon.Core.ClassBuffs
local spells = addon.Modules.FrameAuras.Spells

local verticalSpacing = mini.VerticalSpacing
local horizontalSpacing = mini.HorizontalSpacing
local COLUMNS = 2
-- The two aura tabs lay their sliders three to a row, because the page has no height left for
-- another line.
local TRIPLE_COLUMNS = 3
-- A slider stacks its name and its value box above the bar, so it needs more clearance over it
-- than a control whose label sits beside it. Measured from the bar, which is what gets anchored.
local SLIDER_TOP_GAP = verticalSpacing * 2.5
local SLIDER_ROW_GAP = verticalSpacing * 3
-- How tall every tab's page is. The window measures its scroll range from the tab container once,
-- when the page is first shown, so a container that grew on a later tab change could never be
-- scrolled to. Sized inside the window's own viewport, so only the spell list needs a scrollbar.
local TAB_HEIGHT = 490

-- Past half a member frame's height the row covers the frame. A pet frame is short enough that its
-- icons may need all of it.
local BOUNDS = {
	Buffs = {
		Size = { Min = 15, Max = 50 },
		PetSize = { Min = 15, Max = 100 },
		MaxIcons = { Min = 1, Max = 9 },
		PerRow = { Min = 1, Max = 6 },
		Padding = { Min = 0, Max = 5 },
		FontScale = { Min = 0.5, Max = 2.0, Step = 0.05 },
	},
	Debuffs = {
		Size = { Min = 15, Max = 50 },
		PetSize = { Min = 15, Max = 100 },
		MaxIcons = { Min = 1, Max = 9 },
		PerRow = { Min = 1, Max = 6 },
		Padding = { Min = 0, Max = 5 },
		FontScale = { Min = 0.5, Max = 2.0, Step = 0.05 },
		LeadScale = { Min = 1.0, Max = 2.0, Step = 0.05 },
	},
	ClassBuff = {
		Size = { Min = 15, Max = 50 },
	},
}

-- The nine points a row can be pinned to, in reading order.
local ANCHOR_OPTIONS = {
	"TOPLEFT", "TOP", "TOPRIGHT",
	"LEFT", "CENTER", "RIGHT",
	"BOTTOMLEFT", "BOTTOM", "BOTTOMRIGHT",
}
-- No vertical grow. The live row would fill down its column where the preview fills across.
local GROW_OPTIONS = {
	"LEFT",
	"RIGHT",
	"CENTER",
	"LEFT_UP",
	"RIGHT_UP",
}
-- A compact unit frame is small enough that a wider range would only ever throw the row off it.
local OFFSET_RANGE = 50

local controlWidth
local tripleColumnWidth
local tripleControlWidth
-- The grid the switch rows are laid on, which the glow colour follows so it lines up with the
-- switch above it rather than sitting half a page out.
local switchColumnWidth

---@class FrameAurasConfig
local M = {}

config.FrameAuras = M

---@param parent table
---@param options table
---@param part string The FrameAuras sub-table this belongs to, which is where the range is.
---@param key string
---@param label string
---@param tooltip string
---@param width number? Overrides the page's own column width, for a row laid on a finer grid.
---@return SliderReturn
local function Slider(parent, options, part, key, label, tooltip, width)
	local range = BOUNDS[part][key]

	return helpers:BuildClampedSlider({
		Parent = parent,
		LabelText = label,
		Tooltip = tooltip,
		Min = range.Min,
		Max = range.Max,
		Step = range.Step,
		-- A fractional step has to clamp without rounding.
		Float = range.Step ~= nil and range.Step < 1,
		Default = dbDefaults.Modules.FrameAuras[part][key],
		Width = width or controlWidth,
		Target = options,
		Key = key,
		SettingsKey = moduleName.FrameAuras,
	})
end

---Lays the placement controls across one row of the switch grid.
---@param parent table
---@param options table
---@param below table The control the row hangs under.
---@param withGrow boolean Off for a display of one icon, which has nothing to grow.
---@return table anchorDropdown What the section below hangs off.
local function PlacementRow(parent, options, below, withGrow)
	local width = switchColumnWidth - horizontalSpacing

	local anchorDdl = helpers:BuildLabelledDropdown({
		Parent = parent,
		LabelText = L["Anchor"],
		Tooltip = L["Which point of the unit frame this is pinned to."],
		Items = ANCHOR_OPTIONS,
		Target = options,
		Key = "Anchor",
		Width = width,
		SettingsKey = moduleName.FrameAuras,
	})

	anchorDdl.Label:SetPoint("TOPLEFT", below, "BOTTOMLEFT", 0, -verticalSpacing * 2)

	local offsetColumn = 1

	if withGrow then
		local growDdl = helpers:BuildGrowDropdown({
			Parent = parent,
			Items = GROW_OPTIONS,
			Target = options,
			Key = "Grow",
			Width = width,
			SettingsKey = moduleName.FrameAuras,
		})

		growDdl.Label:SetPoint("TOPLEFT", anchorDdl.Label, "TOPLEFT", switchColumnWidth, 0)
		offsetColumn = 2
	end

	local offsetX = helpers:BuildOffsetSliders({
		Parent = parent,
		Offset = options.Offset,
		Width = width,
		Range = OFFSET_RANGE,
		SettingsKey = moduleName.FrameAuras,
	})

	-- A dropdown and a slider both sit the same distance under their own label, so lining the two
	-- up puts every label on the row at one height.
	offsetX.Slider:SetPoint("TOPLEFT", anchorDdl, "TOPLEFT", switchColumnWidth * offsetColumn, 0)

	return anchorDdl
end

---@param content table
---@param options FrameAurasBuffOptions
local function BuildBuffs(content, options)
	local blurb = mini:TextBlock({
		Parent = content,
		Lines = {
			L["Replaces Blizzard's buff row, in the bottom right corner of each party and raid frame."],
		},
	})

	blurb:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	blurb:SetPoint("RIGHT", content, "RIGHT", 0, 0)

	-- The filter switches combine, so an icon has to get past all of them to reach the row.
	local top, switches = helpers:BuildSwitchRow(content, options, {
		{
			Key = "Enabled",
			Label = L["Enable"],
			Tooltip = L["Replaces Blizzard's buffs on the party and raid frames with these ones."],
		},
		{
			Key = "Filtered",
			Label = L["Filtered"],
			Tooltip = L["Shows only the spells picked on the Spells tab."],
		},
		{
			Key = "Mine",
			Label = L["Mine"],
			Tooltip = L["Shows only the buffs you cast yourself."],
		},
		{
			Key = "ShortOnly",
			Label = L["Under 1min"],
			Tooltip = L["Shows only the buffs that run for less than a minute, which drops the raid buffs and the flasks."],
		},
		{
			Key = "ShowImportant",
			Label = L["Important"],
			Tooltip = L["Includes important buffs."],
		},
		{
			Key = "ShowDefensives",
			Label = L["Defensives"],
			Tooltip = L["Includes defensive buffs."],
		},
		{
			Key = "EnableNumbers",
			Label = L["Show numbers"],
			Tooltip = L["Shows cooldown numbers."],
		},
		{
			Key = "CenterStacks",
			Label = L["Centre stacks"],
			Tooltip = L["Show the stack count in the middle of the icon instead of the countdown text."],
		},
		{
			Key = "ReverseCooldown",
			Label = L["Reverse swipe"],
			Tooltip = L["Reverses the direction of the cooldown swipe animation."],
		},
		{
			Key = "PandemicGlow",
			Label = L["Pandemic glow"],
			Tooltip = L["Lights a heal-over-time up as its refresh window opens, so a refresh lands on time rather than early."],
		},
	}, blurb, moduleName.FrameAuras)

	local layout = helpers:BuildDivider(content, L["Layout"], top)

	local size = Slider(content, options, "Buffs", "Size", L["Icon size"],
		L["Icon height as a percentage of the unit frame's own height."], tripleControlWidth)
	size.Slider:SetPoint("TOPLEFT", layout, "BOTTOMLEFT", 0, -SLIDER_TOP_GAP)

	local petSize = Slider(content, options, "Buffs", "PetSize", L["Pet icon size"],
		L["Icon height on pet frames, as a percentage of the pet frame's own height."], tripleControlWidth)
	petSize.Slider:SetPoint("TOPLEFT", size.Slider, "TOPLEFT", tripleColumnWidth, 0)

	local maxIcons = Slider(content, options, "Buffs", "MaxIcons", L["Max icons"],
		L["How many icons this row may show at once."], tripleControlWidth)
	maxIcons.Slider:SetPoint("TOPLEFT", size.Slider, "TOPLEFT", tripleColumnWidth * 2, 0)

	local perRow = Slider(content, options, "Buffs", "PerRow", L["Icons per row"],
		L["How many icons fit on one row before the next one starts."], tripleControlWidth)
	perRow.Slider:SetPoint("TOPLEFT", size.Slider, "BOTTOMLEFT", 0, -SLIDER_ROW_GAP)

	local padding = Slider(content, options, "Buffs", "Padding", L["Icon Padding"],
		L["Space between icons."], tripleControlWidth)
	padding.Slider:SetPoint("TOPLEFT", perRow.Slider, "TOPLEFT", tripleColumnWidth, 0)

	local fontScale = Slider(content, options, "Buffs", "FontScale", L["Font Scale"],
		L["Scales this row's countdown and stack count text."], tripleControlWidth)
	fontScale.Slider:SetPoint("TOPLEFT", perRow.Slider, "TOPLEFT", tripleColumnWidth * 2, 0)

	PlacementRow(content, options, perRow.Slider, true)

	local pandemic = switches.PandemicGlow

	local swatch = mini:ColorSwatch({
		Parent = content,
		LabelText = L["Pandemic colour"],
		Tooltip = L["The colour a heal-over-time lights up in as its refresh window opens."],
		HasOpacity = false,
		GetValue = function()
			local color = options.PandemicColor

			return color.R, color.G, color.B, 1
		end,
		SetValue = function(r, g, b)
			local color = options.PandemicColor
			color.R, color.G, color.B = r, g, b
			config:Apply(moduleName.FrameAuras)
		end,
	})

	swatch:SetPoint("TOPLEFT", pandemic, "TOPLEFT", switchColumnWidth, 0)
end

---@param content table
local function BuildSpells(content)
	local blurb = mini:TextBlock({
		Parent = content,
		Lines = {
			L["The list the buff row's Filtered switch draws from. With it off, every buff reaches the corner."],
		},
	})

	blurb:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	blurb:SetPoint("RIGHT", content, "RIGHT", 0, 0)

	local tracked = helpers:BuildDivider(content, L["Tracked buffs"], blurb)

	spellListPage:Build(content, tracked, spells, moduleName.FrameAuras)
end

---@param content table
---@param options FrameAurasDebuffOptions
local function BuildDebuffs(content, options)
	local blurb = mini:TextBlock({
		Parent = content,
		Lines = {
			L["Replaces Blizzard's debuff row, in the bottom left corner of each party and raid frame."],
		},
	})

	blurb:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	blurb:SetPoint("RIGHT", content, "RIGHT", 0, 0)

	local top = helpers:BuildSwitchRow(content, options, {
		{
			Key = "Enabled",
			Label = L["Enable"],
			Tooltip = L["Replaces Blizzard's debuffs on the party and raid frames with these ones."],
		},
		{
			Key = "DispellableByMe",
			Label = L["Dispellable by me"],
			Tooltip = L["Shows only the debuffs your own spec can dispel."],
			Excludes = "DispellableByRaid",
		},
		{
			Key = "DispellableByRaid",
			Label = L["Dispellable by raid"],
			Tooltip = L["Shows only the debuffs somebody in the group can dispel."],
			Excludes = "DispellableByMe",
		},
		{
			Key = "ShortOnly",
			Label = L["Under 1min"],
			Tooltip = L["Shows only the debuffs that run for less than a minute."],
		},
		{
			Key = "ShowCrowdControl",
			Label = L["Crowd control"],
			Tooltip = L["Shows crowd control debuffs."],
		},
		{
			Key = "ColorByDispelType",
			Label = L["Dispel colours"],
			Tooltip = L["Change the colour of the glow/border based on the type of debuff."],
		},
		{
			Key = "EnableNumbers",
			Label = L["Show numbers"],
			Tooltip = L["Shows cooldown numbers."],
		},
		{
			Key = "LeadNumbersOnly",
			Label = L["CC numbers only"],
			Tooltip = L["Keeps the cooldown numbers on crowd control and boss debuffs only. Other debuffs still show their stacks. Needs Show numbers on."],
		},
		{
			Key = "CenterStacks",
			Label = L["Centre stacks"],
			Tooltip = L["Show the stack count in the middle of the icon instead of the countdown text."],
		},
		{
			Key = "ReverseCooldown",
			Label = L["Reverse swipe"],
			Tooltip = L["Reverses the direction of the cooldown swipe animation."],
		},
	}, blurb, moduleName.FrameAuras)

	local layout = helpers:BuildDivider(content, L["Layout"], top)

	local size = Slider(content, options, "Debuffs", "Size", L["Icon size"],
		L["Icon height as a percentage of the unit frame's own height."], tripleControlWidth)
	size.Slider:SetPoint("TOPLEFT", layout, "BOTTOMLEFT", 0, -SLIDER_TOP_GAP)

	local petSize = Slider(content, options, "Debuffs", "PetSize", L["Pet icon size"],
		L["Icon height on pet frames, as a percentage of the pet frame's own height."], tripleControlWidth)
	petSize.Slider:SetPoint("TOPLEFT", size.Slider, "TOPLEFT", tripleColumnWidth, 0)

	local maxIcons = Slider(content, options, "Debuffs", "MaxIcons", L["Max icons"],
		L["How many icons this row may show at once."], tripleControlWidth)
	maxIcons.Slider:SetPoint("TOPLEFT", size.Slider, "TOPLEFT", tripleColumnWidth * 2, 0)

	local perRow = Slider(content, options, "Debuffs", "PerRow", L["Icons per row"],
		L["How many icons fit on one row before the next one starts."], tripleControlWidth)
	perRow.Slider:SetPoint("TOPLEFT", size.Slider, "BOTTOMLEFT", 0, -SLIDER_ROW_GAP)

	local padding = Slider(content, options, "Debuffs", "Padding", L["Icon Padding"],
		L["Space between icons."], tripleControlWidth)
	padding.Slider:SetPoint("TOPLEFT", perRow.Slider, "TOPLEFT", tripleColumnWidth, 0)

	local fontScale = Slider(content, options, "Debuffs", "FontScale", L["Font Scale"],
		L["Scales this row's countdown and stack count text."], tripleControlWidth)
	fontScale.Slider:SetPoint("TOPLEFT", perRow.Slider, "TOPLEFT", tripleColumnWidth * 2, 0)

	local leadScale = Slider(content, options, "Debuffs", "LeadScale", L["Lead size"],
		L["How large crowd control and boss debuffs are drawn, compared with the rest of the row."], tripleControlWidth)
	leadScale.Slider:SetPoint("TOPLEFT", perRow.Slider, "BOTTOMLEFT", 0, -SLIDER_ROW_GAP)

	PlacementRow(content, options, leadScale.Slider, true)
end

---What the player's class brings, as names the page can quote. A buff cleared by any one of several
---spells names each of them, and the rest name themselves.
---@return string[] missing Buffs a member can be missing.
---@return string[] none Spells of which a member needs at least one.
local function PlayerBuffNames()
	local _, class = UnitClass("player")
	local missing, none = {}, {}

	for _, buff in ipairs(class and classBuffs[class] or {}) do
		if buff.Alternatives then
			for _, spellId in ipairs(buff.Alternatives) do
				none[#none + 1] = C_Spell.GetSpellName(spellId)
			end
		else
			missing[#missing + 1] = C_Spell.GetSpellName(buff.Icon)
		end
	end

	return missing, none
end

---@param content table
---@param options FrameAurasClassBuffOptions
local function BuildClassBuff(content, options)
	local missing, none = PlayerBuffNames()
	local lines = {}

	if #missing > 0 then
		lines[#lines + 1] = L["Marks a party or raid frame whose member is missing %s."]
			:format(table.concat(missing, ", "))
	end

	if #none > 0 then
		lines[#lines + 1] = L["Marks a party or raid frame whose member has none of %s."]
			:format(table.concat(none, ", "))
	end

	if #lines == 0 then
		lines[1] = L["Your class brings no group buff, so there is nothing for this to mark."]
	end

	local blurb = mini:TextBlock({
		Parent = content,
		Lines = lines,
	})

	blurb:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
	blurb:SetPoint("RIGHT", content, "RIGHT", 0, 0)

	local top = helpers:BuildSwitchRow(content, options, {
		{
			Key = "Enabled",
			Label = L["Enable"],
			Tooltip = L["Puts the buff's own icon on the frame while the member is without it."],
		},
		{
			Key = "InstancesOnly",
			Label = L["Instances only"],
			Tooltip = L["Only marks a frame inside an instance, where a missing group buff costs something."],
		},
		{
			Key = "Glow",
			Label = L["Glow icons"],
			Tooltip = L["Show a glow around the icons."],
		},
		{
			Key = "Desaturate",
			Label = L["Desaturate"],
			Tooltip = L["Drains the colour from the missing buff icons."],
		},
	}, blurb, moduleName.FrameAuras)

	local size = Slider(content, options, "ClassBuff", "Size", L["Icon size"],
		L["Icon height as a percentage of the unit frame's own height."])
	size.Slider:SetPoint("TOPLEFT", top, "BOTTOMLEFT", 0, -SLIDER_TOP_GAP)

	PlacementRow(content, options, size.Slider, false)
end

---@param panel table
function M:Build(panel)
	controlWidth = mini:ColumnWidth(COLUMNS, 0, 0) - horizontalSpacing
	tripleColumnWidth = mini:ColumnWidth(TRIPLE_COLUMNS, 0, 0)
	tripleControlWidth = tripleColumnWidth - horizontalSpacing
	switchColumnWidth = mini:ColumnWidth(helpers.SwitchColumns, 0, 0)

	local db = mini:GetSavedVars()
	local options = db.Modules.FrameAuras

	local enabledDivider = mini:Divider({
		Parent = panel,
		Text = L["Enable in"],
	})
	enabledDivider:SetPoint("LEFT", panel, "LEFT")
	enabledDivider:SetPoint("RIGHT", panel, "RIGHT")
	enabledDivider:SetPoint("TOP", panel, "TOP", 0, 0)

	local showPets = helpers:BuildSwitch(panel, options, "ShowPets", L["Pets"],
		L["Shows these buffs and debuffs on party and raid pet frames too."], nil, moduleName.FrameAuras)
	local enabledEverywhere = helpers:BuildEnableRow(panel, enabledDivider, options.Enabled, nil,
		moduleName.FrameAuras, showPets)

	local tabContainer = CreateFrame("Frame", nil, panel)
	tabContainer:SetPoint("TOPLEFT", enabledEverywhere, "BOTTOMLEFT", 0, -verticalSpacing)
	tabContainer:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, 0)
	tabContainer:SetHeight(TAB_HEIGHT + 34)

	local tabs = {
		{ Key = "buffs", Title = L["Buffs"] },
		{ Key = "debuffs", Title = L["Debuffs"] },
		{ Key = "classbuff", Title = L["Missing Buff"] },
		{ Key = "spells", Title = L["Spells"] },
	}

	local builders = {
		buffs = function(content) BuildBuffs(content, options.Buffs) end,
		debuffs = function(content) BuildDebuffs(content, options.Debuffs) end,
		classbuff = function(content) BuildClassBuff(content, options.ClassBuff) end,
		spells = BuildSpells,
	}

	local tabCtrl = mini:CreateTabs({
		Parent = tabContainer,
		TabHeight = 28,
		StripHeight = 34,
		TabFitToParent = true,
		ContentInsets = { Top = verticalSpacing },
		Tabs = tabs,
	})

	for key, build in pairs(builders) do
		local content = tabCtrl:GetContent(key)

		if content then
			local page = CreateFrame("Frame", nil, content)
			page:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
			page:SetPoint("TOPRIGHT", content, "TOPRIGHT", 0, 0)
			page:SetHeight(TAB_HEIGHT)
			build(page)
		end
	end
end

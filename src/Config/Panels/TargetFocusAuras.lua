---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local L = addon.L
local config = addon.Config
local helpers = addon.Config.PanelHelpers
local moduleName = addon.Utils.ModuleName
local dbDefaults = addon.Config.Defaults

local verticalSpacing = mini.VerticalSpacing
local horizontalSpacing = mini.HorizontalSpacing
local COLUMNS = 2
local TRIPLE_COLUMNS = 3
-- A slider stacks its name and its value box above the bar, so it needs more clearance over it.
local SLIDER_TOP_GAP = verticalSpacing * 2.5
local SLIDER_ROW_GAP = verticalSpacing * 3

-- The frames are a fixed size, so the icons are given one in pixels.
local BOUNDS = {
	Size = { Min = 12, Max = 40 },
	OtherSize = { Min = 12, Max = 40 },
	MaxIcons = { Min = 1, Max = 32 },
	PerRow = { Min = 1, Max = 12 },
	FontScale = { Min = 0.5, Max = 2.0, Step = 0.05 },
}

---@class TargetFocusAurasConfig
local M = {}

config.TargetFocusAuras = M

---@param panel table
function M:Build(panel)
	local db = mini:GetSavedVars()
	local options = db.Modules.TargetFocusAuras
	local columnWidth = mini:ColumnWidth(COLUMNS, 0, 0)
	local tripleColumnWidth = mini:ColumnWidth(TRIPLE_COLUMNS, 0, 0)

	---@param key string
	---@param label string
	---@param tooltip string
	---@param width number
	---@return SliderReturn
	local function Slider(key, label, tooltip, width)
		local range = BOUNDS[key]

		return helpers:BuildClampedSlider({
			Parent = panel,
			LabelText = label,
			Tooltip = tooltip,
			Min = range.Min,
			Max = range.Max,
			Step = range.Step,
			-- A fractional step has to clamp without rounding.
			Float = range.Step ~= nil and range.Step < 1,
			Default = dbDefaults.Modules.TargetFocusAuras[key],
			Width = width - horizontalSpacing,
			Target = options,
			Key = key,
			SettingsKey = moduleName.TargetFocusAuras,
		})
	end

	local blurb = mini:TextBlock({
		Parent = panel,
		Lines = {
			L["Replaces Blizzard's auras on the target and focus frames with these ones."],
			L["Debuffs come first on an enemy, and buffs come first on a friend. The second row moves up when the first is empty."],
			L["Filtered draws from the spell list under Frame Auras, on the Spells tab."],
		},
	})

	blurb:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
	blurb:SetPoint("RIGHT", panel, "RIGHT", 0, 0)

	local enabledDivider = helpers:BuildDivider(panel, L["Enable in"], blurb)
	local enabledRow = helpers:BuildEnableRow(panel, enabledDivider, options.Enabled, nil,
		moduleName.TargetFocusAuras)

	local settings = helpers:BuildDivider(panel, L["Settings"], enabledRow)

	local top = helpers:BuildSwitchRow(panel, options, {
		{
			Key = "Filtered",
			Label = L["Filtered"],
			Tooltip = L["Filtered draws from the spell list under Frame Auras, on the Spells tab."],
		},
		{
			Key = "ShortBuffsOnly",
			Label = L["Only short buffs"],
			Tooltip = L["Hides buffs that run longer than two minutes, which is most of what a target is carrying around."],
		},
		{
			Key = "MyBuffs",
			Label = L["My buffs"],
			Tooltip = L["On a unit you can help, shows only the buffs you cast yourself."],
		},
		{
			Key = "MyDebuffs",
			Label = L["My debuffs"],
			Tooltip = L["On a unit you cannot help, shows only the debuffs you applied yourself."],
		},
		{
			Options = options.Buffs,
			Key = "EnableNumbers",
			Label = L["Show buff numbers"],
			Tooltip = L["Shows cooldown numbers on buffs. Debuffs always show theirs."],
		},
	}, settings, moduleName.TargetFocusAuras)

	local size = Slider("Size", L["My aura size"],
		L["Icon height in pixels for the auras you or your pet cast, and for every buff on yourself."], columnWidth)
	size.Slider:SetPoint("TOPLEFT", top, "BOTTOMLEFT", 0, -SLIDER_TOP_GAP)

	local otherSize = Slider("OtherSize", L["Other aura size"],
		L["Icon height in pixels for the auras other people cast."], columnWidth)
	otherSize.Slider:SetPoint("TOPLEFT", size.Slider, "TOPLEFT", columnWidth, 0)

	local maxIcons = Slider("MaxIcons", L["Max icons"],
		L["How many of your own auras each row may show at once, and as many again of everyone else's."], tripleColumnWidth)
	maxIcons.Slider:SetPoint("TOPLEFT", size.Slider, "BOTTOMLEFT", 0, -SLIDER_ROW_GAP)

	local perRow = Slider("PerRow", L["Icons per row"],
		L["How many icons fit on one row before the next one starts."], tripleColumnWidth)
	perRow.Slider:SetPoint("TOPLEFT", maxIcons.Slider, "TOPLEFT", tripleColumnWidth, 0)

	local fontScale = Slider("FontScale", L["Font Scale"],
		L["Scales this row's countdown and stack count text."], tripleColumnWidth)
	fontScale.Slider:SetPoint("TOPLEFT", maxIcons.Slider, "TOPLEFT", tripleColumnWidth * 2, 0)

	local purge = helpers:BuildDivider(panel, L["Purgeable buffs"], maxIcons.Slider)

	local purgeGlow = helpers:BuildSwitch(panel, options, "PurgeGlow", L["Purge glow"],
		L["Lights up the buffs on an enemy that you can take off."], nil, moduleName.TargetFocusAuras)
	purgeGlow:SetPoint("TOPLEFT", purge, "BOTTOMLEFT", 0, -verticalSpacing)

	local switchWidth = mini:ColumnWidth(helpers.SwitchColumns, 0, 0)
	local UpdateSwatch

	local customColor = mini:Checkbox({
		Parent = panel,
		LabelText = L["Custom glow colour"],
		Tooltip = L["Lights them up in a colour you pick, in place of the game's own gold."],
		GetValue = function()
			return options.PurgeCustomColor == true
		end,
		SetValue = function(value)
			options.PurgeCustomColor = value == true
			UpdateSwatch()
			config:Apply(moduleName.TargetFocusAuras)
		end,
	})
	customColor:SetPoint("TOPLEFT", purgeGlow, "TOPLEFT", switchWidth, 0)

	local swatch = mini:ColorSwatch({
		Parent = panel,
		LabelText = L["Glow colour"],
		Tooltip = L["The colour a buff you can take off an enemy lights up in."],
		HasOpacity = false,
		GetValue = function()
			local color = options.PurgeColor

			return color.R, color.G, color.B, 1
		end,
		SetValue = function(r, g, b)
			local color = options.PurgeColor
			color.R, color.G, color.B = r, g, b
			config:Apply(moduleName.TargetFocusAuras)
		end,
	})

	swatch:SetPoint("TOPLEFT", customColor, "TOPLEFT", switchWidth, 0)

	-- The colour does nothing until it is asked for, so the swatch goes away with the switch.
	function UpdateSwatch()
		local shown = options.PurgeCustomColor == true

		swatch:SetShown(shown)
		swatch.Label:SetShown(shown)
	end

	UpdateSwatch()
	panel.OnMiniRefresh = UpdateSwatch
end

---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local L = addon.L
local verticalSpacing = mini.VerticalSpacing
local horizontalSpacing = mini.HorizontalSpacing
local config = addon.Config
local helpers = addon.Config.PanelHelpers
local dbDefaults = addon.Config.Defaults
local moduleName = addon.Utils.ModuleName

local ANCHOR_OPTIONS = { "LEFT", "RIGHT" }

---@class TrinketsConfig
local M = {}

config.Trinkets = M

function M:Build(panel)
	local db = mini:GetSavedVars()
	local columns = 3
	local columnWidth = mini:ColumnWidth(columns, 0, 0)
	local enabled = mini:Checkbox({
		Parent = panel,
		LabelText = L["Enabled"],
		Tooltip = L["Whether to enable or disable this module."],
		GetValue = function()
			return db.Modules.Trinkets.Enabled.Always
		end,
		SetValue = function(value)
			db.Modules.Trinkets.Enabled.Always = value
			config:Apply(moduleName.Trinkets)
		end,
	})

	enabled:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)

	local excludePlayerChk = mini:Checkbox({
		Parent = panel,
		LabelText = L["Exclude self"],
		Tooltip = L["Exclude yourself from showing trinket icons."],
		GetValue = function()
			return db.Modules.Trinkets.ExcludePlayer
		end,
		SetValue = function(value)
			db.Modules.Trinkets.ExcludePlayer = value
			config:Apply(moduleName.Trinkets)
		end,
	})

	excludePlayerChk:SetPoint("TOP", enabled, "TOP", 0, 0)
	excludePlayerChk:SetPoint("LEFT", panel, "LEFT", columnWidth, 0)

	local colorSwatch = mini:ColorSwatch({
		Parent = panel,
		LabelText = L["Colour"],
		Tooltip = L["Change the colour of the icon's glow and border."],
		HasOpacity = false,
		GetValue = function()
			local color = db.Modules.Trinkets.Icons.Color
			return color.R, color.G, color.B, color.A
		end,
		SetValue = function(r, g, b, a)
			local color = db.Modules.Trinkets.Icons.Color
			color.R, color.G, color.B, color.A = r, g, b, a
			config:Apply(moduleName.Trinkets)
		end,
	})

	local settingsDivider = mini:Divider({
		Parent = panel,
		Text = L["Settings"],
	})
	settingsDivider:SetPoint("LEFT", panel, "LEFT")
	settingsDivider:SetPoint("RIGHT", panel, "RIGHT")
	settingsDivider:SetPoint("TOP", enabled, "BOTTOM", 0, -verticalSpacing)

	local borderChk = mini:Checkbox({
		Parent = panel,
		LabelText = L["Show border"],
		Tooltip = L["Draw a border around the icons."],
		GetValue = function()
			return db.Modules.Trinkets.Icons.Border
		end,
		SetValue = function(value)
			db.Modules.Trinkets.Icons.Border = value
			config:Apply(moduleName.Trinkets)
		end,
	})

	borderChk:SetPoint("TOPLEFT", settingsDivider, "BOTTOMLEFT", 0, -verticalSpacing)

	-- Beside the border toggle it feeds, in Settings rather than up in the enable row.
	-- Centred on the row: the swatch is shorter than a checkbox, so sharing its TOP edge
	-- leaves it sitting low against the labels.
	colorSwatch:SetPoint("LEFT", panel, "LEFT", columnWidth, 0)
	colorSwatch:SetPoint("TOP", borderChk, "TOP", 0,
		-math.floor((borderChk:GetHeight() - colorSwatch:GetHeight()) / 2))

	local hideSwipeChk = mini:Checkbox({
		Parent = panel,
		LabelText = L["Hide swipe"],
		Tooltip = L["Hide the cooldown swipe on the trinket icon. The countdown text stays."],
		GetValue = function()
			return db.Modules.Trinkets.Icons.HideSwipe
		end,
		SetValue = function(value)
			db.Modules.Trinkets.Icons.HideSwipe = value
			config:Apply(moduleName.Trinkets)
		end,
	})

	hideSwipeChk:SetPoint("TOPLEFT", borderChk, "BOTTOMLEFT", 0, -verticalSpacing)

	local desaturateChk = mini:Checkbox({
		Parent = panel,
		LabelText = L["Desaturate on cooldown"],
		Tooltip = L["Draw the trinket icon in grey while it is on cooldown."],
		GetValue = function()
			return db.Modules.Trinkets.Icons.Desaturate
		end,
		SetValue = function(value)
			db.Modules.Trinkets.Icons.Desaturate = value
			config:Apply(moduleName.Trinkets)
		end,
	})

	desaturateChk:SetPoint("TOP", hideSwipeChk, "TOP", 0, 0)
	desaturateChk:SetPoint("LEFT", panel, "LEFT", columnWidth, 0)

	local iconSizeSlider = helpers:BuildClampedSlider({
		Parent = panel,
		LabelText = L["Icon Size"],
		Tooltip = L["Width and height of each icon."],
		Min = 10,
		Max = 100,
		Default = dbDefaults.Modules.Trinkets.Icons.Size,
		Width = columns * columnWidth - horizontalSpacing,
		Target = db.Modules.Trinkets.Icons,
		Key = "Size",
		SettingsKey = moduleName.Trinkets,
	})

	iconSizeSlider.Slider:SetPoint("TOPLEFT", hideSwipeChk, "BOTTOMLEFT", 4, -verticalSpacing * 2)

	local fontScaleSlider = helpers:BuildClampedSlider({
		Parent = panel,
		LabelText = L["Font Scale"],
		Tooltip = L["Scales this module's countdown text, leaving the icon size alone."],
		Min = 0.5,
		Max = 2.0,
		Step = 0.05,
		Default = dbDefaults.Modules.Trinkets.FontScale,
		Fallback = dbDefaults.Modules.Trinkets.FontScale,
		Float = true,
		Width = columns * columnWidth - horizontalSpacing,
		Target = db.Modules.Trinkets,
		Key = "FontScale",
		SettingsKey = moduleName.Trinkets,
	})

	fontScaleSlider.Slider:SetPoint("TOPLEFT", iconSizeSlider.Slider, "BOTTOMLEFT", 0, -verticalSpacing * 3)

	local anchorDdl = helpers:BuildLabelledDropdown({
		Parent = panel,
		LabelText = L["Anchor"],
		Tooltip = L["Which side of the unit frame the icon sits on."],
		Items = ANCHOR_OPTIONS,
		Target = db.Modules.Trinkets,
		Key = "Anchor",
		Width = (columns / 2) * columnWidth - horizontalSpacing,
		SettingsKey = moduleName.Trinkets,
	})

	anchorDdl.Label:SetPoint("TOPLEFT", fontScaleSlider.Slider, "BOTTOMLEFT", 0, -verticalSpacing * 3)

	local offsetXSlider = helpers:BuildOffsetSliders({
		Parent = panel,
		Offset = db.Modules.Trinkets.Offset,
		Width = (columns / 2) * columnWidth - horizontalSpacing,
		Range = 200,
		SettingsKey = moduleName.Trinkets,
	})

	offsetXSlider.Slider:SetPoint("TOPLEFT", anchorDdl, "BOTTOMLEFT", 0, -verticalSpacing * 3)

	local lines = mini:TextBlock({
		Parent = panel,
		Lines = {
			L["Limitations:"],
			L[" - Doesn't work if your team mates trinket in the starting room."],
			L[" - Only works inside arena."],
		},
	})

	lines:SetPoint("TOPLEFT", offsetXSlider.Slider, "BOTTOMLEFT", 0, -verticalSpacing * 2)

	M.Panel = panel
end

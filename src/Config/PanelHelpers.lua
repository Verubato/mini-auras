---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local L = addon.L
local config = addon.Config
local auraContainerDisplay = addon.Core.AuraContainerDisplay
local wowEx = addon.Utils.WoWEx
local verticalSpacing = mini.VerticalSpacing
local horizontalSpacing = mini.HorizontalSpacing
local COLOR_MODE = auraContainerDisplay.ColorMode
local COLOR_MODES = {
	COLOR_MODE.None,
	COLOR_MODE.Dispel,
	COLOR_MODE.Custom,
}
-- The text sits behind functions because the locale can change after this file loads, so every
-- lookup has to happen at build time. Literal keys keep them visible to the locale checker.
local ENABLE_ROW = {
	{
		Key = "World",
		Label = function() return L["World"] end,
		Tooltip = function() return L["Enable this module in the open world."] end,
	},
	{
		Key = "Arena",
		Label = function() return L["Arena"] end,
		Tooltip = function() return L["Enable this module in arena."] end,
		Available = function() return wowEx:HasArena() end,
	},
	{
		Key = "BattleGrounds",
		Label = function() return L["Battlegrounds"] end,
		Tooltip = function() return L["Enable this module in battlegrounds."] end,
	},
	{
		Key = "Dungeons",
		Label = function() return L["Dungeons"] end,
		Tooltip = function() return L["Enable this module in dungeons."] end,
	},
	{
		Key = "Raid",
		Label = function() return L["Raid"] end,
		Tooltip = function() return L["Enable this module in raids."] end,
	},
}
local ENABLE_ROW_COLUMNS = 5
-- The least room for a switch's label past its text, counting the 6px the switch puts before it.
local ENABLE_ROW_LABEL_GAP = 18
local SPELL_ICON_SIZE = 18
-- Every row of switches is laid on the same grid, whether it fills it or not, so a switch sits
-- in the same place from one page to the next.
local SWITCH_COLUMNS = 4
-- What one line of switches costs, for a row that wraps onto a second.
local SWITCH_ROW_HEIGHT = 20

---@class PanelHelpers
local M = {}

addon.Config.PanelHelpers = M
M.SwitchColumns = SWITCH_COLUMNS

local function ColorModeText(mode)
	if mode == COLOR_MODE.Dispel then
		return L["Dispel colours"]
	end

	if mode == COLOR_MODE.Custom then
		return L["Custom"]
	end

	return L["None"]
end

---Builds the per-context enable checkboxes on one row, on a grid of at least five columns, so
---checkbox rows line up across pages.
---@param parent table
---@param anchor table? Frame the row hangs below; nil starts the row at the parent's top left.
---@param enabled table The module's Enabled table, written in place.
---@param tooltips table<string, string>? Per-context tooltip overrides, keyed like Enabled.
---@param settingsKey string? ModuleName value scoping the refresh to the module that changed.
---@param extra table? A switch built by the caller that takes the column after the last place.
---@return table firstCheckbox
function M:BuildEnableRow(parent, anchor, enabled, tooltips, settingsKey, extra)
	local switches = {}

	for _, entry in ipairs(ENABLE_ROW) do
		if not entry.Available or entry.Available() then
			local key = entry.Key

			switches[#switches + 1] = mini:Checkbox({
				Parent = parent,
				LabelText = entry.Label(),
				Tooltip = tooltips and tooltips[key] or entry.Tooltip(),
				GetValue = function()
					return enabled[key]
				end,
				SetValue = function(value)
					enabled[key] = value
					config:Apply(settingsKey)
				end,
			})
		end
	end

	switches[#switches + 1] = extra

	local columnWidth = mini:ColumnWidth(math.max(ENABLE_ROW_COLUMNS, #switches), 0, 0)
	local first = switches[1]
	local previousEnd = 0

	for index, checkbox in ipairs(switches) do
		-- Six columns are too narrow for the longest translated labels.
		local x = math.max(columnWidth * (index - 1), previousEnd)

		if index > 1 then
			checkbox:SetPoint("LEFT", parent, "LEFT", x, 0)
			checkbox:SetPoint("TOP", first, "TOP", 0, 0)
		elseif anchor then
			checkbox:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -verticalSpacing)
		else
			checkbox:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
		end

		local label = mini.GUI.GetCheckboxLabel(checkbox)
		previousEnd = x + checkbox:GetWidth() + (label and label:GetStringWidth() or 0) + ENABLE_ROW_LABEL_GAP
	end

	return first
end

---@param parent table
---@param text string
---@param below table?
---@return table
function M:BuildDivider(parent, text, below)
	local divider = mini:Divider({ Parent = parent, Text = text })

	divider:SetPoint("LEFT", parent, "LEFT", 0, 0)
	divider:SetPoint("RIGHT", parent, "RIGHT", 0, 0)

	if below then
		divider:SetPoint("TOP", below, "BOTTOM", 0, -verticalSpacing * 2)
	else
		divider:SetPoint("TOP", parent, "TOP", 0, 0)
	end

	return divider
end

---A checkbox over one boolean setting of an option table.
---@param parent table
---@param options table
---@param key string
---@param label string
---@param tooltip string
---@param excludes string? A key on the same table this one clears when it turns on.
---@param settingsKey string ModuleName value scoping the refresh to the module that changed.
---@return table
function M:BuildSwitch(parent, options, key, label, tooltip, excludes, settingsKey)
	local checkbox

	checkbox = mini:Checkbox({
		Parent = parent,
		LabelText = label,
		Tooltip = tooltip,
		GetValue = function()
			return options[key] == true
		end,
		SetValue = function(value)
			options[key] = value == true

			if options[key] and excludes then
				options[excludes] = false
			end

			config:Apply(settingsKey)

			-- The paired switch, if this row wired one on, paints from the same table but has no
			-- way to notice this one wrote to it.
			if checkbox.__pairedControl then
				checkbox.__pairedControl.MiniRefresh()
			end
		end,
	})

	return checkbox
end

---Lays a tab's switches across the shared grid, where a spec's Excludes names another key on the row
---that switching this one on clears.
---@param parent table
---@param options table
---@param specs { Key: string, Label: string, Tooltip: string, Excludes: string?, Options: table? }[]
---@param anchor table? Frame the row hangs below; nil pins it to the page's top left.
---@param settingsKey string ModuleName value scoping the refresh to the module that changed.
---@return table bottomLeft The switch that starts the last line.
---@return table<string, table> byKey Every switch of the row by its key.
function M:BuildSwitchRow(parent, options, specs, anchor, settingsKey)
	local width = mini:ColumnWidth(SWITCH_COLUMNS, 0, 0)
	local first
	-- The switch starting the last line, which the section below hangs off.
	local bottomLeftIndex = 1 + SWITCH_COLUMNS * math.floor((#specs - 1) / SWITCH_COLUMNS)
	local bottomLeft
	local byKey = {}

	for index, spec in ipairs(specs) do
		local checkbox = M:BuildSwitch(parent, spec.Options or options, spec.Key, spec.Label, spec.Tooltip,
			spec.Excludes, settingsKey)
		byKey[spec.Key] = checkbox
		-- Past the grid's width the row wraps rather than squeezing another column in, so the
		-- switches on a longer tab still line up with the ones on a shorter one.
		local column = (index - 1) % SWITCH_COLUMNS
		local row = math.floor((index - 1) / SWITCH_COLUMNS)

		if index == 1 then
			first = checkbox

			if anchor then
				checkbox:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -verticalSpacing)
			else
				checkbox:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
			end
		else
			checkbox:SetPoint("TOPLEFT", first, "TOPLEFT",
				width * column, -row * (SWITCH_ROW_HEIGHT + verticalSpacing))
		end

		if index == bottomLeftIndex then
			bottomLeft = checkbox
		end
	end

	-- Wired after the loop, since an Excludes spec can name a key built later in the same row.
	for _, spec in ipairs(specs) do
		if spec.Excludes and byKey[spec.Excludes] then
			byKey[spec.Key].__pairedControl = byKey[spec.Excludes]
		end
	end

	return bottomLeft, byKey
end

---A slider bound to one numeric option: clamps the input, skips writes that change nothing,
---and applies on change.
---@param opts ClampedSliderOptions
---@return SliderReturn
function M:BuildClampedSlider(opts)
	local target = opts.Target
	local key = opts.Key

	return mini:Slider({
		Parent = opts.Parent,
		LabelText = opts.LabelText,
		Tooltip = opts.Tooltip,
		Min = opts.Min,
		Max = opts.Max,
		Step = opts.Step or 1,
		Width = opts.Width,
		GetValue = function()
			if opts.Fallback ~= nil and target[key] == nil then
				return opts.Fallback
			end

			return target[key]
		end,
		SetValue = function(value)
			local newValue

			if opts.Float then
				newValue = mini:ClampFloat(value, opts.Min, opts.Max, opts.Default)
			else
				newValue = mini:ClampInt(value, opts.Min, opts.Max, opts.Default)
			end

			if target[key] ~= newValue then
				target[key] = newValue
				config:Apply(opts.SettingsKey)

				if opts.OnChanged then
					opts.OnChanged()
				end
			end
		end,
	})
end

---Builds the Relative size checkbox plus the paired pixel/percent size sliders, only one of
---which is shown at a time. The caller positions the checkbox and the pixel slider; the percent
---slider shares the pixel slider's anchor.
---@param opts SizeControlsOptions
---@return SizeControls
function M:BuildSizeControls(opts)
	local icons = opts.Icons
	local refresh

	local checkbox = mini:Checkbox({
		Parent = opts.Parent,
		LabelText = L["Relative size"],
		Tooltip = L["Sizes the icon as a percentage of the unit frame's height instead of a fixed size."],
		GetValue = function()
			return icons.SizeIsPercent == true
		end,
		SetValue = function(value)
			icons.SizeIsPercent = value
			refresh()
			config:Apply(opts.SettingsKey)
		end,
	})

	local pixel = M:BuildClampedSlider({
		Parent = opts.Parent,
		LabelText = L["Icon Size"],
		Tooltip = L["Width and height of each icon."],
		Min = 10,
		Max = 100,
		Default = opts.PixelDefault,
		Width = opts.Width,
		Target = icons,
		Key = "Size",
		SettingsKey = opts.SettingsKey,
	})

	local percent = M:BuildClampedSlider({
		Parent = opts.Parent,
		LabelText = L["Icon Size (%)"],
		Tooltip = L["Icon size as a percentage of the unit frame's height, so icons scale with the frame."],
		Min = 25,
		Max = 100,
		Default = opts.PercentDefault,
		Fallback = opts.PercentDefault,
		Width = opts.Width,
		Target = icons,
		Key = "SizePercent",
		SettingsKey = opts.SettingsKey,
	})

	percent.Slider:SetPoint("TOPLEFT", pixel.Slider, "TOPLEFT", 0, 0)

	refresh = function()
		local isPercent = icons.SizeIsPercent == true

		pixel.Slider:SetShown(not isPercent)
		pixel.Label:SetShown(not isPercent)
		pixel.EditBox:SetShown(not isPercent)
		percent.Slider:SetShown(isPercent)
		percent.Label:SetShown(isPercent)
		percent.EditBox:SetShown(isPercent)
	end
	refresh()

	return { Checkbox = checkbox, Pixel = pixel, Percent = percent, Refresh = refresh }
end

---Builds a dropdown under its own label. The caller positions the label; the dropdown hangs
---below it, pulled left on the legacy template whose frame carries a wide inset before its text
---starts.
---@param opts LabelledDropdownOptions
---@return table dropdown Carries the label as dropdown.Label.
function M:BuildLabelledDropdown(opts)
	local label = opts.Parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	label:SetText(opts.LabelText)

	local getValue = opts.GetValue or function()
		return opts.Target[opts.Key]
	end
	local setValue = opts.SetValue or function(value)
		if opts.Target[opts.Key] ~= value then
			opts.Target[opts.Key] = value
			config:Apply(opts.SettingsKey)
		end
	end

	local dropdown, modern = mini:Dropdown({
		Parent = opts.Parent,
		Items = opts.Items,
		GetText = opts.GetText,
		-- The label is ours rather than the dropdown's, so the tooltip is handed its heading.
		Tooltip = opts.Tooltip,
		TooltipTitle = opts.LabelText,
		GetValue = getValue,
		SetValue = setValue,
	})

	if opts.Width then
		dropdown:SetWidth(opts.Width)
	end

	dropdown:SetPoint("TOPLEFT", label, "BOTTOMLEFT", modern and 0 or -16, -8)
	dropdown.Label = label

	return dropdown
end

---The same thing labelled "Grow", which is what most pages want one for.
---@param opts GrowDropdownOptions
---@return table dropdown Carries the label as dropdown.Label.
function M:BuildGrowDropdown(opts)
	opts.LabelText = L["Grow"]

	return M:BuildLabelledDropdown(opts)
end

---The same thing labelled "Icon colours", with the None/Dispel/Custom item list and display text
---fixed, for the three modules that offer the mode.
---@param opts LabelledDropdownOptions
---@return table dropdown Carries the label as dropdown.Label.
function M:BuildColorModeDropdown(opts)
	opts.LabelText = L["Icon colours"]
	opts.Items = COLOR_MODES
	opts.GetText = ColorModeText

	return M:BuildLabelledDropdown(opts)
end

---Builds the Offset X/Y slider pair, Y sitting to the right of X. The caller positions X.
---@param opts OffsetSlidersOptions
---@return SliderReturn offsetX
---@return SliderReturn offsetY
function M:BuildOffsetSliders(opts)
	local range = opts.Range or 250

	local offsetX = M:BuildClampedSlider({
		Parent = opts.Parent,
		LabelText = L["Offset X"],
		Tooltip = L["Moves the display sideways from its anchor. Positive is right, negative is left."],
		Min = -range,
		Max = range,
		Default = 0,
		Width = opts.Width,
		Target = opts.Offset,
		Key = "X",
		SettingsKey = opts.SettingsKey,
	})

	local offsetY = M:BuildClampedSlider({
		Parent = opts.Parent,
		LabelText = L["Offset Y"],
		Tooltip = L["Moves the display up or down from its anchor. Positive is up, negative is down."],
		Min = -range,
		Max = range,
		Default = 0,
		Width = opts.Width,
		Target = opts.Offset,
		Key = "Y",
		SettingsKey = opts.SettingsKey,
	})

	offsetY.Slider:SetPoint("LEFT", offsetX.Slider, "RIGHT", horizontalSpacing, 0)

	return offsetX, offsetY
end

---A dropdown over a shared-media list (sounds, bar textures). The provider refills one table in
---place, so the dropdown re-reads it whenever the media list changes or the page is reshown. Media
---addons often register their entries after the dropdown was built.
---@param opts MediaDropdownOptions
---@return table dropdown
---@return boolean isModern
function M:BuildMediaDropdown(opts)
	local media = opts.Media

	local function SourceText(value)
		return media:DisplayText(value)
	end

	local dropdown, modern = mini:Dropdown({
		Parent = opts.Parent,
		Items = media:GetNames(),
		GetValue = opts.GetValue,
		SetValue = opts.SetValue,
		-- Only the sound provider names a source.
		GetText = opts.GetText or (media.DisplayText and SourceText),
	})

	if opts.Width then
		dropdown:SetWidth(opts.Width)
	end

	local function Refresh()
		media:GetNames()

		if dropdown.MiniRefresh then
			dropdown:MiniRefresh()
		end
	end

	media:OnChanged(Refresh)
	opts.RefreshOn:HookScript("OnShow", Refresh)

	return dropdown, modern
end

---Trims a name that would run past its column, ending it in an ellipsis. Counts characters
---rather than bytes, and steps back off a continuation byte so a cut in a multi-byte locale
---never lands mid-character and leaves a broken glyph.
---@param name string
---@param maxLength number Characters the column fits.
---@return string
function M:TrimName(name, maxLength)
	local length = strlenutf8 and strlenutf8(name) or #name

	if length <= maxLength then
		return name
	end

	local cut = maxLength - 3

	if strlenutf8 and strlenutf8(name) ~= #name then
		while cut > 1 and name:byte(cut + 1) and name:byte(cut + 1) >= 128 and name:byte(cut + 1) < 192 do
			cut = cut - 1
		end
	end

	return name:sub(1, cut) .. "..."
end

---A name the client has not loaded yet reads as a question mark, so the id still names the row.
---@param name string? Whatever the caller wants the row to read as, nil when nothing is known.
---@param spellId number
---@param maxLength number Characters of name the column fits beside the id.
---@return string
function M:SpellLabel(name, spellId, maxLength)
	return ("%s |cff888888(%d)|r"):format(self:TrimName(name or "?", maxLength), spellId)
end

---The icon-plus-tooltip button every spell row shares. The caller assigns button.SpellId, sets
---the texture on button.Icon, and positions it.
---@param parent table
---@param size number? Defaults to the shared 18px row icon.
---@return table button
function M:CreateSpellIcon(parent, size)
	size = size or SPELL_ICON_SIZE

	local button = CreateFrame("Button", nil, parent)
	button:SetSize(size, size)

	button.Icon = button:CreateTexture(nil, "ARTWORK")
	button.Icon:SetAllPoints()
	button.Icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

	button:SetScript("OnEnter", function(buttonSelf)
		if not buttonSelf.SpellId then
			return
		end

		GameTooltip:SetOwner(buttonSelf, "ANCHOR_RIGHT")
		GameTooltip:SetSpellByID(buttonSelf.SpellId)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)

	return button
end

---A small remove cross with the standard tooltip. The caller positions it.
---@param parent table
---@param onClick fun()
---@return table button
function M:CreateRemoveButton(parent, onClick)
	local button = CreateFrame("Button", nil, parent)
	button:SetSize(SPELL_ICON_SIZE, SPELL_ICON_SIZE)

	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Up")

	local highlight = button:CreateTexture(nil, "HIGHLIGHT")
	highlight:SetAllPoints()
	highlight:SetTexture("Interface\\Buttons\\UI-GroupLoot-Pass-Highlight")

	button:SetScript("OnEnter", function(buttonSelf)
		GameTooltip:SetOwner(buttonSelf, "ANCHOR_RIGHT")
		GameTooltip:SetText(REMOVE or L["Remove"], 1, 0.82, 0)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
	button:SetScript("OnClick", onClick)

	return button
end

---@class ClampedSliderOptions
---@field Parent table
---@field LabelText string
---@field Tooltip string?
---@field Min number
---@field Max number
---@field Default number Fallback the clamp uses when the input is not a number.
---@field Width number?
---@field Step number? Defaults to 1.
---@field Target table The options table holding the value.
---@field Key string
---@field Fallback number? Shown while the stored value is nil, without writing it.
---@field Float boolean? Clamp without rounding.
---@field OnChanged fun()? Runs after a changed value has been applied.
---@field SettingsKey string? ModuleName value scoping the refresh to the module that changed.

---@class SizeControlsOptions
---@field Parent table
---@field Icons table The Icons sub-table carrying Size/SizePercent/SizeIsPercent.
---@field PixelDefault number
---@field PercentDefault number
---@field Width number?
---@field SettingsKey string? ModuleName value scoping the refresh to the module that changed.

---@class SizeControls
---@field Checkbox table The Relative size checkbox.
---@field Pixel SliderReturn
---@field Percent SliderReturn
---@field Refresh fun() Reapplies which of the two sliders is visible.

---@class GrowDropdownOptions
---@field Parent table
---@field Items string[]
---@field Tooltip string?
---@field GetText (fun(value: string): string)? Display text for an item; defaults to the value.
---@field Width number?
---@field Target table? Options table holding the Grow value; used unless GetValue/SetValue are given.
---@field Key string? Defaults are built from Target[Key].
---@field GetValue (fun(): string)?
---@field SetValue (fun(value: string))?
---@field SettingsKey string? ModuleName value scoping the refresh to the module that changed.

---@class LabelledDropdownOptions : GrowDropdownOptions
---@field LabelText string

---@class OffsetSlidersOptions
---@field Parent table
---@field Offset table The {X, Y} offset table, written in place.
---@field Width number?
---@field Range number? Symmetric slider range, default 250.
---@field SettingsKey string? ModuleName value scoping the refresh to the module that changed.

---@class MediaDropdownOptions
---@field Parent table
---@field RefreshOn table Frame whose OnShow re-reads the media list.
---@field Media table Provider with GetNames() and OnChanged(fn), and DisplayText(value) where its
---rows name a source (sounds, bar textures).
---@field GetValue fun(): any
---@field SetValue fun(value: any)
---@field GetText (fun(value: any): string)?
---@field Width number?

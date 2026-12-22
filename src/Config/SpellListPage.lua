---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local L = addon.L
local config = addon.Config
local helpers = addon.Config.PanelHelpers
local spellPicker = addon.Config.SpellPicker
local trackedBuffs = addon.Core.TrackedBuffs

local verticalSpacing = mini.VerticalSpacing
local horizontalSpacing = mini.HorizontalSpacing
local SIDEBAR_WIDTH = 120
local SIDEBAR_ROW_HEIGHT = 24
local SIDEBAR_ROW_GAP = 25
local SPELL_COLUMNS = 2
-- Wide enough for the longest trimmed name, the id after it, and the remove cross past that.
local SPELL_COLUMN_WIDTH = 300
-- Where a custom row's remove cross sits, measured back from the column's right edge.
local REMOVE_COLUMN_INSET = 26
local SPELL_ROW_HEIGHT = 24
local SPELL_ICON_SIZE = 18
-- Characters of spell name a column fits beside the id.
local MAX_SPELL_NAME_LENGTH = 24
-- What the add box costs above the first spell row.
local ADD_BOX_HEIGHT = 26

---@class SpellListPage
local M = {}

config.SpellListPage = M

---@param spellId number
---@return string
local function SpellLabel(spellId)
	-- The addon's own name for it first, for the spells whose client name reads badly in a row.
	local name = trackedBuffs.Names[spellId] or C_Spell.GetSpellName(spellId)

	return helpers:SpellLabel(name, spellId, MAX_SPELL_NAME_LENGTH)
end

---@param key string
---@param customKey string The section with no class to be named after.
---@return string title, number r, number g, number b
local function GroupLook(key, customKey)
	if key == customKey then
		return L["Custom"], 0.9, 0.9, 0.9
	end

	local names = LOCALIZED_CLASS_NAMES_MALE or {}
	local color = RAID_CLASS_COLORS and RAID_CLASS_COLORS[key]

	return names[key] or key,
		color and color.r or 0.9,
		color and color.g or 0.9,
		color and color.b or 0.9
end

---The buff whitelist, read the way a player thinks about it: a class down the side, that class's
---spells as toggles beside it, and one section at the end for added spells that belong to no class.
---@param parent table
---@param anchor table The control the browser hangs below.
---@param spells SpellList The list the page edits.
---@param settingsKey string ModuleName value scoping the refresh to the module that owns the list.
function M:Build(parent, anchor, spells, settingsKey)
	-- Fills what the controls above it leave rather than taking a fixed slice, so the page ends
	-- where the tab does and the list scrolls inside itself instead of running off the bottom.
	local body = CreateFrame("Frame", nil, parent)
	body:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -verticalSpacing)
	body:SetPoint("RIGHT", parent, "RIGHT", 0, 0)
	body:SetPoint("BOTTOM", parent, "BOTTOM", 0, 0)

	local sidebar = CreateFrame("Frame", nil, body)
	sidebar:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
	sidebar:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
	sidebar:SetWidth(SIDEBAR_WIDTH)

	-- A class can hold more spells than the page is tall, so the sections live in a scroll frame.
	-- One scroll child holds them all and only the open one is shown; its height is the range.
	local scroll = CreateFrame("ScrollFrame", nil, body, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", body, "TOPLEFT", SIDEBAR_WIDTH + horizontalSpacing, 0)
	scroll:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)

	local scrollBar = scroll.ScrollBar

	if scrollBar then
		scrollBar:Hide()
		-- The template shows the bar again whenever the scroll range changes.
		scrollBar:SetScript("OnShow", scrollBar.Hide)
	end

	local scrollContent = CreateFrame("Frame", nil, scroll)
	scrollContent:SetSize(1, 1)
	scroll:SetScrollChild(scrollContent)

	local sections, buttons = {}, {}
	-- The label each row was built with, since the client learns spell names late.
	local rows = {}
	-- The added spells the page was built with, since a profile switch brings others.
	local builtAdded
	local selectedKey
	local Populate

	local addLabel = parent:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
	addLabel:SetText(L["Add a spell"])

	local addBox = spellPicker:Create({
		Parent = parent,
		-- An id the shipped index has never heard of is still a spell worth tracking.
		AcceptsTypedIds = true,
		OnAccept = function(spellId)
			-- Typing an added id again on another page moves it there.
			spells:Add(spellId, selectedKey ~= spells.CustomGroupKey and selectedKey or nil)
			config:Apply(settingsKey)
			-- The sections are built from the lists, so a new id only turns up once they have been
			-- rebuilt; re-reading the existing controls would never show it.
			Populate()
		end,
	})

	---@param key string
	local function Select(key)
		selectedKey = key

		-- The one add box follows the open section.
		addLabel:SetParent(sections[key])
		addBox:SetParent(sections[key])
		addLabel:ClearAllPoints()
		addBox:ClearAllPoints()
		-- The extra inset is how far the box's field border draws outside its left edge.
		addLabel:SetPoint("TOPLEFT", sections[key], "TOPLEFT", 6, 0)
		addBox:SetPoint("TOPLEFT", addLabel, "BOTTOMLEFT", 6, -4)

		for sectionKey, section in pairs(sections) do
			section:SetShown(sectionKey == key)

			if sectionKey == key then
				scrollContent:SetHeight(section:GetHeight())
			end
		end

		for buttonKey, entry in pairs(buttons) do
			local selected = buttonKey == key

			entry.Button:SetBackdropColor(0, 0, 0, selected and 0.9 or 0)
			entry.Accent:SetColorTexture(entry.R, entry.G, entry.B, selected and 1 or 0)
		end
	end

	---@param section table
	---@param group table
	---@return number rowY How far down the section the rows reached, as a negative offset.
	local function BuildRows(section, group)
		local rowY = -(SPELL_ROW_HEIGHT + ADD_BOX_HEIGHT)
		local column = 0

		for _, spellId in ipairs(group.Ids) do
			local label = SpellLabel(spellId)
			local toggle = mini:Checkbox({
				Parent = section,
				LabelText = label,
				GetValue = function()
					return spells:IsTracked(spellId)
				end,
				SetValue = function(value)
					spells:SetTracked(spellId, value)
					config:Apply(settingsKey)
				end,
			})

			local columnX = column * SPELL_COLUMN_WIDTH

			toggle:SetPoint("TOPLEFT", section, "TOPLEFT", columnX + SPELL_ICON_SIZE + 8, rowY)
			rows[#rows + 1] = { SpellId = spellId, Label = label }

			local texture = C_Spell.GetSpellTexture(spellId)

			if texture then
				local icon = helpers:CreateSpellIcon(section, SPELL_ICON_SIZE)
				icon.SpellId = spellId
				icon.Icon:SetTexture(texture)
				icon:SetPoint("RIGHT", toggle, "LEFT", -2, 0)
			end

			-- Only the hand-added ones can be removed. A curated spell is switched off instead, so
			-- its row stays where the player can switch it back on.
			if not spells:IsCurated(spellId) then
				local remove = helpers:CreateRemoveButton(section, function()
					spells:Forget(spellId)
					config:Apply(settingsKey)
					Populate()
				end)

				remove:SetPoint("TOPLEFT", section, "TOPLEFT",
					columnX + SPELL_COLUMN_WIDTH - REMOVE_COLUMN_INSET, rowY - 4)
			end

			column = column + 1

			if column >= SPELL_COLUMNS then
				column = 0
				rowY = rowY - SPELL_ROW_HEIGHT
			end
		end

		-- A row left half filled still takes its own line.
		if column > 0 then
			rowY = rowY - SPELL_ROW_HEIGHT
		end

		return rowY
	end

	---The added spells and the section each is in, as one string, so two sets can be compared.
	---@param groups { Key: string, Ids: number[] }[]
	---@return string
	local function AddedSpells(groups)
		local added = {}

		for _, group in ipairs(groups) do
			for _, spellId in ipairs(group.Ids) do
				if not spells:IsCurated(spellId) then
					added[#added + 1] = group.Key .. spellId
				end
			end
		end

		return table.concat(added, ",")
	end

	---@return boolean
	local function IsStale()
		if AddedSpells(spells:SpellGroups()) ~= builtAdded then
			return true
		end

		for _, row in ipairs(rows) do
			if row.Label ~= SpellLabel(row.SpellId) then
				return true
			end
		end

		return false
	end

	-- Nothing releases the old rows, so rebuild only when something has changed.
	local function PopulateIfStale()
		if IsStale() then
			Populate()
		end
	end

	function Populate()
		for _, section in pairs(sections) do
			section:Hide()
		end

		for _, entry in pairs(buttons) do
			entry.Button:Hide()
		end

		sections, buttons, rows = {}, {}, {}

		local groups = spells:SpellGroups()
		local y = 0

		builtAdded = AddedSpells(groups)

		for _, group in ipairs(groups) do
			local section = CreateFrame("Frame", nil, scrollContent)
			section:SetPoint("TOPLEFT", scrollContent, "TOPLEFT", 0, 0)
			section:SetWidth(SPELL_COLUMNS * SPELL_COLUMN_WIDTH)
			section:Hide()
			sections[group.Key] = section

			section:SetHeight(math.max(-BuildRows(section, group), 1))

			local title, r, g, b = GroupLook(group.Key, spells.CustomGroupKey)

			local button = CreateFrame("Button", nil, sidebar, "BackdropTemplate")
			button:SetHeight(SIDEBAR_ROW_HEIGHT)
			button:SetPoint("TOPLEFT", sidebar, "TOPLEFT", 0, y)
			button:SetPoint("TOPRIGHT", sidebar, "TOPRIGHT", 0, y)
			button:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
			button:SetBackdropColor(0, 0, 0, 0)

			local accent = button:CreateTexture(nil, "OVERLAY")
			accent:SetWidth(2)
			accent:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0)
			accent:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", 0, 0)
			accent:SetColorTexture(r, g, b, 0)

			local highlight = button:CreateTexture(nil, "HIGHLIGHT")
			highlight:SetAllPoints()
			highlight:SetColorTexture(1, 1, 1, 0.05)

			local label = button:CreateFontString(nil, "OVERLAY", "GameFontNormal")
			label:SetPoint("LEFT", button, "LEFT", 8, 0)
			label:SetText(title)
			label:SetTextColor(r, g, b, 1)

			local key = group.Key

			button:SetScript("OnClick", function()
				Select(key)
			end)

			buttons[key] = { Button = button, Accent = accent, R = r, G = g, B = b }
			y = y - SIDEBAR_ROW_GAP
		end

		-- Keep the open section, since the player may still be reading it.
		if selectedKey and sections[selectedKey] then
			Select(selectedKey)

			return
		end

		-- The page opens on a section with spells in it, since an empty one looks broken.
		for _, group in ipairs(groups) do
			if #group.Ids > 0 then
				Select(group.Key)

				return
			end
		end

		Select(spells.CustomGroupKey)
	end

	Populate()

	parent:HookScript("OnShow", PopulateIfStale)
	-- A profile can change while the page is open, and OnShow does not fire then.
	mini.GUI.AddControlForRefresh(body, {
		MiniRefresh = function()
			if body:IsVisible() then
				PopulateIfStale()
			end
		end,
	})
end

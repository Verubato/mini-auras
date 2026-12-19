---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local L = addon.L
local groups = addon.Modules.PersonalAuras.Groups
local ui = addon.Config.PersonalAurasUI
local CASTER_OPTIONS = { "ANY", "MINE", "OTHERS" }
local DURATION_BOX_WIDTH = 80

---Builds the filters tab: the caster and duration narrowing plus the aura-flag tri-states, all of
---which apply whichever way the group tracks.
---@param ctx PersonalAurasEditorContext
---@return fun(shown: boolean?) refreshFlags
function ui.BuildFiltersTab(ctx)
	local filtersPanel = ctx.FiltersPanel
	local casterRow = ctx.NewRow(filtersPanel, ui.DropdownRowHeight)
	local flagsRow = ctx.NewRow(filtersPanel, 1, 4)

	ctx.Dropdown(L["Cast by"], {
		Items = CASTER_OPTIONS,
		GetText = function(value)
			if value == groups.Caster.Mine then
				return L["Me"]
			elseif value == groups.Caster.Others then
				return L["Anyone else"]
			end

			return L["Anyone"]
		end,
		GetValue = function()
			local group = ui.Current()
			return group and group.Caster or groups.Caster.Any
		end,
		SetValue = function(value)
			local group = ui.Current()

			if group then
				group.Caster = value
				ui.Apply()
			end
		end,
	}, casterRow, 0)

	local durationBox = mini:EditBox({
		Parent = filtersPanel,
		LabelText = L["Max duration (sec)"],
		Numeric = true,
		Width = DURATION_BOX_WIDTH,
		GetValue = function()
			local group = ui.Current()
			return group and group.MaxDuration or 0
		end,
		-- Stored while typing, below. The box can lose focus after another group was selected, and a
		-- write here would land on that one.
		SetValue = function() end,
	})

	durationBox.EditBox:HookScript("OnTextChanged", function(boxSelf, userInput)
		local group = userInput and ui.Current()

		if not group then
			return
		end

		local limit = mini:ClampInt(boxSelf:GetText(), 0, groups.MaxDurationLimit, 0)

		if group.MaxDuration ~= limit then
			group.MaxDuration = limit
			ui.Apply()
		end
	end)

	durationBox.Label:SetPoint("TOPLEFT", casterRow, "TOPLEFT", ui.DropdownColumn, 0)
	-- InputBoxTemplate draws its field 6px outside its own left edge.
	durationBox.EditBox:SetPoint("TOPLEFT", durationBox.Label, "BOTTOMLEFT", 6, -4)
	durationBox.EditBox:HookScript("OnEnter", function(boxSelf)
		GameTooltip:SetOwner(boxSelf, "ANCHOR_RIGHT")
		GameTooltip:SetText(L["Max duration (sec)"], 1, 0.82, 0)
		GameTooltip:AddLine(
			L["Only shows auras whose full duration is this many seconds or less. Auras that never expire are hidden too. 0 turns the limit off."], 1, 1, 1, true)
		GameTooltip:Show()
	end)
	durationBox.EditBox:HookScript("OnLeave", function()
		GameTooltip:Hide()
	end)

	-- Labels for the engine's own aura flags. Kept as plain lookups so a flag Blizzard adds
	-- later shows its raw token rather than nothing at all.
	local flagLabels = {
		isFromPlayerOrPlayerPet = L["From me or my pet"],
		isBossAura = L["Cast by a boss"],
		isStealable = L["Stealable"],
		isPriorityAura = L["Priority aura"],
		canApplyAura = L["I could apply it"],
	}

	local refreshFlags, flagsHeight =
		ui.TriStateGrid(filtersPanel, flagsRow, groups.CandidateFlags, flagLabels, "Candidates")

	flagsRow:SetHeight(flagsHeight)

	return refreshFlags
end

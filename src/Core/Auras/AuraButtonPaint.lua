---@type string, Addon
local _, addon = ...
local glowStyles = addon.Core.GlowStyles

-- What colour a 12.1 aura button's ring, glow and fill take, and which of those the engine paints
-- rather than the addon.

-- Every dispel key the engine looks a colour up by. A key left out takes Blizzard's palette instead.
-- The empty key covers enrage, per another addon's notes.
local DISPEL_KEYS = { "Magic", "Curse", "Disease", "Poison", "Bleed", "None", "" }

---@class AuraButtonPaint
local M = {}

addon.Core.AuraButtonPaint = M

---The engine calls GetRGBA on each value, so they have to be colour objects and not plain tables.
---@return table<string, table>
local function StealColorMap(r, g, b)
	local map = {}

	for _, key in ipairs(DISPEL_KEYS) do
		map[key] = CreateColor(r or 1, g or 1, b or 1, 1)
	end

	return map
end

---The style a button's glow wears.
---@param style AuraDisplayStyle
---@return string
function M:GlowStyleName(style)
	return style.PurgeArt and glowStyles.PurgeName or style.GlowStyleName or glowStyles.DefaultName
end

---Only re-skins when the style actually changed, since this runs per button on every restyle.
---@param widgets table
---@param styleName string
local function SkinGlow(widgets, styleName)
	if widgets.GlowStyle ~= styleName then
		widgets.GlowStyle = styleName
		glowStyles:ApplySpec(widgets.Glow, glowStyles:GetSpec(styleName))
	end
end

---Applies a glow style's asset to a button's glow frame and sizes it around the button.
---@param widgets table
---@param button table
---@param styleName string
---@param size number
function M:ApplyGlowStyle(widgets, button, styleName, size)
	local glow = widgets.Glow
	local spec = glowStyles:GetSpec(styleName)

	SkinGlow(widgets, styleName)

	-- Re-anchoring invalidates the button's layout, and a restyle that changed neither the size nor
	-- the style leaves the glow exactly where it already sits.
	local padding = glowStyles:GetPadding(spec, size)

	if widgets.GlowPadding ~= padding then
		widgets.GlowPadding = padding
		glow:SetPoint("TOPLEFT", button, "TOPLEFT", -padding, padding)
		glow:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", padding, -padding)
	end
end

---Whether the client can restrict a registered texture to stealable auras. Older clients have no
---such enum, and passing the option blind is not safe there.
---@return boolean
function M:HasStealableFilter()
	local filter = Enum and Enum.CustomAuraButtonDispelTypeStealableFilter

	return filter ~= nil and filter.Stealable ~= nil
end

---Whether this button's glow shows at all. A group's own answer wins over the display-wide switch,
---so one display can glow a single category and leave the rest plain.
---@param instance AuraContainerDisplay
---@param widgets table
---@return boolean
function M:GlowWanted(instance, widgets)
	local group = widgets.Group

	if group and group.Glow ~= nil then
		return group.Glow == true
	end

	return instance.Style.Glow == true
end

---Whether this button's border takes the engine's dispel palette. A group's own answer wins over
---the display-wide switch, so one group in a row can colour differently from the rest of it.
---@param instance AuraContainerDisplay
---@param widgets table
---@return boolean
function M:DispelColorWanted(instance, widgets)
	local group = widgets.Group

	if group and group.ColorByDispelType ~= nil then
		return group.ColorByDispelType == true
	end

	return instance.Style.ColorByDispelType == true
end

---Whether this button rings even without a dispel type, tinted with the engine's "None" palette
---colour.
---@param instance AuraContainerDisplay
---@param widgets table
---@return boolean
function M:BorderWithoutDispelTypeWanted(instance, widgets)
	local group = widgets.Group

	if group and group.BorderWithoutDispelType ~= nil then
		return group.BorderWithoutDispelType == true
	end

	return instance.Style.BorderWithoutDispelType == true
end

---The tint a button's border, glow and bar fill take. The group's own colour wins over the
---display-wide one, so alerts can colour by category.
---The button holds its group rather than a copy of the colour so SetGroupGlowColor can recolour a
---display that already exists. A button cannot be rebuilt while auras are secret.
---@param instance AuraContainerDisplay
---@param widgets table
---@return number?, number?, number?
function M:ButtonColor(instance, widgets)
	local style = instance.Style
	local group = widgets.Group
	local color = group and group.GlowColor

	if color then
		return color[1], color[2], color[3]
	end

	return style.GlowColorR, style.GlowColorG, style.GlowColorB
end

---The engine gives a texture no asset when the map has no entry for the aura's dispel type, which
---is what keeps the glow off every type outside the set.
---@return table<string, table> assets, table<string, table> colors
local function DispelTypeMaps(types, asset, r, g, b)
	local assets, colors = {}, {}

	for key in pairs(types) do
		assets[key] = { asset = asset }
		colors[key] = CreateColor(r or 1, g or 1, b or 1, 1)
	end

	return assets, colors
end

---Registers (or unregisters) the button's dispel-type textures. The engine tints registered
---textures by dispel type and drives their per-aura visibility, and the PreserveAsset style leaves
---our asset alone so it only colours it.
---The border registers when ColorByDispelType is on, and the glow's texture registers with it so
---the glow inherits the border colour. The aura's own dispel colour cannot be read here, so only
---the engine can apply it.
---The border is a list because a bar's is built from four flat edges, while an icon's is a single
---ring asset.
---@param instance AuraContainerDisplay
---@param button table
---@param widgets table
function M:ApplyDispelTextures(instance, button, widgets)
	local style = instance.Style
	local borders = widgets.BorderTextures
	local group = widgets.Group
	-- A group carrying its own tint opts out of dispel colouring. The engine's palette has nothing
	-- to say about a buff, so the categories the user picked a colour for keep that colour while CC
	-- still takes the dispel type's.
	local tinted = group ~= nil and group.GlowColor ~= nil
	local colored = M:DispelColorWanted(instance, widgets)
	local wantBorder = colored and borders ~= nil and not tinted
	-- Whether the border also shows on auras with no dispel type, tinted with the "None" palette
	-- colour. It is opt-in per group or display because on a generic debuff row it would ring every
	-- physical debuff.
	local wantTypelessBorder = wantBorder and M:BorderWithoutDispelTypeWanted(instance, widgets)
	local wantGlowTint = wantBorder and M:GlowWanted(instance, widgets) and widgets.Glow ~= nil
	-- A tinted group draws the border the dispel registration would have drawn, in its own colour,
	-- so switching the colours on never costs those icons their ring.
	local wantPlainBorder = style.Border == true or (tinted and colored)
	local colorR, colorG, colorB = M:ButtonColor(instance, widgets)
	local typeSet, typeStyle, typeAsset
	if style.GlowDispelTypes and widgets.Glow and M:GlowWanted(instance, widgets) then
		typeSet = style.GlowDispelTypes
		typeStyle = M:GlowStyleName(style)

		local spec = glowStyles:GetSpec(typeStyle)
		typeAsset = spec.Atlas or spec.Texture
		wantGlowTint = false
	end
	-- The engine hides the glow on anything it cannot steal, so only the purgeable buffs light up.
	local wantStealGlow = typeSet == nil
		and style.GlowStealableOnly == true
		and M:HasStealableFilter()
		and widgets.Glow ~= nil
		and M:GlowWanted(instance, widgets)
	local stealR, stealG, stealB = style.StealableColorR, style.StealableColorG, style.StealableColorB

	-- This runs per button on every restyle, and the retry ticker restyles every stale display once
	-- a second. The colour is part of the check so a colour-only change still repaints.
	if wantBorder == widgets.DispelBorder
		and wantTypelessBorder == widgets.DispelTypelessBorder
		and wantGlowTint == widgets.DispelGlowTint
		and wantPlainBorder == widgets.DispelPlainBorder
		and wantStealGlow == widgets.DispelStealGlow
		and colorR == widgets.DispelColorR
		and colorG == widgets.DispelColorG
		and colorB == widgets.DispelColorB
		and stealR == widgets.DispelStealR
		and stealG == widgets.DispelStealG
		and stealB == widgets.DispelStealB
		and typeSet == widgets.DispelTypeSet
		and typeAsset == widgets.DispelTypeAsset then
		return
	end

	widgets.DispelBorder = wantBorder
	widgets.DispelTypelessBorder = wantTypelessBorder
	widgets.DispelGlowTint = wantGlowTint
	widgets.DispelPlainBorder = wantPlainBorder
	widgets.DispelStealGlow = wantStealGlow
	widgets.DispelColorR = colorR
	widgets.DispelColorG = colorG
	widgets.DispelColorB = colorB
	widgets.DispelStealR = stealR
	widgets.DispelStealG = stealG
	widgets.DispelStealB = stealB
	-- The engine may have left the glow with no asset, so it has to be skinned again.
	if widgets.DispelTypeSet and not typeSet then
		widgets.GlowStyle = nil
		SkinGlow(widgets, M:GlowStyleName(style))
	end
	widgets.DispelTypeSet = typeSet
	widgets.DispelTypeAsset = typeAsset
	button:ClearDispelTypeTextures()

	if wantBorder then
		for _, texture in ipairs(borders) do
			button:AddDispelTypeTexture(texture, {
				style = Enum.CustomAuraButtonDispelTypeTextureStyle.PreserveAsset,
				showWhenHarmful = true,
				showWhenHelpful = true,
				showWithoutDispelType = wantTypelessBorder,
			})
		end
	elseif borders then
		-- Not registered for dispel colouring, so their visibility is ours to drive.
		for _, texture in ipairs(borders) do
			if wantPlainBorder then
				texture:SetVertexColor(colorR or 1, colorG or 1, colorB or 1, 1)
				texture:Show()
			else
				texture:Hide()
			end
		end
	end

	if typeSet then
		-- Skinned first, or StyleGlow would later put the asset back over the one the engine chose.
		SkinGlow(widgets, typeStyle)
		-- The art is gold, which would muddy a chosen colour.
		widgets.Glow.Texture:SetDesaturated(not style.PurgeArt or stealR ~= nil)

		local assets, colors = DispelTypeMaps(typeSet, typeAsset, stealR, stealG, stealB)

		button:AddDispelTypeTexture(widgets.Glow.Texture, {
			style = Enum.CustomAuraButtonDispelTypeTextureStyle.CustomAsset,
			showWhenHarmful = false,
			showWhenHelpful = true,
			customDispelAssetMap = assets,
			customDispelColorMap = colors,
		})
	elseif wantStealGlow then
		button:AddDispelTypeTexture(widgets.Glow.Texture, {
			style = Enum.CustomAuraButtonDispelTypeTextureStyle.PreserveAsset,
			showWhenHarmful = false,
			showWhenHelpful = true,
			showWithoutDispelType = true,
			stealableFilter = Enum.CustomAuraButtonDispelTypeStealableFilter.Stealable,
			customDispelColorMap = StealColorMap(stealR, stealG, stealB),
		})
	elseif wantGlowTint then
		-- The glow follows the border, so a group ringing only real types never lights a typeless aura.
		button:AddDispelTypeTexture(widgets.Glow.Texture, {
			style = Enum.CustomAuraButtonDispelTypeTextureStyle.PreserveAsset,
			showWhenHarmful = true,
			showWhenHelpful = true,
			showWithoutDispelType = wantTypelessBorder,
		})
	elseif widgets.Glow then
		-- Restore the glow's own colour, and show it so the engine's last hidden state cannot
		-- linger on the texture.
		widgets.Glow.Texture:SetVertexColor(colorR or 1, colorG or 1, colorB or 1, 1)
		widgets.Glow.Texture:Show()
	end
end

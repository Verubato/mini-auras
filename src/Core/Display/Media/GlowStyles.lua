---@type string, Addon
local addonName, addon = ...

-- The texture-based glow catalog shared by both icon backends, so an icon glows the same whichever
-- one draws it and a new style is one entry here.

-- Every overlay in the catalog has rounded inner corners, so an icon showing one is masked to the
-- same shape. A square icon's corners otherwise poke out past the glow, and so does its swipe.
local ICON_CORNER_MASK = "Interface\\AddOns\\" .. addonName .. "\\Textures\\Masks\\IconCornerMask.tga"

-- The swipe ignores masks, so its shape comes from its own art. A flat block is the square case:
-- set explicitly rather than left at the client's default, so squaring an icon back up lands on
-- the same texture it started with.
local SQUARE_SWIPE_TEXTURE = "Interface\\Buttons\\WHITE8X8"

-- The shape a portrait wears when its own mask cannot say. A mask built from an atlas, which is
-- how the stock frames build theirs, has no texture to read back.
local PORTRAIT_MASK = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"

---@class GlowStyles
local M = {}

addon.Core.GlowStyles = M

-- The art a portrait mask is built from, for a mask of our own that has to match the stock ones.
M.PortraitMask = PORTRAIT_MASK

-- Texture overlays only. LibCustomGlow re-parents pooled frames onto its target and 12.1 disallows
-- SetParent onto AuraButtons, so anything the 12.1 path cannot draw is left out.
--
-- Every style is static, and no animated one may come back. A REPEAT animation is evaluated every
-- frame even on a hidden icon, the containers create buttons far beyond the auras actually showing,
-- and there is no way to gate an animation per icon: AuraButtons forbid untrusted scripts, their
-- shown state is secret, and the frame count reports frames created rather than active.
--
-- Keys are user-facing db.GlowType values, and renaming one orphans saved configs.
--
-- A spec sets:
--   Texture/Atlas - the asset, exactly one of the two.
--   BlendMode     - texture blend mode.
--   Desaturated   - strip the asset's own colour so tints apply uniformly.
--   PaddingFactor - how far the overlay extends past the icon, as a multiple of its size.
--   FixedWidth    - optional width the overlay holds while the icon's share allows it.
--   MinPaddingFactor - the smallest share a FixedWidth overlay may shrink to.
M.Specs = {
	-- The halo needs to extend well past the icon edges to read correctly, hence the larger
	-- padding share.
	["Slot Glow"] = {
		Texture = "Interface\\AddOns\\" .. addonName .. "\\Textures\\Glows\\SlotGlow.tga",
		BlendMode = "BLEND",
		Desaturated = false,
		PaddingFactor = 1 / 5,
	},
	-- Atlas rather than a bundled file: this one ships with the client.
	["Static Pixel Border"] = {
		Atlas = "wowlabs-spell-icon-frame-highlight",
		BlendMode = "BLEND",
		Desaturated = true,
		PaddingFactor = 0.15,
	},
}

M.DefaultName = "Slot Glow"

-- The game's own highlight for a purgeable buff. Kept out of Specs because the player picks a glow
-- type from those.
M.PurgeName = "Purge Highlight"

local PURGE_SPEC = {
	Texture = "Interface\\TargetingFrame\\UI-TargetingFrame-Stealable",
	BlendMode = "ADD",
	Desaturated = false,
	-- The game draws it 24 pixels wide over its 17 and 21 pixel icons alike.
	FixedWidth = 24,
	PaddingFactor = (24 / 17 - 1) / 2,
	MinPaddingFactor = (24 / 21 - 1) / 2,
}

---The catalog name for a saved db.GlowType, falling back to the default for a style that is gone.
---@param saved string?
---@return string
function M:ResolveName(saved)
	return (saved and M.Specs[saved]) and saved or M.DefaultName
end

---The spec behind a style name, the purge highlight's included.
---@param name string
---@return table?
function M:GetSpec(name)
	return name == M.PurgeName and PURGE_SPEC or M.Specs[name]
end

---How far a glow reaches past each side of an icon.
---@param spec table A spec from GetSpec, or a glow frame skinned with one.
---@param size number The icon's size.
---@return number
function M:GetPadding(spec, size)
	local widest = size * spec.PaddingFactor

	if not spec.FixedWidth then
		return widest
	end

	return math.min(widest, math.max(size * spec.MinPaddingFactor, (spec.FixedWidth - size) / 2))
end

---Builds an unskinned glow overlay: a child frame carrying an OVERLAY texture. Skin it with
---ApplySpec; the caller owns positioning and visibility.
---@param parent table
---@param name string? Global frame name.
---@return table glowFrame Carries .Texture.
function M:BuildGlowFrame(parent, name)
	local glow = CreateFrame("Frame", name, parent)
	glow:SetFrameLevel(parent:GetFrameLevel() + 5)

	glow.Texture = glow:CreateTexture(nil, "OVERLAY")
	glow.Texture:SetAllPoints()

	return glow
end

---Skins a glow frame with a spec's asset.
---@param glowFrame table A frame from BuildGlowFrame.
---@param spec table A spec from GetSpec.
function M:ApplySpec(glowFrame, spec)
	if spec.Atlas then
		glowFrame.Texture:SetAtlas(spec.Atlas)
	else
		glowFrame.Texture:SetTexture(spec.Texture)
	end
	glowFrame.Texture:SetBlendMode(spec.BlendMode)
	glowFrame.Texture:SetDesaturated(spec.Desaturated)
	-- Read back by resize handlers that re-pad an already-built overlay.
	glowFrame.PaddingFactor = spec.PaddingFactor
	glowFrame.MinPaddingFactor = spec.MinPaddingFactor
	glowFrame.FixedWidth = spec.FixedWidth
end

---Squares off a cooldown's swipe. Called when an icon is built, so both shapes come from us and
---the square one never depends on whatever the client defaults to.
---@param cooldown table
function M:SquareSwipe(cooldown)
	cooldown:SetSwipeTexture(SQUARE_SWIPE_TEXTURE)
end

---Swipe art cutting a cooldown to the shape of the mask an icon wears.
---@param mask table
---@return string
function M:MaskSwipeTexture(mask)
	if mask:GetAtlas() then
		return PORTRAIT_MASK
	end

	return mask:GetTexture() or PORTRAIT_MASK
end

---Cuts an icon's corners to the glow art's shape, or squares them back up. Only call on a change:
---adding the same mask twice stacks it.
---@param parent table Frame the mask texture is created on.
---@param icon table
---@param cooldown table? Takes the matching swipe art when present.
---@param mask table? The mask from an earlier call, held by the caller.
---@param rounded boolean
---@return table? mask To hand back next time.
function M:SetIconCorners(parent, icon, cooldown, mask, rounded)
	if rounded and not mask then
		mask = parent:CreateMaskTexture()
		-- Clamped rather than wrapped, so the icon outside the mask's rect is cut away instead of
		-- being smeared with the mask's edge pixels.
		mask:SetTexture(ICON_CORNER_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
		mask:SetAllPoints(icon)
	end

	if not mask then
		return nil
	end

	if rounded then
		icon:AddMaskTexture(mask)
	else
		icon:RemoveMaskTexture(mask)
	end

	if cooldown then
		cooldown:SetSwipeTexture(rounded and ICON_CORNER_MASK or SQUARE_SWIPE_TEXTURE)
	end

	return mask
end

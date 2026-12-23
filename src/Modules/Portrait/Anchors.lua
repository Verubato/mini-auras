---@type string, Addon
local _, addon = ...

-- Loaded before this file in TOC order.
local observer = addon.Modules.Portrait.Observer
local display  = addon.Modules.Portrait.Display
local mini = addon.Framework

local BLIZZARD_UNITS = { "player", "target", "focus", "pet", "targettarget" }

local BLIZZARD_KEY = "blizzard"

local FLARE_UNITS = { "player", "target", "focus" }
local FLARE_UNIT_SET = { player = true, target = true, focus = true }
local FLARE_CALLBACK_OWNER = "MiniAuras"

-- A unit is built the first time it is switched on, and never twice. Switching it off later keeps
-- the frames and only undoes what was done to the unit frame, so switching it on reuses them.
---@type table<string, boolean>
local blizzardBuilt = {}
---@type table<function, table<string, boolean>>
local thirdPartyBuilt = {}

-- Every attachment built so far, by unit and then by which frame it hangs off.
---@type table<string, table<any, PortraitAttachment>>
local attachments = {}
-- Which frame the attach function running right now hangs off.
local currentKey

local flareRegistered = false
-- The portrait and mask the provider last reported, by unit.
---@type table<string, table>
local flarePortraits = {}
---@type table<string, table>
local flareMasks = {}
-- One attachment key per portrait and mask pair, so a shape seen before reuses its container.
---@type table<table, table<any, table>>
local flareKeys = {}
-- The key of each unit's current attachment.
---@type table<string, table>
local flareCurrent = {}

---@class PortraitAnchors
local M = {}
addon.Modules.Portrait.Anchors = M

---Brings a host frame in line with whether its attachment is meant to be on. Writing to a Blizzard
---frame waits for combat to end, and only the latest ask counts.
---@param attachment PortraitAttachment
local function Settle(attachment)
	local hook = attachment.Attached and attachment.Reapply or attachment.Restore

	if not hook then
		attachment.Applied = attachment.Attached
		return
	end

	mini:RunWhenCombatEnds(function()
		if attachment.Applied ~= attachment.Attached then
			hook()
			attachment.Applied = attachment.Attached
		end
	end, "MiniAurasPortrait" .. tostring(attachment))
end

---Takes a finished container into the render set and remembers how to take it out again.
---@param unit string
---@param container IconSlotContainer
---@param restore fun()? Undoes what the attach changed on the host frame.
---@param reapply fun()? Redoes it.
local function Register(unit, container, restore, reapply)
	attachments[unit] = attachments[unit] or {}
	attachments[unit][currentKey] = {
		Container = container,
		Restore = restore,
		Reapply = reapply,
		Attached = true,
		Applied = true,
	}

	display:AddContainer(container)
end

---@param attachment PortraitAttachment
local function Attach(attachment)
	if attachment.Attached then
		return
	end

	attachment.Attached = true
	display:AddContainer(attachment.Container)
	Settle(attachment)
end

---@param attachment PortraitAttachment
local function Detach(attachment)
	if not attachment.Attached then
		return
	end

	attachment.Attached = false
	display:RemoveContainer(attachment.Container)
	Settle(attachment)
end

---Registers the target/focus update list, so a kick redraws the portrait when its occupant
---changes. The aura icons underneath track their own unit.
---@param unit string
---@param container IconSlotContainer
local function RegisterUnitUpdate(unit, container)
	if unit == "target" or unit == "focus" then
		local key = currentKey
		observer:RegisterUnitUpdate(unit, function()
			local attachment = attachments[unit] and attachments[unit][key]
			-- A detached container keeps its frames, so a kick drawn on it would still show.
			if attachment and not attachment.Attached then
				return
			end

			display:UpdateKickIcon(unit, container)
		end)
	end
end

---Brings the icons up on containers attached outside the module's own Apply.
local function RefreshDisplay()
	display:EnsureFrames()
	display:ApplyOptions()

	if display:IsTestMode() then
		display:RefreshTestIcons()
	end
end

---Points every icon region in a slot at the portrait itself, cropped to `inset`. Third-party
---portraits are plain textures of arbitrary shape, so the slot has to be stretched onto them.
---@param container IconSlotContainer
---@param portrait table
---@param min number crop coordinate for the left/top edge
---@param max number crop coordinate for the right/bottom edge
---@param mask table? shape mask reused from a detached, shaped third-party portrait.
local function StretchSlotsOverPortrait(container, portrait, min, max, mask)
	local originalSetSlot = container.SetSlot
	container.SetSlot = function(self, slotIndex, options)
		originalSetSlot(self, slotIndex, options)
		local slot = self.Slots[slotIndex]
		if slot and slot.Container and slot.Container.Icon and slot.Container.Cooldown then
			slot.Frame:SetAllPoints(portrait)
			slot.Container.Frame:SetAllPoints(portrait)
			slot.Container.Icon:SetAllPoints(portrait)
			if mask then
				display:ApplyMaskToLayer(slot.Container, mask, min, max)
			else
				slot.Container.Icon:SetTexCoord(min, max, min, max)
			end
			slot.Container.Cooldown:SetAllPoints(portrait)
		end
	end

	-- A resize lays the slots out again, which would pull the stretched slot back to the centre.
	local originalLayout = container.Layout
	container.Layout = function(self)
		originalLayout(self)
		for _, slot in ipairs(self.Slots) do
			if slot.IsUsed then
				slot.Frame:SetAllPoints(portrait)
			end
		end
	end
end

-- Each frame lookup returns the frame the container hangs off and the portrait region it covers,
-- or nil when that addon is not the one running.

---@return table? unitFrame
---@return table? portrait
local function GetBlizzardFrame(unit)
	if unit == "player" then
		if PlayerFrame and PlayerFrame.portrait then
			return PlayerFrame, PlayerFrame.portrait
		end
	elseif unit == "target" then
		if TargetFrame and TargetFrame.portrait then
			return TargetFrame, TargetFrame.portrait
		end
	elseif unit == "focus" then
		if FocusFrame and FocusFrame.portrait then
			return FocusFrame, FocusFrame.portrait
		end
	elseif unit == "pet" then
		if PetFrame and PetFrame.portrait then
			return PetFrame, PetFrame.portrait
		end
	elseif unit == "targettarget" then
		if TargetFrameToT and TargetFrameToT.portrait then
			return TargetFrameToT, TargetFrameToT.portrait
		end
	end

	return nil
end

---@return table? unitFrame
---@return table? portrait
local function GetUUFFrame(unit)
	if unit == "player" then
		if UUF_Player and UUF_Player.Portrait then
			return UUF_Player, UUF_Player.Portrait
		end
	elseif unit == "target" then
		if UUF_Target and UUF_Target.Portrait then
			return UUF_Target, UUF_Target.Portrait
		end
	elseif unit == "focus" then
		if UUF_Focus and UUF_Focus.Portrait then
			return UUF_Focus, UUF_Focus.Portrait
		end
	elseif unit == "pet" then
		if UUF_Pet and UUF_Pet.Portrait then
			return UUF_Pet, UUF_Pet.Portrait
		end
	end

	return nil
end

---@return table? unitFrame
---@return table? portrait
local function GetTPerlFrame(unit)
	if unit == "player" then
		if TPerl_PlayerportraitFrame then
			return TPerl_PlayerportraitFrame, TPerl_PlayerportraitFrame
		end
	elseif unit == "target" then
		if TPerl_TargetportraitFrame then
			return TPerl_TargetportraitFrame, TPerl_TargetportraitFrame
		end
	elseif unit == "focus" then
		if TPerl_FocusportraitFrame then
			return TPerl_FocusportraitFrame, TPerl_FocusportraitFrame
		end
	end

	return nil
end

---@param unit string
---@return table? unitFrame
---@return table? portrait
local function GetMSUFFrame(unit)
	local registry = _G.MSUF_UnitFrames
	if type(registry) ~= "table" then
		return nil, nil
	end

	local frame = registry[unit]
	if not frame then
		return nil, nil
	end

	if frame.IsForbidden and frame:IsForbidden() then
		return nil, nil
	end

	-- Prefer 3D model when active, fall back to 2D portrait texture
	local portrait = rawget(frame, "portraitModel") or frame.portrait

	return frame, portrait
end

---@param unit string
---@return table? unitFrame
---@return table? portrait
local function GetSUFFrame(unit)
	local frame = _G["SUFUnit" .. unit]
	if not frame or (frame.IsForbidden and frame:IsForbidden()) then
		return nil, nil
	end

	-- frame.portrait points at whichever visual the profile picked (3D model, 2D texture or class
	-- icon). The unused one stays around hidden, so it must not be preferred over this.
	local portrait = frame.portrait
	if not portrait then
		return nil, nil
	end

	return frame, portrait
end

---@param unit string
---@return table? unitFrame
---@return table? portrait
---@return table? mask shape mask, present only on a detached portrait shaped other than "none".
local function GetEllesmereUIFrame(unit)
	local frame
	if unit == "player" then
		frame = _G["EllesmereUIUnitFrames_Player"]
	elseif unit == "target" then
		frame = _G["EllesmereUIUnitFrames_Target"]
	elseif unit == "focus" then
		frame = _G["EllesmereUIUnitFrames_Focus"]
	elseif unit == "pet" then
		frame = _G["EllesmereUIUnitFrames_Pet"]
	elseif unit == "targettarget" then
		frame = _G["EllesmereUIUnitFrames_TargetTarget"]
	end

	if not frame or (frame.IsForbidden and frame:IsForbidden()) then
		return nil, nil
	end

	-- frame.Portrait is the active visual (2D texture / 3D PlayerModel / class icon),
	-- and frame.Portrait.backdrop is the parent Frame that owns the slot. Anchor to the
	-- backdrop since it's always a Frame with stable dimensions across portrait modes.
	local portrait = frame.Portrait and frame.Portrait.backdrop
	if not portrait then
		return nil, nil
	end

	-- This frame ships with its portrait hidden, and icons there would cover the health bar.
	if unit == "targettarget" and not portrait:IsShown() then
		return nil, nil
	end

	-- Detached, shaped portraits clip themselves with this MaskTexture, reused live if the user
	-- changes shape.
	return frame, portrait, portrait._shapeMask
end

---@param unit string
---@return table? unitFrame
---@return table? portrait
local function GetEQolFrame(unit)
	local frame
	if unit == "player" then
		frame = _G.EQOLUFPlayerFrame
	elseif unit == "target" then
		frame = _G.EQOLUFTargetFrame
	elseif unit == "focus" then
		frame = _G.EQOLUFFocusFrame
	elseif unit == "pet" then
		frame = _G.EQOLUFPetFrame
	end

	if not frame or (frame.IsForbidden and frame:IsForbidden()) then
		return nil, nil
	end

	local portrait = frame.portraitHolder or frame.portrait
	if not portrait then
		return nil, nil
	end

	return frame, portrait
end

---@return table? api
local function GetFlareUIAPI()
	local api = _G.FlareUI_UnitFramesAPI
	if type(api) ~= "table" or type(api.version) ~= "number" or api.version < 1 then
		return nil
	end

	return api
end

---@param unit string
---@return table? unitFrame
---@return table? portrait
---@return table? mask round mask in ring styles, nil when the portrait is square.
local function GetFlareUIFrame(unit)
	local api = GetFlareUIAPI()
	if not api then
		return nil, nil
	end

	local frame = api:GetFrame(unit)
	if not frame or (frame.IsForbidden and frame:IsForbidden()) then
		return nil, nil
	end

	local portrait, mask = api:GetPortrait(unit)
	if not portrait then
		return nil, nil
	end

	return frame, portrait, mask
end

---@return table? unitFrame
---@return table? portrait
local function GetElvUIFrame(unit)
	if unit == "player" then
		if ElvUF_Player and ElvUF_Player.Portrait then
			return ElvUF_Player, ElvUF_Player.Portrait
		end
	elseif unit == "target" then
		if ElvUF_Target and ElvUF_Target.Portrait then
			return ElvUF_Target, ElvUF_Target.Portrait
		end
	elseif unit == "focus" then
		if ElvUF_Focus and ElvUF_Focus.Portrait then
			return ElvUF_Focus, ElvUF_Focus.Portrait
		end
	elseif unit == "targettarget" then
		-- A portrait switched off there stays behind hidden, and icons on it would cover the bars.
		if ElvUF_TargetTarget and ElvUF_TargetTarget.Portrait and ElvUF_TargetTarget.Portrait:IsShown() then
			return ElvUF_TargetTarget, ElvUF_TargetTarget.Portrait
		end
	end

	return nil
end

---@param unit string
local function AttachBlizzardFrame(unit)
	local unitFrame, portrait = GetBlizzardFrame(unit)

	if not unitFrame or not portrait then
		return
	end

	local mask = display:GetPortraitMask(unitFrame) or display:CreatePortraitMask(portrait)
	-- Drops the portrait and its icons a strata below the unit frame, so the border art draws over
	-- the icon edge instead of the other way round.
	local portraitLayer, snapshot
	-- These two masks follow the portrait, and moving it out of its frame blacks out the border art.
	if unit ~= "pet" and unit ~= "targettarget" then
		portraitLayer, snapshot = display:CreatePortraitLayer(portrait)
	end

	-- The shadow priest insanity bar pins Voidform's portrait flipbook at LOW strata, level 1,
	-- where the portrait's own art normally covers all but its halo. The demoted portrait would
	-- sit a strata below that and take the whole additive wash, so the flipbook comes down to
	-- level 0 of the portrait's new strata, behind the layer at level 1.
	local voidGlow = unit == "player" and portraitLayer and InsanityBarFrame and InsanityBarFrame.PortraitGlow or nil
	local glowStrata = voidGlow and voidGlow:GetFrameStrata()
	local glowLevel = voidGlow and voidGlow:GetFrameLevel()
	if voidGlow then
		voidGlow:SetFrameStrata(portraitLayer:GetFrameStrata())
		voidGlow:SetFrameLevel(0)
	end

	local container = display:CreateContainer(unitFrame, portrait, unit, { 0.1, 0.9, 0.1, 0.9 }, mask, portraitLayer)
	if not container then return end

	if not portraitLayer and unit == "pet" then
		container.Frame:SetFrameLevel(math.max(0, (PetFrame:GetFrameLevel() or 0) - 2))
	end

	if mask then
		local originalSetSlot = container.SetSlot
		container.SetSlot = function(self, slotIndex, options)
			originalSetSlot(self, slotIndex, options)
			local slot = self.Slots[slotIndex]
			if slot and slot.Container then
				display:ApplyMaskToLayer(slot.Container, mask, 0.1, 0.9)
			end
		end
	end

	RegisterUnitUpdate(unit, container)

	-- Only matters while the portrait still shares a frame with the border art, since on its own
	-- layer it has no siblings to sort against.
	local drawLayer, drawSubLevel
	if not portraitLayer and portrait.GetDrawLayer then
		drawLayer, drawSubLevel = portrait:GetDrawLayer()
		portrait:SetDrawLayer("BACKGROUND", 0)
	end

	local function Restore()
		if portraitLayer then
			display:RestorePortrait(portrait, snapshot)
		elseif drawLayer then
			portrait:SetDrawLayer(drawLayer, drawSubLevel)
		end

		if voidGlow then
			voidGlow:SetFrameStrata(glowStrata)
			voidGlow:SetFrameLevel(glowLevel)
		end
	end

	local function Reapply()
		if portraitLayer then
			display:MovePortraitToLayer(portrait, portraitLayer, snapshot)
		elseif drawLayer then
			portrait:SetDrawLayer("BACKGROUND", 0)
		end

		if voidGlow then
			voidGlow:SetFrameStrata(portraitLayer:GetFrameStrata())
			voidGlow:SetFrameLevel(0)
		end
	end

	Register(unit, container, Restore, Reapply)
end

---@param unit string
local function AttachElvUIFrame(unit)
	local elvuiFrame, elvuiPortrait = GetElvUIFrame(unit)

	if not elvuiFrame or not elvuiPortrait then
		return
	end

	local container = display:CreateContainer(elvuiFrame, elvuiPortrait, unit, { 0.07, 0.93, 0.07, 0.93 })
	if not container then return end
	-- 3D models are frames, whereas 2D portraits are textures with no frame level of their own.
	local portraitLevel = elvuiPortrait.GetFrameLevel and elvuiPortrait:GetFrameLevel()
		or elvuiFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel)

	-- ElvUI is the one case that leaves the slot frame where the container put it and only
	-- stretches the icon and cooldown, so it cannot use the shared helper.
	local originalSetSlot = container.SetSlot
	container.SetSlot = function(self, slotIndex, options)
		originalSetSlot(self, slotIndex, options)
		local slot = self.Slots[slotIndex]
		if slot and slot.Container and slot.Container.Icon and slot.Container.Cooldown then
			slot.Container.Icon:SetAllPoints(elvuiPortrait)
			-- get rid of the border
			slot.Container.Icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
			slot.Container.Cooldown:SetAllPoints(elvuiPortrait)
		end
	end

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
local function AttachTPerlFrame(unit)
	local tperlFrame, tperlPortrait = GetTPerlFrame(unit)

	if not tperlFrame or not tperlPortrait then
		return
	end

	local container = display:CreateContainer(tperlFrame, tperlPortrait, unit)
	if not container then return end
	local portraitLevel = tperlPortrait.GetFrameLevel and tperlPortrait:GetFrameLevel()
		or tperlFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
local function AttachUUFFrame(unit)
	local uufFrame, uufPortrait = GetUUFFrame(unit)

	if not uufFrame or not uufPortrait then
		return
	end

	-- UUF renders portraits inside HighLevelContainer at level 999, so the container parents to
	-- the portrait's own parent to keep the frame levels consistent.
	local highLevelContainer = uufPortrait:GetParent()
	local container = display:CreateContainer(highLevelContainer, uufPortrait, unit, { 0.07, 0.93, 0.07, 0.93 })
	if not container then return end
	local portraitLevel = uufPortrait.GetFrameLevel and uufPortrait:GetFrameLevel()
		or highLevelContainer:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel + 1)

	StretchSlotsOverPortrait(container, uufPortrait, 0.07, 0.93)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
local function AttachMSUFFrame(unit)
	local msufFrame, msufPortrait = GetMSUFFrame(unit)

	if not msufFrame or not msufPortrait then
		return
	end

	local container = display:CreateContainer(msufFrame, msufPortrait, unit, { 0.07, 0.93, 0.07, 0.93 })
	if not container then return end
	local portraitLevel = msufPortrait.GetFrameLevel and msufPortrait:GetFrameLevel()
		or msufFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel + 10)

	StretchSlotsOverPortrait(container, msufPortrait, 0.07, 0.93)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
local function AttachEllesmereUIFrame(unit)
	local euiFrame, euiPortrait, euiMask = GetEllesmereUIFrame(unit)

	if not euiFrame or not euiPortrait then
		return
	end

	-- EllesmereUI paints its portrait edge to edge, so there is nothing to inset from.
	local container = display:CreateContainer(euiFrame, euiPortrait, unit, { 0.15, 0.85, 0.15, 0.85 }, euiMask, nil, true)
	if not container then return end
	local portraitLevel = euiPortrait.GetFrameLevel and euiPortrait:GetFrameLevel()
		or euiFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel + 10)

	-- EllesmereUI insets its portrait texture with SetTexCoord(0.15, 0.85). Match that on our
	-- overlay so the CC icon visually fills the same area as the portrait beneath it.
	StretchSlotsOverPortrait(container, euiPortrait, 0.15, 0.85, euiMask)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
local function AttachEQolFrame(unit)
	local eqolFrame, eqolPortrait = GetEQolFrame(unit)

	if not eqolFrame or not eqolPortrait then
		return
	end

	local container = display:CreateContainer(eqolFrame, eqolPortrait, unit, { 0.07, 0.93, 0.07, 0.93 })
	if not container then return end
	local portraitLevel = eqolPortrait.GetFrameLevel and eqolPortrait:GetFrameLevel()
		or eqolFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel + 10)

	StretchSlotsOverPortrait(container, eqolPortrait, 0.07, 0.93)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
local function AttachSUFFrame(unit)
	local sufFrame, sufPortrait = GetSUFFrame(unit)

	if not sufFrame or not sufPortrait then
		return
	end

	local container = display:CreateContainer(sufFrame, sufPortrait, unit, { 0.07, 0.93, 0.07, 0.93 })
	if not container then return end
	local portraitLevel = sufPortrait.GetFrameLevel and sufPortrait:GetFrameLevel()
		or sufFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel + 10)

	StretchSlotsOverPortrait(container, sufPortrait, 0.07, 0.93)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---@param unit string
---@param flareFrame table
---@param flarePortrait table
---@param flareMask table?
local function BuildFlareUIFrame(unit, flareFrame, flarePortrait, flareMask)
	-- A ring mask clips to the portrait's exact rect, so the icons must cover it with no inset.
	local flush = flareMask ~= nil
	local container = display:CreateContainer(flareFrame, flarePortrait, unit, { 0.07, 0.93, 0.07, 0.93 }, flareMask, nil, flush)
	if not container then return end
	local portraitLevel = flarePortrait.GetFrameLevel and flarePortrait:GetFrameLevel()
		or flareFrame:GetFrameLevel()
		or 0
	container.Frame:SetFrameLevel(portraitLevel + 10)

	StretchSlotsOverPortrait(container, flarePortrait, 0.07, 0.93, flareMask)

	RegisterUnitUpdate(unit, container)
	Register(unit, container)
end

---Attaches once at load, for provider versions without the portrait callback.
---@param unit string
local function AttachFlareUIFrame(unit)
	local api = GetFlareUIAPI()
	if api and api.RegisterCallback then
		return
	end

	local flareFrame, flarePortrait, flareMask = GetFlareUIFrame(unit)

	if not flareFrame or not flarePortrait then
		return
	end

	BuildFlareUIFrame(unit, flareFrame, flarePortrait, flareMask)
end

-- Third-party attach functions and the units each one supports. Every addon gets a look at every
-- unit, and whichever is actually loaded is the one that attaches.
local THIRD_PARTY_ATTACH = { -- luaconv: references the attach functions above
	{ Attach = AttachElvUIFrame,        Units = { "player", "target", "focus", "targettarget" } },
	{ Attach = AttachTPerlFrame,        Units = { "player", "target", "focus" } },
	{ Attach = AttachUUFFrame,          Units = { "player", "target", "focus", "pet" } },
	{ Attach = AttachMSUFFrame,         Units = { "player", "target", "focus", "pet", "targettarget" } },
	{ Attach = AttachEllesmereUIFrame,  Units = { "player", "target", "focus", "pet", "targettarget" } },
	{ Attach = AttachEQolFrame,         Units = { "player", "target", "focus", "pet" } },
	{ Attach = AttachSUFFrame,          Units = { "player", "target", "focus", "pet", "targettarget" } },
	{ Attach = AttachFlareUIFrame,      Units = { "player", "target", "focus" } },
}

---Builds the unit's frame on first use, then attaches or detaches it to follow its switch.
---@param unit string
---@param key any which host frame the attachment hangs off
---@param build fun(unit: string)
local function Follow(unit, key, build)
	local attachment = attachments[unit] and attachments[unit][key]

	if not display:IsUnitOn(unit) then
		if attachment then
			Detach(attachment)
		end
	elseif attachment then
		Attach(attachment)
	elseif key == BLIZZARD_KEY then
		-- The build re-parents the host portrait, which waits for combat to end. The icons come
		-- up with the next options pass, so a deferred build asks for one itself.
		local immediate = true

		mini:RunWhenCombatEnds(function()
			if not display:IsUnitOn(unit) then
				-- Switched off while waiting, so it was never built and has to be looked for later.
				blizzardBuilt[unit] = nil
			elseif not (attachments[unit] and attachments[unit][key]) then
				currentKey = key
				build(unit)

				if not immediate then
					RefreshDisplay()
				end
			end
		end, "MiniAurasPortraitBuild" .. unit)

		immediate = false
	else
		currentKey = key
		build(unit)
	end
end

---@param portrait table
---@param mask table?
---@return table key
local function FlareKey(portrait, mask)
	local byMask = flareKeys[portrait]
	if not byMask then
		byMask = {}
		flareKeys[portrait] = byMask
	end

	local maskKey = mask or false
	local key = byMask[maskKey]
	if not key then
		key = {}
		byMask[maskKey] = key
	end

	return key
end

---Moves a unit's icons onto the portrait and mask the provider last reported, or takes them off
---when it reported none.
---@param unit string
---@return boolean changed whether an attachment came on or went off.
local function SyncFlareUnit(unit)
	local portrait = flarePortraits[unit]
	local mask = flareMasks[unit]
	local key = portrait and FlareKey(portrait, mask)
	local current = flareCurrent[unit]
	local changed = false

	if current and current ~= key then
		Detach(attachments[unit][current])
		flareCurrent[unit] = nil
		changed = true
	end

	if not key then
		return changed
	end

	local attachment = attachments[unit] and attachments[unit][key]
	local wasAttached = attachment ~= nil and attachment.Attached

	-- CreateContainer gives up on a secret size after building, so wait for a readable one.
	if not attachment and (issecretvalue(portrait:GetWidth()) or issecretvalue(portrait:GetHeight())) then
		return changed
	end

	Follow(unit, key, function()
		local api = GetFlareUIAPI()
		local frame = api and api:GetFrame(unit)
		if frame and not (frame.IsForbidden and frame:IsForbidden()) then
			BuildFlareUIFrame(unit, frame, portrait, mask)
		end
	end)

	attachment = attachments[unit] and attachments[unit][key]
	if not attachment then
		return changed
	end

	flareCurrent[unit] = key

	if not attachment.Attached then
		return changed or wasAttached
	end

	-- The size hook may not fire while a detached container is hidden.
	display:ResizeIcons(attachment.Container, portrait:GetWidth(), portrait:GetHeight(), mask and 0 or display.PortraitInset)

	if wasAttached then
		return changed
	end

	-- A kick that landed while the icons were off was skipped, so draw it now.
	if unit == "target" or unit == "focus" then
		display:UpdateKickIcon(unit, attachment.Container)
	end

	return true
end

---@param unit string
---@param portrait table?
---@param mask table?
local function OnFlarePortrait(unit, portrait, mask)
	if not flareRegistered or not FLARE_UNIT_SET[unit] then
		return
	end

	flarePortraits[unit] = portrait
	flareMasks[unit] = mask
	if SyncFlareUnit(unit) then
		RefreshDisplay()
	end
end

---@return boolean registered false when the provider is missing or predates the callback.
local function RegisterFlareCallback()
	if flareRegistered then
		return true
	end

	local api = GetFlareUIAPI()
	if not api or not api.RegisterCallback then
		return false
	end

	-- The first callback waits for a layout, so start from what shows now.
	for _, unit in ipairs(FLARE_UNITS) do
		local _, portrait, mask = GetFlareUIFrame(unit)
		flarePortraits[unit] = portrait
		flareMasks[unit] = mask
	end

	flareRegistered = true
	api:RegisterCallback(FLARE_CALLBACK_OWNER, OnFlarePortrait)
	return true
end

local function UnregisterFlareCallback()
	if not flareRegistered then
		return
	end

	flareRegistered = false
	GetFlareUIAPI():UnregisterCallback(FLARE_CALLBACK_OWNER)
end

function M:AttachBlizzardFrames()
	for _, unit in ipairs(BLIZZARD_UNITS) do
		local attachment = attachments[unit] and attachments[unit][BLIZZARD_KEY]

		-- A unit looked for once and not found is not looked for again.
		if attachment or not blizzardBuilt[unit] then
			if display:IsUnitOn(unit) then
				blizzardBuilt[unit] = true
			end

			Follow(unit, BLIZZARD_KEY, AttachBlizzardFrame)
		end
	end
end

---Deferred until the world loads, since third-party frames do not exist before then.
function M:AttachThirdPartyFrames()
	for _, entry in ipairs(THIRD_PARTY_ATTACH) do
		local built = thirdPartyBuilt[entry.Attach]

		if not built then
			built = {}
			thirdPartyBuilt[entry.Attach] = built
		end

		for _, unit in ipairs(entry.Units) do
			local attachment = attachments[unit] and attachments[unit][entry.Attach]

			if attachment or not built[unit] then
				if display:IsUnitOn(unit) then
					built[unit] = true
				end

				Follow(unit, entry.Attach, entry.Attach)
			end
		end
	end

	if RegisterFlareCallback() then
		for _, unit in ipairs(FLARE_UNITS) do
			SyncFlareUnit(unit)
		end
	end
end

---Takes every attachment of one unit back off, putting each host frame as it was found.
---@param unit string
function M:DetachUnit(unit)
	for _, attachment in pairs(attachments[unit] or {}) do
		Detach(attachment)
	end
end

function M:DetachAll()
	UnregisterFlareCallback()

	for unit in pairs(attachments) do
		M:DetachUnit(unit)
	end

	-- A build still waiting on combat must not land on a module that has since been disabled.
	for _, unit in ipairs(BLIZZARD_UNITS) do
		mini:RunWhenCombatEnds(function() end, "MiniAurasPortraitBuild" .. unit)

		if not (attachments[unit] and attachments[unit][BLIZZARD_KEY]) then
			blizzardBuilt[unit] = nil
		end
	end
end

---@class PortraitAttachment
---@field Container IconSlotContainer
---@field Restore fun()? Puts back what the attach changed on the host frame.
---@field Reapply fun()? Makes the same changes again.
---@field Attached boolean Whether the unit is meant to be attached now.
---@field Applied boolean Whether the host frame currently carries the attach's changes.

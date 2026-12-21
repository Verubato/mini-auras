local _, addon = ...
local M = addon.Core.Frames
local moduleUtil = addon.Utils.ModuleUtil
-- Two, because the subgroup walk below is nested inside the group walk.
local groupScratch = {}
local childScratch = {}
local seen = {}
local callbacks = {}
-- Button -> the unit it last reported, or false before it has one.
local hookedUnits = {}
local installed = false

-- Coalesced because a header shows and re-points all of its buttons in one go.
local QueueNotify = moduleUtil:Coalesced(function()
	for _, callback in ipairs(callbacks) do
		callback()
	end
end)

---@param button table
---@param name string
---@param value any
local function OnAttributeChanged(button, name, value)
	-- A header writes the unit again on every update, moved or not.
	if name ~= "unit" or hookedUnits[button] == (value or false) then
		return
	end

	hookedUnits[button] = value or false
	QueueNotify()
end

---Hooks one oUF frame if it is a group header's button. The same callback hands over nameplates
---and the player's own frames, which no group module anchors to.
---@param frame table
local function HookButton(frame)
	if frame.isNameplate or hookedUnits[frame] ~= nil then
		return
	end

	local header = frame:GetParent()

	if not header or not header.GetAttribute or not header:GetAttribute("oUF-headerType") then
		return
	end

	hookedUnits[frame] = frame:GetAttribute("unit") or false
	frame:HookScript("OnShow", QueueNotify)
	frame:HookScript("OnHide", QueueNotify)
	frame:HookScript("OnAttributeChanged", OnAttributeChanged)
end

---Appends a secure header's unit buttons, read from the child1..childN attributes the header
---publishes. ElvUI reads its own buttons this way rather than from GetChildren, and unlike
---frame.unit an attribute cannot go missing while a unit is still resolving.
---@param header table
---@param visibleOnly boolean
---@param frames table Frames are appended here.
---@return boolean isHeader Whether this was a secure header at all, so the caller knows when to
---fall back to walking children.
local function AppendHeaderChildren(header, visibleOnly, frames)
	if not header.GetAttribute then
		return false
	end

	local child = header:GetAttribute("child1")

	if not child then
		return false
	end

	local i = 1

	while child do
		M:AppendUnitChild(child, visibleOnly, frames, seen)

		i = i + 1
		child = header:GetAttribute("child" .. i)
	end

	return true
end

---Appends the ElvUI unit frames.
---@param visibleOnly boolean
---@param frames table Frames are appended here.
function M:ElvUIFrames(visibleOnly, frames)
	if not ElvUI then
		return
	end

	---@diagnostic disable-next-line: deprecated
	local elvuiSuccess, E = pcall(unpack, ElvUI)

	if not elvuiSuccess or not E then
		return
	end

	local ufSuccess, UF = pcall(E.GetModule, E, "UnitFrames")

	if not ufSuccess or not UF or not UF.headers then
		return
	end

	wipe(seen)

	for groupName in pairs(UF.headers) do
		local group = UF[groupName]

		-- Tank and assist are headers in their own right, party and raid are plain containers
		-- holding one header per subgroup.
		if group and group.GetChildren and not AppendHeaderChildren(group, visibleOnly, frames) then
			for _, frame in ipairs(M:Children(groupScratch, group)) do
				-- Health is how ElvUI itself tells a unit button from a subgroup header.
				if frame.Health then
					M:AppendUnitChild(frame, visibleOnly, frames, seen)
				elseif not AppendHeaderChildren(frame, visibleOnly, frames) then
					M:AppendUnitChildren(childScratch, frame, visibleOnly, frames, seen)
				end
			end
		end
	end
end

---Registers a callback for ElvUI's group buttons coming, going, or changing unit. A state driver
---shows them, and it can run after the roster refresh has already looked.
---
---Cannot be taken back off, so the callback must gate itself on its module being enabled.
---@param callback fun()
function M:HookElvUIVisibility(callback)
	if not ElvUI then
		return
	end

	callbacks[#callbacks + 1] = callback

	if installed then
		return
	end

	---@diagnostic disable-next-line: deprecated
	local success, E = pcall(unpack, ElvUI)
	local oUF = success and E and E.oUF

	if not oUF or not oUF.RegisterInitCallback then
		return
	end

	installed = true

	for _, frame in ipairs(oUF.objects or {}) do
		HookButton(frame)
	end

	oUF:RegisterInitCallback(HookButton)
end

-- Mock environment for testing the 12.1 AuraContainer path without a WoW client.
-- Call M.setup() after wow_api.setup(), then M.loadDisplay() for the real display module.

local M = {}

M.restricted = false
M.batchSize = 10
-- The file the global font option resolves to, and nil means nothing is picked.
M.fontFace = nil
-- Button methods to leave off, for the display's older-build fallbacks. Cleared by M.reset.
M.missingButtonMethods = {}
-- Whether the mocked client is behind a loading screen, read by the background sweep.
M.loadingScreen = false

local FORBIDDEN_ERROR = "Attempt to access forbidden object from code tainted by an AddOn"

local tickers = {}
local timers = {}
-- Frames carrying an OnUpdate, in creation order. The background sweep rides one, so a pump has
-- to hand out frames as well as ticks.
local updaters = {}
-- What one pumped frame claims to have taken. Long enough that anything pacing itself per second
-- gets its whole allowance in one pump.
local FRAME_ELAPSED = 1

-- Registry of every frame created through the mock, so tests can reach event frames that
-- modules create internally (KickTracker watchers, module eventsFrames, ...).
M.frames = {}

---Returns the most recently created frame that has the given script set (default "OnEvent").
function M.lastFrameWithScript(scriptName)
	scriptName = scriptName or "OnEvent"
	for i = #M.frames, 1, -1 do
		if M.frames[i]._scripts and M.frames[i]._scripts[scriptName] then
			return M.frames[i]
		end
	end
	return nil
end

---Returns the most recently created frame registered for the given event.
function M.lastFrameForEvent(event)
	for i = #M.frames, 1, -1 do
		local registered = M.frames[i]._events
		if registered and registered[event] then
			return M.frames[i]
		end
	end
	return nil
end

local frameCount = 0
-- True while the mock is standing in for the client rather than for a call an addon made, which is
-- our initializeFrame callback and a frame dragging its children's levels along with its own.
local clientDriven = false

local function IsUnderAuraButton(frame)
	local current = frame
	while current do
		if current._isAuraButton then
			return true
		end
		current = current._parent
	end
	return false
end

-- Wraps every function on a frame so calls error while restricted, matching the client's
-- forbidden-object behavior. Even Hide() on an addon-created child under an aura button errors.
local function GuardRestricted(frame)
	for key, value in pairs(frame) do
		if type(value) == "function" then
			frame[key] = function(...)
				if M.restricted and not clientDriven and IsUnderAuraButton(frame) then
					error(FORBIDDEN_ERROR .. " - Usage: self:" .. key .. "()")
				end
				return value(...)
			end
		end
	end
end

local function NewAnimationGroup(owner)
	local anim = { _playing = false, _owner = owner }
	function anim:Play()
		anim._playing = true
	end
	function anim:Stop()
		anim._playing = false
	end
	function anim:IsPlaying()
		return anim._playing
	end
	function anim:SetLooping() end
	function anim:CreateAnimation()
		local a = {}
		local function noop() end
		setmetatable(a, { __index = function() return noop end })
		return a
	end
	return anim
end

-- What a font string built from an inherit template reports before anything sets a font on it.
local TEMPLATE_FACE = "MockFont"
local TEMPLATE_SIZE = 10

local function NewRegion(parent, regionType, inheritedFace)
	local region = {
		_parent = parent,
		_type = regionType,
		_shown = true,
		_calls = {},
	}

	-- _lastArgs keeps the most recent argument list per method, so tests can assert on what was
	-- applied.
	region._lastArgs = {}

	local function record(name)
		region[name] = function(_, ...)
			region._calls[name] = (region._calls[name] or 0) + 1
			region._lastArgs[name] = { ... }
			return nil
		end
	end

	for _, name in ipairs({
		"SetAllPoints", "SetPoint", "ClearAllPoints", "SetTexture", "SetTexCoord",
		"AddMaskTexture", "RemoveMaskTexture", "SetVertexColor", "SetBlendMode", "SetDesaturated", "SetScale",
		"SetAtlas",
		-- Takes a sprite index straight to the C side, so it is the only way to paint a raid
		-- marker whose index is secret.
		"SetSpriteSheetCell",
		"SetText", "SetFont", "SetTextColor", "SetShadowColor", "SetShadowOffset",
		"SetJustifyH", "SetDrawLayer", "SetColorTexture", "SetSize", "SetWordWrap",
		"SetAlpha", "SetWidth", "SetHeight",
	}) do
		record(name)
	end

	function region:GetObjectType()
		return region._type
	end
	function region:GetText()
		local args = region._lastArgs.SetText
		return args and args[1] or ""
	end
	-- One art slot in the client, so setting an atlas clears the texture and the other way round.
	local recordSetTexture, recordSetAtlas = region.SetTexture, region.SetAtlas
	function region:SetTexture(...)
		region._lastArgs.SetAtlas = nil
		return recordSetTexture(self, ...)
	end
	function region:SetAtlas(...)
		region._lastArgs.SetTexture = nil
		return recordSetAtlas(self, ...)
	end
	function region:GetTexture()
		local args = region._lastArgs.SetTexture
		return args and args[1] or nil
	end
	function region:GetAtlas()
		local args = region._lastArgs.SetAtlas
		return args and args[1] or nil
	end
	-- A string built without an inherit template has no font until something sets one, and says so.
	function region:GetFont()
		local args = region._lastArgs.SetFont

		if args then
			return args[1], args[2], args[3]
		end

		if inheritedFace then
			return inheritedFace, TEMPLATE_SIZE, ""
		end

		return nil
	end
	function region:GetStringWidth()
		return 0
	end
	function region:GetStringHeight()
		return 10
	end

	function region:Show()
		region._shown = true
	end
	function region:SetShown(shown)
		region._shown = shown and true or false
	end
	function region:Hide()
		region._shown = false
	end
	function region:IsShown()
		return region._shown
	end

	if IsUnderAuraButton(parent) then
		GuardRestricted(region)
	end

	return region
end

function M.NewFrame(frameType, name, parent, template)
	frameCount = frameCount + 1
	local frame = {
		_type = frameType,
		_name = name or ("MockFrame" .. frameCount),
		_parent = parent,
		_template = template,
		_shown = true,
		_points = {},
		_level = parent and parent._level or 1,
		_width = 0,
		_height = 0,
		_scripts = {},
		_calls = {},
		_lastArgs = {},
	}

	frame._events = {}
	-- Both tokens a unit-filtered registration covers, which is how a pet-cast interrupt
	-- reaches its owner's entry.
	frame._eventUnits = {}

	function frame:SetScript(event, fn)
		frame._scripts[event] = fn

		if event == "OnUpdate" and fn and not frame._updaterListed then
			frame._updaterListed = true
			updaters[#updaters + 1] = frame
		end
	end
	function frame:HookScript(event, fn)
		local previous = frame._scripts[event]
		if not previous then
			frame:SetScript(event, fn)
			return
		end

		frame._scripts[event] = function(...)
			previous(...)
			fn(...)
		end
	end
	function frame:GetScript(event)
		return frame._scripts[event]
	end
	function frame:TriggerEvent(event, ...)
		if frame._scripts.OnEvent then
			frame._scripts.OnEvent(frame, event, ...)
		end
	end
	function frame:RegisterEvent(event)
		frame._events[event] = true
	end
	function frame:RegisterUnitEvent(event, unit, otherUnit)
		frame._events[event] = unit or true
		frame._eventUnits[event] = { unit, otherUnit }
	end
	function frame:UnregisterEvent(event)
		frame._events[event] = nil
	end
	function frame:UnregisterAllEvents()
		frame._events = {}
		frame._eventUnits = {}
	end

	function frame:Show()
		frame._shown = true
	end
	function frame:Hide()
		frame._shown = false
	end
	function frame:SetShown(shown)
		frame._shown = shown and true or false
	end
	function frame:IsShown()
		return frame._shown
	end
	function frame:IsVisible()
		local current = frame
		while current do
			if not current._shown then
				return false
			end
			current = current._parent
		end
		return true
	end

	function frame:SetParent(newParent)
		frame._parent = newParent
	end
	function frame:GetParent()
		return frame._parent
	end
	function frame:GetName()
		return frame._name
	end

	function frame:SetPoint(point, relativeTo, relativePoint, x, y)
		frame._points[#frame._points + 1] = {
			point = point, relativeTo = relativeTo, relativePoint = relativePoint, x = x, y = y,
		}
	end
	function frame:SetAllPoints(target)
		frame._points[#frame._points + 1] = { point = "ALL", relativeTo = target }
	end
	function frame:ClearAllPoints()
		frame._points = {}
	end
	function frame:GetNumPoints()
		return #frame._points
	end
	function frame:GetPoint(index)
		local p = frame._points[index or 1]
		if not p then
			return nil
		end
		return p.point, p.relativeTo, p.relativePoint, p.x, p.y
	end

	function frame:SetSize(w, h)
		frame._calls.SetSize = (frame._calls.SetSize or 0) + 1
		frame._width, frame._height = w, h or w
	end
	function frame:GetWidth()
		return frame._width
	end
	function frame:GetHeight()
		return frame._height
	end
	function frame:SetScale(scale)
		frame._scale = scale
	end
	function frame:GetScale()
		return frame._scale or 1
	end
	-- Frames are never laid out here, so rect queries return nil until a test calls SetMockRect.
	-- Anchor-normalization code treats nil as an unavailable rect and skips.
	function frame:SetMockRect(left, bottom, width, height)
		frame._rect = { left = left, bottom = bottom, width = width, height = height }
	end
	function frame:GetLeft()
		return frame._rect and frame._rect.left
	end
	function frame:GetRight()
		return frame._rect and (frame._rect.left + frame._rect.width)
	end
	function frame:GetBottom()
		return frame._rect and frame._rect.bottom
	end
	function frame:GetTop()
		return frame._rect and (frame._rect.bottom + frame._rect.height)
	end
	function frame:GetCenter()
		if not frame._rect then
			return nil
		end
		return frame._rect.left + frame._rect.width / 2, frame._rect.bottom + frame._rect.height / 2
	end
	function frame:SetFrameLevel(level)
		-- The client shifts a frame's children with it so relative levels hold. The pet portrait
		-- path depends on that when Anchors lowers the container after creation.
		local delta = level - (frame._level or 0)
		frame._level = level
		if delta ~= 0 then
			local wasClientDriven = clientDriven
			clientDriven = true

			for _, other in ipairs(M.frames) do
				if other._parent == frame then
					other:SetFrameLevel((other._level or 0) + delta)
				end
			end

			clientDriven = wasClientDriven
		end
	end
	function frame:GetFrameLevel()
		return frame._level
	end
	function frame:SetFrameStrata(strata)
		frame._strata = strata
	end
	function frame:GetFrameStrata()
		return frame._strata or "MEDIUM"
	end
	function frame:SetIgnoreParentScale(value)
		frame._ignoreParentScale = value
	end
	function frame:IsIgnoringParentScale()
		return frame._ignoreParentScale == true
	end
	function frame:SetIgnoreParentAlpha() end
	function frame:SetFlattensRenderLayers(value)
		frame._flattens = value
	end
	function frame:SetAlpha(alpha)
		frame._alpha = alpha
	end
	function frame:SetAlphaFromBoolean() end
	function frame:RegisterForDrag() end
	function frame:SetMovable(movable)
		frame._movable = movable and true or false
	end
	function frame:IsMovable()
		return frame._movable == true
	end
	function frame:SetClampedToScreen(clamped)
		frame._clamped = clamped
	end
	function frame:IsClampedToScreen()
		return frame._clamped == true
	end
	function frame:SetClampRectInsets(left, right, top, bottom)
		frame._clampInsets = { left, right, top, bottom }
	end
	function frame:GetClampRectInsets()
		local insets = frame._clampInsets or { 0, 0, 0, 0 }
		return insets[1], insets[2], insets[3], insets[4]
	end
	function frame:SetDontSavePosition() end
	function frame:StartMoving() end
	function frame:StopMovingOrSizing() end
	function frame:GetEffectiveScale()
		return 1
	end
	function frame:EnableMouse(enabled)
		frame._calls.EnableMouse = (frame._calls.EnableMouse or 0) + 1
		frame._mouseEnabled = enabled
	end

	M.frames[#M.frames + 1] = frame

	-- Textures are kept in creation order, so a button's icon is the first one a test finds.
	frame._createdTextures = {}

	function frame:CreateTexture(_, layer, _, subLevel)
		local texture = NewRegion(frame, "Texture")
		texture._layer = layer
		texture._subLevel = subLevel
		frame._createdTextures[#frame._createdTextures + 1] = texture
		return texture
	end
	function frame:CreateMaskTexture()
		return NewRegion(frame, "MaskTexture")
	end
	-- Portraits are textures in the client, and the mock models them as frames so they can carry a
	-- parent and a rect. That is why the frame surface needs these region methods.
	function frame:SetDrawLayer() end
	function frame:AddMaskTexture() end
	function frame:SetTexCoord() end
	-- Font strings are kept in creation order too, so a test can read what a widget put on each one.
	frame._createdFontStrings = {}

	function frame:CreateFontString(_, _, inherits)
		local fontString = NewRegion(frame, "FontString", inherits and TEMPLATE_FACE or nil)
		frame._createdFontStrings[#frame._createdFontStrings + 1] = fontString
		return fontString
	end
	-- Region enumeration mirrors creation order: textures first, then font strings. Mock
	-- template frames create no regions of their own, so a fresh Cooldown reports zero.
	function frame:GetNumRegions()
		return #frame._createdTextures + #frame._createdFontStrings
	end
	function frame:GetRegions()
		local regions = {}
		for _, texture in ipairs(frame._createdTextures) do
			regions[#regions + 1] = texture
		end
		for _, fontString in ipairs(frame._createdFontStrings) do
			regions[#regions + 1] = fontString
		end
		return unpack(regions)
	end
	function frame:CreateAnimationGroup()
		return NewAnimationGroup(frame)
	end

	if frameType == "StatusBar" then
		frame._value = 0
		frame._minValue, frame._maxValue = 0, 1

		function frame:SetStatusBarTexture(texture)
			frame._statusBarTexture = texture
		end
		function frame:SetStatusBarColor(r, g, b, a)
			frame._color = { r, g, b, a }
		end
		function frame:SetReverseFill(reverse)
			frame._reverseFill = reverse and true or false
		end
		function frame:SetMinMaxValues(min, max)
			frame._minValue, frame._maxValue = min, max
		end
		function frame:SetValue(value)
			frame._value = value
		end
		function frame:GetValue()
			return frame._value
		end
	end

	if frameType == "Cooldown" then
		for _, methodName in ipairs({
			"SetDrawEdge", "SetDrawBling", "SetHideCountdownNumbers", "SetSwipeColor",
			"SetReverse", "SetDrawSwipe", "SetCountdownMillisecondsThreshold",
			"SetCooldownFromDurationObject", "Clear", "SetSwipeTexture",
		}) do
			frame[methodName] = function(_, ...)
				frame._calls[methodName] = (frame._calls[methodName] or 0) + 1
				frame._lastArgs[methodName] = { ... }
			end
		end
		frame.GetFont = function()
			return "MockFont", 10, ""
		end
		frame.SetFont = function() end
		-- Kept apart from the counters so tests can assert on which formatter was installed.
		frame.SetCountdownFormatter = function(_, formatter)
			frame._calls.SetCountdownFormatter = (frame._calls.SetCountdownFormatter or 0) + 1
			frame._countdownFormatter = formatter
		end
	end

	return frame
end

local function NewAuraButton(container, groupKey)
	local button = M.NewFrame("Button", nil, container)
	button._isAuraButton = true
	button._group = groupKey

	for _, methodName in ipairs({
		"SetIcon", "SetDurationCooldown", "SetApplicationCount", "SetSpellName",
		"AddDispelTypeTexture", "ClearDispelTypeTextures", "SetDispelTypeText",
		"SetTooltipAnchorPoint", "SetHideTooltipInCombat", "SetCancelAuraButtons",
		"SetDurationText", "AddPandemicRegion", "SetDurationBar", "SetApplicationBar",
	}) do
		-- Setting a name to false in M.missingButtonMethods models an older build that never had
		-- it, which is what the display's feature fallbacks are written against.
		if M.missingButtonMethods[methodName] ~= true then
			button[methodName] = function(_, ...)
				button._calls[methodName] = (button._calls[methodName] or 0) + 1
				button._lastArgs[methodName] = { ... }
			end
		end
	end

	-- The live client walks named fields in the duration-text options. A positional
	-- {curve, property} pair errored per button at AddAuraGroup time on the PTR.
	local countedSetDurationText = button.SetDurationText
	function button:SetDurationText(fontString, options)
		if options and options.textColor then
			assert(options.textColor.curve ~= nil,
				"SetDurationText: textColor.curve must be a named field")
			assert(options.textColor.property ~= nil,
				"SetDurationText: textColor.property must be a named field")
		end
		button._durationTextOptions = options
		countedSetDurationText(self, fontString, options)
	end

	GuardRestricted(button)
	return button
end

local function NewAuraContainer(name, parent, template)
	local container = M.NewFrame("AuraContainer", name, parent, template)
	container._groups = {}
	container._groupOrder = {}
	container._unit = "none"
	container._enabled = true
	container._buttons = {}

	-- Pointing a container at nobody and back is how the wrapper forces a re-read when a token's
	-- occupant changed rather than the token. The unit it ends up on looks the same either way, so
	-- the count is all a test can see it by.
	function container:SetUnit(unit)
		container._unit = unit
		container._calls.SetUnit = (container._calls.SetUnit or 0) + 1
	end
	function container:GetUnit()
		return container._unit
	end
	function container:SetEnabled(enabled)
		container._enabled = enabled
	end
	function container:IsEnabled()
		return container._enabled
	end
	function container:UpdateAllAuras()
		container._calls.UpdateAllAuras = (container._calls.UpdateAllAuras or 0) + 1
	end

	-- Counted so tests can observe the hide/show bounce the display wrapper uses to arm the
	-- engine's dirty processing.
	local baseShow = container.Show
	function container:Show()
		container._calls.Show = (container._calls.Show or 0) + 1
		baseShow(container)
	end

	function container:AddAuraGroup(groupKey, filterString, options)
		assert(container._groups[groupKey] == nil, "aura group already exists: " .. tostring(groupKey))

		-- Hook for tests that care about the state a container is in while its groups are built.
		if M.onAddAuraGroup then
			M.onAddAuraGroup(container, groupKey)
		end
		local group = {
			filterString = filterString,
			options = options,
			-- In force from creation, like the client. The runtime setter overwrites it, so this field
			-- is whatever the engine would be filtering with now.
			candidateFilters = options.candidateFilters,
			maxFrameCount = options.maxFrameCount,
			-- Kept because the live client allocates a group's buttons from the count it was created
			-- with. Raising the count afterwards does not conjure more.
			maxFrameCountAtCreation = options.maxFrameCount,
			layout = options.layout,
			sortMethod = options.sortMethod,
			sortDirection = options.sortDirection,
			buttons = {},
		}
		container._groups[groupKey] = group
		container._groupOrder[#container._groupOrder + 1] = groupKey

		-- Like the client, a batch of buttons is created up-front and each one initialized.
		for _ = 1, M.batchSize do
			local button = NewAuraButton(container, groupKey)
			group.buttons[#group.buttons + 1] = button
			container._buttons[#container._buttons + 1] = button
			if options.initializeFrame then
				clientDriven = true
				local ok, err = pcall(options.initializeFrame, button)
				clientDriven = false

				assert(ok, err)
			end
		end
	end

	function container:HasAuraGroup(groupKey)
		return container._groups[groupKey] ~= nil
	end
	function container:GetAuraGroupFrameCount(groupKey)
		local group = container._groups[groupKey]
		return group and #group.buttons or 0
	end
	function container:GetAuraGroupFrame(groupKey, index)
		local group = container._groups[groupKey]
		return group and group.buttons[index] or nil
	end
	function container:SetAuraGroupMaxFrameCount(groupKey, count)
		local group = assert(container._groups[groupKey], "no group " .. tostring(groupKey))
		group.maxFrameCount = count
		group.maxFrameCountSets = (group.maxFrameCountSets or 0) + 1
	end
	function container:SetAuraProcessingPolicy(policy)
		container._processingPolicy = policy
	end
	function container:SetAuraGroupCandidateFilters(groupKey, filters)
		local group = assert(container._groups[groupKey], "no group " .. tostring(groupKey))
		group.candidateFilters = filters
		group.candidateFilterSets = (group.candidateFilterSets or 0) + 1
	end
	function container:SetAuraGroupLayout(groupKey, layout)
		local group = assert(container._groups[groupKey], "no group " .. tostring(groupKey))
		group.layout = layout
	end
	function container:SetAuraGroupFilterString(groupKey, filterString)
		local group = assert(container._groups[groupKey], "no group " .. tostring(groupKey))
		group.filterString = filterString
	end
	function container:SetAuraGroupSortMethod(groupKey, method, direction)
		local group = assert(container._groups[groupKey], "no group " .. tostring(groupKey))
		group.sortMethod, group.sortDirection = method, direction
	end

	-- A container carries the client's layout aspect from its first aura group.
	function container:HasAnyForbiddenAspects()
		return next(container._groups) ~= nil
	end

	function container:SetFlowLayoutAxis(axis)
		container._flowAxis = axis
	end
	function container:SetFlowLayoutAnchorPoint(point)
		container._flowAnchorPoint = point
	end
	function container:SetFlowLayoutGrowthDirection(h, v)
		container._flowGrowth = { h = h, v = v }
	end
	function container:SetFlowLayoutPadding(left, right, top, bottom)
		container._flowPadding = { Left = left, Right = right, Top = top, Bottom = bottom }
	end
	function container:SetFlowLayoutMaximumLineSize(size)
		container._flowMaxLineSize = size
	end

	return container
end

---Whether the client lets an aura through a declared group's spell-id candidate filters, on the
---unit the container tracks. Models AuraContainerUtil.DoesAuraPassCandidateFilters, where a map on
---a path the identity gate refuses rejects every aura.
---@param container table
---@param groupKey string
---@param aura { spellId: number, isHelpful: boolean? }
---@return boolean
function M.passesSpellIdFilters(container, groupKey, aura)
	local group = assert(container._groups[groupKey], "no group " .. tostring(groupKey))
	local filters = group.candidateFilters

	if filters == nil then
		return true
	end

	local unit = container._unit
	local helpful = aura.isHelpful == true
	local gateOpen

	if helpful and _G.UnitIsPlayerControlledOrGroupMember(unit) then
		gateOpen = true
	else
		local canAssist = _G.UnitCanAssist("player", unit, true, true) and true or false

		if helpful then
			gateOpen = canAssist
		else
			gateOpen = not canAssist
		end
	end

	if not gateOpen then
		return filters.includeSpellIDs == nil
	end

	if filters.excludeSpellIDs and filters.excludeSpellIDs[aura.spellId] then
		return false
	end

	return filters.includeSpellIDs == nil or filters.includeSpellIDs[aura.spellId] == true
end

---Whether a declared group would claim an aura, going by who cast it.
---@param group table
---@param aura { Helpful: boolean?, Mine: boolean?, CrowdControl: boolean? }
---@return boolean
local function Claims(group, aura)
	local answers = {
		HELPFUL = aura.Helpful == true,
		HARMFUL = aura.Helpful ~= true,
		PLAYER = aura.Mine == true,
		["!PLAYER"] = aura.Mine ~= true,
		CROWD_CONTROL = aura.CrowdControl == true,
	}

	for token in group.filterString:gmatch("[^|]+") do
		assert(answers[token] ~= nil, "the layout model does not know " .. token)

		if not answers[token] then
			return false
		end
	end

	local filters = group.candidateFilters

	return not (filters and filters.isFromPlayerOrPlayerPet) or aura.Mine == true
end

---Lays a container's groups out over some auras, as AnchorUtil.ApplyFlowLayout does for a row that
---runs across and wraps. Y counts away from the edge the row grows from. The padding modelled is the
---one past the end of a line.
---@param container table
---@param auras { Helpful: boolean?, Mine: boolean?, CrowdControl: boolean? }[]
---@return { Width: number, Height: number, Lines: number, Placed: { Key: string, X: number, Y: number, Size: number }[] }
function M.flowLayout(container, auras)
	local maximum = container._flowMaxLineSize or math.huge
	local endPadding = container._flowPadding and container._flowPadding.Right or 0
	local result = { Width = endPadding, Height = 0, Lines = 0, Placed = {} }
	local keys, places = {}, {}
	local line, y, linePrimary, lineCross = 1, 0, 0, 0

	for index, key in ipairs(container._groupOrder) do
		keys[index] = key
		places[key] = container._groups[key].layout.layoutIndex or index
	end

	table.sort(keys, function(left, right)
		return places[left] < places[right]
	end)

	local function Advance(gap)
		y = y + lineCross + gap
		line, linePrimary, lineCross = line + 1, 0, 0
	end

	for _, key in ipairs(keys) do
		local group = container._groups[key]
		local layout = group.layout
		local count = 0

		for _, aura in ipairs(auras) do
			if count < group.maxFrameCount and Claims(group, aura) then
				count = count + 1
			end
		end

		if count > 0 and #result.Placed > 0 and layout.forceNewLine then
			Advance(layout.groupLineSpacing or layout.lineSpacing or 0)
		end

		for _ = 1, count do
			if linePrimary > 0 and linePrimary + layout.elementWidth > maximum then
				Advance(layout.lineSpacing or 0)
			end

			result.Placed[#result.Placed + 1] = { Key = key, X = linePrimary, Y = y, Size = layout.elementHeight }
			result.Width = math.max(result.Width, linePrimary + layout.elementWidth + endPadding)
			result.Height = math.max(result.Height, y + layout.elementHeight)
			linePrimary = linePrimary + layout.elementWidth + (layout.elementSpacing or 0)
			lineCross = math.max(lineCross, layout.elementHeight)
		end
	end

	result.Lines = #result.Placed > 0 and line or 0
	result.Width, result.Height = math.max(result.Width, 1), math.max(result.Height, 1)

	return result
end

function M.tickAll(times)
	for _ = 1, times or 1 do
		for _, ticker in ipairs(tickers) do
			if not ticker.cancelled then
				ticker.fn()
			end
		end

		-- Snapshot, because a frame may hide itself or put a script on another.
		local shown = {}

		for _, frame in ipairs(updaters) do
			if frame._shown and frame._scripts.OnUpdate then
				shown[#shown + 1] = frame
			end
		end

		for _, frame in ipairs(shown) do
			frame._scripts.OnUpdate(frame, FRAME_ELAPSED)
		end
	end
end

function M.runTimers()
	-- Snapshot, because callbacks may schedule new timers.
	local due = {}
	for _, timer in ipairs(timers) do
		if not timer.cancelled and not timer.fired then
			due[#due + 1] = timer
		end
	end
	for _, timer in ipairs(due) do
		timer.fired = true
		timer.fn()
	end
end

function M.pendingTimerCount()
	local count = 0
	for _, timer in ipairs(timers) do
		if not timer.cancelled and not timer.fired then
			count = count + 1
		end
	end
	return count
end

function M.reset()
	M.restricted = false
	M.fontFace = nil
	M.missingButtonMethods = {}
	M.loadingScreen = false
	tickers = {}
	timers = {}
	M.frames = {}

	-- Not wiped, because a suite file's sweep worker registers its OnUpdate once, so forgetting it
	-- would leave the file with nothing to pump. Stopping it instead leaves earlier files' workers
	-- parked and lets the next sweep show its own worker again.
	for _, frame in ipairs(updaters) do
		frame:Hide()
	end
end

function M.setup()
	-- Earlier files' parked workers each pin a whole addon load, which the 32-bit runner
	-- cannot hold across the suite.
	updaters = {}

	local previousCreateFrame = _G.CreateFrame

	_G.CreateFrame = function(frameType, name, parent, template)
		if frameType == "AuraContainer" then
			return NewAuraContainer(name, parent, template)
		end
		local frame = M.NewFrame(frameType, name, parent, template)
		-- Anything created beneath an aura button inherits the restriction model.
		if parent and IsUnderAuraButton(parent) then
			frame._underAuraButton = true
			GuardRestricted(frame)
		end
		return frame
	end
	M._previousCreateFrame = previousCreateFrame

	_G.C_Timer = _G.C_Timer or {}
	_G.C_Timer.After = _G.C_Timer.After or function(_, fn) fn() end
	_G.C_Timer.NewTicker = function(interval, fn)
		local ticker = { interval = interval, fn = fn, cancelled = false }
		function ticker:Cancel()
			ticker.cancelled = true
		end
		tickers[#tickers + 1] = ticker
		return ticker
	end
	_G.C_Timer.NewTimer = function(delay, fn)
		local timer = { delay = delay, fn = fn, cancelled = false, fired = false }
		function timer:Cancel()
			timer.cancelled = true
		end
		timers[#timers + 1] = timer
		return timer
	end

	_G.CustomAuraContainerAuraProcessingPolicy = _G.CustomAuraContainerAuraProcessingPolicy or {
		None = 0,
		ProcessAura = 1,
	}

	_G.AuraContainerSortMethod = _G.AuraContainerSortMethod or {
		Default = 0, BigDefensive = 1, UnitFrameDebuff = 2, ImportantOnly = 3,
		Expiration = 4, ExpirationOnly = 5, Name = 6, NameOnly = 7, AuraInstanceIDOnly = 8,
	}
	_G.AuraContainerSortDirection = _G.AuraContainerSortDirection or { Normal = 0, Reverse = 1 }
	_G.Enum = _G.Enum or {}
	_G.Enum.CustomAuraButtonDispelTypeTextureStyle = _G.Enum.CustomAuraButtonDispelTypeTextureStyle
		or { Border = 0, BorderWithIcon = 1, Icon = 2, PreserveAsset = 3, CustomAsset = 4 }
	_G.Enum.CustomAuraButtonDispelTypeStealableFilter = _G.Enum.CustomAuraButtonDispelTypeStealableFilter
		or { Stealable = 0, NotStealable = 1 }
	_G.Enum.LuaCurveType = _G.Enum.LuaCurveType or { Linear = 0, Step = 1 }
	_G.Enum.DurationTextBindingProperty = _G.Enum.DurationTextBindingProperty
		or { RemainingDuration = 0, RemainingPercent = 1 }
	-- The display wrapper probes these pandemic APIs before registering regions.
	_G.C_UnitAuras = _G.C_UnitAuras or {}
	_G.C_UnitAuras.GetRefreshExtendedDuration = _G.C_UnitAuras.GetRefreshExtendedDuration
		or function() return 0 end
	_G.C_UnitAuras.GetAuraBaseDuration = _G.C_UnitAuras.GetAuraBaseDuration
		or function() return 0 end
	-- The duration-text colour curves are probed the same way before binding the countdown string.
	_G.C_AuraContainerUtil = _G.C_AuraContainerUtil or {}
	_G.C_AuraContainerUtil.ProcessCustomAuraButtonDurationTextOptions =
		_G.C_AuraContainerUtil.ProcessCustomAuraButtonDurationTextOptions
		or function(options) return options end
	_G.Enum.NumericRuleFormatRounding = _G.Enum.NumericRuleFormatRounding or { Down = 0, Up = 1 }
	_G.C_StringUtil = _G.C_StringUtil or {}
	_G.C_StringUtil.CreateNumericRuleFormatter = _G.C_StringUtil.CreateNumericRuleFormatter
		or function()
			local fmt = { breakpoints = {} }
			function fmt:AddBreakpoint(breakpoint)
				fmt.breakpoints[#fmt.breakpoints + 1] = breakpoint
			end
			return fmt
		end
	_G.C_CurveUtil = _G.C_CurveUtil or {}
	_G.C_CurveUtil.CreateColorCurve = _G.C_CurveUtil.CreateColorCurve or function()
		local curve = { points = {} }
		function curve:SetType(curveType)
			curve.curveType = curveType
		end
		function curve:AddPoint(x, color)
			curve.points[#curve.points + 1] = { x = x, color = color }
		end
		return curve
	end
	-- The engine reads a colour map's values through GetRGBA, so a plain table has to fail here too.
	local colorMethods = {
		GetRGBA = function(self)
			return self.r, self.g, self.b, self.a
		end,
	}
	_G.CreateColor = _G.CreateColor or function(r, g, b, a)
		return setmetatable({ r = r, g = g, b = b, a = a }, { __index = colorMethods })
	end
	_G.AnchorUtil = _G.AnchorUtil or {
		FlowLayoutAxis = { Horizontal = 0, Vertical = 1 },
		FlowDirection = { Left = 0, Right = 1, Up = 2, Down = 3 },
	}
	_G.UIParent = _G.UIParent or M.NewFrame("Frame", "UIParent")
	_G.GetTime = _G.GetTime or function() return 0 end
	_G.InCombatLockdown = _G.InCombatLockdown or function() return false end
	_G.issecretvalue = _G.issecretvalue or function() return false end
end

-- Notifications raised by the loaded modules (e.g. SetMaxIcons on an unknown group key), so
-- tests can assert that a misuse is reported rather than swallowed.
M.notifications = {}

-- Loads the real AuraContainerDisplay and the Core modules it depends on against a mock addon
-- table, and returns both. mockDb is live-editable, and the siblings sit on addon.Core.Pool,
-- .GrowAnchors, .AuraFilters, and .KickSlot.
function M.loadDisplay()
	local mockDb = { DisableSwipe = false, DisableNumbers = false, MillisecondsThreshold = 3, GlowType = "Proc Glow" }
	local addon = {
		Utils = {
			FontUtil = {
				UpdateCooldownFontSize = function() end,
				UpdateStackFontSize = function() end,
				UpdateFontSize = function() end,
				-- Stands in for the global font option. nil means nothing is picked, so the string
				-- keeps the face it already wears.
				CurrentFace = function()
					return M.fontFace
				end,
				-- Stands in for the client's own font object, which a bare string has to be handed.
				GameFace = function()
					return "Fonts\\FRIZQT__.TTF"
				end,
				BaseFace = function(_, fontString, face)
					return face or (fontString and fontString:GetFont())
				end,
				-- The real one attaches picked text to shared font objects. The mock keeps the
				-- observable outcome through SetFont, where pick beats fallback beats the string's
				-- own face.
				Apply = function(_, fontString, size, flags, fallbackFace)
					if not fontString then
						return
					end

					local face, baseSize, baseFlags = fontString:GetFont()

					face = M.fontFace or fallbackFace or face

					if face then
						fontString:SetFont(face, size or baseSize, flags or baseFlags)
					end
				end,
			},
			WoWEx = {
				IsAuraStylingRestricted = function()
					return M.restricted
				end,
				HasPandemicRegions = function()
					return true
				end,
				IsClassic = function()
					return false
				end,
			},
		},
		Core = {},
		-- The background sweep asks this so it spends nothing while a loading screen is up.
		IsLoadingScreenUp = function()
			return M.loadingScreen == true
		end,
		Framework = {
			GetSavedVars = function()
				return mockDb
			end,
			Notify = function(_, message, ...)
				M.notifications[#M.notifications + 1] = string.format(message, ...)
			end,
			NotifyWithPrefix = function(_, message, ...)
				M.notifications[#M.notifications + 1] = string.format(message, ...)
			end,
		},
	}

	for _, path in ipairs({
		-- Must precede AuraContainerDisplay: every button's icon is cropped through it.
		"src/Utils/IconUtil.lua",
		-- Must precede AuraContainerDisplay: it makes its style stamps at load.
		"src/Utils/ChangeStamp.lua",
		"src/Core/Pooling/Sweep.lua",
		"src/Core/Pooling/Pool.lua",
		"src/Core/Display/GrowAnchors.lua",
		-- Must precede AuraContainerDisplay: the glow catalog is read at its load.
		"src/Core/Display/Media/GlowStyles.lua",
		-- Must precede AuraContainerDisplay: the dispel ring comes from the border catalog at
		-- its load.
		"src/Core/Display/Media/BorderTextures.lua",
		"src/Core/Display/Outline.lua",
		-- Must precede AuraFilters: its spell-ID maps are built from these lists at load.
		"src/Core/Auras/AuraCategoryIds.lua",
		-- Must precede AuraFilters: it widens its spell-ID maps to every rank at load.
		"src/Core/Auras/SpellRanks.lua",
		"src/Core/Auras/AuraFilters.lua",
		"src/Core/Kicks/KickSlot.lua",
		-- Must precede AuraContainerDisplay: bar buttons resolve their fill through the catalog.
		"src/Core/Display/Media/BarTextures.lua",
		-- Must precede AuraContainerDisplay: it captures the countdown factory at file scope.
		"src/Core/Auras/AuraCountdownText.lua",
		"src/Core/Auras/AuraMasque.lua",
		"src/Core/Auras/AuraButtonPaint.lua",
		"src/Core/Auras/AuraContainerDisplay.lua",
	}) do
		assert(loadfile(path))("MiniAuras", addon)
	end

	return addon.Core.AuraContainerDisplay, addon, mockDb
end

return M

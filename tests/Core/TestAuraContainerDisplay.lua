-- Tests for the 12.1 AuraContainer display wrapper (Core/AuraContainerDisplay.lua) and the Core
-- modules it leans on, driven through the aura_container_mock environment. The focus is the real
-- bug classes from the 12.1 bring-up: style-signature skipping, the restriction model where
-- button children are forbidden while auras are secret, the deferred restyle that has to settle
-- once the restriction lifts, pool reuse, the kick chain anchoring, and the kick expiry timer.

local fw = require("Framework")
local wow = require("WowApi")
wow.setup()
local acm = require("AuraContainerMock")
acm.setup()

local display, addon, mockDb = acm.loadDisplay()
local objectPool = addon.Core.Pool
local kickSlot = addon.Core.KickSlot
local auraFilters = addon.Core.AuraFilters
local glowStyles = addon.Core.GlowStyles

local BATCH = acm.batchSize

-- The default glow is static, so anything asserting animation has to opt into a moving style.
local OTHER_GLOW = "Static Pixel Border"

local function newInstance(groups)
	return display:New(_G.UIParent, "target", groups or {
		{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
	}, 30, 2, "Test")
end

local function totalSetSizeCalls(instance)
	local total = 0
	for _, button in ipairs(instance.Buttons) do
		total = total + (button._calls.SetSize or 0)
	end
	return total
end

local function firstGlowWidgets(instance)
	for _, widgets in pairs(instance.ButtonWidgets) do
		if widgets.Glow then
			return widgets
		end
	end
end

local function anyGlowFrames(instance)
	for _, widgets in pairs(instance.ButtonWidgets) do
		if widgets.Glow then
			return true
		end
	end
	return false
end

-- The wrapper creates one shared event frame, on the first display ever built. Capture it here,
-- before any acm.reset() empties the frame registry.
newInstance()
local displayEvents = assert(acm.lastFrameForEvent("PLAYER_REGEN_ENABLED"),
	"the display wrapper must listen for the end of combat")

fw.describe("AuraContainerDisplay - creation", function()
	fw.before_each(acm.reset)

	fw.it("creates one batch of styled buttons per group", function()
		local instance = newInstance({
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
			{ Key = "b", FilterString = "HELPFUL|IMPORTANT", MaxIcons = 3 },
		})
		assert(#instance.Buttons == 2 * BATCH, "expected " .. 2 * BATCH .. " buttons, got " .. #instance.Buttons)
		assert(instance.Frame:HasAuraGroup("a") and instance.Frame:HasAuraGroup("b"), "groups registered")
		-- Every button was styled once at initializeFrame time.
		assert(totalSetSizeCalls(instance) == 2 * BATCH, "each button styled once at creation")
	end)

	fw.it("group layout carries both PTR spacing spellings and element sizes", function()
		local instance = newInstance()
		local group = instance.Frame._groups.cc
		assert(group.layout.elementSpacing == 2 and group.layout.lineSpacing == 2, "old spellings")
		assert(group.layout.elementSpacingX == 2 and group.layout.elementSpacingY == 2, "new spellings")
		assert(group.layout.elementWidth == 30 and group.layout.elementHeight == 30, "element sizes")
	end)

	-- One group may lead a row at a size the rest of it is not drawn at, which only works if each
	-- group is declared with a layout table of its own.
	fw.it("draws a scaled group larger, and leaves the rest of the row alone", function()
		local instance = newInstance({
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25, LayoutIndex = 1 },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3, LayoutIndex = 2 },
		})

		local big = instance.Frame._groups.big
		local plain = instance.Frame._groups.plain

		assert(big.layout.elementWidth == 37.5 and big.layout.elementHeight == 37.5,
			"the engine spaces the scaled group at its own size, got " .. tostring(big.layout.elementHeight))
		assert(plain.layout.elementWidth == 30 and plain.layout.elementHeight == 30,
			"and the rest of the row at the display's, got " .. tostring(plain.layout.elementHeight))
		assert(big.layout.layoutIndex == 1 and plain.layout.layoutIndex == 2, "each carries where it sits")
		assert(big.buttons[1]:GetHeight() == 37.5, "the scaled group's buttons are drawn at it")
		assert(plain.buttons[1]:GetHeight() == 30, "the plain group's are not")

		instance:ApplyConfig(40, 2, { Glow = false })

		assert(instance.Frame._groups.big.layout.elementHeight == 50, "a resize keeps the share")
		assert(instance.Frame._groups.plain.layout.elementHeight == 40, "for both of them")
	end)

	-- The cap is a width, and a scaled group's icons are wider than the count they are measured as.
	fw.it("widens the wrap cap for a single scaled group, so a line still holds what it was asked for", function()
		local plainOnly = display:New(_G.UIParent, "target", {
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { PerLine = 3 })

		local plainCap = plainOnly.Frame._flowMaxLineSize

		assert(plainCap == 3 * 30 + 3 * 2, "three icons, their gaps, and one gap of slack, got " .. tostring(plainCap))
		assert(4 * 30 + 3 * 2 > plainCap, "the slack still leaves a fourth icon out")

		local scaled = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25 },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { PerLine = 3 })

		local cap = scaled.Frame._flowMaxLineSize

		assert(cap == plainCap + 2 * 7.5, "the cap carries both scaled icons' extra width, got " .. tostring(cap))
		assert(37.5 + 30 + 30 + 2 * 2 < cap, "so a line holding one scaled icon still takes three")
		assert(37.5 + 37.5 + 30 + 2 * 2 < cap, "and the group's full budget of them still takes three")
		assert(4 * 30 + 3 * 2 > cap, "and four plain ones still do not fit")
	end)

	-- Switching a category off and back on moves the group's budget, and the cap counts it.
	fw.it("works the wrap cap out again when a scaled group's budget moves", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25 },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { PerLine = 3 })

		local full = instance.Frame._flowMaxLineSize

		instance:SetMaxIcons("big", 0)

		assert(instance.Frame._flowMaxLineSize == full - 2 * 7.5, "switching the group off drops its premium")

		instance:SetMaxIcons("big", 2)

		assert(instance.Frame._flowMaxLineSize == full, "switching it back on puts it back")
	end)

	fw.it("gives one group its own spacing, and makes room for it on a line short of another icon", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "wide", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 3 },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { PerLine = 3 })
		local groups = instance.Frame._groups
		local cap = instance.Frame._flowMaxLineSize

		instance:SetGroupSpacing({ "wide" }, 7)

		fw.eq(groups.wide.layout.elementSpacing, 7)
		fw.eq(groups.wide.layout.lineSpacing, 7)
		fw.eq(groups.plain.layout.elementSpacing, 2, "the other keeps the display's")
		fw.eq(instance.Frame._flowMaxLineSize, cap + 3 * 5)

		-- Three gaps of 20 would let a fourth 30px icon on at 126.
		instance:SetGroupSpacing({ "wide" }, 22)
		fw.eq(instance.Frame._flowMaxLineSize, 125, "a line without the gaps keeps its count")
		instance:SetGroupSpacing({ "wide" }, 7)

		instance:SetMaxIcons("wide", 0)
		fw.eq(instance.Frame._flowMaxLineSize, cap, "a group that draws nothing takes no room")

		instance:SetMaxIcons("wide", 3)
		instance:SetGroupSpacing({ "wide" }, nil)
		fw.eq(groups.wide.layout.elementSpacing, 2, "nil goes back")
		fw.eq(instance.Frame._flowMaxLineSize, cap)
	end)

	fw.it("keeps a slightly larger icon's count too when it makes room for a wider gap", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "lit", FilterString = "HELPFUL", MaxIcons = 6, Spacing = 6 },
			{ Key = "plain", FilterString = "HELPFUL", MaxIcons = 6, SizeScale = 14 / 12 },
		}, 12, 3, "Test", { PerLine = 6 })

		assert(instance.Frame._flowMaxLineSize < 7 * 14 + 6 * 3, "a seventh 14px icon stays off the line")
	end)

	fw.it("makes room once for a larger group split in two", function()
		local function Cap(sharesLine)
			return display:New(_G.UIParent, "target", {
				{ Key = "lit", FilterString = "HELPFUL", MaxIcons = 3, SizeScale = 1.5, SharesLine = sharesLine },
				{ Key = "plain", FilterString = "HELPFUL", MaxIcons = 3, SizeScale = 1.5 },
			}, 30, 2, "Test", { PerLine = 3 }).Frame._flowMaxLineSize
		end

		fw.eq(Cap(true), 3 * 32 + 3 * 15)
		fw.eq(Cap(nil), 3 * 32 + 6 * 15, "two groups of their own each count")
	end)

	fw.it("builds a glow frame per button", function()
		local instance = newInstance()
		assert(anyGlowFrames(instance), "glow overlays exist from creation")
	end)
end)

fw.describe("AuraContainerDisplay - the call before the groups", function()
	fw.before_each(acm.reset)

	fw.it("hands over the container once, while it has no groups", function()
		local calls, given, groups = 0, nil, nil

		local instance = display:New(_G.UIParent, "target", {
			{ Key = "icons", FilterString = "HARMFUL", MaxIcons = 2 },
			{ Key = "more", FilterString = "HELPFUL", MaxIcons = 2 },
		}, 30, 2, "Test", {
			BeforeGroups = function(container)
				calls = calls + 1
				given = container
				groups = next(container._groups)
			end,
		})

		fw.eq(calls, 1)
		assert(given == instance.Frame, "the display's own container")
		fw.eq(groups, nil, "nothing is declared on it yet")
		assert(instance.Frame._groups.icons and instance.Frame._groups.more, "both come after")
	end)
end)

fw.describe("AuraContainerDisplay - spacer groups", function()
	fw.before_each(acm.reset)

	local function newSpaced()
		return display:New(_G.UIParent, "target", {
			-- Declared first to prove the spacer goes last wherever it is declared.
			{ Key = "gap", FilterString = "HARMFUL", MaxIcons = 1, Spacer = 6 },
			{ Key = "icons", FilterString = "HARMFUL", MaxIcons = 8 },
		}, 30, 2, "Test", { PerLine = 3 })
	end

	---@param count number
	---@return table[]
	local function debuffs(count)
		local auras = {}

		for index = 1, count do
			auras[index] = {}
		end

		return auras
	end

	fw.it("lengthens the container only while an aura matches", function()
		local instance = newSpaced()

		fw.eq(acm.flowLayout(instance.Frame, debuffs(0)).Height, 1, "an empty row takes no room")
		fw.eq(acm.flowLayout(instance.Frame, debuffs(1)).Height, 30 + 6, "one line and the spacer")
		fw.eq(acm.flowLayout(instance.Frame, debuffs(4)).Height, 30 + 2 + 30 + 6, "two lines and the spacer")

		instance:ApplyConfig(40, 2, { Glow = false })

		fw.eq(acm.flowLayout(instance.Frame, debuffs(1)).Height, 40 + 6, "a resize leaves the spacer alone")
	end)

	fw.it("stays unseen and out of the mouse's way through every restyle", function()
		local instance = newSpaced()
		local buttons = instance.Frame._groups.gap.buttons

		instance:ApplyConfig(40, 4, { Glow = true, ShowTooltips = false, Border = true })
		instance:ApplyConfig(40, 4, { Glow = true, ShowTooltips = true, Border = true })

		assert(instance.Frame._groups.icons.buttons[1]._mouseEnabled, "the icons do take the mouse")
		assert(#buttons > 0, "the spacer has buttons")

		for _, button in ipairs(buttons) do
			fw.eq(button._alpha, 0)
			fw.eq(button._mouseEnabled, false)
			fw.eq(button:GetWidth(), 1)
			fw.eq(button:GetHeight(), 1)
			fw.eq(button:GetNumRegions(), 0, "nothing is drawn on it")
			fw.eq(instance.ButtonWidgets[button], nil, "and nothing is there to restyle")
		end
	end)
end)

fw.describe("AuraContainerDisplay - rows whose widths add up", function()
	fw.before_each(acm.reset)

	local function newCells(options)
		return display:New(_G.UIParent, "party1", {
			{ Key = "icons", FilterString = "HARMFUL", MaxIcons = 5 },
		}, 30, 4, "Test", options)
	end

	fw.it("gives every aura an equal cell past the overlap, and an empty row nothing", function()
		local overlap = display:GetCellOverlap()
		local full = newCells({ CellShare = 1 })
		local half = newCells({ CellShare = 0.5, Blank = true })

		for count = 0, 3 do
			local auras = {}

			for index = 1, count do
				auras[index] = {}
			end

			fw.eq(acm.flowLayout(full.Frame, auras).Width - overlap, count * 34)
			fw.eq(acm.flowLayout(half.Frame, auras).Width - overlap, count * 17)
		end
	end)

	fw.it("draws nothing on a blank display and keeps it out of the mouse's way", function()
		local buttons = newCells({ CellShare = 0.5, Blank = true }).Frame._groups.icons.buttons

		assert(#buttons > 0, "the display has buttons")

		for _, button in ipairs(buttons) do
			fw.eq(button._alpha, 0)
			fw.eq(button._mouseEnabled, false)
			fw.eq(button:GetNumRegions(), 0)
		end
	end)

	fw.it("holds a blank display's new size back for as long as a drawn one's", function()
		local full = newCells({ CellShare = 1 })
		local half = newCells({ CellShare = 0.5, Blank = true })

		acm.restricted = true
		full:ApplyConfig(40, 4)
		half:ApplyConfig(40, 4)

		fw.eq(full.Frame._groups.icons.layout.elementWidth, 34)
		fw.eq(half.Frame._groups.icons.layout.elementWidth, 17)

		acm.restricted = false
		acm.tickAll(1)

		fw.eq(full.Frame._groups.icons.layout.elementWidth, 44)
		fw.eq(half.Frame._groups.icons.layout.elementWidth, 22)
	end)
end)

fw.describe("AuraContainerDisplay - a pixel limit on a line", function()
	fw.before_each(acm.reset)

	fw.it("takes the narrower of the count and the limit", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "icons", FilterString = "HARMFUL", MaxIcons = 8 },
		}, 30, 2, "Test", { PerLine = 3 })

		fw.eq(instance.Frame._flowMaxLineSize, 96)

		instance:SetLineWidth(70)
		fw.eq(instance.Frame._flowMaxLineSize, 70)

		instance:ApplyConfig(20, 2, { Glow = false })
		fw.eq(instance.Frame._flowMaxLineSize, 66, "three smaller icons now end sooner")

		instance:SetPerLine(nil)
		fw.eq(instance.Frame._flowMaxLineSize, 70, "with no count the limit stands alone")

		instance:SetLineWidth(nil)
		fw.eq(instance.Frame._flowMaxLineSize, math.huge, "and with neither the row never wraps")
	end)
end)

fw.describe("AuraContainerDisplay - SetStyle signature", function()
	fw.before_each(function()
		acm.reset()
		mockDb.DisableSwipe = false
		mockDb.DisableNumbers = false
		mockDb.MillisecondsThreshold = 3
	end)

	fw.it("skips restyling when the style is unchanged", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false, FontScale = 1 })
		local afterFirst = totalSetSizeCalls(instance)
		instance:SetStyle({ Glow = false, FontScale = 1 })
		assert(totalSetSizeCalls(instance) == afterFirst, "identical style must not restyle")
	end)

	fw.it("restyles when a style field changes", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local afterFirst = totalSetSizeCalls(instance)
		instance:SetStyle({ Glow = true })
		assert(totalSetSizeCalls(instance) > afterFirst, "changed style must restyle")
	end)

	fw.it("detects changes when the caller reuses one mutated style table", function()
		-- Callers pass a module-level scratch table, so the display must copy the fields out
		-- rather than hold the reference (holding it would make every comparison a self-compare
		-- and no style change would ever be seen again).
		local instance = newInstance()
		local scratch = { Glow = false, FontScale = 1 }

		instance:SetStyle(scratch)
		local afterFirst = totalSetSizeCalls(instance)

		instance:SetStyle(scratch)
		assert(totalSetSizeCalls(instance) == afterFirst, "unchanged scratch must not restyle")

		scratch.Glow = true
		instance:SetStyle(scratch)
		assert(totalSetSizeCalls(instance) > afterFirst, "mutated scratch must restyle")

		-- Mutating the caller's table afterwards must not corrupt what the display stored.
		local afterThird = totalSetSizeCalls(instance)
		scratch.Glow = false
		scratch.FontScale = 99
		assert(instance.Style.Glow == true and instance.Style.FontScale == 1,
			"the display must keep its own copy of the style")
		assert(totalSetSizeCalls(instance) == afterThird, "mutating the caller's table alone must not restyle")
	end)

	fw.it("restyles when a db-derived value changes (DisableSwipe)", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local afterFirst = totalSetSizeCalls(instance)
		mockDb.DisableSwipe = true
		instance:SetStyle({ Glow = false })
		assert(totalSetSizeCalls(instance) > afterFirst, "db change must restyle despite identical style table")
	end)

	fw.it("restyles when a db-derived value changes (DisableNumbers)", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local afterFirst = totalSetSizeCalls(instance)
		mockDb.DisableNumbers = true
		instance:SetStyle({ Glow = false })
		assert(totalSetSizeCalls(instance) > afterFirst, "db change must restyle despite identical style table")
	end)

	fw.it("restyles when the global font face changes", function()
		-- The face lives outside the style table every caller builds, so without it folded into
		-- the comparison a font change left the text in the old face until something else moved.
		-- The healer warning is a label-only display that nothing else touches: it never moved.
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local afterFirst = totalSetSizeCalls(instance)

		acm.fontFace = "Interface/AddOns/SomeMediaPack/expressway.ttf"
		instance:SetStyle({ Glow = false })
		assert(totalSetSizeCalls(instance) > afterFirst, "a font change must restyle an untouched style")

		local afterFont = totalSetSizeCalls(instance)
		instance:SetStyle({ Glow = false })
		assert(totalSetSizeCalls(instance) == afterFont, "and only the once")
	end)

	fw.it("sweeps a font change onto a display whose owner never re-applies a style", function()
		-- The healer warning text is styled when the roster moves and at no other time, so a font
		-- change reached it only by luck. The sweep is what makes it land on every display.
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local afterFirst = totalSetSizeCalls(instance)

		acm.fontFace = "Interface/AddOns/SomeMediaPack/expressway.ttf"
		display:RefreshFontFace()
		assert(totalSetSizeCalls(instance) > afterFirst, "the sweep must restyle it")

		local afterSweep = totalSetSizeCalls(instance)
		display:RefreshFontFace()
		assert(totalSetSizeCalls(instance) == afterSweep, "and leave it alone once it is current")

		-- The style it now holds has to agree, or the next SetStyle would restyle all over again.
		instance:SetStyle({ Glow = false })
		assert(totalSetSizeCalls(instance) == afterSweep, "the swept face must be the stored one")
	end)

	fw.it("defers a swept font change while aura styling is restricted", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local styled = totalSetSizeCalls(instance)

		acm.restricted = true
		acm.fontFace = "Interface/AddOns/SomeMediaPack/other.ttf"
		display:RefreshFontFace()
		assert(totalSetSizeCalls(instance) == styled, "no button may be touched while restricted")

		acm.restricted = false
		acm.tickAll(1)
		assert(totalSetSizeCalls(instance) > styled, "the retry ticker settles it once it lifts")
	end)

	fw.it("SetIconSize restyles even with an unchanged style", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local afterFirst = totalSetSizeCalls(instance)
		instance:SetIconSize(40)
		assert(totalSetSizeCalls(instance) > afterFirst, "size change must restyle")
		instance:SetIconSize(40)
		local afterSecond = totalSetSizeCalls(instance)
		instance:SetIconSize(40)
		assert(totalSetSizeCalls(instance) == afterSecond, "unchanged size must not restyle")
	end)
end)

fw.describe("AuraContainerDisplay - restriction model", function()
	fw.before_each(function()
		acm.reset()
	end)

	fw.it("skips restyling while restricted, then retries on identical SetStyle", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local styled = totalSetSizeCalls(instance)

		acm.restricted = true
		instance:SetStyle({ Glow = true })
		assert(totalSetSizeCalls(instance) == styled, "restricted restyle must be skipped")

		acm.restricted = false
		instance:SetStyle({ Glow = true })
		assert(totalSetSizeCalls(instance) > styled, "pending restyle must run after restriction lifts")
	end)

	fw.it("a size change while restricted keeps the layout and the buttons in step", function()
		-- The engine only positions aura buttons. CustomAuraContainerFlowLayoutMixin's
		-- ApplyElementLayout discards the width/height it is handed, and spaces the row by
		-- group.elementWidth instead. The button's real size comes from the restyle, which is
		-- skipped while restricted. Publishing the layout early therefore spaces the row for a
		-- size the buttons have not taken, with gaps when sizing up and overlap when sizing down.
		local instance = newInstance()
		local startSize = instance.Frame._groups.cc.layout.elementWidth

		acm.restricted = true
		instance:SetIconSize(startSize + 20)
		assert(instance.Frame._groups.cc.layout.elementWidth == startSize,
			"layout must not move ahead of the buttons while restricted")

		acm.restricted = false
		instance:RestyleButtons()
		assert(instance.Frame._groups.cc.layout.elementWidth == startSize + 20,
			"layout catches up once the restyle can run")
	end)

	fw.it("a spacing change while restricted does not publish a pending size either", function()
		-- BuildGroupLayout reads Size, so applying the layout for a spacing-only change would
		-- smuggle out a size the buttons have not taken yet.
		local instance = newInstance()
		local startSize = instance.Frame._groups.cc.layout.elementWidth

		acm.restricted = true
		instance:SetIconSize(startSize + 20)
		instance:SetSpacing(9)
		assert(instance.Frame._groups.cc.layout.elementWidth == startSize,
			"a spacing change must not publish the pending icon size")

		acm.restricted = false
		instance:RestyleButtons()
		assert(instance.Frame._groups.cc.layout.elementSpacing == 9, "spacing applied")
		assert(instance.Frame._groups.cc.layout.elementWidth == startSize + 20, "size applied")
	end)

	-- A deferred group's buttons are built through initializeFrame, which the restyle gate never
	-- reaches, so the size and the cap have to be right before that group is declared.
	fw.it("a button the engine builds while restricted already matches the corrected line cap", function()
		local perLine, spacing = 3, 2
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, spacing, "Test", { PerLine = perLine, DeferGroups = true })

		-- A display left restricted keeps its pending flag for the rest of the run, and the
		-- restyle ticker then never empties across a reset. Undo both however this ends.
		local ok, err = pcall(function()
			local startCap = instance.Frame._flowMaxLineSize
			assert(startCap == perLine * 30 + perLine * spacing,
				"the cap must equal perLine*size + perLine*spacing with no scaled groups, got " .. tostring(startCap))

			acm.restricted = true
			instance:ApplyConfig(50, spacing, {})
			assert(instance.RestylePending, "precondition: still pending, so a later full restyle still runs")
			assert(instance.Frame._flowMaxLineSize == perLine * 50 + perLine * spacing,
				"the cap must already match the corrected size before the group is even declared, got "
				.. tostring(instance.Frame._flowMaxLineSize))

			assert(instance:AddNextGroup(), "the engine declared the group and built its buttons")

			local group = instance.Frame._groups.plain
			-- Read off the field rather than asked: GetHeight is itself refused on a button while
			-- restricted, same as any other call on one.
			assert(group.buttons[1]._height == 50,
				"a button the engine builds after the size commits must carry the corrected size, got "
				.. tostring(group.buttons[1]._height))

			acm.restricted = false
			instance:RestyleButtons()

			assert(group.buttons[1]:GetHeight() == 50, "the eventual restyle leaves the size unchanged")
			assert(instance.Frame._flowMaxLineSize == perLine * 50 + perLine * spacing,
				"and the cap unchanged with it, got " .. tostring(instance.Frame._flowMaxLineSize))
		end)

		acm.restricted = false
		instance:RestyleButtons()

		assert(ok, err)
	end)

	-- A deferred display with no buttons yet has nothing to keep in step, so the size may as well
	-- commit straight away. Every button the engine builds afterwards then reads the right size off
	-- StyleButton instead of whatever the display was declared with.
	fw.it("a restricted display with no buttons yet commits a size change immediately", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { DeferGroups = true })

		local ok, err = pcall(function()
			acm.restricted = true
			instance:ApplyConfig(50, 2, {})

			assert(instance.Size == 50, "size commits with no buttons to keep in step")
			assert(instance.RestylePending, "still pending, so the full restyle runs once the restriction lifts")
		end)

		acm.restricted = false
		instance:RestyleButtons()

		assert(ok, err)
	end)

	fw.it("parking a display leaves its glows alone, so reuse under restriction still glows", function()
		-- Glow frames are children of AuraButtons, so re-showing one needs a restyle, and a
		-- restyle is blocked for as long as auras are secret (the whole of an arena). Nothing on
		-- the park path may touch them: a display parked in the world and reused inside an arena
		-- would come back with no glow for the entire match.
		local instance = newInstance()
		instance:SetStyle({ Glow = true })

		local glow = firstGlowWidgets(instance).Glow
		assert(glow:IsShown(), "glow shown while style.Glow")

		instance:SetEnabled(false)
		instance:Hide()
		acm.restricted = true
		instance:Show()
		instance:SetEnabled(true)

		-- Read off the field rather than asked: IsShown is itself refused on a button's child
		-- while restricted, which is the whole reason the park path must leave the glow alone.
		assert(glow._shown, "still glowing after a park and reuse under restriction")
	end)

	fw.it("touching a button child while restricted errors (mock sanity)", function()
		local instance = newInstance()
		acm.restricted = true
		local widgets = select(2, next(instance.ButtonWidgets))
		local ok = pcall(function()
			widgets.Glow:Hide()
		end)
		assert(not ok, "the mock must simulate the forbidden-object error")
	end)
end)

fw.describe("AuraContainerDisplay - dispel-type registrations", function()
	fw.before_each(acm.reset)

	local function countCalls(instance, methodName)
		local total = 0
		for _, button in ipairs(instance.Buttons) do
			total = total + (button._calls[methodName] or 0)
		end
		return total
	end

	fw.it("registers border only, or border + glow texture when the glow is enabled too", function()
		local instance = newInstance()
		local buttons = #instance.Buttons

		instance:SetStyle({ ColorByDispelType = true, Glow = false })
		assert(countCalls(instance, "AddDispelTypeTexture") == buttons, "border registered per button")

		instance:SetStyle({ ColorByDispelType = true, Glow = true })
		-- Re-registration clears and adds border + glow texture: 2 more adds per button.
		assert(countCalls(instance, "AddDispelTypeTexture") == 3 * buttons, "glow tint joins the border")
		assert(countCalls(instance, "ClearDispelTypeTextures") >= buttons, "cleared before re-registering")
	end)

	fw.it("unchanged registration needs are not re-registered on restyle", function()
		local instance = newInstance()
		instance:SetStyle({ ColorByDispelType = true, Glow = true })
		local adds = countCalls(instance, "AddDispelTypeTexture")
		instance:SetIconSize(44) -- restyles every button, but the dispel needs are unchanged
		assert(countCalls(instance, "AddDispelTypeTexture") == adds, "no registration churn")
	end)

	fw.it("a colour-only change still repaints the plain border", function()
		local instance = newInstance()
		instance:SetStyle({ Border = true, GlowColor = { 1, 0, 0 } })

		local widgets = select(2, next(instance.ButtonWidgets))
		local border = widgets.BorderTextures[1]

		instance:SetStyle({ Border = true, GlowColor = { 0, 0, 1 } })
		local color = border._lastArgs.SetVertexColor
		assert(color[1] == 0 and color[2] == 0 and color[3] == 1, "the new tint reached the border")
	end)

	fw.it("disabling dispel colours clears the registrations", function()
		local instance = newInstance()
		instance:SetStyle({ ColorByDispelType = true, Glow = true })
		local clears = countCalls(instance, "ClearDispelTypeTextures")
		instance:SetStyle({ ColorByDispelType = false, Glow = true })
		assert(countCalls(instance, "ClearDispelTypeTextures") > clears, "registrations cleared")
	end)

	fw.it("lets one group ring an aura with no dispel type while another on the row leaves it bare", function()
		-- A group's own answer wins over the display-wide one, so one group can ring a typeless aura
		-- while another on the same row leaves it bare.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "role", FilterString = "HARMFUL", MaxIcons = 3, ColorByDispelType = true, BorderWithoutDispelType = false },
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 3, ColorByDispelType = true },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3, ColorByDispelType = true, BorderWithoutDispelType = false },
		}, 30, 2, "Test", { Style = { Glow = false, BorderWithoutDispelType = true } })

		local function registration(groupKey)
			local button = instance.Frame:GetAuraGroupFrame(groupKey, 1)
			return button._lastArgs.AddDispelTypeTexture[2]
		end

		assert(registration("cc").showWithoutDispelType == true,
			"crowd control rings a typeless aura, since the game gives it no type of its own")
		assert(registration("role").showWithoutDispelType == false,
			"a role or boss debuff with no dispel type takes no ring")
		assert(registration("plain").showWithoutDispelType == false,
			"same for the plain group behind it")
	end)

	fw.it("holds the glow to the same typeless rule as the border", function()
		-- The glow registers after the borders, so a button's last registration is its glow.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "role", FilterString = "HARMFUL", MaxIcons = 3, ColorByDispelType = true, BorderWithoutDispelType = false },
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 3, ColorByDispelType = true },
		}, 30, 2, "Test", { Style = { Glow = true, BorderWithoutDispelType = true } })

		local function glowRegistration(groupKey)
			local button = instance.Frame:GetAuraGroupFrame(groupKey, 1)
			local args = button._lastArgs.AddDispelTypeTexture
			assert(args[1] == instance.ButtonWidgets[button].Glow.Texture,
				"the last registration is the glow rather than an edge of the border")
			return args[2]
		end

		assert(glowRegistration("cc").showWithoutDispelType == true,
			"crowd control lights up a typeless aura the way its border rings one")
		assert(glowRegistration("role").showWithoutDispelType == false,
			"while a group ringing only real types does not")
	end)

	local DISPEL_KEYS = { "Magic", "Curse", "Disease", "Poison", "Bleed", "None", "" }

	---The registration a button's glow texture was last handed, which is its last one since the
	---glow registers after the borders.
	local function lastGlowRegistration(instance)
		local button = instance.Buttons[1]
		local args = button._lastArgs.AddDispelTypeTexture

		assert(args[1] == instance.ButtonWidgets[button].Glow.Texture, "the last registration is the glow")

		return args[2]
	end

	fw.it("registers the glow for stealable buffs only, in the picked colour, when asked to", function()
		local instance = newInstance()
		instance:SetStyle({
			ColorByDispelType = true,
			Glow = true,
			GlowStealableOnly = true,
			StealableColor = { 0.1, 0.2, 0.3 },
		})

		local options = lastGlowRegistration(instance)

		assert(options.stealableFilter == Enum.CustomAuraButtonDispelTypeStealableFilter.Stealable,
			"the engine is told to show it on stealable auras only")
		assert(options.showWhenHelpful == true and options.showWhenHarmful == false,
			"on buffs, so crowd control never glows")
		assert(options.showWithoutDispelType == true, "a buff with no dispel type still glows")

		for _, key in ipairs(DISPEL_KEYS) do
			local color = options.customDispelColorMap[key]

			assert(color, "the map covers the key '" .. key .. "'")

			local r, g, b, a = color:GetRGBA()

			assert(r == 0.1 and g == 0.2 and b == 0.3 and a == 1,
				"and sends it to the picked colour rather than the game's palette")
		end

		local count = 0

		for _ in pairs(options.customDispelColorMap) do
			count = count + 1
		end

		assert(count == #DISPEL_KEYS, "the map carries no key this list does not, so a new one must be listed here")
	end)

	fw.it("keeps the glow on the dispel registration when the stealable switch is off", function()
		local instance = newInstance()
		instance:SetStyle({ ColorByDispelType = true, Glow = true, StealableColor = { 0.1, 0.2, 0.3 } })

		local options = lastGlowRegistration(instance)

		assert(options.stealableFilter == nil and options.customDispelColorMap == nil,
			"nothing about stealing reaches the engine")
		assert(options.showWhenHarmful == true, "and harmful auras glow as before")
	end)

	fw.it("re-registers the stealable glow when only its colour changes", function()
		local instance = newInstance()
		local style = { Glow = true, GlowStealableOnly = true, StealableColor = { 0.1, 0.2, 0.3 } }
		instance:SetStyle(style)
		local adds = countCalls(instance, "AddDispelTypeTexture")

		instance:SetStyle({ Glow = true, GlowStealableOnly = true, StealableColor = { 0.9, 0.8, 0.7 } })

		assert(countCalls(instance, "AddDispelTypeTexture") > adds, "registered again")

		local r = lastGlowRegistration(instance).customDispelColorMap.Magic:GetRGBA()

		assert(r == 0.9, "with the new colour")
	end)

	fw.it("stops narrowing the glow once the switch goes off", function()
		local instance = newInstance()
		instance:SetStyle({ ColorByDispelType = true, Glow = true, GlowStealableOnly = true })
		instance:SetStyle({ ColorByDispelType = true, Glow = true })

		assert(lastGlowRegistration(instance).stealableFilter == nil, "back to the plain registration")
	end)

	fw.it("passes nothing stealable-related to a client without the filter", function()
		local filter = Enum.CustomAuraButtonDispelTypeStealableFilter
		Enum.CustomAuraButtonDispelTypeStealableFilter = nil

		local ok, err = pcall(function()
			local instance = newInstance()
			instance:SetStyle({ ColorByDispelType = true, Glow = true, GlowStealableOnly = true })

			local options = lastGlowRegistration(instance)

			assert(options.stealableFilter == nil and options.customDispelColorMap == nil,
				"the option is not passed blind")
		end)

		Enum.CustomAuraButtonDispelTypeStealableFilter = filter
		assert(ok, err)
	end)

	fw.it("does not narrow a glow the display has switched off", function()
		local instance = newInstance()
		instance:SetStyle({ ColorByDispelType = true, Glow = false, GlowStealableOnly = true })

		local button = instance.Buttons[1]
		local args = button._lastArgs.AddDispelTypeTexture

		assert(args[1] ~= instance.ButtonWidgets[button].Glow.Texture, "the glow texture is not registered")
	end)
end)

fw.describe("AuraContainerDisplay - a glow narrowed to dispel types", function()
	fw.before_each(acm.reset)

	---@param instance AuraContainerDisplay
	---@return table button, table texture, table? options Nil when the glow is not registered.
	local function glow(instance)
		local button = instance.Buttons[1]
		local texture = instance.ButtonWidgets[button].Glow.Texture
		local args = button._lastArgs.AddDispelTypeTexture

		return button, texture, args and args[1] == texture and args[2] or nil
	end

	---@param options table
	---@return string
	local function types(options)
		local keys = {}

		for key in pairs(options.customDispelAssetMap) do
			keys[#keys + 1] = key
		end

		table.sort(keys)

		return table.concat(keys, ",")
	end

	local function narrowed(set, extra)
		local style = { Glow = true, GlowDispelTypes = set, StealableColor = { 0.1, 0.2, 0.3 } }

		for key, value in pairs(extra or {}) do
			style[key] = value
		end

		return style
	end

	fw.it("gives an asset to the wanted types alone, on buffs, in the picked colour", function()
		local instance = newInstance()
		instance:SetStyle(narrowed({ Magic = true, [""] = true }, { ColorByDispelType = true }))

		local _, texture, options = glow(instance)

		assert(options, "the glow is the last registration")
		assert(options.style == Enum.CustomAuraButtonDispelTypeTextureStyle.CustomAsset,
			"the style that clears a type the map does not name")
		assert(options.showWhenHelpful == true and options.showWhenHarmful == false, "buffs only")
		assert(options.stealableFilter == nil, "stealing plays no part")
		fw.eq(types(options), ",Magic")
		assert(options.customDispelAssetMap.Magic.asset:find("SlotGlow"), "wearing the configured art")

		local r, g, b = options.customDispelColorMap.Magic:GetRGBA()

		assert(r == 0.1 and g == 0.2 and b == 0.3, "in the picked colour")
		assert(texture._lastArgs.SetDesaturated[1] == true, "with the art's own gold taken off")
	end)

	fw.it("wins over the stealable switch", function()
		local instance = newInstance()
		instance:SetStyle(narrowed({ Magic = true }, { GlowStealableOnly = true }))

		local _, _, options = glow(instance)

		assert(options.stealableFilter == nil and options.customDispelAssetMap, "the types decide")
	end)

	fw.it("names no type at all for an empty set", function()
		local instance = newInstance()
		instance:SetStyle(narrowed({}))

		local _, _, options = glow(instance)

		fw.eq(types(assert(options, "still registered, which is what hides it")), "")
	end)

	fw.it("registers again for another set and not for the same one", function()
		local instance = newInstance()
		local set = { Magic = true }
		instance:SetStyle(narrowed(set))

		local button = glow(instance)
		local adds = button._calls.AddDispelTypeTexture

		instance:SetStyle(narrowed(set))
		fw.eq(button._calls.AddDispelTypeTexture, adds, "the same table changes nothing")

		instance:SetStyle(narrowed({ Magic = true, Enrage = true }))

		local _, _, options = glow(instance)

		fw.eq(types(options), "Enrage,Magic")
	end)

	fw.it("registers the new art when the glow style changes", function()
		local instance = newInstance()
		local set = { Magic = true }
		instance:SetStyle(narrowed(set))

		mockDb.GlowType = OTHER_GLOW
		local ok, err = pcall(function()
			instance:SetStyle(narrowed(set))

			local _, texture, options = glow(instance)

			fw.eq(options.customDispelAssetMap.Magic.asset, glowStyles.Specs[OTHER_GLOW].Atlas)
			assert(texture._lastArgs.SetAtlas, "and the overlay is skinned to match")
		end)

		mockDb.GlowType = "Proc Glow"
		assert(ok, err)
	end)

	fw.it("wears the purge highlight only while asked to, and leaves no trace of it after", function()
		local instance = newInstance()
		local set = { Magic = true }
		local purge = glowStyles:GetSpec(glowStyles.PurgeName)
		local slotGlow = glowStyles.Specs["Slot Glow"]

		instance:SetStyle({ Glow = true, GlowDispelTypes = set, PurgeArt = true })

		local _, texture, options = glow(instance)

		fw.eq(options.customDispelAssetMap.Magic.asset, purge.Texture)
		fw.eq(texture._lastArgs.SetBlendMode[1], "ADD")
		fw.eq(texture._lastArgs.SetDesaturated[1], false, "its own gold")

		instance:SetStyle(narrowed(set))
		_, texture, options = glow(instance)

		fw.eq(options.customDispelAssetMap.Magic.asset, slotGlow.Texture)
		fw.eq(texture._lastArgs.SetTexture[1], slotGlow.Texture)
		fw.eq(texture._lastArgs.SetBlendMode[1], slotGlow.BlendMode)

		instance:SetStyle({ Glow = true, GlowStealableOnly = true, StealableColor = { 0.1, 0.2, 0.3 } })

		fw.eq(texture._lastArgs.SetTexture[1], slotGlow.Texture, "a nameplate keeps the configured art")
		fw.eq(texture._lastArgs.SetBlendMode[1], slotGlow.BlendMode)
		fw.eq(texture._lastArgs.SetDesaturated[1], slotGlow.Desaturated)
	end)

	fw.it("puts the art back and lets the glow go when the narrowing stops", function()
		local instance = newInstance()
		instance:SetStyle(narrowed({ Magic = true }))

		local button, texture = glow(instance)
		local skins = texture._calls.SetTexture
		local adds, clears = button._calls.AddDispelTypeTexture, button._calls.ClearDispelTypeTextures

		instance:SetStyle({ Glow = true })

		assert(texture._calls.SetTexture > skins, "the engine may have left it blank")
		assert(button._calls.ClearDispelTypeTextures > clears, "cleared")
		fw.eq(button._calls.AddDispelTypeTexture, adds, "and not registered again")
	end)

	fw.it("registers nothing with the glow switched off", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = false, GlowDispelTypes = { Magic = true } })

		local _, _, options = glow(instance)

		assert(options == nil, "no glow to narrow")
	end)

	fw.it("counts the set in the style generation", function()
		local style = display:GetStyleScratch()
		style.GlowDispelTypes = { Magic = true }

		local before = display:GetStyleGeneration("types", style, 30, 2)

		style.GlowDispelTypes = { Magic = true }

		assert(display:GetStyleGeneration("types", style, 30, 2) ~= before, "a new set is a new look")
		assert(display:GetStyleScratch().GlowDispelTypes == nil, "and the scratch does not keep it")
	end)
end)

fw.describe("AuraContainerDisplay - rounding the countdown text", function()
	fw.before_each(acm.reset)

	---Rounds by the client's documented modes, and only when the rule gives a step.
	local function round(value, rule)
		if not rule.step then
			return value
		end

		local steps = value / rule.step
		local mode = rule.rounding

		if mode == Enum.NumericRuleFormatRounding.Up then
			steps = math.ceil(steps - 1e-9)
		elseif mode == Enum.NumericRuleFormatRounding.Down then
			steps = math.floor(steps + 1e-9)
		else
			steps = math.floor(steps + 0.5)
		end

		return steps * rule.step
	end

	local function format(breakpoints, seconds)
		local rule

		for _, breakpoint in ipairs(breakpoints) do
			if seconds >= breakpoint.threshold then
				rule = breakpoint
			end
		end

		local value = math.max(round(seconds, rule), rule.min or 0)

		if rule.components then
			value = round(value / rule.components[1].div, rule.components[1])
		end

		return string.format(rule.format, value)
	end

	fw.it("rounds minutes and hours up, as the client's own frames do", function()
		local instance = newInstance()
		instance:SetStyle({ ShowMilliseconds = true })
		instance:SetStyle({})

		local breakpoints = instance.Buttons[1]._durationTextOptions.textFormatter.breakpoints

		fw.eq(format(breakpoints, 7199), "2h", "a two hour buff just cast")
		fw.eq(format(breakpoints, 3599), "60m", "a one hour buff just cast")
		fw.eq(format(breakpoints, 152), "3m")
		fw.eq(format(breakpoints, 91), "2m")
	end)
end)

fw.describe("AuraContainerDisplay - glow lifecycle", function()
	fw.before_each(acm.reset)

	fw.it("shows the glow overlay only while the glow style is enabled", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = true })
		assert(firstGlowWidgets(instance).Glow:IsShown(), "enabled -> shown")
		instance:SetStyle({ Glow = false })
		assert(not firstGlowWidgets(instance).Glow:IsShown(), "disabled -> hidden")
	end)

end)

fw.describe("AuraContainerDisplay - glow styles", function()
	fw.before_each(function()
		acm.reset()
		mockDb.GlowType = nil
	end)

	fw.it("defaults to the static slot glow", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = true })
		assert(firstGlowWidgets(instance).GlowStyle == "Slot Glow", "default is the slot glow")
	end)

	fw.it("draws the plain border only when the style asks for one", function()
		-- Dispel colouring hands the border to the engine. Without it the border is ours to
		-- show or hide, and it stays hidden unless a module opts in.
		local instance = newInstance()
		instance:SetStyle({ Glow = false })
		local widgets = select(2, next(instance.ButtonWidgets))
		local border = widgets.BorderTextures[1]
		assert(border._shown == false, "no border by default")

		instance:SetStyle({ Border = true, GlowColor = { 1, 0, 0 } })
		assert(border._shown, "shown once asked for")
		local color = border._lastArgs.SetVertexColor
		assert(color[1] == 1 and color[2] == 0 and color[3] == 0, "tinted with the style colour")

		instance:SetStyle({ Border = false })
		assert(border._shown == false, "and hidden again")
	end)

	fw.it("tints each group's glow with its own category colour", function()
		-- One container renders importants and defensives as separate aura groups, so a
		-- per-group tint is the only way to colour them differently. The button can only be
		-- styled in initializeFrame, which runs per group.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "imp", FilterString = "HELPFUL", MaxIcons = 3, GlowColor = { 1, 0.2, 0.2 } },
			{ Key = "def", FilterString = "HELPFUL", MaxIcons = 3, GlowColor = { 0.2, 1, 0.2 } },
			{ Key = "plain", FilterString = "HELPFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { Style = { Glow = true } })

		local function colorOf(groupKey)
			local button = instance.Frame:GetAuraGroupFrame(groupKey, 1)
			return instance.ButtonWidgets[button].Glow.Texture._lastArgs.SetVertexColor
		end

		local imp, def, plain = colorOf("imp"), colorOf("def"), colorOf("plain")
		assert(imp[1] == 1 and imp[2] == 0.2 and imp[3] == 0.2, "importants glow red")
		assert(def[1] == 0.2 and def[2] == 1 and def[3] == 0.2, "defensives glow green")
		assert(plain[1] == 1 and plain[2] == 1 and plain[3] == 1, "a group with no colour stays white")
	end)

	fw.it("a tinted group keeps its colour instead of the dispel palette", function()
		-- The engine's palette has nothing to say about a buff, so the categories the user picked
		-- a colour for opt out of dispel colouring and draw their own border and glow.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 3 },
			{ Key = "def", FilterString = "HELPFUL", MaxIcons = 3, GlowColor = { 0.2, 1, 0.2 } },
		}, 30, 2, "Test", { Style = { Glow = true, ColorByDispelType = true } })

		local function widgetsOf(groupKey)
			return instance.ButtonWidgets[instance.Frame:GetAuraGroupFrame(groupKey, 1)]
		end

		local cc, def = widgetsOf("cc"), widgetsOf("def")
		local ccButton = instance.Frame:GetAuraGroupFrame("cc", 1)
		local defButton = instance.Frame:GetAuraGroupFrame("def", 1)

		assert((ccButton._calls.AddDispelTypeTexture or 0) > 0, "the cc group is handed to the engine")
		assert((defButton._calls.AddDispelTypeTexture or 0) == 0, "the tinted group is not")

		local border = def.BorderTextures[1]
		assert(border._shown, "a tinted group still draws its border")
		local color = border._lastArgs.SetVertexColor
		assert(color[1] == 0.2 and color[2] == 1 and color[3] == 0.2, "in the group's colour")
		assert(cc.BorderTextures[1]._lastArgs.SetVertexColor == nil,
			"while the engine owns the cc border's colour")
	end)

	fw.it("a group's own dispel switch wins over the display's", function()
		-- One row can carry crowd control worth ringing in the dispel colours and plain debuffs
		-- that stand in for Blizzard's own, which ring nothing.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 3, ColorByDispelType = true },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { Style = { Glow = false, ColorByDispelType = false } })

		local ccButton = instance.Frame:GetAuraGroupFrame("cc", 1)
		local plainButton = instance.Frame:GetAuraGroupFrame("plain", 1)

		assert((ccButton._calls.AddDispelTypeTexture or 0) > 0, "the cc group is handed to the engine")
		assert((plainButton._calls.AddDispelTypeTexture or 0) == 0, "the row behind it is not")

		-- The debuffs behind the ringed icon wear nothing, so trimming those would round a corner
		-- for no art at all.
		assert(instance.ButtonWidgets[ccButton].CornersRounded == true,
			"the ringed icon is trimmed to the shape the ring leaves")
		assert(instance.ButtonWidgets[plainButton].CornersRounded == false,
			"while the row behind it keeps its square corners")

		local registered = ccButton._calls.AddDispelTypeTexture

		instance:SetGroupColorByDispelTypes({ "cc" }, false)

		assert(instance.ButtonWidgets[ccButton].BorderTextures[1]._shown == false,
			"switching it off takes the ring back off the icon")
		assert(ccButton._calls.AddDispelTypeTexture == registered, "and registers nothing more")
		assert(instance.ButtonWidgets[ccButton].CornersRounded == false,
			"and that icon has its square corners back")

		-- Ticking the option is the sequence a user actually hits, with the row already on screen.
		instance:SetGroupColorByDispelTypes({ "cc" }, true)

		assert(instance.ButtonWidgets[ccButton].CornersRounded == true, "ticking it rounds that icon")
		assert(instance.ButtonWidgets[plainButton].CornersRounded == false,
			"and leaves the row behind it square")

		-- A key the display has no group for is ordinary, since callers push the switch at every
		-- row they might be drawing.
		acm.notifications = {}
		instance:SetGroupColorByDispelTypes({ "nosuchgroup" }, true)
		assert(#acm.notifications == 0, "a key the display has no group for is not a misuse")

		-- A row moves every group on it in one call, so the batch has to reach a group the
		-- display-wide switch left off.
		instance:SetGroupColorByDispelTypes({ "cc", "plain" }, true)
		assert((plainButton._calls.AddDispelTypeTexture or 0) > 0,
			"the group behind it is handed to the engine too")
	end)

	fw.it("a group's own glow rounds every icon on the row", function()
		-- The overlay is padding around the icon rather than a ring on it, so a row that lights up
		-- the buffs worth purging would otherwise put two icon shapes side by side.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "purge", FilterString = "HELPFUL|RAID_PLAYER_DISPELLABLE", MaxIcons = 3, Glow = true },
			{ Key = "plain", FilterString = "HELPFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { Style = { Glow = false, ColorByDispelType = false } })

		local plainButton = instance.Frame:GetAuraGroupFrame("plain", 1)

		assert(instance.ButtonWidgets[plainButton].CornersRounded == true,
			"the whole row follows the glowing group's shape")

		instance:SetGroupGlow("purge", false)

		assert(instance.ButtonWidgets[plainButton].CornersRounded == false,
			"and squares back up once nothing on it glows")
	end)

	fw.it("SetGroupSizeScale resizes the named groups of a display that already exists", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25 },
			{ Key = "also", FilterString = "HARMFUL|RAID", MaxIcons = 2, SizeScale = 1.25 },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { PerLine = 3 })
		local big = instance.Frame._groups.big
		local also = instance.Frame._groups.also
		local plain = instance.Frame._groups.plain
		local cap = instance.Frame._flowMaxLineSize

		instance:SetGroupSizeScale({ "big", "also" }, 1.5)

		assert(big.layout.elementHeight == 45 and also.layout.elementHeight == 45,
			"the engine spaces both groups at the new share")
		assert(big.buttons[1]:GetHeight() == 45, "and their buttons are drawn at it")
		assert(plain.buttons[1]:GetHeight() == 30, "while the rest of the row is left alone")
		assert(instance:GetGroupSizeScale("big") == 1.5, "the group reports the share it carries")
		assert(instance.Frame._flowMaxLineSize == cap + 2 * 2 * 7.5, "and the wrap cap counts the extra width")

		local sized = totalSetSizeCalls(instance)

		instance:SetGroupSizeScale({ "big", "also" }, 1.5)
		assert(totalSetSizeCalls(instance) == sized, "the same share restyles nothing")

		acm.notifications = {}
		instance:SetGroupSizeScale({ "nosuchgroup" }, 2)
		assert(#acm.notifications == 0, "a key the display has no group for is not a misuse")

		local settled = instance.Frame._flowMaxLineSize

		acm.restricted = true
		instance:SetGroupSizeScale({ "big", "also" }, 2)
		-- A budget moving while restricted reworks the cap, and it must not see the new share yet.
		instance:SetMaxIcons("big", 1)
		instance:SetMaxIcons("big", 2)

		assert(big.layout.elementHeight == 45, "no layout moves while aura styling is restricted")
		assert(instance.Frame._flowMaxLineSize == settled, "and neither does the wrap cap")
		assert(instance:GetGroupSizeScale("big") == 1.5, "the group still reports what its buttons carry")

		acm.restricted = false
		acm.tickAll(1)

		assert(big.buttons[1]:GetHeight() == 60, "the retry settles the buttons once it lifts")
		assert(big.layout.elementHeight == 60, "and the layout with them")
		assert(instance.Frame._flowMaxLineSize == cap + 2 * 2 * 22.5, "and the cap")
		assert(instance:GetGroupSizeScale("big") == 2, "and the group reports the new share")
	end)

	fw.it("a held share waits for ApplyConfig, and the buttons take both at once", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25 },
		}, 30, 2, "Test")
		local big = instance.Frame._groups.big
		local sized = totalSetSizeCalls(instance)

		instance:SetGroupSizeScale({ "big" }, 1.5, true)
		assert(totalSetSizeCalls(instance) == sized, "nothing is restyled yet")

		instance:ApplyConfig(40, 2)
		assert(totalSetSizeCalls(instance) == sized + #instance.Buttons, "each button is restyled once")
		assert(big.buttons[1]:GetHeight() == 60, "at the new share of the new size")

		instance:SetGroupSizeScale({ "big" }, 2, true)
		instance:ApplyConfig(40, 2)
		assert(big.buttons[1]:GetHeight() == 80, "and a share that moves alone still lands")
	end)

	fw.it("a size change leaves a group's own share alone", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25 },
		}, 30, 2, "Test")

		instance:SetIconSize(40)

		assert(instance.Frame._groups.big.layout.elementHeight == 50, "the share carries over to the new size")
		assert(instance:GetGroupSizeScale("big") == 1.25, "and the group still reports it")
	end)

	fw.it("SetGroupSizeScale lands at once on a restricted display with no buttons to hold it back", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 2, SizeScale = 1.25 },
		}, 30, 2, "Test", { DeferGroups = true })

		assert(#instance.Buttons == 0, "fixture: nothing is built yet")

		acm.restricted = true
		instance:SetGroupSizeScale({ "big" }, 1.5)
		acm.restricted = false

		assert(instance:GetGroupSizeScale("big") == 1.5, "the share is committed, since no button disagrees")
	end)

	fw.it("SetGroupGlowColors recolours a display that already exists", function()
		-- Buttons can only be built once, and rebuilding one is impossible while auras are secret,
		-- so a colour change has to reach the buttons that are already there.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "def", FilterString = "HELPFUL", MaxIcons = 3, GlowColor = { 0.2, 1, 0.2 } },
		}, 30, 2, "Test", { Style = { Glow = true } })

		local function glowColor()
			local button = instance.Frame:GetAuraGroupFrame("def", 1)
			return instance.ButtonWidgets[button].Glow.Texture._lastArgs.SetVertexColor
		end

		local keys = { "def" }
		local created = instance.GroupsByKey.def.GlowColor

		instance:SetGroupGlowColors(keys, { def = { 1, 0, 0 } })
		assert(created[1] == 0.2 and created[2] == 1 and created[3] == 0.2,
			"the table the caller built the group with is never written to")

		local color = glowColor()
		assert(color[1] == 1 and color[2] == 0 and color[3] == 0, "the new colour reached the buttons")

		-- A group with no entry in the map is what "back to the plain glow" looks like.
		instance:SetGroupGlowColors(keys, {})
		color = glowColor()
		assert(color[1] == 1 and color[2] == 1 and color[3] == 1, "and clearing it goes back to white")

		-- Callers hand over a whole category palette and a display carries only the categories its
		-- owner's options can show, so a key it has no group for is skipped rather than reported.
		acm.notifications = {}
		instance:SetGroupGlowColors({ "nosuchgroup" }, { nosuchgroup = { 1, 0, 0 } })
		assert(#acm.notifications == 0, "a key the display has no group for is not a misuse")
	end)

	fw.it("the style generation covers the global glow type", function()
		-- Displays are cached by this number, and the glow style is a global db value the caller
		-- never passes in. Leaving it out meant changing it in the options never reached the
		-- already-built buttons.
		local style = display:GetStyleScratch()
		style.Glow = true

		local before = display:GetStyleGeneration("test", style, 30, 2)
		assert(display:GetStyleGeneration("test", style, 30, 2) == before, "an unchanged look keeps its number")

		mockDb.GlowType = OTHER_GLOW

		assert(display:GetStyleGeneration("test", style, 30, 2) ~= before,
			"changing the glow type must invalidate cached displays")
	end)

	fw.it("the style generation covers the stealable glow colour", function()
		local style = display:GetStyleScratch()
		style.StealableColor = { 0.1, 0.2, 0.3 }

		local before = display:GetStyleGeneration("steal", style, 30, 2)
		style.StealableColor = { 0.4, 0.2, 0.3 }

		assert(display:GetStyleGeneration("steal", style, 30, 2) ~= before,
			"a new purgeable colour must invalidate cached displays")
	end)

	fw.it("hands the style scratch out without the previous stealable colour", function()
		local style = display:GetStyleScratch()
		style.StealableColor = { 0.1, 0.2, 0.3 }

		assert(display:GetStyleScratch().StealableColor == nil, "no colour inherited from the last caller")
	end)

	fw.it("gives each key its own generation", function()
		-- One key is one thing being watched. Two keys asking about the same look still get their
		-- own numbers, so a display cached under one can never match an entry built for another.
		local style = display:GetStyleScratch()

		local left = display:GetStyleGeneration("left", style, 30, 2)
		local right = display:GetStyleGeneration("right", style, 30, 2)

		assert(left ~= right, "separate keys, separate numbers")
		assert(display:GetStyleGeneration("left", style, 30, 2) == left, "and each one is stable")
	end)

	fw.it("notices a look that goes back to a shorter one", function()
		-- The stamp keeps the values it was last given, so a list that shrinks has to clear the
		-- tail, or the leftovers would read as a match.
		local style = display:GetStyleScratch()
		style.GlowColor = { 1, 0, 0 }

		local coloured = display:GetStyleGeneration("shrink", style, 30, 2)

		style.GlowColor = nil

		assert(display:GetStyleGeneration("shrink", style, 30, 2) ~= coloured, "dropping the colour counts")
	end)

	fw.it("Slot Glow applies its static asset and runs no animation", function()
		mockDb.GlowType = "Slot Glow"
		local instance = newInstance()
		instance:SetStyle({ Glow = true })

		local widgets = firstGlowWidgets(instance)
		assert(widgets.GlowStyle == "Slot Glow", "slot glow selected")

		local asset = widgets.Glow.Texture._lastArgs.SetTexture[1]
		assert(asset:find("SlotGlow"), "slot glow asset applied, got " .. tostring(asset))
	end)

	fw.it("an atlas-backed glow style uses SetAtlas rather than SetTexture", function()
		-- The pixel border ships with the client as an atlas, so it has no file to point at.
		mockDb.GlowType = "Static Pixel Border"
		local instance = newInstance()
		instance:SetStyle({ Glow = true })

		local widgets = firstGlowWidgets(instance)
		assert(widgets.GlowStyle == "Static Pixel Border", "pixel border selected")
		assert(widgets.Glow.Texture._lastArgs.SetAtlas, "applied through SetAtlas")
	end)

	fw.it("an LCG-only glow type falls back to the default", function()
		mockDb.GlowType = "Proc Glow"
		local instance = newInstance()
		instance:SetStyle({ Glow = true })
		assert(firstGlowWidgets(instance).GlowStyle == "Slot Glow", "unsupported type falls back")
	end)

	fw.it("changing the glow type restyles despite an identical style table", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = true })
		local afterFirst = totalSetSizeCalls(instance)

		mockDb.GlowType = OTHER_GLOW
		instance:SetStyle({ Glow = true })
		assert(totalSetSizeCalls(instance) > afterFirst, "glow type must be part of the style signature")
	end)

	fw.it("re-applying the same glow type does not re-set the asset", function()
		mockDb.GlowType = "Slot Glow"
		local instance = newInstance()
		instance:SetStyle({ Glow = true })

		local texture = firstGlowWidgets(instance).Glow.Texture
		local applied = texture._calls.SetTexture
		assert(applied == 1, "asset applied once, got " .. tostring(applied))

		instance:SetIconSize(40)
		assert(texture._calls.SetTexture == applied, "restyle without a type change must not re-skin")
	end)

	fw.it("a restyle that leaves the padding alone does not re-anchor the glow", function()
		local instance = newInstance()
		instance:SetStyle({ Glow = true })

		local glow = firstGlowWidgets(instance).Glow
		local points = #glow._points

		instance:SetStyle({ Glow = true, Border = true })
		assert(#glow._points == points, "same size and style must not re-anchor")

		instance:SetIconSize(50)
		assert(#glow._points > points, "a size change moves the glow with the button")
	end)

	fw.it("switching style re-skins the overlay", function()
		mockDb.GlowType = OTHER_GLOW
		local instance = newInstance()
		instance:SetStyle({ Glow = true })

		local texture = firstGlowWidgets(instance).Glow.Texture
		assert(texture._lastArgs.SetAtlas, "the pixel border is an atlas")

		mockDb.GlowType = "Slot Glow"
		instance:SetStyle({ Glow = true })
		assert(texture._lastArgs.SetTexture, "switching to a file-backed style applies its asset")
	end)
end)

fw.describe("AuraContainerDisplay - CarriesConfig", function()
	fw.before_each(function()
		acm.reset()
		mockDb.GlowType = nil
	end)

	fw.it("answers from what the buttons were built with", function()
		local instance = newInstance()
		assert(instance:CarriesConfig(30, 2, {}), "the creation config is carried")
		assert(not instance:CarriesConfig(44, 2, {}), "a different size is not")
		assert(not instance:CarriesConfig(30, 5, {}), "a different spacing is not")
		assert(not instance:CarriesConfig(30, 2, { Glow = true }), "a different style is not")
	end)

	fw.it("answers false for two styles differing only in the icon they cover with", function()
		local instance = newInstance()

		instance:SetStyle({ IconAsset = 556000 })
		assert(instance:CarriesConfig(30, 2, { IconAsset = 556000 }), "the same cover is carried")
		assert(not instance:CarriesConfig(30, 2, { IconAsset = 450930 }),
			"another owner's cover is not")
		assert(not instance:CarriesConfig(30, 2, {}), "and neither is no cover at all")
	end)

	fw.it("a style stored under restriction is not carried until its restyle lands", function()
		local instance = newInstance()

		acm.restricted = true
		instance:SetStyle({ Glow = true })
		assert(not instance:CarriesConfig(30, 2, { Glow = true }),
			"stored but not yet on the buttons must not read as carried")

		acm.restricted = false
		instance:RestyleButtons()
		assert(instance:CarriesConfig(30, 2, { Glow = true }), "carried once the restyle lands")
	end)
end)

fw.describe("Pool", function()
	fw.before_each(acm.reset)

	local function newCountingPool(prealloc)
		local created, resets = 0, 0
		local pool = objectPool:New(function()
			created = created + 1
			return { id = created }
		end, function()
			resets = resets + 1
		end, prealloc)
		return pool, function() return created end, function() return resets end
	end

	-- The one moment a caller can influence how an item is built, which matters for anything
	-- baked in at creation and refused afterwards: an aura button's whole look, for instance.
	fw.it("hands Acquire's arguments to the create function", function()
		local seen
		local pool = objectPool:New(function(...)
			seen = { ... }
			return {}
		end, function() end, 0)

		pool:Acquire("style", 7)

		assert(seen and seen[1] == "style" and seen[2] == 7,
			"the create function was given what Acquire was given")
	end)

	fw.it("does not pass them to an item that came off the free list", function()
		-- A pooled item was built before the caller existed, so there is nothing to pass on:
		-- a caller that needs its own settings has to apply them after acquiring.
		local calls = 0
		local pool = objectPool:New(function()
			calls = calls + 1
			return {}
		end, function() end, 0)

		pool:Release(pool:Acquire("first"))
		pool:Acquire("second")

		assert(calls == 1, "the second acquire reused rather than built, got " .. calls)
	end)

	-- Created counts what the pool has ever built, not what is free. A burst that outran the
	-- pool otherwise leaves Prewarm still owing the whole target, and it builds a second set of
	-- the expensive objects the pool exists to ration.
	fw.it("counts an on-demand build against the pre-creation target", function()
		local pool, created = newCountingPool(3)

		for _ = 1, 3 do
			pool:Acquire()
		end

		assert(created() == 3, "three acquires on an empty pool built three, got " .. created())

		pool:Prewarm()
		acm.tickAll(10)

		assert(created() == 3, "the target is already met, so nothing more is built, got " .. created())
	end)

	fw.it("does not pre-create until Prewarm is called", function()
		local _, created = newCountingPool(5)
		acm.tickAll(10)
		assert(created() == 0, "an un-prewarmed pool must stay empty, got " .. created())
	end)

	fw.it("pre-creates in the background until the target, then stops the ticker", function()
		local pool, created = newCountingPool(5)
		pool:Prewarm()
		assert(created() == 0, "nothing created before ticks")
		acm.tickAll(1)
		assert(created() == 5, "the fill runs through the walker, got " .. created())
		acm.tickAll(10)
		assert(created() == 5, "stops at the preallocation target, got " .. created())
	end)

	fw.it("Prewarm is idempotent and can raise (never lower) the target", function()
		local pool, created = newCountingPool(2)
		pool:Prewarm()
		pool:Prewarm() -- must not queue the target twice
		acm.tickAll(10)
		assert(created() == 2, "repeat Prewarm must not over-create, got " .. created())

		pool:Prewarm(4)
		acm.tickAll(10)
		assert(created() == 4, "a raised target resumes pre-creation, got " .. created())

		pool:Prewarm(1)
		acm.tickAll(10)
		assert(created() == 4, "a lower target must not create or discard anything")
	end)

	fw.it("Acquire drains the pool then falls back to on-demand creation", function()
		local pool, created = newCountingPool(2)
		pool:Prewarm()
		acm.tickAll(5)
		assert(created() == 2)
		local a = pool:Acquire()
		local b = pool:Acquire()
		assert(a and b and a ~= b, "distinct pooled items")
		local c = pool:Acquire()
		assert(c and created() == 3, "empty pool must create on demand")
	end)

	fw.it("Release resets the item and hands it back on the next Acquire", function()
		local pool, created, resets = newCountingPool(0)
		local item = pool:Acquire()
		assert(created() == 1)
		pool:Release(item)
		assert(resets() == 1, "release must reset")
		assert(pool:Acquire() == item, "released item is reused")
		assert(created() == 1, "no extra creation on reuse")
	end)

	-- AcquireMatching exists for the restricted moments where a reused item cannot be corrected
	-- after the fact: only a free item the matcher accepts may come back.
	fw.it("AcquireMatching reuses only a free item the matcher accepts", function()
		local pool, created = newCountingPool(0)
		local a = pool:Acquire()
		local b = pool:Acquire()
		pool:Release(a)
		pool:Release(b)

		local hit = pool:AcquireMatching(function(item, wanted)
			return item.id == wanted
		end, a.id)

		assert(hit == a, "the matching free item is handed back")
		assert(created() == 2, "no build while a free item matches")
	end)

	fw.it("AcquireMatching builds fresh from its arguments when nothing free matches", function()
		local seen
		local pool = objectPool:New(function(...)
			seen = { ... }
			return {}
		end, function() end, 0)

		pool:Release(pool:Acquire())

		local item = pool:AcquireMatching(function()
			return false
		end, "style", 7)

		assert(item and seen and seen[1] == "style" and seen[2] == 7,
			"a mismatch builds on demand even though free items remain")
	end)

	-- Without the arguments, an aura display's buttons bake an empty style that no restricted
	-- acquire could ever match.
	fw.it("Prewarm asks argsFn for each pre-created item's creation arguments", function()
		local seen = {}
		local pool = objectPool:New(function(arg)
			seen[#seen + 1] = arg
			return {}
		end, function() end, 3)

		local calls = 0
		pool:Prewarm(nil, function(ctx)
			calls = calls + 1
			return ctx .. calls
		end, "ctx")
		acm.tickAll(10)

		assert(#seen == 3, "three pre-created, got " .. #seen)
		assert(seen[1] == "ctx1" and seen[3] == "ctx3",
			"arguments produced fresh per item from the given context")
	end)
end)

fw.describe("AuraContainerDisplay - AnchorAfterKick", function()
	fw.before_each(acm.reset)

	local kickFrame, anchor

	local function anchorWith(grow, kickActive)
		kickFrame = acm.NewFrame("Frame", "Kick")
		anchor = acm.NewFrame("Frame", "Anchor")
		local instance = newInstance()
		instance:AnchorAfterKick(kickFrame, anchor, grow, 4, 10, -10, kickActive)
		return select(1, instance.Frame:GetPoint(1)), select(2, instance.Frame:GetPoint(1)),
			select(3, instance.Frame:GetPoint(1)), select(4, instance.Frame:GetPoint(1)),
			select(5, instance.Frame:GetPoint(1))
	end

	fw.it("anchors to the configured point when no kick is active", function()
		local point, relativeTo, relativePoint, x, y = anchorWith("RIGHT", false)
		assert(point == "LEFT" and relativePoint == "RIGHT", "grow RIGHT maps LEFT->RIGHT")
		assert(relativeTo == anchor, "anchored to the anchor frame")
		assert(x == 10 and y == -10, "configured offsets used")
	end)

	fw.it("chains after the kick frame while a kick is active", function()
		local point, relativeTo, relativePoint, x, y = anchorWith("RIGHT", true)
		assert(point == "LEFT" and relativePoint == "RIGHT", "chain edge for grow RIGHT")
		assert(relativeTo == kickFrame, "anchored to the kick frame")
		assert(x == 4 and y == 0, "spacing along the grow axis")
	end)

	fw.it("grow LEFT chains with negative spacing", function()
		local point, relativeTo, relativePoint, x = anchorWith("LEFT", true)
		assert(point == "RIGHT" and relativePoint == "LEFT" and relativeTo == kickFrame)
		assert(x == -4, "spacing points left")
	end)

	fw.it("grow UP chains vertically", function()
		local point, _, relativePoint, x, y = anchorWith("UP", true)
		assert(point == "BOTTOM" and relativePoint == "TOP")
		assert(x == 0 and y == 4, "spacing points up")
	end)

	fw.it("CENTER without a kick anchors center-to-center", function()
		local point, relativeTo, relativePoint = anchorWith("CENTER", false)
		assert(point == "CENTER" and relativePoint == "CENTER" and relativeTo == anchor)
	end)
end)

fw.describe("KickSlot", function()
	fw.before_each(acm.reset)

	local function newSlotRecorder()
		local recorder = { setCalls = {}, unusedCalls = {} }
		function recorder:SetSlot(index, options)
			recorder.setCalls[#recorder.setCalls + 1] = { index = index, options = options }
		end
		function recorder:SetSlotUnused(index)
			recorder.unusedCalls[#recorder.unusedCalls + 1] = index
		end
		return recorder
	end

	fw.it("renders the kick and schedules expiry", function()
		wow.setTime(100)
		local container = newSlotRecorder()
		local expired = false
		local kickEntry = { StartTime = 100, Duration = 5, Texture = "tex" }

		local timer = kickSlot:Render(container, kickEntry, { Texture = "tex" }, nil, function()
			expired = true
		end)

		assert(#container.setCalls == 1 and container.setCalls[1].index == 1, "kick rendered into slot 1")
		assert(timer and math.abs(timer.delay - 5.05) < 0.001, "expiry timer ~duration+0.05, got " .. tostring(timer and timer.delay))
		acm.runTimers()
		assert(expired, "onExpired fires when the timer runs")
	end)

	fw.it("cancels the previous timer on re-render", function()
		wow.setTime(100)
		local container = newSlotRecorder()
		local first = kickSlot:Render(container, { StartTime = 100, Duration = 5 }, {}, nil, function() end)
		local second = kickSlot:Render(container, { StartTime = 101, Duration = 5 }, {}, first, function() end)
		assert(first.cancelled, "previous timer cancelled")
		assert(second and not second.cancelled, "new timer active")
	end)

	fw.it("clears the slot and returns no timer when the kick is gone", function()
		local container = newSlotRecorder()
		local timer = kickSlot:Render(container, nil, nil, nil, function() end)
		assert(timer == nil, "no timer without a kick")
		assert(#container.unusedCalls == 1 and container.unusedCalls[1] == 1, "slot 1 cleared")
	end)

	fw.it("an already-expired kick renders but schedules nothing", function()
		wow.setTime(200)
		local container = newSlotRecorder()
		local timer = kickSlot:Render(container, { StartTime = 100, Duration = 5 }, {}, nil, function() end)
		assert(timer == nil, "no timer for an expired kick")
		assert(#container.setCalls == 1, "icon still rendered (cooldown shows it expired)")
	end)
end)

fw.describe("AuraContainerDisplay - group budgets", function()
	fw.before_each(acm.reset)

	fw.it("SetMaxIcons targets only the named group and skips unchanged values", function()
		local instance = newInstance({
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
			{ Key = "b", FilterString = "HELPFUL|IMPORTANT", MaxIcons = 3 },
		})
		instance:SetMaxIcons("a", 0)
		assert(instance.Frame._groups.a.maxFrameCount == 0, "group a zeroed")
		assert(instance.Frame._groups.b.maxFrameCount == 3, "group b untouched")

		local sets = instance.Frame._groups.a.maxFrameCountSets or 0
		instance:SetMaxIcons("a", 0)
		assert((instance.Frame._groups.a.maxFrameCountSets or 0) == sets, "unchanged budget skips the API call")
	end)

	fw.it("an unknown group key is reported, not silently ignored", function()
		-- A budget of 0 is how a whole category is switched off, so a mistyped key would
		-- silently disable one with no symptom anywhere.
		local instance = newInstance({
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
		})
		acm.notifications = {}

		instance:SetMaxIcons("nope", 0)

		assert(#acm.notifications == 1, "expected one warning, got " .. #acm.notifications)
		assert(acm.notifications[1]:find("nope", 1, true), "the warning names the bad key")
		assert(instance.Frame._groups.a.maxFrameCount == 5, "the real group is untouched")
	end)
end)

fw.describe("AuraContainerDisplay - deferred groups", function()
	fw.before_each(acm.reset)

	-- Nothing recomputes the wrap cap when a group is finally declared, so a budget that moved
	-- while the group was still pending has to reach the cap when it moves.
	fw.it("counts a budget that moved while a scaled group was still pending", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "big", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 0, SizeScale = 1.25 },
			{ Key = "plain", FilterString = "HARMFUL", MaxIcons = 3 },
		}, 30, 2, "Test", { PerLine = 3, DeferGroups = true })

		instance:SetMaxIcons("big", 2)
		instance:FinishGroups()
		instance:Show()

		local cap = instance.Frame._flowMaxLineSize

		assert(cap == 3 * 30 + 3 * 2 + 2 * 7.5, "the declared row carries both scaled icons, got " .. tostring(cap))
	end)

	-- The engine allocates a batch of buttons the moment a group is declared, whatever its
	-- budget, so a group is the smallest piece a build can be split into. Prewarming leans on
	-- that: the container first, then a group per turn of the background walker.
	fw.it("declares nothing until it is asked, a group at a time", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
			{ Key = "b", FilterString = "HELPFUL|IMPORTANT", MaxIcons = 5 },
		}, 30, 2, "Test", { DeferGroups = true })

		assert(#instance.Buttons == 0, "a deferred build declared a group anyway")
		assert(instance:HasGroup("a"), "it still knows which groups it is going to carry")
		assert(not instance:IsShown(), "and stays hidden, so nothing parses before its groups exist")

		assert(instance:AddNextGroup(), "the first group went in")
		assert(#instance.Buttons == BATCH, "a batch of buttons per group, got " .. #instance.Buttons)

		assert(instance:AddNextGroup(), "and the second")
		assert(#instance.Buttons == BATCH * 2, "both batches, got " .. #instance.Buttons)

		assert(not instance:AddNextGroup(), "nothing left to declare")
	end)

	fw.it("takes budgets pushed at it before its groups exist", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
		}, 30, 2, "Test", { DeferGroups = true })

		instance:SetMaxIcons("a", 2)
		assert(instance.Frame._groups.a == nil, "nothing to set it on yet")

		instance:FinishGroups()

		assert(instance.Frame._groups.a.maxFrameCount == 2, "the budget went in with the declaration")
	end)

	fw.it("declares with the budget it was born with, then applies the current one", function()
		-- The client hands out a group's buttons from the count it is declared with, and raising
		-- that afterwards conjures none. A group whose budget was closed while it waited would
		-- otherwise have nothing to open again with.
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 1 },
		}, 30, 2, "Test", { DeferGroups = true })

		instance:SetMaxIcons("a", 0)
		instance:FinishGroups()

		local group = instance.Frame._groups.a

		assert(group.maxFrameCountAtCreation == 1, "declared with the budget it was born with")
		assert(group.maxFrameCount == 0, "and closed again straight after")
		assert(#group.buttons > 0, "so it has buttons to open with later")
	end)

	-- For a category the player switched on after the display was built. Nothing frees a display,
	-- so the alternative is a row that stays wrong until a reload.
	fw.it("takes a group added after it was built, and paces it like the rest", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
		}, 30, 2, "Test", { DeferGroups = true })

		instance:FinishGroups()

		assert(instance:AddPendingGroup({ Key = "b", FilterString = "HELPFUL|IMPORTANT", MaxIcons = 3 }),
			"the group was taken")
		assert(instance:HasGroup("b"), "and the display knows it carries it")
		assert(instance.Frame._groups.b == nil, "nothing is declared until the caller paces it")

		assert(instance:AddNextGroup(), "which is the same walk a deferred build takes")
		assert(instance.Frame._groups.b.maxFrameCount == 3, "declared with its own budget")

		assert(not instance:AddPendingGroup({ Key = "b", FilterString = "HELPFUL", MaxIcons = 1 }),
			"a key the display already carries is refused")
	end)

	fw.it("FinishGroups is what a caller runs before anything is shown on it", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "a", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
			{ Key = "b", FilterString = "HELPFUL|IMPORTANT", MaxIcons = 5 },
		}, 30, 2, "Test", { DeferGroups = true })

		instance:FinishGroups()

		assert(instance.Frame:HasAuraGroup("a") and instance.Frame:HasAuraGroup("b"),
			"both groups declared")

		-- Repeatable: whoever takes a display cannot know how far the walk got.
		instance:FinishGroups()
		assert(#instance.Buttons == BATCH * 2, "a second pass declared them again")
	end)
end)

fw.describe("AuraContainerDisplay - deferred restyle", function()
	fw.before_each(acm.reset)

	---Puts an instance into the "styled, then a change was skipped while restricted" state.
	local function newPendingInstance()
		local instance = newInstance()
		instance:SetStyle({ Glow = false })

		acm.restricted = true
		instance:SetStyle({ Glow = true })
		acm.restricted = false

		assert(instance.RestylePending, "precondition: restyle is pending")
		return instance, totalSetSizeCalls(instance)
	end

	fw.it("settles a pending restyle when combat ends", function()
		-- Without this the buttons keep the old style for the rest of the fight: nothing else
		-- calls SetStyle again, and the container-level layout has already taken the new size.
		local instance, styled = newPendingInstance()

		displayEvents:TriggerEvent("PLAYER_REGEN_ENABLED")

		assert(not instance.RestylePending, "pending flag cleared")
		assert(totalSetSizeCalls(instance) > styled, "buttons restyled once the restriction lifted")
	end)

	fw.it("does not restyle while the restriction is still in force", function()
		local instance, styled = newPendingInstance()
		acm.restricted = true

		displayEvents:TriggerEvent("PLAYER_REGEN_ENABLED")

		assert(instance.RestylePending, "still pending")
		assert(totalSetSizeCalls(instance) == styled, "no forbidden button calls attempted")
	end)

	fw.it("skips parked (hidden) displays, whose buttons are off screen anyway", function()
		local instance, styled = newPendingInstance()
		instance:Hide()

		displayEvents:TriggerEvent("PLAYER_REGEN_ENABLED")

		assert(instance.RestylePending, "a parked display stays pending")
		assert(totalSetSizeCalls(instance) == styled, "parked display not restyled")
	end)

	fw.it("settles a pending restyle when the display is shown again", function()
		local instance, styled = newPendingInstance()
		instance:Hide()
		displayEvents:TriggerEvent("PLAYER_REGEN_ENABLED")
		assert(totalSetSizeCalls(instance) == styled, "still parked")

		instance:Show()

		assert(not instance.RestylePending, "showing settles the pending restyle")
		assert(totalSetSizeCalls(instance) > styled, "buttons restyled on show")
	end)
end)

fw.describe("AuraContainerDisplay - per-display button options", function()
	fw.before_each(acm.reset)

	local function newOptionInstance(options)
		return display:New(_G.UIParent, "target", {
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 1 },
		}, 30, 0, "Test", options)
	end

	fw.it("Minimal skips the dispel border and the glow frame", function()
		-- Portrait icons take neither, and creating them anyway would cost two frames per button
		-- across every portrait container.
		local instance = newOptionInstance({ Minimal = true })
		local widgets = select(2, next(instance.ButtonWidgets))

		assert(widgets.BorderTextures == nil and widgets.Glow == nil, "no border/glow widgets created")
		-- Styling must not assume they exist.
		local ok, err = pcall(function()
			instance:SetStyle({ ColorByDispelType = true, Glow = true })
		end)
		assert(ok, "styling a minimal display must not error: " .. tostring(err))
	end)

	fw.it("applies the icon crop and mask to every button icon", function()
		local mask = acm.NewFrame("Frame"):CreateMaskTexture()
		mask:SetTexture("tex:shape_mask")
		local instance = newOptionInstance({ IconTexCoord = { 0.1, 0.9, 0.1, 0.9 }, IconMask = mask })
		local button = instance.Buttons[1]
		local icon = button._createdTextures and button._createdTextures[1]
		local cooldown = assert(button._lastArgs.SetDurationCooldown, "the button was given a cooldown")[1]

		assert(icon, "the button created an icon texture")
		assert(icon._lastArgs.SetTexCoord and icon._lastArgs.SetTexCoord[1] == 0.1, "crop applied")
		assert(icon._lastArgs.AddMaskTexture and icon._lastArgs.AddMaskTexture[1] == mask, "mask applied")
		assert(cooldown._lastArgs.SetSwipeTexture[1] == "tex:shape_mask",
			"the swipe wears the mask art, so it is cut to the same shape as the icon")
	end)

	-- The stock portrait frames build their masks from an atlas, which leaves no texture to read.
	fw.it("keeps the round swipe under a mask with no texture of its own", function()
		local mask = acm.NewFrame("Frame"):CreateMaskTexture()
		mask:SetAtlas("CircleMask")
		local instance = newOptionInstance({ IconMask = mask })
		local button = instance.Buttons[1]
		local cooldown = assert(button._lastArgs.SetDurationCooldown, "the button was given a cooldown")[1]

		assert(cooldown._lastArgs.SetSwipeTexture[1] == "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask",
			"an atlas mask falls back to the round portrait swipe rather than leaving a square one")
	end)

	-- The overlays and the border ring both have rounded inner corners, so a square icon under
	-- either leaves its own corners poking out past the art.
	fw.it("trims the icon corners under a ring, whichever draws it", function()
		local instance = newOptionInstance()
		local widgets = select(2, next(instance.ButtonWidgets))

		instance:SetStyle({ Glow = false, Border = false, ColorByDispelType = false })
		assert(widgets.CornersRounded == false, "a bare icon keeps its corners")

		instance:SetStyle({ Glow = true })
		assert(widgets.CornersRounded == true, "the glow trims them")

		instance:SetStyle({ Glow = false, Border = true })
		assert(widgets.CornersRounded == true, "and so does a plain border")

		instance:SetStyle({ Glow = false, Border = false, ColorByDispelType = true })
		assert(widgets.CornersRounded == true, "and the engine's dispel ring")
	end)

	fw.it("draws stock icons whole and square, whatever rings them", function()
		local instance = newOptionInstance({ StockIcons = true })
		local widgets = select(2, next(instance.ButtonWidgets))
		local crop = widgets.Icon._lastArgs.SetTexCoord

		fw.eq(table.concat(crop, ","), "0,1,0,1", "the silver frame in the art stays on")

		instance:SetStyle({ Glow = true, Border = true, ColorByDispelType = true })
		assert(widgets.CornersRounded == false, "a trimmed corner cuts into the silver frame")
	end)

	fw.it("a plain display still builds the border and glow", function()
		local instance = newOptionInstance()
		local widgets = select(2, next(instance.ButtonWidgets))
		assert(widgets.BorderTextures and widgets.Glow, "default displays keep the full chrome")
	end)

	fw.it("Pandemic registers a refresh-window region on every button", function()
		local instance = newOptionInstance({ Pandemic = true })
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		assert(button._calls.AddPandemicRegion == 1, "one region registered per button")
		assert(widgets.Pandemic and widgets.Pandemic.Texture, "the holder carries the halo")
		local halo = widgets.Pandemic.Texture
		-- Off by default, because the engine decides when the holder shows but the halo only draws
		-- for a display that turned the reveal on. Hidden, not just transparent. Alpha alone left
		-- the halo on every icon of every group that had the reveal switched off.
		assert(halo._shown == false, "the halo starts hidden")

		instance:SetStyle({ Pandemic = true })
		assert(halo._shown, "the style toggle reveals it")
		assert(halo._calls.SetTexture == 1, "skinned once out of the glow catalog")
		-- Padded off the button the way a glowing aura's overlay is, so the two read as one cue.
		local share = glowStyles.Specs[glowStyles.DefaultName].PaddingFactor
		assert(halo._lastArgs.SetPoint[4] == 30 * share, "and padded off the button size")

		instance:SetStyle({ Pandemic = false })
		assert(halo._shown == false, "and puts it away again")

		local tint = halo._lastArgs.SetVertexColor
		assert(tint[1] == 1 and tint[2] == 0.1 and tint[3] == 0.1, "unset colour keeps the built-in red")

		instance:SetStyle({ Pandemic = true, PandemicColor = { 0.2, 0.4, 0.8 } })
		tint = halo._lastArgs.SetVertexColor
		assert(tint[1] == 0.2 and tint[2] == 0.4 and tint[3] == 0.8, "the style colour tints it")
	end)

	fw.it("a display without the Pandemic option registers no regions", function()
		local instance = newOptionInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		assert((button._calls.AddPandemicRegion or 0) == 0, "no region registered")
		assert(widgets.Pandemic == nil, "no holder created")
	end)

	fw.it("a group that opts out carries no region while its neighbour does", function()
		local instance = display:New(_G.UIParent, "target", {
			{ Key = "glowing", FilterString = "HELPFUL", MaxIcons = 1, Pandemic = true },
			{ Key = "plain", FilterString = "HELPFUL", MaxIcons = 1, Pandemic = false },
		}, 30, 0, "Test", { Pandemic = true, Style = { Pandemic = true } })

		local glowing, plain

		for button, widgets in pairs(instance.ButtonWidgets) do
			if widgets.Group.Key == "glowing" then
				glowing = button
			else
				plain = button
			end
		end

		assert(glowing and plain, "both groups built a button")
		assert(instance.ButtonWidgets[glowing].Pandemic, "the opted-in group carries the halo")
		assert(glowing._calls.AddPandemicRegion == 1, "and hands the holder to the engine")
		-- The engine drives every region it is handed, so a button that keeps one lights up for
		-- any aura with a refresh window whatever the group was filtered down to.
		assert(instance.ButtonWidgets[plain].Pandemic == nil, "the opted-out group has no holder")
		assert((plain._calls.AddPandemicRegion or 0) == 0, "and registers nothing")
	end)
end)

fw.describe("AuraContainerDisplay - countdown colour by time", function()
	fw.before_each(function()
		acm.reset()
		mockDb.ColorCountdownByTime = nil
	end)

	fw.it("binds the curve-coloured fontstring once per button", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		assert(button._calls.SetDurationText == 1, "duration text bound at creation")
		assert(widgets.DurationText, "the fontstring is kept on the widgets")
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 0, "hidden while the setting is off")
	end)

	fw.it("the global setting swaps the countdown to the coloured text", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]
		local hideCalls = widgets.Cooldown._calls.SetHideCountdownNumbers or 0

		mockDb.ColorCountdownByTime = true
		instance:SetStyle({})

		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 1, "coloured text revealed")
		assert((widgets.Cooldown._calls.SetHideCountdownNumbers or 0) > hideCalls,
			"the cooldown's own numbers were re-driven")

		mockDb.ColorCountdownByTime = nil
		instance:SetStyle({})
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 0, "and hides again when turned off")
	end)

	fw.it("the milliseconds toggle re-binds the text with a fractions formatter", function()
		-- Fractions can only render through the duration-text binding: the cooldown's own
		-- SetCountdownFormatter and SetCountdownMillisecondsThreshold both no-op for 12.1
		-- duration objects.
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]
		assert(button._calls.SetDurationText == 1, "bound once at creation")

		instance:SetStyle({ ShowMilliseconds = true })
		assert(button._calls.SetDurationText == 2, "the toggle re-binds")
		local breakpoints = button._durationTextOptions.textFormatter.breakpoints
		assert(breakpoints[1].format == "%.1f" and breakpoints[1].threshold == 0, "tenths below the threshold")
		assert(breakpoints[2].format == "%d" and breakpoints[2].threshold == 3,
			"whole seconds from the db threshold up")
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 1,
			"the bound text shows even without colour-by-time; nothing else can draw fractions")

		instance:SetStyle({ ShowMilliseconds = true })
		assert(button._calls.SetDurationText == 2, "an unchanged style does not re-bind")

		instance:SetStyle({})
		assert(button._calls.SetDurationText == 3, "turning it off re-binds the plain formatter")
		assert(button._durationTextOptions.textFormatter.breakpoints[1].format == "%d", "back to whole seconds")
		assert(button._durationTextOptions.textFormatter.breakpoints[1].rounding
			== Enum.NumericRuleFormatRounding.Up,
			"rounded up like the cooldown's own numbers: a 6s aura reads 6, and 1 through its last second")
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 0, "and the text hides again")
	end)

	fw.it("milliseconds and colour-by-time combine in one binding", function()
		local instance = newInstance()
		local button = instance.Buttons[1]

		mockDb.ColorCountdownByTime = true
		instance:SetStyle({ ShowMilliseconds = true })
		local options = button._durationTextOptions
		assert(options.textFormatter.breakpoints[1].format == "%.1f", "fractions formatter carried")
		assert(options.textColor ~= nil, "colour curve carried alongside it")

		local ramp = options.textColor.curve

		mockDb.ColorCountdownByTime = nil
		instance:SetStyle({ ShowMilliseconds = true })

		local plain = button._durationTextOptions.textColor

		-- A colour is bound either way round. Leaving it out asks the engine to forget the
		-- binding it is holding, which it does not do, and a bar's countdown stayed coloured
		-- after the setting was turned off.
		assert(plain ~= nil, "the off state binds a colour of its own")
		assert(plain.curve ~= ramp, "and it is not the by-time ramp")
	end)

	fw.it("a deferred restyle applies a milliseconds change once the restriction lifts", function()
		local instance = newInstance()
		local button = instance.Buttons[1]

		acm.restricted = true
		instance:SetStyle({ ShowMilliseconds = true })
		assert(button._calls.SetDurationText == 1, "no re-bind while buttons are forbidden")

		acm.restricted = false
		displayEvents:TriggerEvent("PLAYER_REGEN_ENABLED")
		assert(button._calls.SetDurationText == 2, "re-bound when the deferred restyle runs")
	end)

	fw.it("the coloured text copies the cooldown countdown's font face", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		-- The client's own countdown string comes fonted, which is what there is to copy.
		widgets.Cooldown.MiniAurasFontString = widgets.Cooldown:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		mockDb.ColorCountdownByTime = true
		instance:SetStyle({})

		local args = widgets.DurationText._lastArgs.SetFont
		assert(args and args[1] == "MockFont" and args[2] == 10 and args[3] == "",
			"face, size and flags taken from the countdown fontstring")
	end)
end)

fw.describe("AuraContainerDisplay - Edit Mode preview suppression", function()
	-- Blizzard force-feeds every AuraContainer placeholder auras while Edit Mode is open, with no
	-- opt-out, so hiding the container is the only escape. That makes visibility a two-input state
	-- machine, what the module asked for against whether the preview is running, and getting it
	-- wrong paints fake auras over portraits and nameplates.

	local function setPreview(active)
		displayEvents:TriggerEvent("AURA_DATA_PROVIDER_SWITCH", not active)
	end

	fw.before_each(function()
		acm.reset()
		setPreview(false)
	end)

	fw.it("the preview hides live containers without changing what the module asked for", function()
		local instance = newInstance()
		assert(instance.Frame:IsShown(), "precondition: shown")

		setPreview(true)
		assert(not instance.Frame:IsShown(), "the real frame hides while the preview runs")
		assert(instance:IsShown(), "the module's requested visibility is unchanged")

		setPreview(false)
		assert(instance.Frame:IsShown(), "and comes back when the preview ends")
	end)

	fw.it("a display created during the preview starts hidden", function()
		-- Modules build containers on roster/plate events, which keep firing while Edit Mode is
		-- open. One created then must not miss the suppression.
		setPreview(true)
		local instance = newInstance()
		assert(not instance.Frame:IsShown(), "created hidden while the preview runs")

		setPreview(false)
		assert(instance.Frame:IsShown(), "revealed when the preview ends")
	end)

	fw.it("SetShown during the preview cannot reveal placeholder auras", function()
		local instance = newInstance()
		setPreview(true)

		instance:Hide()
		instance:Show()

		assert(not instance.Frame:IsShown(), "the module's Show must not defeat the suppression")
		assert(instance:IsShown(), "but it is still recorded as the desired state")
	end)

	fw.it("the preview ending restores each display's own visibility", function()
		local shown = newInstance()
		local hidden = newInstance()
		hidden:Hide()

		setPreview(true)
		setPreview(false)

		assert(shown.Frame:IsShown(), "a display the module wanted shown comes back")
		assert(not hidden.Frame:IsShown(), "a display the module had hidden stays hidden")
	end)
end)

fw.describe("AuraFilters - category partitioning", function()
	-- The four category filters must partition the aura space: an aura flagged both BIG_DEFENSIVE
	-- and IMPORTANT is a normal thing, and without the `!` negations it would be drawn once per
	-- matching group on the same display.

	---Evaluates one of our filter strings against a synthetic aura, the way the engine does:
	---tokens combine with AND, `!` negates.
	local function matches(filterString, aura)
		for token in filterString:gmatch("[^|]+") do
			local negated = token:sub(1, 1) == "!"
			local flag = negated and token:sub(2) or token
			local present
			if flag == "HELPFUL" then
				present = aura.Helpful == true
			elseif flag == "HARMFUL" then
				present = aura.Helpful ~= true
			else
				present = aura[flag] == true
			end
			if present == negated then
				return false
			end
		end
		return true
	end

	local CATEGORIES = { "CrowdControl", "BigDefensive", "ExternalDefensive", "Important" }

	local function matchingCategories(aura)
		local hits = {}
		for _, name in ipairs(CATEGORIES) do
			if matches(auraFilters.Filter[name], aura) then
				hits[#hits + 1] = name
			end
		end
		return hits
	end

	local function assertOnly(aura, expected, label)
		local hits = matchingCategories(aura)
		assert(#hits == 1 and hits[1] == expected,
			("[%s] expected only %s, got {%s}"):format(label, expected, table.concat(hits, ", ")))
	end

	fw.it("an aura lands in exactly one category, by priority", function()
		assertOnly({ Helpful = false, CROWD_CONTROL = true }, "CrowdControl", "plain cc")
		assertOnly({ Helpful = true, BIG_DEFENSIVE = true }, "BigDefensive", "plain big defensive")
		assertOnly({ Helpful = true, EXTERNAL_DEFENSIVE = true }, "ExternalDefensive", "plain external")
		assertOnly({ Helpful = true, IMPORTANT = true }, "Important", "plain important")

		-- The overlaps that actually occur in game.
		assertOnly({ Helpful = true, BIG_DEFENSIVE = true, IMPORTANT = true },
			"BigDefensive", "important big defensive")
		assertOnly({ Helpful = true, EXTERNAL_DEFENSIVE = true, IMPORTANT = true },
			"ExternalDefensive", "important external")
		assertOnly({ Helpful = true, BIG_DEFENSIVE = true, EXTERNAL_DEFENSIVE = true, IMPORTANT = true },
			"BigDefensive", "all three flags")
	end)

	fw.it("harmful and helpful never cross over", function()
		assert(#matchingCategories({ Helpful = false, IMPORTANT = true }) == 0,
			"a harmful important is not a helpful category")
		assertOnly({ Helpful = false, CROWD_CONTROL = true, IMPORTANT = true }, "CrowdControl", "cc + important")
		assert(#matchingCategories({ Helpful = true, CROWD_CONTROL = true }) == 0,
			"the cc filter is harmful-only")
	end)

	fw.it("disarm partitions against CC by negation, against the rest by its spell-ID map", function()
		-- Not in the matrix above: the disarm string deliberately matches any non-CC debuff and
		-- relies on its includeSpellIDs map, which a string-level matrix cannot model.
		assert(not matches(auraFilters.Filter.Disarm, { Helpful = false, CROWD_CONTROL = true }),
			"a disarm the game starts flagging as CC must not draw in both groups")
		assert(matches(auraFilters.Filter.Disarm, { Helpful = false }),
			"a plain debuff passes the string; the spell-ID map does the narrowing")
	end)

	fw.it("BuildCategoryGroups hands out a fresh spec list per display", function()
		-- SetMaxIcons mutates group.MaxIcons in place, so a shared list would make one display's
		-- category toggle silently re-budget every other display's.
		local first = auraFilters:BuildCategoryGroups(5)
		local second = auraFilters:BuildCategoryGroups(5)

		assert(first ~= second, "distinct lists")
		assert(first[1] ~= second[1], "distinct group specs")

		first[1].MaxIcons = 0
		assert(second[1].MaxIcons == 5, "mutating one list must not touch the other")
	end)

	fw.it("the built groups are exactly the keys ApplyCategoryBudgets drives", function()
		-- The two halves are written in different files. A key renamed in one and not the other
		-- would silently disable a whole category (SetMaxIcons only warns).
		local instance = display:New(_G.UIParent, "target", auraFilters:BuildCategoryGroups(5), 30, 2, "Test")
		acm.notifications = {}

		auraFilters:ApplyCategoryBudgets(instance, 4, false, true, false, true)

		assert(#acm.notifications == 0, "every budgeted key exists: " .. table.concat(acm.notifications, "; "))
		local groups = instance.Frame._groups
		assert(groups[auraFilters.GroupKey.CrowdControl].maxFrameCount == 0, "cc off")
		assert(groups[auraFilters.GroupKey.Disarm].maxFrameCount == 4,
			"disarm has its own switch (callers gate it on assistability, not on ShowCrowdControl alone)")
		assert(groups[auraFilters.GroupKey.BigDefensive].maxFrameCount == 4, "big defensive on")
		assert(groups[auraFilters.GroupKey.ExternalDefensive].maxFrameCount == 4,
			"the defensives toggle covers BOTH defensive groups")
		assert(groups[auraFilters.GroupKey.Important].maxFrameCount == 0, "important off")
	end)
end)

fw.describe("AuraFilters - canonical filter strings", function()
	fw.before_each(acm.reset)

	fw.it("collapses reordered spellings onto one", function()
		assert(auraFilters:Canonical("HELPFUL|PLAYER") == auraFilters:Canonical("PLAYER|HELPFUL"),
			"token order must not matter")
		assert(auraFilters:Canonical("PLAYER|HELPFUL") == "HELPFUL|PLAYER", "sorted spelling wins")
	end)

	fw.it("sorts a negation by the token it negates and drops duplicates", function()
		assert(auraFilters:Canonical("HELPFUL|IMPORTANT|!BIG_DEFENSIVE|!EXTERNAL_DEFENSIVE")
			== "!BIG_DEFENSIVE|!EXTERNAL_DEFENSIVE|HELPFUL|IMPORTANT", "negations sort by bare name")
		assert(auraFilters:Canonical("HELPFUL|HELPFUL|PLAYER") == "HELPFUL|PLAYER", "duplicates drop out")
	end)

	fw.it("groups are created with the canonical spelling", function()
		local instance = newInstance()

		assert(instance.Frame._groups.cc.filterString == "CROWD_CONTROL|HARMFUL",
			"the engine sees the sorted spelling, whatever the caller wrote")

		instance:SetFilterString("cc", "HARMFUL|CROWD_CONTROL")
		assert(instance.Frame._groups.cc.filterString == "CROWD_CONTROL|HARMFUL",
			"the live setter canonicalises too")
	end)
end)

fw.describe("AuraContainerDisplay - bar buttons", function()
	fw.before_each(acm.reset)

	local function newBarInstance(style)
		style = style or {}
		style.BarWidth = style.BarWidth or 180

		return display:New(_G.UIParent, "target", {
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 1 },
		}, 24, 2, "Test", { Bar = true, Pandemic = true, Style = style })
	end

	fw.it("registers the fill and the name with the engine instead of a cooldown", function()
		-- The whole point of the shape: the bar drains and the name is written by the engine, so
		-- nothing on a bar button needs an aura read any more than an icon does.
		local instance = newBarInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		assert(button._calls.SetDurationBar == 1, "the fill is registered once")
		-- The engine's value grows towards expiry, so the registered fill is the spent part,
		-- eating into the coloured strip from the right. Without that the bar would fill up.
		assert(widgets.Bar._reverseFill, "the spent block grows in from the far end")
		assert(button._calls.SetSpellName == 1, "the name is registered once")
		assert((button._calls.SetDurationCooldown or 0) == 0, "no cooldown widget on a bar")
		assert(widgets.Bar and widgets.Name and widgets.Icon, "the widgets are kept for restyling")
	end)

	fw.it("sizes buttons and the group layout to the bar, not to a square", function()
		local instance = newBarInstance({ BarWidth = 180 })
		local button = instance.Buttons[1]

		assert(button:GetWidth() == 180 and button:GetHeight() == 24, "button takes width x height")
		assert(instance.Frame._groups.cc.layout.elementWidth == 180, "the row is spaced for the width")
		assert(instance.Frame._groups.cc.layout.elementHeight == 24, "and for the height")

		instance:ApplyConfig(30, 2, { BarWidth = 260 })

		assert(button:GetWidth() == 260 and button:GetHeight() == 30, "a restyle resizes both")
		assert(instance.Frame._groups.cc.layout.elementWidth == 260, "and republishes the layout")
	end)

	fw.it("never lets a bar be narrower than it is tall", function()
		-- The icon leads the fill and is squared to the height, so a nonsense width would leave
		-- the fill with negative room rather than just a short bar.
		local instance = newBarInstance({ BarWidth = 4 })

		assert(instance.Buttons[1]:GetWidth() == 24, "clamped up to the height")
	end)

	fw.it("colours the remaining strip with the style colour and tints the border to match", function()
		local instance = newBarInstance({ Border = true, GlowColor = { 1, 0, 0 } })
		local widgets = select(2, next(instance.ButtonWidgets))
		local color = widgets.Strip._lastArgs.SetVertexColor

		assert(color[1] == 1 and color[2] == 0 and color[3] == 0, "the strip takes the group colour")

		local edge = widgets.BorderTextures[1]
		assert(edge._shown, "the border shows when asked for")
		local edgeColor = edge._lastArgs.SetVertexColor
		assert(edgeColor[1] == 1 and edgeColor[2] == 0, "and takes the same colour")
	end)

	fw.it("hands every border edge to the engine for dispel colouring", function()
		-- A bar's border is four flat edges rather than one ring asset, and all four have to be
		-- registered or the outline would be coloured on some sides only.
		local instance = newBarInstance({ ColorByDispelType = true })
		local button = instance.Buttons[1]

		assert(button._calls.AddDispelTypeTexture == 4, "all four edges registered")
	end)

	fw.it("shows the countdown text, which is the only clock a bar has", function()
		local instance = newBarInstance()
		local widgets = select(2, next(instance.ButtonWidgets))

		assert(widgets.DurationText, "the bound duration text exists")
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 1,
			"and is visible without the millisecond or colour options being on")
	end)

	fw.it("builds no glow frame, whatever the style asks for", function()
		-- Every glow in the catalog is art drawn for a square. Stretched around a row three times
		-- as wide as it is tall it reads as a mistake. The editor hides the option to match, so a
		-- group carrying Glow from its icon days must not resurrect one here.
		local instance = newBarInstance({ Glow = true })
		local widgets = select(2, next(instance.ButtonWidgets))

		assert(widgets.Glow == nil, "no glow frame on a bar button")

		local ok, err = pcall(function()
			instance:SetStyle({ BarWidth = 180, Glow = true, ColorByDispelType = true })
		end)

		assert(ok, "styling must not assume a glow exists: " .. tostring(err))
	end)

	fw.it("leaves the pandemic outline hidden until the group asks for it", function()
		-- Same rule as the icon ring: created hidden, because a bar's reveal is four edges around
		-- the whole row and is impossible to miss when it should not be there at all.
		local instance = newBarInstance()
		local widgets = select(2, next(instance.ButtonWidgets))
		local edges = widgets.Pandemic.Textures

		assert(#edges == 4, "the reveal is built from four edges")

		for _, edge in ipairs(edges) do
			assert(edge._shown == false, "every edge starts hidden")
		end

		instance:SetStyle({ BarWidth = 180, Pandemic = true })

		for _, edge in ipairs(edges) do
			assert(edge._shown, "and every edge shows once the reveal is on")
		end
	end)

	fw.it("falls back to icons on a client with no SetDurationBar", function()
		acm.missingButtonMethods.SetDurationBar = true

		local instance = newBarInstance()

		assert(instance.Bar == false, "the display drops back to the icon shape")
		assert(instance.Buttons[1]._calls.SetDurationCooldown == 1, "icon buttons are built instead")

		-- Republished on the next restyle, which is when the cleared flag first reaches it.
		instance:ApplyConfig(26, 2, { BarWidth = 180 })
		assert(instance.Frame._groups.cc.layout.elementWidth == 26, "and the row is spaced square")
	end)
end)

fw.describe("AuraContainerDisplay - refreshing a token whose occupant changed", function()
	fw.it("re-points the container so the engine sees a unit change", function()
		local instance = newInstance()
		local frame = instance.Frame

		assert(frame:GetUnit() == "target", "tracking the token it was built with")

		local shows = frame._calls.Show or 0

		instance:RequestRefresh()

		-- The token string never changes across a target swap, so the container has nothing to
		-- react to unless it is pointed away and back.
		assert(frame:GetUnit() == "target", "and still tracking it afterwards")
		assert((frame._calls.Show or 0) > shows, "the dirty flags were armed by a bounce")
	end)

	fw.it("bounces in combat, which is when targets actually get swapped", function()
		local instance = newInstance()
		local frame = instance.Frame
		local shows = frame._calls.Show or 0

		_G.InCombatLockdown = function() return true end
		instance:RequestRefresh()
		_G.InCombatLockdown = function() return false end

		assert((frame._calls.Show or 0) > shows,
			"an occupant swap has nothing else coming that would settle it")
	end)

	-- The other half of the combat rule. A setter-driven change settles on the unit's next aura
	-- event, which combat has plenty of, so bouncing the frame for one is churn during the busiest
	-- moment there is. Only changes with nothing else coming (an occupant swap, a gate that zeroed
	-- a budget) are marked urgent and go through.
	fw.it("parks a non-urgent bounce in combat until combat ends", function()
		local instance = newInstance()
		local frame = instance.Frame
		local shows = frame._calls.Show or 0

		_G.InCombatLockdown = function()
			return true
		end
		instance:SetMaxIcons("cc", 3)
		_G.InCombatLockdown = function()
			return false
		end

		assert((frame._calls.Show or 0) == shows, "a non-urgent bounce must not flush in combat")

		-- Still pending, so the next flush out of combat takes it.
		instance:SetMaxIcons("cc", 4)

		assert((frame._calls.Show or 0) > shows, "and it settles once combat is over")
	end)

	fw.it("settles a parked bounce once, however many times it was asked for", function()
		-- The pending displays are queued rather than found by walking them all, so a display
		-- parked by combat has to go back on that queue exactly once. Twice and it would bounce
		-- again for a change already settled.
		local instance = newInstance()
		local frame = instance.Frame

		_G.InCombatLockdown = function()
			return true
		end
		instance:SetMaxIcons("cc", 3)
		instance:SetMaxIcons("cc", 4)
		instance:SetMaxIcons("cc", 5)
		_G.InCombatLockdown = function()
			return false
		end

		local shows = frame._calls.Show or 0

		instance:SetMaxIcons("cc", 6)

		assert((frame._calls.Show or 0) == shows + 1, "one bounce, not one per ask")
	end)

	fw.it("bounces before returning when asked to, and only the once", function()
		local instance = newInstance()
		local frame = instance.Frame
		local after = C_Timer.After
		local queued = {}

		C_Timer.After = function(_, callback)
			queued[#queued + 1] = callback
		end

		local shows = frame._calls.Show or 0

		instance:SetMaxIcons("cc", 3, true)
		instance:RequestRefresh(true)

		local atOnce = frame._calls.Show or 0

		for _, callback in ipairs(queued) do
			callback()
		end

		local afterFlush = frame._calls.Show or 0

		instance:SetMaxIcons("cc", 4)
		queued[#queued]()
		C_Timer.After = after

		assert(atOnce == shows + 1, "nothing waited for the next frame")
		assert(afterFlush == atOnce, "and the queued bounce had nothing left to do")
		assert((frame._calls.Show or 0) == atOnce + 1, "a later change still gets its own")
	end)

	fw.it("still settles a change parked in combat after an immediate bounce", function()
		local instance = newInstance()
		local frame = instance.Frame

		_G.InCombatLockdown = function() return true end
		instance:SetMaxIcons("cc", 3)
		instance:RequestRefresh(true)
		instance:SetMaxIcons("cc", 4)
		_G.InCombatLockdown = function() return false end

		local shows = frame._calls.Show or 0

		displayEvents:TriggerEvent("PLAYER_REGEN_ENABLED")
		assert((frame._calls.Show or 0) == shows + 1, "the later change was not lost, or settled twice")

		instance:SetMaxIcons("cc", 5)
		assert((frame._calls.Show or 0) == shows + 2, "and the queue still takes it afterwards")
	end)

	fw.it("leaves an untracked display alone", function()
		local instance = newInstance()

		instance:SetUnit("none")
		instance:RequestRefresh()

		assert(instance.Frame:GetUnit() == "none", "nothing to re-point at")
	end)
end)

fw.describe("AuraContainerDisplay - which countdown is on screen", function()
	fw.it("binds no colour while the native countdown is the one showing", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		mockDb.ColorCountdownByTime = true
		instance:SetStyle({})
		assert(button._durationTextOptions.textColor ~= nil, "coloured while it is the countdown")

		mockDb.ColorCountdownByTime = nil
		instance:SetStyle({})

		-- The cooldown's own numbers take over here, and a colour bound to this fontstring has
		-- the engine draw it over them: two countdowns on one icon.
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 0, "the bound text is hidden")
		assert(button._durationTextOptions.textColor == nil, "so nothing is bound to colour it")
	end)

	fw.it("HideNumbers drops both countdowns but keeps the swipe", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		mockDb.ColorCountdownByTime = true
		instance:SetStyle({ HideNumbers = true })

		assert(widgets.Cooldown._lastArgs.SetHideCountdownNumbers[1] == true, "no native numbers")
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 0, "and no coloured stand-in either")
		assert(widgets.Cooldown._lastArgs.SetDrawSwipe[1] == true, "the swipe is a separate switch")

		mockDb.ColorCountdownByTime = nil
	end)

	fw.it("HideSwipe drops the swipe and leaves the numbers alone", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		instance:SetStyle({ HideSwipe = true })

		assert(widgets.Cooldown._lastArgs.SetDrawSwipe[1] == false, "no swipe")
		assert(widgets.Cooldown._lastArgs.SetHideCountdownNumbers[1] == false, "the numbers stay")

		instance:SetStyle({})
		assert(widgets.Cooldown._lastArgs.SetDrawSwipe[1] == true, "and it comes back when turned off")
	end)

	fw.it("the global DisableNumbers drops both countdowns but keeps the swipe", function()
		local instance = newInstance()
		local button = instance.Buttons[1]
		local widgets = instance.ButtonWidgets[button]

		mockDb.ColorCountdownByTime = true
		mockDb.DisableNumbers = true
		instance:SetStyle({})

		assert(widgets.Cooldown._lastArgs.SetHideCountdownNumbers[1] == true, "no native numbers")
		assert(widgets.DurationText._lastArgs.SetAlpha[1] == 0, "and no coloured stand-in either")
		assert(widgets.Cooldown._lastArgs.SetDrawSwipe[1] == true, "the swipe is a separate switch")

		mockDb.ColorCountdownByTime = nil
		mockDb.DisableNumbers = false
	end)
end)

fw.describe("AuraContainerDisplay - when a container first parses", function()
	fw.it("is not visible until its groups exist", function()
		local shownWhenGroupAdded

		acm.onAddAuraGroup = function(container)
			shownWhenGroupAdded = container:IsShown()
		end

		local instance = newInstance()

		acm.onAddAuraGroup = nil

		-- A container parses as soon as it is visible, and a parse made before the groups carry
		-- their real filters is what stays on screen.
		assert(shownWhenGroupAdded == false, "the container is hidden while its groups are built")
		assert(instance.Frame:IsShown(), "and shown once they exist")
	end)
end)

-- The icon zoom option (Misc panel). The crop is read when a display is configured and baked
-- into each button as it is built, so what this guards is the reading, not the redraw: the
-- panel asks for a reload because pooled buttons keep the crop they were made with.
fw.describe("AuraContainerDisplay - the icon zoom option", function()
	fw.it("crops Blizzard's baked border off by default", function()
		local instance = newInstance()

		assert(instance.IconTexCoord[1] == 0.08, "left edge trimmed")
		assert(instance.IconTexCoord[2] == 0.92, "right edge trimmed")
	end)

	fw.it("hands back the whole icon when the option is off", function()
		mockDb.IconZoom = false

		local instance = newInstance()

		assert(instance.IconTexCoord[1] == 0, "no crop at all")
		assert(instance.IconTexCoord[2] == 1, "the border comes back")

		mockDb.IconZoom = nil
	end)

	fw.it("leaves a display with its own crop alone", function()
		mockDb.IconZoom = false

		local instance = display:New(_G.UIParent, "target", {
			{ Key = "cc", FilterString = "HARMFUL|CROWD_CONTROL", MaxIcons = 5 },
		}, 30, 2, "Test", { IconTexCoord = { 0.2, 0.8, 0.2, 0.8 } })

		assert(instance.IconTexCoord[1] == 0.2, "the portrait's own inset is geometry, not trim")

		mockDb.IconZoom = nil
	end)
end)

fw.describe("AuraContainerDisplay - where the corner stack count sits", function()
	fw.it("puts a fresh button's count flush into the bottom right", function()
		local instance = newInstance()
		local widgets = instance.ButtonWidgets[instance.Buttons[1]]
		local args = widgets.Stacks._lastArgs.SetPoint

		assert(args[1] == "BOTTOMRIGHT" and args[3] == "BOTTOMRIGHT",
			"the count hangs off the button's own corner")
		assert(args[4] == 0 and args[5] == 0, "and sits in it rather than inset off it")
	end)

	fw.it("puts a count back in the same corner after it was centred", function()
		local instance = newInstance()
		local widgets = instance.ButtonWidgets[instance.Buttons[1]]

		instance:SetStyle({ Stacks = true, CenterStacks = true })
		assert(widgets.StacksCentered, "the switch moves it to the middle")

		instance:SetStyle({ Stacks = true, CenterStacks = false })
		local args = widgets.Stacks._lastArgs.SetPoint

		assert(args[1] == "BOTTOMRIGHT" and args[3] == "BOTTOMRIGHT",
			"turning it off returns the count to the corner")
		assert(args[4] == 0 and args[5] == 0, "on the same inset a button is created with")
	end)
end)

fw.describe("AuraContainerDisplay - the icon cover", function()
	fw.before_each(acm.reset)

	fw.it("builds no cover texture for a style that never asks for one", function()
		local instance = newInstance()

		for _, widgets in pairs(instance.ButtonWidgets) do
			assert(widgets.IconCover == nil, "a style without IconAsset costs no texture")
		end
	end)

	fw.it("builds one for a style that does", function()
		local instance = newInstance()

		instance:SetStyle({ IconAsset = 556000 })

		for _, widgets in pairs(instance.ButtonWidgets) do
			assert(widgets.IconCover ~= nil, "every button is covered")
		end
	end)
end)

fw.describe("AuraContainerDisplay - spell-id maps behind the identity gate", function()
	-- A group carrying an includeSpellIDs map on a path the identity gate refuses rejects every
	-- aura, so a category group has to leave its map off wherever the gate would refuse it.
	local categoryIds = addon.Core.AuraCategoryIds
	local CC_ID = next(categoryIds.CC)
	local DEFENSIVE_ID = next(categoryIds.Defensive)
	local DISARM_ID = next(auraFilters.CandidateFilters.Disarm.includeSpellIDs)
	-- An id no curated list carries, standing in for an aura the map exists to keep out.
	local UNLISTED_ID = 1
	local hostile = {}

	local function buildFor(unit, categoryKey)
		local instance = display:New(_G.UIParent, unit, {
			auraFilters:GroupSpec(categoryKey, 5),
		}, 30, 2, "Test")

		return instance, auraFilters.GroupKey[categoryKey]
	end

	local function shows(instance, groupKey, spellId, helpful)
		return acm.passesSpellIdFilters(instance.Frame, groupKey, { spellId = spellId, isHelpful = helpful })
	end

	fw.before_each(function()
		acm.reset()
		wipe(hostile)
		_G.UnitCanAssist = function(_, unit)
			return hostile[unit] ~= true
		end
	end)

	fw.it("shows crowd control on a unit the player can assist", function()
		local instance, key = buildFor("party1", "CrowdControl")

		assert(shows(instance, key, CC_ID, false), "a party member's stun reaches the CC group")
	end)

	fw.it("shows a helpful category on a unit the player cannot assist", function()
		hostile.arena1 = true

		local instance, key = buildFor("arena1", "BigDefensive")

		assert(shows(instance, key, DEFENSIVE_ID, true), "an enemy's defensive reaches the group")
	end)

	fw.it("keeps the map where the gate applies it", function()
		hostile.arena1 = true

		local cc, ccKey = buildFor("arena1", "CrowdControl")
		local defensive, defensiveKey = buildFor("party1", "BigDefensive")

		assert(shows(cc, ccKey, CC_ID, false), "a listed stun on an enemy shows")
		assert(not shows(cc, ccKey, UNLISTED_ID, false), "and an unlisted debuff is kept out")
		assert(shows(defensive, defensiveKey, DEFENSIVE_ID, true), "a listed defensive on a friend shows")
		assert(not shows(defensive, defensiveKey, UNLISTED_ID, true), "and an unlisted buff is kept out")
	end)

	fw.it("moves the map when the tracked unit changes sides", function()
		local instance, key = buildFor("target", "CrowdControl")

		hostile.target = true
		instance:ApplyIdentityGate()

		assert(instance.Frame._groups[key].candidateFilters == auraFilters.CandidateFilters.CrowdControl,
			"the map goes back on once the unit is an enemy")
		assert(not shows(instance, key, UNLISTED_ID, false), "and narrows the group again")

		hostile.target = nil
		instance:SetUnit("target")

		assert(shows(instance, key, CC_ID, false), "and comes off again when it is a friend")
	end)

	fw.it("bounces a side flip through in combat", function()
		local instance = buildFor("target", "CrowdControl")
		local frame = instance.Frame
		local showCount = frame._calls.Show or 0

		hostile.target = true
		_G.InCombatLockdown = function() return true end
		instance:ApplyIdentityGate()
		_G.InCombatLockdown = function() return false end
		hostile.target = nil

		assert((frame._calls.Show or 0) > showCount, "a flip brings no aura event that would settle it")
	end)

	fw.it("leaves the container alone when the side has not changed", function()
		local instance = buildFor("target", "CrowdControl")
		local frame = instance.Frame
		local showCount = frame._calls.Show or 0

		instance:ApplyIdentityGate()

		fw.eq(frame._calls.Show or 0, showCount, "a gate with nothing to move costs no re-parse")
	end)

	fw.it("never swaps out filters a caller supplied", function()
		local own = { includeSpellIDs = { [UNLISTED_ID] = true } }
		local spec = auraFilters:GroupSpec("CrowdControl", 5, { CandidateFilters = own })
		local instance = display:New(_G.UIParent, "party1", { spec }, 30, 2, "Test")
		local key = auraFilters.GroupKey.CrowdControl

		instance:ApplyIdentityGate()

		assert(instance.Frame._groups[key].candidateFilters == own, "the caller's filters stay")
	end)

	fw.it("keeps the disarm map on a friend, where it shows nothing", function()
		local instance, key = buildFor("party1", "Disarm")

		assert(not shows(instance, key, DISARM_ID, false), "the refused map rejects even a disarm")
		assert(not shows(instance, key, UNLISTED_ID, false), "and every other debuff with it")
	end)
end)

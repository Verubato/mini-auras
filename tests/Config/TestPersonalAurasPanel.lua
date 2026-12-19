-- The personal aura options page, built against a db that already has a group in it. The smoke
-- test never lays this page out, and luacheck cannot catch a nil global here because the addon's
-- config suppresses undefined globals so real WoW globals stay quiet.

local fw = require("Framework")
local harness = require("AddonHarness")
local WowMock = require("WowMock")

-- Two curated ids given real names, because the spell picker's suggestions are named by the
-- client rather than by the shipped index, which is what makes them work outside English. The
-- mock names every spell "Spell <id>", so without this the arrow-key tests have nothing to walk.
local ARCANE_TORRENT = 33390
local KIDNEY_SHOT = 408

---Installs those names over the mock's default. Has to sit between the client install and login:
---the install replaces C_Spell, and login is already enough to make the picker build its index.
local function NameFixtureSpells()
	local realGetSpellName = _G.C_Spell.GetSpellName
	local names = {
		[ARCANE_TORRENT] = "Arcane Torrent",
		[KIDNEY_SHOT] = "Arcane Barrage",
	}

	_G.C_Spell.GetSpellName = function(spellId)
		return names[spellId] or realGetSpellName(spellId)
	end
end

---@return table addon
---@return table group
local function LoadWithGroup(spells)
	_G.MiniAurasDB = nil

	-- harness.Run's two halves, so the spell names can be installed in between.
	local context = harness.Load("MiniAuras", {})
	NameFixtureSpells()
	context.LoginResult = harness.Login(context)

	local addon = context.Addon
	local db = addon.Framework:GetSavedVars()
	local groups = addon.Modules.PersonalAuras.Groups
	local options = db.Modules.PersonalAuras
	local group = groups:NewGroup(options, "Test Group")

	group.Spells = spells or {}
	groups:Normalise(group)
	options.Groups[1] = group

	return addon, group
end

---Drives the page the way the tab framework does when the tab is selected. The page opens with
---nothing selected, so a group to edit has to be clicked the way a user would.
---@param addon table
---@param group table? The group to select once the page is built.
---@return table content
local function ShowPage(addon, group)
	-- The window and its pages are built on the first ask, which for a player is opening the
	-- options. Nothing exists to drive before that.
	addon.Config:EnsureWindow()

	local content = addon.Config.TabController:GetContent("PersonalAuras")

	fw.not_nil(content, "the personal auras tab exists")

	local onShow = content:GetScript("OnShow")

	fw.not_nil(onShow, "the page rebuilds itself on show")
	onShow(content)

	if group then
		local tile

		for _, frame in ipairs(WowMock.Frames) do
			if frame.GroupId == group.Id then
				tile = frame
			end
		end

		fw.not_nil(tile, "the group has a tile to click")
		tile:GetScript("OnClick")(tile)
	end

	return content
end

---The clickable row the recorder strip built for a spell, found by walking the mock's frame
---registry: the panel keeps them to itself and there is no other way in.
---@param spellId number
---@return table?
local function RecordedRow(spellId)
	for _, frame in ipairs(WowMock.Frames) do
		if frame.SpellId == spellId and frame.GetScript and frame:GetScript("OnClick") then
			return frame
		end
	end

	return nil
end

---The grid tile drawing one group, found the same way.
---@param groupId string
---@return table?
local function TileFor(groupId)
	for _, frame in ipairs(WowMock.Frames) do
		if frame.GroupId == groupId then
			return frame
		end
	end

	return nil
end

---The slider spanning exactly this range, which is how each of the three is told apart without
---the panel handing out references to them.
---@param minimum number
---@param maximum number
---@return table?
local function SliderFor(minimum, maximum)
	for _, frame in ipairs(WowMock.Frames) do
		if frame.GetMinMaxValues then
			local low, high = frame:GetMinMaxValues()

			if low == minimum and high == maximum then
				return frame
			end
		end
	end

	return nil
end

---The appearance tab's two offset boxes, in the order they were built: X first, then Y. They are
---the only edit boxes on the page that span exactly this width.
---@return table? offsetX
---@return table? offsetY
local function OffsetBoxes()
	local found = {}

	for _, frame in ipairs(WowMock.Frames) do
		if frame:IsObjectType("EditBox") and frame:GetWidth() == 70 then
			found[#found + 1] = frame
		end
	end

	return found[1], found[2]
end

---@param box table
---@param text string
local function TypeInto(box, text)
	box:SetText(text)
	box:GetScript("OnEnterPressed")(box)
end

fw.describe("Personal auras page - typing a group's offset", function()
	fw.it("shows the screen position of a group anchored to the screen", function()
		local addon, group = LoadWithGroup({ 45438 })

		group.Position.X = 123
		group.Position.Y = -45

		ShowPage(addon, group)

		local offsetX, offsetY = OffsetBoxes()

		fw.not_nil(offsetX, "the offset X box exists")
		fw.not_nil(offsetY, "the offset Y box exists")
		fw.eq(offsetX:GetText(), "123", "X shows the group's screen position")
		fw.eq(offsetY:GetText(), "-45", "Y shows it too")
	end)

	fw.it("writes what was typed back to the screen position", function()
		local addon, group = LoadWithGroup({ 45438 })

		ShowPage(addon, group)

		local offsetX, offsetY = OffsetBoxes()

		TypeInto(offsetX, "-200")
		TypeInto(offsetY, "80")

		fw.eq(group.Position.X, -200, "X was written to the group")
		fw.eq(group.Position.Y, 80, "and so was Y")
	end)

	-- The same two boxes drive a different pair of fields, because a nameplate group is placed by
	-- an offset from the plate rather than a point on the screen.
	fw.it("writes to the frame offset for a group anchored to nameplates", function()
		local addon, group = LoadWithGroup({ 118 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Unit = "nameplate"
		group.AuraType = "HARMFUL"
		groups:Normalise(group)

		ShowPage(addon, group)

		local offsetX = OffsetBoxes()

		TypeInto(offsetX, "35")

		fw.eq(group.Offset.X, 35, "the plate offset took the value")
		fw.eq(group.Position.X, 0, "the screen position was left alone")
	end)

	fw.it("keeps the old value when the text is not a number", function()
		local addon, group = LoadWithGroup({ 45438 })

		group.Position.X = 60

		ShowPage(addon, group)

		local offsetX = OffsetBoxes()

		TypeInto(offsetX, "-")

		fw.eq(group.Position.X, 60, "garbage does not move the group")
		fw.eq(offsetX:GetText(), "60", "and the box snaps back to it")
	end)
end)

fw.describe("Personal auras page - typing a group's duration limit", function()
	---The only edit box on the page labelled as the limit, found by the point its label gives it.
	---@return table?
	local function DurationBox()
		for _, frame in ipairs(WowMock.Frames) do
			if frame:IsObjectType("EditBox") then
				local _, label = frame:GetPoint(1)

				if type(label) == "table" and label.GetText and label:GetText() == "Max duration (sec)" then
					return frame
				end
			end
		end

		return nil
	end

	---Types the way the client reports it, with no enter.
	---@param box table
	---@param text string
	local function TypeLimit(box, text)
		box:SetText(text)
		box:GetScript("OnTextChanged")(box, true)
	end

	fw.it("shows the group's limit, writes a new one, and clears it when emptied", function()
		local addon, group = LoadWithGroup({ 45438 })

		group.MaxDuration = 30
		ShowPage(addon, group)

		local box = assert(DurationBox(), "the limit has a box")

		fw.eq(box:GetText(), "30", "it shows the stored limit")

		TypeLimit(box, "60")
		fw.eq(group.MaxDuration, 60, "what was typed reaches the group")

		TypeLimit(box, "")
		box:GetScript("OnEnterPressed")(box)
		fw.eq(group.MaxDuration, 0, "an empty box is no limit")
		fw.eq(box:GetText(), "0", "and the box says so")
	end)

	fw.it("keeps a limit typed without enter on the group it was typed for", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups
		local options = addon.Framework:GetSavedVars().Modules.PersonalAuras
		local other = groups:Normalise(groups:NewGroup(options, "Other"))

		options.Groups[2] = other
		ShowPage(addon, group)

		local box = assert(DurationBox(), "the limit has a box")

		TypeLimit(box, "60")
		-- The order the client can run them in: the selection moves, then the old focus drops.
		addon.Config.PersonalAurasUI.SelectedId = other.Id
		box:GetScript("OnEditFocusLost")(box)

		fw.eq(group.MaxDuration, 60, "the first group keeps what was typed")
		fw.eq(other.MaxDuration, 0, "and the second is left alone")
	end)
end)

fw.describe("Personal auras page - controls inside a tab", function()
	-- Every control registers for refresh against its parent, so the ones inside a tab are on
	-- the tab's list, not the editor's. Refreshing only the editor left them showing the values
	-- they were built with, which is the state before any group existed.
	fw.it("shows the selected group's values on the appearance sliders", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Size = 64
		group.Icons.Spacing = 9
		groups:Normalise(group)

		ShowPage(addon, group)

		local iconSize = SliderFor(groups.MinIconSize, groups.MaxIconSize)
		local spacing = SliderFor(0, 50)

		fw.not_nil(spacing, "the icon padding slider exists")
		fw.eq(spacing:GetValue(), 9, "padding shows the group's value")

		fw.not_nil(iconSize, "the icon size slider exists")
		fw.eq(iconSize:GetValue(), 64, "icon size shows the group's value")
	end)
end)

fw.describe("Personal auras page - the aura recorder", function()
	fw.it("adds the spell when a recorded aura is clicked", function()
		local addon, group = LoadWithGroup({})
		local recorder = addon.Modules.PersonalAuras.Recorder
		local spellId = 45438

		ShowPage(addon, group)

		recorder:Start()
		WowMock.FireEvent("UNIT_AURA", "player", { addedAuras = { { spellId = spellId } } })
		ShowPage(addon, group)

		local row = RecordedRow(spellId)

		fw.not_nil(row, "the recorded aura has a row to click")

		row:GetScript("OnClick")(row)

		fw.eq(#group.Spells, 1, "clicking it added the spell")
		fw.eq(group.Spells[1], spellId, "and it is the one that was clicked")
		fw.truthy(not recorder:IsRecording(), "picking one stops the recording")
	end)
end)

fw.describe("Personal auras page - a group saved by an older version", function()
	-- Config:Init builds this page before any module's Init, so NormaliseGroups has not run yet.
	-- A group stored before the filter settings existed therefore reaches the page with no
	-- Filters, Candidates or Exclude table at all, and the page indexes all three directly.
	fw.it("lays out a group that predates the filter settings", function()
		local addon = LoadWithGroup({ 45438 })
		local options = addon.Framework:GetSavedVars().Modules.PersonalAuras
		local group = options.Groups[1]

		group.Filters = nil
		group.Candidates = nil
		group.TrackingMode = nil
		group.Caster = nil
		group.Sort = nil

		ShowPage(addon, group)

		fw.eq(type(group.Filters), "table", "the page filled the missing tables in")
		fw.eq(type(group.Candidates), "table", "including the aura flags")
	end)

	fw.it("lays out a second, unselected group that is also missing them", function()
		-- Only the selected group goes through the editor, so the grid tiles have to be safe too.
		local addon = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups
		local options = addon.Framework:GetSavedVars().Modules.PersonalAuras
		local second = groups:NewGroup(options, "Older")

		options.Groups[2] = second
		second.Filters = nil
		second.Candidates = nil

		ShowPage(addon)

		fw.eq(type(second.Filters), "table", "the unselected group was filled in as well")
	end)
end)

fw.describe("Personal auras page - the two tracking modes", function()
	---Every tri-state button the components grid built, found by the marker only they carry.
	---@return table[]
	local function ComponentButtons(groups)
		local wanted = {}

		for _, key in ipairs(groups.FilterComponents) do
			wanted[key] = true
		end

		local found = {}

		for _, frame in ipairs(WowMock.Frames) do
			if frame.StateKey and wanted[frame.StateKey] then
				found[#found + 1] = frame
			end
		end

		return found
	end

	---@param buttons table[]
	---@return number
	local function ShownCount(buttons)
		local count = 0

		for _, button in ipairs(buttons) do
			if button:IsShown() then
				count = count + 1
			end
		end

		return count
	end

	-- The buttons are anchored to their row but parented to the panel, so collapsing the row to a
	-- pixel leaves all nine drawn on top of the message and the spell list underneath.
	fw.it("hides the filter components while the group tracks spell ids", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.TrackingMode = groups.TrackingMode.Spells
		groups:Normalise(group)
		ShowPage(addon, group)

		local buttons = ComponentButtons(groups)

		fw.truthy(#buttons > 0, "the grid was built")
		fw.eq(ShownCount(buttons), 0, "none of the component buttons are on screen")
	end)

	fw.it("shows them again once the group tracks by filter", function()
		local addon, group = LoadWithGroup({})
		local groups = addon.Modules.PersonalAuras.Groups

		group.TrackingMode = groups.TrackingMode.Filters
		groups:Normalise(group)
		ShowPage(addon, group)

		fw.eq(ShownCount(ComponentButtons(groups)), #groups.FilterComponents,
			"every component is offered")
	end)
end)

---The spell picker's edit box, found through its accept callback and arrow-key script.
---@return table?
local function Picker()
	for _, frame in ipairs(WowMock.Frames) do
		if frame.OnAccept and frame:GetScript("OnArrowPressed") then
			return frame
		end
	end

	return nil
end

---@param box table
---@param query string
local function Type(box, query)
	box:SetText(query)
	box:GetScript("OnTextChanged")(box, true)
end

fw.describe("Personal auras page - walking the suggestions with the arrow keys", function()
	fw.it("adds the highlighted suggestion rather than the best match", function()
		local addon, group = LoadWithGroup({})

		ShowPage(addon, group)

		local box = Picker()

		fw.not_nil(box, "the spell picker exists")

		Type(box, "arcane")

		local first = addon.Core.SpellSearch:Search("arcane", 8)[1]
		local second = addon.Core.SpellSearch:Search("arcane", 8)[2]

		fw.not_nil(second, "the query offers more than one suggestion")

		-- Down twice lands on the second, which is not what Enter would have taken on its own.
		box:GetScript("OnArrowPressed")(box, "DOWN")
		box:GetScript("OnArrowPressed")(box, "DOWN")
		box:GetScript("OnEnterPressed")(box)

		fw.eq(group.Spells[1], second.Id, "the second suggestion was added")
		fw.truthy(second.Id ~= first.Id, "and it really was not the best match")
	end)

	fw.it("wraps from the top of the list round to the bottom", function()
		local addon, group = LoadWithGroup({})

		ShowPage(addon, group)

		local box = Picker()
		local results = addon.Core.SpellSearch:Search("arcane", 8)

		Type(box, "arcane")

		-- Up from nothing enters the list at the last row.
		box:GetScript("OnArrowPressed")(box, "UP")
		box:GetScript("OnEnterPressed")(box)

		fw.eq(group.Spells[1], results[#results].Id, "the last suggestion was added")
	end)

	fw.it("falls back to the best match when the arrows were never used", function()
		local addon, group = LoadWithGroup({})

		ShowPage(addon, group)

		local box = Picker()

		Type(box, "arcane")
		box:GetScript("OnEnterPressed")(box)

		fw.eq(group.Spells[1], addon.Core.SpellSearch:Search("arcane", 1)[1].Id,
			"Enter alone still takes the top suggestion")
	end)

	fw.it("forgets where the arrows were once the query changes", function()
		local addon, group = LoadWithGroup({})

		ShowPage(addon, group)

		local box = Picker()

		Type(box, "arcane")
		box:GetScript("OnArrowPressed")(box, "DOWN")
		box:GetScript("OnArrowPressed")(box, "DOWN")

		-- A new query rebuilds the list, so the old position means nothing.
		Type(box, "arcane t")
		box:GetScript("OnEnterPressed")(box)

		fw.eq(group.Spells[1], addon.Core.SpellSearch:Search("arcane t", 1)[1].Id,
			"Enter took the new best match, not the old second row")
	end)
end)

fw.describe("Personal auras page - typing a spell id directly", function()
	fw.it("tracks a typed id the client cannot even name", function()
		local addon, group = LoadWithGroup({})
		local realGetSpellName = _G.C_Spell.GetSpellName
		-- Past anything the shipped index carries, and nameless on top of that, so no suggestion
		-- can be offered for it at all.
		local unknown = 9999999

		_G.C_Spell.GetSpellName = function(spellId)
			if spellId == unknown then
				return nil
			end

			return realGetSpellName(spellId)
		end

		ShowPage(addon, group)

		local box = Picker()

		fw.not_nil(box, "the spell picker exists")

		Type(box, tostring(unknown))
		box:GetScript("OnEnterPressed")(box)

		_G.C_Spell.GetSpellName = realGetSpellName

		fw.eq(group.Spells[1], unknown, "the id was taken as typed")
	end)
end)

fw.describe("Personal auras page - selecting and deselecting", function()
	---@param addon table
	---@return boolean
	local function EditorShown(addon)
		-- The editor is the frame the tab strip lives on, found through one of its tab panels.
		for _, frame in ipairs(WowMock.Frames) do
			if frame.SelectTab then
				return frame:IsShown()
			end
		end

		return false
	end

	fw.it("opens with nothing selected, so the settings are put away", function()
		local addon = LoadWithGroup({ 45438 })

		ShowPage(addon)

		fw.truthy(not EditorShown(addon), "no group is selected until one is clicked")
	end)

	fw.it("shows the settings once a group is clicked", function()
		local addon, group = LoadWithGroup({ 45438 })

		ShowPage(addon, group)

		fw.truthy(EditorShown(addon), "clicking a tile opens its settings")
	end)

	fw.it("puts them away again when the space around the tiles is clicked", function()
		local addon, group = LoadWithGroup({ 45438 })

		ShowPage(addon, group)

		local background = _G["MiniAurasPersonalAuraGrid"]

		fw.not_nil(background, "the grid takes the clicks its tiles do not")
		background:GetScript("OnClick")(background)

		fw.truthy(not EditorShown(addon), "the settings are hidden again")
	end)
end)

fw.describe("Personal auras page - reordering the grid", function()
	-- Two tiles in a row, laid out the way the grid does it: 56 wide, 12 apart. The mock gives
	-- every frame the same rect, so the drop hit test needs real ones to mean anything.
	local TILE, GAP = 56, 12

	---@param tile table
	---@param slot number Zero based position in the row.
	local function PlaceTile(tile, slot)
		local left = slot * (TILE + GAP)

		tile.GetLeft = function() return left end
		tile.GetRight = function() return left + TILE end
		tile.GetBottom = function() return 0 end
		tile.GetTop = function() return TILE end
	end

	local realCursorPosition = _G.GetCursorPosition

	---@param x number
	local function PutCursorAt(x)
		_G.GetCursorPosition = function() return x, TILE / 2 end
	end

	---@return table addon
	---@return table options
	---@return table second
	local function TwoGroups()
		local addon = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups
		local options = addon.Framework:GetSavedVars().Modules.PersonalAuras
		local second = groups:NewGroup(options, "Second")

		second.Spells = { 118 }
		groups:Normalise(second)
		options.Groups[2] = second

		ShowPage(addon)

		return addon, options, second
	end

	---@param dragged table
	local function Drag(dragged)
		dragged:GetScript("OnDragStart")(dragged)
		-- The ghost and the drop bar are built on the first frame of the drag, not up front.
		dragged:GetScript("OnUpdate")(dragged)
		dragged:GetScript("OnDragStop")(dragged)

		_G.GetCursorPosition = realCursorPosition
	end

	-- The tiles carry the id of the group they draw, and the drop handler reads it off both the
	-- dragged tile and the one under the cursor. It was never assigned, so every drop was a no-op.
	fw.it("moves a group when its tile is dropped on another", function()
		local _, options, second = TwoGroups()
		local first, last = TileFor(options.Groups[1].Id), TileFor(second.Id)

		fw.not_nil(first, "the first group has a tile")
		fw.not_nil(last, "the second group has a tile")

		PlaceTile(first, 0)
		PlaceTile(last, 1)
		PutCursorAt(TILE / 2)

		Drag(last)

		fw.eq(options.Groups[1].Id, second.Id, "the dragged group took the first slot")
	end)

	-- The gap between two tiles is 12 wide. Requiring a direct hit meant a drop landing there did
	-- nothing, so the group had to be dropped exactly on top of its neighbour.
	fw.it("moves a group dropped in the gap between two tiles", function()
		local _, options, second = TwoGroups()
		local first, last = TileFor(options.Groups[1].Id), TileFor(second.Id)

		PlaceTile(first, 0)
		PlaceTile(last, 1)
		PutCursorAt(TILE + GAP / 2)

		Drag(last)

		fw.eq(options.Groups[1].Id, second.Id, "the nearest tile took the drop")
	end)

	fw.it("leaves the order alone when the drop is nowhere near the grid", function()
		local _, options, second = TwoGroups()
		local first, last = TileFor(options.Groups[1].Id), TileFor(second.Id)
		local before = options.Groups[1].Id

		PlaceTile(first, 0)
		PlaceTile(last, 1)
		PutCursorAt(2000)

		Drag(last)

		fw.eq(options.Groups[1].Id, before, "a drop off the grid is not a reorder")
	end)
end)

---Any font string on the page whose text holds this fragment, found by walking the mock's frame
---registry: the editor keeps its labels to itself.
---@param fragment string
---@return table?
local function FontStringSaying(fragment)
	for _, frame in ipairs(WowMock.Frames) do
		for index = 1, frame:GetNumRegions() do
			local region = select(index, frame:GetRegions())
			local text = region and region.GetText and region:GetText()

			if text and text:find(fragment, 1, true) then
				return region
			end
		end
	end

	return nil
end

---The editor's tab buttons, keyed the way the strip keys them.
---@return table<string, table>
local function EditorTabs()
	local found = {}

	for _, frame in ipairs(WowMock.Frames) do
		if frame.Key and frame.Underline then
			found[frame.Key] = frame
		end
	end

	return found
end

fw.describe("Personal auras page - tabs a group cannot use", function()
	fw.it("hides the three display tabs for a sound-only group", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.SoundOnly
		groups:Normalise(group)

		ShowPage(addon, group)

		local tabs = EditorTabs()

		fw.truthy(tabs.trigger:IsShown(), "the trigger tab stays, and carries the way back out")
		fw.truthy(tabs.sounds:IsShown(), "so do the sounds it is there for")
		fw.falsy(tabs.filters:IsShown(), "the filters reach nothing a sound-only group has")
		fw.falsy(tabs.appearance:IsShown(), "nor does the appearance tab")
		fw.falsy(tabs.layout:IsShown(), "nor the layout one")
	end)

	fw.it("closes the gap the hidden tabs leave", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.SoundOnly
		groups:Normalise(group)

		ShowPage(addon, group)

		local tabs = EditorTabs()
		local _, _, _, triggerX = tabs.trigger:GetPoint(1)
		local _, _, _, soundsX = tabs.sounds:GetPoint(1)

		fw.eq(soundsX - triggerX, 124, "sounds sits in the second slot, not the fifth")
	end)

	fw.it("puts them all back for a group that draws icons", function()
		local addon, group = LoadWithGroup({ 45438 })

		ShowPage(addon, group)

		local tabs = EditorTabs()

		for _, key in ipairs({ "trigger", "filters", "appearance", "layout", "sounds" }) do
			fw.truthy(tabs[key]:IsShown(), key .. " is on the strip")
		end
	end)
end)

fw.describe("Personal auras page - sounds the filters cannot reach", function()
	fw.it("says so for a group that only wants its own casts", function()
		local addon, group = LoadWithGroup({ 45438 })

		group.Caster = addon.Modules.PersonalAuras.Groups.Caster.Mine
		group.Sound.Applied = "Sonar"

		ShowPage(addon, group)

		fw.not_nil(FontStringSaying("Sounds ignore the filters"), "the caveat is on the page")
	end)

	fw.it("says nothing for a group whose sound already matches its filters", function()
		local addon, group = LoadWithGroup({ 45438 })

		group.Sound.Applied = "Sonar"

		ShowPage(addon, group)

		fw.is_nil(FontStringSaying("Sounds ignore the filters"), "nothing narrows this one")
	end)
end)

fw.describe("Personal auras page - with a group configured", function()
	fw.it("lays the page out without touching anything that is not there", function()
		local addon = LoadWithGroup({ 45438, 118 })

		ShowPage(addon)
	end)

	fw.it("opens the editor for a group with no spells yet", function()
		-- The state a group is in for the first few seconds of its life, which is also the one
		-- that shows the "add at least one spell" message.
		local addon = LoadWithGroup({})

		ShowPage(addon)
	end)

	fw.it("survives a group pointed at nameplates", function()
		local addon, group = LoadWithGroup({ 118 })

		group.Unit = "nameplate"
		group.AuraType = "HARMFUL"
		addon.Modules.PersonalAuras.Groups:Normalise(group)

		ShowPage(addon)
	end)

	fw.it("lays out every display shape", function()
		-- The appearance tab collapses and reinstates a row per shape, so the page has to be
		-- measurable for each of them, including the sound-only one that empties it entirely.
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		local shapes = {
			groups.DisplayStyle.Bars,
			groups.DisplayStyle.Icons,
			groups.DisplayStyle.Texture,
			groups.DisplayStyle.TextOnly,
			groups.DisplayStyle.SoundOnly,
		}

		for _, shape in ipairs(shapes) do
			group.Icons.Display = shape
			groups:Normalise(group)
			ShowPage(addon)
		end
	end)

	fw.it("survives every unit the dropdown offers", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		for _, unit in ipairs(groups.Units) do
			group.Unit = unit
			groups:Normalise(group)
			ShowPage(addon)
		end
	end)
end)

---@param frame table
---@param ancestor table
---@return boolean
local function DescendsFrom(frame, ancestor)
	local parent = frame:GetParent()

	while parent do
		if parent == ancestor then
			return true
		end

		parent = parent:GetParent()
	end

	return false
end

---The checkbox on this page carrying this caption.
---Check buttons only, because a swatch caption beside a switch carries the same words.
---Under the page, because every other panel is built too.
---The stock art pads the caption with a leading space, so the match is on a fragment.
---@param page table
---@param label string
---@return table?
local function CheckboxLabelled(page, label)
	for _, frame in ipairs(WowMock.Frames) do
		if frame:GetObjectType() == "CheckButton" and DescendsFrom(frame, page) then
			for index = 1, frame:GetNumRegions() do
				local region = select(index, frame:GetRegions())
				local text = region and region.GetText and region:GetText()

				if text and text:find(label, 1, true) then
					return frame
				end
			end
		end
	end

	return nil
end

---The dropdown sitting under this caption. The editor builds each caption itself and hangs it off
---the control, which is the only thing telling the row's dropdowns apart.
---@param label string
---@return table?
local function DropdownLabelled(label)
	for _, frame in ipairs(WowMock.Frames) do
		local caption = frame.MiniLabel

		if caption and caption.GetText and caption:GetText() == label then
			return frame
		end
	end

	return nil
end

---A stand-in menu description that reports every checkbox the generator builds, along with the
---caption of the submenu holding it and the control handed back for it. The control records
---whether SetSelectionIgnored was called on it, checkable once the whole menu has been built.
---@param onCheckbox fun(text: string, isSelected: fun(value: any): boolean, onClick: fun(value: any), value: any, class: string?, control: table)
---@param class string? The submenu's caption, nil at the root.
---@return table
local function MenuNode(onCheckbox, class)
	local node = {}

	function node.CreateCheckbox(_, text, isSelected, onClick, value)
		local control = { SelectionIgnored = false }

		function control:SetSelectionIgnored()
			self.SelectionIgnored = true
		end

		onCheckbox(text, isSelected, onClick, value, class, control)

		return control
	end

	function node.CreateButton(_, text)
		return MenuNode(onCheckbox, text)
	end

	node.CreateTitle = function() end
	node.CreateDivider = function() end

	return node
end

---The rows an open spec menu would draw, read by running the dropdown's own generator.
---@param dropdown table
---@return table[] rows Each { Value, Text, Class, Selected }, in menu order.
local function SpecRows(dropdown)
	local rows = {}

	dropdown.__menuGenerator(dropdown, MenuNode(function(text, isSelected, _, value, class)
		rows[#rows + 1] = {
			Value = value,
			Text = text,
			Class = class,
			Selected = isSelected(value) == true,
		}
	end))

	return rows
end

---Ticks or unticks one row the way a click on it would.
---@param dropdown table
---@param value any
local function ClickSpec(dropdown, value)
	dropdown.__menuGenerator(dropdown, MenuNode(function(_, _, onClick, rowValue)
		if rowValue == value then
			onClick(rowValue)
		end
	end))
end

---The raw isSelected closures from one run of the menu generator, keyed by row value. Unlike
---SpecRows, this does not call them, so a test can call one again later and see whether it was
---reading a snapshot or the live state.
---@param dropdown table
---@return table<any, fun(value: any): boolean>
local function SpecSelectors(dropdown)
	local selectors = {}

	dropdown.__menuGenerator(dropdown, MenuNode(function(_, isSelected, _, value)
		selectors[value] = isSelected
	end))

	return selectors
end

---Every spec row's control, collected across the whole menu build so a call a row makes on it
---afterward (such as SetSelectionIgnored) can be checked once building is done.
---@param dropdown table
---@return table[] controls
local function SpecControls(dropdown)
	local controls = {}

	dropdown.__menuGenerator(dropdown, MenuNode(function(_, _, _, _, _, control)
		controls[#controls + 1] = control
	end))

	return controls
end

fw.describe("Personal auras page - naming where a sound came from", function()
	fw.it("names the addon a sound came from in the trigger's dropdown", function()
		local addon, group = LoadWithGroup({ 45438 })

		group.Sound.Applied = "Sonar"

		ShowPage(addon, group)

		local dropdown = DropdownLabelled("When applied")

		fw.not_nil(dropdown, "the sounds tab offers a dropdown per trigger")
		fw.eq(dropdown:GetText(), "Sonar |cff888888(MiniAuras)|r",
			"the reported bug was that rows sharing a name cannot be told apart")
	end)
end)

fw.describe("Personal auras page - a group drawing text only", function()
	fw.it("names the shape in the display dropdown", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.TextOnly
		groups:Normalise(group)

		ShowPage(addon, group)

		local dropdown = DropdownLabelled("Display")

		fw.not_nil(dropdown, "the display dropdown is on the page")
		fw.eq(dropdown:GetText(), "Text only", "and it reads back the shape the group is on")
	end)

	fw.it("puts away the switches this shape cannot use", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.TextOnly
		groups:Normalise(group)

		local page = ShowPage(addon, group)

		local gone = {
			"Reverse swipe", "Show swipe", "Show numbers", "Centre stacks", "Custom icon",
		}

		for _, label in ipairs(gone) do
			local check = CheckboxLabelled(page, label)

			fw.not_nil(check, label .. " is built")
			fw.falsy(check:IsShown(), label .. " is put away for a text-only group")
		end

		fw.truthy(CheckboxLabelled(page, "Show border"):IsShown(), "the border switch stays")
		fw.truthy(CheckboxLabelled(page, "Show tooltips"):IsShown(), "and so does the tooltip one")
	end)
end)

fw.describe("Personal auras page - laying out the appearance switches", function()
	fw.it("gives every switch on an icon group a slot of its own", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)

		local labels = {
			"Glow icons", "Show border", "Dispel colours", "Reverse swipe", "Show swipe",
			"Show numbers", "Centre stacks", "Show tooltips", "Custom icon", "Pandemic",
			"Milliseconds", "Colour text",
		}
		local taken = {}

		for _, label in ipairs(labels) do
			local check = CheckboxLabelled(page, label)

			fw.not_nil(check, label .. " is built")
			fw.truthy(check:IsShown(), label .. " is shown for an icon group")

			-- The anchor the flow sets, so a switch landing where another already sits is caught
			-- here rather than on screen.
			local _, row, _, offsetX = check:GetPoint(1)
			local slot = tostring(row) .. " at " .. tostring(offsetX)

			fw.is_nil(taken[slot], label .. " draws on top of " .. tostring(taken[slot]))
			taken[slot] = label
		end
	end)
end)

fw.describe("Personal auras page - the cooldown swipe switch", function()
	fw.it("reads the group it is editing and writes the key that group draws from", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)
		local switch = CheckboxLabelled(page, "Show swipe")

		fw.not_nil(switch, "the switch is on the appearance tab")
		assert(group.Icons.EnableSwipe == true, "a group ships with its swipe drawn")
		fw.eq(switch:GetChecked(), true, "so the switch paints ticked")

		switch:GetScript("OnClick")(switch)

		assert(group.Icons.EnableSwipe == false, "unticking it drops the swipe")
		fw.eq(switch:GetChecked(), false, "and the switch repaints from what it wrote")
	end)
end)

fw.describe("Personal auras page - the countdown numbers switch", function()
	fw.it("reads the group it is editing and writes the key that group draws from", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)
		local switch = CheckboxLabelled(page, "Show numbers")

		fw.not_nil(switch, "the switch is on the appearance tab")
		assert(group.Icons.EnableNumbers == true, "a group ships counting down")
		fw.eq(switch:GetChecked(), true, "so the switch paints ticked")

		switch:GetScript("OnClick")(switch)

		assert(group.Icons.EnableNumbers == false, "unticking it drops the countdown")
		fw.eq(switch:GetChecked(), false, "and the switch repaints from what it wrote")
	end)
end)

fw.describe("Personal auras page - the dispel colours switch", function()
	fw.it("sits one column to the right of the border switch", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)

		-- Two switches known to be neighbours, so the flow's column width is read off the page.
		local _, _, _, glowX = CheckboxLabelled(page, "Glow icons"):GetPoint(1)
		local border = CheckboxLabelled(page, "Show border")
		local _, _, _, columnWidth = border:GetPoint(1)
		columnWidth = columnWidth - glowX

		local dispel = CheckboxLabelled(page, "Dispel colours")

		fw.not_nil(dispel, "the dispel colours switch is on the appearance tab")
		fw.truthy(dispel:IsShown(), "and it is shown for an icon group")

		local _, borderRow, _, borderX = border:GetPoint(1)
		local _, dispelRow, _, dispelX = dispel:GetPoint(1)

		fw.eq(dispelRow, borderRow, "both sit on the same row of the flow")
		fw.eq(dispelX - borderX, columnWidth, "and the new one is the next column along")
	end)

	fw.it("writes the switch to the group being edited", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)

		local dispel = CheckboxLabelled(page, "Dispel colours")

		fw.not_nil(dispel, "the dispel colours switch is on the appearance tab")
		fw.eq(group.Icons.ColorByDispelType, false, "a new group keeps its own colour")
		fw.eq(dispel:GetChecked(), false, "so the switch paints unticked")

		dispel:GetScript("OnClick")(dispel)

		fw.eq(group.Icons.ColorByDispelType, true, "ticking it reached the group")
		fw.eq(dispel:GetChecked(), true, "and the switch repaints from what it wrote")
	end)

	fw.it("is put away for a group drawing art, which has no border to colour", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.Texture
		groups:Normalise(group)

		local page = ShowPage(addon, group)

		local dispel = CheckboxLabelled(page, "Dispel colours")

		fw.not_nil(dispel, "the dispel colours switch is built for every shape")
		fw.falsy(dispel:IsShown(), "art draws no border to put the palette on")
	end)
end)

fw.describe("Personal auras page - the milliseconds switch", function()
	fw.it("opens row three once pandemic has filled row two", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)

		-- Two switches known to be neighbours, so the flow's column width is read off the page.
		local _, _, _, glowX = CheckboxLabelled(page, "Glow icons"):GetPoint(1)
		local _, _, _, borderX = CheckboxLabelled(page, "Show border"):GetPoint(1)
		local columnWidth = borderX - glowX

		local showNumbers = CheckboxLabelled(page, "Show numbers")
		local pandemic = CheckboxLabelled(page, "Pandemic")
		local milliseconds = CheckboxLabelled(page, "Milliseconds")

		fw.not_nil(milliseconds, "the milliseconds switch is on the appearance tab")
		fw.truthy(milliseconds:IsShown(), "and it is shown for an icon group")

		local _, showNumbersRow, _, showNumbersX = showNumbers:GetPoint(1)
		local _, pandemicRow, _, pandemicX = pandemic:GetPoint(1)
		local _, millisecondsRow, _, millisecondsX = milliseconds:GetPoint(1)

		fw.eq(pandemicRow, showNumbersRow, "pandemic sits on the row show numbers opened")
		fw.eq(pandemicX - showNumbersX, columnWidth * 4, "in its last column")
		fw.truthy(millisecondsRow ~= pandemicRow, "so milliseconds opens the next row")
		fw.eq(millisecondsX, glowX, "at its first column")
	end)

	fw.it("writes the switch to the group being edited", function()
		local addon, group = LoadWithGroup({ 45438 })

		local page = ShowPage(addon, group)

		local milliseconds = CheckboxLabelled(page, "Milliseconds")

		fw.not_nil(milliseconds, "the milliseconds switch is on the appearance tab")
		fw.eq(group.Icons.ShowMilliseconds, false, "a new group starts without fractions")

		milliseconds:GetScript("OnClick")(milliseconds)

		fw.eq(group.Icons.ShowMilliseconds, true, "ticking it reached the group")
	end)

	fw.it("is put away for a group drawing art, which has no countdown", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.Texture
		groups:Normalise(group)

		local page = ShowPage(addon, group)

		local milliseconds = CheckboxLabelled(page, "Milliseconds")

		fw.not_nil(milliseconds, "the milliseconds switch is built for every shape")
		fw.falsy(milliseconds:IsShown(), "art draws no countdown to put them on")
	end)

	fw.it("follows pandemic onto row two and pushes colour text along on a group drawing bars", function()
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.Icons.Display = groups.DisplayStyle.Bars
		groups:Normalise(group)

		local page = ShowPage(addon, group)

		local border = CheckboxLabelled(page, "Show border")
		local pandemic = CheckboxLabelled(page, "Pandemic")
		local milliseconds = CheckboxLabelled(page, "Milliseconds")
		local colorText = CheckboxLabelled(page, "Colour text")

		fw.not_nil(milliseconds, "the milliseconds switch is on the appearance tab")
		fw.truthy(milliseconds:IsShown(), "and it is shown for a bars group")

		-- Custom icon already fills the last of five columns on a bars group, so border and dispel
		-- colours, the row's first two columns, give the flow's column width to measure against.
		local _, borderRow, _, borderX = border:GetPoint(1)
		local _, _, _, dispelX = CheckboxLabelled(page, "Dispel colours"):GetPoint(1)
		local columnWidth = dispelX - borderX

		local _, pandemicRow, _, pandemicX = pandemic:GetPoint(1)
		local _, millisecondsRow, _, millisecondsX = milliseconds:GetPoint(1)
		local _, colorTextRow, _, colorTextX = colorText:GetPoint(1)

		fw.truthy(pandemicRow ~= borderRow, "pandemic opens a new row rather than crowding row one")
		fw.eq(pandemicX, borderX, "and starts that row's first column, same as border does on row one")
		fw.eq(millisecondsRow, pandemicRow, "milliseconds follows it onto that row")
		fw.eq(millisecondsX - pandemicX, columnWidth, "one column to the right")
		fw.eq(colorTextRow, millisecondsRow, "colour text is pushed onto the same row as milliseconds")
		fw.eq(colorTextX - millisecondsX, columnWidth, "and lands one column to the right of it")
	end)
end)

---The button under this frame carrying this caption.
---@param window table
---@param text string
---@return table?
local function ButtonSaying(window, text)
	for _, frame in ipairs(WowMock.Frames) do
		if frame:GetObjectType() == "Button" and frame:GetText() == text
			and DescendsFrom(frame, window) then
			return frame
		end
	end

	return nil
end

fw.describe("Personal auras page - a string exported before the icon switches flipped", function()
	fw.it("leaves a group that hid its countdown and its swipe hidden", function()
		local addon, group = LoadWithGroup({ 45438 })
		local options = addon.Framework:GetSavedVars().Modules.PersonalAuras

		ShowPage(addon, group)

		-- The mock's CBOR is a stub, so the payload an old build would have written is handed
		-- straight to the decoder.
		local realDeserialize = _G.C_EncodingUtil.DeserializeCBOR

		_G.C_EncodingUtil.DeserializeCBOR = function()
			return {
				V = 1,
				Groups = { { Unit = "player", Icons = { HideNumbers = true, HideSwipe = true } } },
			}
		end

		addon.Config.PersonalAurasUI.ShowImportWindow({})

		local window = _G.MiniAurasAuraIOWindow

		fw.not_nil(window, "the import window is built")
		window.ImportBox:SetText("!MiniAuras:Auras:1!payload")

		local importButton = ButtonSaying(window, "Import")

		fw.not_nil(importButton, "and it offers a button to import with")
		importButton:Click()

		-- Put back before the asserts, so a failure here cannot leave a decoder that ignores its
		-- input for whatever is appended after this block.
		_G.C_EncodingUtil.DeserializeCBOR = realDeserialize

		local imported = options.Groups[#options.Groups]

		fw.eq(imported.Icons.EnableNumbers, false, "the author's choice survives the import")
		fw.is_nil(imported.Icons.HideNumbers, "and the key it arrived under is not kept")
		fw.eq(imported.Icons.EnableSwipe, false, "the swipe the author dropped stays dropped")
		fw.is_nil(imported.Icons.HideSwipe, "and its old key is not kept either")
	end)
end)

---Imports one payload group through the window and returns the group that was stored.
---@param payloadGroup table
---@return table
local function ImportGroup(payloadGroup)
	local addon, group = LoadWithGroup({ 45438 })
	local options = addon.Framework:GetSavedVars().Modules.PersonalAuras

	ShowPage(addon, group)

	local realDeserialize = _G.C_EncodingUtil.DeserializeCBOR

	_G.C_EncodingUtil.DeserializeCBOR = function()
		return { V = 1, Groups = { payloadGroup } }
	end

	local ok, err = pcall(function()
		addon.Config.PersonalAurasUI.ShowImportWindow({})

		local window = _G.MiniAurasAuraIOWindow

		window.ImportBox:SetText("!MiniAuras:Auras:1!payload")
		ButtonSaying(window, "Import"):Click()
	end)

	_G.C_EncodingUtil.DeserializeCBOR = realDeserialize
	assert(ok, err)

	return options.Groups[#options.Groups]
end

fw.describe("Personal auras page - importing a group and its all ranks flag", function()
	fw.it("turns it off for a string exported before the flag existed", function()
		local imported = ImportGroup({ Unit = "player", Spells = { 774 } })

		fw.eq(imported.AllRanks, false, "a missing key means off")
	end)

	fw.it("keeps it on when the string carried it", function()
		local imported = ImportGroup({ Unit = "player", Spells = { 774 }, AllRanks = true })

		fw.eq(imported.AllRanks, true, "the author's choice survives")
	end)
end)

fw.describe("Personal auras page - importing a group and its duration limit", function()
	fw.it("leaves it off for a string exported before the setting existed", function()
		fw.eq(ImportGroup({ Unit = "player", Spells = { 774 } }).MaxDuration, 0, "no key means no limit")
	end)

	fw.it("keeps the one the string carried", function()
		fw.eq(ImportGroup({ Unit = "player", Spells = { 774 }, MaxDuration = 60 }).MaxDuration, 60,
			"the author's limit survives")
	end)
end)

fw.describe("Personal auras page - limiting a group to a spec", function()
	-- The player's own class on the mock is class 1, so 101 to 103 are this character's specs.
	local MINE_FIRST, MINE_SECOND = 101, 102
	-- A spec of another class, which is what a profile shared with an alt brings with it.
	local FOREIGN_SPEC = 501
	-- One page for the whole block. A load per test runs the suite out of memory.
	local addon, group = LoadWithGroup({ 45438 })
	local groups = addon.Modules.PersonalAuras.Groups
	local realSpecsForClass = _G.GetSpecializationInfoForClassID

	-- The mock answers the same three ids for every class, which would make thirteen identical
	-- submenus. Keyed on the class here so a row can be told from its neighbour.
	_G.GetSpecializationInfoForClassID = function(classId, index)
		return classId * 100 + index, ("Spec %d-%d"):format(classId, index)
	end

	local specDropdown

	---The spec dropdown, refreshed onto the stored list the test asked for. A page build per test
	---runs the suite out of memory, so later tests drive the refresh the tab framework drives.
	---@param specs table<number, boolean>?
	---@return table
	local function ShowSpecs(specs)
		group.Specs = specs
		groups:Normalise(group)

		if not specDropdown then
			ShowPage(addon, group)
			specDropdown = DropdownLabelled("For spec")
		end

		fw.not_nil(specDropdown, "the trigger tab offers a spec dropdown")
		specDropdown:MiniRefresh()

		return specDropdown
	end

	fw.it("offers every spec in the game, not just this character's", function()
		local rows = SpecRows(ShowSpecs(nil))
		local foreign

		for _, row in ipairs(rows) do
			if row.Value == FOREIGN_SPEC then
				foreign = row
			end
		end

		fw.eq(#rows, 39, "thirteen classes at three specs each")
		fw.not_nil(foreign, "including a spec no character of this class can be in")
	end)

	fw.it("leads with the player's own class", function()
		local rows = SpecRows(ShowSpecs(nil))

		fw.eq(rows[1].Value, MINE_FIRST, "the player's specs sit at the root")
		fw.eq(rows[2].Value, MINE_SECOND, "in the order the client lists them")
		fw.eq(rows[3].Value, 103, "down to the last")
		fw.is_nil(rows[1].Class, "with no submenu above them")
		fw.is_nil(rows[3].Class, "nor above the last of them")

		for index = 4, #rows do
			fw.not_nil(rows[index].Class, "every other class costs a hover")
		end
	end)

	fw.it("starts with nothing ticked", function()
		local dropdown = ShowSpecs(nil)
		local rows = SpecRows(dropdown)

		fw.eq(#rows, 39, "thirteen classes at three specs each")

		for _, row in ipairs(rows) do
			fw.eq(row.Selected, false, "a group that named no spec is restricted to none of them")
		end

		fw.eq(dropdown:GetText(), "All specs", "and the face says so")
	end)

	fw.it("keeps every spec row out of the dropdown's own selection summary", function()
		local controls = SpecControls(ShowSpecs(nil))

		fw.eq(#controls, 39, "thirteen classes at three specs each")

		for _, control in ipairs(controls) do
			fw.eq(control.SelectionIgnored, true,
				"the row would otherwise pile every ticked name onto the button's own text")
		end
	end)

	fw.it("stores and names the one spec of your own class you tick", function()
		local dropdown = ShowSpecs(nil)

		ClickSpec(dropdown, MINE_FIRST)

		fw.truthy(group.Specs[MINE_FIRST], "the spec that was ticked is stored")
		fw.is_nil(next(group.Specs, MINE_FIRST), "and nothing else is")
		fw.eq(dropdown:GetText(), "Spec 1-1", "your own spec needs no qualifier")
	end)

	fw.it("names a lone spec by its id rather than saying '1 specs' when class data is missing", function()
		local dropdown = ShowSpecs({ [MINE_FIRST] = true })
		local realGetNumClasses = _G.GetNumClasses

		_G.GetNumClasses = nil
		dropdown:MiniRefresh()

		fw.eq(dropdown:GetText(), tostring(MINE_FIRST), "a bare id beats a mislabelled count of one")

		_G.GetNumClasses = realGetNumClasses
	end)

	fw.it("names the class beside a spec that is not yours", function()
		local dropdown = ShowSpecs({ [FOREIGN_SPEC] = true })

		fw.eq(dropdown:GetText(), "Spec 5-1 |cff888888(Priest)|r",
			"the reported bug was that nothing on screen named the other class")
	end)

	fw.it("counts past one ticked spec", function()
		local dropdown = ShowSpecs({ [MINE_FIRST] = true, [FOREIGN_SPEC] = true })

		fw.eq(dropdown:GetText(), "2 specs", "two names would not fit the face")
	end)

	fw.it("clears the restriction when the only ticked spec comes off", function()
		local dropdown = ShowSpecs({ [MINE_FIRST] = true })

		ClickSpec(dropdown, MINE_FIRST)

		fw.is_nil(group.Specs, "an empty set is no restriction at all")
		fw.eq(dropdown:GetText(), "All specs", "and the face goes back to saying so")
	end)

	fw.it("ticks only the stored spec when it belongs to another class", function()
		local ticked = {}

		for _, row in ipairs(SpecRows(ShowSpecs({ [FOREIGN_SPEC] = true }))) do
			if row.Selected then
				ticked[#ticked + 1] = row.Value
			end
		end

		fw.eq(#ticked, 1, "one row ticked, not this class's three")
		fw.eq(ticked[1], FOREIGN_SPEC, "and it is the one the group asked for")
	end)

	fw.it("answers a row's tick from current state, not from when the menu opened", function()
		local dropdown = ShowSpecs({ [MINE_FIRST] = true })
		local isSelected = SpecSelectors(dropdown)[MINE_FIRST]

		ClickSpec(dropdown, MINE_FIRST)

		fw.eq(isSelected(MINE_FIRST), false, "the same closure sees the untick without the menu reopening")
	end)

	fw.it("keeps the summary on the face when the button repaints itself", function()
		local dropdown = ShowSpecs({ [MINE_FIRST] = true })

		dropdown:SetText("anything")

		fw.eq(dropdown:GetText(), "Spec 1-1", "the button would otherwise write its own row list")
	end)

	_G.GetSpecializationInfoForClassID = realSpecsForClass
end)

fw.describe("Personal auras page - the all ranks switch", function()
	---Builds the page as the given client, with the group tracking the given way.
	---@param projectId number
	---@param mode string?
	---@return table page
	---@return table group
	local function PageOn(projectId, mode)
		local addon, group = LoadWithGroup({ 45438 })
		local groups = addon.Modules.PersonalAuras.Groups

		group.AllRanks = false

		if mode then
			group.TrackingMode = mode
		end

		groups:Normalise(group)
		_G.WOW_PROJECT_ID = projectId

		return ShowPage(addon, group), group
	end

	fw.it("shows on the 1.x client when tracking spell ids, and writes the group", function()
		local page, group = PageOn(_G.WOW_PROJECT_CAMELOT)
		local switch = CheckboxLabelled(page, "All ranks")

		local shown = switch and switch:IsShown()
		local checked = switch and switch:GetChecked()

		if switch then
			switch:GetScript("OnClick")(switch)
		end

		-- Put back before the asserts, so a failure cannot leave the 1.x client id behind.
		_G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE

		fw.not_nil(switch, "the switch is on the trigger tab")
		fw.truthy(shown, "and on screen")
		fw.eq(checked, false, "painted from the group")
		fw.eq(group.AllRanks, true, "ticking it sets the flag")
	end)

	fw.it("hides in filter mode", function()
		local page = PageOn(_G.WOW_PROJECT_CAMELOT, "FILTERS")
		local switch = CheckboxLabelled(page, "All ranks")

		local shown = switch and switch:IsShown()

		_G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE

		fw.not_nil(switch, "the switch exists")
		fw.eq(shown, false, "but a filter group has no spell list to expand")
	end)

	fw.it("hides on mainline", function()
		local page = PageOn(_G.WOW_PROJECT_MAINLINE)
		local switch = CheckboxLabelled(page, "All ranks")

		fw.not_nil(switch, "the switch exists")
		fw.eq(switch:IsShown(), false, "there are no ranks to track")
	end)
end)

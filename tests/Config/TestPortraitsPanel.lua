-- The portraits options page, driven the way the tab framework drives it. The unflagged buff list
-- is built from a generated table and has its own read/write path, with no other coverage, and
-- luacheck cannot catch a nil global here because the addon's config suppresses undefined globals
-- so real WoW globals stay quiet.

local fw = require("Framework")
local harness = require("AddonHarness")
local WowMock = require("WowMock")

-- Two of the unflagged buffs, and one flagged spell that must not be offered beside them.
local FEINT = 1966
local SPIRITWALKERS_GRACE = 79206
local KIDNEY_SHOT = 408

---@return table addon
local function Load()
	_G.MiniAurasDB = nil

	return harness.Run("MiniAuras", {}).Addon
end

---Runs the action with the client in combat.
---@param action fun()
local function InCombat(action)
	local wasInCombat = _G.InCombatLockdown

	_G.InCombatLockdown = function()
		return true
	end

	-- Restored even when the action throws, so one failure does not leave every later test in
	-- the run believing it is in combat.
	local ok, err = pcall(action)

	_G.InCombatLockdown = wasInCombat

	if not ok then
		error(err, 0)
	end
end

---Opens the options window the way a player does.
local function RunSlashCommand()
	_G.SlashCmdList.MINIAURAS("")
end

---Finds the button on the Interface > AddOns splash, the other way into the options window.
---Nothing on the addon table holds it, so it is found by the text a player reads.
---@return table? button
local function FindSplashButton()
	for _, frame in ipairs(WowMock.Frames) do
		if frame:GetText() == "Open Settings" then
			return frame
		end
	end

	return nil
end

fw.describe("Config - when the options window is built", function()
	-- The window is a third of what the addon costs to start, and most sessions never open it.
	fw.it("waits for the first ask rather than building at login", function()
		local addon = Load()

		assert(addon.Config.Window == nil, "the window was built at login")
		assert(addon.Config.TabController == nil, "and its pages with it")

		addon.Config:EnsureWindow()

		assert(addon.Config.Window ~= nil, "asking for it builds it")
		assert(addon.Config.TabController ~= nil, "along with its pages")
	end)

	fw.it("builds it once, however often it is asked for", function()
		local addon = Load()
		local window = addon.Config:EnsureWindow()

		assert(addon.Config:EnsureWindow() == window, "a second ask built a second window")
	end)

	-- Building the window asks the client for keyboard propagation, which combat refuses.
	fw.it("says so rather than building it in combat", function()
		local addon = Load()
		local said = #WowMock.State.Prints

		InCombat(RunSlashCommand)

		assert(addon.Config.Window == nil, "the window was built in combat")

		local message = WowMock.State.Prints[said + 1]

		fw.not_nil(message, "nothing was said about the window staying shut")
		assert(message:find("combat", 1, true), "what was said did not mention combat: " .. message)
	end)

	fw.it("opens in combat when it was built earlier", function()
		local addon = Load()

		addon.Config:EnsureWindow():Hide()
		InCombat(RunSlashCommand)

		assert(addon.Config.Window:IsShown(), "an already built window stayed shut in combat")
	end)

	-- The splash button also asks Blizzard's own panel to close behind it, and in combat that
	-- hide waits for the fight. Scheduling it for a window that never opened empties the screen.
	fw.it("leaves the settings panel alone when combat turned the splash button away", function()
		local addon = Load()
		local button = FindSplashButton()

		fw.not_nil(button, "the splash has a button through to the options")

		InCombat(function()
			button:Click()
		end)

		assert(addon.Config.Window == nil, "the window was built in combat")
		assert(not addon.Framework:HasPendingCombatWork(), "the settings panel hide was queued anyway")
	end)

	fw.it("still closes the settings panel when the splash button opens a window built earlier", function()
		local addon = Load()
		local button = FindSplashButton()

		fw.not_nil(button, "the splash has a button through to the options")
		addon.Config:EnsureWindow():Hide()

		InCombat(function()
			button:Click()
		end)

		assert(addon.Config.Window:IsShown(), "an already built window stayed shut in combat")
		assert(addon.Framework:HasPendingCombatWork(), "the settings panel was left sitting behind it")
	end)

	fw.it("lists the trinket page on a client with arena", function()
		local addon = Load()
		addon.Config:EnsureWindow()

		fw.not_nil(addon.Config.TabController:GetContent("Trinkets"), "the trinket page is built")
		fw.not_nil(addon.Config.TabController:GetContent("EnemyKickTracker"), "and the enemy kick page")
		fw.not_nil(addon.Config.TabController:GetContent("Healer"), "its neighbour survives")
		fw.not_nil(addon.Config.TabController:GetContent("AllyKickTracker"), "and the other one")
	end)

	fw.it("leaves the trinket page out on a client without arena", function()
		local addon = Load()

		_G.WOW_PROJECT_ID = _G.WOW_PROJECT_CAMELOT

		addon.Config:EnsureWindow()

		assert(addon.Config.TabController:GetContent("Trinkets") == nil, "no page was built")
		assert(addon.Config.TabController:GetTabButton("Trinkets") == nil, "and no nav entry either")
		assert(addon.Config.TabController:GetContent("EnemyKickTracker") == nil, "nor the enemy kick page")
		fw.not_nil(addon.Config.TabController:GetContent("Healer"), "its neighbour survives")
		fw.not_nil(addon.Config.TabController:GetContent("AllyKickTracker"), "and the other one")

		_G.WOW_PROJECT_ID = _G.WOW_PROJECT_MAINLINE
	end)
end)

---The tab framework lays every page out as the window is built, so opening the tab is enough.
---@param addon table
---@return table content
local function ShowPage(addon)
	-- The window and its pages are built on the first ask, which for a player is opening the
	-- options. Nothing exists to drive before that.
	addon.Config:EnsureWindow()

	local content = addon.Config.TabController:GetContent("Portraits")

	fw.not_nil(content, "the portraits tab exists")
	addon.Config.TabController:Select("Portraits")

	return content
end

---Whether a frame hangs off the page. Other pages build spell rows of their own, so every lookup
---below has to be scoped or it finds those first.
---@param frame table
---@param page table
---@return boolean
local function Inside(frame, page)
	local parent = frame.GetParent and frame:GetParent()

	while parent do
		if parent == page then
			return true
		end

		parent = parent.GetParent and parent:GetParent()
	end

	return false
end

---The checkbox the list drew for a spell.
---@param spellId number
---@param page table
---@return table?
local function CheckboxFor(spellId, page)
	for _, frame in ipairs(WowMock.Frames) do
		if frame.SpellId == spellId and frame.MiniRefresh and Inside(frame, page) then
			return frame
		end
	end

	return nil
end

---The switch the page drew for a label.
---@param labelText string
---@param page table
---@return table?
local function SwitchFor(labelText, page)
	for _, frame in ipairs(WowMock.Frames) do
		if frame.__options and frame.__options.LabelText == labelText and Inside(frame, page) then
			return frame
		end
	end

	return nil
end

---Toggles a checkbox the way a user does, flipping whatever the source currently says.
---@param chk table
local function Click(chk)
	chk:GetScript("OnClick")(chk)
end

---@param addon table
---@return table<number, boolean>
local function Spells(addon)
	return addon.Framework:GetSavedVars().Modules.Portrait.CustomSpells
end

---@param map table<number, boolean>
---@return number
local function Count(map)
	local total = 0

	for _ in pairs(map) do
		total = total + 1
	end

	return total
end

fw.describe("Portraits page - the unflagged buff list", function()
	fw.it("offers every unflagged buff and nothing that carries a flag", function()
		-- Each flagged category has its own layer over the portrait already, so the only thing
		-- left to offer is a buff the game flags as nothing.
		local addon = Load()
		local page = ShowPage(addon)
		local unflagged = addon.Core.AuraCategoryIds.Unflagged

		fw.truthy(Count(unflagged) > 0, "the generated list is not empty")

		for spellId in pairs(unflagged) do
			fw.not_nil(CheckboxFor(spellId, page), "a row for spell " .. spellId)
		end

		fw.eq(CheckboxFor(KIDNEY_SHOT, page), nil, "flagged CC is not offered")
	end)

	fw.it("starts with nothing ticked", function()
		local addon = Load()

		ShowPage(addon)

		fw.eq(Count(Spells(addon)), 0, "an unticked list out of the box")
	end)

	fw.it("ticking a buff writes it to the saved variables", function()
		local addon = Load()
		local page = ShowPage(addon)
		local chk = CheckboxFor(FEINT, page)

		fw.not_nil(chk, "Feint has a row")
		Click(chk)

		fw.eq(Spells(addon)[FEINT], true, "the tick reached the saved variables")
		fw.eq(Count(Spells(addon)), 1, "and nothing else came with it")
	end)

	fw.it("unticking clears the id rather than storing false", function()
		-- A stored false would survive the clean-up pass and read back as a key that is there,
		-- which is not what an untracked spell looks like anywhere else in the db.
		local addon = Load()
		local page = ShowPage(addon)
		local chk = CheckboxFor(SPIRITWALKERS_GRACE, page)

		Click(chk)
		Click(chk)

		fw.eq(Spells(addon)[SPIRITWALKERS_GRACE], nil, "the key is gone, not false")
		fw.eq(Count(Spells(addon)), 0, "the list is empty again")
	end)

	fw.it("names its rows when the page is opened, not when it is built", function()
		-- The whole window is built at login, where the client can still be too early to name a
		-- spell. A row named then would read as a bare id for the rest of the session.
		local addon = Load()
		local page = ShowPage(addon)
		local chk = CheckboxFor(FEINT, page)

		fw.eq(chk.Text:GetText(), C_Spell.GetSpellName(FEINT), "the row carries the spell's name")
	end)

	fw.it("reads its ticks back from the saved variables", function()
		local addon = Load()
		local page = ShowPage(addon)

		Spells(addon)[FEINT] = true

		local chk = CheckboxFor(FEINT, page)

		chk:MiniRefresh()

		fw.eq(chk:GetChecked(), true, "the row shows what the db holds")
	end)

	fw.it("drops a buff the client lacks", function()
		local addon = Load()

		_G.C_Spell.DoesSpellExist = function(spellId)
			return spellId ~= FEINT
		end

		local page = ShowPage(addon)

		_G.C_Spell.DoesSpellExist = nil

		fw.eq(CheckboxFor(FEINT, page), nil, "the client denies it exists")
		fw.not_nil(CheckboxFor(SPIRITWALKERS_GRACE, page), "another unflagged buff still shows")
	end)
end)

fw.describe("Portraits page - adding a spell by hand", function()
	-- Past anything the shipped list carries.
	local TYPED = 424242

	---@param page table
	---@return table?
	local function Picker(page)
		for _, frame in ipairs(WowMock.Frames) do
			if frame.OnAccept and frame:GetScript("OnArrowPressed") and Inside(frame, page) then
				return frame
			end
		end

		return nil
	end

	---The remove cross drawn beside a row, found by sitting at the row's height on the same grid.
	---@param chk table
	---@return table?
	local function RemoveFor(chk)
		local grid = chk:GetParent()

		for _, frame in ipairs(WowMock.Frames) do
			if frame:GetParent() == grid and frame:IsShown() and frame:GetScript("OnClick")
				and not frame.SpellId and not frame.MiniRefresh then
				local _, _, _, _, y = frame:GetPoint(1)
				local _, _, _, _, rowY = chk:GetPoint(1)

				if y == rowY - 4 then
					return frame
				end
			end
		end

		return nil
	end

	---@param addon table
	---@return table<number, boolean>
	local function Added(addon)
		return addon.Framework:GetSavedVars().Modules.Portrait.AddedSpells
	end

	---@param box table
	---@param spellId number
	local function Accept(box, spellId)
		box:SetText(tostring(spellId))
		box:GetScript("OnTextChanged")(box, true)
		box:GetScript("OnEnterPressed")(box)
	end

	fw.it("stores a typed id, gives it a row, and refreshes the portrait", function()
		local addon = Load()
		local page = ShowPage(addon)
		local box = Picker(page)
		local applied = {}
		local realApply = addon.Config.Apply

		fw.not_nil(box, "the page offers the picker")

		addon.Config.Apply = function(self, key, ...)
			applied[#applied + 1] = key
			return realApply(self, key, ...)
		end

		Accept(box, TYPED)
		addon.Config.Apply = realApply

		fw.eq(Added(addon)[TYPED], true, "the id reached the saved variables")
		fw.eq(Count(Spells(addon)), 0, "and not the shipped list's ticks")
		fw.eq(applied[1], addon.Utils.ModuleName.Portrait, "the add refreshed the portrait module")

		local chk = CheckboxFor(TYPED, page)

		fw.not_nil(chk, "the added id has a row")
		fw.eq(chk:GetChecked(), true, "shown ticked")
	end)

	fw.it("ticks a shipped buff rather than adding it twice", function()
		local addon = Load()
		local page = ShowPage(addon)

		Accept(Picker(page), FEINT)

		fw.eq(Spells(addon)[FEINT], true, "the shipped row took the tick")
		fw.eq(Count(Added(addon)), 0, "and nothing was added beside it")
		fw.eq(CheckboxFor(FEINT, page):GetChecked(), true, "its row shows the tick")
	end)

	fw.it("forgets an added id from its remove cross and hides the row", function()
		local addon = Load()
		local page = ShowPage(addon)

		Accept(Picker(page), TYPED)

		local chk = CheckboxFor(TYPED, page)
		local remove = RemoveFor(chk)

		fw.not_nil(remove, "the added row carries a remove cross")
		remove:GetScript("OnClick")(remove)

		fw.eq(Added(addon)[TYPED], nil, "the id is gone from the saved variables")
		fw.eq(chk:IsShown(), false, "and its row is hidden")
	end)

	fw.it("brings an id back ticked when it is removed and added again", function()
		local addon = Load()
		local page = ShowPage(addon)
		local box = Picker(page)

		Accept(box, TYPED)

		local remove = RemoveFor(CheckboxFor(TYPED, page))

		remove:GetScript("OnClick")(remove)
		Accept(box, TYPED)

		local chk = CheckboxFor(TYPED, page)

		fw.eq(chk:IsShown(), true, "the row is shown again")
		fw.eq(chk:GetChecked(), true, "and ticked")
	end)

	fw.it("follows the saved variables when the page is refreshed after a profile switch", function()
		local addon = Load()
		local page = ShowPage(addon)

		Accept(Picker(page), TYPED)

		local chk = CheckboxFor(TYPED, page)

		fw.eq(chk:IsShown(), true, "the first profile's added row is shown")

		addon.Framework:GetSavedVars().Modules.Portrait.AddedSpells = {}
		page:MiniRefresh()

		fw.eq(chk:IsShown(), false, "the new profile has none, so the row goes")
	end)

	fw.it("gives the shipped rows no remove cross", function()
		local addon = Load()
		local page = ShowPage(addon)

		fw.eq(RemoveFor(CheckboxFor(FEINT, page)), nil, "a shipped buff is unticked, never removed")
	end)
end)

fw.describe("Portraits page - the countdown numbers", function()
	fw.it("ships on and writes where the portrait reads it", function()
		local addon = Load()
		local page = ShowPage(addon)
		local switch = SwitchFor(addon.L["Show numbers"], page)

		fw.not_nil(switch, "the page offers the numbers switch")

		local portrait = addon.Framework:GetSavedVars().Modules.Portrait

		assert(portrait.EnableNumbers == true, "the portrait ships counting down")

		Click(switch)

		assert(portrait.EnableNumbers == false, "the switch takes the numbers off")

		Click(switch)

		assert(portrait.EnableNumbers == true, "and a second click puts them back")
	end)
end)

fw.describe("Portraits page - the switches that ship off", function()
	fw.it("offers milliseconds, and writes it where the portrait reads it", function()
		local addon = Load()
		local page = ShowPage(addon)
		local switch = SwitchFor(addon.L["Milliseconds"], page)
		local portrait = addon.Framework:GetSavedVars().Modules.Portrait

		fw.not_nil(switch, "the page offers the milliseconds switch")
		assert(portrait.ShowMilliseconds == false, "ships off")

		Click(switch)
		assert(portrait.ShowMilliseconds == true, "the first click turns it on")

		Click(switch)
		assert(portrait.ShowMilliseconds == false, "the second turns it off")
	end)

	fw.it("offers the target of target, and writes only its own switch", function()
		local addon = Load()
		local page = ShowPage(addon)
		local switch = SwitchFor(addon.L["Target of target"], page)
		local units = addon.Framework:GetSavedVars().Modules.Portrait.Units

		fw.not_nil(switch, "the page offers the target of target switch")
		assert(units.TargetTarget == false, "ships off")

		Click(switch)
		assert(units.TargetTarget == true, "the click turns it on")
		assert(units.Target == true, "and leaves the target alone")
	end)

	fw.it("reads a missing target of target entry as off", function()
		local addon = Load()
		local page = ShowPage(addon)
		local switch = SwitchFor(addon.L["Target of target"], page)

		addon.Framework:GetSavedVars().Modules.Portrait.Units.TargetTarget = nil
		switch:MiniRefresh()

		fw.eq(switch:GetChecked(), false, "an absent switch shows unticked")
	end)
end)

fw.describe("Portraits page - the unit switches", function()
	local UNITS = { "Player", "Target", "Focus", "Pet" }

	---@param addon table
	---@return table<string, boolean>
	local function UnitOptions(addon)
		return addon.Framework:GetSavedVars().Modules.Portrait.Units
	end

	fw.it("offers a switch for each portrait, all on out of the box", function()
		local addon = Load()
		local page = ShowPage(addon)

		for _, unit in ipairs(UNITS) do
			local switch = SwitchFor(addon.L[unit], page)

			fw.not_nil(switch, "the page offers a " .. unit .. " switch")
			assert(UnitOptions(addon)[unit] == true, unit .. " ships on")

			switch:MiniRefresh()
			fw.eq(switch:GetChecked(), true, unit .. " reads as ticked")
		end
	end)

	fw.it("writes only the unit that was clicked, and clicking again puts it back", function()
		local addon = Load()
		local page = ShowPage(addon)

		for _, unit in ipairs(UNITS) do
			Click(SwitchFor(addon.L[unit], page))

			for _, other in ipairs(UNITS) do
				assert(UnitOptions(addon)[other] == (other ~= unit),
					unit .. " off: " .. other .. " has the wrong value")
			end

			Click(SwitchFor(addon.L[unit], page))
			assert(UnitOptions(addon)[unit] == true, unit .. " back on")
		end
	end)

	fw.it("reads a missing entry as on", function()
		local addon = Load()
		local page = ShowPage(addon)
		local switch = SwitchFor(addon.L["Focus"], page)

		UnitOptions(addon).Focus = nil
		switch:MiniRefresh()

		fw.eq(switch:GetChecked(), true, "an absent switch shows ticked")
	end)

	fw.it("applies the module so the change lands live", function()
		local addon = Load()
		local page = ShowPage(addon)
		local applied = {}
		local realApply = addon.Config.Apply

		addon.Config.Apply = function(self, key, ...)
			applied[#applied + 1] = key
			return realApply(self, key, ...)
		end

		Click(SwitchFor(addon.L["Focus"], page))
		addon.Config.Apply = realApply

		fw.eq(applied[1], addon.Utils.ModuleName.Portrait, "the click refreshed the portrait module")
	end)
end)

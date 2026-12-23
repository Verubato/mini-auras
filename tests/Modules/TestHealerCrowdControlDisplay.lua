-- Healer CC module, where the live icons land against the anchor's centre line, which is where the
-- warning text sits. Only the client knows how wide a container is, so the chain is worked out here
-- from the size the client would give each one.

local fw = require("Framework")
local acm = require("AuraContainerMock")
local moduleEnv = require("ModuleEnv")

local env = moduleEnv.build()
local db = env.db
local options = db.Modules.HealerCrowdControl

options.Enabled.Always = true
options.Icons.Enabled = true
options.Icons.Size = 60
options.IconSpacing = 4

env.loadModule("src/Modules/HealerCrowdControl/Sound.lua")
env.loadModule("src/Modules/HealerCrowdControl/Display.lua")
env.loadModule("src/Modules/HealerCrowdControl/Module.lua")

local healerCC = env.addon.Modules.HealerCrowdControlModule
healerCC:Init()

-- How far along its frame each anchor point sits, from the bottom left.
local POINTS = {
	BOTTOMLEFT = { 0, 0 },
	BOTTOM = { 0.5, 0 },
	BOTTOMRIGHT = { 1, 0 },
	LEFT = { 0, 0.5 },
	CENTER = { 0.5, 0.5 },
	RIGHT = { 1, 0.5 },
}

local anchor

---@param inCC table<string, number> How many CC auras each healer has.
---@param frame table
---@return number left, number bottom, table row Measured from the middle of the anchor's bottom edge.
local function place(inCC, frame)
	local auras = {}

	for index = 1, inCC[frame._unit] or 0 do
		auras[index] = { CrowdControl = true }
	end

	local row = acm.flowLayout(frame, auras)
	local point, target, relativePoint, x, y = frame:GetPoint(1)
	local own, other = POINTS[point], POINTS[relativePoint]
	local targetX, targetY

	if target == anchor then
		assert(relativePoint == "BOTTOM", "the row hangs off the middle of the anchor's bottom edge")
		targetX, targetY = 0, 0
	else
		local left, bottom, targetRow = place(inCC, target)
		targetX, targetY = left + other[1] * targetRow.Width, bottom + other[2] * targetRow.Height
	end

	return targetX + x - own[1] * row.Width, targetY + y - own[2] * row.Height, row
end

---The visible icons of every healer, left to right.
---@param inCC table<string, number>
---@return { Left: number, Right: number, Bottom: number }[]
local function iconsFor(inCC)
	local icons = {}

	for token in pairs(env.healers) do
		for _, container in ipairs(env.containersForUnit(token)) do
			-- The warning text and the measuring containers draw no textures.
			if #container._buttons[1]._createdTextures > 0 then
				local left, bottom, row = place(inCC, container)

				for _, placed in ipairs(row.Placed) do
					icons[#icons + 1] = {
						Left = left + placed.X,
						Right = left + placed.X + placed.Size,
						Bottom = bottom + row.Height - placed.Y - placed.Size,
					}
				end
			end
		end
	end

	table.sort(icons, function(a, b)
		return a.Left < b.Left
	end)

	return icons
end

---@param inCC table<string, number>
---@param count number
---@param what string
local function centred(inCC, count, what)
	local icons = iconsFor(inCC)

	fw.eq(#icons, count, what .. ": icons drawn")
	fw.eq((icons[1].Left + icons[count].Right) / 2, 0, what .. ": off centre by")

	for index, icon in ipairs(icons) do
		fw.eq(icon.Bottom, 0, what .. ": off the bottom edge by")

		if index > 1 then
			fw.eq(icon.Left - icons[index - 1].Right, options.IconSpacing, what .. ": gap")
		end
	end
end

local function setHealers(...)
	for token in pairs(env.healers) do
		env.healers[token] = nil
	end

	for _, token in ipairs({ ... }) do
		env.healers[token] = true
	end

	healerCC:Refresh()

	for _, frame in ipairs(acm.frames) do
		if frame._name == "MiniAurasHealerContainer" then
			anchor = frame
		end
	end
end

fw.describe("Healer CC - the live icons are centred on the anchor", function()
	fw.it("centres the only healer", function()
		setHealers("party1")

		centred({ party1 = 1 }, 1, "one icon")
		centred({ party1 = 3 }, 3, "three icons")
	end)

	fw.it("centres whichever healer is in CC, wherever they come in the chain", function()
		setHealers("party1", "party2", "party3")

		for _, token in ipairs({ "party1", "party2", "party3" }) do
			centred({ [token] = 1 }, 1, token .. " alone")
			centred({ [token] = 2 }, 2, token .. " with two")
		end
	end)

	fw.it("centres several healers in CC at once as one evenly spaced row", function()
		setHealers("party1", "party2", "party3")

		centred({ party1 = 1, party3 = 1 }, 2, "the outer two")
		centred({ party2 = 2, party3 = 1 }, 3, "an uneven pair")
		centred({ party1 = 1, party2 = 3, party3 = 2 }, 6, "all three")
	end)

	fw.it("stays centred after the size, the spacing, and test mode change", function()
		setHealers("party1", "party2")
		healerCC:StartTesting()
		options.Icons.Size = 40
		options.IconSpacing = 10
		healerCC:Refresh()
		healerCC:StopTesting()

		centred({ party2 = 1 }, 1, "the second healer")
		centred({ party1 = 2, party2 = 1 }, 3, "both healers")

		options.Icons.Size = 60
		options.IconSpacing = 4
		healerCC:Refresh()
	end)

	fw.it("stays centred when a new healer takes over a parked entry", function()
		setHealers("party1", "party2")
		setHealers("party1")
		local built = #acm.frames

		setHealers("party1", "party4")

		fw.eq(#acm.frames, built, "the parked entry was reused")
		centred({ party4 = 1 }, 1, "the new healer")
		centred({ party1 = 1, party4 = 2 }, 3, "both healers")
	end)

	fw.it("stays centred when an entry parked through a size change is reused under restrictions", function()
		setHealers("party1", "party2")
		setHealers("party1")
		options.Icons.Size = 40
		options.IconSpacing = 10
		healerCC:Refresh()
		local built = #acm.frames

		acm.restricted = true
		setHealers("party1", "party2")

		fw.eq(#acm.frames, built, "the parked entry was reused")
		centred({ party2 = 1 }, 1, "the reused healer")
		centred({ party1 = 1, party2 = 2 }, 3, "both healers")

		acm.restricted = false
		options.Icons.Size = 60
		options.IconSpacing = 4
		healerCC:Refresh()
	end)

	fw.it("gives the measuring container the same unit, budget, and state as the icons", function()
		local cc = env.addon.Core.AuraFilters.GroupKey.CrowdControl

		local function check(shown, budget, what)
			local containers = env.containersForUnit("party1")
			local icons, half = containers[1], containers[2]

			for _, container in ipairs({ icons, half }) do
				fw.eq(container._shown, shown, what .. ": shown")
				fw.eq(container._enabled, true, what .. ": enabled")
				fw.eq(container._groups[cc].maxFrameCount, budget, what .. ": budget")
			end

			fw.eq(half._groups[cc].filterString, icons._groups[cc].filterString)
			fw.eq(half._groups[cc].candidateFilters, icons._groups[cc].candidateFilters)
		end

		setHealers("party1")
		check(true, options.Icons.MaxIcons, "live")

		env.phased.party1 = true
		healerCC:Refresh()
		check(true, 0, "out of the visible world")

		env.phased.party1 = nil
		healerCC:StartTesting()
		check(false, 0, "test mode")

		healerCC:StopTesting()
		check(true, options.Icons.MaxIcons, "live again")
	end)
end)

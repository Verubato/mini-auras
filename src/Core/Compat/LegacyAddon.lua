-- Someone coming back after a long break can still have the pre-rename MiniCC addon installed.
-- It holds their old settings, and running it beside MiniAuras draws every icon twice.
---@type string, Addon
local _, addon = ...
local mini = addon.Framework
local wowEx = addon.Utils.WoWEx
local L = addon.L

-- Releases up to 5.48.0 installed a MiniCC folder that only loaded the old settings. Its toc
-- carries this field, and the real old addon does not.
local BRIDGE_FIELD = "X-MiniAuras-Bridge"

local warned = false
local offered = false

---@class LegacyAddon
local M = {}
addon.Core.LegacyAddon = M

---Whether the pre-rename addon is loaded, rather than a leftover settings bridge.
---@return boolean
function M:IsConflicting()
	if not C_AddOns.IsAddOnLoaded("MiniCC") then
		return false
	end

	return C_AddOns.GetAddOnMetadata("MiniCC", BRIDGE_FIELD) == nil
end

---Warns once per session that the old addon is running too.
---@param db Db
function M:WarnIfConflicting(db)
	if warned or not M:IsConflicting() then
		return
	end

	-- The import offer comes first, because deleting the folder would lose the settings.
	if db.MissedLegacyImport and type(MiniCCDB) == "table" then
		return
	end

	warned = true

	mini:NotifyWithPrefix(L["The old MiniCC addon is still running alongside MiniAuras. Delete the MiniCC folder from your AddOns folder, then reload."])

	-- The dialog says the settings are already copied.
	if db.DeclinedLegacyImport then
		return
	end

	mini:ShowDialog({
		Title = L["MiniAuras - Addon Conflict"],
		Text = L["The old MiniCC addon is still installed and running alongside MiniAuras, so every icon is being drawn twice.\n\nYour MiniCC settings have already been copied across. Delete the MiniCC folder from your AddOns folder, then reload."],
		Width = 460,
	})
end

---The recovery path for a MiniCC table that was absent on MiniAuras' very first login, where
---first-time setup ran on defaults and the migrator's one-shot adoption is spent. If the old
---table surfaces on a later login, offer to import it; if a MiniCC folder is installed but
---never loaded, say why the settings are stuck. Asks at most once per session.
---@param db Db
function M:OfferMissedImport(db)
	if offered or not db.MissedLegacyImport then
		return
	end

	offered = true

	if type(MiniCCDB) == "table" then
		StaticPopupDialogs["MINIAURAS_IMPORT_LEGACY"] = {
			text = L["Your old MiniCC settings were found, but MiniAuras was first set up without them. Import them now? This replaces your current MiniAuras settings and reloads the UI."],
			button1 = YES,
			button2 = NO,
			OnAccept = function()
				MiniAurasDB = mini:CopyTable(MiniCCDB)
				C_UI.Reload()
			end,
			OnCancel = function()
				db.MissedLegacyImport = false
				db.DeclinedLegacyImport = true
			end,
			timeout = 0,
			whileDead = true,
			-- Escape would count as a No, and a No is final.
			hideOnEscape = false,
		}
		StaticPopup_Show("MINIAURAS_IMPORT_LEGACY")
		return
	end

	-- MiniCC loaded without a table, so there was never anything to import.
	if C_AddOns.IsAddOnLoaded("MiniCC") then
		db.MissedLegacyImport = false
		return
	end

	-- A MiniCC folder is enabled but did not load, which in practice means it sits greyed out
	-- as out of date, so the saved variable it carries never reached us. A user who disabled
	-- it on purpose stays unbothered.
	if wowEx:IsAddOnEnabled("MiniCC") then
		mini:NotifyWithPrefix(L["The MiniCC addon holding your old settings is installed but did not load. Enable it and 'Load out of date AddOns' on the AddOns list, then reload to import your settings."])
	end
end

-- FullSoloSync: once per game start, at the main menu of the online game, offers to rearrange the
-- online operatives' builds (equipped gear, worn cosmetics, emotes, pose, portrait frame, insignia,
-- title, talents, and weapon skins and trinkets) to match the offline save, with items the account
-- already owns. It reads the save read-only, plans with plan.lua, logs the plan, and writes only after
-- the player presses Apply, through the game's own clients (apply.lua).
-- Darktide-Source-Code 7c1725139 (1.14.2).
local mod = get_mod("FullSoloSync")
local Plan = Mods.file.dofile("FullSoloSync/scripts/mods/FullSoloSync/plan")
local Apply = Mods.file.dofile("FullSoloSync/scripts/mods/FullSoloSync/apply")

-- The directory FullSoloOffline keeps its save in (FullSoloOffline early.lua:367-372).
local SAVE_DIR = "./../mods/FullSoloSave/"

local function log(fmt, ...)
	print("[FullSoloSync] SYNC " .. string.format(fmt, ...))
end

local checked = false
-- The main menu the plan was made in: { state, account, ended, error } (Apply.consent_problem).
local session = nil
local pending = nil -- the plan until the popup is shown
local popup_id = nil

local function notify(text)
	-- live_event_manager.lua:799
	Managers.event:trigger("event_add_notification_message", "default", text)
end

-- The signed-in subject (backend_manager.lua:365-366); offline saves bind it as account_sub.
local function signed_in_account()
	local ok, id = pcall(Managers.backend.account_id, Managers.backend)
	return ok and id or nil
end

local function prepare(state_main_menu, profiles)
	local MasterItems = require("scripts/backend/master_items")
	local TalentLayoutParser = require("scripts/ui/views/talent_builder_view/utilities/talent_layout_parser")
	local lua = rawget(_G, "Mods") and Mods.lua

	return Plan.prepare({
		-- Set by FullSoloOffline's early.lua at descriptor time.
		offline = rawget(_G, "FULLSOLO_OFFLINE"),
		io = lua and lua.io,
		json = rawget(_G, "cjson"),
		dir = SAVE_DIR,
		account_id = signed_in_account(),
		profiles = profiles,
		-- StateMainMenu.on_enter stores the account gear list and master items (state_main_menu.lua:28-30).
		-- Each gear entry carries its overrides, the weapon's skin and trinkets (master_items.lua:122-137).
		gear = state_main_menu._gear or {},
		catalogue = MasterItems.get_cached() or {},
		unlocks = require("scripts/settings/player/player_progression_unlocks"),
		parser = TalentLayoutParser,
		layout = require,
	})
end

local function item_name(master_id)
	local MasterItems = require("scripts/backend/master_items")
	local item = (MasterItems.get_cached() or {})[master_id]
	local localize = rawget(_G, "Localize")
	if type(item) == "table" and type(item.display_name) == "string" and localize then
		local ok, text = pcall(localize, item.display_name)
		if ok and type(text) == "string" and text ~= "" then
			return text
		end
	end
	return tostring(master_id):match("([^/]+)$") or tostring(master_id)
end

-- StateMainMenu._set_profiles runs on entry and on every refresh (state_main_menu.lua:71-75,203-220).
mod:hook_safe("StateMainMenu", "_set_profiles", function(self, profiles)
	if checked or type(profiles) ~= "table" or #profiles == 0 then
		return
	end
	checked = true

	local ok, plan, reason = pcall(prepare, self, profiles)
	if not ok then
		log("error %s", tostring(plan))
		return
	end
	if not plan then
		log("nothing planned: %s", tostring(reason))
		return
	end
	local lines = Plan.log_lines(plan)
	for _, line in ipairs(lines) do
		log("%s", line)
	end
	log("plan operatives=%d lines=%d", #plan.operatives, #lines)
	if Plan.has_changes(plan) then
		session = { state = self, account = plan.account }
		pending = plan
	end
end)

-- Consent ends with the main menu it was given in. The menu closes its own popups the same way on exit
-- (state_main_menu.lua:610-635; ui_manager.lua:1522-1526); a global popup outlives the state otherwise.
mod:hook_safe("StateMainMenu", "on_exit", function(self)
	if not session or session.state ~= self then
		return
	end
	session.ended = true
	pending = nil
	if popup_id then
		Managers.event:trigger("event_remove_ui_popup", popup_id)
		popup_id = nil
		log("popup removed: the main menu closed")
	end
end)

-- StateError logs the account out and waits for open popups (state_error.lua:6-56,65-70).
mod:hook_safe("StateError", "on_enter", function()
	if session then
		session.error = true
	end
end)

---@param plan table
---@param consent table the session the popup was shown in
local function apply(plan, consent)
	local state = consent.state
	local services = Managers.data_service
	Apply.run(plan, {
		profiles = services.profiles,
		talents = services.talents,
		-- Items.equip_weapon_skin and equip_weapon_trinket call it (items.lua:1185,1208).
		gear = services.gear,
		check = function()
			return Apply.consent_problem(consent, {
				offline = rawget(_G, "FULLSOLO_OFFLINE"),
				account_id = signed_in_account(),
			})
		end,
		log = log,
		notify = notify,
		item_name = item_name,
		-- The game's own refresh after a profile change (state_main_menu.lua:115-129,203-215).
		refresh = function()
			state:_refresh_profiles()
		end,
	})
end

local function show_popup(plan, consent)
	-- Options take unlocalized text with no_localization (constant_element_popup_handler.lua:513-522),
	-- title and description with *_unlocalized (:161-167, :273-283). Layout as main_menu_view.lua:804-845.
	local context = {
		title_text_unlocalized = "FullSolo: apply your offline builds?",
		description_text_unlocalized = Plan.describe(plan, item_name)
			.. "\n\nApply rearranges these operatives on your online account. It buys and spends nothing.",
		type = "warning",
		options = {
			{
				text = "Apply",
				no_localization = true,
				close_on_pressed = true,
				callback = function()
					popup_id = nil
					log("apply confirmed")
					apply(plan, consent)
				end,
			},
			{
				text = "Not now",
				no_localization = true,
				close_on_pressed = true,
				hotkey = "back",
				callback = function()
					popup_id = nil
					log("apply declined")
				end,
			},
		},
	}

	-- ui_manager.lua:1472-1512 queues the popup and hands its id to the callback.
	Managers.event:trigger("event_show_ui_popup", context, function(id)
		popup_id = id
	end)
	log("popup shown")
end

-- Waits until the main menu view is up with no popup or news view over it (ui_manager.lua:687-693,
-- 1464-1470; main_menu_background_view.lua:39 opens main_menu_view; main_menu_view.lua:602-610 news).
mod.update = function()
	if not pending or popup_id then
		return
	end
	local ui = Managers.ui
	if
		not ui
		or ui:handling_popups()
		or not ui:view_active("main_menu_view")
		or ui:is_view_closing("main_menu_view")
		or ui:view_active("news_view")
	then
		return
	end
	local plan = pending
	pending = nil
	local ok, err = pcall(show_popup, plan, session)
	if not ok then
		log("popup error %s", tostring(err))
	end
end

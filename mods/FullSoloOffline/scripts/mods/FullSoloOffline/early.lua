-- Offline startup and SoloPlay mission-launch experiment. Source citations use Darktide ba6c148f.
-- Install denials before reading local files: a missing dataset must never restore WAN transport.
local Promise = require("scripts/foundation/utilities/promise")
local BackendManager = require("scripts/foundation/managers/backend/backend_manager")
local AccountService = require("scripts/managers/data_service/services/account_service")
local state = { phase = "not-started", current = "descriptor", authenticated = false }
local Router

local function log(message)
	-- Game print treats its argument as a format string (foundation/utilities/log.lua:277-281).
	print((("[FullSoloOffline] " .. message):gsub("%%", "%%%%")))
end

-- Notices tell the player in game what FullSolo did. The notification feed shows a "default" message as
-- plain text (constant_element_notification_feed.lua:361-381,500-507). A notice waits until the feed has
-- registered for the event (event_manager.lua:10-20,60-67), so one from startup shows at the title screen.
local notices = {}
local function notify(text)
	log("NOTICE " .. text)
	if notices[#notices] ~= text then
		notices[#notices + 1] = text
	end
end
local function show_notices()
	local events = Managers.event and Managers.event._events
	if not (events and events.event_add_notification_message) then
		return
	end
	local pending = notices
	notices = {}
	for i = 1, #pending do
		pcall(Managers.event.trigger, Managers.event, "event_add_notification_message", "default", pending[i])
	end
end

local show_import

local function caller_state()
	local probe = rawget(_G, "FULLSOLO_PROBE")
	local current = probe and probe.current_state or state.current
	local debug_api = Mods.lua.debug
	local info = debug_api and debug_api.getinfo(4, "Sl")
	local caller = info and (info.short_src .. ":" .. tostring(info.currentline)) or "<unavailable>"
	return tostring(current), caller
end

local function rejection(label)
	local current, caller = caller_state()
	log("DENIED " .. label .. " state=" .. current .. " caller=" .. caller)
	return Promise.rejected({ code = 400, description = "FullSoloOffline denied " .. label })
end
local function unavailable_request(_, path, options)
	local method = options and options.method or "GET"
	if type(method) ~= "string" then
		method = "<invalid-method>"
	end
	local safe_path = Router and Router.display_path(path) or "<router-unavailable>"
	return rejection(method .. " " .. safe_path .. ": dataset unavailable")
end

-- backend_manager.lua:228-343,369-433,458-483,435-456. No original transport retained.
BackendManager.authenticate = function()
	return rejection("authenticate: dataset unavailable")
end
BackendManager.title_request = unavailable_request
BackendManager.url_request = unavailable_request
BackendManager.send_telemetry_events = function()
	return rejection("telemetry transport")
end
-- No request reaches the live account from here on. darktide-devkit's autopilot refuses its steps
-- that change the account (purchases, crafting, contracts, new operatives) unless this is set.
rawset(_G, "FULLSOLO_OFFLINE", true)
-- backend_manager.lua:57-59,365-367. Lua identity is distinct from native auth state.
BackendManager.authenticated = function()
	return state.authenticated
end
BackendManager.account_id = function()
	return state.account_id
end
-- backend_manager.lua:73-207 includes native update/retries; :493-523 starts native time sync.
-- state_game.lua:446 calls update every frame, which also shows waiting notices.
BackendManager.update = function(_, _, t)
	if notices[1] then
		show_notices()
	end
	if show_import then
		show_import()
	end
	if
		state.phase ~= "not-started"
		and state.phase ~= "resolved"
		and state.phase ~= "rejected"
		and (not state.last_wait or t - state.last_wait >= 5)
	then
		state.last_wait = t
		log("WAIT phase=" .. state.phase .. " state=" .. select(1, caller_state()))
	end
end
BackendManager.sync_time = function()
	return
end
log(
	"HOOK BackendManager authenticate/title_request/url_request/authenticated/account_id/update/sync_time/"
		.. "send_telemetry_events installed"
)
log("native pump/time sync/telemetry disabled")

local function guard(class_name, method, promise_result)
	local class = CLASSES[class_name]
	if not class or type(class[method]) ~= "function" then
		log("HOOK missing " .. class_name .. "." .. method .. "; startup refused")
		error("FullSoloOffline missing required hook " .. class_name .. "." .. method)
	end
	local label = class_name .. "." .. method
	local logged = false
	class[method] = function()
		if not logged then
			logged = true
			local current, caller = caller_state()
			log("DISABLED " .. label .. " state=" .. current .. " caller=" .. caller)
		end
		if promise_result then
			return Promise.rejected({ code = 400, description = "FullSoloOffline disabled " .. label })
		end
	end
	log("HOOK " .. label .. " installed (disabled)")
end

-- Void producer APIs are disabled, not acknowledged. Promise APIs reject, never fake success.
-- grpc/grpc_manager.lua:28-35,75-118. Unexpected connects reject; no gRPC.init call.
guard("GRPCManager", "connect_to_immaterium", true)
guard("GRPCManager", "update")
-- party_immaterium/party_immaterium_manager.lua:246-264,930-973. Keep initialized, not-started state.
guard("PartyImmateriumManager", "start", true)
guard("PartyImmateriumManager", "update")
-- presence/presence_manager.lua:75-81,428-515,711-729. No streams or platform advertisement.
guard("PresenceManager", "initialize")
guard("PresenceManager", "update")
guard("PresenceManager", "_update_platform_presence")
-- presence_manager.lua:731-736; entries can also be created lazily by get_presence (:225-241).
guard("PresenceManager", "_delete_platform_presence")
-- presence/presence_entry_immaterium.lua:78-100. Return a real rejection, not a pending stream.
guard("PresenceEntryImmaterium", "start_stream")
guard("PresenceEntryImmaterium", "first_update_promise", true)
-- presence/presence_manager.lua:225-242 answers the own account with the local entry, which it finds by
-- comparing gRPC.get_account_id; without a native sign-in that never matches, so the signed-in account got
-- the disabled stream above. HavocService.havoc_rank_cadence_high logs that rejection (havoc_service.lua:
-- 424-445), and the true_level mod asks on every hub panel update (issue #39). Answer the Lua identity
-- (BackendManager.account_id above) as the stock code answers its own account; others stay disabled.
local PresenceManager = CLASSES.PresenceManager
local get_presence = PresenceManager.get_presence
PresenceManager.get_presence = function(self, account_id)
	if account_id ~= nil and account_id == state.account_id then
		local myself = self:presence_entry_myself()
		return myself, Promise.resolved(myself)
	end
	return get_presence(self, account_id)
end
log("HOOK PresenceManager.get_presence installed (signed-in account answered locally; original preserved)")
-- data_service/services/region_latency_service.lua:33-38; ping/ping_manager.lua:10-25.
guard("RegionLatencyService", "reload_cache", true)
guard("PingManager", "ping", true)
guard("PingManager", "update")
-- live_event/live_event_manager.lua:407-426,636-642. Avoid track/reward/wallet producers.
guard("LiveEventManager", "refresh")
guard("LiveEventManager", "update")
-- dlc/dlc_manager.lua:37-70,431-439. Preserve ownership state; do not reconcile commerce.
guard("DLCManager", "initialize")
guard("DLCManager", "update")
-- chat/chat_manager.lua:84-104,126-154,286-343. No Vivox connector/login/pump.
guard("ChatManager", "initialize")
guard("ChatManager", "login")
guard("ChatManager", "update")
-- telemetry/telemetry_manager.lua:84-98,100-116,152-211, including shutdown post_batch.
guard("TelemetryManager", "update")
guard("TelemetryManager", "register_event")
guard("TelemetryManager", "post_batch")
-- save/save_manager.lua:69-81. Run 6 implements no persistence, including Steam Cloud.
guard("SaveManager", "queue_save")
guard("SaveManager", "save")
-- achievements/achievements_manager.lua:277-286 does not await these leaf write promises.
-- achievements/platforms/steam_platform_achievement.lua:33-40,49-61 writes via Steam IPC.
guard("SteamPlatformAchievement", "unlock", true)
guard("SteamPlatformAchievement", "set_progress", true)
-- state_title.lua:441-527,632-641 exposes the title synchronization wait.
local StateTitle = CLASSES.StateTitle
local title_update = StateTitle.update
local function observe_title(self, t, ...)
	state.current = "StateTitle"
	if self._backend_data_synced == false and (not state.title_wait_t or t - state.title_wait_t >= 5) then
		state.title_wait_t = t
		log("WAIT title backend synchronization pending=true caller=StateTitle.update")
	elseif self._backend_data_synced == true and state.phase ~= "resolved" then
		state.phase = "resolved"
		log("TITLE backend synchronization resolved")
	end
	return ...
end
StateTitle.update = function(self, dt, t)
	return observe_title(self, t, title_update(self, dt, t))
end
log("HOOK StateTitle.update installed (wait observation; original preserved)")
log("gRPC disabled; commerce omitted; save writes only to the FullSolo local save")
local native_ok, native_state = pcall(Backend.is_authenticated)
log(
	"AUTH native_authenticated="
		.. (native_ok and tostring(native_state) or "unavailable")
		.. " lua_identity_available=false (no native authentication requested)"
)

Router = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/router")
if type(Router) ~= "table" then
	error("FullSoloOffline router unavailable; startup refused")
end
local Save = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/save")
if type(Save) ~= "table" then
	error("FullSoloOffline save unavailable; startup refused")
end
local Creation = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/creation")
if type(Creation) ~= "table" then
	error("FullSoloOffline creation unavailable; startup refused")
end
-- character_create.lua:1435 ids new operatives with Application.guid; the game's require reads the
-- archetype, weapon unlock and weapon template settings only while an operative is created.
-- DLC ownership as the class selection decides it (DLCUtils.is_archetype_available, dlc_utils.lua:50-75):
-- DLCManager.is_owner_of (dlc_manager.lua:82-118) owns a DLC when the account manager owns any of its
-- product ids for the auth method. On Steam that answer is Steam.is_subscribed, resolved at once
-- (account_manager_steam.lua:71-75); an answer still pending here counts as not owned.
local function owns_dlc(dlc_id)
	local DLCUtils = require("scripts/utilities/dlc_utils")
	for _, product_id in pairs(DLCUtils.get_ids_for_auth_method(dlc_id, Backend.get_auth_method())) do
		local answer = Managers.account:is_owner_of(product_id)
		if answer:is_fulfilled() and type(answer.value) == "table" and answer.value.is_owner == true then
			return true
		end
	end
	return false
end
local creation = Creation.new(require, function()
	return Application.guid()
end, owns_dlc)
local Stores = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/stores")
if type(Stores) ~= "table" then
	error("FullSoloOffline stores unavailable; startup refused")
end
-- Store rotations follow the client's own clock: store_front.lua:114-118 and vendor_view_base.lua:633-643
-- compare currentRotationEnd with get_server_time, which is os.time() * 1000 without a time sync
-- (backend_manager.lua:554-562; sync_time is disabled above). Settings are read while a store is served.
local stores = Stores.new(require, function()
	return Application.guid()
end, function()
	return Managers.backend:get_server_time()
end)
local mod_dir = "./../mods/FullSoloOffline/"
local import_dir = mod_dir .. "import/"
local json = { encode = cjson.encode, decode = cjson.decode }
local io = Mods.lua.io -- DML binaries/mod_loader:19-33 retains io after the global is removed.
local function read_json(path)
	local bytes = Save.read_file(io, path)
	if not bytes then
		return bytes
	end
	-- cjson is a game global: backend_manager.lua:244; no decoder dependency added.
	local ok, value = pcall(json.decode, bytes)
	if not ok then
		return false
	end
	return value
end
-- The hub's mission board (issue #12): boards generated per rotation of the same clock, with story entries
-- from the captured campaigns list.
local Missions = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/missions")
if type(Missions) ~= "table" then
	error("FullSoloOffline missions unavailable; startup refused")
end
local function new_missions(data)
	return Missions.new(require, Stores.generator, function()
		return Managers.backend:get_server_time()
	end, data.campaigns, data.expedition_tracks)
end
-- Havoc (issue #12): orders on the captured settings' rank system, each carrying the data string the game's
-- own generator writes (utilities/havoc.lua:16-135), read while an order is made in the hub. The account's
-- captured online Havoc state seeds the first order (havoc.lua Havoc.seed). It is read here, not by
-- Router.load: served as captured, a past week's unrewarded status would send the view to synchronize
-- rewards (havoc_background_view.lua:276-277).
local Havoc = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/havoc")
if type(Havoc) ~= "table" then
	error("FullSoloOffline havoc unavailable; startup refused")
end
local function load_dataset(dir, complete)
	local seen, missing = {}, false
	local function read(filename)
		seen[filename] = true
		local body = read_json(dir .. filename)
		if not body then
			missing = true
			log("DATA " .. filename .. " missing or invalid-json")
		end
		return body or nil
	end
	local data, manifest = Router.load(read)
	local havoc_captured = {}
	if type(manifest) == "table" and type(manifest.files) == "table" then
		for key, name in pairs({
			orders = "havoc_orders",
			summary = "havoc_summary",
			latest = "havoc_latest",
			status = "havoc_status",
		}) do
			if manifest.files[name .. ".json"] then
				havoc_captured[key] = read(name .. ".json")
			end
		end
		if complete then
			for name in pairs(manifest.files) do
				if not name:match("^[%w_%.%-]+%.json$") or name:find("..", 1, true) then
					return nil
				end
				if not seen[name] then
					read(name)
				end
			end
		end
	end
	local valid = Router.validate(data, manifest)
	if complete and (missing or not valid) then
		return nil
	end
	local havoc, havoc_problem = Havoc.new(require, data.havoc_settings, function(rank)
		return require("scripts/utilities/havoc").generate_havoc_data(rank)
	end, function()
		return Managers.backend:get_server_time()
	end, function()
		return Application.guid()
	end, havoc_captured)
	return {
		data = data,
		manifest = manifest,
		havoc = havoc,
		havoc_problem = havoc_problem,
		binding = valid and {
			capture_sha256 = manifest.capture_sha256,
			account_sub = data.authentication.sub,
			offline_import_id = manifest.offline_import_id,
		} or nil,
		validate = function(saved_state)
			return Router.validate_state(data, saved_state, creation, havoc)
		end,
		migrate = function(saved_state)
			return Router.migrate_gear_ids(data, saved_state, Stores.gear_id)
		end,
	}
end

local Import = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/import")
if type(Import) ~= "table" then
	error("FullSoloOffline import unavailable; startup refused")
end
-- The launcher may have stopped between its two directory renames. The base is still
-- available under import/base, and the same slot tag selects the staged dataset.
local base_dir = mod_dir .. "data/"
if
	Save.read_file(io, base_dir .. "manifest.json") == nil and Save.read_file(io, import_dir .. "base/manifest.json")
then
	base_dir = import_dir .. "base/"
end
local selected = assert(load_dataset(base_dir))
local store, pending
if selected.binding then
	selected, store, pending = Import.resolve(selected, {
		read_json = function(name)
			return read_json(import_dir .. name)
		end,
		read = function(name)
			return Save.read_file(io, import_dir .. name)
		end,
		load_staged = function()
			-- A malformed optional entry can fail while Router.load or Havoc builds its indexes.
			local ok, dataset = pcall(load_dataset, import_dir .. "data/", true)
			return ok and dataset or nil
		end,
		open = function(dataset, alternate)
			return Save.open(
				io,
				json,
				"./../mods/FullSoloSave/",
				dataset.binding,
				dataset.validate,
				log,
				dataset.migrate,
				alternate
			)
		end,
		notify = notify,
	})
	if not store then
		log("STARTUP refused: local save unavailable; native auth remains inactive")
		notify(
			"FullSolo is not running: it refused the local save. The [FullSoloOffline] lines in the game log say why."
		)
		return
	end
end
local data, manifest, havoc, havoc_problem = selected.data, selected.manifest, selected.havoc, selected.havoc_problem
local missions = new_missions(data)
if havoc then
	log(
		"HAVOC seed rank="
			.. havoc.seed.rank
			.. " charges="
			.. havoc.seed.charges
			.. " highest="
			.. havoc.seed.highest
			.. " week="
			.. (havoc.seed.week or "none")
			.. " week_rank="
			.. havoc.seed.week_rank
			.. " from="
			.. havoc.seed.source
	)
else
	log("HAVOC unavailable (" .. havoc_problem .. ")")
end
-- Router.new revalidates, logs each dataset problem and returns nil before using a missing store.
local router =
	Router.new(data, manifest, Promise, log, caller_state, store, creation, stores, require, notify, missions, havoc)
if not router then
	log("STARTUP refused: required dataset fields unavailable; native auth remains inactive")
	notify(
		"FullSolo is not running: its offline data is incomplete. The [FullSoloOffline] lines in the game log say why."
	)
	return
end
if pending then
	-- Each offered operative and the account changes are separate choices, one popup each (issue #38).
	-- Import.answers decides between the accept marker the next start commits and choice.json, which
	-- fullsolo.py apply_import_choice stages again with only the chosen parts and accepts before the next
	-- start. A declined part isn't offered again until a newer capture changes it.
	local steps = {}
	for _, operative in ipairs(pending.operatives) do
		steps[#steps + 1] = { operative = operative }
	end
	if pending.account and next(pending.account) ~= nil then
		steps[#steps + 1] = { account = pending.account }
	end
	local answers, asked = {}, 0
	local closing = "Darktide quits after your last choice if you import anything, and the next start brings it in."

	local function finish()
		local operatives, account, any = {}, nil, false
		for index, step in ipairs(steps) do
			if step.operative then
				operatives[step.operative.id] = answers[index]
			else
				account = answers[index]
			end
			any = any or answers[index]
		end
		local name, content = Import.answers(pending, store.generation, operatives, account)
		if name == "choice.json" then
			content = json.encode(content)
		end
		if not Save.write_verified(io, import_dir .. name, content) then
			notify("FullSolo could not save your import choice.")
		elseif any then
			-- The main menu's Quit Game confirmation calls this (system_view_content_list.lua:209-230).
			Application.quit()
		end
	end

	local function operative_text(operative)
		local lines = {}
		if operative.offline_progress then
			lines[1] = string.format(
				"%s (%s) progressed both online and offline: level %d offline, level %d online.",
				operative.name,
				operative.archetype,
				operative.offline_level,
				operative.online_level
			)
			lines[2] = "Importing replaces it with the online operative, and its offline progress is lost: "
				.. "experience, talents, loadout, contracts, story and threat level, and offline changes to its online gear."
		else
			lines[1] = string.format(
				"%s (%s) progressed online: level %d offline, level %d online.",
				operative.name,
				operative.archetype,
				operative.offline_level,
				operative.online_level
			)
			lines[2] = "Importing replaces its offline experience, talents, loadout, contracts, story, threat level "
				.. "and gear with the online ones."
		end
		lines[3] = "Keeping it offline leaves it as it is, and FullSolo won't offer this online progress again."
		lines[4] = closing
		return table.concat(lines, "\n")
	end

	-- What the online account gained since the offline data's recording (import.lua valid_summary).
	local function account_text(account)
		local lines = { "Importing adds what your account gained or spent online:" }
		local WalletSettings = require("scripts/settings/wallet_settings")
		local currencies = {}
		for currency in pairs(account.currencies or {}) do
			currencies[#currencies + 1] = currency
		end
		table.sort(currencies)
		for _, currency in ipairs(currencies) do
			local settings = WalletSettings[currency]
			local name = settings and Localize(settings.display_name) or currency
			lines[#lines + 1] = string.format("%s %+d", name, account.currencies[currency])
		end
		if account.items then
			lines[#lines + 1] = string.format("%d new item(s)", account.items)
		end
		if account.penances then
			lines[#lines + 1] = "Penance progress"
		end
		if account.havoc then
			lines[#lines + 1] = "Havoc rank and orders"
		end
		lines[#lines + 1] = "Your offline balances keep what you earned offline. Keeping offline leaves the account "
			.. "as it is, and FullSolo won't offer these changes again for this recording."
		lines[#lines + 1] = closing
		return table.concat(lines, "\n")
	end

	local function answer(index, import)
		answers[index] = import
		if index == #steps then
			show_import = nil
			finish()
		end
	end

	show_import = function()
		local ui = Managers.ui
		-- Let the stock news view and any other popup, the previous choice's included, finish first
		-- (main_menu_view.lua:605; ui_manager.lua:687-689,1464-1507; constant_element_popup_handler.lua:516
		-- accepts raw labels; :366-376 runs a button's callback before it closes the popup).
		if not ui or not ui:view_active("main_menu_view") or ui:view_active("news_view") or ui:handling_popups() then
			return
		end
		if answers[asked] == nil and asked > 0 then
			return
		end
		asked = asked + 1
		local index, step = asked, steps[asked]
		Managers.event:trigger("event_show_ui_popup", {
			title_text_unlocalized = step.operative and ("Import " .. step.operative.name .. "'s online progress?")
				or "Import your account's online changes?",
			description_text_unlocalized = step.operative and operative_text(step.operative)
				or account_text(step.account),
			type = "warning",
			options = {
				{
					text = "Import",
					no_localization = true,
					close_on_pressed = true,
					callback = function()
						answer(index, true)
					end,
				},
				{
					text = "Keep offline",
					no_localization = true,
					close_on_pressed = true,
					hotkey = "back",
					callback = function()
						answer(index, false)
					end,
				},
			},
		})
	end
end
Router.install(BackendManager, router)
-- state_main_menu.lua:176-196 awaits this write before SoloPlay can start a mission.
require("scripts/backend/account").set_selected_character = router.select_character
log("HOOK Account.set_selected_character installed (captured operatives; saved when the local save is enabled)")
-- Steam in offline mode (issue #13); source lines in this block are Darktide 53cc427f. Steam.connected() is
-- native (presumably the client's logon to Steam, unverified), and only state_title.lua reads it (:54,270).
-- The start check turns a disconnected client into SteamOfflineError, fatal at boot and an error before
-- every sign-in (:51-63,80-82,596-599; steam_offline_error.lua:10-16). FullSolo signs in locally and
-- needs no Steam network, so it skips that report only while Steam is offline; online the original runs.
-- Installed after the router: a refused startup keeps the stock error. Steam.connected itself is left
-- alone, so with Steam offline the legal check asks for the EULA in game (:270-328); the router keeps the
-- player's acceptance in the local save. Ownership stays with the Steam client's own answer
-- (account_manager_steam.lua:71-75 via dlc_manager.lua:82-118); nothing here unlocks.
local steam = rawget(_G, "Steam")
if steam then
	local check_start_requirements = StateTitle._check_start_requirements
	StateTitle._check_start_requirements = function(self, is_booting)
		if steam.connected() then
			return check_start_requirements(self, is_booting)
		end
		log(
			"STEAM offline; title continues without the Steam connection check is_booting="
				.. tostring(is_booting == true)
		)
		return true
	end
	log(
		"HOOK StateTitle._check_start_requirements installed (Steam offline only; steam_connected="
			.. tostring(steam.connected())
			.. ")"
	)
end
-- Penance progress in the coop missions this client hosts (issue #11). Without it missions play as before.
local penance_ok, penances = pcall(function()
	local Penances = Mods.file.dofile("FullSoloOffline/scripts/mods/FullSoloOffline/penances")
	return Penances.install(router, log, require)
end)
if not penance_ok then
	log("PENANCE tracking unavailable (" .. tostring(penances) .. ")")
	penances = nil
end
-- game_mode_coop_complete_objective.lua:153-161 runs once per mission end on the local host
-- (SoloPlay does not hook it). require returns the class table GameModeManager instantiates later
-- (game_mode_manager.lua:9-14), so the wrapper applies to every coop mission.
local GameModeCoopCompleteObjective = require("scripts/managers/game_mode/game_modes/game_mode_coop_complete_objective")
local gamemode_complete = GameModeCoopCompleteObjective._gamemode_complete
-- Plasteel and diamantine exactly as hud_element_tactical_overlay.lua:2035-2044 counts them.
local function collected_material(material_type)
	local pickup_system = Managers.state.extension:system("pickup_system")
	local collected_materials = pickup_system:get_collected_materials()
	local small_value = Managers.backend:session_setting("craftingMaterials", material_type, "small", "value")
	local large_value = Managers.backend:session_setting("craftingMaterials", material_type, "large", "value")
	local small_count = collected_materials[material_type] and collected_materials[material_type].small or 0
	local large_count = collected_materials[material_type] and collected_materials[material_type].large or 0
	return small_count * small_value + large_count * large_value
end
-- Contract task counts (issue #30; router contract_gain) from the stats session penances.lua hosts for the
-- mission: the operative's stats the tactical overlay adds to kill tasks (contract_settings.lua:18-23,73-90;
-- hud_element_tactical_overlay_blueprints.lua:462-471) and its deaths (stat_definitions.lua:1497-1510), and
-- the team's carried grimoires and tomes (:3545-3606). nil without a tracked stats user 1.
local CONTRACT_USER_STATS = {
	"team_cultist_killed_with_melee",
	"team_cultist_killed_with_ranged",
	"team_renegade_killed_with_melee",
	"team_renegade_killed_with_ranged",
	"session_boss_kills",
	"session_deaths",
}
local CONTRACT_TEAM_STATS = { "grimoire_carried", "scriptures_carried" }
local function contract_stats()
	local stats = Managers.stats
	if not (stats and stats:has_session() and stats:is_tracking_user(1)) then
		return nil
	end
	local values = {}
	for _, name in ipairs(CONTRACT_USER_STATS) do
		values[name] = stats:read_user_stat(1, name)
	end
	for _, name in ipairs(CONTRACT_TEAM_STATS) do
		values[name] = stats:read_team_stat(name)
	end
	return values
end
-- The end-of-round card of a mission item reward. end_player_view.lua:349-527,588-612 builds a weaponDrop
-- card from rewards[1].master_id and its overrides (rarity, baseItemLevel), named as
-- progression_manager.lua:857-917 renames the server's card. Offline the original's fetch_session_report
-- (progression_manager.lua:71-84) takes SoloPlay's local report, set synchronously with character.rewards
-- = {} (SoloPlay workarounds/session_report.lua:62-144); end_view.lua:305-316 hands that table to the
-- summary view later. That path skips _parse_report, where the online drop invalidates the gear cache
-- (progression_manager.lua:459-466), so drop the cache here (gear_service.lua:75-91).
local function show_drop(drop)
	local report = Managers.progression and Managers.progression._session_report
	local character = type(report) == "table" and report.character
	if type(character) ~= "table" or character.local_session_report ~= true or type(character.rewards) ~= "table" then
		log("REWARD drop card skipped (no local session report)")
	else
		character.rewards[#character.rewards + 1] = {
			kind = "weaponDrop",
			rewards = {
				{
					gear_id = drop.gear_id,
					master_id = drop.master_id,
					reward_type = "gear",
					source = "weaponDrop",
					amount_gained = 0,
					overrides = drop.overrides,
				},
			},
		}
		log("REWARD drop card added")
	end
	local data_service = Managers.data_service
	if data_service and data_service.gear then
		data_service.gear:invalidate_gear_cache()
	end
end
-- SoloPlay hides every summary widget for its local report and skips the experience bar's setup (SoloPlay
-- workarounds/session_report.lua:156-167). With FullSolo's experience in the report, the bar is set up as
-- end_player_view.lua:336-346 does and its four widgets are shown again; the wallets stay hidden, since
-- the local report has no salary card for them. The wrapper goes around on_enter, which runs that setup
-- (:52-76): SoloPlay's hook on the setup is applied when the view is first created (dmf hooks.lua:548-562),
-- which may be after this wrapper, so a wrapper on the setup itself could end up inside that hook.
local experience_bar_installed = false
local function show_experience_bar()
	if experience_bar_installed then
		return
	end
	experience_bar_installed = true
	local EndPlayerView = require("scripts/ui/views/end_player_view/end_player_view")
	local on_enter = EndPlayerView.on_enter
	EndPlayerView.on_enter = function(self, ...)
		on_enter(self, ...)
		local report = self._session_report
		local settings = type(report) == "table" and report.local_session_report and report.experience_settings
		if not settings then
			return
		end
		self._current_level = report.start_character_level
		self._starting_experience = report.starting_experience
		self._max_level = settings.max_level
		self._max_level_experience = settings.max_level_experience
		self._experience_table = settings.experience_table
		local widgets = self._widgets_by_name
		for _, name in ipairs({ "progress_bar", "current_level_text", "next_level_text", "character_progress_text" }) do
			widgets[name].visible = true
		end
		self:_update_experience_bar(0)
		widgets.experience_gain.visible = false
	end
end
-- The summary closes once the host's game score end time passes (state_game_score.lua:84-100), which
-- _calculate_game_score_end sums from the participants' reward cards plus fixed delays
-- (progression_manager.lua:1132-1222). SoloPlay's participants carry no cards (workarounds/session_report.lua:
-- 98-109,140), which leaves FullSolo's cards no time (run 28b: the summary closed 7 s after it opened). The
-- local participant gets one card per card the summary shows, and the end time is calculated again.
local function retime_summary()
	local progression = Managers.progression
	local report = progression and progression._session_report
	local character = type(report) == "table" and report.character
	local participants = type(report) == "table"
		and type(report.eor) == "table"
		and type(report.eor.team) == "table"
		and report.eor.team.participants
	if type(character) ~= "table" or character.local_session_report ~= true or type(participants) ~= "table" then
		return
	end
	local cards = {}
	for _, card in ipairs(character.rewards or {}) do
		-- _get_level_up_card_time reads level and rewards of the backend's levelUp card (progression_manager.lua:
		-- 1224-1248); the backend card's rewards are empty, the weapon unlocks are counted from the level.
		cards[#cards + 1] = card.kind == "levelUp" and { kind = "levelUp", level = card.level, rewards = {} }
			or { kind = card.kind }
	end
	for _ = 1, #(character.mastery_rewards or {}) do
		cards[#cards + 1] = { kind = "track" }
	end
	local account_id = Managers.player:local_player(1):account_id()
	for _, participant in ipairs(participants) do
		if participant.accountId == account_id then
			participant.rewardCards = cards
		end
	end
	progression:_calculate_game_score_end()
end
-- The experience card and the new level (issue #28). Online _parse_report fills them from the report's
-- xp card, which opens every report of the online record, and from the operative's progression
-- (progression_manager.lua:95-108,439-445,789-798,857-917). SoloPlay's local report has neither, so the
-- summary skipped the card and the end view kept the old level (end_view.lua:1075-1083). FullSolo adds the
-- card as _parse_reward_cards leaves it (end_player_view_blueprints.lua:495-522 reads the details), the
-- settings and totals _setup_progress_bar reads (end_player_view.lua:303-347), and the new level on the
-- profile and on the player's participant entry. The start level stays SoloPlay's, the profile's level
-- when the mission ended. Each level gained gets the record's level-up card, { kind = "levelUp", target =
-- "character", level, rewards = {} }, after the xp card, with the archetype's weapon unlocks of that level
-- that _parse_reward_cards adds (progression_manager.lua:913-915,950-971); the summary shows one card per
-- unlock (end_player_view.lua:376-388).
local function show_experience(experience)
	local progression = Managers.progression
	local report = progression and progression._session_report
	local character = type(report) == "table" and report.character
	if type(character) ~= "table" or character.local_session_report ~= true or type(character.rewards) ~= "table" then
		log("REWARD experience card skipped (no local session report)")
		return
	end
	-- The record's xp cards: { kind = "xp", rewards = { { rewardType = "xp", source = "salary", amount, details } } }.
	table.insert(character.rewards, 1, {
		kind = "xp",
		rewards = {
			{
				reward_type = "xp",
				source = "salary",
				amount_gained = experience.gained,
				details = {
					from_circumstance = experience.from_circumstance,
					from_side_mission = experience.from_side_mission,
					from_side_mission_bonus = 0,
					from_total_bonus = 0,
					total = experience.gained,
				},
			},
		},
	})
	local start_level = character.start_character_level
	for level = start_level + 1, experience.level do
		local card = { kind = "levelUp", target = "character", level = level, rewards = {} }
		progression:_add_level_up_unlocks_to_card(card)
		table.insert(character.rewards, 1 + level - start_level, card)
	end
	local curve = experience.curve
	character.experience_settings =
		{ experience_table = curve, max_level = #curve, max_level_experience = curve[#curve] }
	character.starting_experience = experience.start_xp
	character.current_experience = experience.current_xp
	character.experience_gained = experience.gained
	character.current_character_level = experience.level
	local profile = progression:_get_profile()
	if profile then
		profile.current_level = experience.level
	end
	local account_id = Managers.player:local_player(1):account_id()
	local participants = type(report.eor) == "table"
		and type(report.eor.team) == "table"
		and report.eor.team.participants
	for _, participant in ipairs(type(participants) == "table" and participants or {}) do
		for _, entry in ipairs(participant.accountId == account_id and participant.progression or {}) do
			if entry.type == "character" then
				entry.currentLevel, entry.startXp, entry.currentXp =
					experience.level, experience.start_xp, experience.current_xp
			end
		end
	end
	show_experience_bar()
	log("REWARD experience card added level=" .. start_level .. "->" .. experience.level)
end
-- Weapon mastery on the end-of-round card and its tier claims, as _parse_report does online with the
-- report's track cards (progression_manager.lua:287-354), which the local report skips. `rewards` are
-- the router's credited tracks in the shape _get_mastery_rewards builds (:493-529). The weapon slot
-- without a credited track gets the zero-gain entry of :307-327; then every entry gets exp_per_level
-- (mastery.lua:86-103) and claim_levels_by_new_exp claims the tiers its saved xp reaches
-- (mastery_service.lua:537-604, through the adapter's tier-claim route). end_player_view.lua:426-475
-- reads mastery_rewards when the summary view opens, after these promises settle.
local function show_mastery(rewards)
	local Mastery = require("scripts/utilities/mastery")
	local progression = Managers.progression
	local service = Managers.data_service and Managers.data_service.mastery
	if not progression or not service then
		log("REWARD mastery card skipped (mastery service unavailable)")
		return
	end
	local report = progression._session_report
	local character = type(report) == "table" and report.character
	local mastery_rewards = {}
	for i = 1, #rewards do
		mastery_rewards[i] = rewards[i]
	end
	if type(character) == "table" and character.local_session_report == true then
		character.mastery_rewards = mastery_rewards
		log("REWARD mastery card added tracks=" .. #rewards)
	else
		log("REWARD mastery card skipped (no local session report)")
	end
	local weapon_slots = { slot_primary = true, slot_secondary = true }
	local mastery_promises = {}
	for i = 1, #mastery_rewards do
		weapon_slots[mastery_rewards[i].weapon_slot] = nil
		mastery_promises[i] = service:get_mastery(mastery_rewards[i].trackId)
	end
	-- progression_manager.lua:800-810: the backend profile, else the local player's in a dummy report.
	local profile = progression:_get_profile()
	for slot in pairs(weapon_slots) do
		local item = profile and profile.loadout and profile.loadout[slot]
		if item then
			mastery_promises[#mastery_promises + 1] = service
				:get_mastery_by_pattern(item.parent_pattern)
				:next(function(mastery_data)
					mastery_rewards[#mastery_rewards + 1] = {
						gainedXp = 0,
						weapon_slot = slot,
						startXp = mastery_data.current_xp,
						trackId = mastery_data.id,
						masteryId = item.trait_category,
					}
					return Promise.resolved(mastery_data)
				end)
		end
	end
	local claims = 0
	Promise.all(unpack(mastery_promises))
		:next(function(masteries_data)
			local claim_promises = {}
			for i = 1, #mastery_promises do
				local mastery_data = masteries_data[i]
				-- get_mastery resolves {} for an unknown track (mastery_service.lua:413-415); nothing to claim.
				if type(mastery_data) == "table" and next(mastery_data) ~= nil and mastery_rewards[i] then
					local mastery_reward = mastery_rewards[i]
					mastery_reward.exp_per_level = Mastery.get_weapon_xp_per_level(mastery_data)
					if mastery_reward.gainedXp == 0 then
						mastery_reward.startXp = mastery_data.current_xp or 0
					end
					claim_promises[#claim_promises + 1] = service:claim_levels_by_new_exp(mastery_data)
				end
			end
			claims = #claim_promises
			return Promise.all(unpack(claim_promises))
		end)
		:next(function(claimed)
			-- claim_levels_by_new_exp resolves the refreshed track after claiming, else nothing (:587-603).
			local count = 0
			for i = 1, claims do
				if claimed[i] ~= nil then
					count = count + 1
				end
			end
			log("REWARD mastery claims settled tracks=" .. claims .. " claimed=" .. count)
			retime_summary()
		end)
		:catch(function()
			log("REWARD mastery claims failed")
		end)
end
-- Board missions (issue #12). Online the board's Play button sends the entry to the party's matchmaking
-- (mission_board_view.lua:1862-1892; mission_board_view_logic.lua:515-521; mission_board_service.lua:71-73
-- -> party_immaterium_manager.lua:1275-1293). Offline the entry is hosted locally instead.
-- start_local_mission(context, reward) is the reusable start: it hosts the mechanism context `context`
-- (mechanism_adventure.lua:60-109 reads mission_name, challenge, resistance, circumstance_name,
-- side_mission, mission_giver_vo_override and the optional havoc_data on a local host) in a new
-- singleplayer session from the hub, as SoloPlay starts its missions there (SoloPlay.lua:435-454):
-- reset the session (multiplayer_session_manager.lua:122-134), boot a singleplayer one (:136-144), and
-- once the boot is leaving the hub's game session (:300-314) change the mechanism and report all players
-- ready. `reward` is { entry = <board entry> }, { havoc = <activated Havoc mission id> } or nil; the mission
-- end settles it only when the mechanism running then is the one started here, so a later SoloPlay start
-- keeps the medians.
local local_start
local function start_local_mission(context, reward)
	local template = require("scripts/settings/mission/mission_templates")[context.mission_name]
	if not template then
		log("LOCAL start refused (unknown mission)")
		return false
	end
	local_start = nil
	local session = Managers.multiplayer_session
	local function launch()
		Managers.mechanism:change_mechanism(template.mechanism_name, context)
		-- mechanism_manager.lua:239-275 makes the new mechanism current.
		local_start = reward
			and { entry = reward.entry, havoc = reward.havoc, mechanism = Managers.mechanism:current_mechanism() }
		Managers.mechanism:trigger_event("all_players_ready")
	end
	session:reset("FullSolo local mission")
	session:boot_singleplayer_session()
	if not (Managers.state and Managers.state.game_session) then
		launch()
		return true
	end
	Promise.until_true(function()
		return session._session_boot ~= nil and session._session_boot.leaving_game_session == true
	end):next(launch)
	return true
end
local MissionBoardService = require("scripts/managers/data_service/services/mission_board_service")
MissionBoardService.start_mission = function(_, _, mission_id)
	local entry = type(mission_id) == "string" and missions.entry(mission_id)
	if not entry then
		-- Quickplay sends a QPCode instead of an id (mission_board_view_logic.lua:523-541).
		log("BOARD start refused (not on the local board) state=" .. select(1, caller_state()))
		notify("FullSolo starts only missions picked on its mission board; quickplay is unavailable offline")
		return
	end
	log(
		"BOARD start index="
			.. entry.displayIndex
			.. " map="
			.. entry.map
			.. " challenge="
			.. entry.challenge
			.. " resistance="
			.. entry.resistance
			.. " circumstance="
			.. entry.circumstance
			.. " side="
			.. (entry.sideMission or "none")
	)
	start_local_mission(Missions.context(entry), { entry = entry })
end
log("HOOK MissionBoardService.start_mission installed (board entries hosted locally)")
-- The board disables Play while the party's members are not all in the hub (mission_board_view.lua:
-- 1075-1079,863-889). That reads each member's presence (party_immaterium_manager.lua:1091-1103), which
-- stays unset offline because the presence producers are disabled above. Offline the party is the local
-- player alone; while the board is open in the hub that player is in the hub.
local PartyImmateriumManager = CLASSES.PartyImmateriumManager
local are_all_members_in_hub = PartyImmateriumManager.are_all_members_in_hub
PartyImmateriumManager.are_all_members_in_hub = function(self)
	local game_mode = Managers.state and Managers.state.game_mode
	local view_active = Managers.ui:view_active("mission_board_view")
		or Managers.ui:view_active("havoc_background_view")
		or Managers.ui:view_active("horde_play_view")
		or Managers.ui:view_active("expedition_view")
	if self:num_other_members() == 0 and view_active and game_mode and game_mode:game_mode_name() == "hub" then
		return true
	end
	return are_all_members_in_hub(self)
end
log(
	"HOOK PartyImmateriumManager.are_all_members_in_hub installed "
		.. "(alone in the hub at the mission board, Havoc, Psykhanium or expedition terminal)"
)
-- A terminal set to Private refuses a start without another strike team member (Darktide 185d23f0
-- mission_board_view.lua:1081-1085, horde_play_view.lua:550-553, expedition_view.lua:880-891). Offline
-- nobody can join, and the local start ignores the setting (MissionBoardService.start_mission and
-- wanted_mission_selected below), so the terminals start without that check. The toggles keep what the
-- player set: the board's per operative (mission_board_view_logic.lua:58-63), the Psykhanium's for the
-- account (horde_play_view.lua:186-191) and the expedition terminal's own (expedition_view.lua:26). The
-- views are loaded when the Mourningstar starts, once the game and other mods can hook them, and only
-- the private check changes: the board's private_error issue, and the other two terminals' private field
-- read as public while they check.
local private_check_skipped = false
local function skip_private_start_check()
	if private_check_skipped then
		return
	end
	private_check_skipped = true
	local MissionBoardView = require("scripts/ui/views/mission_board_view/mission_board_view")
	local poll_issue_localized = MissionBoardView._poll_issue_localized
	MissionBoardView._poll_issue_localized = function(self, issue_key, priority, should_add, ...)
		return poll_issue_localized(self, issue_key, priority, should_add and issue_key ~= "private_error", ...)
	end
	local HordePlayView = require("scripts/ui/views/horde_play_view/horde_play_view")
	local horde_can_start = HordePlayView._update_can_start_mission
	HordePlayView._update_can_start_mission = function(self, ...)
		local private = self._private_match
		self._private_match = false
		local locked = horde_can_start(self, ...)
		self._private_match = private
		return locked
	end
	local ExpeditionView = require("scripts/ui/views/expedition_view/expedition_view")
	local expedition_can_start = ExpeditionView._update_can_start_mission
	ExpeditionView._update_can_start_mission = function(self, ...)
		local visibility = self._current_match_visibility
		self._current_match_visibility = "public" -- MATCH_VISIBILITY.public (expedition_view_definitions.lua:13)
		expedition_can_start(self, ...)
		self._current_match_visibility = visibility
	end
	log("HOOK mission board, Psykhanium and expedition terminal start checks installed (Private alone allowed)")
end
-- Havoc (issue #12): the play view activates the order, then hands the mission id to the party's
-- matchmaking (havoc_play_view.lua:495-523 -> party_immaterium_manager.lua:1275-1293), which ignores the
-- returned promise. The mission FullSolo activated (router.havoc_mission) is hosted locally instead. The
-- Psykhanium terminal (horde_play_view.lua:244-250, issue #35) and the expedition terminal
-- (expedition_view.lua:1053-1058, issue #36) hand over a board entry's id the same way; that entry is
-- hosted locally as the board starts it. Any other id (the expedition terminal's quickplay code,
-- :1039-1052) goes to the original.
local wanted_mission_selected = PartyImmateriumManager.wanted_mission_selected
PartyImmateriumManager.wanted_mission_selected = function(self, backend_mission_id, ...)
	local context = type(backend_mission_id) == "string" and router.havoc_mission(backend_mission_id)
	if not context then
		local entry = type(backend_mission_id) == "string" and missions.entry(backend_mission_id)
		if not entry then
			return wanted_mission_selected(self, backend_mission_id, ...)
		end
		log(
			"BOARD start category="
				.. entry.category
				.. " map="
				.. entry.map
				.. " challenge="
				.. entry.challenge
				.. " resistance="
				.. entry.resistance
				.. " circumstance="
				.. entry.circumstance
		)
		if not start_local_mission(Missions.context(entry), { entry = entry }) then
			notify("FullSolo could not start this mission")
			return Promise.rejected({ description = "FullSoloOffline local board start refused" })
		end
		return Promise.resolved(nil)
	end
	local parsed = Havoc.parse(context.havoc_data)
	log(
		"HAVOC start rank="
			.. parsed.rank
			.. " map="
			.. parsed.mission
			.. " challenge="
			.. parsed.challenge
			.. " resistance="
			.. parsed.resistance
			.. " circumstances="
			.. #parsed.circumstances
	)
	if not start_local_mission(context, { havoc = backend_mission_id }) then
		notify("FullSolo could not start this Havoc mission")
		return Promise.rejected({ description = "FullSoloOffline local Havoc start refused" })
	end
	return Promise.resolved(nil)
end
log(
	"HOOK PartyImmateriumManager.wanted_mission_selected installed "
		.. "(activated Havoc missions and terminal board entries hosted locally)"
)
-- Darktide 185d23f0: expedition_service.lua:1287-1319 resolves nil without a positive bonus.
-- expedition_view_sidebar.lua:28-45 indexes the range and omits the bonus text when both bounds are absent.
local ExpeditionService = require("scripts/managers/data_service/services/expedition_service")
local get_quickplay_bonus = ExpeditionService.get_quickplay_bonus
ExpeditionService.get_quickplay_bonus = function(self)
	return get_quickplay_bonus(self):next(function(range)
		return range or {}
	end)
end
log("HOOK ExpeditionService.get_quickplay_bonus installed (empty range without a bonus)")
-- Havoc's Play button needs a party of the settings' minPrivateParticipants (havoc_play_view.lua:24,795-871;
-- backend/havoc.lua:213-219 reads it into min_participants). Offline the strike team is the player and Solo
-- Play's bots, so FullSolo's own rule lowers it to one; the served settings stay as captured.
local HavocBackend = require("scripts/backend/havoc")
local refresh_havoc_settings = HavocBackend.refresh_settings
HavocBackend.refresh_settings = function(self)
	return refresh_havoc_settings(self):next(function(settings)
		if
			type(settings) == "table"
			and type(settings.min_participants) == "number"
			and settings.min_participants > 1
		then
			log("HAVOC minimum participants " .. settings.min_participants .. " -> 1 (offline strike team)")
			settings.min_participants = 1
		end
		return settings
	end)
end
log("HOOK Havoc.refresh_settings installed (one participant offline)")
-- After a committed reward (router.mission_complete's result, nil when nothing was saved), once the mission's
-- session report exists: the end-of-round cards. Online the hub refetches wallets after a mission
-- (mechanism_hub.lua:120,137-140); offline that path is skipped, so drop the store service's cached wallets
-- (store_service.lua:384-401,421-429). Progression and profiles have no client cache to drop:
-- profiles_service.lua:27-88 refetches.
local function show_rewards(rewarded)
	if not rewarded then
		return
	end
	local data_service = Managers.data_service
	if data_service and data_service.store then
		data_service.store:invalidate_wallets_cache()
	end
	if rewarded.experience then
		show_experience(rewarded.experience)
	end
	if rewarded.drop then
		show_drop(rewarded.drop)
	end
	if rewarded.mastery and #rewarded.mastery > 0 then
		show_mastery(rewarded.mastery)
	end
	retime_summary()
end
-- The host's mission end: the original end, which fetches the session report, then the reward's cards.
local function settle_end(self, result, reason, original, rewarded)
	local value = original(self, result, reason)
	show_rewards(rewarded)
	return value
end
-- The mission end's local settlement: the won board entry's reward (missions.reward) and the activated
-- Havoc mission id, each nil for missions started elsewhere. The side mission counts as won when its
-- objective reached full progression (mission_objective_side.lua:43-72; mission_objective_base.lua:458-460);
-- grimoire and tome objectives stay active until the level ends (side_mission_objective_template.lua:33-59
-- evaluate_at_level_end; mission_objective_system.lua:205,469).
local function local_result(result)
	local started = local_start
	local_start = nil
	if not started or started.mechanism ~= Managers.mechanism:current_mechanism() then
		return nil, nil
	end
	local entry, side_done = started.entry, false
	if not entry or result ~= "won" then
		return nil, started.havoc
	end
	if entry.sideMission then
		local system = Managers.state.extension:system("mission_objective_system")
		for objective in pairs(system:active_objectives()) do
			if objective:name() == entry.sideMission and objective:max_progression_achieved() then
				side_done = true
			end
		end
	end
	return missions.reward(entry, side_done), started.havoc
end
GameModeCoopCompleteObjective._gamemode_complete = function(self, result, reason)
	if penances then
		penances.mission_ended(result)
	end
	local materials
	if result == "won" and store.enabled then
		materials = { plasteel = collected_material("plasteel"), diamantine = collected_material("diamantine") }
	end
	-- difficulty_manager.lua:68-70,85-91; the mission and its circumstance name a story mission (issue #28),
	-- challenge and resistance the threat level it counts for (issue #29); stats count contract tasks (#30).
	local board, havoc_mission = local_result(result)
	local played = {
		mission_name = Managers.state.mission:mission_name(),
		circumstance_name = Managers.state.circumstance:circumstance_name(),
		resistance = Managers.state.difficulty:get_resistance(),
		stats = result == "won" and contract_stats() or nil,
	}
	local rewarded =
		router.mission_complete(self, result, Managers.state.difficulty:get_challenge(), materials, board, played)
	if havoc_mission then
		router.havoc_complete(havoc_mission, result)
	end
	return settle_end(self, result, reason, gamemode_complete, rewarded)
end
log("HOOK GameModeCoopCompleteObjective._gamemode_complete installed (local reward; original preserved)")
-- Mortis Trials (issue #35) and expeditions (issue #36) end in their own game modes, whose
-- _gamemode_complete fetches the session report as the coop mode's does (game_mode_survival.lua:288-308;
-- game_mode_expedition.lua:694-745), so SoloPlay's local report carries the cards here too. Both modes win
-- by complete(): a trial's last wave (game_mode_survival.lua:422-425,240-242), an expedition's extraction
-- (game_mode_expedition.lua:2028-2033,632-638). FullSolo's reward rule (docs/validation.md): a win pays the
-- board entry's credits and xp (missions.reward), or the challenge medians for a mission started elsewhere
-- (SoloPlay's menu); a loss pays nothing. No materials and no story, threat level or contract progress
-- (played nil): online pay per wave, loot and those counts for these modes are unrecorded.
local NO_MATERIALS = { plasteel = 0, diamantine = 0 }
local function terminal_complete(original, before_reward)
	return function(self, result, reason)
		local board = local_result(result)
		if before_reward then
			before_reward(self, result)
		end
		local rewarded =
			router.mission_complete(self, result, Managers.state.difficulty:get_challenge(), NO_MATERIALS, board, nil)
		return settle_end(self, result, reason, original, rewarded)
	end
end
local GameModeSurvival = require("scripts/managers/game_mode/game_modes/game_mode_survival")
GameModeSurvival._gamemode_complete = terminal_complete(GameModeSurvival._gamemode_complete)
log("HOOK GameModeSurvival._gamemode_complete installed (local reward; original preserved)")
-- A won expedition on a track node also counts for the node unlock guards (router.expedition_played): the
-- loot is the figure the mission server receives (game_mode_expedition.lua:708-724), the danger its
-- danger_settings.lua name (danger.lua:29).
local GameModeExpedition = require("scripts/managers/game_mode/game_modes/game_mode_expedition")
GameModeExpedition._gamemode_complete = terminal_complete(GameModeExpedition._gamemode_complete, function(self, result)
	local node_id = result == "won" and Managers.mechanism:current_mechanism():mechanism_data().node_id
	if not node_id then
		return
	end
	local loot_handler = self._loot_handler
	local loot = loot_handler
			and loot_handler:highest_loot_held_this_run() + loot_handler:collected_team_loot_by_stash_method(false)
		or 0
	local danger = require("scripts/utilities/danger").danger_by_difficulty(
		Managers.state.difficulty:get_challenge(),
		Managers.state.difficulty:get_resistance()
	)
	loot = math.floor(loot)
	local ok, problem = router.expedition_played(node_id, loot, danger and danger.name)
	log(ok and "EXPEDITION node played loot=" .. loot or "EXPEDITION node not counted (" .. tostring(problem) .. ")")
end)
log("HOOK GameModeExpedition._gamemode_complete installed (local reward; original preserved)")
-- A player who joins another player's session (issue #15, Realms) runs no _gamemode_complete: the end
-- conditions are evaluated only on the server (game_mode_manager.lua:370-388). The client learns the outcome
-- from rpc_game_mode_end_conditions_met (:408-412, registered for clients only at :41-43 and dispatched by
-- name, network_event_delegate.lua:135-137), sent once the server's game mode reports done after the outro
-- (game_mode_manager.lua:393-406). Each of the three modes sent rpc_fetch_session_report earlier,
-- from its _gamemode_complete when the outro began (game_mode_coop_complete_objective.lua:107,132,141,147,153-161;
-- game_mode_survival.lua:242,267,276-282,288-296; game_mode_expedition.lua:638,673,682-688,694-705), so
-- SoloPlay's local report normally exists here; without it the cards are skipped and logged.
-- FullSolo's joiner rule: the joiner earns as a mission started from SoloPlay's menu would, the challenge
-- medians plus, in a coop mission, the team's collected materials (pickup_system.lua:1215-1228 reads them on a
-- client) and its story, threat level and contract progress; trials and expeditions pay no materials, as on the
-- host. The joiner started no board entry or Havoc mission and holds no expedition node, so none of those
-- settle here. Outcomes other than won and lost ("n/a", network_lookup.lua:220-224) settle nothing.
local GameModeManager = require("scripts/managers/game_mode/game_mode_manager")
local end_conditions_met = GameModeManager.rpc_game_mode_end_conditions_met
-- game_mode_settings_coop_complete_objective.lua:12, game_mode_settings_survival.lua:12,
-- game_mode_settings_expedition.lua:13; true where the coop rule applies.
local JOINER_MODES = { coop_complete_objective = true, survival = false, expedition = false }
GameModeManager.rpc_game_mode_end_conditions_met = function(self, channel_id, outcome_id)
	end_conditions_met(self, channel_id, outcome_id)
	-- game_mode_manager.lua:166-172,430-432; the original set the outcome (:393-395).
	local name = self:game_mode_name()
	local coop = JOINER_MODES[name]
	local result = self:end_conditions_met_outcome()
	if coop == nil or (result ~= "won" and result ~= "lost") then
		return
	end
	log("JOINER settle result=" .. result .. " mode=" .. name)
	local materials, played = NO_MATERIALS, nil
	if coop then
		materials = result == "won"
				and store.enabled
				and { plasteel = collected_material("plasteel"), diamantine = collected_material("diamantine") }
			or nil
		played = {
			mission_name = Managers.state.mission:mission_name(),
			circumstance_name = Managers.state.circumstance:circumstance_name(),
			resistance = Managers.state.difficulty:get_resistance(),
			stats = result == "won" and contract_stats() or nil,
		}
	end
	show_rewards(
		router.mission_complete(
			self:game_mode(),
			result,
			Managers.state.difficulty:get_challenge(),
			materials,
			nil,
			played
		)
	)
end
log("HOOK GameModeManager.rpc_game_mode_end_conditions_met installed (joiner reward; original preserved)")
-- state_mission_server_exit.lua:41-43 hot-joins the hub after a mission. Offline that boot fails
-- (party_immaterium_hub_session_boot.lua:150-156, run 7a) and the client state has no other exit.
-- Leave as the system menu's Exit to main menu does (system_view_content_list.lua:402-411). The
-- state only tests the result, so returning the mission's session stops further calls.
-- The main menu then continues to the Mourningstar, as online, by pressing its Play button once it is
-- shown and enabled (e46b8926c main_menu_view.lua:1076,1115-1117,1130-1141), the callback a click runs.
-- The wrapper goes in at the first exit, when the view's class is loaded, around whatever function is
-- there then, so other mods' hooks on it stay in place.
local SessionManager = require("scripts/managers/multiplayer/multiplayer_session_manager")
local return_to_hub = false
local play_wrapper_installed = false
local function press_play_after_exit()
	if play_wrapper_installed then
		return
	end
	play_wrapper_installed = true
	local MainMenuView = require("scripts/ui/views/main_menu_view/main_menu_view")
	local update_play_button_state = MainMenuView._update_play_button_state
	MainMenuView._update_play_button_state = function(self)
		update_play_button_state(self)
		local button = self._widgets_by_name.play_button
		if
			return_to_hub
			and button
			and button.content.visible
			and not button.content.hotspot.disabled
			and self._is_main_menu_on_top
		then
			return_to_hub = false
			log("HUB pressing Play to return to the Mourningstar")
			button.content.hotspot.pressed_callback()
		end
	end
end
SessionManager.party_immaterium_hot_join_hub_server = function(self)
	log("EXIT no hub offline; leaving to the main menu state=" .. select(1, caller_state()))
	press_play_after_exit()
	return_to_hub = true
	self:leave("exit_to_main_menu")
	return self._session
end
log("HOOK MultiplayerSessionManager.party_immaterium_hot_join_hub_server installed (exit to main menu, then Play)")
-- StateMainMenu.update continues through find_available_session and, once a session boots, through
-- poll_available_session (state_main_menu.lua:565-580). Online that searches Immaterium for a hub
-- (multiplayer_session_manager.lua:213-233) and poll returns nothing (:225-227). Start the Mourningstar
-- locally instead: boot a singleplayer session (:136-144), switch to the hub mechanism, whose missing
-- server_channel makes this peer the owner (mechanism_manager.lua:239-275; mechanism_hub.lua:13-41),
-- report all players ready (mechanism_manager.lua:307) and hand the main menu the mechanism's
-- transitions (:277-297) until one yields a state. SoloPlay's mission launches return from its own
-- StateMainMenu.update hook before this stock code runs (SoloPlay.lua:281-326).
-- MechanismLeftSession searches for a session once the old one is gone (mechanism_left_session.lua:79-111):
-- after the training grounds (leave_to_hub, mechanism_onboarding.lua:141-142) and after Leave mission. Online
-- that joins the hub. Offline there is no session left for the hot-join hook above to leave, so StateLoading
-- would wait as stranded forever (state_loading.lua:177-188). Return the main menu as the mechanism's own
-- timeout does (:69-76) and press Play there. A mechanism change from inside its wanted_transition would
-- delete it mid-call (mechanism_manager.lua:142-156,282), so the hub starts from the main menu. Once it has
-- returned its last transition it stays current but is done (e46b8926c mechanism_left_session.lua:58-66;
-- mechanism_manager.lua:412-414), and the main menu's Play may start the hub.
local StateExitToMainMenu = require("scripts/game_states/game/state_exit_to_main_menu")
local poll_available_session = SessionManager.poll_available_session
local local_hub_pending = false
SessionManager.find_available_session = function(self)
	local mechanism = Managers.mechanism
	if mechanism:mechanism_name() == "left_session" and not mechanism:current_mechanism()._left_session_done then
		log("EXIT no hub offline after leaving a session; leaving to the main menu state=" .. select(1, caller_state()))
		press_play_after_exit()
		return_to_hub = true
		return StateExitToMainMenu, {}
	end
	log("HUB starting the Mourningstar locally state=" .. select(1, caller_state()))
	skip_private_start_check()
	return_to_hub = false
	local_hub_pending = true
	self:boot_singleplayer_session()
	mechanism:change_mechanism("hub", {})
	mechanism:trigger_event("all_players_ready")
	return self:poll_available_session()
end
SessionManager.poll_available_session = function(self)
	if not local_hub_pending then
		return poll_available_session(self)
	end
	local next_state, state_context = Managers.mechanism:wanted_transition()
	if next_state then
		local_hub_pending = false
	end
	return next_state, state_context
end
log("HOOK MultiplayerSessionManager.find_available_session/poll_available_session installed (local Mourningstar)")
---@diagnostic disable-next-line: duplicate-set-field -- Replaces the refusing stub now that the dataset loaded.
BackendManager.authenticate = function(self)
	self._initialized = false -- Never enable native pumping, even with a local Lua identity.
	state.authenticated = true
	state.account_id = router.account_id
	local ok, native = pcall(Backend.is_authenticated) -- Getter used at backend_manager.lua:58,312.
	log(
		"AUTH local-only native_authenticated="
			.. (ok and tostring(native) or "unavailable")
			.. " lua_identity_available=true"
	)
	return Promise.resolved(router.authentication())
end

-- account_service.lua:60-70 applies settings after the backend client resolves them.
local function resolve_settings()
	return Managers.backend.interfaces.game_settings:resolve_backend_game_settings():next(function()
		require("scripts/managers/error/error_codes").apply_backend_game_settings()
		Managers.telemetry:apply_backend_game_settings()
		Managers.package:apply_backend_game_settings()
		Managers.multiplayer_session:apply_backend_game_settings()
		Crashify.apply_backend_game_settings()
		-- account_service.lua:37-58, same two Windows settings, without logging values.
		if IS_WINDOWS then
			local settings = {
				{ GameParameters.subresource_tlsf_allocator_win32, "render_settings", "subresource_tlsf_allocator" },
				{ GameParameters.enable_direct_storage_debug_map, "direct_storage", "debug_map" },
			}
			for _, setting in ipairs(settings) do
				if Application.user_setting(setting[2], setting[3]) ~= setting[1] then
					Application.set_user_setting(setting[2], setting[3], setting[1])
					Application.save_user_settings()
				end
			end
		end
	end)
end

-- account_service.lua:73-175: retain real data consumers/WAN init; omit commerce and Immaterium.
-- This is local orchestration, not a successful native/gRPC authentication claim.
AccountService.signin = function(self)
	state.phase = "authentication"
	return Managers.backend
		:authenticate()
		:next(function(auth)
			state.phase = "WAN initialize"
			local connection = Managers.connection
			local wan_ok = true
			if connection.platform == "wan_client" then
				if connection:is_initialized() then
					connection:destroy_wan_client()
				end
				-- Same real call as the private _init_network_client (account_service.lua:23-35).
				log("WAN initialize invoking caller=AccountService.signin")
				wan_ok = connection:initialize_wan_client(auth.sub)
			end
			log("WAN initialize result=" .. tostring(wan_ok == true) .. " caller=AccountService.signin")
			if not wan_ok then
				return rejection("WAN initialize unmet dependency")
			end
			state.phase = "settings/items/migrations"
			local backend = Managers.backend.interfaces
			return Promise.all(
				backend.version_check:status(),
				resolve_settings(),
				require("scripts/backend/master_items").refresh(),
				backend.account:check_and_run_migrations(auth.sub),
				backend.crafting:refresh_all_costs(),
				backend.havoc:refresh_settings()
			):next(function(results)
				if not results[1] then
					return rejection("version gate")
				end
				state.phase = "profiles/onboarding"
				return Promise.all(
					Managers.data_service.profiles:fetch_all_profiles(),
					self:_has_created_first_character(),
					backend.account:get_has_completed_onboarding()
				):next(function(profile_results)
					local profiles = profile_results[1]
					self._has_completed_onboarding = profile_results[3] == true or profile_results[3] == "true"
					Managers.data_service.crafting:warm_trait_sticker_book_cache()
					state.phase = "resolved"
					log("SIGNIN resolved local-only; title synchronization pending")
					local count = type(profiles.profiles) == "table" and #profiles.profiles or 0
					notify(
						"FullSolo is running offline with "
							.. count
							.. " operatives"
							.. (
								store.enabled and "; your progress goes to the local save"
								or ", but the local save is off: changes are not kept"
							)
					)
					return {
						profiles = profiles.profiles,
						selected_profile = profiles.selected_profile,
						gear = profiles.gear,
						has_created_first_character = profile_results[2],
						account_id = auth.sub,
						migration_data = results[4],
					}
				end)
			end)
		end)
		:catch(function(error_data)
			log("SIGNIN rejected phase=" .. state.phase .. "; inspect first denial/unmet dependency")
			notify(
				"FullSolo could not sign in offline. After a game update, run Play online, start the game once and quit, "
					.. "then run Play offline."
			)
			state.phase = "rejected"
			-- Stock catch reports and resolves nil (account_service.lua:176-201); state_title.lua:595 expects nil.
			Managers.error:report_error(require("scripts/managers/error/errors/sign_in_error"):new(error_data))
		end)
end
log("HOOK AccountService.signin installed (local orchestration; real WAN initialization)")

local mod = get_mod("FullSoloProbe")
local probe = rawget(_G, "FULLSOLO_PROBE")

if not probe then
	print("[FullSoloProbe] SCRIPT early.lua state missing; descriptor hook did not run")

	return
end

local log = probe.log
local ITEMS_TIMEOUT_S = 120

probe.install_tracer()
log(
	"SCRIPT DMF script ran FRAME_INDEX=%s title_hook_fired=%s",
	tostring(rawget(_G, "FRAME_INDEX")),
	tostring(probe.title_hook_fired)
)

local capture = probe.capture

local function capture_write(kind, label, fields, data)
	if not capture then
		return false
	end

	local ok, written = pcall(capture.write, kind, label, fields, data)

	if not ok then
		log("CAPTURE write error %s %s: %s", kind, tostring(label), tostring(written))
	end

	return ok and written
end

mod:command("fs_mark", "FullSoloProbe: log a phase marker, e.g. /fs_mark mission start", function(...)
	local text = table.concat({ ... }, " ")

	log("MARK %s", text)
	mod:echo("FullSoloProbe marked: " .. text)
end)

mod:command("fs_trace", "FullSoloProbe: log the traced call summary", function()
	local order, stats = probe.order, probe.stats
	local calls = 0

	log("TRACE_BEGIN labels=%d", #order)

	for i = 1, #order do
		local label = order[i]
		local s = stats[label]

		calls = calls + s.count
		log(
			"TRACE %s count=%d first_frame=%s first_state=%s",
			label,
			s.count,
			tostring(s.first_frame),
			tostring(s.first_state)
		)
	end

	log("TRACE_END labels=%d calls=%d", #order, calls)
	capture_write("trace", "stats", { labels = #order, calls = calls }, { order = order, stats = stats })
	mod:echo(string.format("FullSoloProbe: %d labels, %d calls (see console log)", #order, calls))
end)

local function require_master_items()
	local ok, MasterItems = pcall(require, "scripts/backend/master_items")

	return ok and type(MasterItems) == "table" and MasterItems or nil
end

-- Writes game-side data structures that HTTP captures do not show in consumed form.
mod:command(
	"fs_dump",
	"FullSoloProbe: write master items, local profile and session report to the capture file",
	function()
		local written = {}
		local MasterItems = require_master_items()

		if MasterItems and MasterItems.get_cached then
			local ok, cached = pcall(MasterItems.get_cached)

			if ok and capture_write("dump", "master_items", nil, cached) then
				written[#written + 1] = "master_items"
			end
		end

		local managers = rawget(_G, "Managers")
		local player_manager = managers and managers.player
		local ok_player, player = pcall(function()
			return player_manager:local_player(1)
		end)

		if ok_player and player then
			local ok_profile, profile = pcall(player.profile, player)

			if ok_profile and capture_write("dump", "local_player_profile", nil, profile) then
				written[#written + 1] = "local_player_profile"
			end
		end

		local progression = managers and managers.progression

		if progression then
			local ok_report, report = pcall(progression.session_report, progression)

			if ok_report and capture_write("dump", "session_report", nil, report) then
				written[#written + 1] = "session_report"
			end
		end

		log("DUMP wrote %s to %s", table.concat(written, ","), capture and tostring(capture.path()) or "nothing")
		mod:echo("FullSoloProbe dump: " .. (#written > 0 and table.concat(written, ", ") or "nothing written"))
	end
)

-- Metadata item query, as scripts/settings/equipment/local_items_loader.lua runs it.
local items_query = nil

local function report_items(results, elapsed, query_type)
	if type(results) ~= "table" then
		log("ITEMS results type=%s", type(results))
		mod:echo("FullSoloProbe items: results type " .. type(results))

		return
	end

	local cjson = rawget(_G, "cjson")
	local rows, decoded, releasable, fallback = 0, 0, 0, 0
	local keys, decoded_rows = {}, {}

	for id, properties in pairs(results) do
		rows = rows + 1
		keys[rows] = id

		if cjson and type(properties) == "string" and properties ~= "" then
			local ok, item = pcall(cjson.decode, properties)

			if ok and type(item) == "table" then
				decoded = decoded + 1
				decoded_rows[id] = item

				if item.workflow_state == "RELEASABLE" then
					releasable = releasable + 1
				end

				if item.is_fallback_item == true then
					fallback = fallback + 1
				end
			end
		end

		if decoded_rows[id] == nil then
			decoded_rows[id] = properties
		end
	end

	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)

	local samples = {}

	for i = 1, math.min(5, rows) do
		samples[i] = probe.redact(tostring(keys[i]))
	end

	log(
		"ITEMS rows=%d decoded=%d releasable=%d fallback=%d cjson=%s elapsed=%.1fs",
		rows,
		decoded,
		releasable,
		fallback,
		tostring(cjson ~= nil),
		elapsed
	)
	capture_write("metadata", query_type, { rows = rows, decoded = decoded }, decoded_rows)
	log("ITEMS metadata_key_sample %s", table.concat(samples, " "))

	local cached = nil
	local MasterItems = require_master_items()

	if MasterItems and MasterItems.get_cached then
		local ok, result = pcall(MasterItems.get_cached)

		cached = ok and type(result) == "table" and result or nil
	end

	local summary

	if cached then
		local cached_total, present, missing, missing_ids, metadata_only = 0, 0, 0, {}, 0

		for id in pairs(cached) do
			cached_total = cached_total + 1

			if results[id] ~= nil then
				present = present + 1
			else
				missing = missing + 1

				if #missing_ids < 5 then
					missing_ids[#missing_ids + 1] = probe.redact(tostring(id))
				end
			end
		end

		for id in pairs(results) do
			if cached[id] == nil then
				metadata_only = metadata_only + 1
			end
		end

		log(
			"ITEMS master_cache=%d present_in_metadata=%d missing_from_metadata=%d metadata_only=%d",
			cached_total,
			present,
			missing,
			metadata_only
		)
		log("ITEMS missing_sample %s", table.concat(missing_ids, " "))
		summary = string.format("cache %d, present %d, missing %d", cached_total, present, missing)
	else
		log("ITEMS master_cache=nil")
		summary = "master cache nil"
	end

	mod:echo(
		string.format(
			"FullSoloProbe items: %d rows, %d decoded, %d releasable, %d fallback; %s",
			rows,
			decoded,
			releasable,
			fallback,
			summary
		)
	)
end

-- Optional type argument (e.g. /fs_items level) checks that Metadata answers at all.
mod:command("fs_items", "FullSoloProbe: count local Metadata rows of a type (default item)", function(query_type)
	query_type = query_type or "item"

	if items_query then
		mod:echo("FullSoloProbe items: query already running")

		return
	end

	local Metadata = rawget(_G, "Metadata")

	if not Metadata or not Metadata.execute_query_deferred then
		log("ITEMS Metadata global missing")
		mod:echo("FullSoloProbe items: Metadata global missing")

		return
	end

	local ok, handle = pcall(Metadata.execute_query_deferred, {
		type = query_type,
	}, {
		include_properties = true,
	})

	if not ok then
		log("ITEMS execute_query_deferred error: %s", tostring(handle))
		mod:echo("FullSoloProbe items: query error (see console log)")

		return
	end

	items_query = {
		metadata = Metadata,
		handle = handle,
		elapsed = 0,
		query_type = query_type,
	}

	log("ITEMS query started type=%s handle_type=%s", query_type, type(handle))
end)

-- Online capture only: once the main menu has its profile list, read every operative's data the
-- operative views and hub vendors read, through the game's own backend clients, so the capture
-- holds normal GET records with the game's URLs. Record mode (early.lua) sends nothing of its
-- own. Darktide-Source-Code e46b8926c.
-- Vendor stores by archetype (settings/backend/store_names.lua:5-27): credits_vendor_view.lua:50,
-- credits_goods_vendor_view.lua:152, cosmetics_vendor_view.lua:662 (and its weapon cosmetics
-- variant, store_service.lua:241-243), marks_vendor_view.lua:27, marks_goods_vendor_view.lua:52.
-- The premium store (commissary) is left out.
local STORE_KINDS = { "credit", "credit_goods", "credit_cosmetics", "credit_weapon_cosmetics", "mark" }
-- achievements_manager.lua:679, also inventory_cosmetics_view.lua:47, inventory_weapon_cosmetics_view.lua:25
-- and penance_overview_view.lua:51.
local PENANCE_TRACK_ID = "dec942ce-b6ba-439c-95e2-022c5d71394d"
local operatives_fetched = false

-- FullSoloOffline publishes no global; its descriptor runs its early.lua (FullSoloOffline.mod:3).
-- The DML mod registry lists it by name (mods/base/mod_manager.lua:204-215, read by DMF in
-- dmf_mod_data.lua:116). An unreadable registry counts as loaded: issue nothing.
local function offline_adapter_loaded()
	local managers = rawget(_G, "Managers")
	local mod_manager = managers and rawget(managers, "mod")
	local entries = type(mod_manager) == "table" and rawget(mod_manager, "_mods")

	if type(entries) ~= "table" then
		return true
	end

	for _, entry in pairs(entries) do
		if type(entry) == "table" and entry.name == "FullSoloOffline" and entry.enabled ~= false then
			return true
		end
	end

	return false
end

local function archetype_name(profile)
	local archetype = profile.archetype

	-- Main menu profiles hold the archetype table (utilities/profile_utils.lua:653-660).
	return type(archetype) == "table" and archetype.name or archetype
end

local function fetch_operatives(profiles)
	local interfaces = Managers.backend.interfaces
	local StoreNames = require("scripts/settings/backend/store_names")
	local expected = probe.probe_requests
	local counts = { operatives = 0, issued = 0, ok = 0, failed = 0, skipped = 0 }
	local pending, issuing = 0, true

	local function finish()
		if pending > 0 or issuing then
			return
		end

		-- Unconsumed expectations must not mark later game requests.
		for i = #expected, 1, -1 do
			expected[i] = nil
		end

		log(
			"FETCH operatives=%d requests=%d ok=%d failed=%d skipped=%d",
			counts.operatives,
			counts.issued,
			counts.ok,
			counts.failed,
			counts.skipped
		)
	end

	local function settle(field)
		counts[field] = counts[field] + 1
		pending = pending - 1
		finish()
	end

	-- parts: plain substrings of the URL the call builds, for the record's initiator field.
	-- after(value), if given, runs on success before the request settles, so the requests it
	-- issues keep the fetch pending.
	local function request_then(parts, after, fn, ...)
		expected[#expected + 1] = parts

		local ok, promise = pcall(fn, ...)

		if not ok or type(promise) ~= "table" or type(promise.next) ~= "function" then
			counts.skipped = counts.skipped + 1

			return
		end

		counts.issued = counts.issued + 1
		pending = pending + 1
		promise:next(function(value)
			if after then
				local after_ok, err = pcall(after, value)

				if not after_ok then
					log("FETCH error after %s: %s", parts[1], tostring(err))
				end
			end

			settle("ok")
		end, function()
			settle("failed")
		end)
	end

	local function request(parts, fn, ...)
		request_then(parts, nil, fn, ...)
	end

	local characters, wallet, store = interfaces.characters, interfaces.wallet, interfaces.store
	local mission_board = interfaces.mission_board
	-- A missing interface or function reaches request as nil; pcall fails there and counts it skipped.
	local function member(interface, name)
		return type(interface) == "table" and interface[name] or nil
	end

	-- The main menu reads the account the same way (state_main_menu.lua:61-62), as does the hub
	-- before fetch_player_journey_data (mechanism_hub.lua:62-71). The mission board GETs return
	-- nil without it (mission_board.lua:237-239), which request counts as skipped.
	local got_account, account_id = pcall(function()
		return Managers.player:local_player(1):account_id()
	end)

	if not got_account then
		account_id = nil
	end

	-- wallet.lua:6-12 and :22-28; account-wide, once.
	request({ "/store/currencies" }, wallet.get_currency_configuration, wallet)
	request({ "/account", "wallets" }, wallet.account_wallets, wallet)
	-- mission_board.lua:225-234, GET /data/campaigns; one of the three journey-data GETs
	-- (fetch_player_journey_data, mission_board.lua:336-386), issued directly so the MissionBoard
	-- caches stay untouched.
	request({ "/data/campaigns" }, member(mission_board, "get_campaigns"), mission_board)
	-- progression.lua:12-16, GET /data/experience-table/<type>: the level curves that online session
	-- reports read after every mission (progression_manager.lua:90-91). The served character curve
	-- differs from the client's player_experience_settings.lua.
	local progression = interfaces.progression
	request({ "/data/experience-table/character" }, member(progression, "get_xp_table"), progression, "character")
	request({ "/data/experience-table/account" }, member(progression, "get_xp_table"), progression, "account")
	-- Weapon mastery and the penance track, account-wide (tracks.lua:18-52,98-104). The mastery views
	-- read GET /tracks/category/mastery, then either the account's GET /data/<account>/trackstate
	-- (mastery_service.lua:320-395) or one track's GET /tracks/<id> and
	-- GET /data/<account>/trackstate/<id>?errorOnEmpty=false (mastery_service.lua:397-431). The
	-- achievements manager and the penance and cosmetics views read that pair for the penance track
	-- (achievements_manager.lua:679-687, penance_track_service.lua:11-25, penance_overview_view.lua:
	-- 146,203). Claims and trait purchases are writes and stay out.
	local tracks = interfaces.tracks

	local function read_track(track_id)
		request({ "/tracks/" .. track_id }, member(tracks, "get_track"), tracks, track_id)
		request({ "/trackstate/" .. track_id }, member(tracks, "get_track_state"), tracks, track_id)
	end

	read_track(PENANCE_TRACK_ID)
	-- get_masteries_tracks resolves body.tracks (tracks.lua:101-103); mastery_service.lua:323-330
	-- reads each entry's id.
	request_then({ "/tracks/category/mastery" }, function(masteries)
		for i = 1, #masteries do
			read_track(masteries[i].id)
		end

		-- Last: "/trackstate" is a substring of the per-track URLs, and the matcher consumes the
		-- earliest matching expectation.
		request({ "/trackstate" }, member(tracks, "get_track_state"), tracks)
	end, member(tracks, "get_masteries_tracks"), tracks)
	-- Havoc (issue #12), account-wide, at 53cc427f: the state FullSoloOffline seeds its first Havoc order
	-- from (tools/extract_local_data.py havoc_*). GET latest, then the latest week's status/<week id>
	-- (backend/havoc.lua:7-47,164-184), summary (:49-127) and orders/type/havoc (orders.lua:21-39), as
	-- havoc_background_view.lua:264-358 reads them. Reads only: the reward PUT /havoc/synchronize
	-- (havoc.lua:141-162) stays out.
	local havoc, orders = interfaces.havoc, interfaces.orders
	request_then({ "/havoc/latest" }, function(latest)
		if type(latest) == "table" and type(latest.id) == "string" then
			request({ "/havoc/status/" .. latest.id }, member(havoc, "status_by_id"), havoc, latest.id)
		end
	end, member(havoc, "latest"), havoc)
	request({ "/havoc/summary" }, member(havoc, "summary"), havoc)
	request({ "/orders/type/havoc" }, member(orders, "orders_by_order_type"), orders, "havoc")

	for _, profile in ipairs(profiles) do
		local character_id = type(profile) == "table" and profile.character_id

		if type(character_id) == "string" then
			counts.operatives = counts.operatives + 1
			-- characters.lua:295-297 -> :382 GET <account>/characters/<id>/data/narrative|events,
			-- no part, so the whole section is recorded. Its expectation goes in before the
			-- narrative one: "/data/narrative" is a substring of this URL too, and the matcher
			-- (early.lua probe_initiated) consumes the earliest matching entry.
			request(
				{ character_id, "/data/narrative", "events" },
				member(characters, "get_data"),
				characters,
				character_id,
				"narrative|events"
			)
			-- characters.lua:204-208 -> :382 GET <account>/characters/<id>/data/narrative.
			request({ character_id, "/data/narrative" }, characters.get_narrative, characters, character_id)
			-- mission_board.lua:251-264, :236-249 and :279-292: GET /data/<account>/characters/<id>/
			-- difficulty, /access and /campaigns/player-journey/skip.
			request(
				{ character_id, "/difficulty" },
				member(mission_board, "get_difficulty_progress"),
				mission_board,
				account_id,
				character_id
			)
			request(
				{ character_id, "/access" },
				member(mission_board, "get_unlocked_missions"),
				mission_board,
				account_id,
				character_id
			)
			request(
				{ character_id, "/campaigns/player-journey/skip" },
				member(mission_board, "is_character_eligible_to_skip_campaign"),
				mission_board,
				account_id,
				character_id
			)
			-- wallet.lua:14-20.
			request({ character_id, "/wallets" }, wallet.character_wallets, wallet, character_id)

			local archetype = archetype_name(profile)

			for i = 1, #STORE_KINDS do
				local by_archetype = StoreNames.by_archetype[STORE_KINDS[i]]
				local fn = by_archetype and archetype and store[by_archetype[archetype]]

				if fn then
					-- As StoreService._get_store calls it (store_service.lua:117-120); store.lua:185-207
					-- adds accountId, characterId and, for personal stores, personal=true.
					request(
						{ "/store/storefront/", "characterId=" .. character_id },
						fn,
						store,
						Application.time_since_launch(),
						character_id
					)
				else
					counts.skipped = counts.skipped + 1
				end
			end
		end
	end

	issuing = false
	finish()
end

-- StateMainMenu._set_profiles runs on entry and on every refresh (state_main_menu.lua:71-75,203-220).
mod:hook_safe("StateMainMenu", "_set_profiles", function(_, profiles)
	if operatives_fetched or type(profiles) ~= "table" or #profiles == 0 then
		return
	end

	operatives_fetched = true

	if not capture then
		log("FETCH skipped: capture disabled")
	elseif probe.record_mode then
		log("FETCH skipped: record mode sends no requests of its own")
	elseif offline_adapter_loaded() then
		log("FETCH skipped: FullSoloOffline loaded or mod registry unreadable")
	else
		local ok, err = pcall(fetch_operatives, profiles)

		if not ok then
			log("FETCH error: %s", tostring(err))
		end
	end
end)

-- Hub circumstance (issue #22). Online the hub server sends it to each client
-- (MechanismHub.sync_data, mechanism_hub.lua:43-47) and the client stores it in its mechanism data
-- (mechanism_hub.lua:399-409) instead of sending GET /hub/config (mechanism_hub.lua:161-196,
-- hub_session.lua:35-39), so no HTTP record holds it. The network event delegate looks the handler
-- up on every call (network_event_delegate.lua:146-164), so the hook sees every sync. Both modes:
-- the hook only reads the stored name and sends nothing. Darktide-Source-Code 53cc427f.
mod:hook_safe("MechanismHub", "rpc_sync_mechanism_data_hub", function(self)
	local data = rawget(self, "_mechanism_data")
	local name = type(data) == "table" and data.circumstance_name or nil

	log("HUB synced circumstance_name=%s", tostring(name))

	if type(name) == "string" then
		capture_write("sync", "MechanismHub.rpc_sync_mechanism_data_hub", nil, { circumstance_name = name })
	end
end)

mod.update = function(dt)
	local query = items_query

	if not query then
		return
	end

	query.elapsed = query.elapsed + (dt or 0)

	local ok, results = pcall(query.metadata.claim_results, query.handle)

	if not ok then
		items_query = nil
		log("ITEMS claim_results error: %s", tostring(results))
		mod:echo("FullSoloProbe items: claim error (see console log)")

		return
	end

	if results ~= nil then
		items_query = nil

		local reported, err = pcall(report_items, results, query.elapsed, query.query_type)

		if not reported then
			log("ITEMS report error: %s", tostring(err))
		end
	elseif query.elapsed > ITEMS_TIMEOUT_S then
		items_query = nil
		log("ITEMS timed out after %.1fs", query.elapsed)
		mod:echo("FullSoloProbe items: timed out")
	end
end

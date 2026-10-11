local mod = get_mod("FullSoloProbe")
local probe = rawget(_G, "FULLSOLO_PROBE")

if not probe then
	print("[FullSoloProbe] SCRIPT early.lua state missing; descriptor hook did not run")

	return
end

local log = probe.log
local ITEMS_TIMEOUT_S = 120

probe.install_tracer()
log("SCRIPT DMF script ran FRAME_INDEX=%s title_hook_fired=%s", tostring(rawget(_G, "FRAME_INDEX")), tostring(probe.title_hook_fired))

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
		log("TRACE %s count=%d first_frame=%s first_state=%s", label, s.count, tostring(s.first_frame), tostring(s.first_state))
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
mod:command("fs_dump", "FullSoloProbe: write master items, local profile and session report to the capture file", function()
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
end)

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

	log("ITEMS rows=%d decoded=%d releasable=%d fallback=%d cjson=%s elapsed=%.1fs", rows, decoded, releasable, fallback, tostring(cjson ~= nil), elapsed)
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

		log("ITEMS master_cache=%d present_in_metadata=%d missing_from_metadata=%d metadata_only=%d", cached_total, present, missing, metadata_only)
		log("ITEMS missing_sample %s", table.concat(missing_ids, " "))
		summary = string.format("cache %d, present %d, missing %d", cached_total, present, missing)
	else
		log("ITEMS master_cache=nil")
		summary = "master cache nil"
	end

	mod:echo(string.format("FullSoloProbe items: %d rows, %d decoded, %d releasable, %d fallback; %s", rows, decoded, releasable, fallback, summary))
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

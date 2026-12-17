-- Run from the repository root with busted on LuaJIT: busted tests/offline_expedition_spec.lua.
-- Issue #36: the expedition terminal's data through the router and the local save: the track with a window
-- holding now, its layout, its empty and claimed state, node claims and FullSolo's statistics rule, across a
-- restart, and the expedition requests that stay denied. Only synthetic data; no account exports or original
-- transport are opened.
dofile("tests/dml.lua")
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")

describe("offline expedition terminal", function()
	-- Router and save as offline_havoc_spec.lua builds them.
	local function encode(value)
		local kind = type(value)
		if kind == "string" then
			return string.format("%q", value)
		end
		if kind == "number" then
			return string.format("%.17g", value)
		end
		if kind ~= "table" then
			return tostring(value)
		end
		local keys = {}
		for key in pairs(value) do
			keys[#keys + 1] = key
		end
		table.sort(keys, function(x, y)
			return tostring(x) < tostring(y)
		end)
		local parts = {}
		for _, key in ipairs(keys) do
			parts[#parts + 1] = "[" .. encode(key) .. "]=" .. encode(value[key])
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	local function decode(bytes)
		local chunk = assert(loadstring("return " .. bytes))
		setfenv(chunk, {})
		return chunk()
	end
	local Promise = {
		resolved = function(value)
			return { state = "fulfilled", value = value }
		end,
		rejected = function(value)
			return { state = "rejected", value = value }
		end,
	}
	local account_id, veteran_id = "00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"
	local track_id, other_track = "00000000-0000-0000-0000-0000000000e1", "00000000-0000-0000-0000-0000000000e2"
	local data, manifest =
		{}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
	local function entry(name, path, body, status)
		data[name] = body
		manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = status or 200 } }
	end
	for _, name in ipairs(Router.required) do
		entry(name, "/fixture/" .. name, {})
	end
	manifest.files["authentication.json"] = { kind = "promise" }
	manifest.files["selected_character.json"] = { kind = "promise" }
	data.authentication = { sub = account_id, account_name = "synthetic" }
	data.selected_character = veteran_id
	data.account = { sub = account_id, characterSlots = 5, rename = {} }
	manifest.files["account.json"].request_path = "/data/" .. account_id .. "/account"
	data.account_core = {
		data = {
			{
				typePath = { "core" },
				value = {
					selected_character = veteran_id,
					has_created_first_character = true,
					has_completed_onboarding = true,
				},
			},
		},
	}
	data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
	data.account_migrations = { status = {} }
	data.characters = {
		characters = {
			{
				id = veteran_id,
				archetype = "veteran",
				inventory = {},
				name = "a",
				gender = "male",
				selected_voice = "v",
				character_height = 1,
				lore = {},
			},
		},
	}
	data.progression = { progressionInfo = {} }
	data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
	manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
	data.master_items_download = {}
	data.game_settings = { properties = {} }
	data.version_status = { allowed = true }
	data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
	data.crafting_mastery_settings = { extractMastery = {} }
	data.stats = { stats = {}, commendations = {} }
	data.commendations = { commendations = {} }
	entry(
		"character_narrative." .. veteran_id,
		"/data/" .. account_id .. "/characters/" .. veteran_id .. "/narrative",
		{ data = {} }
	)
	entry(
		"gear_page_a",
		"/v2/data/" .. account_id .. "/account/gear?limit=500",
		{ _embedded = { items = {} }, _links = {} }
	)

	-- The recorded track's shape (GET /tracks/category/expedition, record of 2026-12-09): a node unlocked by
	-- default, one guarded by its best loot and one by the rotation's total loot. The window is recorded
	-- as epoch ms strings.
	local rotation = { "expedition", "campaign", "CAMP004", "rotation", "ROT01" }
	local function node(id, guards)
		local name = { unpack(rotation) }
		name[#name + 1] = "node"
		name[#name + 1] = id
		return {
			nodeId = id,
			name = id,
			guards = guards,
			rewards = {
				reward_1 = { type = "set-data", data = { unlocked = 1 }, name = name, characterLocked = false },
			},
		}
	end
	local first_path = { unpack(rotation) }
	first_path[#first_path + 1] = "node"
	first_path[#first_path + 1] = "node_first"
	local valid_from, valid_to = 1796648400000, 1801141199000
	local window = valid_to - valid_from
	entry("expedition_tracks", "/tracks/category/expedition", {
		tracks = {
			{
				id = track_id,
				type = "graph",
				category = "expedition",
				validFrom = string.format("%.0f", valid_from),
				validTo = string.format("%.0f", valid_to),
				data = { campaignId = "CAMP004", rotationId = "ROT01" },
				nodes = {
					node("node_first", {}),
					node("node_second", {
						personal = { { type = "stat", stats = { best_loot = 2750 }, name = first_path } },
					}),
					node("node_third", {
						personal = { { type = "stat", stats = { total_loot = 10000 }, name = rotation } },
					}),
				},
			},
		},
	})
	local layout = {
		layout = {
			version = 1,
			nodes = { { nodeId = "node_first", position = { 215, 95 }, parents = {}, children = { "node_second" } } },
			presentation = { offset = { 0, 0 }, size = { 1024, 735 } },
		},
	}
	entry("track_layout_" .. track_id, "/tracks/" .. track_id .. "/graph/layout", layout)
	-- The record answered 204 without a body; the extractor keeps it as an empty body.
	entry(
		"track_state_" .. track_id,
		"/data/" .. account_id .. "/trackstate/" .. track_id .. "?errorOnEmpty=false",
		{},
		204
	)
	local statistics_path = "/data/" .. account_id .. "/account/statistics/expedition|campaign|CAMP004|rotation|ROT01"
	entry("expedition_statistics_CAMP004_ROT01", statistics_path, { statistics = {} })
	entry("global_stats_lw-mb", "/globaldata/stats/lw-mb/all", { stats = { rations_recovered = 1 } })

	local dir = "./../mods/FullSoloSave/"
	local files = { [dir .. "FULLSOLO_SAVE"] = "fullsolo-local-save" }
	local mock_io = {
		open = function(path, mode)
			if mode == "wb" then
				local buffer = {}
				files[path] = ""
				return {
					write = function(_, bytes)
						buffer[#buffer + 1] = bytes
						files[path] = table.concat(buffer)
						return true
					end,
					close = function()
						return true
					end,
				}
			end
			if files[path] == nil then
				return nil, "missing"
			end
			local bytes = files[path]
			return {
				read = function()
					return bytes
				end,
				close = function()
					return true
				end,
			}
		end,
	}
	local logs = {}
	local function log(message)
		logs[#logs + 1] = message
	end
	local function caller_state()
		return "StateGameplay", "synthetic.lua:1"
	end
	-- Three days after the recorded window: the client's server time (stores.lua stores.now).
	local now = valid_to + 3 * 86400000
	local clock = {
		now = function()
			return now
		end,
	}
	local function open()
		local opened = assert(
			Save.open(
				mock_io,
				{ encode = encode, decode = decode },
				dir,
				{ capture_sha256 = manifest.capture_sha256, account_sub = account_id },
				function(state)
					return Router.validate_state(data, state, nil, nil)
				end,
				log
			)
		)
		return opened, assert(Router.new(data, manifest, Promise, log, caller_state, opened, nil, clock))
	end
	local store, router = open()
	local function request(method, path)
		return router:title_request(path, { method = method })
	end
	local function served(path)
		local result = request("GET", path)
		return result.state == "fulfilled" and result.value or nil
	end
	local trackstate_path = "/data/" .. account_id .. "/trackstate/" .. track_id .. "?errorOnEmpty=false"
	local function claim(node_id)
		return request("POST", "/data/" .. account_id .. "/tracks/" .. track_id .. "/nodes/" .. node_id)
	end

	it("serves the recorded track with a window holding now", function()
		-- expedition_service.lua:809-841 takes only a track whose validFrom..validTo holds the server time.
		local track = served("/tracks/category/expedition").body.tracks[1]
		local from, to = tonumber(track.validFrom), tonumber(track.validTo)
		assert.is_true(from <= now and now < to, "window does not hold now")
		assert.is_true(to - from == window and (from - valid_from) % window == 0, "window not moved by whole lengths")
		assert.is_true(track.id == track_id and #track.nodes == 3, "track changed")
		-- A window that holds now is served as recorded.
		now = valid_from + 1000
		track = served("/tracks/category/expedition").body.tracks[1]
		assert.is_true(
			track.validFrom == string.format("%.0f", valid_from) and track.validTo == string.format("%.0f", valid_to),
			"window holding now moved"
		)
		now = valid_to + 3 * 86400000
	end)

	it("serves the layout, an empty track state and the captured global stats", function()
		local response = served("/tracks/" .. track_id .. "/graph/layout")
		assert.is_true(response and response.body.layout.nodes[1].nodeId == "node_first", "layout not served")
		-- tracks.lua:27-29 reads body.track; without claims the answer is the recorded 204.
		response = served(trackstate_path)
		assert.is_true(response and response.status == 204 and response.body.track == nil, "empty state not 204")
		response = served(statistics_path)
		assert.is_true(response and #response.body.statistics == 0, "empty statistics not served")
		response = served("/globaldata/stats/lw-mb/all")
		assert.is_true(response and response.body.stats.rations_recovered == 1, "global stats not served")
	end)

	it("saves a node claim that the track state then serves, across a restart", function()
		local result = claim("node_first")
		assert.is_true(result.state == "fulfilled" and result.value.body.rewards.reward_1.type == "set-data", "claim")
		local state = served(trackstate_path)
		assert.is_true(
			state and state.status == 200 and state.body.track.state.rewardedNodes[1] == "node_first",
			"claimed node not served"
		)
		assert.is_true(claim("node_first").state == "rejected", "second claim of a node accepted")
		store, router = open()
		state = served(trackstate_path)
		assert.is_true(
			state
				and #state.body.track.state.rewardedNodes == 1
				and state.body.track.state.rewardedNodes[1] == "node_first",
			"claim lost on restart"
		)
	end)

	it("claims a guarded node only once a won expedition's statistics meet its guard", function()
		assert.is_true(claim("node_second").state == "rejected", "unmet best_loot guard claimed")
		assert.is_true(router.expedition_played("node_first", 2000, "malice") == true, "first run not saved")
		assert.is_true(claim("node_second").state == "rejected", "best_loot below the limit claimed")
		assert.is_true(router.expedition_played("node_first", 3000, nil) == true, "second run not saved")
		-- The rotation answer lists the rotation's entry and its node entries (expedition_service.lua:957-975).
		local by_path = {}
		for _, stat in ipairs(served(statistics_path).body.statistics) do
			by_path[table.concat(stat.typePath, "|")] = stat.value
		end
		local first = by_path["expedition|campaign|CAMP004|rotation|ROT01|node|node_first"]
		local whole = by_path["expedition|campaign|CAMP004|rotation|ROT01"]
		assert.is_true(
			first
				and first.count == 2
				and first.total_loot == 5000
				and first.best_loot == 3000
				and first.count_malice == 1
				and first.best_loot_malice == 2000,
			"node statistics"
		)
		assert.is_true(whole and whole.total_loot == 5000 and by_path.expedition == nil, "rotation statistics")
		assert.is_true(
			served("/data/" .. account_id .. "/account/statistics/expedition").body.statistics[1].value.count == 2
		)
		assert.is_true(claim("node_second").state == "fulfilled", "met best_loot guard refused")
		assert.is_true(claim("node_third").state == "rejected", "unmet total_loot guard claimed")
		assert.is_true(
			router.expedition_played("node_unknown", 1, nil) == nil
				and router.expedition_played("node_first", -1, nil) == nil,
			"unknown node or malformed loot saved"
		)
		store, router = open()
		local state = served(trackstate_path).body.track.state
		assert.is_true(#state.rewardedNodes == 2 and state.rewardedNodes[2] == "node_second", "claims after restart")
	end)

	it("keeps other expedition requests denied", function()
		local before = store.generation
		for _, case in ipairs({
			{ "GET", "/tracks/" .. other_track .. "/graph/layout" },
			{ "GET", "/data/" .. account_id .. "/trackstate/" .. other_track .. "?errorOnEmpty=false" },
			{ "GET", "/tracks/category/expedition?other=1" },
			{ "GET", "/data/" .. account_id .. "/account/statistics/expedition|campaign|CAMP004|bad path" },
			{ "GET", "/data/expedition/settings/wastes" },
			{ "POST", "/data/" .. account_id .. "/tracks/" .. track_id .. "/nodes/node_first/reward/reward_1" },
			{ "POST", "/data/" .. account_id .. "/tracks/" .. other_track .. "/nodes/node_first" },
			{ "POST", "/data/" .. account_id .. "/tracks/" .. track_id .. "/nodes/node_unknown" },
		}) do
			assert.is_true(request(case[1], case[2]).state == "rejected", case[1] .. " " .. case[2] .. " served")
		end
		assert.is_true(store.generation == before, "a denied request changed the save")
	end)

	it("refuses a malformed saved expedition state", function()
		for _, saved in ipairs({
			{ claimed = { [track_id] = { "node_first", "node_first" } } },
			{ claimed = { ["not a track"] = { "node_first" } } },
			{ statistics = { ["other|path"] = { count = 1 } } },
			{ statistics = { expedition = { count = -1 } } },
			{ unknown = {} },
		}) do
			assert.is_false(Router.validate_state(data, { expedition = saved }), "malformed state accepted")
		end
		assert.is_true(Router.validate_state(data, { expedition = store.state.expedition }), "saved state refused")
	end)
end)

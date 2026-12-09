-- Run from the repository root: luajit tests/offline_havoc.lua.
-- Issue #12: Havoc offline through havoc.lua, the router and the local save: the terminal's requests, the
-- order's activation, FullSolo's rank rule at the mission end, the saved state across a restart, and the
-- Havoc requests that stay denied. Only synthetic data; no account exports or original transport are opened.
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local Havoc = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/havoc.lua")
local failures = 0
local function check(condition, message)
	if not condition then failures = failures + 1; io.stderr:write("FAIL ", message, "\n") end
end

-- The ISO weeks the captured havocStatus names: Monday 00:00 UTC to the next Monday.
local week, start_s, end_s = Havoc.week(1777852800 * 1000 + 3600000)
check(week == "2026W19" and start_s == 1777852800 and end_s == 1777852800 + 604800, "week of a May Monday")
week, start_s = Havoc.week(1609459200 * 1000)
check(week == "2020W53" and start_s == 1609113600, "week across the new year")
check(Havoc.parse("map_a;3;default;mixed;one:two;7.1;3;3").circumstances[2] == "two"
	and not Havoc.parse("map_a;3;default;mixed;;7.1;3;3") and not Havoc.parse("map_a;3;default"), "data string parsing")

-- Game settings: two Havoc maps; circumstance templates with ui, one without (never flagged).
local game_tables = {
	["scripts/settings/mission/mission_templates"] = { map_a = { mission_brief_vo = { vo_profile = "pilot_a" } }, map_b = {} },
	["scripts/settings/circumstance/circumstance_templates"] = {
		mutator_havoc_tougher_skin = { ui = { display_name = "x" } }, mutator_increased_difficulty = {} },
}
local function game_require(path) return assert(game_tables[path], path) end
-- The game's generator writes the rank's challenge and resistance (utilities/havoc.lua:116-132); the
-- stand-in picks the map by rank.
local function generate(rank)
	local challenge = rank <= 10 and 3 or 4
	return string.format("%s;%d;default;mixed;mutator_havoc_tougher_skin:mutator_increased_difficulty;7.1;%d;%d",
		rank % 2 == 1 and "map_a" or "map_b", rank, challenge, challenge)
end
local ids = 0
local function new_id()
	ids = ids + 1
	return string.format("00000000-0000-4000-8000-%012d", 100 + ids)
end
local now = 1777852800 * 1000 + 3600000
local settings = { minPrivateParticipants = 2, rankSystem = { charges = 3, maxRank = 40, startingRank = 1,
	startingRankAuric = 16, basePromotionRate = 1, baseDemotionRate = 1, gapBasedPromotionRateMultiplier = {
		{ minGap = 0, maxGap = 5, rateMultiplier = 1 }, { minGap = 6, maxGap = 9, rateMultiplier = 2 },
		{ minGap = 10, maxGap = 100, rateMultiplier = 3 } } } }
local havoc = assert(Havoc.new(game_require, settings, generate, function() return now end, new_id))
check(Havoc.new(game_require, { rankSystem = { charges = 3 } }, generate, function() return now end, new_id) == nil,
	"rank system without ranks accepted")

-- The gap rule: an order far below the highest rank won promotes faster; the top rank holds.
local function order_state(rank, highest, charges)
	return { order = { id = new_id(), rank = rank, charges = charges or 2, data = generate(rank) },
		mission = { id = new_id(), start = "1" }, highest = highest, week = "2026W19", week_rank = 0 }
end
local saved = order_state(5, 12)
check(havoc.finish(saved, saved.mission.id, true).order.rank == 7, "gap 7 promotes by two")
saved = order_state(4, 20)
check(havoc.finish(saved, saved.mission.id, true).order.rank == 7, "gap 16 promotes by three")
saved = order_state(40, 40)
check(havoc.finish(saved, saved.mission.id, true).order.rank == 40, "promotion above maxRank")
saved = order_state(1, 0, 0)
check(havoc.finish(saved, saved.mission.id, false).order.rank == 1, "demotion below startingRank")

-- Seeding from the captured online state (Havoc.seed). The captured shape: no order, a summary without a
-- current order, and a past week whose status names the order rank held then.
local system = havoc.system
local past = { havocStatus = { id = "2026W10", start = "1772409600", ["end"] = "1773014400", rank = 11, isActive = false,
	isRewarded = false }, havocStats = { rank = { week = 10, allTime = 14 } }, rewards = { { type = "credits", amount = 1 } } }
local seed = Havoc.seed({ orders = { orders = {} }, summary = { cadenceStatus = { active = true } }, latest = past }, system)
check(seed.rank == 11 and seed.charges == 3 and seed.highest == 14 and seed.week == "2026W10" and seed.week_rank == 10
	and seed.source == "latest week", "latest week not seeded")
seed = Havoc.seed({ orders = { orders = { { charges = 2, data = { rank = 6 } }, { charges = 1, data = { rank = 9 } } } },
	summary = { currentOrder = { rank = "7" }, highestRank = "20" }, latest = past }, system)
check(seed.rank == 9 and seed.charges == 1 and seed.highest == 20 and seed.source == "order", "highest captured order not seeded")
seed = Havoc.seed({ orders = { orders = { { charges = 0, data = { rank = 9 } } } } }, system)
check(seed.rank == 9 and seed.charges == 3, "captured order without charges not given a full set")
check(Havoc.seed({ summary = { currentOrder = { rank = "7" } }, latest = past }, system).rank == 7, "summary's current order not seeded")
seed = Havoc.seed({ latest = { havocStatus = { id = "x", rank = 99 }, havocStats = { rank = { week = -1, allTime = "a" } } },
	orders = "x", summary = { currentOrder = { rank = 0 } } }, system)
check(seed.rank == 1 and seed.highest == 0 and seed.week == nil and seed.source == "startingRank", "malformed capture seeded")
check(Havoc.seed(nil, system).source == "startingRank", "missing capture not seeded at startingRank")
-- The first order: the seeded rank and highest; the week's best only in its own week.
local this_week = { havocStatus = { id = "2026W19", rank = 11 }, havocStats = { rank = { week = 10, allTime = 14 } } }
local seeded = assert(Havoc.new(game_require, settings, generate, function() return now end, new_id, { status = this_week }))
check(seeded.status(nil).havocStatus.rank == 11 and seeded.status(nil).havocStats.rank.allTime == 14
	and seeded.status(nil).havocStats.rank.week == 10, "seed not served before the first order")
local seeded_state = assert(seeded.start())
check(seeded_state.order.rank == 11 and seeded_state.order.charges == 3 and seeded_state.highest == 14
	and seeded_state.week == "2026W19" and seeded_state.week_rank == 10 and seeded.check(seeded_state) == nil, "seeded first order wrong")
seeded_state = assert(assert(Havoc.new(game_require, settings, generate, function() return now end, new_id, { latest = past })).start())
check(seeded_state.order.rank == 11 and seeded_state.highest == 14 and seeded_state.week_rank == 0, "past week's best carried into this week")

-- Router and save as offline_missions.lua builds them, for an account the capture shows Havoc unlocked.
local function encode(value)
	local kind = type(value)
	if kind == "string" then return string.format("%q", value) end
	if kind == "number" then return string.format("%.17g", value) end
	if kind ~= "table" then return tostring(value) end
	local keys = {}
	for key in pairs(value) do keys[#keys + 1] = key end
	table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
	local parts = {}
	for _, key in ipairs(keys) do parts[#parts + 1] = "[" .. encode(key) .. "]=" .. encode(value[key]) end
	return "{" .. table.concat(parts, ",") .. "}"
end
local function decode(bytes)
	local chunk = assert(loadstring("return " .. bytes))
	setfenv(chunk, {})
	return chunk()
end
local Promise = {
	resolved = function(value) return { state = "fulfilled", value = value } end,
	rejected = function(value) return { state = "rejected", value = value } end,
}
local account_id, veteran_id = "00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"
local data, manifest = {}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
local function entry(name, path, body)
	data[name] = body
	manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
end
for _, name in ipairs(Router.required) do entry(name, "/fixture/" .. name, {}) end
manifest.files["authentication.json"] = { kind = "promise" }
manifest.files["selected_character.json"] = { kind = "promise" }
data.authentication = { sub = account_id, account_name = "synthetic" }
data.selected_character = veteran_id
data.account = { sub = account_id, characterSlots = 5, rename = {} }
manifest.files["account.json"].request_path = "/data/" .. account_id .. "/account"
local core = { selected_character = veteran_id, has_created_first_character = true, has_completed_onboarding = true,
	havoc_unlock_status = 2 }
data.account_core = { data = { { typePath = { "core" }, value = core } } }
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = {} }
data.characters = { characters = { { id = veteran_id, archetype = "veteran", inventory = {}, name = "a", gender = "male",
	selected_voice = "v", character_height = 1, lore = {} } } }
local curve = {}
for level = 1, 30 do curve[level] = (level - 1) * 10000 end
entry("experience_table_character", "/data/experience-table/character", { levelCurve = curve })
data.progression = { progressionInfo = { { id = veteran_id, type = "character", currentLevel = 30, talentPoints = 0,
	expertisePoints = 0, currentXp = 0, currentXpInLevel = 0, neededXpForNextLevel = 10000 } } }
data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
data.master_items_download = {}
data.game_settings = { properties = {} }
data.version_status = { allowed = true }
data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
data.crafting_mastery_settings = { extractMastery = {} }
data.stats = { stats = {}, commendations = {} }
data.commendations = { commendations = {} }
entry("character_narrative." .. veteran_id, "/data/" .. account_id .. "/characters/" .. veteran_id .. "/narrative", { data = {} })
entry("gear_page_a", "/v2/data/" .. account_id .. "/account/gear?limit=500", { _embedded = { items = {} }, _links = {} })
data.havoc_settings = settings

local dir = "./../mods/FullSoloSave/"
local files = { [dir .. "FULLSOLO_SAVE"] = "fullsolo-local-save" }
local mock_io = { open = function(path, mode)
	if mode == "wb" then
		local buffer = {}
		files[path] = ""
		return { write = function(_, bytes) buffer[#buffer + 1] = bytes; files[path] = table.concat(buffer); return true end,
			close = function() return true end }
	end
	if files[path] == nil then return nil, "missing" end
	local bytes = files[path]
	return { read = function() return bytes end, close = function() return true end }
end }
local logs = {}
local function log(message) logs[#logs + 1] = message end
local function caller_state() return "StateGameplay", "synthetic.lua:1" end
local function open()
	local store = assert(Save.open(mock_io, { encode = encode, decode = decode }, dir,
		{ capture_sha256 = manifest.capture_sha256, account_sub = account_id },
		function(state) return Router.validate_state(data, state, nil, havoc) end, log))
	return store, assert(Router.new(data, manifest, Promise, log, caller_state, store, nil, nil, nil, nil, nil, havoc))
end
local store, router = open()
local prefix = "/data/" .. account_id .. "/"
local function call(method, rest, body)
	return router:title_request(prefix .. rest, { method = method, body = body })
end
local function get(rest)
	local result = call("GET", rest)
	return result.state == "fulfilled" and result.value.body or nil
end

-- A locked account (havoc_unlock_status below "unlocked") gets no Havoc answer at all.
core.havoc_unlock_status = 1
check(not get("havoc/eligible") and not get("orders/type/havoc") and store.state.havoc == nil, "locked account served")
core.havoc_unlock_status = 2

-- Before the first order: eligible, the current week's status at startingRank, no ongoing mission.
check(get("havoc/eligible").eligible == true, "eligible not served")
local latest = get("havoc/latest")
check(latest and latest.havocStatus.id == "2026W19" and latest.havocStatus.rank == 1 and latest.havocStatus.isActive
	and not latest.havocStatus.isRewarded and latest.havocStats.rank.allTime == 0 and #latest.rewards == 0, "latest before an order")
check(#get("account/missions").missions == 0 and get("havoc/summary").cadenceStatus.active == true, "missions or summary")
check(store.state.havoc == nil, "a read before the orders created state")

-- The first order: startingRank, every charge, the map as template id, flags for circumstances with ui only.
local orders = get("orders/type/havoc").orders
local order = orders and orders[1]
check(order and #orders == 1 and order.data.rank == 1 and order.charges == 3 and order.blueprint.template.id == "map_a",
	"first order")
check(order and order.blueprint.flags["havoc-circ-mutator_havoc_tougher_skin"]
	and not order.blueprint.flags["havoc-circ-mutator_increased_difficulty"] and order.blueprint.flags["havoc-rank-1"], "order flags")
check(store.state.havoc and get("orders/type/havoc").orders[1].id == order.id, "order not kept")
check(get("havoc/status/2026W19").havocStatus.id == "2026W19" and get("orders/" .. order.id).order.id == order.id,
	"week status or order by id")

-- Activation spends a charge and lists the mission; a second activation reports the ongoing mission.
local activated = call("POST", "orders/" .. order.id .. "/activate", { participants = { {} } })
local mission = activated.state == "fulfilled" and activated.value.body.mission
check(mission and get("orders/type/havoc").orders[1].charges == 2 and get("account/missions").missions[1].id == mission.id,
	"activation")
local again = call("POST", "orders/" .. order.id .. "/activate", {})
check(again.state == "rejected" and again.value.code == 400
	and again.value.description:find("already_has_ongoing_mission", 1, true) ~= nil, "second activation")

-- The activated mission's context, as mechanism_adventure.lua reads it on a local host.
local context = router.havoc_mission(mission.id)
check(context and context.mission_name == "map_a" and context.challenge == 3 and context.resistance == 3
	and context.havoc_data == store.state.havoc.order.data and context.circumstance_name == "default"
	and context.mission_giver_vo_override == "pilot_a", "mission context")
check(router.havoc_mission(order.id) == nil, "context for an id that is no activated mission")

-- A win promotes with a new order and every charge; repeating the end changes nothing.
check(router.havoc_complete(mission.id, "won") == true, "win not saved")
local promoted = get("orders/type/havoc").orders[1]
check(promoted.data.rank == 2 and promoted.charges == 3 and promoted.id ~= order.id and #get("account/missions").missions == 0,
	"promotion")
check(router.havoc_complete(mission.id, "won") == nil and get("orders/type/havoc").orders[1].id == promoted.id, "repeated end")
latest = get("havoc/latest")
check(latest.havocStats.rank.week == 1 and latest.havocStats.rank.allTime == 1 and latest.havocStatus.rank == 2, "ranks won")

-- Three losses spend every charge; the last demotes to a new order.
for attempt = 1, 3 do
	local current = get("orders/type/havoc").orders[1]
	local started = call("POST", "orders/" .. current.id .. "/activate", {}).value.body.mission
	router.havoc_complete(started.id, "lost")
	local after = get("orders/type/havoc").orders[1]
	if attempt < 3 then
		check(after.id == current.id and after.charges == 3 - attempt and after.data.rank == 2, "loss " .. attempt)
	else
		check(after.id ~= current.id and after.charges == 3 and after.data.rank == 1, "demotion after the last charge")
	end
end

-- Cancelling the mission keeps its charge spent; revoking the order demotes (startingRank holds).
local current = get("orders/type/havoc").orders[1]
local started = call("POST", "orders/" .. current.id .. "/activate", {}).value.body.mission
check(call("DELETE", "havoc/orders/" .. current.id).state == "rejected", "order revoked while its mission runs")
check(call("DELETE", "account/missions/" .. started.id).state == "fulfilled" and #get("account/missions").missions == 0
	and get("orders/" .. current.id).order.charges == 2, "cancel")
check(call("DELETE", "havoc/orders/" .. current.id).state == "fulfilled", "revoke")
local renewed = get("orders/type/havoc").orders[1]
check(renewed.id ~= current.id and renewed.data.rank == 1 and renewed.charges == 3, "order after revoke")

-- The state survives a restart: the same order is served by a router over the reopened save.
local saved_order = renewed.id
store, router = open()
check(get("orders/type/havoc").orders[1].id == saved_order and get("havoc/latest").havocStats.rank.allTime == 1,
	"state lost across a restart")

-- Requests FullSolo cannot answer stay denied: synchronize, history, another week, personal mission reads,
-- other order types, unknown orders and missions.
local denied = {
	{ "PUT", "havoc/synchronize" }, { "GET", "havoc/status/2026W19/history?limit=2" }, { "GET", "havoc/status/2026W18" },
	{ "GET", "account/missions/" .. started.id }, { "GET", "orders/type/other" }, { "GET", "orders/" .. current.id },
	{ "DELETE", "havoc/orders/" .. current.id }, { "DELETE", "account/missions/" .. started.id },
	{ "POST", "orders/" .. current.id .. "/activate" },
}
for _, request in ipairs(denied) do
	check(call(request[1], request[2], {}).state == "rejected", "served " .. request[1] .. " " .. request[2])
end
check(get("orders/type/havoc").orders[1].id == saved_order, "a denied request changed the order")

-- Saved state the rank system rejects, and a save holding Havoc without havoc.lua.
local function tampered(change)
	local copy = decode(encode(store.state))
	change(copy.havoc)
	return Router.validate_state(data, copy, nil, havoc)
end
check(Router.validate_state(data, store.state, nil, havoc), "saved state refused")
check(not tampered(function(h) h.order.rank = 41; h.order.data = generate(41) end), "rank above maxRank accepted")
check(not tampered(function(h) h.order.rank = 2 end), "rank unlike its data accepted")
check(not tampered(function(h) h.order.charges = 4 end), "charges above the settings accepted")
check(not tampered(function(h) h.week_rank = h.highest + 1 end), "week rank above the highest accepted")
check(not Router.validate_state(data, store.state, nil, nil), "Havoc save accepted without havoc.lua")

-- Without havoc.lua's object every Havoc request is denied.
local bare = assert(Router.new(data, manifest, Promise, log, caller_state, store, nil, nil, nil, nil, nil, nil))
check(bare:title_request(prefix .. "havoc/eligible", { method = "GET" }).state == "rejected", "Havoc served without havoc.lua")

for _, line in ipairs(logs) do
	check(not line:find(account_id, 1, true) and not line:find(veteran_id, 1, true) and not line:find(saved_order, 1, true),
		"identity leaked into log")
end
if failures > 0 then os.exit(1) end
print("offline havoc: ok")

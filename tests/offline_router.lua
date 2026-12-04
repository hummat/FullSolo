-- Run from the repository root: luajit tests/offline_router.lua.
-- Only synthetic data. No account exports or original transport are opened.
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local failures = 0
local function check(condition, message)
	if not condition then failures = failures + 1; io.stderr:write("FAIL ", message, "\n") end
end

-- Verified Promise constructors and settled fields: Darktide ba6c148f,
-- scripts/foundation/utilities/promise.lua:66-72,480-494. No invented engine methods.
local Promise = {
	resolved = function(value) return { state = "fulfilled", value = value } end,
	rejected = function(value) return { state = "rejected", value = value } end,
}
local account_id = "00000000-0000-0000-0000-000000000001"
local character_id = "00000000-0000-0000-0000-000000000002"
local foreign_id = "00000000-0000-0000-0000-000000000099"
local account_path = "/data/" .. account_id .. "/account"
local catalogue = "https://catalogue.example/items/versions/v/catalogue.json?a=1&b=2"
local first_page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
local next_page = first_page .. "&cursor=next"
local data, manifest = {}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
for _, name in ipairs(Router.required) do
	data[name] = {}
	manifest.files[name .. ".json"] = {
		kind = "http", request_path = "/fixture/" .. name,
		envelope = { status = 200, response_time = 0.125 },
	}
end
manifest.files["authentication.json"] = { kind = "promise" }
manifest.files["selected_character.json"] = { kind = "promise" }
data.authentication = { sub = account_id, account_name = "synthetic", vivox_token = "<redacted>" }
data.selected_character = character_id
data.account = { sub = account_id, characterSlots = 5, rename = { forced = false } }
data.account_core = { data = { { typePath = { "core" }, value = {
	selected_character = character_id, has_created_first_character = true, has_completed_onboarding = true,
} } } }
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = { hasPending = false, isBlocking = false } }
data.characters = { characters = {
	{ id = character_id, archetype = "veteran", inventory = { slot_primary = "gear-1" }, vocation = { talents = "packed-talents" },
		name = "synthetic", gender = "male", selected_voice = "voice", character_height = 1, lore = {}, narrative = {} },
	{ id = foreign_id, archetype = "veteran", vocation = { talents = "<opaque len=99>" } },
} }
data.progression = { progressionInfo = { { id = character_id, currentLevel = 30, talentPoints = 30, expertisePoints = 0 } } }
data.master_items_metadata = { playerItems = { href = catalogue, version = "v" } }
data.master_items_download = { weapon = { name = "weapon", item_type = "WEAPON" } }
data.game_settings = { properties = {} }
data.version_status = { allowed = true }
data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
data.crafting_mastery_settings = { extractMastery = {} }
data.stats = { stats = {}, commendations = {} }
data.commendations = { commendations = {} }
data.character_narrative = { data = {} }
data.gear_page_a = {
	_embedded = { items = { { uuid = "gear-1", masterDataInstance = { id = "weapon" } } } },
	_links = { next = { href = next_page } },
}
data.gear_page_b = { _embedded = { items = {} }, _links = {} }
manifest.files["gear_page_a.json"] = { kind = "http", request_path = first_page, envelope = { status = 200 } }
manifest.files["gear_page_b.json"] = { kind = "http", request_path = next_page, envelope = { status = 200 } }
manifest.files["account.json"].request_path = account_path
manifest.files["master_items_download.json"].request_path = catalogue
manifest.files["stats.json"].request_path = account_path .. "/commendations?includeStats=true&includeAll=false"
manifest.files["commendations.json"].request_path = account_path .. "/commendations?includeStats=false&includeAll=true"

local logs = {}
local function log(message) logs[#logs + 1] = message end
local function caller_state() return "StateTitle", "synthetic.lua:1" end
local router = Router.new(data, manifest, Promise, log, caller_state)
check(router ~= nil, "valid synthetic dataset refused")
assert(router)
local original_calls = 0
-- Verified transport wrapper methods: backend_manager.lua:369-433,458-483.
local function original_transport()
	original_calls = original_calls + 1
	return Promise.resolved({ body = { official = true } })
end
local backend = { title_request = original_transport, url_request = original_transport }
Router.install(backend, router)
local function rejected(result, message)
	check(result and result.state == "rejected", message)
end
rejected(backend:title_request("/unknown"), "unknown GET escaped boundary")
for _, method in ipairs({ "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "CONNECT", "TRACE", "get", "" }) do
	rejected(backend:title_request(account_path, { method = method }), "non-GET title request accepted: " .. method)
	rejected(backend:url_request(catalogue, { method = method }), "non-GET URL request accepted: " .. method)
end
rejected(backend:title_request(account_path, { method = false }), "invalid false method accepted")
rejected(backend:url_request(catalogue, { method = false }), "invalid false URL method accepted")
local first = backend:title_request(account_path)
local second = backend:title_request(account_path, { method = "GET" })
check(first.state == "fulfilled" and first.value.status == 200 and first.value.response_time == 0.125,
	"native value envelope not preserved")
check(first.value.body.characterSlots == 5 and first.value.headers == nil, "body or header exclusion broken")
check(first.value ~= second.value and first.value.body ~= second.value.body, "response tables shared")
first.value.body.rename.forced = true
check(second.value.body.rename.forced == false and data.account.rename.forced == false, "nested response mutation leaked")
rejected(backend:title_request("/data/" .. foreign_id .. "/account"), "unknown account id accepted")
rejected(backend:title_request("/data/" .. account_id .. "/characters/" .. foreign_id), "unknown character id accepted")
rejected(backend:title_request(account_path .. "?extra=1"), "uncaptured query collapsed")
check(backend:title_request(account_path .. "/commendations?includeAll=false&includeStats=true").state == "fulfilled",
	"query ordering changed route")
rejected(backend:title_request(account_path .. "/commendations?includeStats=true&includeAll=true"), "query distinction lost")
check(backend:title_request(next_page).state == "fulfilled", "captured pagination missing")
rejected(backend:title_request(first_page .. "&cursor=unknown"), "unknown pagination accepted")
check(backend:url_request(catalogue).state == "fulfilled", "exact catalogue URL rejected")
rejected(backend:url_request((catalogue:gsub("catalogue.example", "official.example"))), "other URL host accepted")
rejected(backend:url_request((catalogue:gsub("catalogue.json", "other.json"))), "other catalogue path accepted")
rejected(backend:url_request((catalogue:gsub("a=1&b=2", "b=2&a=1"))), "URL allowlist was normalized instead of exact")
rejected(backend:title_request(catalogue), "URL escaped into title transport")
local character_response = backend:title_request("/fixture/characters")
check(#character_response.value.body.characters == 1
	and character_response.value.body.characters[1].id == character_id, "selected operative not isolated")
check(router.authentication().sub == account_id and router.authentication().vivox_token == nil, "auth identity or credential exclusion broken")
-- account.lua:38-42,108-117: re-selecting the served operative changes no state and resolves nil.
local selection = router.select_character(nil, character_id)
check(selection.state == "fulfilled" and selection.value == nil, "unchanged operative selection rejected")
rejected(router.select_character(nil, foreign_id), "foreign operative selection accepted")

-- A foreign entity URL present in a manifest must still fail, not become a wildcard identity.
local foreign_manifest = Router.copy(manifest)
foreign_manifest.files["account.json"].request_path = "/data/" .. foreign_id .. "/account"
local foreign_router = Router.new(data, foreign_manifest, Promise, log, caller_state)
assert(foreign_router)
rejected(foreign_router:title_request(foreign_manifest.files["account.json"].request_path), "foreign manifest entity accepted")

for _, damaged in ipairs({ "<redacted>", "<opaque len=132>", "<cycle>" }) do
	local broken = Router.copy(data)
	broken.characters.characters[1].vocation.talents = damaged
	local valid = Router.validate(broken, manifest)
	check(not valid, "required damaged talents accepted: " .. damaged)
	check(Router.new(broken, manifest, Promise, log, caller_state) == nil, "damaged data constructed a router")
end
local missing = Router.copy(data)
missing.authentication.sub = nil
check(not Router.validate(missing, manifest), "missing required identity accepted")
missing = Router.copy(data)
missing.characters.characters[1].vocation.talents = nil
check(not Router.validate(missing, manifest), "missing required talents accepted")
missing = Router.copy(data)
missing.gear_page_b = nil
check(not Router.validate(missing, manifest), "missing pagination page accepted")
missing = Router.copy(data)
missing.account_legal.data[1].value.privacy_policy = nil
check(not Router.validate(missing, manifest), "missing legal privacy_policy accepted")
local damaged = Router.copy(data)
damaged.authentication.sub = "<redacted>"
damaged.characters.characters[1].vocation.talents = "<opaque len=132>"
damaged.master_items_download.weapon.name = "<redacted>"
local valid, issues = Router.validate(damaged, manifest)
local reported = table.concat(issues, "\n")
check(not valid and reported:find("authentication/sub redacted", 1, true)
	and reported:find("characters/selected/vocation/talents opaque", 1, true)
	and reported:find("master_items_download/weapon/name redacted", 1, true),
	"validation did not collect all damaged fields in one pass")
check(original_calls == 0, "original transport called")
for _, line in ipairs(logs) do
	check(not line:find(account_id, 1, true) and not line:find(character_id, 1, true), "identity leaked into log")
end

-- Exercise every installed producer denial using only verified class methods. References
-- below are scripts/managers/<path> at ba6c148f, also cited next to each early.lua hook.
local guards = {
	GRPCManager = { "connect_to_immaterium", "update" }, -- grpc/grpc_manager.lua:28,75
	PartyImmateriumManager = { "start", "update" }, -- party_immaterium/party_immaterium_manager.lua:246,930
	PresenceManager = { "initialize", "update", "_update_platform_presence", "_delete_platform_presence" }, -- presence/presence_manager.lua:75,428,711,731
	PresenceEntryImmaterium = { "start_stream", "first_update_promise" }, -- presence/presence_entry_immaterium.lua:90,78
	RegionLatencyService = { "reload_cache" }, -- data_service/services/region_latency_service.lua:33
	PingManager = { "ping", "update" }, -- ping/ping_manager.lua:10,24
	LiveEventManager = { "refresh", "update" }, -- live_event/live_event_manager.lua:636,407
	DLCManager = { "initialize", "update" }, -- dlc/dlc_manager.lua:37,431
	ChatManager = { "initialize", "login", "update" }, -- chat/chat_manager.lua:84,126,286
	TelemetryManager = { "update", "register_event", "post_batch" }, -- telemetry/telemetry_manager.lua:84,100,152
	SaveManager = { "queue_save", "save" }, -- save/save_manager.lua:69,77
	SteamPlatformAchievement = { "unlock", "set_progress" }, -- achievements/platforms/steam_platform_achievement.lua:33,49
}
local producer_calls = 0
local function original_producer() producer_calls = producer_calls + 1 end
-- CLASSES registry: foundation/utilities/class.lua:58-74; verified class method tables above.
CLASSES = {}
for name, methods in pairs(guards) do
	CLASSES[name] = {}
	for _, method in ipairs(methods) do CLASSES[name][method] = original_producer end
end
-- state_title.lua:441-527,632-641: original return values and sync flag are preserved.
CLASSES.StateTitle = { update = function() return "preserved", 17 end }
local backend_class = {}
for _, method in ipairs({ "authenticate", "title_request", "url_request", "send_telemetry_events",
	"authenticated", "account_id", "update", "sync_time" }) do
	-- foundation/managers/backend/backend_manager.lua:57,73,228,365,369,435,458,493.
	backend_class[method] = original_transport
end
local account_class = { signin = original_producer } -- account_service.lua:73-202.
-- backend/account.lua:38-42: the selection client that StateMainMenu continue awaits.
local account_client = { set_selected_character = original_transport }
-- multiplayer/multiplayer_session_manager.lua:146-154 starts the hub session boot.
local session_class = { party_immaterium_hot_join_hub_server = original_producer }
package.loaded["scripts/foundation/utilities/promise"] = Promise
package.loaded["scripts/foundation/managers/backend/backend_manager"] = backend_class
package.loaded["scripts/managers/data_service/services/account_service"] = account_class
package.loaded["scripts/backend/account"] = account_client
package.loaded["scripts/managers/multiplayer/multiplayer_session_manager"] = session_class
-- DML binaries/mod_loader:19-33,145-147,198-201: retained io/debug and file loader.
Mods = { lua = { debug = debug, io = { open = function(path)
	local filename = path:match("([^/]+)$")
	return { read = function() return filename end, close = function() end }
end } }, file = { dofile = function() return Router end } }
-- Global cjson.decode: backend_manager.lua:244. Decoder mock maps synthetic filenames.
cjson = { decode = function(filename)
	return filename == "manifest.json" and manifest or data[filename:gsub("%.json$", "")]
end }
Backend = { is_authenticated = function() return false end } -- backend_manager.lua:58,312.
local saved_print = print
print = log
dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
for name, methods in pairs(guards) do
	for _, method in ipairs(methods) do CLASSES[name][method](CLASSES[name]) end
end
check(producer_calls == 0, "disabled producer called its original")
check(account_class.signin ~= original_producer, "local sign-in orchestration not installed")
local title_result, title_param = CLASSES.StateTitle.update({ _backend_data_synced = false }, 0.01, 1)
check(title_result == "preserved" and title_param == 17, "title observation changed return values")
backend_class:update(0.01, 1)
backend_class:sync_time(1)
rejected(backend_class:send_telemetry_events({}), "telemetry transport accepted")
local auth = backend_class:authenticate()
check(auth.state == "fulfilled" and backend_class:authenticated() and backend_class:account_id() == account_id,
	"local identity accessors unavailable")
check(account_client:set_selected_character(character_id).state == "fulfilled", "selection hook not installed")
local left_reason
local session = { _session = {}, leave = function(_, reason) left_reason = reason end }
check(session_class.party_immaterium_hot_join_hub_server(session) == session._session
	and left_reason == "exit_to_main_menu" and producer_calls == 0, "mission exit tried the hub")
check(original_calls == 0, "early hooks called original transport")
-- Failed data loading keeps the preinstalled auth/transport denials, not the last router.
cjson.decode = function() return nil end
dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
rejected(backend_class:authenticate(), "missing dataset retained authentication")
rejected(backend_class:title_request(account_path), "missing dataset retained title transport")
rejected(backend_class:url_request(catalogue), "missing dataset retained URL transport")
check(not backend_class:authenticated() and backend_class:account_id() == nil, "missing dataset retained identity")
check(original_calls == 0, "failed data load called original transport")
-- Load-bearing mutation reasoning: removing the routing denial branch fulfills unknown
-- requests; removing validation creates a router for damaged data; removing any producer
-- hook increments producer_calls. The assertions above exercise those behaviors directly.
print = saved_print
if failures > 0 then os.exit(1) end
print("offline router: ok")

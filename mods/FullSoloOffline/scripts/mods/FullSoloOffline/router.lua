-- Darktide ba6c148f: backend_manager.lua:110-113 resolves the native value,
-- not its body; master_data.lua:154-155 and version_check.lua:26-33 read value.body.
local Router = {}
local UUID = string.rep("%x", 8)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 12)
-- A version 4 UUID, the only form the client takes for a gear id (stores.lua Stores.gear_id, issue #21).
local V4 = "^"
	.. string.rep("%x", 8)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-4"
	.. string.rep("%x", 3)
	.. "%-[89ab]"
	.. string.rep("%x", 3)
	.. "%-"
	.. string.rep("%x", 12)
	.. "$"

local required = {
	"authentication",
	"selected_character",
	"account",
	"account_core",
	"account_legal",
	"account_migrations",
	"characters",
	"progression",
	"master_items_metadata",
	"master_items_download",
	"game_settings",
	"session_settings",
	"version_status",
	"crafting_costs",
	"crafting_trait_costs",
	"crafting_mastery_settings",
	"havoc_settings",
	"account_traits",
	"stats",
	"commendations",
}
Router.required = required

local function copy(value)
	if type(value) ~= "table" then
		return value
	end
	local result = {}
	for key, child in pairs(value) do
		result[key] = copy(child)
	end
	return result
end
Router.copy = copy

local function marker(value)
	if value == "<redacted>" then
		return "redacted"
	elseif type(value) == "string" and value:match("^<opaque len=%d+>$") then
		return "opaque"
	elseif value == "<cycle>" then
		return "cycle"
	end
end

-- Routing never wildcard-matches entities. Only logging replaces ids and query values.
function Router.display_path(path)
	if type(path) ~= "string" then
		return "<invalid-path>"
	end
	path = path:gsub("^%a[%w+.%-]*://[^/]*", "")
	path = path:gsub(UUID, "<id>")
	-- characters.lua:402-419 puts an operative name into the name-check path.
	path = path:gsub("^(/data/characters/name/)[^/?]*", "%1<name>")
	path = path:gsub("([?&][^=&]+)=([^&]*)", "%1=<value>")
	return path:gsub("[%c]", "?")
end

-- An operative is named by a /characters/<id> segment or a characterId=<id> query value.
-- Returns nil without one and false when the path names more than one operative.
function Router.character_id(path)
	if type(path) ~= "string" then
		return nil
	end
	local base, query = path:match("^([^?]*)%??(.*)$")
	local found
	local function add(id)
		if found == nil then
			found = id
		elseif found ~= id then
			found = false
		end
	end
	local previous
	for segment in base:gmatch("[^/]+") do
		if previous == "characters" and segment:match("^" .. UUID .. "$") then
			add(segment)
		end
		previous = segment
	end
	for pair in (query .. "&"):gmatch("(.-)&") do
		local id = pair:match("^characterId=(" .. UUID .. ")$")
		if id then
			add(id)
		end
	end
	return found
end

-- Sort query pairs without decoding or dropping any pair, including duplicate keys.
function Router.normalize(path, url)
	if type(path) ~= "string" or path:find("#", 1, true) or path:find("[%c]") then
		return nil
	end
	if not url and (path:sub(1, 1) ~= "/" or path:sub(1, 2) == "//") then
		return nil
	end
	local base, query = path:match("^(.-)%?(.*)$")
	if not base then
		return path
	end
	local parts = {}
	for pair in (query .. "&"):gmatch("(.-)&") do
		parts[#parts + 1] = pair
	end
	table.sort(parts)
	return base .. "?" .. table.concat(parts, "&")
end

function Router.validate(data, manifest)
	local errors = {}
	local function problem(pointer, reason)
		errors[#errors + 1] = Router.display_path(pointer) .. " " .. reason
	end
	local function require_type(value, expected, pointer)
		local damaged = marker(value)
		if damaged then
			problem(pointer, damaged)
		elseif type(value) ~= expected then
			problem(pointer, value == nil and "missing" or "wrong-type")
		end
	end
	local function scan(value, pointer)
		local damaged = marker(value)
		if damaged then
			problem(pointer, damaged)
		elseif type(value) == "table" then
			for key, child in pairs(value) do
				scan(child, pointer .. "/" .. tostring(key))
			end
		end
	end
	data = type(data) == "table" and data or {}
	manifest = type(manifest) == "table" and manifest or {}
	require_type(manifest.capture_sha256, "string", "manifest/capture_sha256")
	if type(manifest.capture_sha256) == "string" and not manifest.capture_sha256:match("^%x+$") then
		problem("manifest/capture_sha256", "invalid-hash")
	elseif type(manifest.capture_sha256) == "string" and #manifest.capture_sha256 ~= 64 then
		problem("manifest/capture_sha256", "invalid-hash")
	end
	require_type(manifest.manifest_sha256, "string", "manifest/manifest_sha256")
	if
		type(manifest.manifest_sha256) == "string"
		and (#manifest.manifest_sha256 ~= 64 or not manifest.manifest_sha256:match("^%x+$"))
	then
		problem("manifest/manifest_sha256", "invalid-hash")
	end
	require_type(manifest.files, "table", "manifest/files")
	local files = type(manifest.files) == "table" and manifest.files or {}
	for _, name in ipairs(required) do
		require_type(data[name], name == "selected_character" and "string" or "table", name)
		require_type(files[name .. ".json"], "table", "manifest/files/" .. name .. ".json")
	end
	local auth = type(data.authentication) == "table" and data.authentication or {}
	require_type(auth.sub, "string", "authentication/sub")
	require_type(auth.account_name, "string", "authentication/account_name")
	-- Vivox credentials are deliberately not required, replayed, or used.
	local characters = type(data.characters) == "table" and data.characters.characters or nil
	require_type(characters, "table", "characters/characters")
	-- Every captured operative is served (profiles_service.lua:27-75 builds a profile for each),
	-- so each must pass the checks the selected one needs. Pointers never carry ids.
	local captured, operatives, selected = {}, {}, nil
	if type(characters) == "table" then
		for index, character in ipairs(characters) do
			local id = type(character) == "table" and character.id or nil
			local pointer = "characters/" .. index
			if type(id) == "string" and id == data.selected_character then
				selected = character
				pointer = "characters/selected"
			end
			require_type(character, "table", pointer)
			require_type(id, "string", pointer .. "/id")
			if type(id) == "string" then
				if captured[id] then
					problem(pointer .. "/id", "duplicate")
				end
				captured[id] = pointer
			end
			if type(character) == "table" then
				operatives[#operatives + 1] = { character = character, pointer = pointer }
				require_type(character.archetype, "string", pointer .. "/archetype")
				require_type(character.inventory, "table", pointer .. "/inventory")
				-- ProfileUtils.character_to_profile reads these directly (profile_utils.lua:664-677).
				for field, expected in pairs({
					name = "string",
					gender = "string",
					selected_voice = "string",
					character_height = "number",
					lore = "table",
				}) do
					require_type(character[field], expected, pointer .. "/" .. field)
				end
				-- GET /characters serves a new operative without vocation and narrative (online creation
				-- record); the client reads both as optional (profile_utils.lua:44,54,677).
				if character.vocation ~= nil then
					require_type(character.vocation, "table", pointer .. "/vocation")
					if type(character.vocation) == "table" then
						require_type(character.vocation.talents, "string", pointer .. "/vocation/talents")
					end
				end
				if character.narrative ~= nil then
					require_type(character.narrative, "table", pointer .. "/narrative")
				end
			end
		end
	end
	-- An account without operatives selects none (issue #27): data from the game's cache (tools/cache_data.py)
	-- holds selected_character "" and an account core without selected_character, as a new account's
	-- (account.lua:44-46 reads nil). The main menu then opens the creator (state_main_menu.lua:23-43).
	local unselected = data.selected_character == ""
	if unselected then
		if type(characters) == "table" and next(characters) ~= nil then
			problem("selected_character", "missing-selection")
		end
	else
		require_type(selected, "table", "characters/selected")
		-- The selected operative's narrative is required; other operatives' entries are optional.
		local narrative = "character_narrative." .. tostring(data.selected_character)
		require_type(data[narrative], "table", "character_narrative/selected")
		require_type(files[narrative .. ".json"], "table", "manifest/files/character_narrative/selected")
	end
	for name, value in pairs(data) do
		-- characters.lua:382-385 reads body.data of GET .../data/narrative|events as well.
		if
			name:match("^character_narrative%." .. UUID .. "$")
			or name:match("^character_narrative_events%." .. UUID .. "$")
		then
			require_type(type(value) == "table" and value.data or nil, "table", name .. "/data")
		elseif name == "account_wallets" or name:match("^character_wallets%." .. UUID .. "$") then
			-- wallet.lua:14-27 reads body.wallets; the reward and wallet overlay walk it.
			require_type(type(value) == "table" and value.wallets or nil, "table", name .. "/wallets")
		end
	end
	local fields = {
		account = { characterSlots = "number", rename = "table", sub = "string" },
		account_core = { data = "table" },
		account_legal = { data = "table" },
		account_migrations = { status = "table" },
		progression = { progressionInfo = "table" },
		master_items_metadata = { playerItems = "table" },
		game_settings = { properties = "table" },
		version_status = { allowed = "boolean" },
		crafting_costs = { costs = "table" },
		crafting_mastery_settings = { extractMastery = "table" },
		stats = { stats = "table", commendations = "table" },
		commendations = { commendations = "table" },
	}
	for name, members in pairs(fields) do
		local value = type(data[name]) == "table" and data[name] or {}
		for field, expected in pairs(members) do
			require_type(value[field], expected, name .. "/" .. field)
		end
	end
	local costs = type(data.crafting_costs) == "table" and data.crafting_costs.costs
	require_type(type(costs) == "table" and costs.weapon or nil, "table", "crafting_costs/costs/weapon")
	require_type(type(costs) == "table" and costs.gadget or nil, "table", "crafting_costs/costs/gadget")
	if type(data.master_items_download) == "table" then
		for key, item in pairs(data.master_items_download) do
			require_type(item, "table", "master_items_download/" .. tostring(key))
		end
	end
	local metadata = type(data.master_items_metadata) == "table" and data.master_items_metadata.playerItems
	if type(metadata) == "table" then
		require_type(metadata.href, "string", "master_items_metadata/playerItems/href")
		require_type(metadata.version, "string", "master_items_metadata/playerItems/version")
	end
	if type(data.account) == "table" and data.account.sub ~= auth.sub then
		problem("account/sub", "identity-mismatch")
	end
	local core = type(data.account_core) == "table" and data.account_core.data
	local core_value = type(core) == "table" and type(core[1]) == "table" and core[1].value
	require_type(core_value, "table", "account_core/data/1/value")
	if type(core_value) == "table" then
		require_type(
			core_value.has_created_first_character,
			"boolean",
			"account_core/data/1/value/has_created_first_character"
		)
		require_type(
			core_value.has_completed_onboarding,
			"boolean",
			"account_core/data/1/value/has_completed_onboarding"
		)
		local expected = data.selected_character
		if unselected then
			expected = nil
		end
		if core_value.selected_character ~= expected then
			problem("account_core/data/1/value/selected_character", "selection-mismatch")
		end
	end
	local legal = type(data.account_legal) == "table" and data.account_legal.data
	local legal_value = type(legal) == "table" and type(legal[1]) == "table" and legal[1].value
	require_type(legal_value, "table", "account_legal/data/1/value")
	require_type(
		type(legal_value) == "table" and legal_value.privacy_policy or nil,
		"number",
		"account_legal/data/1/value/privacy_policy"
	)
	for name, section in pairs({ account_core = "core", account_legal = "legal" }) do
		local entries = type(data[name]) == "table" and data[name].data
		local path = type(entries) == "table" and type(entries[1]) == "table" and entries[1].typePath
		require_type(path, "table", name .. "/data/1/typePath")
		if type(path) == "table" and (#path ~= 1 or path[1] ~= section) then
			problem(name .. "/data/1/typePath", "section-mismatch")
		end
	end
	local progression = type(data.progression) == "table" and data.progression.progressionInfo
	local progression_by_id = {}
	if type(progression) == "table" then
		for _, entry in ipairs(progression) do
			if type(entry) == "table" and type(entry.id) == "string" then
				progression_by_id[entry.id] = entry
			end
		end
	end
	-- A new operative has no entry until the server first records XP for it; the client reads a
	-- missing entry as level 1 without points (profile_utils.lua:80-82,654-656).
	for id, pointer in pairs(captured) do
		local entry = progression_by_id[id]
		local at = (pointer:gsub("^characters/", "progression/"))
		if entry then
			require_type(entry.currentLevel, "number", at .. "/currentLevel")
			require_type(entry.talentPoints, "number", at .. "/talentPoints")
			require_type(entry.expertisePoints, "number", at .. "/expertisePoints")
		end
	end
	local gear_pages = 0
	local gear = {}
	for name, value in pairs(data) do
		if name:match("^gear_page_%x+$") then
			gear_pages = gear_pages + 1
			require_type(value, "table", name)
			local embedded = type(value) == "table" and value._embedded
			local items = type(embedded) == "table" and embedded.items
			require_type(items, "table", name .. "/_embedded/items")
			if type(items) == "table" then
				for _, item in pairs(items) do
					if type(item) == "table" and type(item.uuid) == "string" then
						gear[item.uuid] = item
					end
				end
			end
		end
	end
	if gear_pages == 0 then
		problem("gear_pages", "missing")
	end
	for _, operative in ipairs(operatives) do
		local inventory = operative.character.inventory
		local pointer = operative.pointer .. "/inventory/"
		if type(inventory) == "table" then
			for slot, id in pairs(inventory) do
				local item = gear[id]
				if not item then
					problem(pointer .. slot, "missing-gear")
				else
					-- The catalogue need not hold the master: gear whose item a game patch removed stays
					-- equipped and is not served (catalogued below, issue #4).
					local master = item.masterDataInstance
					require_type(master, "table", pointer .. slot .. "/masterDataInstance")
					if type(master) == "table" then
						require_type(master.id, "string", pointer .. slot .. "/masterDataInstance/id")
					end
				end
			end
		end
	end
	for name, value in pairs(data) do
		if name ~= "authentication" and name ~= "selected_character" then
			scan(value, name)
		end
		local source = files[name .. ".json"]
		if type(source) == "table" and source.kind == "http" then
			require_type(source.request_path, "string", "manifest/" .. name .. "/request_path")
			-- Per-operative entries are <entry>.<id>; the id must match the captured request and
			-- a captured operative. An unkeyed entry must not name any operative.
			local keyed = name:match("%.(" .. UUID .. ")$")
			if type(source.request_path) == "string" and Router.character_id(source.request_path) ~= keyed then
				problem("manifest/" .. name .. "/request_path", "operative-mismatch")
			end
			if keyed and not captured[keyed] then
				problem(name, "unknown-operative")
			end
			require_type(source.envelope, "table", "manifest/" .. name .. "/envelope")
			local envelope = type(source.envelope) == "table" and source.envelope or {}
			require_type(envelope.status, "number", "manifest/" .. name .. "/envelope/status")
			if type(envelope.status) == "number" and (envelope.status < 200 or envelope.status >= 300) then
				problem("manifest/" .. name .. "/envelope/status", "not-successful")
			end
			if envelope.response_time ~= nil then
				require_type(envelope.response_time, "number", "manifest/" .. name .. "/envelope/response_time")
			end
		elseif name == "hub_circumstance" and type(source) == "table" and source.kind == "sync" then
			-- Not an HTTP response: the circumstance the hub server synced, as FullSoloProbe recorded it
			-- (mechanism_hub.lua:399-409; tools/extract_local_data.py SYNC_ENTRIES).
			require_type(
				type(value) == "table" and value.circumstance_name or nil,
				"string",
				name .. "/circumstance_name"
			)
		elseif name ~= "authentication" and name ~= "selected_character" then
			problem("manifest/" .. name .. "/kind", "missing-http-source")
		end
	end
	-- No missing captured page may become a pending next-page request.
	for name, value in pairs(data) do
		if name:match("^gear_page_%x+$") and type(value) == "table" then
			local next_link = type(value._links) == "table" and value._links.next
			if type(next_link) == "table" then
				local target = Router.normalize(next_link.href, false)
				local found = false
				for filename, source in pairs(files) do
					if
						filename:match("^gear_page_%x+%.json$")
						and type(source) == "table"
						and type(data[filename:gsub("%.json$", "")]) == "table"
						and target
						and Router.normalize(source.request_path, false) == target
					then
						found = true
					end
				end
				if not found then
					problem(name .. "/_links/next", "missing-page")
				end
			end
		end
	end
	table.sort(errors)
	return #errors == 0, errors, selected, captured
end

function Router.load(read_json)
	local manifest = read_json("manifest.json")
	local data = {}
	for _, name in ipairs(required) do
		data[name] = read_json(name .. ".json")
	end
	-- Optional entries: present in the manifest -> loaded and served by their captured request;
	-- absent -> their GETs stay denied. campaigns is GET /data/campaigns (mission_board.lua:225-234);
	-- currencies is GET /store/currencies (wallet.lua:6-12), whose caps the store service needs before
	-- it applies a contract reroll's cost (store_service.lua:53-91,503-510; denied, it fails the reroll);
	-- experience_table_<type> is GET /data/experience-table/<type> (progression.lua:12-16).
	-- Weapon mastery and penance tracks (tracks.lua:18-52,98-104): mastery_tracks is
	-- GET /tracks/category/mastery, track_states GET /data/<account>/trackstate, and per track
	-- track_<id> GET /tracks/<id> and track_state_<id> GET /data/<account>/trackstate/<id>?errorOnEmpty=false.
	-- hub_circumstance answers GET /hub/config (issue #22); absent, the hub falls back to `default`.
	-- The expedition terminal (issue #36; router_expedition.lua expedition_routes): expedition_tracks is
	-- GET /tracks/category/expedition, track_layout_<id> GET /tracks/<id>/graph/layout,
	-- expedition_statistics_<campaign>_<rotation> GET /data/<account>/account/statistics/
	-- expedition|campaign|<campaign>|rotation|<rotation> and global_stats_<category>
	-- GET /globaldata/stats/<category>/all (global_stats.lua:5-9).
	local optional = {
		["expedition_tracks.json"] = true,
		["account_wallets.json"] = true,
		["campaigns.json"] = true,
		["currencies.json"] = true,
		["experience_table_character.json"] = true,
		["experience_table_account.json"] = true,
		["mastery_tracks.json"] = true,
		["track_states.json"] = true,
		["hub_circumstance.json"] = true,
	}
	if type(manifest) == "table" and type(manifest.files) == "table" then
		for filename in pairs(manifest.files) do
			local name = filename:match("^(gear_page_%x+)%.json$")
				or filename:match("^([%w_%-]+%." .. UUID .. ")%.json$")
				or filename:match("^(track_" .. UUID .. ")%.json$")
				or filename:match("^(track_state_" .. UUID .. ")%.json$")
				or filename:match("^(track_layout_" .. UUID .. ")%.json$")
				or filename:match("^(expedition_statistics_%w+_%w+)%.json$")
				or filename:match("^(global_stats_[%w%-]+)%.json$")
				or optional[filename] and filename:match("^(.-)%.json$")
			if name then
				data[name] = read_json(filename)
			end
		end
	end
	-- An operative created or deleted while its session was recorded leaves its own answers in the dataset, but
	-- the last operative list lacks it: after a creation the menu doesn't fetch the list again
	-- (profiles_service.lua:104-113), and a deletion takes it off. Leave such entries out.
	local listed = type(data.characters) == "table" and data.characters.characters
	if type(listed) == "table" and type(manifest) == "table" and type(manifest.files) == "table" then
		local known = {}
		for _, character in pairs(listed) do
			if type(character) == "table" and type(character.id) == "string" then
				known[character.id] = true
			end
		end
		for name in pairs(data) do
			local id = name:match("%.(" .. UUID .. ")$")
			if id and not known[id] then
				data[name], manifest.files[name .. ".json"] = nil, nil
			end
		end
	end
	return data, manifest
end

-- Router.new's parts in the order it registers them; router_api builds the router.
local DIRECTORY = "FullSoloOffline/scripts/mods/FullSoloOffline/"
-- What the parts share: each part's helpers that another part reads, added as the part loads.
local lib = { Router = Router, UUID = UUID, V4 = V4, copy = copy }
-- DML's Mods.file.dofile (binaries/mod_loader:80-102,104-176,198-201) runs mods/<path>.lua with `lib` as its
-- `...`, returns false when the file is missing or raises, and nil when its chunk returns nothing. A part
-- that does not return its kind (`lib` for a helper part, a function for a route part or the builder) fails
-- the router's own load, so no router is built without its dispatcher or any other part.
local function part(name, kind)
	local loaded = Mods.file.dofile(DIRECTORY .. name, lib)
	if type(loaded) ~= kind then
		error("FullSoloOffline router part " .. name .. " failed to load")
	end
	return loaded
end
part("router_progress", "table")
part("router_offers", "table")
part("router_story", "table")
local register_contracts = part("router_contracts", "function")
part("router_penances", "table")
local register_expedition = part("router_expedition", "function")
part("router_state", "table")
local registers = {
	part("router_core", "function"),
	part("router_reads", "function"),
	part("router_writes", "function"),
	part("router_purchases", "function"),
	register_contracts,
	part("router_crafting", "function"),
	part("router_claims", "function"),
	part("router_operatives", "function"),
	part("router_havoc", "function"),
	register_expedition,
	part("router_dispatch", "function"),
}
local build = part("router_api", "function")

-- store: the save.lua contract (enabled, state, commit). A disabled store denies every write except
-- the in-memory selection. creation: creation.lua's object, or nil to deny operative creation.
-- stores: stores.lua's object, or nil to deny created operatives' stores and armoury purchases.
-- game_require: the game's require, for its bundled Grudge Marks configs (nil denies their settings) and the
-- mission templates of FullSolo's access rule (nil denies creation without a captured access list).
-- notify: shows a short text to the player in game (early.lua), or nil to show nothing.
-- missions: missions.lua's object, or nil to deny the mission board.
-- havoc: havoc.lua's object, or nil to deny Havoc.
function Router.new(
	data,
	manifest,
	Promise,
	log,
	caller_state,
	store,
	creation,
	stores,
	game_require,
	notify,
	missions,
	havoc
)
	local valid, errors, _, captured = Router.validate(data, manifest)
	if not valid then
		for _, issue in ipairs(errors) do
			log("DATA refused " .. issue)
		end
		return nil
	end
	-- The parts' shared context: these arguments, then each part's helpers that a later part reads. Mutable
	-- router memory (selected_id, the selection while the store is disabled) lives here, read at call time.
	local ctx = {
		data = data,
		manifest = manifest,
		Promise = Promise,
		log = log,
		caller_state = caller_state,
		store = store,
		creation = creation,
		stores = stores,
		game_require = game_require,
		notify = notify or function() end,
		missions = missions,
		havoc = havoc,
		captured = captured,
	}
	-- router_core returns false when a manifest request path does not match its entry.
	for _, register in ipairs(registers) do
		if register(ctx) == false then
			return nil
		end
	end
	return build(ctx)
end

function Router.install(backend, router)
	backend.title_request = router.title_request
	backend.url_request = router.url_request
end

return Router

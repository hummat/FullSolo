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
	-- The expedition terminal (issue #36; Router.new expedition_routes): expedition_tracks is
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
	return data, manifest
end

-- Indexes of captured data and the save, one table so Router.new stays under LuaJIT's 60-upvalue limit.
local indexes = {}

-- Captured operatives by id and by list index; logs name operatives by index only.
function indexes.operatives(data)
	local by_id, index_of = {}, {}
	for index, character in ipairs(data.characters.characters) do
		by_id[character.id] = character
		index_of[character.id] = index
	end
	return by_id, index_of
end

function indexes.gear(data)
	local gear = {}
	for name, value in pairs(data) do
		if name:match("^gear_page_%x+$") then
			for _, item in pairs(value._embedded.items) do
				if type(item) == "table" and type(item.uuid) == "string" then
					gear[item.uuid] = item
				end
			end
		end
	end
	return gear
end

-- Issue #4: a game patch can remove or rename an item (master id) that captured, bought, crafted, created
-- or penance gear refers to. FullSolo's rule, the server's being unknown: such gear stays in the dataset and
-- the save untouched, so it returns once a later catalogue holds the item again, and is not served while the
-- catalogue lacks it. An equipped slot keeps naming it, which the client tolerates per source: the profile
-- built from GET /characters and the gear pages leaves the slot empty (profiles_service.lua:27-75;
-- master_items.lua:306-310 returns nil for gear the list lacks, profile_utils.lua:697-703 skips it), and
-- the mission host's profile from the operative fetch takes the slot's fallback item
-- (profile_synchronizer_host.lua:237-245; profile_utils.lua:118-126; fallback_items.lua:41-43 unarmed for
-- the weapon slots). Serving the gear instead would also fall back (master_items.lua:53-72,128), but the
-- inventory views would list it as that fallback item (gear_service.lua:259-296).
local function catalogued(catalogue, item)
	local instance = type(item) == "table" and item.masterDataInstance
	return type(instance) == "table" and type(instance.id) == "string" and type(catalogue[instance.id]) == "table"
end

-- The captured wallet entry of one owner (account id or operative id) for one currency.
-- wallet.lua:14-27: GET .../characters/<id>/wallets and .../account/wallets, body.wallets[] with
-- balance.{type,amount} and lastTransactionId.
local function captured_wallet(data, owner, currency)
	local body = owner == data.authentication.sub and data.account_wallets or data["character_wallets." .. owner]
	local wallets = type(body) == "table" and body.wallets
	if type(wallets) ~= "table" then
		return nil
	end
	for _, wallet in ipairs(wallets) do
		if
			type(wallet) == "table"
			and type(wallet.balance) == "table"
			and wallet.balance.type == currency
			and type(wallet.balance.amount) == "number"
		then
			return wallet
		end
	end
end

local function natural(value)
	return type(value) == "number" and value >= 0 and value < math.huge and value == math.floor(value)
end

-- The served character level curve, body.levelCurve of GET /data/experience-table/character
-- (progression.lua:12-16; progression_manager.lua:194-203 takes max_level = #curve). It is cumulative:
-- curve[L] is the total XP at which level L starts (end_view.lua:1227-1237 counts the entries the
-- total reaches; end_player_view.lua:759-784 shows curve[L]..curve[L+1] as the level's bar).
-- curve[1] == 0 is FullSolo's requirement: a missing entry is level 1 with no XP. The curve must
-- reproduce every captured character entry, else it is not used. Returns the curve, or nil and a
-- reason without ids. `data` must already pass Router.validate.
local function level_curve(data)
	local body = data.experience_table_character
	if body == nil then
		return nil, "curve not captured"
	end
	local curve = type(body) == "table" and body.levelCurve
	if type(curve) ~= "table" or #curve == 0 or curve[1] ~= 0 then
		return nil, "curve malformed"
	end
	local count = 0
	for _ in pairs(curve) do
		count = count + 1
	end
	if count ~= #curve then
		return nil, "curve malformed"
	end
	for level, xp in ipairs(curve) do
		if not natural(xp) or (level > 1 and xp < curve[level - 1]) then
			return nil, "curve malformed"
		end
	end
	-- Captured entries: currentXpInLevel counts from curve[currentLevel]; neededXpForNextLevel is the
	-- rest to curve[currentLevel + 1] (inventory_background_view.lua:588-592), -1 at the maximum
	-- (progression_manager.lua:941-943) and 0 while a level-up is pending (progression_manager.lua:932-939).
	for _, entry in ipairs(data.progression.progressionInfo) do
		if type(entry) == "table" and entry.type == "character" then
			local level, xp = entry.currentLevel, entry.currentXp
			if
				not natural(level)
				or curve[level] == nil
				or not natural(xp)
				or type(entry.currentXpInLevel) ~= "number"
				or xp - entry.currentXpInLevel ~= curve[level]
				or entry.neededXpForNextLevel ~= (curve[level + 1] and curve[level + 1] - xp or -1)
			then
				return nil, "curve inconsistent with captured progression"
			end
		end
	end
	return curve
end

-- The highest level whose curve entry the total reaches, capped at the curve's last level.
local function level_of(curve, xp)
	local level = 1
	while curve[level + 1] and curve[level + 1] <= xp do
		level = level + 1
	end
	return level
end

local function check_map(map, check)
	if type(map) ~= "table" then
		return false, "wrong-type"
	end
	for key, value in pairs(map) do
		if type(key) ~= "string" then
			return false, "wrong-key"
		end
		local ok, problem = check(key, value)
		if not ok then
			return false, problem
		end
	end
	return true
end

-- Weapon mastery tracks (tracks.lua:98-104 GET /tracks/category/mastery, body.tracks) by id, by data.pattern
-- and by data.trait_category. A track needs tiers of natural, non-decreasing xpLimit; penance tracks are
-- not in this list and stay read-only.
function indexes.tracks(data)
	local tracks, by_pattern, by_category = {}, {}, {}
	local body = data.mastery_tracks
	for _, track in ipairs(type(body) == "table" and type(body.tracks) == "table" and body.tracks or {}) do
		local usable = type(track) == "table"
			and type(track.id) == "string"
			and track.id:match("^" .. UUID .. "$")
			and type(track.data) == "table"
			and type(track.data.pattern) == "string"
			and type(track.tiers) == "table"
			and #track.tiers > 0
		for index, tier in ipairs(usable and track.tiers or {}) do
			usable = usable
				and type(tier) == "table"
				and natural(tier.xpLimit)
				and (index == 1 or tier.xpLimit >= track.tiers[index - 1].xpLimit)
		end
		if usable then
			tracks[track.id] = track
			by_pattern[track.data.pattern] = track
			if type(track.data.trait_category) == "string" then
				by_category[track.data.trait_category] = track
			end
		end
	end
	return tracks, by_pattern, by_category
end

-- Captured track states (GET /data/<account>/trackstate, body.tracks[]) by track id.
function indexes.track_states(data)
	local states = {}
	local body = data.track_states
	for _, entry in ipairs(type(body) == "table" and type(body.tracks) == "table" and body.tracks or {}) do
		if type(entry) == "table" and type(entry.id) == "string" and type(entry.state) == "table" then
			states[entry.id] = entry
		end
	end
	return states
end

-- A track state's xp and last claimed tier: state.xpTracked and state.rewarded, -1 when none is claimed
-- (mastery_service.lua:66-67).
local function track_progress(entry)
	local state = entry and entry.state or {}
	return natural(state.xpTracked) and state.xpTracked or 0, type(state.rewarded) == "number" and state.rewarded or -1
end

-- The mastery level at an xp total: the tiers whose xpLimit it reaches (mastery.lua:300-330). Tiers
-- 0 .. level - 1 can be claimed (mastery.lua:657-673).
local function mastery_level(track, xp)
	local level = 0
	while track.tiers[level + 1] and track.tiers[level + 1].xpLimit <= xp do
		level = level + 1
	end
	return level
end

-- A reward's type, read from its name; hidden rewards, trait_unlock and mark_unlock_2 have none
-- (mastery_service.lua:13-48).
local function reward_kind(name, reward)
	if
		type(reward) ~= "table"
		or type(reward.display) == "table" and reward.display.visibility == "hidden"
		or name == "mark_unlock_2"
		or name == "trait_unlock"
	then
		return nil
	end
	for _, kind in ipairs({ "perk_unlock", "mastery_points", "expertise_point", "currency", "mark_unlock", "cosmetic" }) do
		if name:find(kind, 1, true) then
			return kind
		end
	end
	return name
end

-- What the claimed tiers 0 .. rewarded unlock, as the client reads them: the highest perk rank (mastery.lua:
-- 211-238, at least 1, at most 4), the expertise cap in levels of the last tier granting one (mastery.lua:
-- 332-362, 10 without), and the mastery points (mastery.lua:131-157).
local function mastery_unlocks(track, rewarded)
	local perk_rank, expertise_cap, points = 1, 10, 0
	for tier = 1, rewarded + 1 do
		local rewards = track.tiers[tier] and track.tiers[tier].rewards
		local tier_cap
		for name, reward in pairs(type(rewards) == "table" and rewards or {}) do
			local kind, values = reward_kind(name, reward), type(reward) == "table" and reward.data
			local stats = type(reward) == "table" and reward.stats
			if kind == "perk_unlock" and type(values) == "table" and type(values.perk_rank) == "number" then
				perk_rank = math.max(perk_rank, math.min(values.perk_rank, 4))
			elseif kind == "expertise_point" and type(values) == "table" and natural(values.expertise_cap) then
				tier_cap = math.max(tier_cap or 0, values.expertise_cap)
			elseif kind == "mastery_points" and type(stats) == "table" and natural(stats.points) then
				points = points + stats.points
			end
		end
		expertise_cap = tier_cap or expertise_cap
	end
	return perk_rank, expertise_cap, points
end

-- Bit `index` (0-based) of a natural number; the sticker book packs per-rank flags (crafting.lua:62-90).
local function flag(mask, index)
	return math.floor(mask / 2 ^ index) % 2 == 1
end

-- The sticker-book status of a blessing rank: invalid while bit rank+3 is clear, else seen while bit
-- rank-1 is set, else unseen (crafting.lua:62-90). `bits` are the ranks FullSolo saved as bought.
local function blessing_status(mask, bits, rank)
	if not flag(mask, rank + 3) then
		return "invalid"
	end
	return (flag(mask, rank - 1) or bits and flag(bits, rank - 1)) and "seen" or "unseen"
end

-- The cost the client computes for an item op: each start cost scaled by the item's baseItemLevel
-- (crafting_mechanicus_settings.lua:17-63; math.lua:62-84,128-134 remap clamps, round is half up). Nil
-- for a malformed or empty list.
local function scaled_costs(start, base_item_level, config)
	local span, scaling = config.baseItemLevelSpan, config.costScalingSpan
	if type(start) ~= "table" or #start == 0 or type(span) ~= "table" or type(scaling) ~= "table" then
		return nil
	end
	local scale = span.scale or 1
	local in_min, in_max = span.minInt or span.min or 1 * scale, span.maxInt or span.max or 380 * scale
	local out_min, out_max = scaling.minInt or scaling.min or 1 * scale, scaling.maxInt or scaling.max or 1 * scale
	for _, value in ipairs({ scale, in_min, in_max, out_min, out_max }) do
		if type(value) ~= "number" then
			return nil
		end
	end
	if in_min == in_max or scale == 0 then
		return nil
	end
	local level =
		math.min(math.max((base_item_level or 380) * scale, math.min(in_min, in_max)), math.max(in_min, in_max))
	local share = (level - in_min) / (in_max - in_min)
	local multiplier = (out_min * (1 - share) + out_max * share) / scale
	local costs = {}
	for index, cost in ipairs(start) do
		if type(cost) ~= "table" or type(cost.type) ~= "string" or not natural(cost.amount) then
			return nil
		end
		costs[index] = { type = cost.type, amount = math.floor(cost.amount * multiplier + 0.5) }
	end
	return costs
end

-- The overrides fields crafting writes (save field gear_crafted); the rest stay as captured or bought.
local CRAFTED = { "rarity", "baseItemLevel", "itemLevel", "perks", "traits", "base_stats", "expertise_stat_increases" }

-- A dense list of tables each passing `valid`.
local function valid_list(list, valid)
	if type(list) ~= "table" then
		return false
	end
	local count = 0
	for _ in pairs(list) do
		count = count + 1
	end
	if count ~= #list then
		return false
	end
	for _, entry in ipairs(list) do
		if type(entry) ~= "table" or not valid(entry) then
			return false
		end
	end
	return true
end

local function only_fields(entry, allowed)
	for field in pairs(entry) do
		if not allowed[field] then
			return false
		end
	end
	return true
end

-- A character height as creation.lua accepts one: a finite positive number. The client keeps it within
-- the breed's range (character_create.lua:583-594,763); the server's own check is unknown.
local function valid_height(value)
	return type(value) == "number" and value == value and value > 0 and value ~= math.huge
end

-- Served inventories by operative: captured or created inventory with saved slot changes. A saved slot of
-- false was emptied offline (the router's unequip) and is served empty.
local function inventories(data, state, created)
	local result = {}
	local function add(id, inventory)
		result[id] = {}
		for slot, uuid in pairs(type(inventory) == "table" and inventory or {}) do
			result[id][slot] = uuid
		end
		local saved = state.characters and state.characters[id]
		for slot, uuid in pairs(type(saved) == "table" and type(saved.inventory) == "table" and saved.inventory or {}) do
			result[id][slot] = uuid or nil
		end
	end
	for _, character in ipairs(data.characters.characters) do
		add(character.id, character.inventory)
	end
	for id, character in pairs(created) do
		add(id, character.inventory)
	end
	return result
end

-- Offers FullSolo can sell: personal offers of captured credits_store_<archetype> and
-- marks_store_<archetype> storefronts (store.lua:36-62,120-146 fetch them with personal=true) whose
-- description is a pre-rolled item (gearId, master id, overrides) the catalogue knows with slots.
-- random-item and cosmetics offers are rolled or granted by the server and stay out of this index;
-- the armoury's random-item offers are sold through armoury_purchase in Router.new.
-- Offer ids and gear ids occurring more than once are dropped. Returns offers by offerId
-- ({offer, storefront, operative}) and offer ids by gearId.
function indexes.offers(data)
	local offers, by_gear, offer_count, gear_count = {}, {}, {}, {}
	for name, body in pairs(data) do
		local store_name, operative = name:match("^storefront_([%w_]+)%.(" .. UUID .. ")$")
		if
			store_name
			and (store_name:match("^credits_store_%a+$") or store_name:match("^marks_store_%a+$"))
			and type(body) == "table"
			and body.name == store_name
			and type(body.personal) == "table"
		then
			for _, offer in ipairs(body.personal) do
				local description = type(offer) == "table" and offer.description
				local price = type(offer) == "table" and type(offer.price) == "table" and offer.price.amount
				local master = type(description) == "table"
					and type(description.id) == "string"
					and data.master_items_download[description.id]
				if
					type(description) == "table"
					and type(offer.offerId) == "string"
					and offer.state == "active"
					and type(description.gearId) == "string"
					and description.id ~= "random-item"
					and type(description.overrides) == "table"
					and type(master) == "table"
					and type(master.slots) == "table"
					and type(price) == "table"
					and type(price.type) == "string"
					and natural(price.amount)
				then
					offer_count[offer.offerId] = (offer_count[offer.offerId] or 0) + 1
					gear_count[description.gearId] = (gear_count[description.gearId] or 0) + 1
					offers[offer.offerId] = { offer = offer, storefront = body, operative = operative }
					by_gear[description.gearId] = offer.offerId
				end
			end
		end
	end
	for offer_id, entry in pairs(offers) do
		local gear_id = entry.offer.description.gearId
		if offer_count[offer_id] > 1 or gear_count[gear_id] > 1 then
			offers[offer_id] = nil
		end
	end
	for gear_id, offer_id in pairs(by_gear) do
		if not offers[offer_id] then
			by_gear[gear_id] = nil
		end
	end
	return offers, by_gear
end

-- Gear ids of every captured personal offer, sellable or not.
local function offered_gear(data)
	local gear_ids = {}
	for name, body in pairs(data) do
		if name:match("^storefront_") and type(body) == "table" and type(body.personal) == "table" then
			for _, offer in ipairs(body.personal) do
				local description = type(offer) == "table" and offer.description
				if type(description) == "table" and description.gearId ~= nil then
					gear_ids[description.gearId] = true
				end
			end
		end
	end
	return gear_ids
end

-- The save owns a captured offer when it bought that offer's gear. A purchased offer id alone may
-- be history: after a re-sync (tools/resync.py) the stores come from a newer rotation, and
-- marks_store offer ids recur across rotations with new gear.
local function owns(state, offer)
	local description = type(offer) == "table" and offer.description
	return type(description) == "table"
		and state.purchased_offers ~= nil
		and state.purchased_offers[offer.offerId] == true
		and state.gear_added ~= nil
		and state.gear_added[description.gearId] ~= nil
end

-- Credits cosmetics (issue #14). The cosmetics vendor fetches credits_cosmetics_store_<archetype> and
-- credits_weapon_cosmetics_store_<archetype> without personal offers and reads their public offers
-- (store.lua:72-134; store_service.lua:237-243), one tab per archetype, each with the current operative's
-- characterId (cosmetics_vendor_view.lua:681-691; store_service.lua:117-120). The premium stores
-- (premium_store_*, aquilas) are not among them and stay denied.
local function cosmetics_store(name)
	return type(name) == "string"
		and (name:match("^credits_cosmetics_store_%a+$") or name:match("^credits_weapon_cosmetics_store_%a+$"))
			~= nil
end

-- A captured body of a cosmetics store: its own name, a catalog id and a public offer list.
local function cosmetics_body(name, body)
	return type(body) == "table"
			and body.name == name
			and type(body.public) == "table"
			and type(body.catalog) == "table"
			and type(body.catalog.id) == "string"
			and body
		or nil
end

-- One cosmetic of an offer or bundle entry: a version 4 gear id (the client drops others, issue #21) and a
-- master id without overrides (every captured cosmetics offer holds none). With a catalogue, only an item
-- it holds with slots is sold; the save keeps a bought cosmetic whose item a later catalogue lacks (issue #4).
local function cosmetic_entry(catalogue, description)
	local master = type(description) == "table"
		and type(description.id) == "string"
		and (not catalogue or catalogue[description.id])
	if
		not master
		or catalogue and (type(master) ~= "table" or type(master.slots) ~= "table")
		or type(description.gearId) ~= "string"
		or not description.gearId:match(V4)
		or type(description.overrides) ~= "table"
		or next(description.overrides) ~= nil
	then
		return nil
	end
	return { gear_id = description.gearId, master_id = description.id }
end

-- What a cosmetics offer sells, as a list of cosmetic entries, or nil when FullSolo cannot sell it: an
-- active offer priced in credits, either an item_instance or a bundle whose entries each carry a sku id
-- and a credits discountValue (cosmetics_vendor_view.lua:697-742; vendor_view_base.lua:466-631).
local function cosmetic_entries(catalogue, offer)
	local price = type(offer) == "table" and type(offer.price) == "table" and offer.price
	local amount = price and type(price.amount) == "table" and price.amount
	local sku, description = price and offer.sku, price and offer.description
	---@cast price -false -- Read only past `not amount`; amount is set only when price is a table.
	if
		not amount
		or offer.state ~= "active"
		or amount.type ~= "credits"
		or not natural(amount.amount)
		or type(price.id) ~= "string"
		or type(sku) ~= "table"
		or type(description) ~= "table"
	then
		return nil
	end
	if sku.category == "item_instance" then
		local entry = cosmetic_entry(catalogue, description)
		return entry and { entry } or nil
	end
	local bundled = sku.category == "bundle" and type(description.contents) == "table" and description.contents.bundled
	if type(bundled) ~= "table" or #bundled == 0 then
		return nil
	end
	local entries = {}
	for index, info in ipairs(bundled) do
		local entry = type(info) == "table" and cosmetic_entry(catalogue, info.description)
		local discount = entry and info.discountValue
		if
			not entry
			or type(info.sku) ~= "table"
			or type(info.sku.id) ~= "string"
			or type(discount) ~= "table"
			or discount.type ~= "credits"
			or not natural(discount.amount)
		then
			return nil
		end
		entry.sku_id, entry.discount = info.sku.id, discount.amount
		entries[index] = entry
	end
	return entries
end

-- The captured cosmetics stores by name (the first capture in name order when several operatives
-- fetched one) and the master id of every gear id they sell. A gear id sold as two items is dropped.
function indexes.cosmetics(data)
	local stores, items, conflicts, names = {}, {}, {}, {}
	for name in pairs(data) do
		names[#names + 1] = name
	end
	table.sort(names)
	for _, name in ipairs(names) do
		local store_name = name:match("^storefront_([%w_]+)%." .. UUID .. "$")
		local body = cosmetics_store(store_name) and cosmetics_body(store_name, data[name])
		if body then
			stores[store_name] = stores[store_name] or body
			for _, offer in ipairs(body.public) do
				for _, entry in ipairs(cosmetic_entries(nil, offer) or {}) do
					if items[entry.gear_id] and items[entry.gear_id] ~= entry.master_id then
						conflicts[entry.gear_id] = true
					end
					items[entry.gear_id] = entry.master_id
				end
			end
		end
	end
	for gear_id in pairs(conflicts) do
		items[gear_id] = nil
	end
	return stores, items
end

-- A bought cosmetic as the gear pages serve it: the captured cosmetics' shape, account gear without
-- characterId (gear_service.lua:250-262 lists such gear for every operative), no overrides.
local function cosmetic_item(catalogue, master_id)
	local entry = catalogue[master_id]
	return {
		slots = copy(type(entry) == "table" and entry.slots or {}),
		masterDataInstance = { id = master_id, overrides = {} },
	}
end

local function has_slot(item, slot)
	for _, name in ipairs(type(item) == "table" and type(item.slots) == "table" and item.slots or {}) do
		if name == slot then
			return true
		end
	end
	return false
end

-- Weapon skins (issue #14): the inventory lists a skin for a weapon when the skin's
-- weapon_template_restriction holds the weapon master's weapon_template (inventory_weapon_cosmetics_view.lua:
-- 684-686,868-877). True or false when the catalogue holds both items, nil when it lacks one (issue #4).
local function skin_fits(catalogue, weapon, skin_master)
	local instance = type(weapon) == "table" and weapon.masterDataInstance
	local weapon_master = type(instance) == "table" and catalogue[instance.id]
	local skin = catalogue[skin_master]
	if type(weapon_master) ~= "table" or type(skin) ~= "table" then
		return nil
	end
	local template, restriction = weapon_master.weapon_template, skin.weapon_template_restriction
	if type(template) ~= "string" or type(restriction) ~= "table" then
		return false
	end
	for _, name in ipairs(restriction) do
		if name == template then
			return true
		end
	end
	return false
end

-- Weapon trinkets (issue #14): the trinket slots of an item's attachments as Items finds them
-- (items.lua:442-499), slot_trinket_1 and slot_trinket_2 nodes outside any other item slot, as
-- { [slot id] = { path = dotted path below attachments, node = node } }. Items skips the keys of
-- ItemSlotSettings, which are all slot_* names (item_slot_settings.lua), so FullSolo skips any slot_* key.
local TRINKET_SLOTS = { "slot_trinket_1", "slot_trinket_2" }
local function trinket_slots(attachments)
	local slots = {}
	local function walk(node, prefix)
		for key, child in pairs(node) do
			if type(key) == "string" and type(child) == "table" then
				local path = prefix and prefix .. "." .. key or key
				if key == TRINKET_SLOTS[1] or key == TRINKET_SLOTS[2] then
					slots[key] = slots[key] or { path = path, node = child }
				elseif not key:match("^slot_") then
					walk(child, path)
				end
			end
		end
	end
	if type(attachments) == "table" then
		walk(attachments)
	end
	return slots
end

-- The slot id a trinket path ends in, nil for any other path.
local function trinket_slot_of(path)
	local slot_id = type(path) == "string" and path:match("([^.]+)$")
	return (slot_id == TRINKET_SLOTS[1] or slot_id == TRINKET_SLOTS[2]) and slot_id or nil
end

-- The path the client attaches a trinket at (items.lua:517-546,1188-1197): the weapon item's slot of the
-- first trinket slot that the layout item does not mark unused. The layout item is the preview item of the
-- weapon's skin, or the weapon item itself without one. Nil when the catalogue lacks the weapon item or no
-- slot is live.
local UNUSED_TRINKET = "content/items/weapons/player/trinkets/unused_trinket" -- items.lua:440
local function live_trinket_path(catalogue, weapon)
	local instance = weapon.masterDataInstance
	local master = catalogue[instance.id]
	if type(master) ~= "table" then
		return nil
	end
	local skin_id = type(instance.overrides) == "table" and instance.overrides.slot_weapon_skin
		or master.slot_weapon_skin
	local skin = type(skin_id) == "string" and catalogue[skin_id]
	---@type table|false
	local layout = type(skin) == "table" and type(skin.preview_item) == "string" and catalogue[skin.preview_item]
	if type(layout) ~= "table" then
		layout = master
	end
	local layout_slots, master_slots = trinket_slots(layout.attachments), trinket_slots(master.attachments)
	for _, slot_id in ipairs(TRINKET_SLOTS) do
		local slot = layout_slots[slot_id]
		local name = slot and (type(slot.node.item) == "table" and slot.node.item.name or slot.node.item)
		if slot and name ~= UNUSED_TRINKET then
			return master_slots[slot_id] and master_slots[slot_id].path
		end
	end
	return nil
end

-- Weapon cosmetics applied offline on a gear item (issue #14). A skin master id replaces
-- overrides.slot_weapon_skin, and trinkets by path set their attachment's item. "" drops the override,
-- so the catalogue item's own value shows (master_items.lua:122-137 merges overrides over the catalogue
-- item).
local function dress_weapon(item, skin, trinkets)
	local instance = item.masterDataInstance
	if type(instance) ~= "table" or skin == nil and trinkets == nil then
		return item
	end
	if type(instance.overrides) ~= "table" then
		instance.overrides = {}
	end
	local overrides = instance.overrides
	if skin ~= nil then
		overrides.slot_weapon_skin = skin ~= "" and skin or nil
	end
	for path, trinket in pairs(trinkets or {}) do
		if type(overrides.attachments) ~= "table" then
			overrides.attachments = {}
		end
		local node = overrides.attachments
		for key in path:gmatch("[^.]+") do
			if type(node[key]) ~= "table" then
				node[key] = {}
			end
			node = node[key]
		end
		node.item = trinket ~= "" and trinket or nil
	end
	return item
end

local state_fields = {
	selected_character = true,
	characters = true,
	progression = true,
	wallets = true,
	narrative = true,
	mission_seq = true,
	purchased_offers = true,
	gear_added = true,
	created = true,
	gear_crafted = true,
	gear_removed = true,
	mastery = true,
	blessings = true,
	contracts = true,
	penances = true,
	cosmetics = true,
	legal = true,
	account_core = true,
	weapon_skins = true,
	weapon_trinkets = true,
	havoc = true,
	campaigns = true,
	difficulty = true,
	deleted = true,
	expedition = true,
}

-- Story missions (issue #28). GET /data/campaigns (mission_board.lua:225-234) lists each campaign's missions
-- with the circumstance the mission is played with in it: km_station with player_journey_01, fm_cargo with
-- player_journey_06_B in the player journey and with story_spillway_01 in Spillway. Returns
-- { [campaign id] = { [mission] = circumstance names } }.
function indexes.story(data)
	local index = {}
	local campaigns = type(data.campaigns) == "table" and data.campaigns.campaigns
	for _, campaign in ipairs(type(campaigns) == "table" and campaigns or {}) do
		local missions = type(campaign) == "table" and type(campaign.id) == "string" and campaign.missions
		for _, mission in ipairs(type(missions) == "table" and missions or {}) do
			if
				type(mission) == "table"
				and type(mission.mission) == "string"
				and type(mission.circumstance) == "table"
			then
				index[campaign.id] = index[campaign.id] or {}
				index[campaign.id][mission.mission] = mission.circumstance
			end
		end
	end
	return index
end

-- The campaign of a mission played with a circumstance, or nil when it is no story mission.
local function story_campaign(index, mission_name, circumstance_name)
	for campaign, missions in pairs(index) do
		for _, name in ipairs(missions[mission_name] or {}) do
			if name == circumstance_name then
				return campaign
			end
		end
	end
end

local function access_key(entry)
	return tostring(entry.type) .. "|" .. tostring(entry.key) .. "|" .. tostring(entry.campaign)
end

-- An operative's access list (mission_board.lua:100-168 reads it; a hub facility opens only when its entry
-- is unlocked, narrative_stories.lua:11-19) with the story missions FullSolo saved as completed,
-- { [campaign] = { [mission] = true } }. In all eight access responses of the online record of 2026-12-09,
-- around three won Spillway missions, a campaign was completed exactly when all its mission entries were,
-- and an entry was unlocked exactly when every prerequisite (type, key, campaign) was completed. FullSolo
-- applies these rules and never locks or uncompletes an entry. Changes `access` in place and returns it.
local function progress_access(access, completed)
	local listed, open = {}, {}
	for _, entry in ipairs(access) do
		if type(entry) == "table" and entry.type == "mission" and entry.campaign ~= nil then
			if (completed[entry.campaign] or {})[entry.key] then
				entry.completed = true
			end
			listed[entry.campaign] = true
			if entry.completed ~= true then
				open[entry.campaign] = true
			end
		end
	end
	local done = {}
	for _, entry in ipairs(access) do
		if type(entry) == "table" then
			if entry.type == "campaign" and listed[entry.key] and not open[entry.key] then
				entry.completed = true
			end
			if entry.completed == true then
				done[access_key(entry)] = true
			end
		end
	end
	for _, entry in ipairs(access) do
		if type(entry) == "table" and entry.unlocked ~= true then
			-- No prerequisites: unlocked. A list of entries: unlocked once all are completed. Any other shape
			-- stays locked.
			local prerequisites, met = entry.prerequisites, true
			if prerequisites ~= nil then
				met = type(prerequisites) == "table"
				local count = 0
				for _ in pairs(met and prerequisites or {}) do
					count = count + 1
				end
				met = met and count == #prerequisites
				for _, prerequisite in ipairs(met and prerequisites or {}) do
					met = met and type(prerequisite) == "table" and done[access_key(prerequisite)] == true
				end
			end
			if met then
				entry.unlocked = true
			end
		end
	end
	return access
end

-- A created operative's access list from any operative's list: each campaign and its missions not completed,
-- or with `skipped` the player journey and its missions completed, and each entry unlocked exactly when its
-- prerequisites are completed. With `skipped`, applied to each of the five progressed operatives' lists of the
-- capture that holds an operative created online with the journey skipped, this gives that operative's
-- captured list. Without, it opens only the entries without prerequisites (in the record's lists the journey,
-- its first mission km_station and the group finder); no record holds an operative before its skip choice,
-- so that list is FullSolo's rule.
local function created_access(access, skipped)
	local result = copy(access)
	for _, entry in ipairs(result) do
		if type(entry) == "table" then
			if entry.type == "campaign" then
				entry.completed = skipped and entry.key == "player-journey"
			elseif entry.type == "mission" and entry.campaign ~= nil then
				entry.completed = skipped and entry.campaign == "player-journey"
			end
			entry.unlocked = false
		end
	end
	return progress_access(result, {})
end

-- FullSolo's access list without a captured one (issue #27), which created_access turns into a created
-- operative's. Fitted to the access lists of the online record of 2026-12-12 (a new operative's before and
-- after its journey skip), whose 110 entries it reproduces in keys and prerequisites, except that FullSolo
-- also requires dm_stockpile for the common Spillway entry (the record requires only the Spillway campaign's
-- last mission, which itself follows dm_stockpile). The server's own rule is unknown.
-- - Story entries: each mission of the campaigns list (GET /data/campaigns), required after its listed parents;
--   a campaign after the parents of its missions that lie in another campaign.
-- - Board entries: every map the board offers (the client's adventure missions of the coop game mode,
--   mission_templates.lua, as missions.lua picks them) in each category of ACCESS_CATEGORIES, required after
--   that category's player-journey mission and after the map's own story entry: the player journey's mission
--   on the map, else the mission on the map of the campaign named after it (Spillway's last mission).
-- - ACCESS_UNLOCKS: hub facilities, game modes and group finder tags, each after one player-journey mission.
local MISSION_TEMPLATES = "scripts/settings/mission/mission_templates"
local ACCESS_CATEGORIES = { { "common", "dm_stockpile" }, { "maelstrom", "km_heresy" }, { "event", "cm_habs" } }
local ACCESS_UNLOCKS = {
	{ "hub_facility", "armoury", "km_station" },
	{ "hub_facility", "commissary", "dm_stockpile" },
	{ "hub_facility", "omnissiah", "km_enforcer" },
	{ "hub_facility", "requisitorium", "dm_propaganda" },
	{ "game_mode", "group_finder" },
	{ "game_mode", "quickplay", "dm_stockpile" },
	{ "game_mode", "training_grounds", "km_station" },
	{ "game_mode", "hordes", "fm_cargo" },
	{ "game_mode", "expedition", "fm_armoury" },
	{ "group_finder", "tag_maelstrom", "km_heresy" },
	{ "group_finder", "tag_horde", "fm_cargo" },
	{ "group_finder", "tag_expedition", "fm_armoury" },
}
-- Returns the list from a campaigns body and the mission templates, or nil when either lacks what the rule
-- names (a campaigns mission without name, campaign or flags, or a missing player-journey mission).
local function rule_access(campaigns, templates)
	local listed = type(campaigns) == "table" and campaigns.campaigns
	if type(listed) ~= "table" or type(templates) ~= "table" then
		return nil
	end
	local function story_mission(mission)
		return type(mission) == "table"
			and type(mission.mission) == "string"
			and type(mission.campaign) == "string"
			and type(mission.flags) == "table"
	end
	-- An entry's prerequisite naming a story mission, in the access list's shape.
	local function reference(mission)
		return {
			type = "mission",
			key = mission.mission,
			campaign = mission.campaign,
			category = "story",
			data = { flags = copy(mission.flags) },
		}
	end
	local access, story = {}, {}
	for _, campaign in ipairs(listed) do
		local id = type(campaign) == "table" and campaign.id
		if type(id) ~= "string" or type(campaign.missions) ~= "table" then
			return nil
		end
		local entry, outside = { type = "campaign", key = id }, {}
		access[#access + 1] = entry
		story[id] = {}
		for _, mission in ipairs(campaign.missions) do
			if not story_mission(mission) or mission.campaign ~= id then
				return nil
			end
			story[id][mission.mission] = mission
			local prerequisites = {}
			for _, parent in ipairs(type(mission.parents) == "table" and mission.parents or {}) do
				if not story_mission(parent) then
					return nil
				end
				prerequisites[#prerequisites + 1] = reference(parent)
				if parent.campaign ~= id then
					outside[#outside + 1] = reference(parent)
				end
			end
			access[#access + 1] = {
				type = "mission",
				key = mission.mission,
				campaign = id,
				category = "story",
				data = { flags = copy(mission.flags) },
				prerequisites = prerequisites[1] and prerequisites or nil,
			}
		end
		entry.prerequisites = outside[1] and outside or nil
	end
	local journey = story["player-journey"]
	if not journey then
		return nil
	end
	local maps = {}
	for name, template in pairs(templates) do
		if
			type(name) == "string"
			and type(template) == "table"
			and template.mechanism_name == "adventure"
			and template.game_mode_name == "coop_complete_objective"
		then
			maps[#maps + 1] = name
		end
	end
	table.sort(maps)
	for _, category in ipairs(ACCESS_CATEGORIES) do
		local base = journey[category[2]]
		if not base then
			return nil
		end
		for _, map in ipairs(maps) do
			local own = journey[map] or story[map] and story[map][map]
			local prerequisites = { reference(base) }
			if own and own ~= base then
				prerequisites[2] = reference(own)
			end
			access[#access + 1] = { type = "mission", key = map, category = category[1], prerequisites = prerequisites }
		end
	end
	for _, unlock in ipairs(ACCESS_UNLOCKS) do
		local entry = { type = unlock[1], key = unlock[2] }
		if unlock[3] then
			if not journey[unlock[3]] then
				return nil
			end
			entry.prerequisites = { reference(journey[unlock[3]]) }
		end
		access[#access + 1] = entry
	end
	return access
end

-- The difficulty that created operative was served before its first mission.
local CREATED_DIFFICULTY = {
	difficulty = {
		current = { challenge = 2, resistance = 2, name = "uprising" },
		next = { streak = 0, resistance = 3, challenge = 3, progress = 0, target = 100, name = "malice" },
	},
}

-- Threat levels (issue #29). The client reads GET <characters>/<id>/difficulty as { current, next }
-- (mission_board.lua:251-264): the board unlocks each page up to current (mission_board_view_logic.lua:
-- 719-756) and shows next's progress toward the following level (:290-312). How the server moves it is
-- unknown. FullSolo's rule, fitted to the progress answers of the 2026-12-09 record and the 1.8.0 and
-- 1.10.0 patch notes: a mission counts when played at the current level or above. A win adds the next
-- level's `gain` (4, 5, 7 and 10 wins, as community guides list), THREAT_BONUS for each other operative
-- that has the next level unlocked (at most two; 1.10.0's "small bonus", "doubled" for two) and
-- THREAT_BONUS from the third win in a row on (1.10.0's streak bonus). Reaching the target unlocks the
-- level; the following one starts at 0 and the streak goes on. A loss ends the streak and takes
-- THREAT_LOSS (1.8.0: "reduce your progress slightly"; the recorded loss came at 0). This reproduces each
-- recorded step: 40 for each of the first two wins toward Malice, the unlock at the third, 35 for the
-- fourth toward Heresy and 30 after two wins toward Auric, if the account's other operatives had the
-- bonus levels. The split between base gain and bonuses is FullSolo's.
local THREAT_LEVELS = {
	{ challenge = 2, resistance = 2, name = "uprising" },
	{ challenge = 3, resistance = 3, name = "malice", gain = 30 },
	{ challenge = 4, resistance = 4, name = "heresy", gain = 20 },
	{ challenge = 5, resistance = 4, name = "damnation", gain = 15 },
	{ challenge = 5, resistance = 5, name = "auric", gain = 10 },
}
local THREAT_TARGET, THREAT_BONUS, THREAT_LOSS = 100, 5, 5

local function threat_index(level)
	if type(level) ~= "table" then
		return nil
	end
	for index, entry in ipairs(THREAT_LEVELS) do
		if entry.name == level.name and entry.challenge == level.challenge and entry.resistance == level.resistance then
			return index
		end
	end
end

-- The difficulty answer after a mission at `challenge` and `resistance`; `others` counts the other
-- operatives with the next level unlocked. nil when the mission changes nothing.
local function threat_after(difficulty, result, challenge, resistance, others)
	local index = threat_index(difficulty.current)
	local level, following = THREAT_LEVELS[index], THREAT_LEVELS[index + 1]
	if not following or challenge < level.challenge or resistance < level.resistance then
		return nil
	end
	local previous = type(difficulty.next) == "table" and difficulty.next or {}
	local progress = natural(previous.progress) and previous.progress or 0
	local streak = natural(previous.streak) and previous.streak or 0
	if result == "won" then
		streak = streak + 1
		progress = progress + following.gain + THREAT_BONUS * math.min(others, 2) + (streak >= 3 and THREAT_BONUS or 0)
	elseif progress == 0 and streak == 0 then
		return nil
	else
		progress, streak = math.max(progress - THREAT_LOSS, 0), 0
	end
	if progress >= THREAT_TARGET then
		index, progress = index + 1, 0
		level, following = THREAT_LEVELS[index], THREAT_LEVELS[index + 1]
	end
	return {
		current = { challenge = level.challenge, resistance = level.resistance, name = level.name },
		next = following and {
			challenge = following.challenge,
			resistance = following.resistance,
			name = following.name,
			progress = progress,
			target = THREAT_TARGET,
			streak = streak,
		} or nil,
	}
end

-- A saved answer as threat_after leaves it.
local function threat_valid(difficulty)
	if type(difficulty) ~= "table" or not only_fields(difficulty, { current = true, next = true }) then
		return false, "wrong-type"
	end
	local index = threat_index(difficulty.current)
	if not index or not only_fields(difficulty.current, { challenge = true, resistance = true, name = true }) then
		return false, "unknown-level"
	end
	local next_level = difficulty.next
	if not THREAT_LEVELS[index + 1] then
		if next_level ~= nil then
			return false, "next-past-top"
		end
		return true
	end
	if
		threat_index(next_level) ~= index + 1
		or not only_fields(
			next_level,
			{ challenge = true, resistance = true, name = true, progress = true, target = true, streak = true }
		)
		or not natural(next_level.progress)
		or next_level.progress >= THREAT_TARGET
		or next_level.target ~= THREAT_TARGET
		or not natural(next_level.streak)
	then
		return false, "next-invalid"
	end
	return true
end

local function threat_log(difficulty)
	local following = difficulty.next
	-- stylua would join the parenthesized concatenation into one 135-column line.
	-- stylua: ignore
	return "THREAT current="
		.. difficulty.current.name
		.. (following and (" next=" .. following.name .. " progress=" .. following.progress
			.. "/" .. following.target .. " streak=" .. following.streak) or "")
end

-- The title's legal acceptances (issue #13; state_title.lua:171-365 at 53cc427f): privacy policy, EULA and
-- cross-play, each a version count the client writes as the served count + 1, or 1 (:236,295,343). FullSolo
-- keeps any positive count; the server's own rule is unknown.
local LEGAL_FIELDS = { privacy_policy = true, eula = true, cross_play_support = true }
local function legal_acceptance(values)
	if type(values) ~= "table" or next(values) == nil or not only_fields(values, LEGAL_FIELDS) then
		return false
	end
	for _, value in pairs(values) do
		if not natural(value) or value < 1 then
			return false
		end
	end
	return true
end

-- The account core flags a new account sets (issue #27): creation sends has_created_first_character
-- (state_main_menu.lua:359-361), the onboarding's last chapter has_completed_onboarding (narrative_stories.lua:
-- 161-165,393; account_service.lua:231-241). account.lua:18-32 writes each as the string "true" and the client
-- reads true and "true" alike (account_service.lua:151,203-207). The save field `account_core` keeps them as true;
-- the client never clears either.
local CORE_FLAGS = { has_created_first_character = true, has_completed_onboarding = true }
local function core_flags(values)
	if type(values) ~= "table" or next(values) == nil or not only_fields(values, CORE_FLAGS) then
		return false
	end
	for _, value in pairs(values) do
		if value ~= true then
			return false
		end
	end
	return true
end

-- Melk's contracts as stores.lua generates them (issues #9 and #30): the task types FullSolo observes,
-- progress within the count, a task fulfilled exactly at its count and paid then (so rewarded with it), the
-- contract fulfilled exactly when every task is and rewarded only after. No captured data is involved,
-- so a game-data re-sync never invalidates the saved contract of a known operative. Problems carry no ids.
local CONTRACT_FIELDS = {
	id = true,
	rotation = true,
	creationTime = true,
	refreshTime = true,
	reward = true,
	rerollCost = true,
	fulfilled = true,
	rewarded = true,
	tasks = true,
}
local TASK_FIELDS = { id = true, fulfilled = true, rewarded = true, reward = true, criteria = true }
local CRITERIA_FIELDS = { taskType = true, count = true, value = true, complexity = true }
local COMPLEXITIES = { easy = true, medium = true, hard = true }
local RESOURCES = { plasteel = true, diamantine = true }
-- Pickups by the team stat that counts the ones carried (stat_definitions.lua:3545-3606); minion kill tasks
-- name a sub-faction and attack type of the team_<enemy>_killed_with_<weapon> stats (:624-678).
local PICKUP_STATS = { grimoire = "grimoire_carried", tome = "scriptures_carried" }
local MINION_ENEMIES, MINION_WEAPONS = { cultist = true, renegade = true }, { melee = true, ranged = true }
local function amount_of(value, currency)
	return type(value) == "table"
		and only_fields(value, { type = true, amount = true })
		and value.type == currency
		and natural(value.amount)
end
local function epoch_ms(value)
	return type(value) == "string" and value:match("^%d+$") ~= nil
end
local function name_list(list, allowed)
	if type(list) ~= "table" or #list == 0 then
		return false
	end
	local count = 0
	for _ in pairs(list) do
		count = count + 1
	end
	if count ~= #list then
		return false
	end
	for _, name in ipairs(list) do
		if not allowed[name] then
			return false
		end
	end
	return true
end
-- Each task type's own criteria fields, as the record's contracts hold them, with their checks.
local TASK_TYPES = {
	CompleteMissions = {},
	CompleteMissionsNoDeath = {},
	KillBosses = {},
	CollectResource = {
		resourceTypes = function(value)
			return name_list(value, RESOURCES)
		end,
	},
	CollectPickup = {
		pickupTypes = function(value)
			return name_list(value, PICKUP_STATS)
		end,
		pickupType = function(value)
			return type(value) == "string" and PICKUP_STATS[value] ~= nil
		end,
	},
	KillMinions = {
		enemyType = function(value)
			return type(value) == "string" and MINION_ENEMIES[value] ~= nil
		end,
		weaponType = function(value)
			return type(value) == "string" and MINION_WEAPONS[value] ~= nil
		end,
	},
}
local function criteria_valid(criteria)
	local fields = type(criteria) == "table" and TASK_TYPES[criteria.taskType]
	if not fields then
		return false
	end
	for key in pairs(criteria) do
		if not CRITERIA_FIELDS[key] and not fields[key] then
			return false
		end
	end
	for key, check in pairs(fields) do
		if not check(criteria[key]) then
			return false
		end
	end
	return true
end
local function stat_count(value)
	return type(value) == "number" and value > 0 and value < math.huge and math.floor(value) or 0
end
-- A won mission's progress on a task (FullSolo's rule; the server's tracking is unobserved). CompleteMissions
-- counts the mission, CollectResource the listed materials the tactical overlay counted (early.lua). The rest
-- read `stats`, the mission's stats at its end (early.lua contract_stats; nil counts nothing): KillMinions
-- and KillBosses the stats the tactical overlay adds to their progress (contract_settings.lua:18-23,73-90;
-- hud_element_tactical_overlay_blueprints.lua:462-471), CollectPickup the listed pickups carried,
-- CompleteMissionsNoDeath the mission when the operative never died (session_deaths,
-- stat_definitions.lua:1497-1510).
local function contract_gain(criteria, materials, stats)
	local kind, gain = criteria.taskType, 0
	if kind == "CompleteMissions" then
		return 1
	end
	if kind == "CollectResource" then
		for _, resource in ipairs(criteria.resourceTypes) do
			gain = gain + stat_count(tonumber(materials[resource]))
		end
		return gain
	end
	if type(stats) ~= "table" then
		return 0
	end
	if kind == "CompleteMissionsNoDeath" then
		return stats.session_deaths == 0 and 1 or 0
	end
	if kind == "KillBosses" then
		return stat_count(stats.session_boss_kills)
	end
	if kind == "KillMinions" then
		return stat_count(stats["team_" .. criteria.enemyType .. "_killed_with_" .. criteria.weaponType])
	end
	for _, pickup in ipairs(criteria.pickupTypes) do
		gain = gain + stat_count(stats[PICKUP_STATS[pickup]])
	end
	return gain
end
local function contract_problem(contract)
	if type(contract) ~= "table" or not only_fields(contract, CONTRACT_FIELDS) then
		return "wrong-type"
	end
	if type(contract.id) ~= "string" or not contract.id:match("^" .. UUID .. "$") then
		return "wrong-id"
	end
	if
		contract.rotation ~= "week"
		or not epoch_ms(contract.creationTime)
		or not epoch_ms(contract.refreshTime)
		or tonumber(contract.creationTime) > tonumber(contract.refreshTime)
	then
		return "wrong-time"
	end
	if not amount_of(contract.reward, "marks") or not amount_of(contract.rerollCost, "credits") then
		return "wrong-amount"
	end
	if type(contract.fulfilled) ~= "boolean" or type(contract.rewarded) ~= "boolean" then
		return "wrong-type"
	end
	local ids, all = { [contract.id] = true }, true
	local function task_valid(task)
		if
			not only_fields(task, TASK_FIELDS)
			or type(task.id) ~= "string"
			or not task.id:match("^" .. UUID .. "$")
			or ids[task.id]
		then
			return false
		end
		ids[task.id] = true
		local criteria = task.criteria
		if not criteria_valid(criteria) then
			return false
		end
		if
			not COMPLEXITIES[criteria.complexity]
			or not natural(criteria.count)
			or criteria.count < 1
			or not natural(criteria.value)
			or criteria.value > criteria.count
		then
			return false
		end
		if
			task.fulfilled ~= (criteria.value == criteria.count)
			or task.rewarded ~= task.fulfilled
			or not amount_of(task.reward, "marks")
		then
			return false
		end
		all = all and task.fulfilled
		return true
	end
	if not valid_list(contract.tasks, task_valid) or #contract.tasks == 0 then
		return "task invalid"
	end
	if contract.fulfilled ~= all or contract.rewarded and not contract.fulfilled then
		return "wrong-state"
	end
end

-- Penances (issue #11). The penance track's id (achievements_manager.lua:679).
local PENANCE_TRACK = "dec942ce-b6ba-439c-95e2-022c5d71394d"

-- Penances by id from GET /data/<account>/account/commendations?includeAll=true (achievements_manager.lua:
-- 77-109,330-363): captured completion, whether the mission host computes it (trigger "server"; a
-- "backend" penance the backend derives from data FullSolo does not have), its score and the master ids
-- of its item rewards (player_rewards via achievements_manager.lua:766-793), nil when a reward is not an item.
function indexes.penances(data)
	local penances = {}
	local body = data.commendations
	for _, entry in ipairs(type(body) == "table" and type(body.commendations) == "table" and body.commendations or {}) do
		if type(entry) == "table" and type(entry.id) == "string" then
			local rewards = {}
			for _, reward in pairs(type(entry.rewards) == "table" and entry.rewards or {}) do
				if
					rewards
					and type(reward) == "table"
					and reward.rewardType == "item"
					and type(reward.masterId) == "string"
				then
					rewards[#rewards + 1] = reward.masterId
				else
					rewards = nil
				end
			end
			if rewards then
				table.sort(rewards)
			end
			penances[entry.id] = {
				complete = entry.complete == true,
				server = entry.trigger == "server",
				score = natural(entry.score) and entry.score or 0,
				rewards = rewards,
			}
		end
	end
	return penances
end

-- The penance track (GET /tracks/<id>): tiers of non-decreasing xpLimit whose rewards are all items
-- (penance_overview_view.lua:3559-3574 grants only those), with the captured xp and last claimed tier of
-- GET /data/<account>/trackstate/<id> (track.state; tracks.lua:18-44). Nil unless both are captured.
local function penance_track(data)
	local tiers = type(data["track_" .. PENANCE_TRACK]) == "table" and data["track_" .. PENANCE_TRACK].tiers
	local body = data["track_state_" .. PENANCE_TRACK]
	local entry = type(body) == "table" and body.track
	if type(tiers) ~= "table" or #tiers == 0 or type(entry) ~= "table" then
		return nil
	end
	for index, tier in ipairs(tiers) do
		if
			type(tier) ~= "table"
			or not natural(tier.xpLimit)
			or index > 1 and tier.xpLimit < tiers[index - 1].xpLimit
			or type(tier.rewards) ~= "table"
		then
			return nil
		end
		for _, reward in pairs(tier.rewards) do
			if type(reward) ~= "table" or reward.type ~= "item" or type(reward.id) ~= "string" then
				return nil
			end
		end
	end
	local xp, rewarded = track_progress(entry)
	return tiers, xp, rewarded
end

-- A tier's reward names, sorted, and their master ids in that order.
local function tier_rewards(tier)
	local names, masters = {}, {}
	for name in pairs(tier.rewards) do
		names[#names + 1] = name
	end
	table.sort(names)
	for index, name in ipairs(names) do
		masters[index] = tier.rewards[name].id
	end
	return names, masters
end

-- Backend tiers 0 .. n - 1 are claimable at an xp total: those whose xpLimit it reaches
-- (achievements_manager.lua:698-715; penance_overview_view.lua:1950-1987 claims tier index - 1).
local function reached_tiers(tiers, xp)
	local count = 0
	while tiers[count + 1] and tiers[count + 1].xpLimit <= xp do
		count = count + 1
	end
	return count
end

-- The served penance track xp: the captured xp plus the score of each penance completed offline. That the
-- track's xp is the sum of completed scores is read from the capture (the captured sum equals the captured
-- xpTracked); the server's own rule is unknown.
local function penance_xp(data, penances, saved)
	local _, xp = penance_track(data)
	xp = xp or 0
	for id in pairs(type(saved) == "table" and type(saved.completed) == "table" and saved.completed or {}) do
		xp = xp + (penances[id] and penances[id].score or 0)
	end
	return xp
end

-- Gear a claim minted: version 4 uuids that `free` accepts, exactly the reward master ids (as a multiset).
-- The claim checked the catalogue (grant_items); a later catalogue may lack the item (catalogued, issue #4).
local function minted(map, masters, free)
	if type(map) ~= "table" then
		return false
	end
	local wanted, count = {}, 0
	for _, master in ipairs(masters) do
		wanted[master] = (wanted[master] or 0) + 1
	end
	for uuid, master in pairs(map) do
		if
			type(uuid) ~= "string"
			or not uuid:match(V4)
			or type(master) ~= "string"
			or not wanted[master]
			or wanted[master] == 0
			or not free(uuid)
		then
			return false
		end
		wanted[master], count = wanted[master] - 1, count + 1
	end
	return count == #masters
end

local function stat_value(value)
	return type(value) == "number" and value == math.floor(value) and math.abs(value) < 2 ^ 53
end

-- The save field `penances`: completed = { [penance] = true } the client completed offline, stats =
-- { [stat] = value } it saved, claimed = { [penance] = { [gear uuid] = master id } } reward claims and
-- track = { ["<tier>"] = { [gear uuid] = master id } } penance track tiers claimed beyond the captured ones.
-- A completed penance is one the capture holds incomplete and the mission host computes; a claim needs its
-- completion and grants exactly its item rewards; track tiers follow the captured last tier without a gap
-- and stay below the tiers the served xp reaches. Returns a problem without ids, or nil.
local PENANCE_FIELDS = { completed = true, stats = true, claimed = true, track = true }
local function penance_problem(data, saved, free)
	if type(saved) ~= "table" or not only_fields(saved, PENANCE_FIELDS) then
		return "wrong-type"
	end
	local penances = indexes.penances(data)
	local completed = saved.completed or {}
	local ok, problem = check_map(completed, function(id, value)
		if value ~= true then
			return false, "wrong-type"
		end
		local penance = penances[id]
		if not penance or not penance.server or penance.complete then
			return false, "not-trackable"
		end
		return true
	end)
	if not ok then
		return "completed " .. problem
	end
	ok, problem = check_map(saved.stats or {}, function(name, value)
		if not name:match("^[%w_]+$") then
			return false, "wrong-name"
		end
		if not stat_value(value) then
			return false, "not-integer"
		end
		return true
	end)
	if not ok then
		return "stats " .. problem
	end
	ok, problem = check_map(saved.claimed or {}, function(id, gear)
		if not completed[id] then
			return false, "not-completed"
		end
		local rewards = penances[id].rewards
		if not rewards or #rewards == 0 then
			return false, "no-rewards"
		end
		if not minted(gear, rewards, free) then
			return false, "wrong-gear"
		end
		return true
	end)
	if not ok then
		return "claimed " .. problem
	end
	if saved.track == nil then
		return nil
	end
	local tiers, _, rewarded = penance_track(data)
	if not tiers then
		return "track uncaptured"
	end
	---@cast rewarded -nil -- penance_track returns tiers and rewarded together.
	local reached, last = reached_tiers(tiers, penance_xp(data, penances, saved)), rewarded
	ok, problem = check_map(saved.track, function(key, gear)
		local tier = key:match("^%d+$") and tonumber(key)
		if not tier or tier <= rewarded or tier >= reached then
			return false, "tier out-of-range"
		end
		local _, masters = tier_rewards(tiers[tier + 1])
		if not minted(gear, masters, free) then
			return false, "wrong-gear"
		end
		last = math.max(last, tier)
		return true
	end)
	if not ok then
		return "track " .. problem
	end
	for tier = rewarded + 1, last do
		if saved.track[tostring(tier)] == nil then
			return "track gap"
		end
	end
end

-- Penance reward gear as the gear pages serve it: the captured penance gear's shape, the master id and
-- the catalogue's slots, no operative and no overrides. By uuid.
local function penance_gear(catalogue, saved)
	local items = {}
	local function add(map)
		for uuid, master in pairs(map) do
			local entry = catalogue[master]
			items[uuid] =
				{ slots = copy(type(entry) == "table" and entry.slots or {}), masterDataInstance = { id = master } }
		end
	end
	for _, map in pairs(type(saved) == "table" and saved.claimed or {}) do
		add(map)
	end
	for _, map in pairs(type(saved) == "table" and saved.track or {}) do
		add(map)
	end
	return items
end

-- Operatives created offline (save field `created`, issue #5) by id, and their gear by uuid.
function indexes.created(state)
	local characters, gear = {}, {}
	for id, entry in pairs(type(state.created) == "table" and state.created or {}) do
		characters[id] = entry.character
		for uuid, item in pairs(entry.gear) do
			gear[uuid] = item
		end
	end
	return characters, gear
end

-- An expedition statistics path (issue #36), segments joined by "|" under "expedition" as the client
-- builds them (expedition_service.lua:843-848; account.lua:204-217): its segments, or nil.
local function expedition_segments(path)
	if type(path) ~= "string" or (path ~= "expedition" and path:sub(1, 11) ~= "expedition|") then
		return nil
	end
	local segments = {}
	for segment in (path .. "|"):gmatch("(.-)|") do
		if not segment:match("^[%w_%-]+$") then
			return nil
		end
		segments[#segments + 1] = segment
	end
	return segments
end

-- The save field `expedition` (issue #36): claimed = { [track id] = { node ids } } in claim order and
-- statistics = { [path] = { [stat] = natural } }. Claims need not name a node of the served track: a re-sync
-- may bring another rotation, and older entries then stay as history. Returns a problem, or nil.
local EXPEDITION_FIELDS = { claimed = true, statistics = true }
local function expedition_problem(saved)
	if type(saved) ~= "table" or not only_fields(saved, EXPEDITION_FIELDS) then
		return "wrong-type"
	end
	local ok, problem = check_map(saved.claimed or {}, function(track_id, nodes)
		if not track_id:match("^" .. UUID .. "$") or type(nodes) ~= "table" then
			return false, "wrong-type"
		end
		local seen, count = {}, 0
		for _ in pairs(nodes) do
			count = count + 1
		end
		if count ~= #nodes then
			return false, "wrong-type"
		end
		for _, node_id in ipairs(nodes) do
			if type(node_id) ~= "string" or not node_id:match("^node_[%w_%-]+$") or seen[node_id] then
				return false, "wrong-node"
			end
			seen[node_id] = true
		end
		return true
	end)
	if not ok then
		return "claimed " .. problem
	end
	ok, problem = check_map(saved.statistics or {}, function(path, value)
		if not expedition_segments(path) then
			return false, "wrong-path"
		end
		return check_map(value, function(_, number)
			return natural(number), "wrong-value"
		end)
	end)
	if not ok then
		return "statistics " .. problem
	end
end

-- Local save deltas may name captured or created operatives, captured, purchased or created gear
-- and captured wallets. Purchased offer ids and gear no current offer names are history from an
-- earlier store rotation. Crafting (issue #8) may change weapon and gadget overrides, sacrifice gear no
-- operative holds, raise captured mastery tracks and mark captured blessing ranks bought. Problems
-- never carry ids. `data` must already pass Router.validate.
-- `creation` is creation.lua's object; without it a save holding created operatives is refused.
-- `havoc` is havoc.lua's object; without it a save holding a Havoc order is refused.
function Router.validate_state(data, state, creation, havoc)
	if type(state) ~= "table" then
		return false, "state wrong-type"
	end
	for key in pairs(state) do
		if not state_fields[key] then
			return false, "state unknown-field"
		end
	end
	local operatives = indexes.operatives(data)
	local gear = indexes.gear(data)
	local offers, offer_by_gear = indexes.offers(data)
	local offered = offered_gear(data)
	local _, cosmetic_offers = indexes.cosmetics(data)
	local account = data.authentication.sub
	local purchased = type(state.purchased_offers) == "table" and state.purchased_offers or {}
	local added = type(state.gear_added) == "table" and state.gear_added or {}
	-- Each created entry passes creation.check; its id and gear uuids name nothing captured, purchased,
	-- sellable or created elsewhere.
	if state.created ~= nil then
		if not creation then
			return false, "created unavailable"
		end
		local seen = {}
		local function taken(id)
			return id == account
				or operatives[id]
				or gear[id]
				or added[id]
				or offer_by_gear[id]
				or cosmetic_offers[id]
				or seen[id]
		end
		local ok, problem = check_map(state.created, function(id, entry)
			if not id:match("^" .. UUID .. "$") then
				return false, "wrong-id"
			end
			if taken(id) then
				return false, "taken-id"
			end
			seen[id] = true
			local valid, issue = creation.check(id, entry, data.master_items_download)
			if not valid then
				return false, issue
			end
			for uuid in pairs(entry.gear) do
				if taken(uuid) or state.created[uuid] then
					return false, "taken-id"
				end
				seen[uuid] = true
			end
			return true
		end)
		if not ok then
			return false, "created " .. problem
		end
	end
	local created, created_gear = indexes.created(state)
	local function operative(id)
		return operatives[id] or created[id]
	end
	-- Penance reward gear: uuids nothing else in the dataset or the save names.
	local penance_items = {}
	if state.penances ~= nil then
		local seen = {}
		local problem = penance_problem(data, state.penances, function(uuid)
			if
				uuid == account
				or operatives[uuid]
				or gear[uuid]
				or added[uuid]
				or offer_by_gear[uuid]
				or offered[uuid]
				or created[uuid]
				or created_gear[uuid]
				or cosmetic_offers[uuid]
				or seen[uuid]
			then
				return false
			end
			seen[uuid] = true
			return true
		end)
		if problem then
			return false, "penances " .. problem
		end
		penance_items = penance_gear(data.master_items_download, state.penances)
	end
	-- Bought cosmetics (issue #14): { [gear id] = master id } of offers the captured credits cosmetics
	-- stores sell, never captured gear.
	local cosmetic_items = {}
	if state.cosmetics ~= nil then
		local ok, problem = check_map(state.cosmetics, function(uuid, master_id)
			if type(master_id) ~= "string" then
				return false, "wrong-type"
			end
			if cosmetic_offers[uuid] == nil then
				return false, "unoffered-gear"
			end
			if cosmetic_offers[uuid] ~= master_id then
				return false, "wrong-master"
			end
			if gear[uuid] or added[uuid] or created_gear[uuid] or penance_items[uuid] or offer_by_gear[uuid] then
				return false, "taken-gear"
			end
			cosmetic_items[uuid] = cosmetic_item(data.master_items_download, master_id)
			return true
		end)
		if not ok then
			return false, "cosmetics " .. problem
		end
	end
	-- Weapon cosmetics applied offline (issue #14). weapon_skins is { [weapon gear id] = skin master id,
	-- or "" once removed }. weapon_trinkets is { [weapon gear id] = { [trinket path] = trinket master id,
	-- or "" once removed } }, the path dotted below the weapon's attachments as the request names it.
	-- Captured weapons keep these master ids in overrides.slot_weapon_skin and overrides.attachments.
	-- FullSolo's rule (the server's is unknown) is that the account holds gear of that master in the slot.
	-- A skin must also fit the weapon (skin_fits). A trinket path must end in a trinket slot, and in one of
	-- the weapon item's trinket slots when the catalogue holds the item.
	local held = {}
	for _, map in ipairs({ gear, added, created_gear, penance_items, cosmetic_items }) do
		for _, item in pairs(map) do
			local instance = type(item) == "table" and item.masterDataInstance
			if type(instance) == "table" and type(instance.id) == "string" then
				for _, slot in ipairs(type(item.slots) == "table" and item.slots or {}) do
					held[slot] = held[slot] or {}
					held[slot][instance.id] = true
				end
			end
		end
	end
	local function weapon_of(uuid)
		return gear[uuid] or added[uuid] or created_gear[uuid] or penance_items[uuid]
	end
	if state.weapon_skins ~= nil then
		local ok, problem = check_map(state.weapon_skins, function(uuid, skin)
			local weapon = weapon_of(uuid)
			if not weapon then
				return false, "unknown-gear"
			end
			if type(skin) ~= "string" then
				return false, "wrong-type"
			end
			if skin == "" then
				return true
			end
			if not (held.slot_weapon_skin or {})[skin] then
				return false, "unowned-skin"
			end
			if skin_fits(data.master_items_download, weapon, skin) == false then
				return false, "unfitting-skin"
			end
			return true
		end)
		if not ok then
			return false, "weapon_skins " .. problem
		end
	end
	if state.weapon_trinkets ~= nil then
		local ok, problem = check_map(state.weapon_trinkets, function(uuid, trinkets)
			local weapon = weapon_of(uuid)
			if not weapon then
				return false, "unknown-gear"
			end
			local instance = type(weapon.masterDataInstance) == "table" and weapon.masterDataInstance
			local master = instance and data.master_items_download[instance.id]
			local slots = type(master) == "table" and trinket_slots(master.attachments)
			return check_map(trinkets, function(path, trinket)
				local slot_id = trinket_slot_of(path)
				if not slot_id or slots and (not slots[slot_id] or slots[slot_id].path ~= path) then
					return false, "unknown-slot"
				end
				if type(trinket) ~= "string" then
					return false, "wrong-type"
				end
				if trinket ~= "" and not (held[slot_id] or {})[trinket] then
					return false, "unowned-trinket"
				end
				return true
			end)
		end)
		if not ok then
			return false, "weapon_trinkets " .. problem
		end
	end
	-- Captured operatives deleted offline: { [captured id] = true }. A deleted created operative leaves
	-- `created` instead. Every answer leaves a deleted operative out, so it cannot be the selected one.
	if state.deleted ~= nil then
		local ok, problem = check_map(state.deleted, function(id, value)
			if value ~= true then
				return false, "wrong-type"
			end
			if not operatives[id] then
				return false, "unknown-operative"
			end
			return true
		end)
		if not ok then
			return false, "deleted " .. problem
		end
	end
	if
		state.selected_character ~= nil
		and (not operative(state.selected_character) or state.deleted and state.deleted[state.selected_character])
	then
		return false, "selected_character unknown-operative"
	end
	if state.mission_seq ~= nil and not natural(state.mission_seq) then
		return false, "mission_seq not-natural"
	end
	if state.legal ~= nil and not legal_acceptance(state.legal) then
		return false, "legal wrong-shape"
	end
	if state.account_core ~= nil and not core_flags(state.account_core) then
		return false, "account_core wrong-shape"
	end
	local catalogue = data.master_items_download
	local tracks = indexes.tracks(data)
	local track_states = indexes.track_states(data)
	local equipped = {}
	for _, inventory in pairs(inventories(data, state, created)) do
		for _, uuid in pairs(inventory) do
			equipped[uuid] = true
		end
	end
	-- Gear whose item the catalogue lacks (catalogued, issue #4) keeps its saved crafting and sacrifice.
	local function craftable(uuid)
		local item = gear[uuid] or added[uuid] or created_gear[uuid]
		if type(item) ~= "table" or type(item.masterDataInstance) ~= "table" then
			return false
		end
		if not catalogued(catalogue, item) then
			return true
		end
		local kind = catalogue[item.masterDataInstance.id].item_type
		return kind == "WEAPON_MELEE" or kind == "WEAPON_RANGED" or kind == "GADGET"
	end
	-- A blessing or perk a later catalogue lacks stays saved: the client drops it from the item
	-- (master_items.lua:92-120,135), and crafting checks the catalogue when it writes one.
	local function trait_entry(entry)
		return only_fields(entry, { id = true, rarity = true, value = true, modified = true })
			and type(entry.id) == "string"
			and natural(entry.rarity)
			and entry.rarity >= 1
			and entry.rarity <= 4
			and (entry.value == nil or type(entry.value) == "number")
			and (entry.modified == nil or entry.modified == 1)
	end
	local function stat_entry(entry)
		return only_fields(entry, { name = true, value = true })
			and type(entry.name) == "string"
			and type(entry.value) == "number"
			and entry.value >= 0
			and entry.value <= 1
	end
	local checks = {
		characters = function(id, entry)
			local character = operative(id)
			if not character then
				return false, "unknown-operative"
			end
			return check_map(entry, function(field, value)
				if field == "inventory" then
					-- The item must fit the slot; the operative need not have held the slot before. Gear whose item
					-- the catalogue lacks stays equipped unchecked: penance gear takes its slots from the catalogue.
					return check_map(value, function(slot, gear_id)
						if gear_id == false then
							return true -- emptied offline (the router's unequip)
						end
						local item = gear[gear_id]
							or added[gear_id]
							or created_gear[gear_id]
							or penance_items[gear_id]
							or cosmetic_items[gear_id]
						if not item then
							return false, "unknown-gear"
						end
						local fits = false
						for _, name in ipairs(type(item.slots) == "table" and item.slots or {}) do
							fits = fits or name == slot
						end
						if not fits and catalogued(catalogue, item) then
							return false, "wrong-slot"
						end
						return true
					end)
				elseif field == "body_build" then
					-- Archetype settings are not loaded when the save is, so only the type is checked here;
					-- the /bodybuild write checked the value against the operative's archetype.
					if type(value) ~= "string" then
						return false, "wrong-body-build"
					end
					return true
				elseif field == "character_height" then
					if not valid_height(value) then
						return false, "invalid-height"
					end
					return true
				elseif field == "vocation" then
					return check_map(value, function(name, packed)
						if name ~= "talents" and name ~= "expertise" then
							return false, "unknown-field"
						end
						if type(packed) ~= "string" then
							return false, "not-string"
						end
						return true
					end)
				end
				return false, "unknown-field"
			end)
		end,
		progression = function(id, entry)
			if not operative(id) then
				return false, "unknown-operative"
			end
			return check_map(entry, function(field, value)
				if field ~= "currentXp" then
					return false, "unknown-field"
				end
				if not natural(value) then
					return false, "not-natural"
				end
				return true
			end)
		end,
		wallets = function(owner, entry)
			if owner ~= account and not operatives[owner] then
				return false, "unknown-owner"
			end
			return check_map(entry, function(currency, wallet)
				if not captured_wallet(data, owner, currency) then
					return false, "uncaptured-wallet"
				end
				if type(wallet) ~= "table" then
					return false, "wrong-type"
				end
				for field in pairs(wallet) do
					if field ~= "amount" and field ~= "lastTransactionId" then
						return false, "unknown-field"
					end
				end
				if not natural(wallet.amount) then
					return false, "amount not-natural"
				end
				if wallet.lastTransactionId ~= nil and not natural(wallet.lastTransactionId) then
					return false, "lastTransactionId not-natural"
				end
				return true
			end)
		end,
		narrative = function(id, entry)
			-- Only operatives whose narrative is captured or created empty, so the merged read can be served.
			if not created[id] and (not operatives[id] or data["character_narrative." .. id] == nil) then
				return false, "unknown-operative"
			end
			return check_map(entry, function(kind, values)
				-- narrative_manager.lua:182-213: stories hold chapter backend ids, events booleans.
				local expected = kind == "events" and "boolean" or kind == "stories" and "number"
				if not expected then
					return false, "unknown-field"
				end
				return check_map(values, function(_, value)
					if type(value) ~= expected then
						return false, "wrong-type"
					end
					return true
				end)
			end)
		end,
		-- Any id: one no current store names is a purchase from an earlier rotation. Ownership of a
		-- current offer also needs its gear (owns).
		purchased_offers = function(_, value)
			if value ~= true then
				return false, "wrong-type"
			end
			return true
		end,
		-- Purchased gear as the gear pages serve it (gear.lua:10-34 keys it by uuid), never captured.
		-- Gear of a current offer is that purchased offer's gearId. Gear no current offer names was
		-- bought in an earlier rotation: it must name a known operative. The catalogue need not hold its
		-- item (catalogued, issue #4).
		gear_added = function(uuid, item)
			if gear[uuid] then
				return false, "captured-gear"
			end
			local offer_id = offer_by_gear[uuid]
			if offer_id and purchased[offer_id] ~= true or not offer_id and offered[uuid] then
				return false, "unpurchased-gear"
			end
			if type(item) ~= "table" then
				return false, "wrong-type"
			end
			for field in pairs(item) do
				if field ~= "characterId" and field ~= "slots" and field ~= "masterDataInstance" then
					return false, "unknown-field"
				end
			end
			local owner = offer_id and offers[offer_id].operative or operative(item.characterId) and item.characterId
			if not owner or item.characterId ~= owner then
				return false, "wrong-operative"
			end
			local slots, count = item.slots, 0
			if type(slots) ~= "table" or #slots == 0 then
				return false, "slots wrong-type"
			end
			for _, slot in pairs(slots) do
				if type(slot) ~= "string" then
					return false, "slots wrong-type"
				end
				count = count + 1
			end
			if count ~= #slots then
				return false, "slots wrong-type"
			end
			local master = item.masterDataInstance
			if
				type(master) ~= "table"
				or type(master.overrides) ~= "table"
				or type(master.id) ~= "string"
				or offer_id and master.id ~= offers[offer_id].offer.description.id
			then
				return false, "wrong-master"
			end
			for field in pairs(master) do
				if field ~= "id" and field ~= "overrides" then
					return false, "unknown-field"
				end
			end
			return true
		end,
		-- Crafted overrides fields of known weapon or gadget gear.
		gear_crafted = function(uuid, crafted)
			if not craftable(uuid) then
				return false, "not-craftable"
			end
			if type(crafted) ~= "table" then
				return false, "wrong-type"
			end
			for field, value in pairs(crafted) do
				local ok
				if field == "rarity" then
					ok = natural(value) and value >= 1 and value <= 5
				elseif field == "baseItemLevel" or field == "itemLevel" then
					ok = natural(value)
				elseif field == "perks" or field == "traits" then
					ok = valid_list(value, trait_entry)
				elseif field == "base_stats" or field == "expertise_stat_increases" then
					ok = valid_list(value, stat_entry)
				else
					return false, "unknown-field"
				end
				if not ok then
					return false, field .. " invalid"
				end
			end
			return true
		end,
		-- Sacrificed gear: known weapons no operative holds.
		gear_removed = function(uuid, value)
			if value ~= true then
				return false, "wrong-type"
			end
			if not craftable(uuid) then
				return false, "not-craftable"
			end
			if equipped[uuid] then
				return false, "equipped-gear"
			end
			return true
		end,
		-- Weapon mastery tracks only: xp up to the last tier's xpLimit (or the captured xp above it), claims up
		-- to the last tier the served xp reaches. The router serves the higher of captured and saved progress,
		-- so saved progress below the captured one is a save from before a game-data re-sync, not an error.
		-- A track id the mastery list lacks is one a later re-sync retired with its weapon: its progress stays
		-- saved with a shape check only and is not served.
		mastery = function(id, entry)
			if type(entry) ~= "table" or not only_fields(entry, { xp = true, rewarded = true }) then
				return false, "wrong-type"
			end
			local track = tracks[id]
			if not track then
				if type(id) ~= "string" or not id:match("^" .. UUID .. "$") then
					return false, "unknown-track"
				end
				local claimed = entry.rewarded
				if
					natural(entry.xp)
					and type(claimed) == "number"
					and claimed == math.floor(claimed)
					and claimed >= -1
				then
					return true
				end
				return false, "wrong-type"
			end
			local xp, rewarded = track_progress(track_states[id])
			if not natural(entry.xp) or entry.xp > math.max(xp, track.tiers[#track.tiers].xpLimit) then
				return false, "xp out-of-range"
			end
			local claimed = entry.rewarded
			if
				type(claimed) ~= "number"
				or claimed ~= math.floor(claimed)
				or claimed < -1
				or claimed > rewarded and claimed >= mastery_level(track, math.max(xp, entry.xp))
			then
				return false, "rewarded out-of-range"
			end
			return true
		end,
		-- Bought blessing ranks as sticker-book seen bits of captured, valid ranks.
		blessings = function(category, entry)
			local book = type(data.account_traits[category]) == "table" and data.account_traits[category]
			if not book or type(book.stickerBook) ~= "table" or not natural(book.numRanks) then
				return false, "unknown-category"
			end
			return check_map(entry, function(name, bits)
				local mask = book.stickerBook[name]
				if not natural(mask) then
					return false, "unknown-blessing"
				end
				if not natural(bits) or bits == 0 or bits >= 2 ^ book.numRanks then
					return false, "bits invalid"
				end
				for rank = 1, book.numRanks do
					if flag(bits, rank - 1) and blessing_status(mask, nil, rank) == "invalid" then
						return false, "invalid-rank"
					end
				end
				return true
			end)
		end,
		-- Melk's contract of a captured or created operative.
		contracts = function(id, contract)
			if not operative(id) then
				return false, "unknown-operative"
			end
			local problem = contract_problem(contract)
			if problem then
				return false, problem
			end
			return true
		end,
		-- Story missions completed offline (issue #28), by campaign and mission. A game-data re-sync replaces
		-- the campaigns list, so names it no longer holds stay valid; served access lists apply only the
		-- names they list, and mission_complete saves only listed ones.
		campaigns = function(id, entry)
			if not operative(id) then
				return false, "unknown-operative"
			end
			return check_map(entry, function(campaign, missions)
				if type(campaign) ~= "string" then
					return false, "wrong-type"
				end
				return check_map(missions, function(mission, value)
					if type(mission) ~= "string" or value ~= true then
						return false, "wrong-type"
					end
					return true
				end)
			end)
		end,
		-- Threat level progress (issue #29) of a captured or created operative.
		difficulty = function(id, entry)
			if not operative(id) then
				return false, "unknown-operative"
			end
			return threat_valid(entry)
		end,
	}
	for name, check in pairs(checks) do
		if state[name] ~= nil then
			local ok, problem = check_map(state[name], check)
			if not ok then
				return false, name .. " " .. problem
			end
		end
	end
	-- Havoc (issue #12): the saved order, activated mission and ranks within the captured rank system.
	if state.havoc ~= nil then
		if not havoc then
			return false, "havoc unavailable"
		end
		local problem = havoc.check(state.havoc)
		if problem then
			return false, "havoc " .. problem
		end
	end
	-- Expeditions (issue #36): claimed nodes and statistics (expedition_problem).
	if state.expedition ~= nil then
		local problem = expedition_problem(state.expedition)
		if problem then
			return false, "expedition " .. problem
		end
	end
	return true
end

-- Issue #21: before Stores.gear_id the generated stores minted gear ids outside version 4 form, which
-- the client's inventory drops. A save's gear ids in another form are rewritten with `gear_id`
-- (Stores.gear_id) wherever the save names gear: the keys of gear_added, gear_crafted, gear_removed and
-- each created operative's gear, and the values of each saved and created inventory. Regenerated offers
-- carry the same rewritten ids, so purchases stay owned. Returns the number of rewritten ids, or nil and
-- a reason without ids when a rewritten id would name something the save or the dataset already names.
-- Runs on a loaded save before Router.validate_state, which then checks the result as any save. Penance
-- reward gear was always minted in version 4 form, so its ids are only reserved here.
function Router.migrate_gear_ids(data, state, gear_id)
	if type(state) ~= "table" then
		return 0
	end
	local keyed, inventories_of = {}, {}
	for _, field in ipairs({ "gear_added", "gear_crafted", "gear_removed", "weapon_skins", "weapon_trinkets" }) do
		if type(state[field]) == "table" then
			keyed[#keyed + 1] = state[field]
		end
	end
	local function inventory_of(holder)
		if type(holder) == "table" and type(holder.inventory) == "table" then
			inventories_of[#inventories_of + 1] = holder.inventory
		end
	end
	for _, entry in pairs(type(state.characters) == "table" and state.characters or {}) do
		inventory_of(entry)
	end
	-- Every id the dataset or the save names, gear or not; gear the ids the save names as gear.
	local named, gear = { [data.authentication.sub] = true }, {}
	for id, entry in pairs(type(state.created) == "table" and state.created or {}) do
		named[id] = true
		if type(entry) == "table" then
			if type(entry.gear) == "table" then
				keyed[#keyed + 1] = entry.gear
			end
			inventory_of(entry.character)
		end
	end
	for id in pairs(indexes.operatives(data)) do
		named[id] = true
	end
	for id in pairs(indexes.gear(data)) do
		named[id] = true
	end
	for id in pairs(offered_gear(data)) do
		named[id] = true
	end
	-- Bought cosmetics keep their version 4 store ids; a migrated id must not take one.
	for id in pairs(select(2, indexes.cosmetics(data))) do
		named[id] = true
	end
	for _, maps in pairs(type(state.penances) == "table" and { state.penances.claimed, state.penances.track } or {}) do
		for _, map in pairs(type(maps) == "table" and maps or {}) do
			for id in pairs(type(map) == "table" and map or {}) do
				named[id] = true
			end
		end
	end
	for _, map in ipairs(keyed) do
		for id in pairs(map) do
			named[id], gear[id] = true, true
		end
	end
	for _, inventory in ipairs(inventories_of) do
		for _, id in pairs(inventory) do
			named[id], gear[id] = true, true
		end
	end
	local renamed, claimed, count = {}, {}, 0
	for id in pairs(gear) do
		if type(id) == "string" and id:match("^" .. UUID .. "$") and not id:match(V4) then
			local new = gear_id(id)
			if named[new] or claimed[new] then
				return nil, "gear id migration collision"
			end
			renamed[id], claimed[new], count = new, true, count + 1
		end
	end
	if count == 0 then
		return 0
	end
	for _, map in ipairs(keyed) do
		local moved = {}
		for id, value in pairs(map) do
			if renamed[id] then
				moved[id] = value
			end
		end
		for id, value in pairs(moved) do
			map[id], map[renamed[id]] = nil, value
		end
	end
	for _, inventory in ipairs(inventories_of) do
		for slot, id in pairs(inventory) do
			if renamed[id] then
				inventory[slot] = renamed[id]
			end
		end
	end
	return count
end

-- FullSolo's own end-of-mission amounts for challenge 1-5, not the server's: its formula is unknown.
-- Challenges 2-5 take the median credits and xp the online mission board offered at that challenge
-- (tools/records.py summary over the first record, 188 missions; mission_board.lua:7-17). The board
-- offered no challenge 1 mission, so challenge 1 repeats challenge 2.
local REWARD_CREDITS = { 4180, 4180, 7440, 14820, 19950 }
local REWARD_XP = { 2000, 2000, 3100, 4250, 5450 }
-- Weapon mastery xp a won mission adds to each equipped weapon's track. Four online wins at challenge 3
-- (record of 2026-12-09) each paid 19200 per weapon whatever their circumstance, play time or kills. Other
-- challenges are unobserved: FullSolo scales 19200 by the challenge's xp against challenge 3's.
local MASTERY_XP = {}
for level, xp in ipairs(REWARD_XP) do
	MASTERY_XP[level] = math.floor(19200 * xp / REWARD_XP[3] + 0.5)
end

local function section(state, name, id)
	state[name] = state[name] or {}
	state[name][id] = state[name][id] or {}
	return state[name][id]
end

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
	notify = notify or function() end
	local account = data.authentication.sub
	local operatives, operative_index = indexes.operatives(data)
	local gear = indexes.gear(data)
	local offers, offer_gear = indexes.offers(data)
	local cosmetics_stores, cosmetic_offers = indexes.cosmetics(data)
	-- Purchased gear joins the captured page without a next link (gear.lua:22-32 reads all pages).
	local last_gear_page
	for name, body in pairs(data) do
		if
			name:match("^gear_page_%x+$") and not (type(body._links) == "table" and type(body._links.next) == "table")
		then
			last_gear_page = last_gear_page == nil and name or false
		end
	end
	local captured_xp, progressed = {}, {}
	for _, entry in ipairs(data.progression.progressionInfo) do
		if type(entry) == "table" and type(entry.id) == "string" then
			captured_xp[entry.id] = tonumber(entry.currentXp)
			progressed[entry.id] = true
		end
	end
	-- backend_utilities.lua:237-283 prefixes /data/<account>/characters to per-operative paths.
	local character_prefix = "/data/" .. account .. "/characters/"
	-- Operatives created offline live in the save; Router.validate_state has checked them.
	local function created_entries()
		return store.state.created or {}
	end
	local function created(id)
		local entry = created_entries()[id]
		return entry and entry.character
	end
	-- Captured operatives deleted offline (save field `deleted`) stay out of every answer, and requests
	-- naming one are denied as for an unknown id. Their ids stay taken.
	local function deleted(id)
		return store.state.deleted ~= nil and store.state.deleted[id] == true
	end
	local function operative(id)
		return operatives[id] and not deleted(id) and operatives[id] or created(id)
	end
	-- The list's entries whose id names no deleted operative, in order; captured_listed() is the captured
	-- operatives still served.
	local function without_deleted(list)
		local kept = {}
		for _, entry in ipairs(list) do
			if not (type(entry) == "table" and deleted(entry.id)) then
				kept[#kept + 1] = entry
			end
		end
		return kept
	end
	local function captured_listed()
		return without_deleted(data.characters.characters)
	end
	local function created_ids()
		local ids = {}
		for id in pairs(created_entries()) do
			ids[#ids + 1] = id
		end
		table.sort(ids)
		return ids
	end
	-- Logs name operatives by their place in the served list (created ones follow the captured ones).
	local function index_of(id)
		if operative_index[id] then
			return operative_index[id]
		end
		for index, other in ipairs(created_ids()) do
			if other == id then
				return #data.characters.characters + index
			end
		end
	end
	local function gear_item(uuid)
		local added = store.state.gear_added
		if gear[uuid] or (added and added[uuid]) then
			return gear[uuid] or added[uuid]
		end
		for _, entry in pairs(created_entries()) do
			if entry.gear[uuid] then
				return entry.gear[uuid]
			end
		end
		local cosmetics = store.state.cosmetics
		if cosmetics and cosmetics[uuid] then
			return cosmetic_item(data.master_items_download, cosmetics[uuid])
		end
		return store.state.penances and penance_gear(data.master_items_download, store.state.penances)[uuid]
	end
	-- FullSolo's creation template: the server-filled cosmetics of the first captured operative without a
	-- progression entry (a new one, profile_utils.lua:80-82); without one the client shows its fallback items.
	local template_inventory = {}
	for _, character in ipairs(data.characters.characters) do
		if not progressed[character.id] then
			for slot, uuid in pairs(character.inventory) do
				if gear[uuid] then
					template_inventory[slot] = gear[uuid].masterDataInstance.id
				end
			end
			break
		end
	end
	local function access_body(id)
		local body = data["character_access." .. tostring(id)]
		return type(body) == "table" and type(body.access) == "table" and body or nil
	end
	-- A created operative's journey GETs (mission_board.lua:241-292): an access list created_access derives
	-- from a captured list, the selected operative's first, and the difficulty and skip answers the record's
	-- created operative was served. Without any captured list, from FullSolo's rule (rule_access) over the served
	-- campaigns list and the client's mission templates, built when first needed: the templates load with the
	-- main menu (missions.lua). Without either, creation is denied. Online a new operative
	-- starts the player journey at its first mission until it skips the journey in the hub's popup
	-- (mechanism_hub.lua:219-266). Creation saves an empty player-journey entry in `campaigns` for that, and
	-- the skip and won journey missions fill it. Operatives created by FullSolo 0.4 or earlier have no such
	-- entry and keep the access of an operative created online with the journey skipped (issue #28).
	local created_journey, skipped_journey
	local journey_source = access_body(data.selected_character)
	for _, character in ipairs(data.characters.characters) do
		journey_source = journey_source or access_body(character.id)
	end
	local function set_journey(access)
		created_journey = {
			["/access"] = { status = 200, body = { access = created_access(access, false) } },
			["/difficulty"] = { status = 200, body = copy(CREATED_DIFFICULTY) },
			["/campaigns/player-journey/skip"] = { status = 200, body = { skippable = true } },
		}
		skipped_journey = { access = created_access(access, true) }
	end
	if journey_source then
		set_journey(journey_source.access)
	end
	-- created_journey, or nil while neither a captured list nor the rule's inputs are available.
	local function journey()
		if not created_journey and game_require and data.campaigns then
			local ok, templates = pcall(game_require, MISSION_TEMPLATES)
			local access = ok and rule_access(data.campaigns, templates)
			if access then
				set_journey(access)
				log("JOURNEY access list from FullSolo's rule entries=" .. #access)
			end
		end
		return created_journey
	end
	local function journey_from_start(id)
		local saved = store.state.campaigns and store.state.campaigns[id]
		return saved ~= nil and saved["player-journey"] ~= nil
	end
	-- A created operative's access body before saved story progress, or nil.
	local function created_access_body(id)
		if not journey() then
			return nil
		end
		return journey_from_start(id) and created_journey["/access"].body or skipped_journey
	end
	local story_index = indexes.story(data)
	-- An operative's access list as served, saved story progress included, or nil.
	local function access_list(id)
		local body = access_body(id)
		if created(id) then
			body = created_access_body(id)
		end
		if not body then
			return nil
		end
		local saved = store.state.campaigns and store.state.campaigns[id]
		return progress_access(copy(body.access), saved or {})
	end
	-- Threat level progress (issue #29): the difficulty answer an operative is served (saved progress, else
	-- the captured answer, else for a created operative the record's created one) and the answer after a
	-- mission by threat_after.
	local function served_difficulty(id)
		local saved = store.state.difficulty and store.state.difficulty[id]
		if saved then
			return saved
		end
		local body = data["character_difficulty." .. tostring(id)]
		if type(body) == "table" and type(body.difficulty) == "table" then
			return body.difficulty
		end
		return created(id) and journey() and created_journey["/difficulty"].body.difficulty or nil
	end
	local function threat_progress(id, result, challenge, resistance)
		local difficulty = served_difficulty(id)
		local index = difficulty and threat_index(difficulty.current)
		if not index then
			log("THREAT unchanged (no difficulty answer)")
			return nil
		end
		local ids, others = created_ids(), 0
		for _, character in ipairs(captured_listed()) do
			ids[#ids + 1] = character.id
		end
		for _, other in ipairs(ids) do
			local answer = other ~= id and served_difficulty(other)
			local level = answer and threat_index(answer.current)
			if level and level > index then
				others = others + 1
			end
		end
		return threat_after(difficulty, result, challenge, resistance, others)
	end
	-- Without a usable curve, saved XP only moves the captured entry and no level changes.
	local curve, curve_problem = level_curve(data)
	-- Sets an entry's level fields from a saved total along the curve. Returns false instead of
	-- lowering the entry's level. The server's level-up PUT and its level rewards (progression.lua:66-83,
	-- progression_manager.lua:973-991) are not reproduced: entries never wait at neededXpForNextLevel 0.
	-- talentPoints = level is FullSolo's rule: the client takes the points from this entry only
	-- (profile_utils.lua:81,655; talent_builder_view.lua:1378-1383) and every captured level-30 entry
	-- holds 30. The server's rule below level 30 is unknown; captured points are never lowered.
	local function level_entry(entry, xp)
		---@cast curve -nil -- Callers run level_entry only with a curve.
		local level = level_of(curve, xp)
		if level < (entry.currentLevel or 1) then
			return false
		end
		entry.currentLevel = level
		entry.currentXp = xp
		entry.currentXpInLevel = xp - curve[level]
		entry.neededXpForNextLevel = curve[level + 1] and curve[level + 1] - xp or -1
		entry.eligibleForLevel = false
		entry.talentPoints = math.max(tonumber(entry.talentPoints) or 0, level)
		return true
	end
	local routes, route_names = {}, {}
	-- With a disabled store the selection lives in router memory only. A deleted selection falls back to
	-- the first served operative, which the client also picks when the selected id is not listed
	-- (profiles_service.lua:57-67); with none left it is nil, as for an account without operatives.
	local selected_id = data.selected_character
	local function selection()
		local id = selected_id
		if store.enabled then
			id = store.state.selected_character or data.selected_character
		end
		if operative(id) then
			return id
		end
		local first = captured_listed()[1]
		return first and first.id or created_ids()[1]
	end
	local catalogue_url = data.master_items_metadata.playerItems.href
	for name, body in pairs(data) do
		local source = manifest.files[name .. ".json"]
		if source.kind == "http" then
			local is_url = name == "master_items_download"
			local key = Router.normalize(source.request_path, is_url)
			if not key or (is_url and source.request_path ~= catalogue_url) then
				log("DATA refused manifest/" .. name .. "/request_path mismatch")
				return nil
			end
			-- Validated: a keyed entry's request names exactly its own operative.
			local owner = not is_url and Router.character_id(source.request_path) or nil
			local route = (is_url and "url " or "title ")
				.. "GET "
				.. (owner and ("character=" .. owner .. " ") or "")
				.. key
			routes[route] =
				{ status = source.envelope.status, response_time = source.envelope.response_time, body = body }
			route_names[route] = name
		end
	end
	-- Track ids the dataset holds (Router.load track_<id>, track_state_<id>). Their requests name
	-- no operative and are the same for every one, created operatives included.
	local tracks = {}
	for name in pairs(data) do
		local id = name:match("^track_(" .. UUID .. ")$") or name:match("^track_state_(" .. UUID .. ")$")
		if id then
			tracks[id] = true
		end
	end
	-- Weapon mastery (issue #9): tracks of the mastery list, their captured states and saved progress over
	-- them. Every listed track's own GETs may be served (mastery_route), so their ids are known ids.
	local mastery_tracks, track_by_pattern, track_by_category = indexes.tracks(data)
	local track_states = indexes.track_states(data)
	for id in pairs(mastery_tracks) do
		tracks[id] = true
	end
	-- Served progress: saved xp and claimed tier never lower the captured ones, so a save stays valid after
	-- a game-data re-sync brings a newer capture with more online progress (tools/resync.py GAME_DATA).
	local function progress(id)
		local xp, rewarded = track_progress(track_states[id])
		local saved = store.state.mastery and store.state.mastery[id]
		if saved then
			return math.max(xp, saved.xp), math.max(rewarded, saved.rewarded)
		end
		return xp, rewarded
	end
	-- Penances (issue #11): the captured penances, the penance track and the save field `penances`.
	local penance_index = indexes.penances(data)
	local penance_tiers, _, penance_rewarded = penance_track(data)
	local function penance_state()
		return store.state.penances or {}
	end
	-- The served penance track xp and last claimed tier.
	local function penance_progress()
		local saved, rewarded = penance_state(), penance_rewarded or -1
		for key in pairs(saved.track or {}) do
			rewarded = math.max(rewarded, tonumber(key))
		end
		return penance_xp(data, penance_index, saved), rewarded
	end
	-- The penance track state as served, claims holding each tier's reward names as the captured ones do.
	local function served_penance_track(entry)
		local saved = store.state.penances
		if not saved or not penance_tiers or type(entry) ~= "table" then
			return entry
		end
		if type(entry.state) ~= "table" then
			entry.state = {}
		end
		if type(entry.claims) ~= "table" then
			entry.claims = {}
		end
		entry.state.xpTracked, entry.state.rewarded = penance_progress()
		for key in pairs(saved.track or {}) do
			entry.claims[key] = (tier_rewards(penance_tiers[tonumber(key) + 1]))
		end
		return entry
	end
	-- A track state entry as served: the served xp and claimed tier over the captured entry, or a new entry
	-- with the captured entries' fields. Claims are the captured ones plus the tiers FullSolo claimed beyond
	-- them, each holding all its rewards as claimed, the claims the client reads per tier
	-- (mastery_service.lua:180-192), so it never claims their rewards separately.
	local function served_track_state(id, entry)
		if id == PENANCE_TRACK then
			return served_penance_track(entry)
		end
		if not (store.state.mastery and store.state.mastery[id] and mastery_tracks[id]) then
			return entry
		end
		entry = entry or { id = id, characters = {}, claims = {}, state = { rewardedNodes = {} } }
		if type(entry.state) ~= "table" then
			entry.state = {}
		end
		if type(entry.claims) ~= "table" then
			entry.claims = {}
		end
		local xp, rewarded = progress(id)
		entry.state.xpTracked, entry.state.rewarded = xp, rewarded
		local _, captured_rewarded = track_progress(track_states[id])
		for tier = captured_rewarded + 1, rewarded do
			local rewards, names = mastery_tracks[id].tiers[tier + 1].rewards, {}
			for name in pairs(type(rewards) == "table" and rewards or {}) do
				names[#names + 1] = name
			end
			table.sort(names)
			entry.claims[tostring(tier)] = names
		end
		return entry
	end
	-- A sticker-book category as served: saved bought ranks set as seen (crafting.lua:62-90).
	local function sticker_book(category, book)
		local saved = store.state.blessings and store.state.blessings[category]
		if not saved or type(book) ~= "table" or type(book.stickerBook) ~= "table" then
			return book
		end
		for name, bits in pairs(saved) do
			local mask = book.stickerBook[name]
			for rank = 1, natural(mask) and book.numRanks or 0 do
				if flag(bits, rank - 1) and not flag(mask, rank - 1) then
					mask = mask + 2 ^ (rank - 1)
				end
			end
			book.stickerBook[name] = mask
		end
		return book
	end
	-- Gear as served (issue #8): crafted overrides fields over the captured, bought or created item, nil
	-- once sacrificed or while the catalogue lacks its item (catalogued, issue #4).
	local function removed(uuid)
		return store.state.gear_removed ~= nil and store.state.gear_removed[uuid] == true
	end
	local function apply_crafted(uuid, item)
		local crafted = store.state.gear_crafted and store.state.gear_crafted[uuid]
		if crafted and type(item.masterDataInstance) == "table" then
			if type(item.masterDataInstance.overrides) ~= "table" then
				item.masterDataInstance.overrides = {}
			end
			for field, value in pairs(crafted) do
				item.masterDataInstance.overrides[field] = copy(value)
			end
		end
		return item
	end
	-- Weapon cosmetics applied offline (issue #14) over the crafted item.
	local function apply_cosmetics(uuid, item)
		local state = store.state
		return dress_weapon(
			item,
			state.weapon_skins and state.weapon_skins[uuid],
			state.weapon_trinkets and state.weapon_trinkets[uuid]
		)
	end
	-- Gear left out of every answer: sacrificed, its item missing from the catalogue, or owned by a deleted
	-- operative (gear_service.lua:109-119 drops such gear from the client's cache).
	local function hidden(uuid, item)
		return removed(uuid)
			or type(item.characterId) == "string" and deleted(item.characterId)
			or not catalogued(data.master_items_download, item)
	end
	local function served_gear(uuid)
		local item = gear_item(uuid)
		if not item or hidden(uuid, item) then
			return nil
		end
		return apply_cosmetics(uuid, apply_crafted(uuid, copy(item)))
	end
	-- Issue #4: each master id the catalogue lacks that captured or saved gear uses, logged once at startup
	-- with its gear count (master ids are game data, not account data).
	do
		local counts, masters = {}, {}
		local function note(uuid, item)
			local instance = type(item) == "table" and item.masterDataInstance
			local master = type(instance) == "table" and instance.id
			if type(master) == "string" and not removed(uuid) and not catalogued(data.master_items_download, item) then
				if not counts[master] then
					masters[#masters + 1] = master
				end
				counts[master] = (counts[master] or 0) + 1
			end
		end
		for uuid, item in pairs(gear) do
			note(uuid, item)
		end
		for uuid, item in pairs(store.state.gear_added or {}) do
			note(uuid, item)
		end
		for _, entry in pairs(created_entries()) do
			for uuid, item in pairs(entry.gear) do
				note(uuid, item)
			end
		end
		for uuid, item in pairs(penance_gear(data.master_items_download, store.state.penances)) do
			note(uuid, item)
		end
		table.sort(masters)
		for _, master in ipairs(masters) do
			log(
				"GEAR unavailable master="
					.. master
					.. " items="
					.. counts[master]
					.. " (catalogue lacks it; kept in the save, not served)"
			)
		end
	end
	local first_denial = true
	local function denied(method, path, reason)
		local state, caller = caller_state()
		local safe = Router.display_path(path)
		log(
			"REQUEST "
				.. method
				.. " "
				.. safe
				.. " denied "
				.. (reason and "(" .. reason .. ") " or "")
				.. "state="
				.. state
		)
		if first_denial then
			first_denial = false
			log("FIRST denied caller=" .. caller .. " state=" .. state)
		end
		return Promise.rejected({ code = 400, description = "FullSoloOffline denied " .. method .. " " .. safe })
	end
	-- The game's promise settles only after store:commit; save.lua logs SAVE wrote/write failed. `details`
	-- are lines logged after the commit; `notice` tells the player in game that a change of theirs was saved.
	-- A failed write always gets a notice.
	local function save(label, mutate, value, details, notice)
		local state = select(1, caller_state())
		if not store:commit(mutate) then
			log(label .. " rejected (save write failed) state=" .. state)
			notify("FullSolo could not write the local save; the change was not kept")
			return Promise.rejected({ code = 400, description = "FullSoloOffline save write failed" })
		end
		log(label .. " saved state=" .. state)
		for _, line in ipairs(details or {}) do
			log(line)
		end
		if notice then
			notify(notice)
		end
		return Promise.resolved(value)
	end

	-- Read side (local-save-design §2): saved deltas over a copy of the captured body.
	local function overlay(name, body)
		local state = store.state
		if name == "account_core" then
			-- account.lua:44-46,131-145: get_selected_character reads this entry on every call.
			local id = selection()
			body.data[1].value.selected_character = id
			-- account_service.lua:128-151,203-207 reads the saved flags (issue #27).
			for field, value in pairs(state.account_core or {}) do
				body.data[1].value[field] = value
			end
			log("SERVE core selected_index=" .. (id and index_of(id) or "none"))
		elseif name == "account_legal" then
			-- account.lua:131-145: the legal check reads each acceptance from this entry (state_title.lua:178-195).
			for field, value in pairs(state.legal or {}) do
				body.data[1].value[field] = value
			end
		elseif name == "characters" then
			-- profiles_service.lua:27-75 builds each profile from inventory and vocation. Created
			-- operatives follow the captured ones, without vocation until a talent write.
			body.characters = without_deleted(body.characters)
			for _, id in ipairs(created_ids()) do
				body.characters[#body.characters + 1] = copy(created(id))
			end
			for _, character in ipairs(body.characters) do
				local saved = state.characters and state.characters[character.id]
				if saved then
					for slot, gear_id in pairs(saved.inventory or {}) do
						character.inventory[slot] = gear_id or nil
					end
					if saved.body_build then
						character.body_build = saved.body_build
					end
					if saved.character_height then
						character.character_height = saved.character_height
					end
					if saved.vocation then
						character.vocation = character.vocation or {}
						for field, packed in pairs(saved.vocation) do
							character.vocation[field] = packed
						end
					end
				end
			end
		elseif name == "progression" then
			-- progression.lua:43-58. With a curve a saved total re-derives the level; without one
			-- currentXpInLevel moves with currentXp and the captured level stays.
			body.progressionInfo = without_deleted(body.progressionInfo)
			local listed = {}
			for _, entry in ipairs(body.progressionInfo) do
				local saved = state.progression and state.progression[entry.id]
				listed[entry.id] = true
				if saved and saved.currentXp and not (curve and level_entry(entry, saved.currentXp)) then
					local gained = saved.currentXp - (tonumber(entry.currentXp) or 0)
					entry.currentXp = saved.currentXp
					if type(entry.currentXpInLevel) == "number" then
						entry.currentXpInLevel = entry.currentXpInLevel + gained
					end
				end
			end
			-- An operative captured or created without an entry gets one with the captured entries' keys
			-- once it has saved XP; the other fields hold what a fresh level-1 operative has.
			local ids = {}
			for _, character in ipairs(captured_listed()) do
				ids[#ids + 1] = character.id
			end
			for _, id in ipairs(created_ids()) do
				ids[#ids + 1] = id
			end
			for _, id in ipairs(curve and state.progression and ids or {}) do
				local saved = state.progression[id]
				if saved and saved.currentXp and not listed[id] then
					local entry = {
						id = id,
						type = "character",
						specializationTalentPoints = 0,
						expertisePoints = 0,
						unclaimedRewards = {},
					}
					level_entry(entry, saved.currentXp)
					body.progressionInfo[#body.progressionInfo + 1] = entry
				end
			end
		elseif name == "account_wallets" or name:match("^character_wallets%.") then
			local owner = name == "account_wallets" and account or name:match("^character_wallets%.(.+)$")
			local saved = state.wallets and state.wallets[owner]
			for _, wallet in ipairs(saved and body.wallets or {}) do
				local entry = type(wallet.balance) == "table" and saved[wallet.balance.type]
				if entry then
					wallet.balance.amount = entry.amount
					if entry.lastTransactionId ~= nil then
						wallet.lastTransactionId = entry.lastTransactionId
					end
				end
			end
		elseif name:match("^character_narrative%.") or name:match("^character_narrative_events%.") then
			-- characters.lua:186-196: entries keyed by typePath[2]; values merge per name. The
			-- narrative|events GET (characters.lua:382-385) carries the events section only.
			local saved = state.narrative and state.narrative[name:match("%.(" .. UUID .. ")$")]
			local kinds = name:match("^character_narrative_events%.") and { "events" } or { "events", "stories" }
			for _, kind in ipairs(saved and kinds or {}) do
				if saved[kind] then
					local target
					for _, entry in ipairs(body.data) do
						if
							type(entry) == "table"
							and type(entry.typePath) == "table"
							and entry.typePath[1] == "narrative"
							and entry.typePath[2] == kind
							and type(entry.value) == "table"
						then
							target = entry.value
						end
					end
					if not target then
						target = {}
						body.data[#body.data + 1] = { typePath = { "narrative", kind }, value = target }
					end
					for key, value in pairs(saved[kind]) do
						target[key] = value
					end
				end
			end
		elseif name:match("^character_access%.") then
			-- Story missions completed offline (issue #28).
			local saved = state.campaigns and state.campaigns[name:match("%.(" .. UUID .. ")$")]
			if saved and type(body.access) == "table" then
				progress_access(body.access, saved)
			end
		elseif name:match("^storefront_") then
			-- vendor_view_base.lua:749,774: a bought offer shows as state "owned".
			for _, offer in ipairs(type(body.personal) == "table" and body.personal or {}) do
				if owns(state, offer) then
					offer.state = "owned"
				end
			end
		elseif name:match("^gear_page_%x+$") then
			if name == last_gear_page and (state.gear_added or state.created or state.penances or state.cosmetics) then
				-- Created gear, penance rewards and bought cosmetics join purchased gear, as the record's pages served it
				-- after creation.
				local items, uuids = {}, {}
				for uuid, item in pairs(state.gear_added or {}) do
					items[uuid] = item
				end
				for _, entry in pairs(created_entries()) do
					for uuid, item in pairs(entry.gear) do
						items[uuid] = item
					end
				end
				for uuid, item in pairs(penance_gear(data.master_items_download, state.penances)) do
					items[uuid] = item
				end
				for uuid, master_id in pairs(state.cosmetics or {}) do
					items[uuid] = cosmetic_item(data.master_items_download, master_id)
				end
				for uuid in pairs(items) do
					uuids[#uuids + 1] = uuid
				end
				table.sort(uuids)
				for _, uuid in ipairs(uuids) do
					local item = copy(items[uuid])
					item.uuid = uuid
					body._embedded.items[#body._embedded.items + 1] = item
				end
			end
			-- Hidden gear leaves its page; crafted gear carries its crafted overrides (gear.lua:10-34).
			local kept = {}
			for _, item in ipairs(body._embedded.items) do
				if type(item) ~= "table" then
					kept[#kept + 1] = item
				elseif not hidden(item.uuid, item) then
					kept[#kept + 1] = apply_cosmetics(item.uuid, apply_crafted(item.uuid, item))
				end
			end
			body._embedded.items = kept
		elseif name == "account_traits" then
			for category, book in pairs(body) do
				sticker_book(category, book)
			end
		elseif name == "track_states" then
			-- tracks.lua:18-52 reads body.tracks; saved tracks without a captured state follow the captured ones.
			if type(body.tracks) ~= "table" then
				body.tracks = {}
			end
			local listed, ids = {}, {}
			for index, entry in ipairs(body.tracks) do
				if type(entry) == "table" and type(entry.id) == "string" then
					listed[entry.id] = true
					body.tracks[index] = served_track_state(entry.id, entry)
				end
			end
			for id in pairs(state.mastery or {}) do
				if not listed[id] and mastery_tracks[id] then
					ids[#ids + 1] = id
				end
			end
			table.sort(ids)
			for _, id in ipairs(ids) do
				body.tracks[#body.tracks + 1] = served_track_state(id, nil)
			end
		elseif name:match("^track_state_") and type(body) == "table" then
			-- A never-played track's capture is a 204 with an empty body; saved progress fills it.
			body.track =
				served_track_state(name:match("(" .. UUID .. ")$"), type(body.track) == "table" and body.track or nil)
		elseif name == "commendations" and state.penances and state.penances.completed then
			-- achievements_manager.lua:346-363 reads complete per entry; a penance completed offline is complete.
			for _, entry in ipairs(type(body.commendations) == "table" and body.commendations or {}) do
				if type(entry) == "table" and state.penances.completed[entry.id] then
					entry.complete = true
				end
			end
		elseif name == "stats" and state.penances and state.penances.stats then
			-- stats_manager.lua:254-270 reads body.stats {stat, value}; saved values replace captured ones.
			local saved, listed, names = state.penances.stats, {}, {}
			if type(body.stats) ~= "table" then
				body.stats = {}
			end
			for _, entry in ipairs(body.stats) do
				if type(entry) == "table" and saved[entry.stat] ~= nil then
					entry.value, listed[entry.stat] = saved[entry.stat], true
				end
			end
			for stat in pairs(saved) do
				if not listed[stat] then
					names[#names + 1] = stat
				end
			end
			table.sort(names)
			for _, stat in ipairs(names) do
				body.stats[#body.stats + 1] = { stat = stat, value = saved[stat] }
			end
		elseif name:match("^character_difficulty%.") and type(body) == "table" then
			-- mission_board.lua:251-264 reads body.difficulty; saved threat progress replaces the answer.
			local saved = state.difficulty and state.difficulty[name:match("(" .. UUID .. ")$")]
			if saved then
				body.difficulty = copy(saved)
			end
		end
	end
	-- The operative's level as served: its progression entry after saved XP, else level 1
	-- (profile_utils.lua:80-82 reads a missing entry as level 1).
	local function operative_level(id)
		local body = copy(data.progression)
		overlay("progression", body)
		for _, entry in ipairs(body.progressionInfo) do
			if
				type(entry) == "table"
				and entry.id == id
				and entry.type == "character"
				and natural(entry.currentLevel)
			then
				return math.max(entry.currentLevel, 1)
			end
		end
		return 1
	end
	-- An operative's generated stores (stores.lua): its credits or marks store (generated_currency says
	-- when), and a created operative's armoury, the first captured operative's of its archetype re-priced
	-- for its level. Nil and a reason without ids.
	local function generated_store(id, currency)
		if not stores then
			return nil, "stores unavailable"
		end
		local generate = currency == "marks" and stores.marks_store or stores.credits_store
		return generate(data.master_items_download, operative(id), operative_level(id))
	end
	local function created_armoury(id)
		if not stores then
			return nil, "stores unavailable"
		end
		local archetype = created(id).archetype
		for _, character in ipairs(data.characters.characters) do
			local source = character.archetype == archetype
				and data["storefront_credits_store_bespoke_weapons_" .. archetype .. "." .. character.id]
			if type(source) == "table" and type(source.public) == "table" then
				return stores.armoury(source, operative_level(id))
			end
		end
		return nil, "uncaptured store"
	end
	-- The generated store an operative's personal storefront name stands for: "credits" or "marks".
	local function personal_store(id, name)
		local archetype = operative(id).archetype
		if name == "credits_store_" .. archetype then
			return "credits"
		end
		if name == "marks_store_" .. archetype then
			return "marks"
		end
	end
	-- The currency of an operative's generated personal store, or nil when that store is not generated.
	-- A created operative's stores are always generated. A captured operative keeps its captured store
	-- until currentRotationEnd passes on the client's clock, then gets generated ones, since online the
	-- offers rotate and vendor_view_base.lua:633-643 refetches every frame once the end has passed. A
	-- captured operative whose store the capture lacks (never opened online) gets a generated one at once.
	local function generated_currency(id, name)
		local currency = personal_store(id, name)
		if created(id) or not currency then
			return currency
		end
		local captured_store = data["storefront_" .. name .. "." .. id]
		local ending = type(captured_store) == "table" and tonumber(captured_store.currentRotationEnd)
		local now = stores and stores.now()
		if captured_store == nil or ending and now and ending <= now then
			return currency
		end
	end
	-- store.lua:185-206 GET /store/storefront/<name>?accountId&characterId[&personal=true]: the credits
	-- store (store.lua:60-62) and Melk's marks store (store.lua:120-146) with personal=true, the armoury
	-- without (store.lua:32-34). Cosmetics stores are cosmetics_storefront's. Captured operatives reach
	-- this for generated personal stores only.
	local function generated_storefront(id, name, path)
		local currency = personal_store(id, name)
		if not currency and name ~= "credits_store_bespoke_weapons_" .. operative(id).archetype then
			return nil, "created operative"
		end
		local self_href = "/store/storefront/"
			.. name
			.. "?accountId="
			.. account
			.. "&characterId="
			.. id
			.. (currency and "&personal=true" or "")
		if Router.normalize(path, false) ~= Router.normalize(self_href, false) then
			return nil, "created operative"
		end
		local body, problem
		if currency then
			body, problem = generated_store(id, currency)
		else
			body, problem = created_armoury(id)
		end
		if not body then
			return nil, problem
		end
		body._links = { self = { href = self_href }, config = { href = "/store/storefront/" .. name .. "/config" } }
		-- vendor_view_base.lua:749,774: a bought offer shows as state "owned".
		for _, offer in ipairs(type(body.personal) == "table" and body.personal or {}) do
			if owns(store.state, offer) then
				offer.state = "owned"
			end
		end
		if currency then
			log("STORE " .. currency .. " generated level=" .. operative_level(id) .. " offers=" .. #body.personal)
		end
		return body
	end
	-- A credits cosmetics store for any operative, captured or created: the captured body of that store
	-- (indexes.cosmetics), whoever's characterId it was captured with. Each operative opening the vendor
	-- asks for every archetype's tab with its own characterId (store_service.lua:117-120,178-243), and a
	-- capture holds each store once. That the server serves the same public offers to every operative is
	-- FullSolo's assumption. The body is served as captured: capture 14 lists cosmetics its gear already
	-- holds as active too, and the client marks them owned from the gear list (cosmetics_vendor_view.lua:
	-- 697-743; vendor_view_base.lua:580-631).
	local function cosmetics_storefront(id, name, path)
		local self_href = "/store/storefront/" .. name .. "?accountId=" .. account .. "&characterId=" .. id
		if Router.normalize(path, false) ~= Router.normalize(self_href, false) then
			return nil, "malformed store request"
		end
		local source = cosmetics_stores[name]
		if not source then
			return nil, "uncaptured store"
		end
		local body = copy(source)
		body._links = { self = { href = self_href }, config = { href = "/store/storefront/" .. name .. "/config" } }
		return body
	end

	-- Write side (local-save-design §3). Each handler checks the request and returns the delta to
	-- commit, or nil to deny it.
	-- characters.lua:32-55 PUT <characters>/<char>/inventory/ [{instanceId,slotId}] or [{masterId,slotId}].
	-- How the server stores master-only slots is unknown, so masterId entries are denied. The item's
	-- slots name where it may go; the slot need not be filled yet (a created operative has no curio or
	-- clothing slots until one is equipped, inventory_background_view.lua:887-943 equips into empty ones).
	local function equip(id, body)
		if type(body) ~= "table" or #body == 0 then
			return nil
		end
		local changes, count = {}, 0
		for _ in pairs(body) do
			count = count + 1
		end
		if count ~= #body then
			return nil
		end
		for _, entry in ipairs(body) do
			if
				type(entry) ~= "table"
				or entry.masterId ~= nil
				or type(entry.instanceId) ~= "string"
				or type(entry.slotId) ~= "string"
			then
				return nil
			end
			local item = served_gear(entry.instanceId)
			if not item or type(item.slots) ~= "table" then
				return nil
			end
			-- cjson decodes a JSON null characterId to a userdata, so only a string names an owner.
			if type(item.characterId) == "string" and item.characterId ~= id then
				return nil
			end
			local fits = false
			for _, slot in ipairs(item.slots) do
				fits = fits or slot == entry.slotId
			end
			if not fits then
				return nil
			end
			changes[entry.slotId] = entry.instanceId
		end
		return function(draft)
			local saved = section(draft, "characters", id)
			saved.inventory = saved.inventory or {}
			for slot, gear_id in pairs(changes) do
				saved.inventory[slot] = gear_id
			end
		end
	end
	-- characters.lua:57-67 DELETE <characters>/<char>/inventory/<slot>, one request per slot the inventory
	-- empties (inventory_background_view.lua:887-943), such as a removed cosmetic. The save keeps the slot as
	-- false over the captured inventory. Only a filled slot can be emptied. Which slots the server lets a
	-- player empty is unknown; FullSolo empties any filled slot the client asks for.
	local function unequip(id, slot)
		local inventory = slot and inventories(data, store.state, (indexes.created(store.state)))[id]
		if not inventory or not inventory[slot] then
			return nil
		end
		return function(draft)
			local saved = section(draft, "characters", id)
			saved.inventory = saved.inventory or {}
			saved.inventory[slot] = false
		end
	end
	-- characters.lua:171-176,327-377 PUT <characters>/<char>/data/vocation {data={talents,expertise}},
	-- queued and merged. Packed strings stay opaque; the server's point validation is not reproduced.
	local function talents(id, body)
		local values = type(body) == "table" and body.data
		if type(values) ~= "table" or next(values) == nil then
			return nil
		end
		for field, packed in pairs(values) do
			if (field ~= "talents" and field ~= "expertise") or type(packed) ~= "string" then
				return nil
			end
		end
		return function(draft)
			local saved = section(draft, "characters", id)
			saved.vocation = saved.vocation or {}
			for field, packed in pairs(values) do
				saved.vocation[field] = packed
			end
		end
	end
	-- characters.lua:205-217 PUT <characters>/<char>/data/narrative|events {data={[name]="true"|"false"}}
	-- and narrative|stories {data={[name]=chapter_id}}. Events are saved as the captured booleans.
	local function narrative(id, kind, body)
		if data["character_narrative." .. id] == nil and not created(id) then
			return nil
		end
		local values = type(body) == "table" and body.data
		if type(values) ~= "table" or next(values) == nil then
			return nil
		end
		local changes = {}
		for key, value in pairs(values) do
			if type(key) ~= "string" then
				return nil
			end
			if kind == "events" then
				if value == "true" or value == true then
					changes[key] = true
				elseif value == "false" or value == false then
					changes[key] = false
				else
					return nil
				end
			elseif type(value) == "number" then
				changes[key] = value
			else
				return nil
			end
		end
		return function(draft)
			local saved = section(draft, "narrative", id)
			saved[kind] = saved[kind] or {}
			for key, value in pairs(changes) do
				saved[kind][key] = value
			end
		end
	end
	-- account.lua:108-117 PUT /data/<account>/account/data/legal {data={<one field>=count}}: an acceptance the
	-- title asks for (state_title.lua:235-237,294-296,342-344), kept over the captured legal entry. set_data
	-- and get_data (:131-145) build the same path, so the write goes to the captured GET's request path.
	local legal_path = manifest.files["account_legal.json"].request_path
	local function legal(body)
		local values = type(body) == "table" and only_fields(body, { data = true }) and body.data
		if not legal_acceptance(values) then
			return nil
		end
		local accepted = copy(values)
		return function(draft)
			draft.legal = draft.legal or {}
			for field, value in pairs(accepted) do
				draft.legal[field] = value
			end
		end
	end
	-- account.lua:18-46,108-117 PUT /data/<account>/account/data/core {data={<field>=value}} (issue #27): the
	-- flags core_flags names, sent as "true", and selected_character, which early.lua answers locally through
	-- select_character but a direct write may carry as well. Saved in `account_core` and `selected_character`;
	-- the account_core overlay serves them. Any other field, value or operative is denied.
	local core_path = manifest.files["account_core.json"].request_path
	local function account_core(body)
		local values = type(body) == "table" and only_fields(body, { data = true }) and body.data
		if type(values) ~= "table" or next(values) == nil then
			return nil
		end
		local flags, selected = {}, values.selected_character
		for field, value in pairs(values) do
			if field ~= "selected_character" then
				flags[field] = value == "true" or value
			end
		end
		if (next(flags) ~= nil and not core_flags(flags)) or (selected ~= nil and not operative(selected)) then
			return nil
		end
		return function(draft)
			if next(flags) ~= nil then
				draft.account_core = draft.account_core or {}
				for field in pairs(flags) do
					draft.account_core[field] = true
				end
			end
			if selected ~= nil then
				draft.selected_character = selected
			end
		end
	end
	local function write(method, path, body)
		if method == "PUT" and path == legal_path then
			return legal(body)
		end
		if method == "PUT" and path == core_path then
			return account_core(body)
		end
		if
			(method ~= "PUT" and method ~= "DELETE")
			or type(path) ~= "string"
			or path:sub(1, #character_prefix) ~= character_prefix
		then
			return nil
		end
		local id, rest = path:sub(#character_prefix + 1):match("^(" .. UUID .. ")(/.*)$")
		if not id or not operative(id) then
			return nil
		end
		if method == "DELETE" then
			return unequip(id, rest:match("^/inventory/([%w_]+)$"))
		end
		-- characters.lua:192-199 writes the appearance key that profile_utils reads on next load.
		if rest == "/bodybuild" then
			if
				not creation
				or not only_fields(body, { body_build = true })
				or not creation.body_build_permitted(operative(id).archetype, body.body_build)
			then
				return nil
			end
			local body_build = body.body_build
			return function(draft)
				section(draft, "characters", id).body_build = body_build
			end
		end
		-- characters.lua:182-186,273-302,363-367 PUT <characters>/<char>/data/personal {data={character_height}}:
		-- the Barber's height (character_appearance_view.lua:2973-2978), read back by profile_utils on load.
		if rest == "/data/personal" then
			local values = type(body) == "table" and only_fields(body, { data = true }) and body.data
			if
				type(values) ~= "table"
				or not only_fields(values, { character_height = true })
				or not valid_height(values.character_height)
			then
				return nil
			end
			local height = values.character_height
			return function(draft)
				section(draft, "characters", id).character_height = height
			end
		end
		if rest == "/inventory/" then
			return equip(id, body)
		end
		if rest == "/data/vocation" then
			return talents(id, body)
		end
		if rest == "/data/narrative|events" then
			return narrative(id, "events", body)
		end
		if rest == "/data/narrative|stories" then
			return narrative(id, "stories", body)
		end
	end
	-- An id or uuid already naming the account, an operative, gear or a sellable offer's gear.
	local function taken(id)
		if id == account or operative(id) or gear_item(id) or offer_gear[id] or cosmetic_offers[id] then
			return true
		end
		for _, entry in pairs(created_entries()) do
			if entry.gear[id] then
				return true
			end
		end
		return false
	end
	-- offer.lua:54-94, store_service.lua:288-307: POST /store/<account>/wallets/<owner>/purchases
	-- {storeName, catalogId, priceId | offerId, characterId, latestTransactionId, ownedSkus}. Credits
	-- and marks are combined_wallets entries (store_service.lua:366-381), account wallets first, so the
	-- owner is the account. Sold: indexes.offers offers of captured operatives and the generated credits
	-- store of created ones (the item is the offer's description), and armoury weapons (built here).
	-- Each returns the delta and the response, or nil and a reason without ids.
	local purchase_path = "/store/" .. account .. "/wallets/" .. account .. "/purchases"
	-- The account wallet's debit, or nil and a reason. offer.lua:73,82-83: the client sends its cached
	-- lastTransactionId and then debits that wallet.
	local function debit(body, price)
		local wallet = captured_wallet(data, account, price.type)
		if not wallet then
			return nil, "uncaptured wallet"
		end
		local state = store.state
		local saved = state.wallets and state.wallets[account] and state.wallets[account][price.type] or {}
		local balance = saved.amount or wallet.balance.amount
		local transaction = saved.lastTransactionId or wallet.lastTransactionId
		if not natural(transaction) or body.latestTransactionId ~= transaction then
			return nil, "stale transaction"
		end
		if balance < price.amount then
			return nil, "insufficient balance"
		end
		return function(draft)
			section(draft, "wallets", account)[price.type] = {
				amount = balance - price.amount,
				lastTransactionId = transaction + 1,
			}
		end
	end
	local function personal_purchase(id, body)
		local offer_id, name = body.offerId, body.storeName
		if body.priceId ~= nil or type(offer_id) ~= "string" then
			return nil, "not a personal offer"
		end
		if type(name) ~= "string" or not (name:match("^credits_store_%a+$") or name:match("^marks_store_%a+$")) then
			return nil, "store not sold locally"
		end
		local offer
		local currency = generated_currency(id, name)
		if created(id) or currency then
			if not currency then
				return nil, "store not sold locally"
			end
			local storefront, problem = generated_store(id, currency)
			if not storefront then
				return nil, problem
			end
			if storefront.catalog.id ~= body.catalogId then
				return nil, "catalog mismatch"
			end
			for _, entry in ipairs(storefront.personal) do
				if entry.offerId == offer_id then
					offer = entry
				end
			end
			if not offer then
				return nil, "unknown offer"
			end
		else
			local storefront = data["storefront_" .. name .. "." .. id]
			if type(storefront) ~= "table" or storefront.name ~= name then
				return nil, "uncaptured store"
			end
			if type(storefront.catalog) ~= "table" or storefront.catalog.id ~= body.catalogId then
				return nil, "catalog mismatch"
			end
			local entry = offers[offer_id]
			if not entry or entry.storefront ~= storefront then
				for _, other in ipairs(type(storefront.personal) == "table" and storefront.personal or {}) do
					if type(other) == "table" and other.offerId == offer_id then
						return nil, "offer not sold locally"
					end
				end
				return nil, "unknown offer"
			end
			offer = entry.offer
		end
		if not last_gear_page then
			return nil, "no last gear page"
		end
		local state = store.state
		local description, price = offer.description, offer.price.amount
		if owns(state, offer) then
			return nil, "already purchased"
		end
		local gear_id = description.gearId
		if gear[gear_id] or (state.gear_added and state.gear_added[gear_id]) or currency and taken(gear_id) then
			return nil, "gear exists"
		end
		local charge, problem = debit(body, price)
		if not charge then
			return nil, problem
		end
		local item = {
			characterId = id,
			slots = copy(data.master_items_download[description.id].slots),
			masterDataInstance = { id = description.id, overrides = copy(description.overrides) },
		}
		-- store_service.lua:253-276 turns each items[] entry into gear; vendor_view_base.lua:749,811-813
		-- reads offer.state and items[].uuid.
		local owned = copy(offer)
		owned.state = "owned"
		local bought = copy(item)
		bought.gearId, bought.uuid = gear_id, gear_id
		return function(draft)
			charge(draft)
			draft.purchased_offers = draft.purchased_offers or {}
			draft.purchased_offers[offer_id] = true
			draft.gear_added = draft.gear_added or {}
			draft.gear_added[gear_id] = copy(item)
		end, { status = 200, body = { amount = copy(price), offer = owned, items = { bought } } }
	end
	-- Brunt's armoury: a public offer bought by priceId (offer.lua:54-94) yields a weapon of
	-- lootChoices[1] (credits_goods_vendor_view.lua:201-205,346-357) built by stores.built_weapon with a
	-- fresh gear id. What the server returns is not captured; the offer stays active, so it sells again.
	local function armoury_purchase(id, body)
		local name, price_id = body.storeName, body.priceId
		if not stores then
			return nil, "store not sold locally"
		end
		if body.offerId ~= nil or type(price_id) ~= "string" then
			return nil, "not a public offer"
		end
		local storefront, problem
		if created(id) then
			storefront, problem = created_armoury(id)
		else
			storefront = data["storefront_" .. name .. "." .. id]
		end
		if type(storefront) ~= "table" or storefront.name ~= name or type(storefront.public) ~= "table" then
			return nil, problem or "uncaptured store"
		end
		if type(storefront.catalog) ~= "table" or storefront.catalog.id ~= body.catalogId then
			return nil, "catalog mismatch"
		end
		local offer
		for _, entry in ipairs(storefront.public) do
			if type(entry) == "table" and type(entry.price) == "table" and entry.price.id == price_id then
				offer = entry
			end
		end
		if not offer then
			return nil, "unknown offer"
		end
		local description, price = offer.description, offer.price.amount
		local master_id = type(description) == "table"
			and type(description.lootChoices) == "table"
			and description.lootChoices[1]
		local master = type(master_id) == "string" and data.master_items_download[master_id]
		if
			offer.state ~= "active"
			or type(offer.sku) ~= "table"
			or offer.sku.category ~= "item_instance"
			or type(master) ~= "table"
			or type(master.slots) ~= "table"
			or type(price) ~= "table"
			or type(price.type) ~= "string"
			or not natural(price.amount)
		then
			return nil, "offer not sold locally"
		end
		-- The view shows only unlock-list weapons and disables buying below the unlock level
		-- (credits_goods_vendor_view.lua:214-243,428).
		local unlock_level = stores.unlock_level(operative(id).archetype, master_id)
		if not unlock_level then
			return nil, "weapon not in unlock list"
		end
		local level = operative_level(id)
		if level < unlock_level then
			return nil, "level too low"
		end
		if not last_gear_page then
			return nil, "no last gear page"
		end
		local charge, refusal = debit(body, price)
		if not charge then
			return nil, refusal
		end
		local uuid = stores.new_id()
		if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") or taken(uuid) then
			return nil, "id unavailable"
		end
		local overrides, issue = stores.built_weapon(data.master_items_download, master_id, level, uuid)
		if not overrides then
			return nil, issue
		end
		local item = {
			characterId = id,
			slots = copy(master.slots),
			masterDataInstance = { id = master_id, overrides = overrides },
		}
		local bought = copy(item)
		bought.gearId, bought.uuid = uuid, uuid
		return function(draft)
			charge(draft)
			draft.gear_added = draft.gear_added or {}
			draft.gear_added[uuid] = copy(item)
		end, { status = 200, body = { amount = copy(price), offer = copy(offer), items = { bought } } }
	end
	-- Credits cosmetics (issue #14): a public offer bought by priceId (offer.lua:54-94) yields the gear
	-- its description names, gear id included, as account gear without characterId like captured
	-- cosmetics. The client counts a cosmetic owned when that gear id is in its gear list and asks only
	-- for the unowned parts of a bundle: ownedSkus lists the owned parts' sku ids and the price drops by
	-- their discountValue (vendor_view_base.lua:580-631; cosmetics_vendor_view.lua:697-743). FullSolo
	-- charges that discounted price and grants the unowned parts; the server's bundle rule is unknown.
	local function cosmetic_purchase(id, body)
		local price_id = body.priceId
		if body.offerId ~= nil or type(price_id) ~= "string" then
			return nil, "not a public offer"
		end
		local storefront = cosmetics_stores[body.storeName]
		if not storefront then
			return nil, "uncaptured store"
		end
		if storefront.catalog.id ~= body.catalogId then
			return nil, "catalog mismatch"
		end
		local offer
		for _, entry in ipairs(storefront.public) do
			if type(entry) == "table" and type(entry.price) == "table" and entry.price.id == price_id then
				offer = entry
			end
		end
		if not offer then
			return nil, "unknown offer"
		end
		local entries = cosmetic_entries(data.master_items_download, offer)
		if not entries then
			return nil, "offer not sold locally"
		end
		local amount, owned_skus, granted = offer.price.amount.amount, {}, {}
		for _, entry in ipairs(entries) do
			if cosmetic_offers[entry.gear_id] ~= entry.master_id or offer_gear[entry.gear_id] then
				return nil, "offer not sold locally"
			end
			if gear_item(entry.gear_id) then
				-- gear_service.lua:250-262: an owned cosmetic is account gear or this operative's.
				local held = served_gear(entry.gear_id)
				if not held or type(held.characterId) == "string" and held.characterId ~= id then
					return nil, "gear exists"
				end
				if not entry.sku_id then
					return nil, "already owned"
				end
				owned_skus[entry.sku_id] = true
				amount = amount - entry.discount
			else
				granted[#granted + 1] = entry
			end
		end
		if #granted == 0 then
			return nil, "already owned"
		end
		-- offer.lua:74 sends the client's owned_skus; they must name exactly the owned parts.
		local listed, count = type(body.ownedSkus) == "table" and body.ownedSkus or {}, 0
		for _ in pairs(listed) do
			count = count + 1
		end
		if count ~= #listed then
			return nil, "owned skus mismatch"
		end
		for _, sku_id in ipairs(listed) do
			if owned_skus[sku_id] ~= true then
				return nil, "owned skus mismatch"
			end
			owned_skus[sku_id] = false
		end
		for _, open in pairs(owned_skus) do
			if open then
				return nil, "owned skus mismatch"
			end
		end
		if amount < 0 then
			return nil, "offer not sold locally"
		end
		if not last_gear_page then
			return nil, "no last gear page"
		end
		local price = { type = "credits", amount = amount }
		local charge, problem = debit(body, price)
		if not charge then
			return nil, problem
		end
		local items = {}
		for index, entry in ipairs(granted) do
			local item = cosmetic_item(data.master_items_download, entry.master_id)
			item.gearId, item.uuid = entry.gear_id, entry.gear_id
			items[index] = item
		end
		-- vendor_view_base.lua:749 sets the offer's state from the response.
		local owned = copy(offer)
		owned.state = "owned"
		return function(draft)
			charge(draft)
			draft.cosmetics = draft.cosmetics or {}
			for _, entry in ipairs(granted) do
				draft.cosmetics[entry.gear_id] = entry.master_id
			end
		end, { status = 200, body = { amount = price, offer = owned, items = items } }
	end
	-- Weapon cosmetics (issue #14): PUT <account>/gear/<weapon>/overrides/<field> {itemRef = gear id}
	-- attaches gear as the weapon's override; the same PUT without a body removes it (gear.lua:125-140).
	-- The field is slot_weapon_skin for a skin (items.lua:1180-1186) and attachments.<trinket path>.item
	-- for a trinket (items.lua:1188-1209). GearService reads the weapon back from body.item with its uuid
	-- (gear_service.lua:376-391). The server's checks are unknown. FullSolo attaches gear the operative's
	-- gear list holds (account gear or the weapon owner's, gear_service.lua:250-262) in the slot: a skin
	-- whose catalogue item fits the weapon (skin_fits), a trinket at the path the client attaches one at
	-- for the weapon and its served skin (live_trinket_path). Every other override stays denied.
	-- Returns the delta, the response and the notice, or nil and a reason without ids.
	local gear_prefix = "/data/" .. account .. "/account/gear/"
	local function weapon_override(path, body)
		local uuid, field = path:sub(#gear_prefix + 1):match("^(" .. UUID .. ")/overrides/(.+)$")
		local trinket_path = field and field:match("^attachments%.(.+)%.item$")
		local slot_id = field == "slot_weapon_skin" and field or trinket_slot_of(trinket_path)
		if not slot_id then
			return nil, "override not sold locally"
		end
		local catalogue = data.master_items_download
		local weapon = served_gear(uuid)
		local master = weapon and catalogue[weapon.masterDataInstance.id]
		if type(master) ~= "table" or type(master.weapon_template) ~= "string" then
			return nil, "not a weapon"
		end
		---@cast weapon -nil -- master is a table only for a served weapon.
		if trinket_path and trinket_path ~= live_trinket_path(catalogue, weapon) then
			return nil, "not the trinket slot"
		end
		local attached = ""
		if body ~= nil then
			local ref = type(body) == "table" and only_fields(body, { itemRef = true }) and body.itemRef
			if type(ref) ~= "string" then
				return nil, "malformed body"
			end
			local item = served_gear(ref)
			if
				not item
				or not has_slot(item, slot_id)
				or type(item.characterId) == "string" and item.characterId ~= weapon.characterId
			then
				return nil, "unowned cosmetic"
			end
			if not trinket_path and not skin_fits(catalogue, weapon, item.masterDataInstance.id) then
				return nil, "skin does not fit"
			end
			attached = item.masterDataInstance.id
		end
		local served = copy(weapon)
		if trinket_path then
			dress_weapon(served, nil, { [trinket_path] = attached })
		else
			dress_weapon(served, attached)
		end
		served.uuid = uuid
		return function(draft)
			if trinket_path then
				draft.weapon_trinkets = draft.weapon_trinkets or {}
				draft.weapon_trinkets[uuid] = draft.weapon_trinkets[uuid] or {}
				draft.weapon_trinkets[uuid][trinket_path] = attached
			else
				draft.weapon_skins = draft.weapon_skins or {}
				draft.weapon_skins[uuid] = attached
			end
		end,
			{ status = 200, body = { item = served } },
			trinket_path and "FullSolo saved your weapon trinket" or "FullSolo saved your weapon skin"
	end
	local function purchase(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		if type(body) ~= "table" then
			return nil, "malformed body"
		end
		local id = body.characterId
		local character = type(id) == "string" and operative(id)
		if not character then
			return nil, "unknown operative"
		end
		if body.storeName == "credits_store_bespoke_weapons_" .. character.archetype then
			return armoury_purchase(id, body)
		end
		if cosmetics_store(body.storeName) then
			return cosmetic_purchase(id, body)
		end
		return personal_purchase(id, body)
	end

	-- The wallet a currency is paid into: the operative's when the capture holds it there, else the
	-- account's (store_service.lua:366 combines both). Nil without a captured wallet.
	local function wallet_owner(id, currency)
		return captured_wallet(data, id, currency) and id or captured_wallet(data, account, currency) and account or nil
	end
	-- Credits an amount; lastTransactionId moves on as the client's cached wallet does (store_service.lua:
	-- 450-472). Returns the amount granted, 0 without a captured wallet.
	local function grant(draft, id, currency, amount)
		local owner = wallet_owner(id, currency)
		if not owner or amount <= 0 then
			return 0
		end
		local wallet = captured_wallet(data, owner, currency)
		---@cast wallet -nil -- wallet_owner names an owner only with a captured wallet.
		local saved = section(draft, "wallets", owner)[currency] or {}
		local transaction = saved.lastTransactionId or wallet.lastTransactionId
		draft.wallets[owner][currency] = {
			amount = (saved.amount or wallet.balance.amount) + amount,
			lastTransactionId = type(transaction) == "number" and transaction + 1 or nil,
		}
		return amount
	end

	-- Melk's contracts (issue #9), saved per operative, captured or created. contracts.lua:6-34:
	-- GET <characters>/<char>/contracts/current?createIfMissing=<bool> answers body.contract, a 404 meaning
	-- none (contracts_service.lua:34-44); POST .../contracts/current/complete answers body.contract, whose
	-- reward the client adds to its cached wallet (store_service.lua:534-547); DELETE
	-- .../contracts/current/tasks/<task>?lastTransactionId=<n> answers body.refreshedContract, and the client
	-- debits the reroll cost and moves lastTransactionId on (store_service.lua:503-512). The client never
	-- reports progress; mission_complete tracks it.
	local function contract_path(path)
		if type(path) ~= "string" or path:sub(1, #character_prefix) ~= character_prefix then
			return nil
		end
		return path:sub(#character_prefix + 1):match("^(" .. UUID .. ")/contracts/current(.*)$")
	end
	-- The operative's current contract: the saved one until its refreshTime, and after it while fulfilled
	-- and unpaid, so the next hub visit still completes it (mechanism_hub.lua:87-102). Nil otherwise.
	local function current_contract(id)
		local contract = store.state.contracts and store.state.contracts[id]
		if not contract then
			return nil
		end
		local now = stores and stores.now()
		if not now then
			return nil
		end
		if tonumber(contract.refreshTime) < now and not (contract.fulfilled and not contract.rewarded) then
			return nil
		end
		return contract
	end
	-- get_current_contract always sends createIfMissing (contracts.lua:7-9). A missing contract is created
	-- (stores.contract) and saved only with createIfMissing=true; mechanism_hub.lua:76-89 asks so once
	-- Melk's store was visited.
	local function contract_get(path, id, rest)
		if not operative(id) or (rest ~= "?createIfMissing=true" and rest ~= "?createIfMissing=false") then
			return denied("GET", path)
		end
		if not stores then
			return denied("GET", path, "stores unavailable")
		end
		local state = select(1, caller_state())
		local contract = current_contract(id)
		if contract then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. state)
			return Promise.resolved({ status = 200, body = { contract = copy(contract) } })
		end
		if rest == "?createIfMissing=false" then
			log("REQUEST GET " .. Router.display_path(path) .. " not found (404) state=" .. state)
			return Promise.rejected({ code = 404, status = 404, description = "FullSoloOffline no contract" })
		end
		if not store.enabled then
			return denied("GET", path, "save disabled")
		end
		-- Rewards and reroll costs need the wallets they are paid into and from.
		if not wallet_owner(id, "marks") or not captured_wallet(data, account, "credits") then
			return denied("GET", path, "uncaptured wallet")
		end
		local created_contract, problem = stores.contract()
		if not created_contract then
			return denied("GET", path, problem)
		end
		return save("CONTRACT created tasks=" .. #created_contract.tasks, function(draft)
			draft.contracts = draft.contracts or {}
			draft.contracts[id] = copy(created_contract)
		end, { status = 200, body = { contract = created_contract } })
	end
	-- Complete and reroll: the delta, the response and the log label, or nil and a reason without ids.
	local function contract_write(method, id, rest)
		if not operative(id) then
			return nil, "unknown operative"
		end
		if not stores then
			return nil, "stores unavailable"
		end
		if not store.enabled then
			return nil, "save disabled"
		end
		local contract = current_contract(id)
		if not contract then
			return nil, "no contract"
		end
		if method == "POST" and rest == "/complete" then
			if not contract.fulfilled then
				return nil, "contract unfulfilled"
			end
			if contract.rewarded then
				return nil, "already rewarded"
			end
			local reward = contract.reward
			if not wallet_owner(id, reward.type) then
				return nil, "uncaptured wallet"
			end
			local completed = copy(contract)
			completed.rewarded = true
			return function(draft)
				grant(draft, id, reward.type, reward.amount)
				draft.contracts[id] = copy(completed)
			end,
				{ status = 200, body = { contract = completed } },
				"CONTRACT completed " .. reward.type .. "=+" .. reward.amount
		end
		local task_id, transaction = rest:match("^/tasks/(" .. UUID .. ")%?lastTransactionId=(%d+)$")
		if method ~= "DELETE" or not task_id then
			return nil, "unknown contract request"
		end
		local index
		for position, task in ipairs(contract.tasks) do
			if task.id == task_id then
				index = position
			end
		end
		if not index then
			return nil, "unknown task"
		end
		-- contracts_view.lua:230-232 offers rerolls of unfulfilled tasks only.
		if contract.tasks[index].fulfilled then
			return nil, "task fulfilled"
		end
		local cost = contract.rerollCost
		local charge, problem = debit({ latestTransactionId = tonumber(transaction) }, cost)
		if not charge then
			return nil, problem
		end
		local refreshed, issue = stores.rerolled(contract, index)
		if not refreshed then
			return nil, issue
		end
		return function(draft)
			charge(draft)
			draft.contracts[id] = copy(refreshed)
		end,
			{ status = 200, body = { refreshedContract = refreshed } },
			"CONTRACT reroll " .. cost.type .. "=-" .. cost.amount
	end

	-- Crafting at Hadron (issue #8). crafting.lua:10-32,128-213 POST /data/<account>/account/crafting {op, ...}
	-- (backend_utilities.lua:237-291 builds the account link). The client turns body.items[] and
	-- body.traits[] into item instances, so both must be lists; the item ops read items[i].gear, extraction
	-- details.amounts[trackId] (crafting_service.lua:150-343). Served: the ops the Hadron views send
	-- (crafting_mechanicus_settings.lua:495-500 recipes_ui_order and the barter view). rerollPerk, extractTrait
	-- and fuseTraits have no view sending them and stay denied. The server's rolls are unknown; item results
	-- follow stores.lua's rules. Each op returns the delta and the response, or nil and a reason without ids.
	local crafting_path = "/data/" .. account .. "/account/crafting"
	local catalogue = data.master_items_download
	local function contains(list, value)
		for _, entry in ipairs(list or {}) do
			if entry == value then
				return true
			end
		end
		return false
	end
	-- Gear the selected operative crafts: served, its own, a weapon or gadget the crafting views accept
	-- (crafting_mechanicus_settings.lua:13-15 refuses no_crafting). A served copy with its uuid, its master
	-- and whether it is a gadget, or nil and a reason.
	local function craftable(uuid)
		if type(uuid) ~= "string" then
			return nil, "malformed body"
		end
		local item = served_gear(uuid)
		if not item then
			return nil, "unknown gear"
		end
		if item.characterId ~= selection() then
			return nil, "foreign gear"
		end
		local master = type(item.masterDataInstance) == "table" and catalogue[item.masterDataInstance.id]
		local kind = type(master) == "table" and master.item_type
		if kind ~= "WEAPON_MELEE" and kind ~= "WEAPON_RANGED" and kind ~= "GADGET" then
			return nil, "not craftable"
		end
		---@cast master -false -- It has an item_type, so it is a catalogue table.
		if master.no_crafting then
			return nil, "not craftable"
		end
		if type(item.masterDataInstance.overrides) ~= "table" then
			item.masterDataInstance.overrides = {}
		end
		item.uuid = uuid
		return item, master, kind == "GADGET"
	end
	-- An op's start cost for a key, scaled as the client scales it before it debits its wallet cache by the
	-- same amounts (store_service.lua:549-564). Nil when not captured.
	local function item_costs(gadget, operation, key, overrides)
		local config = data.crafting_costs.costs[gadget and "gadget" or "weapon"]
		local section_costs = type(config) == "table"
			and type(config[operation]) == "table"
			and config[operation].startCost
		return type(section_costs) == "table" and scaled_costs(section_costs[key], overrides.baseItemLevel, config)
			or nil
	end
	-- The debit of a cost list, or nil and a reason. Each currency comes from the wallet the capture holds it
	-- in, the operative's else the account's (store_service.lua:366 combines both), as the mission reward
	-- credits it. Nothing is debited when any balance falls short.
	local function charge(costs)
		local id, changes = selection(), {}
		for _, cost in ipairs(costs) do
			local owner = captured_wallet(data, id, cost.type) and id
				or captured_wallet(data, account, cost.type) and account
			if not owner then
				return nil, "uncaptured wallet"
			end
			local key = owner .. "/" .. cost.type
			local wallet = captured_wallet(data, owner, cost.type)
			---@cast wallet -nil -- owner was chosen for its captured wallet.
			local saved = changes[key]
				or store.state.wallets and store.state.wallets[owner] and store.state.wallets[owner][cost.type]
				or {}
			local balance = saved.amount or wallet.balance.amount
			if balance < cost.amount then
				return nil, "insufficient balance"
			end
			local transaction = saved.lastTransactionId or wallet.lastTransactionId
			changes[key] = {
				owner = owner,
				currency = cost.type,
				amount = balance - cost.amount,
				lastTransactionId = natural(transaction) and transaction + 1 or nil,
			}
		end
		return function(draft)
			for _, change in pairs(changes) do
				section(draft, "wallets", change.owner)[change.currency] = {
					amount = change.amount,
					lastTransactionId = change.lastTransactionId,
				}
			end
		end
	end
	-- An item op's delta and response: the crafted overrides fields saved, the cost debited, the gear served
	-- back as items[1] (the crafting views show items[1] as the result).
	local function crafted(item, overrides, costs)
		local pay, problem = charge(costs)
		if not pay then
			return nil, problem
		end
		local change = {}
		for _, field in ipairs(CRAFTED) do
			change[field] = copy(overrides[field])
		end
		item.masterDataInstance.overrides = overrides
		return function(draft)
			pay(draft)
			draft.gear_crafted = draft.gear_crafted or {}
			draft.gear_crafted[item.uuid] = change
		end, { status = 200, body = { items = { item }, traits = {} } }
	end
	-- crafting.lua:35-47 upgrade<Weapon|Gadget>Rarity {gearId}: stores.upgraded; cost rarityUpgrade keyed by
	-- the current rarity (crafting_mechanicus_settings.lua:96-105).
	local function upgrade(body, gadget_op)
		local item, master, gadget = craftable(body.gearId)
		if not item then
			return nil, master
		end
		if gadget ~= gadget_op then
			return nil, "wrong item type"
		end
		local overrides = item.masterDataInstance.overrides
		local result, problem = stores.upgraded(
			catalogue,
			item.masterDataInstance.id,
			overrides,
			item.uuid .. "|rarity|" .. tostring(overrides.rarity)
		)
		if not result then
			return nil, problem
		end
		local costs = item_costs(gadget, "rarityUpgrade", tostring(overrides.rarity), overrides)
		if not costs then
			return nil, "uncaptured cost"
		end
		return crafted(item, result, costs)
	end
	-- crafting.lua:65-86 replaceTrait {traitType, traitIndex (0-based), traitId, traitTier}, the views' checks
	-- (crafting_mechanicus_settings.lua:319-376,431-470): blessings on weapons only; never an id another slot
	-- holds nor the held id at a rank not above it; perk ranks up to the mastery's perk unlock (4 without a
	-- mastery, view_element_perks_item.lua:264-318); blessing ranks the sticker book holds seen. FullSolo
	-- also requires the id in the item's pool (stores.perk_pool, stores.trait_pool). The new entry carries
	-- modified = 1 as captured crafted gear does (items.lua:1748-1812 reads it); itemLevel trades the old
	-- entry's rating for the new one. Cost perkReplace or traitReplace keyed by the new rank.
	local function replace(body)
		local item, master, gadget = craftable(body.gearId)
		if not item then
			return nil, master
		end
		local list, index, id, tier = body.traitType, body.traitIndex, body.traitId, body.traitTier
		if list ~= "perks" and list ~= "traits" then
			return nil, "unknown trait type"
		end
		if list == "traits" and gadget then
			return nil, "wrong item type"
		end
		local overrides, master_id = item.masterDataInstance.overrides, item.masterDataInstance.id
		local entries = type(overrides[list]) == "table" and overrides[list]
		if not entries or not natural(index) or type(entries[index + 1]) ~= "table" then
			return nil, "unknown slot"
		end
		if not natural(tier) or tier < 1 or tier > 4 then
			return nil, "invalid rank"
		end
		local pool = list == "perks" and stores.perk_pool(catalogue, master_id)
			or stores.trait_pool(catalogue, master_id)
		if type(id) ~= "string" or not contains(pool, id) then
			return nil, "not in pool"
		end
		for slot, entry in ipairs(entries) do
			if type(entry) == "table" and entry.id == id and (slot ~= index + 1 or (entry.rarity or 0) >= tier) then
				return nil, "wasteful"
			end
		end
		if list == "perks" then
			local track = type(master.parent_pattern) == "string" and track_by_pattern[master.parent_pattern]
			local cap = track and mastery_unlocks(track, select(2, progress(track.id))) or 4
			if tier > cap then
				return nil, "rank locked"
			end
		else
			local category = master.trait_category
			local book = data.account_traits[category]
			local mask = type(book) == "table" and type(book.stickerBook) == "table" and book.stickerBook[id]
			local saved = store.state.blessings and store.state.blessings[category]
			if not natural(mask) or blessing_status(mask, saved and saved[id], tier) ~= "seen" then
				return nil, "blessing not seen"
			end
		end
		local costs = item_costs(gadget, list == "perks" and "perkReplace" or "traitReplace", tostring(tier), overrides)
		if not costs then
			return nil, "uncaptured cost"
		end
		local result = copy(overrides)
		local held = result[list][index + 1]
		result[list][index + 1] = { id = id, rarity = tier, modified = 1 }
		if type(result.itemLevel) == "number" then
			local gained, lost = stores.rating(gadget, list, tier), stores.rating(gadget, list, held.rarity or 0)
			if not gained or not lost then
				return nil, "game settings unavailable"
			end
			result.itemLevel = result.itemLevel + gained - lost
		end
		return crafted(item, result, costs)
	end
	-- crafting.lua:197-204 addExpertise {newLevel}: the absolute level (crafting_mechanicus_settings.lua:
	-- 293-297), above the current one and up to the mastery's expertise cap (10 levels without a mastery,
	-- mastery.lua:332-362), raised by stores.expertised. Cost: the weapon addExpertise start cost of each
	-- added level's tens ("1" below 10), unscaled (crafting_mechanicus_settings.lua:233-277).
	local function expertise(body)
		local item, master, gadget = craftable(body.gearId)
		if not item then
			return nil, master
		end
		if gadget then
			return nil, "wrong item type"
		end
		local overrides, level = item.masterDataInstance.overrides, body.newLevel
		local current = stores.expertise_level(overrides)
		if not current then
			return nil, "no base stats"
		end
		if not natural(level) or level <= current then
			return nil, "invalid expertise level"
		end
		local track = type(master.parent_pattern) == "string" and track_by_pattern[master.parent_pattern]
		local cap = 10
		if track then
			cap = select(2, mastery_unlocks(track, select(2, progress(track.id))))
		end
		if level > cap then
			return nil, "expertise locked"
		end
		local config = data.crafting_costs.costs.weapon
		local start = type(config.addExpertise) == "table" and config.addExpertise.startCost
		local totals, costs = {}, {}
		for step = current + 1, level do
			local list = type(start) == "table" and start[tostring(math.max(math.floor(step / 10) * 10, 1))]
			if type(list) ~= "table" or #list == 0 then
				return nil, "uncaptured cost"
			end
			for _, cost in ipairs(list) do
				if type(cost) ~= "table" or type(cost.type) ~= "string" or not natural(cost.amount) then
					return nil, "uncaptured cost"
				end
				if not totals[cost.type] then
					costs[#costs + 1] = cost.type
				end
				totals[cost.type] = (totals[cost.type] or 0) + cost.amount
			end
		end
		for index, currency in ipairs(costs) do
			costs[index] = { type = currency, amount = totals[currency] }
		end
		local result, problem = stores.expertised(overrides, level, item.uuid .. "|expertise|" .. level)
		if not result then
			return nil, problem
		end
		return crafted(item, result, costs)
	end
	-- crafting.lua:206-212 extractMastery {gearIds, trackId}, at most 41 per request (crafting_service.lua:
	-- 284-343). The barter view offers the operative's unequipped weapons with a mastery pattern, rarity above
	-- minimumRarity and expertise from minimumExpertiseLevel (barter view :367-392) and previews
	-- baseReward + ((expertise - minimum) / 10 + 1) x masteryXpPerExpertiseLevel per item, x the pattern
	-- multiplier for the track's own pattern (:1087-1100, which reads that multiplier under another name and
	-- falls back to 6; FullSolo takes the captured patternMatchMultiplier). The gear is removed and the xp
	-- added to the track up to its last tier's xpLimit (no captured track holds more).
	local function extract(body)
		local track_id, ids = body.trackId, body.gearIds
		local track = type(track_id) == "string" and mastery_tracks[track_id]
		if not track then
			return nil, "unknown track"
		end
		local count = 0
		for _ in pairs(type(ids) == "table" and ids or {}) do
			count = count + 1
		end
		if count == 0 or count ~= #ids or count > 41 then
			return nil, "malformed body"
		end
		local settings = data.crafting_mastery_settings.extractMastery
		local base, per_level, minimum =
			settings.baseReward, settings.masteryXpPerExpertiseLevel, settings.minimumExpertiseLevel
		local min_rarity, multiplier = settings.minimumRarity, settings.patternMatchMultiplier
		if
			not (
				natural(base)
				and natural(per_level)
				and natural(minimum)
				and natural(min_rarity)
				and natural(multiplier)
			)
		then
			return nil, "uncaptured settings"
		end
		local inventory = inventories(data, store.state, (indexes.created(store.state)))[selection()] or {}
		local seen, total = {}, 0
		for _, uuid in ipairs(ids) do
			if seen[uuid] then
				return nil, "duplicate gear"
			end
			seen[uuid] = true
			local item, master, gadget = craftable(uuid)
			if not item then
				return nil, master
			end
			if gadget or type(master.parent_pattern) ~= "string" then
				return nil, "no mastery pattern"
			end
			for _, held in pairs(inventory) do
				if held == uuid then
					return nil, "equipped gear"
				end
			end
			local overrides = item.masterDataInstance.overrides
			local level = stores.expertise_level(overrides)
			if not natural(overrides.rarity) or overrides.rarity < min_rarity + 1 then
				return nil, "rarity too low"
			end
			if not level or level * 10 < minimum then
				return nil, "expertise too low"
			end
			local xp = base + ((level * 10 - minimum) / 10 + 1) * per_level
			total = total + (master.parent_pattern == track.data.pattern and xp * multiplier or xp)
		end
		local xp, rewarded = progress(track_id)
		local gained = math.min(xp + math.floor(total), math.max(xp, track.tiers[#track.tiers].xpLimit)) - xp
		return function(draft)
			draft.gear_removed = draft.gear_removed or {}
			for _, uuid in ipairs(ids) do
				draft.gear_removed[uuid] = true
				if draft.gear_crafted then
					draft.gear_crafted[uuid] = nil
				end
			end
			draft.mastery = draft.mastery or {}
			draft.mastery[track_id] = { xp = xp + gained, rewarded = rewarded }
		end, { status = 200, body = { items = {}, traits = {}, details = { amounts = { [track_id] = gained } } } }
	end
	local operations = {
		upgradeWeaponRarity = function(body)
			return upgrade(body, false)
		end,
		upgradeGadgetRarity = function(body)
			return upgrade(body, true)
		end,
		replaceTrait = replace,
		addExpertise = expertise,
		extractMastery = extract,
	}
	local unoffered = { rerollPerk = true, extractTrait = true, fuseTraits = true }
	-- Returns the delta, the response and the op name, or nil and a reason naming a known op only.
	local function craft(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		local op = type(body) == "table" and body.op
		if unoffered[op] then
			return nil, op .. " not offered by the UI"
		end
		if not operations[op] then
			return nil, "unknown op"
		end
		if not stores then
			return nil, op .. " stores unavailable"
		end
		local mutate, response = operations[op](body)
		if not mutate then
			return nil, op .. " " .. response
		end
		return mutate, response, op
	end

	-- commendations.lua:40-51 PATCH /commendations: an array of { accountId, stats = { { isPlatformStat = false,
	-- stat, value } }, completed = { { complete = true, stat = "none", id } } } that stats_manager.lua:809-840
	-- (changed stats at the end of a tracked session) and achievements_manager.lua:388-410,472-505 (penances
	-- the client completed) send. Neither reads the response, which is unobserved; FullSolo answers an empty
	-- body. Only this account's penances that the capture holds incomplete and the mission host computes
	-- are accepted, the ones the tracking hook (penances.lua) enables.
	local function commendation_update(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		if type(body) ~= "table" or #body == 0 then
			return nil, "malformed body"
		end
		local saved = penance_state()
		local completed, stats, details = {}, {}, {}
		for _, update in pairs(body) do
			if
				type(update) ~= "table"
				or update.accountId ~= account
				or type(update.stats) ~= "table"
				or type(update.completed) ~= "table"
			then
				return nil, "malformed update"
			end
			for _, change in pairs(update.completed) do
				if type(change) ~= "table" or change.complete ~= true or type(change.id) ~= "string" then
					return nil, "malformed completion"
				end
				local penance = penance_index[change.id]
				if not penance then
					return nil, "unknown penance"
				end
				if not penance.server then
					return nil, "penance computed by the backend"
				end
				if penance.complete then
					return nil, "penance completed online"
				end
				completed[change.id] = true
			end
			for _, change in pairs(update.stats) do
				if
					type(change) ~= "table"
					or change.isPlatformStat ~= false
					or type(change.stat) ~= "string"
					or not change.stat:match("^[%w_]+$")
					or not stat_value(change.value)
				then
					return nil, "malformed stat"
				end
				stats[change.stat] = change.value
			end
		end
		local captured_stats = {}
		for _, entry in
			ipairs(type(data.stats) == "table" and type(data.stats.stats) == "table" and data.stats.stats or {})
		do
			if type(entry) == "table" and type(entry.stat) == "string" then
				captured_stats[entry.stat] = entry.value
			end
		end
		local names, ids = {}, {}
		for name in pairs(stats) do
			names[#names + 1] = name
		end
		for id in pairs(completed) do
			ids[#ids + 1] = id
		end
		table.sort(names)
		table.sort(ids)
		for _, name in ipairs(names) do
			local old = saved.stats and saved.stats[name]
			if old == nil then
				old = captured_stats[name]
			end
			details[#details + 1] = "PENANCE stat " .. name .. " " .. tostring(old or 0) .. "->" .. stats[name]
		end
		for _, id in ipairs(ids) do
			if not (saved.completed and saved.completed[id]) then
				details[#details + 1] = "PENANCE completed " .. id
			end
		end
		return function(draft)
			draft.penances = draft.penances or {}
			if next(completed) then
				draft.penances.completed = draft.penances.completed or {}
				for id in pairs(completed) do
					draft.penances.completed[id] = true
				end
			end
			if next(stats) then
				draft.penances.stats = draft.penances.stats or {}
				for name, value in pairs(stats) do
					draft.penances.stats[name] = value
				end
			end
		end,
			{ status = 200, body = {} },
			"PENANCE progress completed=" .. #ids .. " stats=" .. #names,
			details
	end
	-- A gear uuid for a reward item: stores.new_id (Application.guid in the game) in version 4 form that
	-- names nothing yet.
	local function mint(reserved)
		local uuid = stores and stores.new_id()
		if type(uuid) ~= "string" or not uuid:match(V4) or taken(uuid) or reserved[uuid] then
			return nil
		end
		reserved[uuid] = true
		return uuid
	end
	-- Item rewards as claim responses carry them, { type = "item", id = master id, gearId }
	-- (penance_overview_view.lua:3417-3449,3559-3574; items.lua:1975-2005), and the gear map the save keeps.
	local function grant_items(masters, reserved)
		local rewards, minted_gear = {}, {}
		for _, master in ipairs(masters) do
			if type(data.master_items_download[master]) ~= "table" then
				return nil, "unknown reward item"
			end
			local uuid = mint(reserved)
			if not uuid then
				return nil, "id unavailable"
			end
			rewards[#rewards + 1] = { type = "item", id = master, gearId = uuid }
			minted_gear[uuid] = master
		end
		return rewards, minted_gear
	end
	-- player_rewards.lua:6-23 GET /data/<account>/account/rewards/commendation?limit=<n>, a HAL page
	-- (backend_utilities.lua:71-99) of reward bundles the client reads by id and sourceInfo.sourceIdentifier
	-- (penance_overview_view.lua:3296-3350,3404; achievements_manager.lua:655-677). FullSolo lists the
	-- penances completed offline whose item rewards are unclaimed and names each bundle by its penance id;
	-- the online bundle ids and any further bundle fields are unobserved. Later pages are FullSolo's own
	-- `offset` links.
	local rewards_prefix = "/data/" .. account .. "/account/rewards/"
	local function reward_bundles(path)
		local rest = path:sub(#rewards_prefix + 1)
		---@type string|number|nil, string|number|nil
		local limit, offset = rest:match("^commendation%?limit=(%d+)$"), 0
		if not limit then
			limit, offset = rest:match("^commendation%?limit=(%d+)&offset=(%d+)$")
		end
		limit, offset = tonumber(limit), tonumber(offset)
		if not limit or limit < 1 then
			return nil
		end
		local saved, ids = penance_state(), {}
		for id in pairs(saved.completed or {}) do
			local rewards = penance_index[id] and penance_index[id].rewards
			if rewards and #rewards > 0 and not (saved.claimed and saved.claimed[id]) then
				ids[#ids + 1] = id
			end
		end
		table.sort(ids)
		local items = {}
		for index = offset + 1, math.min(offset + limit, #ids) do
			items[#items + 1] =
				{ id = ids[index], sourceInfo = { source = "commendation", sourceIdentifier = ids[index] } }
		end
		local links = { self = { href = path }, first = { href = rewards_prefix .. "commendation?limit=" .. limit } }
		if offset + limit < #ids then
			links.next = { href = rewards_prefix .. "commendation?limit=" .. limit .. "&offset=" .. (offset + limit) }
		end
		return { status = 200, body = { _links = links, _embedded = { items = items }, page = { size = limit } } }
	end
	-- A penance id as logged: game data names only, never a request's arbitrary text.
	local function penance_name(id)
		return penance_index[id] and id or "<unknown>"
	end
	-- One bundle's claim: its rewards and minted gear, or nil and the refusal.
	local function claim_bundle(id, reserved)
		local saved = penance_state()
		local penance = penance_index[id]
		if not penance then
			return nil, "unknown penance"
		end
		if penance.complete then
			return nil, "completed online"
		end
		if not (saved.completed and saved.completed[id]) then
			return nil, "not complete"
		end
		if saved.claimed and saved.claimed[id] then
			return nil, "already claimed"
		end
		if not penance.rewards or #penance.rewards == 0 then
			return nil, "no item rewards"
		end
		return grant_items(penance.rewards, reserved)
	end
	-- player_rewards.lua:25-46 PUT /data/<account>/account/rewards/<bundle> answered { rewards }, or PUT
	-- .../rewards/ with { rewardIds } answered { claimBatch = { [bundle] = { claim = rewards } | { issue } } }
	-- (penance_overview_view.lua:3352-3389). A batch saves the claimable bundles and names the others' issue;
	-- with none claimable it is denied.
	local function claim_rewards(path, body)
		if not store.enabled then
			return nil, "save disabled"
		end
		local single, reserved, claimed, details = path:sub(#rewards_prefix + 1), {}, {}, {}
		local response
		if single ~= "" then
			local rewards, minted_gear = claim_bundle(single, reserved)
			if not rewards then
				return nil, minted_gear, penance_name(single)
			end
			claimed[single], response = minted_gear, { rewards = rewards }
			details[1] = "PENANCE claim saved " .. single .. " items=" .. #rewards
		else
			local ids = type(body) == "table" and body.rewardIds
			if type(ids) ~= "table" or #ids == 0 then
				return nil, "malformed body"
			end
			local batch = {}
			for _, id in ipairs(ids) do
				if type(id) ~= "string" or batch[id] then
					return nil, "malformed body"
				end
				local rewards, minted_gear = claim_bundle(id, reserved)
				if rewards then
					batch[id], claimed[id] = { claim = rewards }, minted_gear
					details[#details + 1] = "PENANCE claim saved " .. id .. " items=" .. #rewards
				else
					batch[id] = { issue = minted_gear }
					log("PENANCE claim refused " .. penance_name(id) .. " (" .. minted_gear .. ")")
				end
			end
			if not next(claimed) then
				return nil, "no claimable bundle"
			end
			response = { claimBatch = batch }
		end
		return function(draft)
			draft.penances = draft.penances or {}
			draft.penances.claimed = draft.penances.claimed or {}
			for id, minted_gear in pairs(claimed) do
				draft.penances.claimed[id] = minted_gear
			end
		end,
			{ status = 200, body = response },
			details
	end
	-- The penance track's tier claim (penance_overview_view.lua:1950-1987, backend tier = index - 1;
	-- tracks.lua:54-65): the tier after the last claimed one, which the served xp reaches. The response's
	-- item rewards become gear (penance_overview_view.lua:3559-3574; items.lua:2000-2005); online the
	-- server mints them, so the uuids are FullSolo's.
	local function claim_penance_tier(tier)
		if not penance_tiers then
			return nil, "penance track uncaptured"
		end
		local xp, rewarded = penance_progress()
		if tier ~= rewarded + 1 or tier >= reached_tiers(penance_tiers, xp) then
			log("PENANCE track tier " .. tier .. " refused (tier not claimable)")
			return nil, "tier not claimable"
		end
		local _, masters = tier_rewards(penance_tiers[tier + 1])
		local rewards, minted_gear = grant_items(masters, {})
		if not rewards then
			log("PENANCE track tier " .. tier .. " refused (" .. minted_gear .. ")")
			return nil, minted_gear
		end
		return function(draft)
			draft.penances = draft.penances or {}
			draft.penances.track = draft.penances.track or {}
			draft.penances.track[tostring(tier)] = minted_gear
		end, { status = 200, body = { rewards = rewards } }, {
			"PENANCE track tier " .. tier .. " saved items=" .. #rewards,
		}
	end

	-- tracks.lua:54-65 POST /data/<account>/tracks/<id>/tiers/<tier>: the client claims tiers in order up to
	-- the last its xp reaches (mastery_service.lua:527-604; mastery.lua:657-673) and does not read the
	-- response, which is unobserved; FullSolo answers an empty body. Rewards of claimed tiers need no grant:
	-- the mastery rewards are unlocks the client derives from claimed tiers. The penance track's tiers grant
	-- items (claim_penance_tier).
	local tracks_prefix = "/data/" .. account .. "/tracks/"
	local function claim(path)
		if not store.enabled then
			return nil, "save disabled"
		end
		local id, tier = path:sub(#tracks_prefix + 1):match("^(" .. UUID .. ")/tiers/(%d+)$")
		if id == PENANCE_TRACK then
			return claim_penance_tier(tonumber(tier))
		end
		local track = id and mastery_tracks[id]
		if not track then
			return nil, "not a mastery or penance tier"
		end
		tier = tonumber(tier)
		local xp, rewarded = progress(id)
		if tier ~= rewarded + 1 or tier >= mastery_level(track, xp) then
			return nil, "tier not claimable"
		end
		return function(draft)
			draft.mastery = draft.mastery or {}
			draft.mastery[id] = { xp = xp, rewarded = tier }
		end, { status = 200, body = {} }
	end
	-- backend/mastery.lua:10-24 PUT /data/<account>/account/traits/<category>/<name, / as %2F>/tiers/<rank>,
	-- one rank per request, response unread. The mastery view's rules (mastery_view.lua:866-905,1120-1131;
	-- mastery.lua:131-209,559-650): the next valid rank above the highest seen one; its tierCosts within the
	-- mastery points of claimed tiers (capped at what every rank of the category costs) less the points
	-- spent; a rank the spent points unlock by tierThresholds.
	local traits_prefix = "/data/" .. account .. "/account/traits/"
	local function buy_blessing(path)
		if not store.enabled then
			return nil, "save disabled"
		end
		local category, encoded, rank = path:sub(#traits_prefix + 1):match("^([%w_]+)/([^/?]+)/tiers/(%d+)$")
		local book = category and data.account_traits[category]
		if type(book) ~= "table" or type(book.stickerBook) ~= "table" or not natural(book.numRanks) then
			return nil, "unknown category"
		end
		local track = track_by_category[category]
		if not track then
			return nil, "no mastery track"
		end
		local name = encoded:gsub("%%2[Ff]", "/")
		if not natural(book.stickerBook[name]) or type(catalogue[name]) ~= "table" then
			return nil, "unknown blessing"
		end
		local tier_costs, thresholds = data.crafting_trait_costs.tierCosts, data.crafting_trait_costs.tierThresholds
		if type(tier_costs) ~= "table" or type(thresholds) ~= "table" then
			return nil, "uncaptured cost"
		end
		local function cost(value)
			return natural(tier_costs[tostring(value)]) and tier_costs[tostring(value)] or 0
		end
		local saved = store.state.blessings and store.state.blessings[category] or {}
		local spent, count, ranks, highest = 0, 0, {}, 0
		for trait, mask in pairs(book.stickerBook) do
			if natural(mask) and type(catalogue[trait]) == "table" then
				count = count + 1
				for value = 1, book.numRanks do
					local status = blessing_status(mask, saved[trait], value)
					if status == "seen" then
						spent = spent + cost(value)
					end
					if trait == name and status ~= "invalid" then
						ranks[#ranks + 1] = value
						if status == "seen" then
							highest = #ranks
						end
					end
				end
			end
		end
		rank = tonumber(rank)
		if #ranks == 0 or highest == #ranks or ranks[highest + 1] ~= rank then
			return nil, "rank not next"
		end
		local every = 0
		for value = 1, 4 do
			every = every + cost(value)
		end
		local _, _, points = mastery_unlocks(track, select(2, progress(track.id)))
		if cost(rank) > math.min(points, count * every) - spent then
			return nil, "not enough mastery points"
		end
		local unlocked = 1
		if spent > 0 then
			for _ in pairs(thresholds) do
				unlocked = unlocked + 1
			end
			unlocked = unlocked - 1
			for value = 1, unlocked do
				local threshold = thresholds[tostring(value)]
				if natural(threshold) and spent < threshold then
					unlocked = value - 1
					break
				end
			end
		end
		if rank > unlocked then
			return nil, "rank locked"
		end
		return function(draft)
			local entry = section(draft, "blessings", category)
			entry[name] = (entry[name] or 0) + 2 ^ (rank - 1)
		end, { status = 200, body = {} }
	end
	-- crafting.lua:56-60 GET /data/crafting/items/<url-encoded master>/meta, read as perks[rank].perks
	-- (view_element_perks_item.lua:264-318,419-445). FullSolo serves the item's stores.perk_pool at every
	-- rank; the server's pools per rank are unobserved.
	local function crafting_meta(path)
		local encoded = path:match("^/data/crafting/items/([^/?]+)/meta$")
		if not encoded then
			return nil, "unsupported crafting read"
		end
		if not stores then
			return nil, "stores unavailable"
		end
		local master_id = encoded:gsub("%%(%x%x)", function(hex)
			return string.char(tonumber(hex, 16))
		end)
		local pool = stores.perk_pool(catalogue, master_id)
		if not pool or #pool == 0 then
			return nil, "no perk pool"
		end
		local perks = {}
		for rank = 1, 4 do
			perks[rank] = { perks = copy(pool) }
		end
		return { status = 200, body = { perks = perks } }
	end
	-- Reads without a captured response of their own: GET /tracks/<id> serves the mastery list's track and
	-- GET /data/<account>/trackstate/<id>?errorOnEmpty=false its state (tracks.lua:18-52; mastery_service.lua:
	-- 397-417 reads both after a claim); GET /data/<account>/account/traits/<category> serves the sticker
	-- book's captured category (crafting.lua:62-73, sent without the sticker-book cache).
	local trackstate_prefix = "/data/" .. account .. "/trackstate/"
	-- hub_session.lua:35-39 GET /hub/config; the hub host reads body.circumstanceName as the hub's
	-- circumstance (mechanism_hub.lua:172-179). Online the hub server syncs the name instead
	-- (mechanism_hub.lua:43-47,399-409) and no capture holds this response; FullSolo answers with the name
	-- FullSoloProbe recorded from that sync. The server's own answer is unobserved. A name the running game
	-- has no template for (CircumstanceTemplates, network_lookup.lua:14,170) stays denied, so the hub keeps
	-- its `default` fallback (mechanism_hub.lua:180-186).
	local function hub_config()
		local name = data.hub_circumstance and data.hub_circumstance.circumstance_name
		if not name or not game_require then
			return nil
		end
		local ok, templates = pcall(game_require, "scripts/settings/circumstance/circumstance_templates")
		if not ok or type(templates) ~= "table" or type(templates[name]) ~= "table" then
			log("DATA hub circumstance " .. name .. " has no circumstance template")
			return nil
		end
		return { status = 200, body = { circumstanceName = name } }
	end
	local function derived_route(path)
		if path == "/hub/config" then
			return hub_config()
		end
		-- version_check.lua:12-34 sends the client's own version in the query. A capture's answer is served for
		-- the recorded query only; data from the game's cache (tools/cache_data.py, issue #27) has no recorded
		-- version, so its answer carries the bare path and serves every version: no server is left to refuse one.
		if
			path:match("^/game%-version/status%?")
			and manifest.files["version_status.json"].request_path == "/game-version/status"
		then
			return { status = 200, body = copy(data.version_status) }
		end
		-- grudge_marks.lua:6-16 returns the response body. PacingManager's poll
		-- (pacing_manager.lua:1338-1357) honors use_local and keeps the bundled rules
		-- and templates; no live service configuration is reproduced here. It only asks
		-- for a key of the bundled configs (grudge_marks_utils.lua:41-60 at 53cc427f).
		local prefix = "/data/grudge-marks/settings/"
		if path:sub(1, #prefix) == prefix then
			local key = path:sub(#prefix + 1)
			key = key:match("^([%w_]+)%?version=[%w._%%-]+$") or key
			local ok, configs = false, nil
			if game_require then
				ok, configs = pcall(game_require, "scripts/settings/boss/grudge_marks/grudge_marks_configs")
			end
			if ok and type(configs) == "table" and type(configs[key]) == "table" then
				return { status = 200, body = { use_local = true } }
			end
		end
		local id = path:match("^/tracks/(" .. UUID .. ")$")
		if id and mastery_tracks[id] then
			return { status = 200, body = copy(mastery_tracks[id]) }
		end
		id = path:sub(1, #trackstate_prefix) == trackstate_prefix
			and path:sub(#trackstate_prefix + 1):match("^(" .. UUID .. ")%?errorOnEmpty=false$")
		local entry = id and mastery_tracks[id] and served_track_state(id, copy(track_states[id]))
		if entry then
			return { status = 200, body = { track = entry } }
		end
		local category = path:sub(1, #traits_prefix) == traits_prefix
			and path:sub(#traits_prefix + 1):match("^([%w_]+)$")
		local book = category and data.account_traits[category]
		if type(book) == "table" and type(book.stickerBook) == "table" then
			return { status = 200, body = sticker_book(category, copy(book)) }
		end
	end

	-- characters.lua:87-108 POST /data/<account>/characters {newCharacter}; the client needs
	-- body.character.id back. The record answered { character, characterId }. Returns the delta
	-- and the response, or nil and a reason without ids.
	local characters_path = "/data/" .. account .. "/characters"
	local function create(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		if not creation then
			return nil, "creation unavailable"
		end
		if not journey() then
			return nil, "no access list"
		end
		if type(body) ~= "table" or type(body.newCharacter) ~= "table" or next(body, next(body)) ~= nil then
			return nil, "malformed body"
		end
		-- state_title.lua:664 and main_menu_view.lua:452-456: account characterSlots caps the operatives.
		local slots = type(data.account) == "table" and data.account.characterSlots
		if not natural(slots) or #captured_listed() + #created_ids() >= slots then
			return nil, "no free slot"
		end
		local owned = {}
		for _, item in pairs(gear) do
			owned[item.masterDataInstance.id] = true
		end
		local entry, problem = creation.build(body.newCharacter, {
			catalogue = data.master_items_download,
			template = template_inventory,
			taken = taken,
			owned = function(master_id)
				return owned[master_id] == true
			end,
		})
		if not entry then
			return nil, problem
		end
		local id = entry.character.id
		return function(draft)
			draft.created = draft.created or {}
			draft.created[id] = copy(entry)
			-- The new operative plays the player journey from its first mission (journey_from_start).
			section(draft, "campaigns", id)["player-journey"] = {}
		end, { status = 200, body = { character = copy(entry.character), characterId = id } }
	end
	-- The main menu's deletion: state_main_menu.lua:115-129 -> profiles_service.lua:154-165 ->
	-- characters.lua:163-169 DELETE <characters>/<id>, body ignored. The client then drops the cached gear
	-- naming the operative (gear_service.lua:109-119) and refetches the profiles (state_main_menu.lua:203-214).
	-- No record holds an online deletion, so the empty 200 answer is FullSolo's. A created operative leaves
	-- `created`; a captured one joins `deleted`. Either way the save drops every entry naming the operative or
	-- gear it owned, and a saved selection of it, which then falls back as selection() describes.
	-- Returns the delta and the response, or nil and a reason without ids.
	local deletion_fields =
		{ "characters", "progression", "wallets", "narrative", "contracts", "campaigns", "difficulty" }
	local gear_fields = { "gear_added", "gear_crafted", "gear_removed", "weapon_skins", "weapon_trinkets" }
	local function delete_operative(id)
		if not store.enabled then
			return nil, "save disabled"
		end
		if not operative(id) then
			return nil, "unknown operative"
		end
		local entry = created_entries()[id]
		local owned = {}
		for uuid, item in pairs(entry and entry.gear or gear) do
			if entry or item.characterId == id then
				owned[uuid] = true
			end
		end
		for uuid, item in pairs(store.state.gear_added or {}) do
			if item.characterId == id then
				owned[uuid] = true
			end
		end
		-- Created gear without a characterId (template cosmetics) may be equipped by another operative; the
		-- deletion would leave that slot naming missing gear, so it is refused.
		for other, inventory in pairs(inventories(data, store.state, (indexes.created(store.state)))) do
			if other ~= id and operative(other) then
				for _, uuid in pairs(inventory) do
					if owned[uuid] then
						return nil, "gear equipped by another operative"
					end
				end
			end
		end
		return function(draft)
			local function drop(field, key)
				local map = draft[field]
				if map ~= nil then
					map[key] = nil
					if next(map) == nil then
						draft[field] = nil
					end
				end
			end
			for _, field in ipairs(deletion_fields) do
				drop(field, id)
			end
			for uuid in pairs(owned) do
				for _, field in ipairs(gear_fields) do
					drop(field, uuid)
				end
			end
			if draft.selected_character == id then
				draft.selected_character = nil
			end
			if entry then
				drop("created", id)
			else
				draft.deleted = draft.deleted or {}
				draft.deleted[id] = true
			end
		end, { status = 200, body = {} }
	end
	-- mission_board.lua:279-316 POST <characters>/<char>/campaigns/player-journey/skip with
	-- { player_journey_option_popup = true }, offered only when the skip GET answers skippable; the record
	-- answered 202 with an empty body. The skip saves every journey mission of the campaigns list as completed,
	-- which gives the access created_access derives with the journey skipped; whether the server's skip changes
	-- more, such as the difficulty, is unobserved. Returns the delta and the response; nil and the response
	-- for an operative created by FullSolo 0.4 or earlier, which already has that access; or false and a reason.
	local function skip_journey(id, body)
		local eligible, listed
		if created(id) then
			if not journey_from_start(id) then
				return nil, { status = 202, body = {} }
			end
			eligible = journey() and created_journey["/campaigns/player-journey/skip"].body
			listed = created_access_body(id)
		elseif operative(id) then
			eligible, listed = data["character_journey_skip." .. id], access_body(id)
		end
		if
			type(eligible) ~= "table"
			or eligible.skippable ~= true
			or not listed
			or not story_index["player-journey"]
			or type(body) ~= "table"
			or body.player_journey_option_popup ~= true
		then
			return false, "journey skip not offered"
		end
		return function(draft)
			local saved = section(draft, "campaigns", id)
			saved["player-journey"] = saved["player-journey"] or {}
			for mission in pairs(story_index["player-journey"]) do
				saved["player-journey"][mission] = true
			end
		end, { status = 202, body = {} }
	end
	-- characters.lua:402-419 GET /data/characters/name/<url-encoded>/check?archetype=<name>, read as
	-- body.permitted (character_appearance_view.lua:1838-1851). The companion name check sends
	-- ?nameType=comp alone (profiles_service.lua:234-235); other nameType values are denied.
	local function check_name(path)
		local encoded, archetype = path:match("^/data/characters/name/([^/?]+)/check%?archetype=([%w_]+)$")
		local companion_encoded = not encoded and path:match("^/data/characters/name/([^/?]+)/check%?nameType=comp$")
		local name = creation and creation.decode_name(encoded or companion_encoded)
		if not name then
			return nil, "unsupported name check"
		end
		local permitted, problem
		if encoded then
			permitted, problem = creation.name_permitted(name, archetype)
		else
			permitted, problem = creation.companion_name_permitted(name)
		end
		if permitted == nil then
			return nil, problem
		end
		return { status = 200, body = { permitted = permitted } }
	end
	-- Per-operative GETs of a created operative: the journey GETs (created_journey) with saved story
	-- progress; narrative and narrative|events empty as the record served them after creation,
	-- plus saved deltas; character wallets empty as the record served them (wallet.lua:14-20).
	local function created_route(id, path)
		local rest = path:sub(#character_prefix + #id + 1)
		if path:sub(1, #character_prefix + #id) ~= character_prefix .. id then
			return nil
		end
		if journey() and created_journey[rest] then
			local response = copy(created_journey[rest])
			if rest == "/access" then
				response.body = copy(created_access_body(id))
				overlay("character_access." .. id, response.body)
			end
			if rest == "/difficulty" then
				overlay("character_difficulty." .. id, response.body)
			end
			return response
		end
		local body
		if rest == "/data/narrative" then
			body = { data = {} }
			overlay("character_narrative." .. id, body)
		elseif rest == "/data/narrative|events" then
			body = { data = {} }
			overlay("character_narrative_events." .. id, body)
		elseif rest == "/wallets" then
			body = { wallets = {} }
		end
		return body and { status = 200, body = body }
	end
	-- characters.lua:147-151 GET <characters>/<id>?includeInventoryDetails=true&includeProgressionDetails=true,
	-- which profile_synchronizer_host.lua:232-261 sends after every equip (items.lua:1289-1298) to rebuild
	-- the profile a mission spawns. profile_utils.lua:508-528 reads character, _embedded.items (gear with
	-- uuid) and _embedded.progression; FullSolo assembles them from the served list, gear and progression.
	-- The parameters follow pairs() order (backend_utilities.lua:217-231), so both orders match.
	local function account_character(path)
		if path:sub(1, #character_prefix) ~= character_prefix then
			return nil
		end
		local id, query = path:sub(#character_prefix + 1):match("^(" .. UUID .. ")%?(.+)$")
		if
			not id
			or not operative(id)
			or (
				query ~= "includeInventoryDetails=true&includeProgressionDetails=true"
				and query ~= "includeProgressionDetails=true&includeInventoryDetails=true"
			)
		then
			return nil
		end
		local characters = copy(data.characters)
		overlay("characters", characters)
		local character
		for _, entry in ipairs(characters.characters) do
			if entry.id == id then
				character = entry
			end
		end
		local items = {}
		for _, uuid in pairs(character.inventory) do
			local item = served_gear(uuid)
			if item then
				item.uuid = uuid
				items[#items + 1] = item
			end
		end
		local progression, entry = copy(data.progression), nil
		overlay("progression", progression)
		for _, candidate in ipairs(progression.progressionInfo) do
			if candidate.id == id and candidate.type == "character" then
				entry = candidate
			end
		end
		return { status = 200, body = { character = character, _embedded = { items = items, progression = entry } } }
	end

	-- Havoc (issue #12; havoc.lua): the terminal's requests for an account the capture shows unlocked
	-- (account core havoc_unlock_status, havoc_service.lua:133-198). The captured online Havoc state only
	-- seeds the first order (Havoc.seed); it is never served as captured.
	-- Paths: backend/havoc.lua:7-205,295-313 and backend/orders.lua:7-117 under /data/<account>/. The weekly
	-- reward (issue #34): an ended week with a rank is served unpaid until PUT synchronize claims it. Any other
	-- Havoc request (history, another week, personal mission reads) stays denied.
	local havoc_prefix = "/data/" .. account .. "/"
	local function havoc_ready()
		if not havoc then
			return nil, "havoc unavailable"
		end
		if not havoc.unlocked(data.account_core.data[1].value.havoc_unlock_status) then
			return nil, "havoc locked"
		end
		if not store.enabled then
			return nil, "save disabled"
		end
		return true
	end
	-- The saved state; with `first_order`, the first order is made and saved when there is none.
	local function havoc_state(first_order)
		local saved = store.state.havoc
		if saved or not first_order then
			return saved
		end
		local first, problem = havoc.start()
		if not first then
			return nil, problem
		end
		if not store:commit(function(draft)
			draft.havoc = copy(first)
		end) then
			return nil, "save write failed"
		end
		log(
			"HAVOC order created rank="
				.. first.order.rank
				.. " charges="
				.. first.order.charges
				.. " highest="
				.. first.highest
				.. " from="
				.. havoc.seed.source
		)
		return store.state.havoc
	end
	-- One table, so request() gains a single upvalue (LuaJIT allows 60 per function).
	local havoc_routes = {}
	-- The body of a Havoc GET, or nil and a reason; nil without a reason for a path that is not Havoc's.
	function havoc_routes.get(path)
		if type(path) ~= "string" or path:sub(1, #havoc_prefix) ~= havoc_prefix then
			return nil
		end
		local rest = path:sub(#havoc_prefix + 1)
		local week = rest:match("^havoc/status/([^/?]+)$")
		local order_id = rest:match("^orders/(" .. UUID .. ")$")
		if
			not (
				week
				or order_id
				or rest == "havoc/eligible"
				or rest == "havoc/latest"
				or rest == "havoc/summary"
				or rest == "orders/type/havoc"
				or rest == "account/missions"
			)
		then
			return nil
		end
		local ready, problem = havoc_ready()
		if not ready then
			return nil, problem
		end
		-- havoc_service.lua:332-351: eligible sets the presence status Play requires (:355-381).
		if rest == "havoc/eligible" then
			return { eligible = true }
		end
		local saved
		saved, problem = havoc_state(rest == "orders/type/havoc")
		if problem then
			return nil, problem
		end
		if rest == "havoc/latest" then
			return havoc.status(saved)
		end
		if rest == "havoc/summary" then
			return havoc.summary(saved)
		end
		if rest == "account/missions" then
			return { missions = havoc.ongoing(saved) }
		end
		if rest == "orders/type/havoc" then
			return { orders = { havoc.served_order(saved) } }
		end
		if week then
			local status = havoc.week_status(saved, week)
			if not status then
				return nil, "other week"
			end
			return status
		end
		-- orders.lua:7-19, read after a cancel (havoc_background_view.lua:141-146).
		if not saved or saved.order.id ~= order_id then
			return nil, "unknown order"
		end
		return { order = havoc.served_order(saved) }
	end
	-- The save mutation that stores a next Havoc state.
	function havoc_routes.saved(next_state)
		return function(draft)
			draft.havoc = copy(next_state)
		end
	end
	-- PUT havoc/synchronize: the ended week's payout under FullSolo's rule (havoc.claim, Havoc.WEEK_REWARD),
	-- credited once to the selected operative's wallets, or the account's where the capture holds the
	-- currency there (wallet_owner). The rewards list only what a captured wallet takes; the client re-reads
	-- the wallets when any is positive (havoc_service.lua:303-322). Nothing due answers an empty list.
	function havoc_routes.claim(saved)
		local next_state, due, ended = havoc.claim(saved)
		local body = { highestRank = saved and saved.highest or havoc.seed.highest, rewards = {} }
		if not next_state then
			return false, { status = 200, body = body }, "HAVOC week reward none due"
		end
		local id = selection() or account
		local line = "HAVOC week reward week=" .. ended.week .. " rank=" .. ended.rank
		for _, reward in ipairs(due) do
			if reward.amount > 0 and wallet_owner(id, reward.type) then
				body.rewards[#body.rewards + 1] = reward
				line = line .. " " .. reward.type .. "=+" .. reward.amount
			end
		end
		return function(draft)
			draft.havoc = copy(next_state)
			for _, reward in ipairs(body.rewards) do
				grant(draft, id, reward.type, reward.amount)
			end
		end,
			{ status = 200, body = body },
			line,
			"FullSolo saved your Havoc weekly reward"
	end
	-- A Havoc write: the save mutation (false for an answer that changes nothing), the response, the log
	-- label and an optional notice, or nil and a reason; nil without a reason for a path that is not Havoc's.
	-- The activation's participants are not read (offline the strike team is the player).
	function havoc_routes.write(method, path)
		if type(path) ~= "string" or path:sub(1, #havoc_prefix) ~= havoc_prefix then
			return nil
		end
		local rest = path:sub(#havoc_prefix + 1)
		local activate = method == "POST" and rest:match("^orders/(" .. UUID .. ")/activate$")
		local cancel = method == "DELETE" and rest:match("^account/missions/(" .. UUID .. ")$")
		local reject = method == "DELETE" and rest:match("^havoc/orders/(" .. UUID .. ")$")
		local sync = method == "PUT" and rest == "havoc/synchronize"
		if not (activate or cancel or reject or sync) then
			return nil
		end
		local ready, problem = havoc_ready()
		if not ready then
			return nil, problem
		end
		local saved = store.state.havoc
		if sync then
			return havoc_routes.claim(saved)
		end
		if not saved then
			return nil, "no order"
		end
		local next_state, result
		if activate then
			next_state, result = havoc.activate(saved, activate)
			if not next_state then
				return nil, result
			end
			return havoc_routes.saved(next_state),
				{ status = 200, body = { mission = result } },
				"HAVOC activated rank=" .. saved.order.rank .. " charges=" .. next_state.order.charges
		elseif cancel then
			next_state, result = havoc.cancel(saved, cancel)
			if not next_state then
				return nil, result
			end
			return havoc_routes.saved(next_state),
				{ status = 200, body = {} },
				"HAVOC mission cancelled rank=" .. saved.order.rank .. " charges=" .. saved.order.charges
		end
		next_state, result = havoc.reject(saved, reject)
		if not next_state then
			return nil, result
		end
		return havoc_routes.saved(next_state), { status = 200, body = {} }, result
	end

	-- Expeditions (issue #36): the expedition terminal's data. ExpeditionService.fetch_nodes
	-- (expedition_service.lua:874-982) reads GET /tracks/category/expedition (tracks.lua:106-112, body.tracks),
	-- then the active track's GET /tracks/<id>/graph/layout (tracks.lua:114-120, body.layout),
	-- GET /data/<account>/trackstate/<id>?errorOnEmpty=false (tracks.lua:18-44, body.track.state.rewardedNodes;
	-- the record answered 204 for an account without claims) and GET /data/<account>/account/statistics/<path>
	-- (account.lua:204-217, body.statistics as a list of { typePath, value }). A failed track list rejects
	-- fetch_nodes and the view closes (expedition_view.lua:66-141). The view then claims each node it shows
	-- unlockable by default, and the player the others (expedition_view.lua:113-121,783):
	-- POST /data/<account>/tracks/<id>/nodes/<node> (tracks.lua:122-132), whose answer
	-- expedition_service.lua:1227-1247 ignores. The global stat guards read the captured
	-- GET /globaldata/stats/<category>/all, served as captured. Saved in `expedition` (expedition_problem).
	-- Every other expedition request (claim_track_node_reward, another track's layout) stays denied.
	-- One table, so request() gains a single upvalue (LuaJIT allows 60 per function).
	local expedition_routes = {}
	local statistics_prefix = "/data/" .. account .. "/account/statistics/"
	-- The client's clock in ms (early.lua passes Managers.backend:get_server_time to both), or nil.
	function expedition_routes.now()
		local now = stores and stores.now() or missions and missions.now()
		return type(now) == "number" and now or nil
	end
	-- The served track: the first captured one with a track id and nodes (missions.lua lists its nodes'
	-- board entries by the same pick), or nil.
	function expedition_routes.track()
		local body = data.expedition_tracks
		for _, track in ipairs(type(body) == "table" and type(body.tracks) == "table" and body.tracks or {}) do
			if
				type(track) == "table"
				and type(track.id) == "string"
				and track.id:match("^" .. UUID .. "$")
				and type(track.nodes) == "table"
				and #track.nodes > 0
			then
				return track
			end
		end
	end
	function expedition_routes.node(track, node_id)
		for _, node in ipairs(track.nodes) do
			if type(node) == "table" and node.nodeId == node_id then
				return node
			end
		end
	end
	-- The served track's rotation path, expedition|campaign|<campaign>|rotation|<rotation>
	-- (expedition_service.lua:843-848), or nil when its data lacks either id.
	function expedition_routes.rotation(track)
		local ids = type(track.data) == "table" and track.data
		local path = ids
			and type(ids.campaignId) == "string"
			and type(ids.rotationId) == "string"
			and "expedition|campaign|" .. ids.campaignId .. "|rotation|" .. ids.rotationId
		return path and expedition_segments(path) and path or nil
	end
	-- A guard's name list joined into a statistics path, or nil.
	function expedition_routes.path(names)
		if type(names) ~= "table" or #names == 0 then
			return nil
		end
		for _, name in ipairs(names) do
			if type(name) ~= "string" then
				return nil
			end
		end
		local path = table.concat(names, "|")
		return expedition_segments(path) and path or nil
	end
	-- The served statistics by path: the entries the served rotation's capture answered, each replaced by the
	-- saved entry of its path, and the saved paths the capture lacks.
	function expedition_routes.statistics(track)
		local result = {}
		local rotation = expedition_routes.rotation(track)
		local recorded = rotation
			and data["expedition_statistics_" .. track.data.campaignId .. "_" .. track.data.rotationId]
		local list = type(recorded) == "table" and type(recorded.statistics) == "table" and recorded.statistics or {}
		for _, entry in ipairs(list) do
			local path = type(entry) == "table" and expedition_routes.path(entry.typePath)
			if path and type(entry.value) == "table" then
				result[path] = entry.value
			end
		end
		local saved = store.state.expedition and store.state.expedition.statistics
		for path, value in pairs(saved or {}) do
			result[path] = value
		end
		return result
	end
	-- The served track's claimed nodes: the captured ones, then the saved ones, in order without repeats.
	function expedition_routes.rewarded(track)
		local list, seen = {}, {}
		local recorded = data["track_state_" .. track.id]
		local state = type(recorded) == "table" and type(recorded.track) == "table" and recorded.track.state
		local saved = store.state.expedition and store.state.expedition.claimed
		for _, source in ipairs({
			type(state) == "table" and state.rewardedNodes or {},
			saved and saved[track.id] or {},
		}) do
			for _, node_id in ipairs(type(source) == "table" and source or {}) do
				if type(node_id) == "string" and not seen[node_id] then
					seen[node_id] = true
					list[#list + 1] = node_id
				end
			end
		end
		return list, seen
	end
	-- FullSolo's claim rule, the server's check being unrecorded: a node whose guards hold. Without
	-- guards.expression every guard must hold, as the client reads them (expedition_service.lua:207-249): a
	-- personal guard's single stat reaches its limit in the served statistics entry at the guard's name path
	-- (:440-520), a global time guard's date has passed and a global stat guard's stat reaches its limit in
	-- the captured GET /globaldata/stats/<category>/all (:525-622). A node with an expression is claimed as
	-- the client asks; its query language (ql_expression_parser.lua) is not reproduced.
	function expedition_routes.claimable(track, node)
		local guards = type(node.guards) == "table" and node.guards or {}
		if guards.expression ~= nil and guards.expression ~= "" then
			return true
		end
		local statistics = expedition_routes.statistics(track)
		for _, guard in ipairs(type(guards.personal) == "table" and guards.personal or {}) do
			local stats = type(guard) == "table"
				and guard.type == "stat"
				and type(guard.stats) == "table"
				and guard.stats
			local key, limit = next(stats or {})
			local path = stats and expedition_routes.path(guard.name)
			local value = path and type(statistics[path]) == "table" and statistics[path][key]
			if type(limit) ~= "number" or type(value) ~= "number" or value < limit then
				return false
			end
		end
		local now = expedition_routes.now()
		for _, guard in ipairs(type(guards.global) == "table" and guards.global or {}) do
			local held = false
			if type(guard) == "table" and guard.type == "time" then
				held = now ~= nil and tonumber(guard.date) ~= nil and tonumber(guard.date) <= now
			elseif type(guard) == "table" and guard.type == "stat" then
				local recorded = data["global_stats_" .. tostring(guard.category)]
				local value = type(recorded) == "table"
					and type(recorded.stats) == "table"
					and recorded.stats[guard.name]
				held = type(value) == "number" and tonumber(guard.limit) ~= nil and value >= tonumber(guard.limit)
			end
			if not held then
				return false
			end
		end
		return true
	end
	-- The served track list. The client takes the track whose validFrom..validTo (epoch ms strings) holds
	-- the server time (expedition_service.lua:809-841) and refetches at validTo (:850-855,880-882,912-917).
	-- FullSolo's rule, as no rotation after the capture is known: when the window does not hold now, both
	-- ends move by whole window lengths until it does, so the recorded rotation repeats with its track id,
	-- nodes, claims and statistics.
	function expedition_routes.tracks(track)
		local served = copy(track)
		local from, to, now = tonumber(served.validFrom), tonumber(served.validTo), expedition_routes.now()
		if from and to and now and to > from and (now < from or now >= to) then
			local shift = math.floor((now - from) / (to - from)) * (to - from)
			served.validFrom = string.format("%.0f", from + shift)
			served.validTo = string.format("%.0f", to + shift)
		end
		return { tracks = { served } }
	end
	-- The response to an expedition GET, or nil and a reason; nil without a reason for a path that is not one.
	function expedition_routes.get(path)
		local track = expedition_routes.track()
		if path == "/tracks/category/expedition" then
			if not track then
				return nil, "no expedition track"
			end
			return { status = 200, body = expedition_routes.tracks(track) }
		end
		local layout_id = path:match("^/tracks/(" .. UUID .. ")/graph/layout$")
		if layout_id and track and layout_id == track.id then
			local layout = data["track_layout_" .. track.id]
			if type(layout) ~= "table" or type(layout.layout) ~= "table" then
				return nil, "no captured layout"
			end
			return { status = 200, body = copy(layout) }
		end
		local state_id = path:sub(1, #trackstate_prefix) == trackstate_prefix
			and path:sub(#trackstate_prefix + 1):match("^(" .. UUID .. ")%?errorOnEmpty=false$")
		if state_id and track and state_id == track.id then
			local rewarded = expedition_routes.rewarded(track)
			if #rewarded == 0 then
				return { status = 204, body = {} }
			end
			local recorded = data["track_state_" .. track.id]
			local served = type(recorded) == "table" and type(recorded.track) == "table" and copy(recorded.track)
				or { id = track.id }
			served.state = type(served.state) == "table" and served.state or {}
			served.state.rewardedNodes = rewarded
			return { status = 200, body = { track = served } }
		end
		local requested = path:sub(1, #statistics_prefix) == statistics_prefix and path:sub(#statistics_prefix + 1)
		if requested and requested:sub(1, 10) == "expedition" then
			if not expedition_segments(requested) then
				return nil, "malformed statistics path"
			end
			if not track then
				return nil, "no expedition track"
			end
			-- Every entry at the path or below it: fetch_nodes reads the node entries from the rotation's
			-- answer (expedition_service.lua:957-975).
			local statistics, paths = expedition_routes.statistics(track), {}
			for stat_path in pairs(statistics) do
				if stat_path == requested or stat_path:sub(1, #requested + 1) == requested .. "|" then
					paths[#paths + 1] = stat_path
				end
			end
			table.sort(paths)
			local list = {}
			for _, stat_path in ipairs(paths) do
				list[#list + 1] = { typePath = expedition_segments(stat_path), value = copy(statistics[stat_path]) }
			end
			return { status = 200, body = { statistics = list } }
		end
	end
	-- A node claim: the save mutation, the response and the log label, or nil and a reason; nil without a
	-- reason for a path that is not one. The response repeats the node's rewards, as the recorded mastery tier
	-- claims answer with theirs; no node claim is recorded.
	function expedition_routes.write(method, path)
		if method ~= "POST" or path:sub(1, #tracks_prefix) ~= tracks_prefix then
			return nil
		end
		local track_id, node_id = path:sub(#tracks_prefix + 1):match("^(" .. UUID .. ")/nodes/([^/?]+)$")
		if not track_id then
			return nil
		end
		local track = expedition_routes.track()
		if not track or track.id ~= track_id then
			return nil, "unknown expedition track"
		end
		local node = expedition_routes.node(track, node_id)
		if not node or not node_id:match("^node_[%w_%-]+$") then
			return nil, "unknown node"
		end
		if not store.enabled then
			return nil, "save disabled"
		end
		local _, seen = expedition_routes.rewarded(track)
		if seen[node_id] then
			return nil, "node already claimed"
		end
		if not expedition_routes.claimable(track, node) then
			return nil, "node guards unmet"
		end
		return function(draft)
			draft.expedition = draft.expedition or {}
			draft.expedition.claimed = draft.expedition.claimed or {}
			local claimed = draft.expedition.claimed[track.id] or {}
			claimed[#claimed + 1] = node_id
			draft.expedition.claimed[track.id] = claimed
		end,
			{ status = 200, body = { rewards = copy(type(node.rewards) == "table" and node.rewards or {}) } },
			"EXPEDITION node claimed name=" .. tostring(node.name)
	end
	-- FullSolo's statistics rule for a won expedition on a node of the served track, the server's being
	-- unrecorded: the scopes and stat names of the session report's expeditionStats card
	-- (dummy_session_report.lua:255-361; progression_manager.lua:405-420,531-545). The all-time, campaign,
	-- rotation and node paths each count the run, add its loot to total_loot and keep the highest loot in
	-- best_loot (node guards read best_loot and total_loot, expedition_service.lua:22-49), and with the
	-- mission's danger name (danger_settings.lua) the same under count_<danger>, total_loot_<danger> and
	-- best_loot_<danger>. Unknown: what a loss counts and whether the server keeps best_loot above the node.
	function expedition_routes.played(node_id, loot, danger)
		if not store.enabled then
			return nil, "save disabled"
		end
		local track = expedition_routes.track()
		local rotation = track and expedition_routes.rotation(track)
		if not rotation then
			return nil, "no expedition track"
		end
		local node = type(node_id) == "string" and expedition_routes.node(track, node_id)
		if not node or not expedition_segments(rotation .. "|node|" .. node_id) then
			return nil, "unknown node"
		end
		if not natural(loot) then
			return nil, "malformed loot"
		end
		if danger ~= nil and not (type(danger) == "string" and danger:match("^%l+$")) then
			return nil, "malformed danger"
		end
		local served = expedition_routes.statistics(track)
		local changed = {}
		for _, path in ipairs({
			"expedition",
			"expedition|campaign|" .. track.data.campaignId,
			rotation,
			rotation .. "|node|" .. node_id,
		}) do
			local value = {}
			for key, number in pairs(type(served[path]) == "table" and served[path] or {}) do
				if type(key) == "string" and natural(number) then
					value[key] = number
				end
			end
			for _, suffix in ipairs(danger and { "", "_" .. danger } or { "" }) do
				value["count" .. suffix] = (value["count" .. suffix] or 0) + 1
				value["total_loot" .. suffix] = (value["total_loot" .. suffix] or 0) + loot
				value["best_loot" .. suffix] = math.max(value["best_loot" .. suffix] or 0, loot)
			end
			changed[path] = value
		end
		if
			not store:commit(function(draft)
				draft.expedition = draft.expedition or {}
				draft.expedition.statistics = draft.expedition.statistics or {}
				for path, value in pairs(changed) do
					draft.expedition.statistics[path] = value
				end
			end)
		then
			log("EXPEDITION statistics failed (save write failed)")
			return nil, "save write failed"
		end
		log(
			"EXPEDITION statistics saved node="
				.. tostring(node.name)
				.. " loot="
				.. loot
				.. " count="
				.. changed[rotation].count
		)
		return true
	end

	-- DLC licences (issue #15). A Realms joiner on a DLC archetype checks its licence before the host takes
	-- it: LocalDLCVerificationState skips an archetype without requires_dlc and otherwise calls
	-- DLCLicense.licensed_products_get (local_dlc_verification_state.lua:20-33), GET /store/<account>/licenses
	-- with the query platform and archetypes=<name> in pairs order (dlc_license.lua:14-26;
	-- backend_utilities.lua:207-231; the records show archetypes=<name>&platform=steam). A rejection
	-- disconnects with failed_dlc_license_check_backend (dlc_license.lua:30-37; local_dlc_verification_state.lua:
	-- 49-56). Each product whose status is not in CLIENT_GET_DLC_STATUS_WHITELIST ("licensed", dlc_license.lua:
	-- 7-9) is posted with its fulfillingIds and challenge (local_dlc_verification_state.lua:72-90), and that
	-- POST stays denied. FullSolo answers licensed only for its own account and an archetype whose requires_dlc
	-- the account owns by creation.owns_dlc, the class selection's check (early.lua owns_dlc;
	-- dlc_utils.lua:50-75). The body has the recorded product shape (fulfillingIds, status, platform,
	-- discriminator, type); fulfillingIds stays empty, as the client reads it only for an unlicensed product.
	local licence_routes = {}
	-- The body of a licence GET, or nil and a reason; nil without a reason for a path that is not a licence's.
	function licence_routes.get(path)
		local owner, rest
		if type(path) == "string" then
			owner, rest = path:match("^/store/([^/?]+)/licenses(.*)$")
		end
		if not owner then
			return nil
		end
		if owner ~= account then
			return nil, "another account"
		end
		if rest:sub(1, 1) ~= "?" then
			return nil, "query"
		end
		local params, count = {}, 0
		for pair in (rest:sub(2) .. "&"):gmatch("([^&]*)&") do
			local key, value = pair:match("^([^=]+)=([^=]+)$")
			if not key or params[key] then
				return nil, "query"
			end
			params[key], count = value, count + 1
		end
		-- One archetype name: the client lists one (dlc_license.lua:19-21); "|" would join several.
		local name = params.archetypes
		if count ~= 2 or not params.platform or not name or not name:match("^[%w_]+$") then
			return nil, "query"
		end
		if not (creation and creation.owns_dlc and game_require) then
			return nil, "DLC ownership unknown"
		end
		local ok, archetypes = pcall(game_require, "scripts/settings/archetype/archetypes")
		local archetype = ok and type(archetypes) == "table" and archetypes[name]
		if type(archetype) ~= "table" then
			return nil, "unknown archetype"
		end
		-- *_archetype.lua:39-46: requires_dlc names the DLC, nil for a base archetype.
		if archetype.requires_dlc == nil then
			return nil, "no DLC archetype"
		end
		if not creation.owns_dlc(archetype.requires_dlc) then
			return nil, "DLC not owned"
		end
		return {
			products = {
				{
					fulfillingIds = {},
					status = "licensed",
					platform = params.platform,
					discriminator = name,
					type = "archetype",
				},
			},
		}
	end

	-- Operatives whose missing progression entry has been logged. The true_level mod asks again on every
	-- hub panel update while the entry is missing (issue #39), so the 404 is logged once per operative.
	local unprogressed = {}
	-- request is at LuaJIT's 60-upvalue limit, so it reaches these through two tables.
	local request_paths = {
		purchase = purchase_path,
		characters = characters_path,
		character = character_prefix,
		crafting = crafting_path,
		rewards = rewards_prefix,
		tracks = tracks_prefix,
		traits = traits_prefix,
		gear = gear_prefix,
		progression = manifest.files["progression.json"].request_path .. "/character/",
	}
	local feature_routes = { havoc = havoc_routes, expedition = expedition_routes, licences = licence_routes }
	local function request(path, options, url)
		local method = options and options.method
		if method == nil then
			method = "GET"
		end
		if type(method) ~= "string" then
			method = "<invalid-method>"
		end
		if method ~= "GET" then
			if not url and method == "POST" and path == request_paths.purchase then
				local mutate, response = purchase(options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"REQUEST POST " .. Router.display_path(path),
					mutate,
					response,
					nil,
					"FullSolo saved your purchase"
				)
			end
			local contract_owner, contract_rest
			if not url then
				contract_owner, contract_rest = contract_path(path)
			end
			if contract_owner then
				local mutate, response, label = contract_write(method, contract_owner, contract_rest)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					label,
					mutate,
					response,
					nil,
					method == "POST" and "FullSolo saved your contract reward"
						or "FullSolo saved your new contract task"
				)
			end
			if not url and method == "POST" and path == request_paths.characters then
				local mutate, response = create(options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"CREATE operative index=" .. (#captured_listed() + #created_ids() + 1),
					mutate,
					response,
					nil,
					"FullSolo saved your new operative"
				)
			end
			local delete_id = not url
				and method == "DELETE"
				and type(path) == "string"
				and path:sub(1, #request_paths.character) == request_paths.character
				and path:sub(#request_paths.character + 1):match("^(" .. UUID .. ")$")
			if delete_id then
				local mutate, response = delete_operative(delete_id)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"DELETE operative index=" .. index_of(delete_id),
					mutate,
					response,
					nil,
					"FullSolo saved your operative's deletion"
				)
			end
			local skip_id = not url
				and method == "POST"
				and type(path) == "string"
				and path:match(
					"^"
						.. request_paths.character:gsub("%-", "%%-")
						.. "("
						.. UUID
						.. ")/campaigns/player%-journey/skip$"
				)
			if skip_id then
				local mutate, response = skip_journey(skip_id, options.body)
				if mutate == nil then
					log(
						"REQUEST POST "
							.. Router.display_path(path)
							.. " resolved (created skipped) state="
							.. select(1, caller_state())
					)
					return Promise.resolved(response)
				end
				if not mutate then
					return denied(method, path, response)
				end
				return save("CAMPAIGN skipped player-journey index=" .. index_of(skip_id), mutate, response)
			end
			-- Crafting, mastery tier claims and blessing purchases (issues #8, #9).
			if not url and method == "POST" and path == request_paths.crafting then
				local mutate, response, op = craft(options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"REQUEST POST " .. Router.display_path(path) .. " op=" .. op,
					mutate,
					response,
					nil,
					"FullSolo saved your crafting"
				)
			end
			-- Penance progress and reward claims (issue #11).
			if not url and method == "PATCH" and path == "/commendations" then
				local mutate, response, label, details = commendation_update(options.body)
				if not mutate then
					log("PENANCE progress refused (" .. response .. ")")
					return denied(method, path, response)
				end
				return save(label, mutate, response, details)
			end
			if
				not url
				and method == "PUT"
				and type(path) == "string"
				and path:sub(1, #request_paths.rewards) == request_paths.rewards
			then
				local mutate, response, details = claim_rewards(path, options.body)
				if not mutate then
					log("PENANCE claim refused " .. (details and details .. " " or "") .. "(" .. response .. ")")
					return denied(method, path, response)
				end
				return save(
					"REQUEST PUT " .. Router.display_path(path),
					mutate,
					response,
					details,
					"FullSolo saved your penance reward"
				)
			end
			-- Expedition node claims (issue #36): see expedition_routes.write.
			if not url and type(path) == "string" then
				local mutate, response, label = feature_routes.expedition.write(method, path)
				if mutate then
					return save(label, mutate, response)
				elseif response then
					return denied(method, path, response)
				end
			end
			local claim_tier = not url
				and method == "POST"
				and type(path) == "string"
				and path:sub(1, #request_paths.tracks) == request_paths.tracks
			local blessing = not url
				and method == "PUT"
				and type(path) == "string"
				and path:sub(1, #request_paths.traits) == request_paths.traits
			if claim_tier or blessing then
				local mutate, response, details
				if claim_tier then
					mutate, response, details = claim(path)
				else
					mutate, response = buy_blessing(path)
				end
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"REQUEST " .. method .. " " .. Router.display_path(path),
					mutate,
					response,
					details,
					blessing and "FullSolo saved your blessing purchase" or nil
				)
			end
			-- Weapon skins and trinkets (issue #14).
			if
				not url
				and method == "PUT"
				and type(path) == "string"
				and path:sub(1, #request_paths.gear) == request_paths.gear
			then
				if not store.enabled then
					return denied(method, path, "save disabled")
				end
				local mutate, response, notice = weapon_override(path, options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save("REQUEST PUT " .. Router.display_path(path), mutate, response, nil, notice)
			end
			-- Havoc orders and missions (issue #12).
			if not url then
				local mutate, response, label, notice = feature_routes.havoc.write(method, path)
				if mutate then
					return save(label, mutate, response, nil, notice)
				elseif mutate == false then
					log(label .. " served state=" .. select(1, caller_state()))
					return Promise.resolved(response)
				elseif response then
					local rejection = denied(method, path, response)
					if response ~= "already_has_ongoing_mission" then
						return rejection
					end
					-- havoc_service.lua:269 and havoc_play_view.lua:525-529 read this reason from the description.
					return Promise.rejected({
						code = 400,
						description = "FullSoloOffline denied "
							.. method
							.. " "
							.. Router.display_path(path)
							.. " already_has_ongoing_mission",
					})
				end
			end
			local mutate = not url and store.enabled and write(method, path, options.body)
			if not mutate then
				return denied(method, path)
			end
			return save("REQUEST " .. method .. " " .. Router.display_path(path), mutate, { status = 200, body = {} })
		end
		-- progression.lua:24-41 GET <progression>/character/<id>: backend_utilities.lua:187-199,237-242
		-- joins the progression link and "character/<id>". Served from the overlaid list entry. Online an
		-- operative missing from the list gets a level-1 entry with no XP and no talent points (online
		-- record of 2026-12-12, a Skitarii created online), which needs the curve's level-2 threshold;
		-- without a curve the 404 the client reads as "no progression" (progression.lua:30-33) stays.
		if
			not url
			and type(path) == "string"
			and path:sub(1, #request_paths.progression) == request_paths.progression
		then
			local id = path:sub(#request_paths.progression + 1):match("^(" .. UUID .. ")$")
			if not id or not operative(id) then
				return denied(method, path)
			end
			local body = copy(data.progression)
			overlay("progression", body)
			local state = select(1, caller_state())
			for _, entry in ipairs(body.progressionInfo) do
				if entry.id == id and entry.type == "character" then
					log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. state)
					return Promise.resolved({ status = 200, body = entry })
				end
			end
			if curve then
				log("REQUEST GET " .. Router.display_path(path) .. " served level 1 state=" .. state)
				return Promise.resolved({
					status = 200,
					body = {
						id = id,
						type = "character",
						currentLevel = 1,
						currentXp = 0,
						currentXpInLevel = 0,
						neededXpForNextLevel = curve[2] or -1,
						eligibleForLevel = false,
						talentPoints = 0,
						specializationTalentPoints = 0,
						expertisePoints = 0,
						unclaimedRewards = {},
					},
				})
			end
			if not unprogressed[id] then
				unprogressed[id] = true
				log(
					"REQUEST GET "
						.. Router.display_path(path)
						.. " not found (404) state="
						.. state
						.. " (logged once per operative)"
				)
			end
			return Promise.rejected({ code = 404, status = 404, description = "FullSoloOffline no progression entry" })
		end
		if not url and type(path) == "string" and path:match("^/data/crafting/items/") then
			local response, problem = crafting_meta(path)
			if not response then
				return denied(method, path, problem)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		if not url and type(path) == "string" and path:match("^/data/characters/name/") then
			local response, problem = check_name(path)
			if not response then
				return denied(method, path, problem)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		-- The hub's mission board (issue #12): the board missions.lua generates for the current rotation.
		-- mission_board.lua:188-196 also reads headers["server-time"] and the cache-control max-age
		-- (backend_utilities.lua:285-311); the view refetches at refreshAt (mission_board_view_logic.lua:111-145).
		if
			not url
			and missions
			and (path == "/mission-board" or path == "/mission-board/rewards" or path == "/mission-event")
		then
			local state = select(1, caller_state())
			if path == "/mission-board/rewards" then
				-- Bonus multipliers: mission_board_view_logic.lua:160-179 shows a value above 1 as a bonus, and
				-- its init closes the view when this fails (:76-80,991-1001). FullSolo pays no bonus.
				log("REQUEST GET /mission-board/rewards served state=" .. state .. " (no bonus)")
				return Promise.resolved({
					status = 200,
					body = { missions = { credits = 1, xp = 1, plasteel = 1, diamantine = 1 } },
				})
			elseif path == "/mission-event" then
				-- mission_happenings.lua:16-20 returns body.event; without one the board shows no event
				-- (mission_board_service.lua:28-33). FullSolo runs no events.
				log("REQUEST GET /mission-event served state=" .. state .. " (no event)")
				return Promise.resolved({ status = 200, body = {} })
			end
			local board, index, expires_s = missions.board()
			if not board then
				return denied(method, path, index)
			end
			log(
				"REQUEST GET /mission-board served state="
					.. state
					.. " generated rotation="
					.. index
					.. " missions="
					.. #board.missions
			)
			return Promise.resolved({
				status = 200,
				body = board,
				headers = {
					["server-time"] = string.format("%d", missions.now()),
					["cache-control"] = "max-age=" .. expires_s,
				},
			})
		end
		-- Mortis Trials (issue #35); no recording holds either body. account.lua:123-138 reads the account data
		-- section feature_horde as body.data, a list of typePath entries: an empty list leaves the voice lines the
		-- Psykhanium has played unset (account.lua:78-80; dialogue_system.lua:1993). hordes.lua:12-45 reads the
		-- horde settings: empty weights pick islands and buff families evenly and no buffs are deactivated
		-- (game_mode_survival.lua:440-455; horde_mission_buffs_manager.lua:139-177), as the client falls back to.
		if
			not url and (path == "/data/horde/settings" or path == "/data/" .. account .. "/account/data/feature_horde")
		then
			log(
				"REQUEST GET "
					.. Router.display_path(path)
					.. " served state="
					.. select(1, caller_state())
					.. " (empty)"
			)
			return Promise.resolved({
				status = 200,
				body = path == "/data/horde/settings" and {
					settings = { island_weights = {}, buff_family_weights = {} },
					deactivatedBuffs = { deactivatedBuffsEnabled = false, deactivatedBuffsList = {} },
				} or { data = {} },
			})
		end
		-- DLC licences (issue #15): see licence_routes.get.
		if not url then
			local body, problem = feature_routes.licences.get(path)
			if body then
				log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
				return Promise.resolved({ status = 200, body = body })
			elseif problem then
				return denied(method, path, problem)
			end
		end
		-- Havoc (issue #12): see havoc_routes.get.
		if not url then
			local body, problem = feature_routes.havoc.get(path)
			if body then
				log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
				return Promise.resolved({ status = 200, body = body })
			elseif problem then
				return denied(method, path, problem)
			end
		end
		-- Expeditions (issue #36): see expedition_routes.get.
		if not url and type(path) == "string" then
			local response, problem = feature_routes.expedition.get(path)
			if response then
				log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
				return Promise.resolved(response)
			elseif problem then
				return denied(method, path, problem)
			end
		end
		if not url and type(path) == "string" and path:sub(1, #request_paths.rewards) == request_paths.rewards then
			local response = reward_bundles(path)
			if not response then
				return denied(method, path)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		local fetched = not url and type(path) == "string" and account_character(path)
		if fetched then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(fetched)
		end
		local contract_owner, contract_rest
		if not url then
			contract_owner, contract_rest = contract_path(path)
		end
		if contract_owner then
			return contract_get(path, contract_owner, contract_rest)
		end
		local owner
		if not url then
			owner = Router.character_id(path)
		end
		if owner and deleted(owner) then
			return denied(method, path, "deleted operative")
		end
		local cosmetics_name = owner and operative(owner) and path:match("^/store/storefront/([%w_]+)%?")
		if cosmetics_store(cosmetics_name) then
			local body, problem = cosmetics_storefront(owner, cosmetics_name, path)
			if not body then
				return denied(method, path, problem)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved({ status = 200, body = body })
		end
		local store_name = owner and path:match("^/store/storefront/([%w_]+)%?")
		if owner and (created(owner) or store_name and operative(owner) and generated_currency(owner, store_name)) then
			local response, problem
			if store_name then
				local body
				body, problem = generated_storefront(owner, store_name, path)
				response = body and { status = 200, body = body }
			else
				response = not path:find("?", 1, true) and created_route(owner, path)
			end
			if not response then
				return denied(method, path, problem or "created operative")
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		local key = Router.normalize(path, url)
		local wrong_id = false
		if not url and type(path) == "string" then
			for id in path:match("^[^?]*"):gmatch(UUID) do
				if id ~= account and not captured[id] and not tracks[id] then
					wrong_id = true
				end
			end
		end
		-- A request naming an operative only reaches that operative's entry, never an unkeyed route.
		local route = key
			and owner ~= false
			and (url and "url " or "title ") .. "GET " .. (owner and ("character=" .. owner .. " ") or "") .. key
		local response = route and routes[route]
		local derived = not response
			and not wrong_id
			and not url
			and owner == nil
			and type(path) == "string"
			and derived_route(path)
		if derived then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(derived)
		end
		if wrong_id or not response or (url and path ~= catalogue_url) then
			return denied(method, path)
		end
		log("REQUEST GET " .. Router.display_path(key) .. " served state=" .. select(1, caller_state()))
		local served = copy(response)
		overlay(route_names[route], served.body)
		return Promise.resolved(served)
	end

	local rewarded = setmetatable({}, { __mode = "k" })
	log(curve and "DATA leveling curve levels=" .. #curve or "DATA leveling disabled (" .. curve_problem .. ")")
	log("DATA manifest_sha256=" .. manifest.manifest_sha256 .. " capture_sha256=" .. manifest.capture_sha256)
	return {
		authentication = function()
			local auth = copy(data.authentication)
			auth.vivox_token = nil -- Chat is disabled; redacted credentials must not be replayed.
			return auth
		end,
		account_id = account,
		-- Penances the tracking hook (penances.lua) may enable: the ones the capture holds incomplete, the
		-- mission host computes and the save has not completed. Nil and a reason when progress cannot be saved.
		penances_trackable = function()
			if not store.enabled then
				return nil, "save disabled"
			end
			local result, saved = {}, penance_state().completed or {}
			for id, penance in pairs(penance_index) do
				if penance.server and not penance.complete and not saved[id] then
					result[id] = true
				end
			end
			return result
		end,
		title_request = function(_, path, options)
			return request(path, options, false)
		end,
		url_request = function(_, path, options)
			return request(path, options, true)
		end,
		-- account.lua:38-42,108-117: selection is a PUT whose response is discarded. Any captured
		-- operative is accepted; account/data/core reflects it afterwards.
		select_character = function(_, character_id)
			if not operative(character_id) then
				return denied("PUT", "/data/" .. account .. "/account/data/core")
			end
			if character_id == selection() then
				log("SELECT operative resolved locally (unchanged) state=" .. select(1, caller_state()))
				return Promise.resolved(nil)
			end
			if not store.enabled then
				selected_id = character_id
				log("SELECT operative resolved locally (changed) state=" .. select(1, caller_state()))
				return Promise.resolved(nil)
			end
			return save("SELECT operative index=" .. index_of(character_id), function(draft)
				draft.selected_character = character_id
			end, nil)
		end,
		-- A won expedition's statistics (issue #36; expedition_routes.played): node_id of the served track, loot
		-- the run's natural loot figure, danger the mission's danger name or nil. Returns true, or nil and a
		-- reason without ids; never throws.
		expedition_played = function(node_id, loot, danger)
			return expedition_routes.played(node_id, loot, danger)
		end,
		-- FullSolo's reward rule (local-save-design §4), called once per finished mission with the
		-- game mode as `mission`; materials = { plasteel = n, diamantine = n } as the tactical overlay
		-- counts them. A repeated call for the same mission grants nothing; mission_seq counts grants.
		-- board: missions.lua's reward of the board entry the mission was started from ({ credits, xp,
		-- circumstance_xp, side_mission_xp, label }), paid instead of the challenge medians; nil for missions
		-- started elsewhere (SoloPlay's menu).
		-- played: { mission_name, circumstance_name, resistance, stats } of the mission, for story, threat level
		-- and contract progress (contract_gain); nil skips story and threat level progress, and threat level
		-- progress also needs resistance.
		-- Returns nil unless committed, else { drop = nil | { gear_id, master_id, overrides }, mastery = { ... },
		-- experience = nil | { gained, from_circumstance, from_side_mission, start_xp, current_xp, level, curve } }
		-- for the end-of-round cards and the tier claims (early.lua); experience is nil without a leveling curve.
		mission_complete = function(mission, result, challenge, materials, board, played)
			if rewarded[mission] then
				log("REWARD skipped (already applied)")
				return
			end
			rewarded[mission] = true
			if not store.enabled then
				log("REWARD skipped (save disabled)")
				return
			end
			local id = selection()
			local threat = played and played.resistance and threat_progress(id, result, challenge, played.resistance)
			if result ~= "won" then
				if threat then
					local ok = store:commit(function(draft)
						draft.difficulty = draft.difficulty or {}
						draft.difficulty[id] = copy(threat)
					end)
					log(ok and threat_log(threat) or "THREAT failed (save write failed)")
				end
				log("REWARD none result=" .. tostring(result))
				return
			end
			local level = math.min(math.max(math.floor(challenge), 1), #REWARD_CREDITS)
			local xp = board and board.xp or REWARD_XP[level]
			local amounts = {
				credits = board and board.credits or REWARD_CREDITS[level],
				plasteel = materials.plasteel,
				diamantine = materials.diamantine,
			}
			-- FullSolo's mastery rule (MASTERY_XP): the mastery track of each weapon the operative holds in
			-- slot_primary and slot_secondary gains the challenge's mastery xp, up to the track's last tier.
			-- Claimed tiers stay; early.lua claims the tiers reached.
			local mastery_xp = MASTERY_XP[level]
			-- `mastery` lists each credited track as progression_manager.lua:493-529 reads a track reward card
			-- (weapon_slot, gainedXp, startXp, trackId, masteryId = the weapon's trait category).
			local raised, mastery = {}, {}
			local inventory = inventories(data, store.state, (indexes.created(store.state)))[id] or {}
			for _, slot in ipairs({ "slot_primary", "slot_secondary" }) do
				local item = type(inventory[slot]) == "string" and served_gear(inventory[slot])
				local master = item
					and type(item.masterDataInstance) == "table"
					and catalogue[item.masterDataInstance.id]
				local track = type(master) == "table"
					and type(master.parent_pattern) == "string"
					and track_by_pattern[master.parent_pattern]
				if track and not raised[track.id] then
					---@cast master -false, -? -- track is set only for a catalogue table.
					local track_xp, claimed = progress(track.id)
					local limit = math.max(track_xp, track.tiers[#track.tiers].xpLimit)
					raised[track.id] = { xp = math.min(track_xp + mastery_xp, limit), rewarded = claimed }
					mastery[#mastery + 1] = {
						weapon_slot = slot,
						gainedXp = raised[track.id].xp - track_xp,
						startXp = track_xp,
						trackId = track.id,
						masteryId = master.trait_category,
					}
				end
			end
			-- Mission item reward (stores.mission_drop, FullSolo's rule): saved as purchased gear is, on the
			-- last gear page, seeded by the operative and the mission count.
			local drop
			if not stores or not last_gear_page then
				log("REWARD drop unavailable (" .. (stores and "no last gear page" or "stores unavailable") .. ")")
			else
				local seed = id .. "|drop|" .. ((store.state.mission_seq or 0) + 1)
				local master_id, overrides =
					stores.mission_drop(catalogue, operative(id), operative_level(id), level, seed)
				if master_id == nil then
					log("REWARD drop skipped (" .. overrides .. ")")
				elseif master_id == false then
					log("REWARD drop none")
				else
					local uuid = stores.new_id()
					if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") or taken(uuid) then
						log("REWARD drop skipped (id unavailable)")
					else
						drop = {
							uuid = uuid,
							item = {
								characterId = id,
								slots = copy(catalogue[master_id].slots),
								masterDataInstance = { id = master_id, overrides = overrides },
							},
						}
					end
				end
			end
			-- Contract progress (contract_gain): a task reaching its count is fulfilled and pays its marks at once;
			-- the contract is fulfilled with its last task and pays its own reward on complete. A contract past its
			-- refreshTime gains nothing.
			local contract = current_contract(id)
			local updated, advanced, paid = nil, 0, 0
			if contract and not contract.fulfilled then
				updated = copy(contract)
				local all = true
				for _, task in ipairs(updated.tasks) do
					local criteria = task.criteria
					local gain = contract_gain(criteria, materials, played and played.stats)
					if not task.fulfilled and gain > 0 then
						advanced = advanced + 1
						criteria.value = math.min(criteria.value + gain, criteria.count)
						if criteria.value == criteria.count then
							task.fulfilled, task.rewarded = true, true
							paid = paid + task.reward.amount
						end
					end
					all = all and task.fulfilled
				end
				updated.fulfilled = all
				if paid > 0 and not wallet_owner(id, "marks") then
					log("CONTRACT progress skipped (uncaptured wallet)")
					updated = nil
				end
			end
			-- Story progress (issue #28): a won story mission (indexes.story names it by mission and circumstance)
			-- completes its entry in the operative's access list, as each won Spillway mission did in the online
			-- record. FullSolo's rule: only an unlocked entry; one played out of order (Solo Play starts any) stays.
			local story
			local campaign = played and story_campaign(story_index, played.mission_name, played.circumstance_name)
			if campaign then
				local before = access_list(id)
				for _, entry in ipairs(before or {}) do
					if
						type(entry) == "table"
						and entry.type == "mission"
						and entry.key == played.mission_name
						and entry.campaign == campaign
					then
						story = entry.unlocked == true
							and entry.completed ~= true
							and { campaign = campaign, before = before }
					end
				end
				if not story then
					log(
						"CAMPAIGN unchanged campaign="
							.. campaign
							.. " mission="
							.. played.mission_name
							.. (before and " (locked, completed or unlisted)" or " (no access list)")
					)
				end
			end
			local saved_progression = store.state.progression and store.state.progression[id]
			local start_xp = saved_progression and saved_progression.currentXp or captured_xp[id] or 0
			local granted
			local ok = store:commit(function(draft)
				granted = { credits = 0, plasteel = 0, diamantine = 0 }
				draft.mission_seq = (draft.mission_seq or 0) + 1
				for currency, amount in pairs(amounts) do
					granted[currency] = grant(draft, id, currency, amount)
				end
				local progression = section(draft, "progression", id)
				progression.currentXp = (progression.currentXp or captured_xp[id] or 0) + xp
				for track_id, entry in pairs(raised) do
					draft.mastery = draft.mastery or {}
					draft.mastery[track_id] = entry
				end
				if drop then
					draft.gear_added = draft.gear_added or {}
					draft.gear_added[drop.uuid] = copy(drop.item)
				end
				if story then
					local saved = section(draft, "campaigns", id)
					saved[story.campaign] = saved[story.campaign] or {}
					saved[story.campaign][played.mission_name] = true
				end
				if threat then
					draft.difficulty = draft.difficulty or {}
					draft.difficulty[id] = copy(threat)
				end
				if updated then
					draft.contracts[id] = copy(updated)
					grant(draft, id, "marks", paid)
				end
			end)
			if not ok then
				log("REWARD failed (save write failed)")
				notify("FullSolo could not save the mission reward")
				return
			end
			log(
				"REWARD won challenge="
					.. tostring(challenge)
					.. " credits=+"
					.. granted.credits
					.. " xp=+"
					.. xp
					.. " plasteel=+"
					.. granted.plasteel
					.. " diamantine=+"
					.. granted.diamantine
					.. (board and " board " .. board.label or "")
			)
			if #mastery > 0 then
				log("REWARD mastery tracks=" .. #mastery .. " xp=+" .. mastery_xp)
			end
			if threat then
				log(threat_log(threat))
			end
			local result_drop
			if drop then
				local overrides = drop.item.masterDataInstance.overrides
				log("REWARD drop rarity=" .. overrides.rarity .. " itemLevel=" .. overrides.itemLevel)
				result_drop =
					{ gear_id = drop.uuid, master_id = drop.item.masterDataInstance.id, overrides = copy(overrides) }
			end
			if updated then
				local fulfilled = 0
				for _, task in ipairs(updated.tasks) do
					if task.fulfilled then
						fulfilled = fulfilled + 1
					end
				end
				log(
					"CONTRACT progress tasks="
						.. advanced
						.. " fulfilled="
						.. fulfilled
						.. "/"
						.. #updated.tasks
						.. " marks=+"
						.. paid
						.. (updated.fulfilled and " contract=fulfilled" or "")
				)
			elseif not contract then
				log("CONTRACT progress none (no current contract)")
			elseif contract.fulfilled then
				log("CONTRACT progress none (contract fulfilled)")
			end
			if story then
				local after, opened = access_list(id), {}
				---@cast after -nil -- story is set only when access_list returned the list before.
				for index, entry in ipairs(after) do
					local was = story.before[index]
					if
						type(entry) == "table"
						and entry.unlocked == true
						and type(was) == "table"
						and was.unlocked ~= true
					then
						opened[#opened + 1] = tostring(entry.type) .. ":" .. tostring(entry.key)
					end
				end
				log(
					"CAMPAIGN completed campaign="
						.. story.campaign
						.. " mission="
						.. played.mission_name
						.. " unlocked="
						.. (#opened > 0 and table.concat(opened, ",") or "none")
				)
			end
			local gains = { "+" .. xp .. " XP" }
			for _, currency in ipairs({ "credits", "plasteel", "diamantine" }) do
				if granted[currency] > 0 then
					gains[#gains + 1] = "+" .. granted[currency] .. " " .. currency
				end
			end
			if updated and paid > 0 then
				gains[#gains + 1] = "+" .. paid .. " marks"
			end
			if drop then
				gains[#gains + 1] = "a weapon"
			end
			notify("FullSolo saved the mission reward: " .. table.concat(gains, ", "))
			local experience = curve
				and {
					gained = xp,
					start_xp = start_xp,
					current_xp = start_xp + xp,
					from_circumstance = board and board.circumstance_xp or 0,
					from_side_mission = board and board.side_mission_xp or 0,
					level = level_of(curve, start_xp + xp),
					curve = copy(curve),
				}
			return { drop = result_drop, mastery = mastery, experience = experience }
		end,
		-- Havoc (issue #12): the mechanism context of the activated Havoc mission `mission_id`, or nil.
		-- early.lua starts it locally when the play view hands the id to the party's matchmaking.
		havoc_mission = function(mission_id)
			if not havoc or not store.enabled then
				return nil
			end
			return havoc.context(store.state.havoc, mission_id)
		end,
		-- The end of the local Havoc mission `mission_id`: FullSolo's rank rule (havoc.lua havoc.finish),
		-- saved once. Its credits and xp are mission_complete's (the challenge medians). True when saved.
		havoc_complete = function(mission_id, result)
			local saved = havoc and store.enabled and store.state.havoc
			if not saved then
				log(
					"HAVOC result skipped ("
						.. (not havoc and "havoc unavailable" or not store.enabled and "save disabled" or "no order")
						.. ")"
				)
				return
			end
			local next_state, label = havoc.finish(saved, mission_id, result == "won")
			if not next_state then
				log("HAVOC result skipped (" .. label .. ")")
				return
			end
			if not store:commit(function(draft)
				draft.havoc = copy(next_state)
			end) then
				log("HAVOC result failed (save write failed)")
				notify("FullSolo could not save your Havoc rank")
				return
			end
			log(label)
			notify(
				"FullSolo saved your Havoc order: rank "
					.. next_state.order.rank
					.. ", charges "
					.. next_state.order.charges
			)
			return true
		end,
	}
end

function Router.install(backend, router)
	backend.title_request = router.title_request
	backend.url_request = router.url_request
end

return Router

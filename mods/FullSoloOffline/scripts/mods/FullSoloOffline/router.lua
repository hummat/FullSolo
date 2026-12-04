-- Darktide ba6c148f: backend_manager.lua:110-113 resolves the native value,
-- not its body; master_data.lua:154-155 and version_check.lua:26-33 read value.body.
local Router = {}
local UUID = string.rep("%x", 8) .. "%-" .. string.rep("%x", 4) .. "%-"
	.. string.rep("%x", 4) .. "%-" .. string.rep("%x", 4) .. "%-" .. string.rep("%x", 12)

local required = {
	"authentication", "selected_character", "account", "account_core", "account_legal",
	"account_migrations", "characters", "progression", "master_items_metadata",
	"master_items_download", "game_settings", "session_settings", "version_status",
	"crafting_costs", "crafting_trait_costs", "crafting_mastery_settings", "havoc_settings",
	"account_traits", "stats", "commendations",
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
		if found == nil then found = id elseif found ~= id then found = false end
	end
	local previous
	for segment in base:gmatch("[^/]+") do
		if previous == "characters" and segment:match("^" .. UUID .. "$") then add(segment) end
		previous = segment
	end
	for pair in (query .. "&"):gmatch("(.-)&") do
		local id = pair:match("^characterId=(" .. UUID .. ")$")
		if id then add(id) end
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
	if type(manifest.manifest_sha256) == "string"
		and (#manifest.manifest_sha256 ~= 64 or not manifest.manifest_sha256:match("^%x+$")) then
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
				if captured[id] then problem(pointer .. "/id", "duplicate") end
				captured[id] = pointer
			end
			if type(character) == "table" then
				operatives[#operatives + 1] = { character = character, pointer = pointer }
				require_type(character.archetype, "string", pointer .. "/archetype")
				require_type(character.inventory, "table", pointer .. "/inventory")
				require_type(character.vocation, "table", pointer .. "/vocation")
				require_type(type(character.vocation) == "table" and character.vocation.talents or nil,
					"string", pointer .. "/vocation/talents")
				-- ProfileUtils.character_to_profile reads these directly (profile_utils.lua:664-677).
				for field, expected in pairs({ name = "string", gender = "string", selected_voice = "string",
					character_height = "number", lore = "table", narrative = "table" }) do
					require_type(character[field], expected, pointer .. "/" .. field)
				end
			end
		end
	end
	require_type(selected, "table", "characters/selected")
	-- The selected operative's narrative is required; other operatives' entries are optional.
	local narrative = "character_narrative." .. tostring(data.selected_character)
	require_type(data[narrative], "table", "character_narrative/selected")
	require_type(files[narrative .. ".json"], "table", "manifest/files/character_narrative/selected")
	for name, value in pairs(data) do
		if name:match("^character_narrative%." .. UUID .. "$") then
			require_type(type(value) == "table" and value.data or nil, "table", name .. "/data")
		elseif name == "account_wallets" or name:match("^character_wallets%." .. UUID .. "$") then
			-- wallet.lua:14-27 reads body.wallets; the reward and wallet overlay walk it.
			require_type(type(value) == "table" and value.wallets or nil, "table", name .. "/wallets")
		end
	end
	local fields = {
		account = { characterSlots = "number", rename = "table", sub = "string" },
		account_core = { data = "table" }, account_legal = { data = "table" },
		account_migrations = { status = "table" }, progression = { progressionInfo = "table" },
		master_items_metadata = { playerItems = "table" }, game_settings = { properties = "table" },
		version_status = { allowed = "boolean" }, crafting_costs = { costs = "table" },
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
		require_type(core_value.has_created_first_character, "boolean", "account_core/data/1/value/has_created_first_character")
		require_type(core_value.has_completed_onboarding, "boolean", "account_core/data/1/value/has_completed_onboarding")
		if core_value.selected_character ~= data.selected_character then
			problem("account_core/data/1/value/selected_character", "selection-mismatch")
		end
	end
	local legal = type(data.account_legal) == "table" and data.account_legal.data
	local legal_value = type(legal) == "table" and type(legal[1]) == "table" and legal[1].value
	require_type(legal_value, "table", "account_legal/data/1/value")
	require_type(type(legal_value) == "table" and legal_value.privacy_policy or nil,
		"number", "account_legal/data/1/value/privacy_policy")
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
			if type(entry) == "table" and type(entry.id) == "string" then progression_by_id[entry.id] = entry end
		end
	end
	for id, pointer in pairs(captured) do
		local entry = progression_by_id[id]
		local at = (pointer:gsub("^characters/", "progression/"))
		if not entry then
			problem(at, "missing")
		else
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
					if type(item) == "table" and type(item.uuid) == "string" then gear[item.uuid] = item end
				end
			end
		end
	end
	if gear_pages == 0 then problem("gear_pages", "missing") end
	for _, operative in ipairs(operatives) do
		local inventory = operative.character.inventory
		local pointer = operative.pointer .. "/inventory/"
		if type(inventory) == "table" then
			for slot, id in pairs(inventory) do
				local item = gear[id]
				if not item then
					problem(pointer .. slot, "missing-gear")
				else
					local master = item.masterDataInstance
					require_type(master, "table", pointer .. slot .. "/masterDataInstance")
					if type(master) == "table" then
						require_type(master.id, "string", pointer .. slot .. "/masterDataInstance/id")
						require_type(type(data.master_items_download) == "table" and data.master_items_download[master.id],
							"table", "master_items_download/equipped/" .. slot)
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
			if keyed and not captured[keyed] then problem(name, "unknown-operative") end
			require_type(source.envelope, "table", "manifest/" .. name .. "/envelope")
			local envelope = type(source.envelope) == "table" and source.envelope or {}
			require_type(envelope.status, "number", "manifest/" .. name .. "/envelope/status")
			if type(envelope.status) == "number" and (envelope.status < 200 or envelope.status >= 300) then
				problem("manifest/" .. name .. "/envelope/status", "not-successful")
			end
			if envelope.response_time ~= nil then
				require_type(envelope.response_time, "number", "manifest/" .. name .. "/envelope/response_time")
			end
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
					if filename:match("^gear_page_%x+%.json$") and type(source) == "table"
						and type(data[filename:gsub("%.json$", "")]) == "table"
						and target and Router.normalize(source.request_path, false) == target then found = true end
				end
				if not found then problem(name .. "/_links/next", "missing-page") end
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
	if type(manifest) == "table" and type(manifest.files) == "table" then
		for filename in pairs(manifest.files) do
			local name = filename:match("^(gear_page_%x+)%.json$")
				or filename:match("^([%w_%-]+%." .. UUID .. ")%.json$")
				or filename == "account_wallets.json" and "account_wallets"
			if name then data[name] = read_json(filename) end
		end
	end
	return data, manifest
end

-- Captured operatives by id and by list index; logs name operatives by index only.
local function index_operatives(data)
	local by_id, index_of = {}, {}
	for index, character in ipairs(data.characters.characters) do
		by_id[character.id] = character
		index_of[character.id] = index
	end
	return by_id, index_of
end

local function index_gear(data)
	local gear = {}
	for name, value in pairs(data) do
		if name:match("^gear_page_%x+$") then
			for _, item in pairs(value._embedded.items) do
				if type(item) == "table" and type(item.uuid) == "string" then gear[item.uuid] = item end
			end
		end
	end
	return gear
end

-- The captured wallet entry of one owner (account id or operative id) for one currency.
-- wallet.lua:14-27: GET .../characters/<id>/wallets and .../account/wallets, body.wallets[] with
-- balance.{type,amount} and lastTransactionId.
local function captured_wallet(data, owner, currency)
	local body = owner == data.authentication.sub and data.account_wallets or data["character_wallets." .. owner]
	local wallets = type(body) == "table" and body.wallets
	if type(wallets) ~= "table" then return nil end
	for _, wallet in ipairs(wallets) do
		if type(wallet) == "table" and type(wallet.balance) == "table" and wallet.balance.type == currency
			and type(wallet.balance.amount) == "number" then
			return wallet
		end
	end
end

local function natural(value)
	return type(value) == "number" and value >= 0 and value < math.huge and value == math.floor(value)
end

local function check_map(map, check)
	if type(map) ~= "table" then return false, "wrong-type" end
	for key, value in pairs(map) do
		if type(key) ~= "string" then return false, "wrong-key" end
		local ok, problem = check(key, value)
		if not ok then return false, problem end
	end
	return true
end

local state_fields = {
	selected_character = true, characters = true, progression = true, wallets = true, narrative = true,
	mission_seq = true,
}

-- Local save deltas may name captured operatives, captured gear and captured wallets only.
-- Problems never carry ids. `data` must already pass Router.validate.
function Router.validate_state(data, state)
	if type(state) ~= "table" then return false, "state wrong-type" end
	for key in pairs(state) do
		if not state_fields[key] then return false, "state unknown-field" end
	end
	local operatives = index_operatives(data)
	local gear = index_gear(data)
	local account = data.authentication.sub
	if state.selected_character ~= nil and not operatives[state.selected_character] then
		return false, "selected_character unknown-operative"
	end
	if state.mission_seq ~= nil and not natural(state.mission_seq) then return false, "mission_seq not-natural" end
	local checks = {
		characters = function(id, entry)
			local character = operatives[id]
			if not character then return false, "unknown-operative" end
			return check_map(entry, function(field, value)
				if field == "inventory" then
					return check_map(value, function(slot, gear_id)
						if character.inventory[slot] == nil then return false, "unknown-slot" end
						if not gear[gear_id] then return false, "unknown-gear" end
						return true
					end)
				elseif field == "vocation" then
					return check_map(value, function(name, packed)
						if name ~= "talents" and name ~= "expertise" then return false, "unknown-field" end
						if type(packed) ~= "string" then return false, "not-string" end
						return true
					end)
				end
				return false, "unknown-field"
			end)
		end,
		progression = function(id, entry)
			if not operatives[id] then return false, "unknown-operative" end
			return check_map(entry, function(field, value)
				if field ~= "currentXp" then return false, "unknown-field" end
				if not natural(value) then return false, "not-natural" end
				return true
			end)
		end,
		wallets = function(owner, entry)
			if owner ~= account and not operatives[owner] then return false, "unknown-owner" end
			return check_map(entry, function(currency, wallet)
				if not captured_wallet(data, owner, currency) then return false, "uncaptured-wallet" end
				if type(wallet) ~= "table" then return false, "wrong-type" end
				for field in pairs(wallet) do
					if field ~= "amount" and field ~= "lastTransactionId" then return false, "unknown-field" end
				end
				if not natural(wallet.amount) then return false, "amount not-natural" end
				if wallet.lastTransactionId ~= nil and not natural(wallet.lastTransactionId) then
					return false, "lastTransactionId not-natural"
				end
				return true
			end)
		end,
		narrative = function(id, entry)
			-- Only operatives whose narrative is captured, so the merged read can be served.
			if not operatives[id] or data["character_narrative." .. id] == nil then return false, "unknown-operative" end
			return check_map(entry, function(kind, values)
				-- narrative_manager.lua:182-213: stories hold chapter backend ids, events booleans.
				local expected = kind == "events" and "boolean" or kind == "stories" and "number"
				if not expected then return false, "unknown-field" end
				return check_map(values, function(_, value)
					if type(value) ~= expected then return false, "wrong-type" end
					return true
				end)
			end)
		end,
	}
	for name, check in pairs(checks) do
		if state[name] ~= nil then
			local ok, problem = check_map(state[name], check)
			if not ok then return false, name .. " " .. problem end
		end
	end
	return true
end

-- FullSolo's own end-of-mission amounts for challenge 1-5 (local-save-design §4). They are not the
-- server's: its amounts come from the session report's eor and its formula is unknown.
local REWARD_CREDITS = { 400, 600, 900, 1300, 1800 }
local REWARD_XP = { 1000, 1500, 2250, 3250, 4500 }

local function section(state, name, id)
	state[name] = state[name] or {}
	state[name][id] = state[name][id] or {}
	return state[name][id]
end

-- store: the save.lua contract (enabled, state, commit). A disabled store denies every write except
-- the in-memory selection.
function Router.new(data, manifest, Promise, log, caller_state, store)
	local valid, errors, _, captured = Router.validate(data, manifest)
	if not valid then
		for _, issue in ipairs(errors) do log("DATA refused " .. issue) end
		return nil
	end
	local account = data.authentication.sub
	local operatives, operative_index = index_operatives(data)
	local gear = index_gear(data)
	local captured_xp = {}
	for _, entry in ipairs(data.progression.progressionInfo) do
		if type(entry) == "table" and type(entry.id) == "string" then captured_xp[entry.id] = tonumber(entry.currentXp) end
	end
	local routes, route_names = {}, {}
	-- With a disabled store the selection lives in router memory only.
	local selected_id = data.selected_character
	local function selection()
		if store.enabled then return store.state.selected_character or data.selected_character end
		return selected_id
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
			local route = (is_url and "url " or "title ") .. "GET " .. (owner and ("character=" .. owner .. " ") or "") .. key
			routes[route] = { status = source.envelope.status, response_time = source.envelope.response_time, body = body }
			route_names[route] = name
		end
	end
	local first_denial = true
	local function denied(method, path)
		local state, caller = caller_state()
		local safe = Router.display_path(path)
		log("REQUEST " .. method .. " " .. safe .. " denied state=" .. state)
		if first_denial then
			first_denial = false
			log("FIRST denied caller=" .. caller .. " state=" .. state)
		end
		return Promise.rejected({ code = 400, description = "FullSoloOffline denied " .. method .. " " .. safe })
	end
	-- The game's promise settles only after store:commit; save.lua logs SAVE wrote/write failed.
	local function save(label, mutate, value)
		local state = select(1, caller_state())
		if not store:commit(mutate) then
			log(label .. " rejected (save write failed) state=" .. state)
			return Promise.rejected({ code = 400, description = "FullSoloOffline save write failed" })
		end
		log(label .. " saved state=" .. state)
		return Promise.resolved(value)
	end

	-- Read side (local-save-design §2): saved deltas over a copy of the captured body.
	local function overlay(name, body)
		local state = store.state
		if name == "account_core" then
			-- account.lua:44-46,131-145: get_selected_character reads this entry on every call.
			local id = selection()
			body.data[1].value.selected_character = id
			log("SERVE core selected_index=" .. operative_index[id])
		elseif name == "characters" then
			-- profiles_service.lua:27-75 builds each profile from inventory and vocation.
			for _, character in ipairs(body.characters) do
				local saved = state.characters and state.characters[character.id]
				if saved then
					for slot, gear_id in pairs(saved.inventory or {}) do character.inventory[slot] = gear_id end
					for field, packed in pairs(saved.vocation or {}) do character.vocation[field] = packed end
				end
			end
		elseif name == "progression" then
			-- progression.lua:43-58; currentXpInLevel moves with currentXp.
			for _, entry in ipairs(body.progressionInfo) do
				local saved = state.progression and state.progression[entry.id]
				if saved and saved.currentXp then
					local gained = saved.currentXp - (tonumber(entry.currentXp) or 0)
					entry.currentXp = saved.currentXp
					if type(entry.currentXpInLevel) == "number" then
						entry.currentXpInLevel = entry.currentXpInLevel + gained
					end
				end
			end
		elseif name == "account_wallets" or name:match("^character_wallets%.") then
			local owner = name == "account_wallets" and account or name:match("^character_wallets%.(.+)$")
			local saved = state.wallets and state.wallets[owner]
			for _, wallet in ipairs(saved and body.wallets or {}) do
				local entry = type(wallet.balance) == "table" and saved[wallet.balance.type]
				if entry then
					wallet.balance.amount = entry.amount
					if entry.lastTransactionId ~= nil then wallet.lastTransactionId = entry.lastTransactionId end
				end
			end
		elseif name:match("^character_narrative%.") then
			-- characters.lua:186-196: entries keyed by typePath[2]; values merge per name.
			local saved = state.narrative and state.narrative[name:match("^character_narrative%.(.+)$")]
			for _, kind in ipairs(saved and { "events", "stories" } or {}) do
				if saved[kind] then
					local target
					for _, entry in ipairs(body.data) do
						if type(entry) == "table" and type(entry.typePath) == "table" and entry.typePath[1] == "narrative"
							and entry.typePath[2] == kind and type(entry.value) == "table" then
							target = entry.value
						end
					end
					if not target then
						target = {}
						body.data[#body.data + 1] = { typePath = { "narrative", kind }, value = target }
					end
					for key, value in pairs(saved[kind]) do target[key] = value end
				end
			end
		end
	end

	-- Write side (local-save-design §3). Each handler checks the request and returns the delta to
	-- commit, or nil to deny it.
	-- characters.lua:32-55 PUT <characters>/<char>/inventory/ [{instanceId,slotId}] or [{masterId,slotId}].
	-- How the server stores master-only slots is unknown, so masterId entries are denied.
	local function equip(id, body)
		if type(body) ~= "table" or #body == 0 then return nil end
		local character = operatives[id]
		local changes, count = {}, 0
		for _ in pairs(body) do count = count + 1 end
		if count ~= #body then return nil end
		for _, entry in ipairs(body) do
			if type(entry) ~= "table" or entry.masterId ~= nil or type(entry.instanceId) ~= "string"
				or type(entry.slotId) ~= "string" then
				return nil
			end
			local item = gear[entry.instanceId]
			if not item or character.inventory[entry.slotId] == nil then return nil end
			-- cjson decodes a JSON null characterId to a userdata, so only a string names an owner.
			if type(item.characterId) == "string" and item.characterId ~= id then return nil end
			if type(item.slots) == "table" then
				local fits = false
				for _, slot in ipairs(item.slots) do fits = fits or slot == entry.slotId end
				if not fits then return nil end
			end
			changes[entry.slotId] = entry.instanceId
		end
		return function(draft)
			local saved = section(draft, "characters", id)
			saved.inventory = saved.inventory or {}
			for slot, gear_id in pairs(changes) do saved.inventory[slot] = gear_id end
		end
	end
	-- characters.lua:171-176,327-377 PUT <characters>/<char>/data/vocation {data={talents,expertise}},
	-- queued and merged. Packed strings stay opaque; the server's point validation is not reproduced.
	local function talents(id, body)
		local values = type(body) == "table" and body.data
		if type(values) ~= "table" or next(values) == nil then return nil end
		for field, packed in pairs(values) do
			if (field ~= "talents" and field ~= "expertise") or type(packed) ~= "string" then return nil end
		end
		return function(draft)
			local saved = section(draft, "characters", id)
			saved.vocation = saved.vocation or {}
			for field, packed in pairs(values) do saved.vocation[field] = packed end
		end
	end
	-- characters.lua:205-217 PUT <characters>/<char>/data/narrative|events {data={[name]="true"|"false"}}
	-- and narrative|stories {data={[name]=chapter_id}}. Events are saved as the captured booleans.
	local function narrative(id, kind, body)
		if data["character_narrative." .. id] == nil then return nil end
		local values = type(body) == "table" and body.data
		if type(values) ~= "table" or next(values) == nil then return nil end
		local changes = {}
		for key, value in pairs(values) do
			if type(key) ~= "string" then return nil end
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
			for key, value in pairs(changes) do saved[kind][key] = value end
		end
	end
	-- backend_utilities.lua:237-283 prefixes /data/<account>/characters to these paths.
	local character_prefix = "/data/" .. account .. "/characters/"
	local function write(method, path, body)
		if method ~= "PUT" or type(path) ~= "string" or path:sub(1, #character_prefix) ~= character_prefix then
			return nil
		end
		local id, rest = path:sub(#character_prefix + 1):match("^(" .. UUID .. ")(/.*)$")
		if not id or not operatives[id] then return nil end
		if rest == "/inventory/" then return equip(id, body) end
		if rest == "/data/vocation" then return talents(id, body) end
		if rest == "/data/narrative|events" then return narrative(id, "events", body) end
		if rest == "/data/narrative|stories" then return narrative(id, "stories", body) end
	end

	local function request(path, options, url)
		local method = options and options.method
		if method == nil then method = "GET" end
		if type(method) ~= "string" then method = "<invalid-method>" end
		if method ~= "GET" then
			local mutate = not url and store.enabled and write(method, path, options.body)
			if not mutate then return denied(method, path) end
			return save("REQUEST " .. method .. " " .. Router.display_path(path), mutate, { status = 200, body = {} })
		end
		local key = Router.normalize(path, url)
		local wrong_id = false
		if not url and type(path) == "string" then
			for id in path:match("^[^?]*"):gmatch(UUID) do
				if id ~= account and not captured[id] then wrong_id = true end
			end
		end
		-- A request naming an operative only reaches that operative's entry, never an unkeyed route.
		local owner
		if not url then owner = Router.character_id(path) end
		local route = key and owner ~= false
			and (url and "url " or "title ") .. "GET " .. (owner and ("character=" .. owner .. " ") or "") .. key
		local response = route and routes[route]
		if wrong_id or not response or (url and path ~= catalogue_url) then
			return denied(method, path)
		end
		log("REQUEST GET " .. Router.display_path(key) .. " served state=" .. select(1, caller_state()))
		local served = copy(response)
		overlay(route_names[route], served.body)
		return Promise.resolved(served)
	end

	local rewarded = setmetatable({}, { __mode = "k" })
	log("DATA manifest_sha256=" .. manifest.manifest_sha256 .. " capture_sha256=" .. manifest.capture_sha256)
	return {
		authentication = function()
			local auth = copy(data.authentication)
			auth.vivox_token = nil -- Chat is disabled; redacted credentials must not be replayed.
			return auth
		end,
		account_id = account,
		title_request = function(_, path, options) return request(path, options, false) end,
		url_request = function(_, path, options) return request(path, options, true) end,
		-- account.lua:38-42,108-117: selection is a PUT whose response is discarded. Any captured
		-- operative is accepted; account/data/core reflects it afterwards.
		select_character = function(_, character_id)
			if not captured[character_id] then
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
			return save("SELECT operative index=" .. operative_index[character_id],
				function(draft) draft.selected_character = character_id end, nil)
		end,
		-- FullSolo's reward rule (local-save-design §4), called once per finished mission with the
		-- game mode as `mission`; materials = { plasteel = n, diamantine = n } as the tactical overlay
		-- counts them. A repeated call for the same mission grants nothing; mission_seq counts grants.
		mission_complete = function(mission, result, challenge, materials)
			if rewarded[mission] then
				log("REWARD skipped (already applied)")
				return
			end
			rewarded[mission] = true
			if not store.enabled then
				log("REWARD skipped (save disabled)")
				return
			end
			if result ~= "won" then
				log("REWARD none result=" .. tostring(result))
				return
			end
			local level = math.min(math.max(math.floor(challenge), 1), #REWARD_CREDITS)
			local id = selection()
			local xp = REWARD_XP[level]
			local amounts = { credits = REWARD_CREDITS[level], plasteel = materials.plasteel, diamantine = materials.diamantine }
			local granted
			local ok = store:commit(function(draft)
				granted = { credits = 0, plasteel = 0, diamantine = 0 }
				draft.mission_seq = (draft.mission_seq or 0) + 1
				for currency, amount in pairs(amounts) do
					-- The wallet the capture holds the currency in: the operative's, else the account's
					-- (store_service.lua:366 combines both).
					local owner = captured_wallet(data, id, currency) and id
						or captured_wallet(data, account, currency) and account
					if owner and amount > 0 then
						local wallet = captured_wallet(data, owner, currency)
						local saved = section(draft, "wallets", owner)[currency] or {}
						local transaction = saved.lastTransactionId or wallet.lastTransactionId
						draft.wallets[owner][currency] = {
							amount = (saved.amount or wallet.balance.amount) + amount,
							lastTransactionId = type(transaction) == "number" and transaction + 1 or nil,
						}
						granted[currency] = amount
					end
				end
				local progression = section(draft, "progression", id)
				progression.currentXp = (progression.currentXp or captured_xp[id] or 0) + xp
			end)
			if not ok then
				log("REWARD failed (save write failed)")
				return
			end
			log("REWARD won challenge=" .. tostring(challenge) .. " credits=+" .. granted.credits .. " xp=+" .. xp
				.. " plasteel=+" .. granted.plasteel .. " diamantine=+" .. granted.diamantine)
		end,
	}
end

function Router.install(backend, router)
	backend.title_request = router.title_request
	backend.url_request = router.url_request
end

return Router

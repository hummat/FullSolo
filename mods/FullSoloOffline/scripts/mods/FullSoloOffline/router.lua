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
				-- ProfileUtils.character_to_profile reads these directly (profile_utils.lua:664-677).
				for field, expected in pairs({ name = "string", gender = "string", selected_voice = "string",
					character_height = "number", lore = "table" }) do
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
				if character.narrative ~= nil then require_type(character.narrative, "table", pointer .. "/narrative") end
			end
		end
	end
	require_type(selected, "table", "characters/selected")
	-- The selected operative's narrative is required; other operatives' entries are optional.
	local narrative = "character_narrative." .. tostring(data.selected_character)
	require_type(data[narrative], "table", "character_narrative/selected")
	require_type(files[narrative .. ".json"], "table", "manifest/files/character_narrative/selected")
	for name, value in pairs(data) do
		-- characters.lua:382-385 reads body.data of GET .../data/narrative|events as well.
		if name:match("^character_narrative%." .. UUID .. "$") or name:match("^character_narrative_events%." .. UUID .. "$") then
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
	-- Optional entries: present in the manifest -> loaded and served by their captured request;
	-- absent -> their GETs stay denied. campaigns is GET /data/campaigns (mission_board.lua:225-234);
	-- experience_table_<type> is GET /data/experience-table/<type> (progression.lua:12-16).
	-- Weapon mastery and penance tracks (tracks.lua:18-52,98-104): mastery_tracks is
	-- GET /tracks/category/mastery, track_states GET /data/<account>/trackstate, and per track
	-- track_<id> GET /tracks/<id> and track_state_<id> GET /data/<account>/trackstate/<id>?errorOnEmpty=false.
	local optional = {
		["account_wallets.json"] = true, ["campaigns.json"] = true,
		["experience_table_character.json"] = true, ["experience_table_account.json"] = true,
		["mastery_tracks.json"] = true, ["track_states.json"] = true,
	}
	if type(manifest) == "table" and type(manifest.files) == "table" then
		for filename in pairs(manifest.files) do
			local name = filename:match("^(gear_page_%x+)%.json$")
				or filename:match("^([%w_%-]+%." .. UUID .. ")%.json$")
				or filename:match("^(track_" .. UUID .. ")%.json$")
				or filename:match("^(track_state_" .. UUID .. ")%.json$")
				or optional[filename] and filename:match("^(.-)%.json$")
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

-- The served character level curve, body.levelCurve of GET /data/experience-table/character
-- (progression.lua:12-16; progression_manager.lua:194-203 takes max_level = #curve). It is cumulative:
-- curve[L] is the total XP at which level L starts (end_view.lua:1227-1237 counts the entries the
-- total reaches; end_player_view.lua:759-784 shows curve[L]..curve[L+1] as the level's bar).
-- curve[1] == 0 is FullSolo's requirement: a missing entry is level 1 with no XP. The curve must
-- reproduce every captured character entry, else it is not used. Returns the curve, or nil and a
-- reason without ids. `data` must already pass Router.validate.
local function level_curve(data)
	local body = data.experience_table_character
	if body == nil then return nil, "curve not captured" end
	local curve = type(body) == "table" and body.levelCurve
	if type(curve) ~= "table" or #curve == 0 or curve[1] ~= 0 then return nil, "curve malformed" end
	local count = 0
	for _ in pairs(curve) do count = count + 1 end
	if count ~= #curve then return nil, "curve malformed" end
	for level, xp in ipairs(curve) do
		if not natural(xp) or (level > 1 and xp < curve[level - 1]) then return nil, "curve malformed" end
	end
	-- Captured entries: currentXpInLevel counts from curve[currentLevel]; neededXpForNextLevel is the
	-- rest to curve[currentLevel + 1] (inventory_background_view.lua:588-592), -1 at the maximum
	-- (progression_manager.lua:941-943) and 0 while a level-up is pending (progression_manager.lua:932-939).
	for _, entry in ipairs(data.progression.progressionInfo) do
		if type(entry) == "table" and entry.type == "character" then
			local level, xp = entry.currentLevel, entry.currentXp
			if not natural(level) or curve[level] == nil or not natural(xp) or type(entry.currentXpInLevel) ~= "number"
				or xp - entry.currentXpInLevel ~= curve[level]
				or entry.neededXpForNextLevel ~= (curve[level + 1] and curve[level + 1] - xp or -1) then
				return nil, "curve inconsistent with captured progression"
			end
		end
	end
	return curve
end

-- The highest level whose curve entry the total reaches, capped at the curve's last level.
local function level_of(curve, xp)
	local level = 1
	while curve[level + 1] and curve[level + 1] <= xp do level = level + 1 end
	return level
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

-- Offers FullSolo can sell: personal offers of captured credits_store_<archetype> and
-- marks_store_<archetype> storefronts (store.lua:36-62,120-146 fetch them with personal=true) whose
-- description is a pre-rolled item (gearId, master id, overrides) the catalogue knows with slots.
-- random-item and cosmetics offers are rolled or granted by the server and stay out of this index;
-- the armoury's random-item offers are sold through armoury_purchase in Router.new.
-- Offer ids and gear ids occurring more than once are dropped. Returns offers by offerId
-- ({offer, storefront, operative}) and offer ids by gearId.
local function index_offers(data)
	local offers, by_gear, offer_count, gear_count = {}, {}, {}, {}
	for name, body in pairs(data) do
		local store_name, operative = name:match("^storefront_([%w_]+)%.(" .. UUID .. ")$")
		if store_name and (store_name:match("^credits_store_%a+$") or store_name:match("^marks_store_%a+$"))
			and type(body) == "table" and body.name == store_name and type(body.personal) == "table" then
			for _, offer in ipairs(body.personal) do
				local description = type(offer) == "table" and offer.description
				local price = type(offer) == "table" and type(offer.price) == "table" and offer.price.amount
				local master = type(description) == "table" and type(description.id) == "string"
					and data.master_items_download[description.id]
				if type(description) == "table" and type(offer.offerId) == "string" and offer.state == "active"
					and type(description.gearId) == "string" and description.id ~= "random-item"
					and type(description.overrides) == "table" and type(master) == "table" and type(master.slots) == "table"
					and type(price) == "table" and type(price.type) == "string" and natural(price.amount) then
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
		if offer_count[offer_id] > 1 or gear_count[gear_id] > 1 then offers[offer_id] = nil end
	end
	for gear_id, offer_id in pairs(by_gear) do
		if not offers[offer_id] then by_gear[gear_id] = nil end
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
				if type(description) == "table" and description.gearId ~= nil then gear_ids[description.gearId] = true end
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
	return type(description) == "table" and state.purchased_offers ~= nil
		and state.purchased_offers[offer.offerId] == true
		and state.gear_added ~= nil and state.gear_added[description.gearId] ~= nil
end

local state_fields = {
	selected_character = true, characters = true, progression = true, wallets = true, narrative = true,
	mission_seq = true, purchased_offers = true, gear_added = true, created = true,
}

-- Operatives created offline (save field `created`, issue #5) by id, and their gear by uuid.
local function index_created(state)
	local characters, gear = {}, {}
	for id, entry in pairs(type(state.created) == "table" and state.created or {}) do
		characters[id] = entry.character
		for uuid, item in pairs(entry.gear) do gear[uuid] = item end
	end
	return characters, gear
end

-- Local save deltas may name captured or created operatives, captured, purchased or created gear
-- and captured wallets. Purchased offer ids and gear no current offer names are history from an
-- earlier store rotation. Problems never carry ids. `data` must already pass Router.validate.
-- `creation` is creation.lua's object; without it a save holding created operatives is refused.
function Router.validate_state(data, state, creation)
	if type(state) ~= "table" then return false, "state wrong-type" end
	for key in pairs(state) do
		if not state_fields[key] then return false, "state unknown-field" end
	end
	local operatives = index_operatives(data)
	local gear = index_gear(data)
	local offers, offer_by_gear = index_offers(data)
	local offered = offered_gear(data)
	local account = data.authentication.sub
	local purchased = type(state.purchased_offers) == "table" and state.purchased_offers or {}
	local added = type(state.gear_added) == "table" and state.gear_added or {}
	-- Each created entry passes creation.check; its id and gear uuids name nothing captured, purchased,
	-- sellable or created elsewhere.
	if state.created ~= nil then
		if not creation then return false, "created unavailable" end
		local seen = {}
		local function taken(id)
			return id == account or operatives[id] or gear[id] or added[id] or offer_by_gear[id] or seen[id]
		end
		local ok, problem = check_map(state.created, function(id, entry)
			if not id:match("^" .. UUID .. "$") then return false, "wrong-id" end
			if taken(id) then return false, "taken-id" end
			seen[id] = true
			local valid, issue = creation.check(id, entry, data.master_items_download)
			if not valid then return false, issue end
			for uuid in pairs(entry.gear) do
				if taken(uuid) or state.created[uuid] then return false, "taken-id" end
				seen[uuid] = true
			end
			return true
		end)
		if not ok then return false, "created " .. problem end
	end
	local created, created_gear = index_created(state)
	local function operative(id) return operatives[id] or created[id] end
	if state.selected_character ~= nil and not operative(state.selected_character) then
		return false, "selected_character unknown-operative"
	end
	if state.mission_seq ~= nil and not natural(state.mission_seq) then return false, "mission_seq not-natural" end
	local checks = {
		characters = function(id, entry)
			local character = operative(id)
			if not character then return false, "unknown-operative" end
			return check_map(entry, function(field, value)
				if field == "inventory" then
					-- The item must fit the slot; the operative need not have held the slot before.
					return check_map(value, function(slot, gear_id)
						local item = gear[gear_id] or added[gear_id] or created_gear[gear_id]
						if not item then return false, "unknown-gear" end
						local fits = false
						for _, name in ipairs(type(item.slots) == "table" and item.slots or {}) do fits = fits or name == slot end
						if not fits then return false, "wrong-slot" end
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
			if not operative(id) then return false, "unknown-operative" end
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
			-- Only operatives whose narrative is captured or created empty, so the merged read can be served.
			if not created[id] and (not operatives[id] or data["character_narrative." .. id] == nil) then
				return false, "unknown-operative"
			end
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
		-- Any id: one no current store names is a purchase from an earlier rotation. Ownership of a
		-- current offer also needs its gear (owns).
		purchased_offers = function(_, value)
			if value ~= true then return false, "wrong-type" end
			return true
		end,
		-- Purchased gear as the gear pages serve it (gear.lua:10-34 keys it by uuid), never captured.
		-- Gear of a current offer is that purchased offer's gearId. Gear no current offer names was
		-- bought in an earlier rotation: it must name a known operative and catalogue item.
		gear_added = function(uuid, item)
			if gear[uuid] then return false, "captured-gear" end
			local offer_id = offer_by_gear[uuid]
			if offer_id and purchased[offer_id] ~= true or not offer_id and offered[uuid] then
				return false, "unpurchased-gear"
			end
			if type(item) ~= "table" then return false, "wrong-type" end
			for field in pairs(item) do
				if field ~= "characterId" and field ~= "slots" and field ~= "masterDataInstance" then
					return false, "unknown-field"
				end
			end
			local owner = offer_id and offers[offer_id].operative or operative(item.characterId) and item.characterId
			if not owner or item.characterId ~= owner then return false, "wrong-operative" end
			local slots, count = item.slots, 0
			if type(slots) ~= "table" or #slots == 0 then return false, "slots wrong-type" end
			for _, slot in pairs(slots) do
				if type(slot) ~= "string" then return false, "slots wrong-type" end
				count = count + 1
			end
			if count ~= #slots then return false, "slots wrong-type" end
			local master = item.masterDataInstance
			if type(master) ~= "table" or type(master.overrides) ~= "table" or type(master.id) ~= "string"
				or type(data.master_items_download[master.id]) ~= "table"
				or offer_id and master.id ~= offers[offer_id].offer.description.id then
				return false, "wrong-master"
			end
			for field in pairs(master) do
				if field ~= "id" and field ~= "overrides" then return false, "unknown-field" end
			end
			return true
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

-- FullSolo's own end-of-mission amounts for challenge 1-5, not the server's: its formula is unknown.
-- Challenges 2-5 take the median credits and xp the online mission board offered at that challenge
-- (tools/records.py summary over the first record, 188 missions; mission_board.lua:7-17). The board
-- offered no challenge 1 mission, so challenge 1 repeats challenge 2.
local REWARD_CREDITS = { 4180, 4180, 7440, 14820, 19950 }
local REWARD_XP = { 2000, 2000, 3100, 4250, 5450 }

local function section(state, name, id)
	state[name] = state[name] or {}
	state[name][id] = state[name][id] or {}
	return state[name][id]
end

-- store: the save.lua contract (enabled, state, commit). A disabled store denies every write except
-- the in-memory selection. creation: creation.lua's object, or nil to deny operative creation.
-- stores: stores.lua's object, or nil to deny created operatives' stores and armoury purchases.
function Router.new(data, manifest, Promise, log, caller_state, store, creation, stores)
	local valid, errors, _, captured = Router.validate(data, manifest)
	if not valid then
		for _, issue in ipairs(errors) do log("DATA refused " .. issue) end
		return nil
	end
	local account = data.authentication.sub
	local operatives, operative_index = index_operatives(data)
	local gear = index_gear(data)
	local offers, offer_gear = index_offers(data)
	-- Purchased gear joins the captured page without a next link (gear.lua:22-32 reads all pages).
	local last_gear_page
	for name, body in pairs(data) do
		if name:match("^gear_page_%x+$") and not (type(body._links) == "table" and type(body._links.next) == "table") then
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
	local function created_entries() return store.state.created or {} end
	local function created(id)
		local entry = created_entries()[id]
		return entry and entry.character
	end
	local function operative(id) return operatives[id] or created(id) end
	local function created_ids()
		local ids = {}
		for id in pairs(created_entries()) do ids[#ids + 1] = id end
		table.sort(ids)
		return ids
	end
	-- Logs name operatives by their place in the served list (created ones follow the captured ones).
	local function index_of(id)
		if operative_index[id] then return operative_index[id] end
		for index, other in ipairs(created_ids()) do
			if other == id then return #data.characters.characters + index end
		end
	end
	local function gear_item(uuid)
		local added = store.state.gear_added
		if gear[uuid] or (added and added[uuid]) then return gear[uuid] or added[uuid] end
		for _, entry in pairs(created_entries()) do
			if entry.gear[uuid] then return entry.gear[uuid] end
		end
	end
	-- FullSolo's creation template: the first captured operative without a progression entry (a new
	-- one, profile_utils.lua:80-82) whose access, difficulty and journey-skip GETs (mission_board.lua:
	-- 241-292) were captured. A created operative is served these bodies and gets the template's
	-- server-filled cosmetics (creation.lua). Without a template, creation is denied.
	local template_inventory, template_routes, template_access
	for _, character in ipairs(data.characters.characters) do
		local id = character.id
		local prefix = character_prefix .. id
		local found, count = {}, 0
		for _, name in ipairs(template_inventory == nil and not progressed[id] and { "character_access",
			"character_difficulty", "character_journey_skip" } or {}) do
			local source, body = manifest.files[name .. "." .. id .. ".json"], data[name .. "." .. id]
			local path = type(source) == "table" and source.request_path
			if type(body) == "table" and type(path) == "string" and path:sub(1, #prefix) == prefix then
				local served = copy(body)
				served._links = nil -- Names the template; the client reads only the payload (mission_board.lua:247,262,290).
				found[path:sub(#prefix + 1)] = { status = source.envelope.status, response_time = source.envelope.response_time, body = served }
				count = count + 1
				if name == "character_access" then template_access = served.access end
			end
		end
		if count == 3 then
			template_routes, template_inventory = found, {}
			for slot, uuid in pairs(character.inventory) do
				if gear[uuid] then template_inventory[slot] = gear[uuid].masterDataInstance.id end
			end
		end
	end
	-- The record's access list after the journey skip marks the player-journey campaign completed
	-- (before it, not). Only such a template makes the skip POST a no-op for a created operative.
	local journey_skipped = false
	for _, entry in ipairs(template_inventory and type(template_access) == "table" and template_access or {}) do
		if type(entry) == "table" and entry.type == "campaign" and entry.key == "player-journey" and entry.completed == true then
			journey_skipped = true
		end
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
		local level = level_of(curve, xp)
		if level < (entry.currentLevel or 1) then return false end
		entry.currentLevel = level
		entry.currentXp = xp
		entry.currentXpInLevel = xp - curve[level]
		entry.neededXpForNextLevel = curve[level + 1] and curve[level + 1] - xp or -1
		entry.eligibleForLevel = false
		entry.talentPoints = math.max(tonumber(entry.talentPoints) or 0, level)
		return true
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
	-- Track ids the dataset holds (Router.load track_<id>, track_state_<id>). Their requests name
	-- no operative and are the same for every one, created operatives included.
	local tracks = {}
	for name in pairs(data) do
		local id = name:match("^track_(" .. UUID .. ")$") or name:match("^track_state_(" .. UUID .. ")$")
		if id then tracks[id] = true end
	end
	local first_denial = true
	local function denied(method, path, reason)
		local state, caller = caller_state()
		local safe = Router.display_path(path)
		log("REQUEST " .. method .. " " .. safe .. " denied " .. (reason and "(" .. reason .. ") " or "") .. "state=" .. state)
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
			log("SERVE core selected_index=" .. index_of(id))
		elseif name == "characters" then
			-- profiles_service.lua:27-75 builds each profile from inventory and vocation. Created
			-- operatives follow the captured ones, without vocation until a talent write.
			for _, id in ipairs(created_ids()) do body.characters[#body.characters + 1] = copy(created(id)) end
			for _, character in ipairs(body.characters) do
				local saved = state.characters and state.characters[character.id]
				if saved then
					for slot, gear_id in pairs(saved.inventory or {}) do character.inventory[slot] = gear_id end
					if saved.vocation then
						character.vocation = character.vocation or {}
						for field, packed in pairs(saved.vocation) do character.vocation[field] = packed end
					end
				end
			end
		elseif name == "progression" then
			-- progression.lua:43-58. With a curve a saved total re-derives the level; without one
			-- currentXpInLevel moves with currentXp and the captured level stays.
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
			for _, character in ipairs(data.characters.characters) do ids[#ids + 1] = character.id end
			for _, id in ipairs(created_ids()) do ids[#ids + 1] = id end
			for _, id in ipairs(curve and state.progression and ids or {}) do
				local saved = state.progression[id]
				if saved and saved.currentXp and not listed[id] then
					local entry = { id = id, type = "character", specializationTalentPoints = 0,
						expertisePoints = 0, unclaimedRewards = {} }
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
					if entry.lastTransactionId ~= nil then wallet.lastTransactionId = entry.lastTransactionId end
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
		elseif name:match("^storefront_") then
			-- vendor_view_base.lua:749,774: a bought offer shows as state "owned".
			for _, offer in ipairs(type(body.personal) == "table" and body.personal or {}) do
				if owns(state, offer) then offer.state = "owned" end
			end
		elseif name == last_gear_page and (state.gear_added or state.created) then
			-- Created gear joins purchased gear, as the record's pages served it after creation.
			local items, uuids = {}, {}
			for uuid, item in pairs(state.gear_added or {}) do items[uuid] = item end
			for _, entry in pairs(created_entries()) do
				for uuid, item in pairs(entry.gear) do items[uuid] = item end
			end
			for uuid in pairs(items) do uuids[#uuids + 1] = uuid end
			table.sort(uuids)
			for _, uuid in ipairs(uuids) do
				local item = copy(items[uuid])
				item.uuid = uuid
				body._embedded.items[#body._embedded.items + 1] = item
			end
		end
	end
	-- The operative's level as served: its progression entry after saved XP, else level 1
	-- (profile_utils.lua:80-82 reads a missing entry as level 1).
	local function operative_level(id)
		local body = copy(data.progression)
		overlay("progression", body)
		for _, entry in ipairs(body.progressionInfo) do
			if type(entry) == "table" and entry.id == id and entry.type == "character" and natural(entry.currentLevel) then
				return math.max(entry.currentLevel, 1)
			end
		end
		return 1
	end
	-- A created operative's stores (stores.lua): its generated credits store, and the armoury of the
	-- first captured operative of its archetype re-priced for its level. Nil and a reason without ids.
	local function generated_store(id)
		if not stores then return nil, "stores unavailable" end
		return stores.credits_store(data.master_items_download, created(id), operative_level(id))
	end
	local function created_armoury(id)
		if not stores then return nil, "stores unavailable" end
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
	-- store.lua:185-206 GET /store/storefront/<name>?accountId&characterId[&personal=true]: the credits
	-- store with personal=true (store.lua:60-62), the armoury without (store.lua:32-34). Marks and
	-- cosmetics stores of created operatives stay denied.
	local function created_storefront(id, name, path)
		local archetype = created(id).archetype
		local personal = name == "credits_store_" .. archetype
		if not personal and name ~= "credits_store_bespoke_weapons_" .. archetype then return nil, "created operative" end
		local self_href = "/store/storefront/" .. name .. "?accountId=" .. account .. "&characterId=" .. id
			.. (personal and "&personal=true" or "")
		if Router.normalize(path, false) ~= Router.normalize(self_href, false) then return nil, "created operative" end
		local body, problem
		if personal then body, problem = generated_store(id) else body, problem = created_armoury(id) end
		if not body then return nil, problem end
		body._links = { self = { href = self_href }, config = { href = "/store/storefront/" .. name .. "/config" } }
		-- vendor_view_base.lua:749,774: a bought offer shows as state "owned".
		for _, offer in ipairs(type(body.personal) == "table" and body.personal or {}) do
			if owns(store.state, offer) then offer.state = "owned" end
		end
		if personal then log("STORE credits generated level=" .. operative_level(id) .. " offers=" .. #body.personal) end
		return body
	end

	-- Write side (local-save-design §3). Each handler checks the request and returns the delta to
	-- commit, or nil to deny it.
	-- characters.lua:32-55 PUT <characters>/<char>/inventory/ [{instanceId,slotId}] or [{masterId,slotId}].
	-- How the server stores master-only slots is unknown, so masterId entries are denied. The item's
	-- slots name where it may go; the slot need not be filled yet (a created operative has no curio or
	-- clothing slots until one is equipped, inventory_background_view.lua:887-943 equips into empty ones).
	local function equip(id, body)
		if type(body) ~= "table" or #body == 0 then return nil end
		local changes, count = {}, 0
		for _ in pairs(body) do count = count + 1 end
		if count ~= #body then return nil end
		for _, entry in ipairs(body) do
			if type(entry) ~= "table" or entry.masterId ~= nil or type(entry.instanceId) ~= "string"
				or type(entry.slotId) ~= "string" then
				return nil
			end
			local item = gear_item(entry.instanceId)
			if not item or type(item.slots) ~= "table" then return nil end
			-- cjson decodes a JSON null characterId to a userdata, so only a string names an owner.
			if type(item.characterId) == "string" and item.characterId ~= id then return nil end
			local fits = false
			for _, slot in ipairs(item.slots) do fits = fits or slot == entry.slotId end
			if not fits then return nil end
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
		if data["character_narrative." .. id] == nil and not created(id) then return nil end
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
	local function write(method, path, body)
		if method ~= "PUT" or type(path) ~= "string" or path:sub(1, #character_prefix) ~= character_prefix then
			return nil
		end
		local id, rest = path:sub(#character_prefix + 1):match("^(" .. UUID .. ")(/.*)$")
		if not id or not operative(id) then return nil end
		if rest == "/inventory/" then return equip(id, body) end
		if rest == "/data/vocation" then return talents(id, body) end
		if rest == "/data/narrative|events" then return narrative(id, "events", body) end
		if rest == "/data/narrative|stories" then return narrative(id, "stories", body) end
	end
	-- An id or uuid already naming the account, an operative, gear or a sellable offer's gear.
	local function taken(id)
		if id == account or operative(id) or gear_item(id) or offer_gear[id] then return true end
		for _, entry in pairs(created_entries()) do
			if entry.gear[id] then return true end
		end
		return false
	end
	-- offer.lua:54-94, store_service.lua:288-307: POST /store/<account>/wallets/<owner>/purchases
	-- {storeName, catalogId, priceId | offerId, characterId, latestTransactionId, ownedSkus}. Credits
	-- and marks are combined_wallets entries (store_service.lua:366-381), account wallets first, so the
	-- owner is the account. Sold: index_offers offers of captured operatives and the generated credits
	-- store of created ones (the item is the offer's description), and armoury weapons (built here).
	-- Each returns the delta and the response, or nil and a reason without ids.
	local purchase_path = "/store/" .. account .. "/wallets/" .. account .. "/purchases"
	-- The account wallet's debit, or nil and a reason. offer.lua:73,82-83: the client sends its cached
	-- lastTransactionId and then debits that wallet.
	local function debit(body, price)
		local wallet = captured_wallet(data, account, price.type)
		if not wallet then return nil, "uncaptured wallet" end
		local state = store.state
		local saved = state.wallets and state.wallets[account] and state.wallets[account][price.type] or {}
		local balance = saved.amount or wallet.balance.amount
		local transaction = saved.lastTransactionId or wallet.lastTransactionId
		if not natural(transaction) or body.latestTransactionId ~= transaction then return nil, "stale transaction" end
		if balance < price.amount then return nil, "insufficient balance" end
		return function(draft)
			section(draft, "wallets", account)[price.type] = {
				amount = balance - price.amount, lastTransactionId = transaction + 1,
			}
		end
	end
	local function personal_purchase(id, body)
		local offer_id, name = body.offerId, body.storeName
		if body.priceId ~= nil or type(offer_id) ~= "string" then return nil, "not a personal offer" end
		if type(name) ~= "string" or not (name:match("^credits_store_%a+$") or name:match("^marks_store_%a+$")) then
			return nil, "store not sold locally"
		end
		local offer
		if created(id) then
			if name ~= "credits_store_" .. created(id).archetype then return nil, "store not sold locally" end
			local storefront, problem = generated_store(id)
			if not storefront then return nil, problem end
			if storefront.catalog.id ~= body.catalogId then return nil, "catalog mismatch" end
			for _, entry in ipairs(storefront.personal) do
				if entry.offerId == offer_id then offer = entry end
			end
			if not offer then return nil, "unknown offer" end
		else
			local storefront = data["storefront_" .. name .. "." .. id]
			if type(storefront) ~= "table" or storefront.name ~= name then return nil, "uncaptured store" end
			if type(storefront.catalog) ~= "table" or storefront.catalog.id ~= body.catalogId then
				return nil, "catalog mismatch"
			end
			local entry = offers[offer_id]
			if not entry or entry.storefront ~= storefront then
				for _, other in ipairs(type(storefront.personal) == "table" and storefront.personal or {}) do
					if type(other) == "table" and other.offerId == offer_id then return nil, "offer not sold locally" end
				end
				return nil, "unknown offer"
			end
			offer = entry.offer
		end
		if not last_gear_page then return nil, "no last gear page" end
		local state = store.state
		local description, price = offer.description, offer.price.amount
		if owns(state, offer) then return nil, "already purchased" end
		local gear_id = description.gearId
		if gear[gear_id] or (state.gear_added and state.gear_added[gear_id]) or created(id) and taken(gear_id) then
			return nil, "gear exists"
		end
		local charge, problem = debit(body, price)
		if not charge then return nil, problem end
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
		if not stores then return nil, "store not sold locally" end
		if body.offerId ~= nil or type(price_id) ~= "string" then return nil, "not a public offer" end
		local storefront, problem
		if created(id) then
			storefront, problem = created_armoury(id)
		else
			storefront = data["storefront_" .. name .. "." .. id]
		end
		if type(storefront) ~= "table" or storefront.name ~= name or type(storefront.public) ~= "table" then
			return nil, problem or "uncaptured store"
		end
		if type(storefront.catalog) ~= "table" or storefront.catalog.id ~= body.catalogId then return nil, "catalog mismatch" end
		local offer
		for _, entry in ipairs(storefront.public) do
			if type(entry) == "table" and type(entry.price) == "table" and entry.price.id == price_id then offer = entry end
		end
		if not offer then return nil, "unknown offer" end
		local description, price = offer.description, offer.price.amount
		local master_id = type(description) == "table" and type(description.lootChoices) == "table" and description.lootChoices[1]
		local master = type(master_id) == "string" and data.master_items_download[master_id]
		if offer.state ~= "active" or type(offer.sku) ~= "table" or offer.sku.category ~= "item_instance"
			or type(master) ~= "table" or type(master.slots) ~= "table" or type(price) ~= "table"
			or type(price.type) ~= "string" or not natural(price.amount) then
			return nil, "offer not sold locally"
		end
		-- The view shows only unlock-list weapons and disables buying below the unlock level
		-- (credits_goods_vendor_view.lua:214-243,428).
		local unlock_level = stores.unlock_level(operative(id).archetype, master_id)
		if not unlock_level then return nil, "weapon not in unlock list" end
		local level = operative_level(id)
		if level < unlock_level then return nil, "level too low" end
		if not last_gear_page then return nil, "no last gear page" end
		local charge, refusal = debit(body, price)
		if not charge then return nil, refusal end
		local uuid = stores.new_id()
		if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") or taken(uuid) then return nil, "id unavailable" end
		local overrides, issue = stores.built_weapon(data.master_items_download, master_id, level, uuid)
		if not overrides then return nil, issue end
		local item = { characterId = id, slots = copy(master.slots), masterDataInstance = { id = master_id, overrides = overrides } }
		local bought = copy(item)
		bought.gearId, bought.uuid = uuid, uuid
		return function(draft)
			charge(draft)
			draft.gear_added = draft.gear_added or {}
			draft.gear_added[uuid] = copy(item)
		end, { status = 200, body = { amount = copy(price), offer = copy(offer), items = { bought } } }
	end
	local function purchase(body)
		if not store.enabled then return nil, "save disabled" end
		if type(body) ~= "table" then return nil, "malformed body" end
		local id = body.characterId
		local character = type(id) == "string" and operative(id)
		if not character then return nil, "unknown operative" end
		if body.storeName == "credits_store_bespoke_weapons_" .. character.archetype then return armoury_purchase(id, body) end
		return personal_purchase(id, body)
	end

	-- characters.lua:87-108 POST /data/<account>/characters {newCharacter}; the client needs
	-- body.character.id back. The record answered { character, characterId }. Returns the delta
	-- and the response, or nil and a reason without ids.
	local characters_path = "/data/" .. account .. "/characters"
	local function create(body)
		if not store.enabled then return nil, "save disabled" end
		if not creation then return nil, "creation unavailable" end
		if not template_inventory then return nil, "no creation template" end
		if type(body) ~= "table" or type(body.newCharacter) ~= "table" or next(body, next(body)) ~= nil then
			return nil, "malformed body"
		end
		-- state_title.lua:664 and main_menu_view.lua:452-456: account characterSlots caps the operatives.
		local slots = type(data.account) == "table" and data.account.characterSlots
		if not natural(slots) or #data.characters.characters + #created_ids() >= slots then return nil, "no free slot" end
		local owned = {}
		for _, item in pairs(gear) do owned[item.masterDataInstance.id] = true end
		local entry, problem = creation.build(body.newCharacter, {
			catalogue = data.master_items_download, template = template_inventory, taken = taken,
			owned = function(master_id) return owned[master_id] == true end,
			owned_archetype = function(name)
				for _, character in ipairs(data.characters.characters) do
					if character.archetype == name then return true end
				end
				return false
			end,
		})
		if not entry then return nil, problem end
		local id = entry.character.id
		return function(draft)
			draft.created = draft.created or {}
			draft.created[id] = copy(entry)
		end, { status = 200, body = { character = copy(entry.character), characterId = id } }
	end
	-- characters.lua:402-419 GET /data/characters/name/<url-encoded>/check?archetype=<name>, read as
	-- body.permitted (character_appearance_view.lua:1838-1851). The companion name check sends
	-- ?nameType=comp alone (profiles_service.lua:234-235); other nameType values are denied.
	local function check_name(path)
		local encoded, archetype = path:match("^/data/characters/name/([^/?]+)/check%?archetype=([%w_]+)$")
		local companion_encoded = not encoded and path:match("^/data/characters/name/([^/?]+)/check%?nameType=comp$")
		local name = creation and creation.decode_name(encoded or companion_encoded)
		if not name then return nil, "unsupported name check" end
		local permitted, problem
		if encoded then
			permitted, problem = creation.name_permitted(name, archetype)
		else
			permitted, problem = creation.companion_name_permitted(name)
		end
		if permitted == nil then return nil, problem end
		return { status = 200, body = { permitted = permitted } }
	end
	-- Per-operative GETs of a created operative: the creation template's access, difficulty and
	-- journey skip; narrative and narrative|events empty as the record served them after creation,
	-- plus saved deltas; character wallets empty as the record served them (wallet.lua:14-20).
	local function created_route(id, path)
		local rest = path:sub(#character_prefix + #id + 1)
		if path:sub(1, #character_prefix + #id) ~= character_prefix .. id then return nil end
		if template_routes and template_routes[rest] then return copy(template_routes[rest]) end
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
		if path:sub(1, #character_prefix) ~= character_prefix then return nil end
		local id, query = path:sub(#character_prefix + 1):match("^(" .. UUID .. ")%?(.+)$")
		if not id or not operative(id) or (query ~= "includeInventoryDetails=true&includeProgressionDetails=true"
			and query ~= "includeProgressionDetails=true&includeInventoryDetails=true") then
			return nil
		end
		local characters = copy(data.characters)
		overlay("characters", characters)
		local character
		for _, entry in ipairs(characters.characters) do
			if entry.id == id then character = entry end
		end
		local items = {}
		for _, uuid in pairs(character.inventory) do
			local item = copy(gear_item(uuid))
			if item then
				item.uuid = uuid
				items[#items + 1] = item
			end
		end
		local progression, entry = copy(data.progression), nil
		overlay("progression", progression)
		for _, candidate in ipairs(progression.progressionInfo) do
			if candidate.id == id and candidate.type == "character" then entry = candidate end
		end
		return { status = 200, body = { character = character, _embedded = { items = items, progression = entry } } }
	end

	local single_progression = manifest.files["progression.json"].request_path .. "/character/"
	local function request(path, options, url)
		local method = options and options.method
		if method == nil then method = "GET" end
		if type(method) ~= "string" then method = "<invalid-method>" end
		if method ~= "GET" then
			if not url and method == "POST" and path == purchase_path then
				local mutate, response = purchase(options.body)
				if not mutate then return denied(method, path, response) end
				return save("REQUEST POST " .. Router.display_path(path), mutate, response)
			end
			if not url and method == "POST" and path == characters_path then
				local mutate, response = create(options.body)
				if not mutate then return denied(method, path, response) end
				return save("CREATE operative index=" .. (#data.characters.characters + #created_ids() + 1), mutate, response)
			end
			-- mission_board.lua:294-316 POST <characters>/<char>/campaigns/player-journey/skip; the record
			-- answered 202 with an empty body. A created operative already has the post-skip template
			-- access, so FullSolo resolves it without a change; a captured operative's skip is denied.
			local skip_id = not url and method == "POST" and type(path) == "string"
				and path:match("^" .. character_prefix:gsub("%-", "%%-") .. "(" .. UUID .. ")/campaigns/player%-journey/skip$")
			if skip_id and created(skip_id) and journey_skipped then
				log("REQUEST POST " .. Router.display_path(path) .. " resolved (template skipped) state=" .. select(1, caller_state()))
				return Promise.resolved({ status = 202, body = {} })
			end
			local mutate = not url and store.enabled and write(method, path, options.body)
			if not mutate then return denied(method, path) end
			return save("REQUEST " .. method .. " " .. Router.display_path(path), mutate, { status = 200, body = {} })
		end
		-- progression.lua:24-41 GET <progression>/character/<id>: backend_utilities.lua:187-199,237-242
		-- joins the progression link and "character/<id>". Served from the overlaid list entry; an
		-- operative without one gets the 404 the client reads as "no progression" (progression.lua:30-33).
		if not url and type(path) == "string" and path:sub(1, #single_progression) == single_progression then
			local id = path:sub(#single_progression + 1):match("^(" .. UUID .. ")$")
			if not id or not operative(id) then return denied(method, path) end
			local body = copy(data.progression)
			overlay("progression", body)
			local state = select(1, caller_state())
			for _, entry in ipairs(body.progressionInfo) do
				if entry.id == id and entry.type == "character" then
					log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. state)
					return Promise.resolved({ status = 200, body = entry })
				end
			end
			log("REQUEST GET " .. Router.display_path(path) .. " not found (404) state=" .. state)
			return Promise.rejected({ code = 404, status = 404, description = "FullSoloOffline no progression entry" })
		end
		if not url and type(path) == "string" and path:match("^/data/characters/name/") then
			local response, problem = check_name(path)
			if not response then return denied(method, path, problem) end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		local fetched = not url and type(path) == "string" and account_character(path)
		if fetched then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(fetched)
		end
		local owner
		if not url then owner = Router.character_id(path) end
		if owner and created(owner) then
			local store_name = path:match("^/store/storefront/([%w_]+)%?")
			local response, problem
			if store_name then
				local body
				body, problem = created_storefront(owner, store_name, path)
				response = body and { status = 200, body = body }
			else
				response = not path:find("?", 1, true) and created_route(owner, path)
			end
			if not response then return denied(method, path, problem or "created operative") end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		local key = Router.normalize(path, url)
		local wrong_id = false
		if not url and type(path) == "string" then
			for id in path:match("^[^?]*"):gmatch(UUID) do
				if id ~= account and not captured[id] and not tracks[id] then wrong_id = true end
			end
		end
		-- A request naming an operative only reaches that operative's entry, never an unkeyed route.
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
	log(curve and "DATA leveling curve levels=" .. #curve or "DATA leveling disabled (" .. curve_problem .. ")")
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
			return save("SELECT operative index=" .. index_of(character_id),
				function(draft) draft.selected_character = character_id end, nil)
		end,
		-- FullSolo's reward rule (local-save-design §4), called once per finished mission with the
		-- game mode as `mission`; materials = { plasteel = n, diamantine = n } as the tactical overlay
		-- counts them. A repeated call for the same mission grants nothing; mission_seq counts grants.
		-- Returns true only after a successful commit.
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
			return true
		end,
	}
end

function Router.install(backend, router)
	backend.title_request = router.title_request
	backend.url_request = router.url_request
end

return Router

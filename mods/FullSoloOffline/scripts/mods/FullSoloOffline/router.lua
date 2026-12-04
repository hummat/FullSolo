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
	"account_traits", "stats", "commendations", "character_narrative",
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
	local selected
	if type(characters) == "table" then
		for _, character in ipairs(characters) do
			if type(character) == "table" and character.id == data.selected_character then
				selected = character
			end
		end
	end
	require_type(selected, "table", "characters/selected")
	if selected then
		require_type(selected.id, "string", "characters/selected/id")
		require_type(selected.archetype, "string", "characters/selected/archetype")
		require_type(selected.inventory, "table", "characters/selected/inventory")
		require_type(selected.vocation, "table", "characters/selected/vocation")
		require_type(type(selected.vocation) == "table" and selected.vocation.talents or nil,
			"string", "characters/selected/vocation/talents")
		-- ProfileUtils.character_to_profile reads these directly (profile_utils.lua:664-677).
		for field, expected in pairs({ name = "string", gender = "string", selected_voice = "string",
			character_height = "number", lore = "table", narrative = "table" }) do
			require_type(selected[field], expected, "characters/selected/" .. field)
		end
		scan(selected, "characters/selected")
	end
	local fields = {
		account = { characterSlots = "number", rename = "table", sub = "string" },
		account_core = { data = "table" }, account_legal = { data = "table" },
		account_migrations = { status = "table" }, progression = { progressionInfo = "table" },
		master_items_metadata = { playerItems = "table" }, game_settings = { properties = "table" },
		version_status = { allowed = "boolean" }, crafting_costs = { costs = "table" },
		crafting_mastery_settings = { extractMastery = "table" },
		stats = { stats = "table", commendations = "table" },
		commendations = { commendations = "table" }, character_narrative = { data = "table" },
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
	local found_progression = false
	local progression = type(data.progression) == "table" and data.progression.progressionInfo
	if type(progression) == "table" then
		for _, entry in ipairs(progression) do
			if type(entry) == "table" and entry.id == data.selected_character then
				found_progression = true
				require_type(entry.currentLevel, "number", "progression/selected/currentLevel")
				require_type(entry.talentPoints, "number", "progression/selected/talentPoints")
				require_type(entry.expertisePoints, "number", "progression/selected/expertisePoints")
			end
		end
	end
	if not found_progression then
		problem("progression/selected", "missing")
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
	if selected and type(selected.inventory) == "table" then
		for slot, id in pairs(selected.inventory) do
			local item = gear[id]
			if not item then
				problem("characters/selected/inventory/" .. slot, "missing-gear")
			else
				local master = item.masterDataInstance
				require_type(master, "table", "characters/selected/inventory/" .. slot .. "/masterDataInstance")
				if type(master) == "table" then
					require_type(master.id, "string", "characters/selected/inventory/" .. slot .. "/masterDataInstance/id")
					require_type(type(data.master_items_download) == "table" and data.master_items_download[master.id],
						"table", "master_items_download/equipped/" .. slot)
				end
			end
		end
	end
	for name, value in pairs(data) do
		if name ~= "authentication" and name ~= "characters" and name ~= "selected_character" then
			scan(value, name)
		end
		local source = files[name .. ".json"]
		if type(source) == "table" and source.kind == "http" then
			require_type(source.request_path, "string", "manifest/" .. name .. "/request_path")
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
	return #errors == 0, errors, selected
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
			if name then data[name] = read_json(filename) end
		end
	end
	return data, manifest
end

function Router.new(data, manifest, Promise, log, caller_state)
	local valid, errors, selected = Router.validate(data, manifest)
	if not valid then
		for _, issue in ipairs(errors) do log("DATA refused " .. issue) end
		return nil
	end
	local routes = {}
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
			local response = { status = source.envelope.status, response_time = source.envelope.response_time, body = body }
			if name == "characters" then
				response.body = {}
				for field, value in pairs(body) do
					if field ~= "characters" then response.body[field] = value end
				end
				response.body.characters = { selected }
			end
			routes[(is_url and "url " or "title ") .. "GET " .. key] = response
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
	local function request(path, options, url)
		local method = options and options.method
		if method == nil then method = "GET" end
		if type(method) ~= "string" then method = "<invalid-method>" end
		if method ~= "GET" then return denied(method, path) end
		local key = Router.normalize(path, url)
		local wrong_id = false
		if not url and type(path) == "string" then
			for id in path:match("^[^?]*"):gmatch(UUID) do
				if id ~= data.authentication.sub and id ~= data.selected_character then wrong_id = true end
			end
		end
		local response = key and routes[(url and "url " or "title ") .. "GET " .. key]
		if wrong_id or not response or (url and path ~= catalogue_url) then
			return denied(method, path)
		end
		log("REQUEST GET " .. Router.display_path(key) .. " served state=" .. select(1, caller_state()))
		return Promise.resolved(copy(response))
	end
	log("DATA manifest_sha256=" .. manifest.manifest_sha256 .. " capture_sha256=" .. manifest.capture_sha256)
	return {
		authentication = function()
			local auth = copy(data.authentication)
			auth.vivox_token = nil -- Chat is disabled; redacted credentials must not be replayed.
			return auth
		end,
		account_id = data.authentication.sub,
		title_request = function(_, path, options) return request(path, options, false) end,
		url_request = function(_, path, options) return request(path, options, true) end,
		-- account.lua:38-42,108-117: selection is a PUT whose response is discarded. The served
		-- operative is already the stored selection, so re-selecting it changes no state.
		select_character = function(_, character_id)
			if character_id ~= data.selected_character then
				return denied("PUT", "/data/" .. data.authentication.sub .. "/account/data/core")
			end
			log("SELECT unchanged operative resolved locally state=" .. select(1, caller_state()))
			return Promise.resolved(nil)
		end,
	}
end

function Router.install(backend, router)
	backend.title_request = router.title_request
	backend.url_request = router.url_request
end

return Router

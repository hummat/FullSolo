-- FullSoloOffline router part: operative creation, deletion, the journey skip, name checks, created operatives' GETs,
-- the account's character fetch and DLC licences. router.lua loads it through Mods.file.dofile with the parts' shared
-- `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local UUID = lib.UUID
	local copy = lib.copy
	local indexes = lib.indexes
	local inventories = lib.inventories
	local natural = lib.natural
	local section = lib.section
	local access_body = ctx.access_body
	local account = ctx.account
	local captured_listed = ctx.captured_listed
	local character_prefix = ctx.character_prefix
	local created = ctx.created
	local created_access_body = ctx.created_access_body
	local created_entries = ctx.created_entries
	local created_ids = ctx.created_ids
	local creation = ctx.creation
	local data = ctx.data
	local game_require = ctx.game_require
	local gear = ctx.gear
	local journey = ctx.journey
	local journey_from_start = ctx.journey_from_start
	local operative = ctx.operative
	local overlay = ctx.overlay
	local served_gear = ctx.served_gear
	local store = ctx.store
	local story_index = ctx.story_index
	local taken = ctx.taken
	local template_inventory = ctx.template_inventory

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
		-- Created gear without a characterId (template cosmetics) may be equipped by another operative. An
		-- always-owned item, which master_equip shares between operatives, stays as account gear (master_gear).
		-- For any other the deletion would leave that slot naming missing gear, so it is refused.
		local shared = {}
		for other, inventory in pairs(inventories(data, store.state, (indexes.created(store.state)))) do
			if other ~= id and operative(other) then
				for _, uuid in pairs(inventory) do
					if owned[uuid] then
						local item = entry and entry.gear[uuid]
						local master_id = item and item.characterId == nil and item.masterDataInstance.id
						local master = master_id and data.master_items_download[master_id]
						if type(master) ~= "table" or master.always_owned ~= true then
							return nil, "gear equipped by another operative"
						end
						shared[uuid] = master_id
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
				for uuid, master_id in pairs(shared) do
					draft.master_gear = draft.master_gear or {}
					draft.master_gear[uuid] = master_id
				end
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
			local journey_answers = journey()
			eligible = journey_answers and journey_answers["/campaigns/player-journey/skip"].body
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
		local journey_answers = journey()
		if journey_answers and journey_answers[rest] then
			local response = copy(journey_answers[rest])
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

	ctx.characters_path = characters_path
	ctx.create = create
	ctx.delete_operative = delete_operative
	ctx.skip_journey = skip_journey
	ctx.check_name = check_name
	ctx.created_route = created_route
	ctx.account_character = account_character
	ctx.licence_routes = licence_routes
end

-- FullSoloOffline router part: the write side of profiles: equipment, talents, narrative, legal acceptances and account
-- core flags. router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local UUID = lib.UUID
	local V4 = lib.V4
	local copy = lib.copy
	local core_flags = lib.core_flags
	local has_slot = lib.has_slot
	local indexes = lib.indexes
	local inventories = lib.inventories
	local legal_acceptance = lib.legal_acceptance
	local only_fields = lib.only_fields
	local penance_gear = lib.penance_gear
	local section = lib.section
	local valid_height = lib.valid_height
	local character_prefix = ctx.character_prefix
	local created = ctx.created
	local created_entries = ctx.created_entries
	local creation = ctx.creation
	local data = ctx.data
	local gear = ctx.gear
	local gear_item = ctx.gear_item
	local last_gear_page = ctx.last_gear_page
	local manifest = ctx.manifest
	local operative = ctx.operative
	local served_gear = ctx.served_gear
	local store = ctx.store
	local stores = ctx.stores

	-- The lowest served gear id (pairs order varies) of `master_id` that lists `slot` and is account gear or
	-- `id`'s own, or nil. Gear can list fewer slots than its master: a hair colour fits hair and facial hair,
	-- while recorded gear of one lists only the hair (2026-12-20 dataset).
	local function account_instance(id, master_id, slot)
		local state, found = store.state, nil
		local function consider(uuid)
			if found and found <= uuid then
				return
			end
			local item = gear_item(uuid)
			local instance = type(item) == "table" and item.masterDataInstance
			if type(instance) ~= "table" or instance.id ~= master_id then
				return
			end
			-- Served gear only: removed gear is hidden. cjson decodes a JSON null characterId to a userdata.
			local served = served_gear(uuid)
			if
				served
				and has_slot(served, slot)
				and (type(served.characterId) ~= "string" or served.characterId == id)
			then
				found = uuid
			end
		end
		for _, map in ipairs({ gear, state.gear_added or {}, state.cosmetics or {}, state.master_gear or {} }) do
			for uuid in pairs(map) do
				consider(uuid)
			end
		end
		for _, entry in pairs(created_entries()) do
			for uuid in pairs(entry.gear) do
				consider(uuid)
			end
		end
		for uuid in pairs(penance_gear(data.master_items_download, state.penances)) do
			consider(uuid)
		end
		return found
	end
	-- The gear a {masterId,slotId} entry equips, or nil and a reason without ids. Every recording holds the
	-- always-owned items operatives wear as account gear, mostly one instance per master that several
	-- operatives share and that stays after unequip (2026-12-17 dataset: 110 of 608 gear items). FullSolo's
	-- rule, as the server's is unknown: an always-owned master goes in as the account's served gear of that
	-- master, else as account gear minted once for it (save field master_gear) and shared from then on.
	-- Other masters are denied. `minted` and `picked` hold this request's new gear and picks by master.
	local function master_equip(id, master_id, slot, minted, picked)
		local master = type(master_id) == "string" and data.master_items_download[master_id]
		if type(master) ~= "table" or master.always_owned ~= true then
			return nil, "not an always-owned item"
		end
		if not has_slot(master, slot) then
			return nil, "item does not fit the slot"
		end
		local uuid = picked[master_id]
		if not uuid or not minted[uuid] and not has_slot(served_gear(uuid), slot) then
			uuid = account_instance(id, master_id, slot)
		end
		if not uuid then
			if not stores or not last_gear_page then
				return nil, "no gear list to add to"
			end
			-- router_purchases adds ctx.taken after this part loads.
			uuid = stores.new_id()
			if type(uuid) ~= "string" or not uuid:match(V4) or ctx.taken(uuid) or minted[uuid] then
				return nil, "id unavailable"
			end
			minted[uuid] = master_id
		end
		picked[master_id] = uuid
		return uuid
	end

	-- The gear an {instanceId,slotId} entry equips: served gear that is account gear or `id`'s own and lists
	-- the slot, or nil.
	local function owned_instance(id, gear_id, slot)
		local item = type(gear_id) == "string" and served_gear(gear_id)
		-- cjson decodes a JSON null characterId to a userdata, so only a string names an owner.
		if not item or (type(item.characterId) == "string" and item.characterId ~= id) or not has_slot(item, slot) then
			return nil
		end
		return gear_id
	end

	-- Write side (local-save-design §3). Each handler checks the request and returns the delta to
	-- commit, or nil (and a reason without ids) to deny it.
	-- characters.lua:22-83 PUT <characters>/<char>/inventory/ [{instanceId,slotId}] and [{masterId,slotId}].
	-- The inventory equips an always-owned item without gear by master id (inventory_background_view.lua:
	-- 905-916,936-938; items.lua:1357-1414), as the Barber does changed appearance (character_appearance_view.lua:
	-- 2995-3000); master_equip picks the gear. The item's slots name where it may go; the slot need not be
	-- filled yet (a created operative has no curio or clothing slots until one is equipped,
	-- inventory_background_view.lua:887-943 equips into empty ones).
	local function equip(id, body)
		if type(body) ~= "table" or #body == 0 then
			return nil
		end
		local changes, count, minted, picked = {}, 0, {}, {}
		for _ in pairs(body) do
			count = count + 1
		end
		if count ~= #body then
			return nil
		end
		for _, entry in ipairs(body) do
			if type(entry) ~= "table" or type(entry.slotId) ~= "string" then
				return nil
			end
			local uuid, problem
			if entry.masterId == nil then
				uuid = owned_instance(id, entry.instanceId, entry.slotId)
			elseif entry.instanceId == nil then
				uuid, problem = master_equip(id, entry.masterId, entry.slotId, minted, picked)
			end
			if not uuid then
				return nil, problem
			end
			changes[entry.slotId] = uuid
		end
		return function(draft)
			local saved = section(draft, "characters", id)
			saved.inventory = saved.inventory or {}
			for slot, gear_id in pairs(changes) do
				saved.inventory[slot] = gear_id
			end
			if next(minted) then
				draft.master_gear = draft.master_gear or {}
				for uuid, master_id in pairs(minted) do
					draft.master_gear[uuid] = master_id
				end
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

	ctx.write = write
end

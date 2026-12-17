-- FullSoloOffline router part: the write side of profiles: equipment, talents, narrative, legal acceptances and account
-- core flags. router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local UUID = lib.UUID
	local copy = lib.copy
	local core_flags = lib.core_flags
	local indexes = lib.indexes
	local inventories = lib.inventories
	local legal_acceptance = lib.legal_acceptance
	local only_fields = lib.only_fields
	local section = lib.section
	local valid_height = lib.valid_height
	local character_prefix = ctx.character_prefix
	local created = ctx.created
	local creation = ctx.creation
	local data = ctx.data
	local manifest = ctx.manifest
	local operative = ctx.operative
	local served_gear = ctx.served_gear
	local store = ctx.store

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

	ctx.write = write
end

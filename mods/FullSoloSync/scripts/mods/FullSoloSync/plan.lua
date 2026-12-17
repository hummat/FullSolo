-- Pure planning for FullSoloSync: which offline build changes the live online account can take. A build
-- is the equipped gear, worn cosmetics, emotes, pose, frame, insignia and title, the talents, and the
-- skins and trinkets on the operatives' weapons. Reads the local save read-only and compares it with the
-- live profiles and gear; sends nothing. The engine members it calls arrive through `live`
-- (TalentLayoutParser, the layout loader), so busted can drive it.
-- Darktide-Source-Code 7c1725139 (1.14.2).
local Plan = {}

-- The save directory layout of FullSoloOffline (save.lua:8-12).
local MARKER = "FULLSOLO_SAVE"
local MARKER_CONTENT = "fullsolo-local-save"
local SLOTS = { "slot-a.json", "slot-b.json" }
local VERSION = 1

-- Talent trees by archetype field (talent_layout_parser.lua:157-170), the vocation field the
-- backend stores them in (characters.lua:171-176) and the profile's point budget
-- (profile_utils.lua:665-678).
local TREES = {
	{ key = "talent_layout_file_path", field = "talents", points = "talent_points", label = "talents" },
	{
		key = "specialization_talent_layout_file_path",
		field = "expertise",
		points = "expertise_points",
		label = "specialization talents",
	},
}

local function read_file(io, path)
	local file = io.open(path, "rb")
	if not file then
		return nil
	end
	local ok, bytes = pcall(file.read, file, "*a")
	pcall(file.close, file)
	if not ok or type(bytes) ~= "string" then
		return false
	end
	return bytes
end

local function is_generation(value)
	return type(value) == "number" and value >= 1 and value == math.floor(value) and value < 2 ^ 53
end

-- router_progress.lua:132-146: a table with string keys whose every entry passes check.
local function check_map(map, check)
	if type(map) ~= "table" then
		return false
	end
	for key, value in pairs(map) do
		if type(key) ~= "string" or not check(key, value) then
			return false
		end
	end
	return true
end

local function is_string(_, value)
	return type(value) == "string"
end

-- The trinket slots of a weapon (items.lua:440-445).
local TRINKET_SLOTS = { "slot_trinket_1", "slot_trinket_2" }
local UNUSED_TRINKET = "content/items/weapons/player/trinkets/unused_trinket"

-- The slot id a saved trinket path ends in, nil for any other path (router_offers.lua:304-308).
local function trinket_slot_of(path)
	local slot_id = type(path) == "string" and path:match("([^.]+)$")
	return (slot_id == TRINKET_SLOTS[1] or slot_id == TRINKET_SLOTS[2]) and slot_id or nil
end

-- A saved operative's fields as Router.validate_state checks them (router_state.lua:337-392). The online game
-- lacks the captured data, so the gear ids and operative ids themselves stay unchecked here.
local CHARACTER_FIELDS = {
	inventory = function(value)
		-- false: a slot emptied offline (router_writes.lua unequip)
		return check_map(value, function(_, gear_id)
			return gear_id == false or type(gear_id) == "string"
		end)
	end,
	body_build = function(value)
		return type(value) == "string"
	end,
	character_height = function(value)
		-- router_progress.lua:330-334
		return type(value) == "number" and value == value and value > 0 and value ~= math.huge
	end,
	vocation = function(value)
		return check_map(value, function(name, packed)
			return (name == "talents" or name == "expertise") and type(packed) == "string"
		end)
	end,
}

-- The state fields the plan reads, with the offline loader's rules (save.lua:92-94 through
-- Router.validate_state: characters :2150-2202, created :1916-1953, weapon_skins and weapon_trinkets
-- :2034-2084, deleted :2084-2097, master_gear router_state.lua). A slot that breaks them is damaged, as the
-- offline game treats it.
local function valid_state(state)
	return (
		state.characters == nil
		or check_map(state.characters, function(_, entry)
			return check_map(entry, function(field, value)
				return CHARACTER_FIELDS[field] ~= nil and CHARACTER_FIELDS[field](value)
			end)
		end)
	)
		and (state.created == nil or check_map(state.created, function(_, entry)
			return type(entry) == "table"
		end))
		and (state.deleted == nil or check_map(state.deleted, function(_, value)
			return value == true
		end))
		and (state.weapon_skins == nil or check_map(state.weapon_skins, is_string))
		and (state.master_gear == nil or check_map(state.master_gear, is_string))
		and (
			state.weapon_trinkets == nil
			or check_map(state.weapon_trinkets, function(_, trinkets)
				return check_map(trinkets, function(path, trinket)
					return trinket_slot_of(path) ~= nil and type(trinket) == "string"
				end)
			end)
		)
end

-- "absent", "damaged", "refused" or "valid" with the slot, by the rules of save.lua:45-88. The
-- capture and account bindings are compared across slots by read_save instead of against the
-- installed data, which the online game does not load.
local function load_slot(io, json, path)
	local bytes = read_file(io, path)
	if bytes == nil then
		return "absent"
	end
	if not bytes then
		return "damaged"
	end
	local ok, slot = pcall(json.decode, bytes)
	if not ok or type(slot) ~= "table" then
		return "damaged"
	end
	if type(slot.version) == "number" and slot.version ~= VERSION then
		return "refused"
	end
	if
		slot.version ~= VERSION
		or not is_generation(slot.generation)
		or type(slot.capture_sha256) ~= "string"
		or type(slot.account_sub) ~= "string"
		or type(slot.state) ~= "table"
		or not valid_state(slot.state)
	then
		return "damaged"
	end
	return "valid", slot
end

-- The newest valid slot of the save in `dir`, or nil and a reason. Fails closed where save.lua
-- refuses (save.lua:110-152): an unexpected marker, an unsupported version, two slots with one
-- generation, no valid slot. Two valid slots must also share their bindings.
function Plan.read_save(io, json, dir)
	local marker = read_file(io, dir .. MARKER)
	if marker == nil then
		return nil, "no local save"
	end
	if not marker or marker:gsub("%s+$", "") ~= MARKER_CONTENT then
		return nil, "save marker unreadable or unexpected"
	end
	local valid, found = {}, false
	for _, name in ipairs(SLOTS) do
		local status, slot = load_slot(io, json, dir .. name)
		if status == "refused" then
			return nil, "unsupported save version in " .. name
		end
		found = found or status ~= "absent"
		if status == "valid" then
			valid[#valid + 1] = slot
		end
	end
	if #valid == 0 then
		return nil, found and "no valid save slot" or "no save slot"
	end
	local newest = valid[1]
	if #valid == 2 then
		local other = valid[2]
		if newest.generation == other.generation then
			return nil, "both save slots hold the same generation"
		end
		if newest.account_sub ~= other.account_sub or newest.capture_sha256 ~= other.capture_sha256 then
			return nil, "the save slots belong to different bindings"
		end
		if other.generation > newest.generation then
			newest = other
		end
	end
	return newest
end

local function contains(list, value)
	if type(list) ~= "table" then
		return false
	end
	for _, entry in ipairs(list) do
		if entry == value then
			return true
		end
	end
	return false
end

local function sorted_keys(map)
	local keys = {}
	for key in pairs(map) do
		if type(key) == "string" then
			keys[#keys + 1] = key
		end
	end
	table.sort(keys)
	return keys
end

-- The slots a build sync may change: weapons and curios (item_slot_settings.lua:234-254,375-392), the
-- worn cosmetics, the "gear" slots (:169-214,222-233), and the "ui" slots the inventory equips: insignia,
-- portrait frame, title, the five emotes and the end-of-round pose (:255-361). The inventory equips all of
-- them alike, by gear id through Items.equip_slot_items and ProfilesService:equip_items_in_slots
-- (inventory_background_view.lua:887-934; items.lua:1237-1281). Trinkets (:362-366) and skins hang on a
-- weapon instead (plan_weapon_cosmetics); every other slot stays as it is online.
local BUILD_SLOTS = {
	slot_primary = true,
	slot_secondary = true,
	slot_attachment_1 = true,
	slot_attachment_2 = true,
	slot_attachment_3 = true,
	slot_gear_head = true,
	slot_gear_upperbody = true,
	slot_gear_lowerbody = true,
	slot_gear_extra_cosmetic = true,
	slot_companion_gear_full = true,
	slot_insignia = true,
	slot_portrait_frame = true,
	slot_character_title = true,
	slot_animation_emote_1 = true,
	slot_animation_emote_2 = true,
	slot_animation_emote_3 = true,
	slot_animation_emote_4 = true,
	slot_animation_emote_5 = true,
	slot_animation_end_of_round = true,
}

-- Slots that may hold one gear id together (inventory_background_view_settings.lua:27-33).
local SHARED_SLOTS = {
	slot_animation_emote_1 = true,
	slot_animation_emote_2 = true,
	slot_animation_emote_3 = true,
	slot_animation_emote_4 = true,
	slot_animation_emote_5 = true,
}

-- Curio slots open at a level (player_progression_unlocks.lua:10-12); the inventory disables them below
-- it (inventory_background_view.lua:1140,1157,1174; inventory_view_content_blueprints.lua:1235-1244).
local SLOT_UNLOCKS = {
	slot_attachment_1 = "gadget_slot_1",
	slot_attachment_2 = "gadget_slot_2",
	slot_attachment_3 = "gadget_slot_3",
}

local function add_skip(entry, what, reason)
	entry.skipped[#entry.skipped + 1] = { what = what, reason = reason }
end

-- The stock client never wears one gear id in two slots unless both are emote slots: equipping a curio
-- worn in another slot does nothing (inventory_weapons_view.lua:1203-1208,1248-1259), and loadout
-- validation flags any other duplicate (inventory_background_view.lua:3450-3457 with SHARED_SLOTS) and
-- leaves a flagged slot unequipped (:903). The check covers the resulting loadout, planned slots
-- together with the slots left as they are online. A planned slot that duplicates another keeps its
-- online item, until no duplicate is left.
local function drop_duplicates(entry, loadout)
	repeat
		local holders = {}
		local function count(slot, gear_id)
			if entry.gear[slot] == nil or entry.gear[slot] == gear_id then
				local holder = holders[gear_id] or { slots = 0, exclusive = false }
				holder.slots = holder.slots + 1
				holder.exclusive = holder.exclusive or not SHARED_SLOTS[slot]
				holders[gear_id] = holder
			end
		end
		for slot, gear_id in pairs(loadout) do
			count(slot, gear_id)
		end
		for slot, gear_id in pairs(entry.gear) do
			if loadout[slot] ~= gear_id then
				count(slot, gear_id)
			end
		end
		local dropped = false
		for _, slot in ipairs(sorted_keys(entry.gear)) do
			local holder = holders[entry.gear[slot]]
			if holder.slots > 1 and holder.exclusive then
				add_skip(entry, slot, "already worn in another slot")
				entry.gear[slot], entry.items[slot] = nil, nil
				entry.changes = entry.changes - 1
				dropped = true
			end
		end
	until not dropped
end

-- An item's genders and archetypes fit every operative when missing or empty (items.lua:1301-1355);
-- loadout validation leaves a slot whose item does not fit unequipped (inventory_background_view.lua:
-- 3463-3468,903).
local function fits_list(list, value)
	return type(list) ~= "table" or next(list) == nil or contains(list, value)
end

-- Saved inventory slots the live account can equip, with the client's own checks
-- (items.lua:1252-1267, 1301-1355) plus ownership as the gear service lists it (gear_service.lua:259-296).
-- Saved slots hold gear ids; Plan.build has already put live gear in place of gear minted offline for an
-- always-owned item (live_inventory). A gear id not in the live gear list exists only offline. A slot
-- emptied offline stays as it is online: the plan only equips.
local function plan_gear(entry, inventory, profile, live)
	local loadout = type(profile.loadout_item_ids) == "table" and profile.loadout_item_ids or {}
	local breed = profile.archetype.breed
	local level = profile.current_level
	for _, slot in ipairs(sorted_keys(inventory)) do
		local gear_id = inventory[slot]
		local gear = live.gear[gear_id]
		local master = type(gear) == "table" and type(gear.masterDataInstance) == "table" and gear.masterDataInstance.id
		local item = type(master) == "string" and live.catalogue[master] or nil
		local unlock = SLOT_UNLOCKS[slot] and live.unlocks[SLOT_UNLOCKS[slot]]
		local reason
		if gear_id == false then
			reason = loadout[slot] ~= nil and "emptied offline; FullSoloSync doesn't empty slots online"
		elseif loadout[slot] == gear_id then
			reason = false
		elseif not BUILD_SLOTS[slot] then
			reason = "not part of a build"
		elseif
			SLOT_UNLOCKS[slot] and not (type(level) == "number" and type(unlock) == "number" and level >= unlock)
		then
			reason =
				string.format("opens at level %s, the online operative is level %s", tostring(unlock), tostring(level))
		elseif type(gear) ~= "table" then
			reason = "not in your online inventory"
		elseif type(gear.characterId) == "string" and gear.characterId ~= entry.character_id then
			-- A JSON null characterId decodes to userdata, so only a string names an owner.
			reason = "belongs to another operative"
		elseif type(item) ~= "table" then
			reason = "unknown item"
		elseif not contains(item.slots, slot) then
			reason = "does not fit this slot"
		elseif
			item.breeds ~= nil and not contains(item.breeds, breed)
			or not fits_list(item.archetypes, profile.archetype.name)
			or not fits_list(item.genders, profile.gender)
		then
			reason = "does not fit this operative"
		end
		if reason then
			add_skip(entry, slot, reason)
		elseif reason == nil then
			entry.gear[slot] = gear_id
			entry.items[slot] = master
			entry.changes = entry.changes + 1
		end
	end
	drop_duplicates(entry, loadout)
end

-- The stock builder's node rules (node_builder_view_base.lua:899-959 with :794-842): no node above its
-- max_points, at most one node of an exclusive group, no node next to one whose talent it excludes.
local function node_rule_problem(layout, selected)
	local groups, talents = {}, {}
	for _, node in ipairs(layout.nodes) do
		local data = selected[node.widget_name]
		if data then
			if data.tier * (node.cost or 1) > (node.max_points or 0) then
				return "a talent above its maximum rank"
			end
			local group = node.requirements and node.requirements.exclusive_group
			if group and group ~= "" then
				if groups[group] then
					return "two talents of one exclusive group"
				end
				groups[group] = true
			end
			if node.talent then
				talents[node.talent] = (talents[node.talent] or 0) + 1
			end
		end
	end
	for _, node in ipairs(layout.nodes) do
		local excluded = selected[node.widget_name] and node.requirements and node.requirements.incompatible_talent
		if excluded and excluded ~= "" then
			local others = (talents[excluded] or 0) - (node.talent == excluded and 1 or 0)
			if others > 0 then
				return "two incompatible talents"
			end
		end
	end
end

-- A saved talent tree the live operative can take: it must round-trip through the current layout
-- (talent_layout_parser.lua:33-113), keep the builder's node rules, connect to the start node
-- (:248-271) and fit the online points (:784-798; the builder caps spending at the profile's points,
-- node_builder_view_base.lua:1052-1100).
local function plan_tree(entry, tree, packed, profile, live)
	local parser = live.parser
	local path = profile.archetype[tree.key]
	if not path then
		return "this class has no such tree online"
	end
	local layout = live.layout(path)
	local nodes = {}
	if packed:match("^%d+;") then
		parser.unpack_backend_data(layout, packed, nodes)
	end
	if parser.pack_backend_data(layout, nodes) ~= packed then
		return "saved for another talent layout"
	end
	local current = parser.filter_layout_talents(profile, tree.key, profile.selected_nodes or {})
	if parser.pack_backend_data(layout, current) == packed then
		return false
	end
	local selected = parser.filter_layout_talents(profile, tree.key, nodes)
	local problem = node_rule_problem(layout, selected)
	if problem then
		return problem
	end
	if not parser.is_talent_selection_valid(profile, tree.key, selected) then
		return "talents not connected to the start"
	end
	local spent, budget = parser.node_points_spent(layout, selected), profile[tree.points]
	if type(budget) ~= "number" or spent > budget then
		return string.format("needs %d points, the online operative has %s", spent, tostring(budget))
	end
	entry.talents[tree.field] = { layout = layout, node_tiers = selected, points = spent }
	entry.changes = entry.changes + 1
	return false
end

local function plan_talents(entry, vocation, profile, live)
	for _, tree in ipairs(TREES) do
		if vocation[tree.field] ~= nil then
			local reason = plan_tree(entry, tree, vocation[tree.field], profile, live)
			if reason then
				add_skip(entry, tree.label, reason)
			end
		end
	end
end

-- The master id of a live gear entry, or nil.
local function master_of(gear)
	local instance = type(gear) == "table" and gear.masterDataInstance
	return type(instance) == "table" and type(instance.id) == "string" and instance.id or nil
end

-- The item name an attachment node holds, by name or as an item (items.lua:447-453).
local function attachment_item(node)
	local item = type(node) == "table" and node.item or nil
	if type(item) == "table" then
		return item.name
	end
	return item
end

-- The value at a dotted path below root, or nil.
local function node_at(root, path)
	local node = root
	for key in path:gmatch("[^.]+") do
		if type(node) ~= "table" then
			return nil
		end
		node = node[key]
	end
	return node
end

-- The trinket slots below an item's attachments, { [slot id] = { path = dotted path, node } }, as the
-- client finds them (items.lua:457-499). It does not descend into keys of ItemSlotSettings, which are
-- all slot_* names, so neither does this (as router_offers.lua:279-302).
local function trinket_slots(attachments)
	local slots = {}
	local function walk(node, prefix)
		for _, key in ipairs(sorted_keys(node)) do
			local child = node[key]
			if type(child) == "table" then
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

-- The path the client attaches a trinket at on a weapon showing `skin` (items.lua:517-546,1188-1197): the
-- weapon item's slot of the first trinket slot that the layout item does not mark unused. The layout
-- item is the skin's preview item, or the weapon item without one.
local function live_trinket_path(catalogue, weapon_item, skin)
	local skin_item = type(skin) == "string" and catalogue[skin]
	local layout = type(skin_item) == "table"
		and type(skin_item.preview_item) == "string"
		and catalogue[skin_item.preview_item]
	if type(layout) ~= "table" then
		layout = weapon_item
	end
	local layout_slots, weapon_slots = trinket_slots(layout.attachments), trinket_slots(weapon_item.attachments)
	for _, slot_id in ipairs(TRINKET_SLOTS) do
		local slot = layout_slots[slot_id]
		if slot and attachment_item(slot.node) ~= UNUSED_TRINKET then
			return weapon_slots[slot_id] and weapon_slots[slot_id].path
		end
	end
	return nil
end

-- Live gear ids by master id, sorted, so a saved cosmetic picks the same gear on every start.
local function gear_by_master(gear)
	local index = {}
	for _, gear_id in ipairs(sorted_keys(gear)) do
		local master = master_of(gear[gear_id])
		if master then
			index[master] = index[master] or {}
			table.insert(index[master], gear_id)
		end
	end
	return index
end

-- Live gear of `master` that lists `slot` and that the weapon's owner holds: account gear or the owner's,
-- as the gear service lists it to the operative (gear_service.lua:250-262) and the offline router
-- attaches it (router_purchases.lua:389-396). The gear entry's slots name where it goes
-- (router_offers.lua:248-255).
local function owned_cosmetic(live, index, master, slot, owner)
	for _, gear_id in ipairs(index[master] or {}) do
		local gear = live.gear[gear_id]
		if contains(gear.slots, slot) and (type(gear.characterId) ~= "string" or gear.characterId == owner) then
			return gear_id
		end
	end
	return nil
end

-- The saved inventory with each slot holding gear minted offline for an always-owned item (save field
-- master_gear, router_writes.lua master_equip) moved to the live gear of that master the operative holds.
-- The online game equips by gear id only, so a master the live account holds no gear of stays offline-only.
local function live_inventory(inventory, minted, live, index, owner)
	local mapped = {}
	for slot, gear_id in pairs(inventory) do
		local master = minted[gear_id]
		mapped[slot] = master and live.gear[gear_id] == nil and owned_cosmetic(live, index, master, slot, owner)
			or gear_id
	end
	return mapped
end

local function add_cosmetic(entry, weapon, kind, attach_point, gear_id, master)
	entry.cosmetics[#entry.cosmetics + 1] = {
		kind = kind,
		weapon = weapon.id,
		weapon_item = weapon.master,
		attach_point = attach_point,
		gear = gear_id,
		item = master,
	}
	entry.changes = entry.changes + 1
end

local function skip_cosmetic(entry, kind, weapon_id, weapon_master, reason)
	entry.skipped[#entry.skipped + 1] =
		{ what = kind, weapon = weapon_id, weapon_item = weapon_master, reason = reason }
end

-- A saved weapon skin: a master id, or "" to drop the override (router_state.lua:193-238,
-- router_purchases.lua:356-421). The weapon shows its override, else its catalogue skin
-- (master_items.lua:122-137). A skin goes on when the owner holds it and it fits the weapon's template, as the
-- cosmetics screen lists skins (inventory_weapon_cosmetics_view.lua:684-686,868-877). Returns the skin the
-- weapon shows after the plan.
local function plan_skin(entry, weapon, saved, live, index)
	local override = weapon.overrides.slot_weapon_skin
	override = type(override) == "string" and override or nil
	local default = type(weapon.item.slot_weapon_skin) == "string" and weapon.item.slot_weapon_skin or nil
	local shown = override or default
	if saved == nil or saved == "" and override == nil or saved ~= "" and saved == shown then
		return shown
	end
	if saved == "" then
		add_cosmetic(entry, weapon, "weapon skin", "slot_weapon_skin", nil, nil)
		return default
	end
	local skin = live.catalogue[saved]
	local gear_id = owned_cosmetic(live, index, saved, "slot_weapon_skin", weapon.owner)
	local reason
	if not gear_id then
		reason = "not in your online inventory"
	elseif type(skin) ~= "table" then
		reason = "unknown item"
	elseif not contains(skin.weapon_template_restriction, weapon.item.weapon_template) then
		reason = "does not fit this weapon"
	end
	if reason then
		skip_cosmetic(entry, "weapon skin", weapon.id, weapon.master, reason)
		return shown
	end
	add_cosmetic(entry, weapon, "weapon skin", "slot_weapon_skin", gear_id, saved)
	return saved
end

-- A saved trinket at a dotted path below the weapon's attachments: a master id, or "" to drop the
-- override (router_state.lua:239-265). The path must be the one the client attaches at for the skin the
-- weapon shows after the plan (live_trinket_path), and the owner must hold the trinket in that slot.
local function plan_trinket(entry, weapon, path, saved, skin, live, index)
	local override = attachment_item(node_at(weapon.overrides.attachments, path))
	local shown = override or attachment_item(node_at(weapon.item.attachments, path))
	if saved == "" and override == nil or saved ~= "" and saved == shown then
		return
	end
	local gear_id = saved ~= "" and owned_cosmetic(live, index, saved, trinket_slot_of(path), weapon.owner) or nil
	local reason
	if path ~= live_trinket_path(live.catalogue, weapon.item, skin) then
		reason = "not the weapon's trinket slot"
	elseif saved ~= "" and not gear_id then
		reason = "not in your online inventory"
	end
	if reason then
		skip_cosmetic(entry, "weapon trinket", weapon.id, weapon.master, reason)
		return
	end
	add_cosmetic(entry, weapon, "weapon trinket", "attachments." .. path .. ".item", gear_id, gear_id and saved)
end

-- Saved skins and trinkets of weapons in the live gear list whose owner is an operative this plan covers
-- (owners: character id -> entry) or the account (the account entry). A weapon's skin is planned before
-- its trinkets, as the cosmetics screen sends them (inventory_weapon_cosmetics_view.lua:202-236): the skin
-- decides the trinket's slot.
local function plan_weapon_cosmetics(state, live, owners, account)
	local skins, trinkets = state.weapon_skins or {}, state.weapon_trinkets or {}
	local weapon_ids = {}
	for _, map in ipairs({ skins, trinkets }) do
		for id in pairs(map) do
			weapon_ids[id] = true
		end
	end
	if next(weapon_ids) == nil then
		return
	end
	local index = gear_by_master(live.gear)
	for _, id in ipairs(sorted_keys(weapon_ids)) do
		local gear = live.gear[id]
		local master = master_of(gear)
		local item = master and live.catalogue[master]
		-- A JSON null characterId decodes to userdata, so only a string names an owner.
		local owner = type(gear) == "table" and type(gear.characterId) == "string" and gear.characterId or nil
		local entry = owner and owners[owner] or account
		local paths = sorted_keys(trinkets[id] or {})
		local reason
		if type(gear) ~= "table" then
			reason = "the weapon is not in your online inventory"
		elseif owner and not owners[owner] then
			reason = "its operative is not synced"
		elseif type(item) ~= "table" or type(item.weapon_template) ~= "string" then
			reason = "not a weapon"
		end
		if reason then
			if skins[id] ~= nil then
				skip_cosmetic(entry, "weapon skin", id, master, reason)
			end
			for _ = 1, #paths do
				skip_cosmetic(entry, "weapon trinket", id, master, reason)
			end
		else
			local overrides = gear.masterDataInstance.overrides
			local weapon = {
				id = id,
				master = master,
				item = item,
				owner = owner,
				overrides = type(overrides) == "table" and overrides or {},
			}
			local skin = plan_skin(entry, weapon, skins[id], live, index)
			for _, path in ipairs(paths) do
				plan_trinket(entry, weapon, path, trinkets[id][path], skin, live, index)
			end
		end
	end
end

local function new_entry(id, name)
	return {
		character_id = id,
		name = name,
		gear = {},
		items = {},
		talents = {},
		cosmetics = {},
		skipped = {},
		changes = 0,
	}
end

-- The plan for `state` (a validated save slot's state) against the live account: live = { profiles,
-- gear (gear id -> gear), catalogue (master id -> item), unlocks (PlayerProgressionUnlocks), parser,
-- layout(path) }. Returns { operatives = { { character_id, name, gear = slot -> gear id,
-- items = slot -> master id, talents = field -> talent info, cosmetics = { { kind, weapon (gear id),
-- weapon_item, attach_point, gear (nil removes), item } }, skipped = { { what, reason, weapon?,
-- weapon_item? } }, changes } } }; operatives the save leaves as they are online are left out.
-- Offline-created and offline-deleted ids are skipped. Skins and trinkets of weapons without an owner
-- go to a last entry with character_id "account".
function Plan.build(state, live)
	local characters = state.characters or {}
	local created = state.created or {}
	local deleted = state.deleted or {}
	local minted = state.master_gear or {}
	local index = next(minted) and gear_by_master(live.gear)
	local entries, owners = {}, {}
	for _, profile in ipairs(live.profiles) do
		local id = profile.character_id
		if created[id] == nil and deleted[id] == nil and type(profile.archetype) == "table" then
			local entry = new_entry(id, profile.name)
			local saved = characters[id] or {}
			if saved.inventory then
				local inventory = index and live_inventory(saved.inventory, minted, live, index, id) or saved.inventory
				plan_gear(entry, inventory, profile, live)
			end
			if saved.vocation then
				plan_talents(entry, saved.vocation, profile, live)
			end
			entries[#entries + 1] = entry
			owners[id] = entry
		end
	end
	local account = new_entry("account", "Account weapons")
	plan_weapon_cosmetics(state, live, owners, account)
	entries[#entries + 1] = account
	local plan = { operatives = {} }
	for _, entry in ipairs(entries) do
		if entry.changes > 0 or #entry.skipped > 0 then
			plan.operatives[#plan.operatives + 1] = entry
		end
	end
	return plan
end

-- The plan for this start, or nil and the reason nothing is planned. env adds to Plan.build's live:
-- offline (FULLSOLO_OFFLINE), io, json, dir (the save directory) and account_id (the signed-in sub).
-- plan.account names the account the player consents for; every write checks it again (apply.lua).
function Plan.prepare(env)
	if env.offline then
		return nil, "FullSoloOffline is loaded"
	end
	local slot, reason = Plan.read_save(env.io, env.json, env.dir)
	if not slot then
		return nil, reason
	end
	if type(env.account_id) ~= "string" or slot.account_sub ~= env.account_id then
		return nil, "the save belongs to another account"
	end
	local plan = Plan.build(slot.state, env)
	plan.account = slot.account_sub
	return plan
end

function Plan.has_changes(plan)
	for _, entry in ipairs(plan.operatives) do
		if entry.changes > 0 then
			return true
		end
	end
	return false
end

-- One line per change and skip, for the log.
function Plan.log_lines(plan)
	local lines = {}
	for _, entry in ipairs(plan.operatives) do
		local id = entry.character_id
		for _, slot in ipairs(sorted_keys(entry.gear)) do
			lines[#lines + 1] = string.format(
				"plan character=%s equip slot=%s gear=%s item=%s",
				id,
				slot,
				entry.gear[slot],
				tostring(entry.items[slot])
			)
		end
		for _, field in ipairs(sorted_keys(entry.talents)) do
			lines[#lines + 1] = string.format("plan character=%s %s points=%d", id, field, entry.talents[field].points)
		end
		for _, cosmetic in ipairs(entry.cosmetics) do
			lines[#lines + 1] = string.format(
				"plan character=%s %s weapon=%s at=%s gear=%s item=%s",
				id,
				cosmetic.kind,
				cosmetic.weapon,
				cosmetic.attach_point,
				cosmetic.gear or "none",
				cosmetic.item or "none"
			)
		end
		for _, skip in ipairs(entry.skipped) do
			local what = skip.weapon and skip.what .. " weapon=" .. skip.weapon or skip.what
			lines[#lines + 1] = string.format("plan character=%s skip %s reason=%s", id, what, skip.reason)
		end
	end
	return lines
end

-- Popup names of the "ui" slots; other slots read as their id without the prefix.
local SLOT_LABELS = {
	slot_animation_emote_1 = "emote 1",
	slot_animation_emote_2 = "emote 2",
	slot_animation_emote_3 = "emote 3",
	slot_animation_emote_4 = "emote 4",
	slot_animation_emote_5 = "emote 5",
	slot_animation_end_of_round = "end-of-round pose",
	slot_character_title = "title",
}

local function slot_label(slot)
	return SLOT_LABELS[slot] or (slot:gsub("^slot_", ""):gsub("_", " "))
end

-- The popup text: per operative what changes and what stays. item_name(master id) names an item.
function Plan.describe(plan, item_name)
	local paragraphs = {}
	for _, entry in ipairs(plan.operatives) do
		local changes, skips = {}, {}
		for _, slot in ipairs(sorted_keys(entry.gear)) do
			changes[#changes + 1] = slot_label(slot) .. ": " .. item_name(entry.items[slot])
		end
		for _, tree in ipairs(TREES) do
			if entry.talents[tree.field] then
				changes[#changes + 1] = tree.label
			end
		end
		for _, cosmetic in ipairs(entry.cosmetics) do
			changes[#changes + 1] = cosmetic.kind
				.. " on "
				.. item_name(cosmetic.weapon_item)
				.. ": "
				.. (cosmetic.item and item_name(cosmetic.item) or "removed")
		end
		for _, skip in ipairs(entry.skipped) do
			local what = skip.what:match("^slot_") and slot_label(skip.what) or skip.what
			if skip.weapon then
				what = what .. " on " .. (skip.weapon_item and item_name(skip.weapon_item) or "a weapon")
			end
			skips[#skips + 1] = what .. " (" .. skip.reason .. ")"
		end
		local lines = { tostring(entry.name or entry.character_id) }
		if #changes > 0 then
			lines[#lines + 1] = "Changes " .. table.concat(changes, ", ")
		end
		if #skips > 0 then
			lines[#lines + 1] = "Keeps " .. table.concat(skips, ", ")
		end
		paragraphs[#paragraphs + 1] = table.concat(lines, "\n")
	end
	return table.concat(paragraphs, "\n\n")
end

return Plan

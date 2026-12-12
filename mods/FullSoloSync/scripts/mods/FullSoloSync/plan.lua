-- Pure planning for FullSoloSync: which offline build changes the live online account can take.
-- Reads the local save read-only and compares it with the live profiles; sends nothing. The engine
-- members it calls arrive through `live` (TalentLayoutParser, the layout loader), so busted can drive it.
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

-- router.lua:608-622: a table with string keys whose every entry passes check.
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

-- A saved operative's fields as Router.validate_state checks them (router.lua:2150-2202). The online game
-- lacks the captured data, so the gear ids and operative ids themselves stay unchecked here.
local CHARACTER_FIELDS = {
	inventory = function(value)
		return check_map(value, is_string)
	end,
	body_build = function(value)
		return type(value) == "string"
	end,
	character_height = function(value)
		-- router.lua:808-810
		return type(value) == "number" and value == value and value > 0 and value ~= math.huge
	end,
	vocation = function(value)
		return check_map(value, function(name, packed)
			return (name == "talents" or name == "expertise") and type(packed) == "string"
		end)
	end,
}

-- The state fields the plan reads, with the offline loader's rules (save.lua:92-94 through
-- Router.validate_state: characters :2150-2202, created :1916-1953, deleted :2084-2097). A slot that
-- breaks them is damaged, as the offline game treats it.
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

-- The slots a build sync may change: weapons and curios (item_slot_settings.lua:234-254,375-392) and the
-- worn cosmetics, the "gear" slots (:169-214,222-233). Emotes, the end-of-round pose, frames, insignias,
-- titles and trinkets are "ui" slots (:255-366); they and every other slot stay as they are online.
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

-- The stock client never wears one gear id in two slots: equipping a curio worn in another slot does
-- nothing (inventory_weapons_view.lua:1203-1208,1248-1259), and loadout validation flags any other
-- duplicate (inventory_background_view.lua:3450-3457; only emote slots may share, its settings :27-33).
-- The check covers the resulting loadout, planned slots together with the slots left as they are
-- online. A planned slot that duplicates another keeps its online item, until no duplicate is left.
local function drop_duplicates(entry, loadout)
	repeat
		local holders = {}
		local function count(slot, gear_id)
			if entry.gear[slot] == nil or entry.gear[slot] == gear_id then
				holders[gear_id] = (holders[gear_id] or 0) + 1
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
			if holders[entry.gear[slot]] > 1 then
				add_skip(entry, slot, "already worn in another slot")
				entry.gear[slot], entry.items[slot] = nil, nil
				entry.changes = entry.changes - 1
				dropped = true
			end
		end
	until not dropped
end

-- Saved inventory slots the live account can equip, with the client's own checks
-- (items.lua:1252-1267) plus ownership as the gear service lists it (gear_service.lua:259-296).
-- The offline router denies masterId equips (router.lua:3431-3453), so saved slots hold gear ids only;
-- one that is not in the live gear list exists only offline.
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
		if loadout[slot] == gear_id then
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
		elseif item.breeds ~= nil and not contains(item.breeds, breed) then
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

-- The plan for `state` (a validated save slot's state) against the live account: live = { profiles,
-- gear (gear id -> gear), catalogue (master id -> item), unlocks (PlayerProgressionUnlocks), parser,
-- layout(path) }. Returns { operatives = { { character_id, name, gear = slot -> gear id,
-- items = slot -> master id, talents = field -> talent info, skipped = { { what, reason } }, changes } } };
-- operatives the save leaves as they are online are left out. Offline-created and offline-deleted ids
-- are skipped.
function Plan.build(state, live)
	local plan = { operatives = {} }
	local characters = state.characters or {}
	local created = state.created or {}
	local deleted = state.deleted or {}
	for _, profile in ipairs(live.profiles) do
		local id = profile.character_id
		local saved = characters[id]
		if saved and created[id] == nil and deleted[id] == nil and type(profile.archetype) == "table" then
			local entry = {
				character_id = id,
				name = profile.name,
				gear = {},
				items = {},
				talents = {},
				skipped = {},
				changes = 0,
			}
			if saved.inventory then
				plan_gear(entry, saved.inventory, profile, live)
			end
			if saved.vocation then
				plan_talents(entry, saved.vocation, profile, live)
			end
			if entry.changes > 0 or #entry.skipped > 0 then
				plan.operatives[#plan.operatives + 1] = entry
			end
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
		for _, skip in ipairs(entry.skipped) do
			lines[#lines + 1] = string.format("plan character=%s skip %s reason=%s", id, skip.what, skip.reason)
		end
	end
	return lines
end

local function slot_label(slot)
	return (slot:gsub("^slot_", ""):gsub("_", " "))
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
		for _, skip in ipairs(entry.skipped) do
			local what = skip.what:match("^slot_") and slot_label(skip.what) or skip.what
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

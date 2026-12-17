-- Run from the repository root with busted on LuaJIT: busted tests/sync_plan_spec.lua.
-- Boundary tests for FullSoloSync's planning: what the online account may take from the offline save,
-- and that nothing is planned when the save, account or mode is wrong.
local Plan = dofile("mods/FullSoloSync/scripts/mods/FullSoloSync/plan.lua")

local dir = "./../mods/FullSoloSave/"
local ACCOUNT = "00000000-0000-0000-0000-000000000001"
local OPERATIVE = "00000000-0000-0000-0000-000000000002"
local OTHER = "00000000-0000-0000-0000-000000000003"
local CREATED = "00000000-0000-0000-0000-000000000004"
local DELETED = "00000000-0000-0000-0000-000000000005"

-- Deterministic Lua-literal codec standing in for cjson; decode raises on malformed input.
local function encode(value)
	local kind = type(value)
	if kind == "string" then
		return string.format("%q", value)
	end
	if kind == "number" or kind == "boolean" then
		return tostring(value)
	end
	local keys = {}
	for key in pairs(value) do
		keys[#keys + 1] = key
	end
	table.sort(keys, function(x, y)
		return tostring(x) < tostring(y)
	end)
	local parts = {}
	for _, key in ipairs(keys) do
		parts[#parts + 1] = "[" .. encode(key) .. "]=" .. encode(value[key])
	end
	return "{" .. table.concat(parts, ",") .. "}"
end
local function decode(bytes)
	local chunk = assert(loadstring("return " .. bytes))
	setfenv(chunk, {})
	return chunk()
end
local json = { encode = encode, decode = decode }

-- Read-only in-memory io.
local files
local mock_io = {
	open = function(path, mode)
		assert(mode == "rb", "the sync reads the save only")
		local bytes = files[path]
		if bytes == nil then
			return nil
		end
		return {
			read = function()
				return bytes
			end,
			close = function() end,
		}
	end,
}

-- Talent layouts in the shape of scripts/ui/views/talent_builder_view/layouts/*.lua (veteran_tree.lua:
-- 11-36,185-211,291,324): version and nodes with widget_name, type, talent, cost, max_points, parents
-- and requirements. e shares c's exclusive group; f excludes a's talent.
local function layout(version, prefix)
	local function node(name, fields)
		local result = {
			widget_name = prefix .. name,
			talent = "talent_" .. name,
			cost = 1,
			max_points = 1,
			parents = { prefix .. "start" },
			requirements = { min_points_spent = 0 },
		}
		for key, value in pairs(fields or {}) do
			result[key] = value
		end
		return result
	end
	return {
		version = version,
		nodes = {
			node("start", { type = "start", cost = 0, parents = {} }),
			node("a"),
			node("b", { parents = { prefix .. "a" } }),
			node("c", { requirements = { exclusive_group = "blitz" } }),
			node("d", { max_points = 2 }),
			node("e", { requirements = { exclusive_group = "blitz" } }),
			node("f", { requirements = { incompatible_talent = "talent_a" } }),
		},
	}
end
local LAYOUTS = { tree = layout(3, ""), spec = layout(1, "s_") }
local function load_layout(path)
	return assert(LAYOUTS[path], path)
end

-- The TalentLayoutParser members the planner calls, with the semantics of
-- talent_layout_parser.lua:33-113 (pack, unpack without the version revalidation), :176-195 (filter),
-- :212-271 (connection to the start node) and :784-798 (points).
local parser = {}
function parser.pack_backend_data(talent_layout, selected_nodes)
	local parts = {}
	for i, node in ipairs(talent_layout.nodes) do
		local data = selected_nodes[node.widget_name]
		local tier = data and data.tier or 0
		if tier > 0 then
			parts[#parts + 1] = string.format("%i|%i|%i", i - 1, tier * (node.cost or 1), data.choice or 0)
		end
	end
	return string.format("%i;%s", talent_layout.version, table.concat(parts, ","))
end
function parser.unpack_backend_data(talent_layout, backend_data, selected_nodes)
	local at = backend_data:find(";")
	for index, cost, choice in backend_data:sub(at + 1):gmatch("(%d+)|(%d+)|?(%d*)") do
		local node = talent_layout.nodes[tonumber(index) + 1]
		if node then
			local tier = node.cost == 0 and 1 or tonumber(cost) / (node.cost or 1)
			if tier % 1 == 0 then
				selected_nodes[node.widget_name] = { tier = tier, choice = tonumber(choice) or 0 }
			end
		end
	end
end
function parser.filter_layout_talents(profile, layout_key, selected_nodes)
	local out = {}
	local path = profile.archetype[layout_key]
	if path then
		for _, node in ipairs(load_layout(path).nodes) do
			local data = selected_nodes[node.widget_name]
			if data then
				out[node.widget_name] = { tier = data.tier, choice = data.choice }
			end
		end
	end
	return out
end
function parser.is_talent_selection_valid(profile, layout_key, selected_nodes)
	local path = profile.archetype[layout_key]
	if not path then
		return true
	end
	local by_name = {}
	for _, node in ipairs(load_layout(path).nodes) do
		by_name[node.widget_name] = node
	end
	local function reaches_start(node, seen)
		seen[node.widget_name] = true
		for _, parent_name in ipairs(node.parents) do
			local parent = by_name[parent_name]
			if parent and not seen[parent_name] then
				if parent.type == "start" then
					return true
				elseif selected_nodes[parent_name] and reaches_start(parent, seen) then
					return true
				end
			end
		end
		return false
	end
	for name in pairs(selected_nodes) do
		if by_name[name] and not reaches_start(by_name[name], {}) then
			return false
		end
	end
	return true
end
function parser.node_points_spent(talent_layout, selected_nodes)
	local total = 0
	for _, node in ipairs(talent_layout.nodes) do
		local data = selected_nodes[node.widget_name]
		if data then
			total = total + data.tier * node.cost
		end
	end
	return total
end

-- Archetype fields from scripts/settings/archetype/archetypes/*.lua.
local HUMAN = { name = "veteran", breed = "human", talent_layout_file_path = "tree" }
local BROKER = {
	name = "broker",
	breed = "human",
	talent_layout_file_path = "tree",
	specialization_talent_layout_file_path = "spec",
}

-- Gear list entries as the account gear endpoint returns them (masterDataInstance.id and .overrides,
-- characterId, slots; router_core.lua:439-445 serves the same shape offline).
local function gear(master, owner, slots, overrides)
	return { masterDataInstance = { id = master, overrides = overrides }, characterId = owner, slots = slots }
end
local LASGUN = "content/items/weapons/lasgun"
local PISTOL = "content/items/weapons/laspistol"
local GOLD = "content/items/skins/gold"
local CAMO = "content/items/skins/camo"
local RED = "content/items/skins/red"
local BLUE = "content/items/skins/blue"
local SKULL = "content/items/trinkets/skull"
local BONE = "content/items/trinkets/bone"
-- items.lua:440-441
local UNUSED = "content/items/weapons/player/trinkets/unused_trinket"
local EMPTY = "content/items/weapons/player/trinkets/empty_trinket"
-- A weapon's trinket slots below its attachments, as items.lua:457-499 finds them.
local function trinket_mounts(first, second)
	return { receiver = { slot_trinket_1 = { item = first } }, stock = { slot_trinket_2 = { item = second } } }
end
-- Master items with slots, breeds, archetypes (items.lua:1254-1257,1337-1352), weapon templates and
-- skin restrictions (inventory_weapon_cosmetics_view.lua:868-877), and preview items (items.lua:517-522).
-- Camo's preview marks the first trinket slot unused, so with camo a trinket goes on the second.
local CATALOGUE = {
	[LASGUN] = {
		slots = { "slot_primary" },
		breeds = { "human" },
		weapon_template = "lasgun_p1_m1",
		attachments = trinket_mounts(EMPTY, EMPTY),
	},
	[PISTOL] = {
		slots = { "slot_secondary" },
		breeds = { "human" },
		weapon_template = "laspistol_p1_m1",
		attachments = trinket_mounts(EMPTY, EMPTY),
	},
	["content/items/gear/head_hat"] = { slots = { "slot_gear_head" } },
	["content/items/weapons/ogryn_club"] = { slots = { "slot_primary" }, breeds = { "ogryn" } },
	["content/items/curio"] = { slots = { "slot_attachment_1" }, breeds = { "human" } },
	["content/items/curio_any"] = { slots = { "slot_attachment_1", "slot_attachment_2", "slot_attachment_3" } },
	["content/items/emote"] = {
		slots = {
			"slot_animation_emote_1",
			"slot_animation_emote_2",
			"slot_animation_emote_3",
			"slot_animation_emote_4",
			"slot_animation_emote_5",
		},
	},
	["content/items/pose"] = { slots = { "slot_animation_end_of_round" } },
	["content/items/frame"] = { slots = { "slot_portrait_frame" } },
	["content/items/title"] = { slots = { "slot_character_title" }, archetypes = { "veteran" } },
	["content/items/insignia_zealot"] = { slots = { "slot_insignia" }, archetypes = { "zealot" } },
	[GOLD] = { slots = { "slot_weapon_skin" }, weapon_template_restriction = { "lasgun_p1_m1" } },
	[CAMO] = {
		slots = { "slot_weapon_skin" },
		weapon_template_restriction = { "lasgun_p1_m1" },
		preview_item = "content/items/skins/camo_preview",
	},
	["content/items/skins/camo_preview"] = { attachments = trinket_mounts({ name = UNUSED }, EMPTY) },
	[RED] = { slots = { "slot_weapon_skin" }, weapon_template_restriction = { "autogun_p1_m1" } },
	[SKULL] = { slots = { "slot_trinket_1", "slot_trinket_2" } },
	[BONE] = { slots = { "slot_trinket_1", "slot_trinket_2" } },
}

local function profile(id, archetype, fields)
	local result = {
		character_id = id,
		name = "Operative " .. id:sub(-1),
		archetype = archetype,
		talent_points = 2,
		current_level = 30,
		expertise_points = 1,
		loadout_item_ids = { slot_primary = "gear-old-primary", slot_secondary = "gear-pistol" },
		selected_nodes = { c = { tier = 1, choice = 0 } },
	}
	for key, value in pairs(fields or {}) do
		result[key] = value
	end
	return result
end

local live
local function reset_live(profiles)
	live = {
		profiles = profiles or { profile(OPERATIVE, HUMAN) },
		gear = {
			["gear-old-primary"] = gear(LASGUN, OPERATIVE),
			["gear-primary"] = gear(LASGUN, OPERATIVE),
			["gear-pistol"] = gear(PISTOL, OPERATIVE, nil, {
				slot_weapon_skin = BLUE,
				attachments = { receiver = { slot_trinket_1 = { item = SKULL } } },
			}),
			["gear-hat"] = gear("content/items/gear/head_hat", nil),
			["gear-other"] = gear(LASGUN, OTHER),
			["gear-club"] = gear("content/items/weapons/ogryn_club", nil),
			["gear-curio"] = gear("content/items/curio", OPERATIVE),
			["gear-curio-a"] = gear("content/items/curio_any", OPERATIVE),
			["gear-curio-b"] = gear("content/items/curio_any", OPERATIVE),
			["gear-emote"] = gear("content/items/emote", nil),
			["gear-pose"] = gear("content/items/pose", nil),
			["gear-frame"] = gear("content/items/frame", nil, { "slot_portrait_frame" }),
			["gear-skin-gold"] = gear(GOLD, nil, { "slot_weapon_skin" }),
			["gear-skin-camo"] = gear(CAMO, nil, { "slot_weapon_skin" }),
			["gear-skin-red"] = gear(RED, nil, { "slot_weapon_skin" }),
			["gear-skull"] = gear(SKULL, nil, { "slot_trinket_1", "slot_trinket_2" }),
			["gear-bone-other"] = gear(BONE, OTHER, { "slot_trinket_1", "slot_trinket_2" }),
		},
		catalogue = CATALOGUE,
		-- player_progression_unlocks.lua:10-12
		unlocks = { gadget_slot_1 = 8, gadget_slot_2 = 16, gadget_slot_3 = 24 },
		parser = parser,
		layout = load_layout,
	}
end

local function skips(entry)
	local out = {}
	for _, skip in ipairs(entry.skipped) do
		out[skip.what] = skip.reason
	end
	return out
end

-- Skipped weapon cosmetics as "what weapon: reason", in plan order.
local function weapon_skips(entry)
	local out = {}
	for _, skip in ipairs(entry.skipped) do
		out[#out + 1] = skip.what .. " " .. skip.weapon .. ": " .. skip.reason
	end
	return out
end

local function short_name(master)
	return (master:match("[^/]+$"))
end

describe("FullSoloSync plan", function()
	before_each(function()
		reset_live()
	end)

	it(
		"equips online gear in a new slot assignment and skips offline-only, foreign, wrong-slot and wrong-breed gear",
		function()
			local plan = Plan.build({
				characters = {
					[OPERATIVE] = {
						inventory = {
							slot_primary = "gear-primary",
							slot_secondary = "gear-pistol",
							slot_gear_head = "gear-hat",
							slot_attachment_1 = "gear-offline-only",
							slot_attachment_2 = "gear-curio",
							slot_attachment_3 = "gear-other",
							slot_gear_extra_cosmetic = "gear-club",
						},
					},
				},
			}, live)
			assert.are.equal(1, #plan.operatives)
			local entry = plan.operatives[1]
			assert.are.same({ slot_primary = "gear-primary", slot_gear_head = "gear-hat" }, entry.gear)
			assert.are.same({
				slot_attachment_1 = "not in your online inventory",
				slot_attachment_2 = "does not fit this slot",
				slot_attachment_3 = "belongs to another operative",
				slot_gear_extra_cosmetic = "does not fit this slot",
			}, skips(entry))
			assert.is_true(Plan.has_changes(plan))
		end
	)

	it("leaves a slot emptied offline as it is online and names it when the online slot is filled", function()
		live.profiles[1].loadout_item_ids.slot_gear_head = "gear-hat"
		local plan = Plan.build(
			{ characters = { [OPERATIVE] = { inventory = { slot_gear_head = false, slot_attachment_1 = false } } } },
			live
		)
		local entry = plan.operatives[1]
		assert.are.same({}, entry.gear)
		assert.are.same({ slot_gear_head = "emptied offline; FullSoloSync doesn't empty slots online" }, skips(entry))
		assert.is_false(Plan.has_changes(plan))
	end)

	it("equips the online gear of an always-owned item in place of the gear the offline router added", function()
		local plan = Plan.build({
			master_gear = {
				["gear-added-frame"] = "content/items/frame",
				["gear-added-pose"] = "content/items/pose_not_held_online",
			},
			characters = {
				[OPERATIVE] = {
					inventory = {
						slot_portrait_frame = "gear-added-frame",
						slot_animation_end_of_round = "gear-added-pose",
					},
				},
			},
		}, live)
		local entry = plan.operatives[1]
		assert.are.same({ slot_portrait_frame = "gear-frame" }, entry.gear)
		assert.are.same({ slot_animation_end_of_round = "not in your online inventory" }, skips(entry))
	end)

	it("skips gear whose master item names another breed", function()
		local catalogue =
			{ ["content/items/weapons/ogryn_club"] = { slots = { "slot_primary" }, breeds = { "ogryn" } } }
		live.catalogue = catalogue
		local plan = Plan.build({ characters = { [OPERATIVE] = { inventory = { slot_primary = "gear-club" } } } }, live)
		assert.are.same({}, plan.operatives[1].gear)
		assert.are.same({ slot_primary = "does not fit this operative" }, skips(plan.operatives[1]))
	end)

	it("plans talents within the online points and skips trees over them or not connected", function()
		live.profiles = { profile(OPERATIVE, HUMAN), profile(OTHER, HUMAN) }
		local plan = Plan.build({
			characters = {
				[OPERATIVE] = { vocation = { talents = "3;1|1|0,2|1|0" } },
				[OTHER] = { vocation = { talents = "3;1|1|0,2|1|0,3|1|0" } },
			},
		}, live)
		assert.are.equal(2, #plan.operatives)
		local within, over = plan.operatives[1], plan.operatives[2]
		assert.are.same(
			{ a = { tier = 1, choice = 0 }, b = { tier = 1, choice = 0 } },
			within.talents.talents.node_tiers
		)
		assert.are.equal(LAYOUTS.tree, within.talents.talents.layout)
		assert.are.same({}, within.skipped)
		assert.is_nil(over.talents.talents)
		assert.are.same({ talents = "needs 3 points, the online operative has 2" }, skips(over))

		plan = Plan.build({ characters = { [OPERATIVE] = { vocation = { talents = "3;2|1|0" } } } }, live)
		assert.are.same({ talents = "talents not connected to the start" }, skips(plan.operatives[1]))
		plan = Plan.build({ characters = { [OPERATIVE] = { vocation = { talents = "2;1|1|0" } } } }, live)
		assert.are.same({ talents = "saved for another talent layout" }, skips(plan.operatives[1]))
	end)

	it("checks the specialization tree against the expertise points", function()
		live.profiles = { profile(OPERATIVE, BROKER) }
		local plan = Plan.build({
			characters = { [OPERATIVE] = { vocation = { talents = "3;3|1|0", expertise = "1;1|1|0,2|1|0" } } },
		}, live)
		assert.are.same(
			{ ["specialization talents"] = "needs 2 points, the online operative has 1" },
			skips(plan.operatives[1])
		)
		assert.is_false(Plan.has_changes(plan), "the unchanged class tree counts as a change")
	end)

	it("leaves out operatives the save created or deleted, and ones the online account lacks", function()
		live.profiles = { profile(CREATED, HUMAN), profile(DELETED, HUMAN) }
		local changed = { inventory = { slot_primary = "gear-primary" }, vocation = { talents = "3;1|1|0" } }
		local plan = Plan.build({
			characters = { [CREATED] = changed, [DELETED] = changed, [OTHER] = changed },
			created = { [CREATED] = { character = {}, gear = {} } },
			deleted = { [DELETED] = true },
		}, live)
		assert.are.same({}, plan.operatives)
	end)

	it("equips emotes, the pose, frame, insignia and title the account owns, and lets emote slots share", function()
		live.profiles[1].loadout_item_ids.slot_animation_emote_2 = "gear-emote"
		live.gear["gear-title"] = gear("content/items/title", nil)
		live.gear["gear-insignia"] = gear("content/items/insignia_zealot", nil)
		local plan = Plan.build({
			characters = {
				[OPERATIVE] = {
					inventory = {
						slot_animation_emote_1 = "gear-emote",
						slot_animation_emote_2 = "gear-emote",
						slot_animation_emote_3 = "gear-emote-offline",
						slot_animation_end_of_round = "gear-pose",
						slot_portrait_frame = "gear-frame",
						slot_character_title = "gear-title",
						slot_insignia = "gear-insignia",
						slot_body_hair = "gear-hat",
					},
				},
			},
		}, live)
		local entry = plan.operatives[1]
		assert.are.same({
			slot_animation_emote_1 = "gear-emote",
			slot_animation_end_of_round = "gear-pose",
			slot_character_title = "gear-title",
			slot_portrait_frame = "gear-frame",
		}, entry.gear)
		assert.are.same({
			slot_animation_emote_3 = "not in your online inventory",
			slot_body_hair = "not part of a build",
			slot_insignia = "does not fit this operative",
		}, skips(entry))
		assert.are.equal(
			"Operative 2\nChanges emote 1: emote, end-of-round pose: pose, title: title, portrait frame: frame\n"
				.. "Keeps emote 3 (not in your online inventory), body hair (not part of a build), "
				.. "insignia (does not fit this operative)",
			Plan.describe(plan, short_name)
		)
	end)

	it("attaches saved weapon skins and trinkets the account owns and removes cleared ones", function()
		local plan = Plan.build({
			weapon_skins = { ["gear-primary"] = GOLD, ["gear-pistol"] = "" },
			weapon_trinkets = {
				["gear-primary"] = { ["receiver.slot_trinket_1"] = SKULL },
				["gear-pistol"] = { ["receiver.slot_trinket_1"] = "" },
			},
		}, live)
		assert.are.equal(1, #plan.operatives)
		local entry = plan.operatives[1]
		assert.are.equal(OPERATIVE, entry.character_id, "the operative's weapons went elsewhere")
		local trinket_point = "attachments.receiver.slot_trinket_1.item"
		assert.are.same({
			{ kind = "weapon skin", weapon = "gear-pistol", weapon_item = PISTOL, attach_point = "slot_weapon_skin" },
			{ kind = "weapon trinket", weapon = "gear-pistol", weapon_item = PISTOL, attach_point = trinket_point },
			{
				kind = "weapon skin",
				weapon = "gear-primary",
				weapon_item = LASGUN,
				attach_point = "slot_weapon_skin",
				gear = "gear-skin-gold",
				item = GOLD,
			},
			{
				kind = "weapon trinket",
				weapon = "gear-primary",
				weapon_item = LASGUN,
				attach_point = trinket_point,
				gear = "gear-skull",
				item = SKULL,
			},
		}, entry.cosmetics)
		assert.are.same({}, entry.skipped)
		assert.is_true(Plan.has_changes(plan))
		assert.are.equal(
			"Operative 2\nChanges weapon skin on laspistol: removed, weapon trinket on laspistol: removed, "
				.. "weapon skin on lasgun: gold, weapon trinket on lasgun: skull",
			Plan.describe(plan, short_name)
		)
	end)

	it("skips weapon cosmetics the online account cannot take and leaves what a weapon already shows", function()
		live.gear["gear-lasgun-3"] = gear(LASGUN, OPERATIVE)
		local plan = Plan.build({
			weapon_skins = {
				["gear-hat"] = GOLD,
				["gear-lasgun-3"] = "content/items/skins/unowned",
				["gear-offline-weapon"] = GOLD,
				["gear-old-primary"] = CAMO,
				["gear-other"] = GOLD,
				["gear-pistol"] = BLUE,
				["gear-primary"] = RED,
			},
			weapon_trinkets = {
				["gear-old-primary"] = { ["receiver.slot_trinket_1"] = SKULL },
				["gear-pistol"] = { ["receiver.slot_trinket_1"] = SKULL },
				["gear-primary"] = { ["receiver.slot_trinket_1"] = BONE },
			},
		}, live)
		assert.are.equal(2, #plan.operatives)
		local entry, account = plan.operatives[1], plan.operatives[2]
		-- Camo moves the trinket to the second slot (items.lua:517-546), which the save did not use.
		assert.are.same({
			{
				kind = "weapon skin",
				weapon = "gear-old-primary",
				weapon_item = LASGUN,
				attach_point = "slot_weapon_skin",
				gear = "gear-skin-camo",
				item = CAMO,
			},
		}, entry.cosmetics)
		assert.are.same({
			"weapon skin gear-lasgun-3: not in your online inventory",
			"weapon trinket gear-old-primary: not the weapon's trinket slot",
			"weapon skin gear-primary: does not fit this weapon",
			"weapon trinket gear-primary: not in your online inventory",
		}, weapon_skips(entry))
		assert.are.equal("account", account.character_id)
		assert.are.same({}, account.cosmetics)
		assert.are.same({
			"weapon skin gear-hat: not a weapon",
			"weapon skin gear-offline-weapon: the weapon is not in your online inventory",
			"weapon skin gear-other: its operative is not synced",
		}, weapon_skips(account))
		assert.are.equal(
			"Account weapons\nKeeps weapon skin on head_hat (not a weapon), "
				.. "weapon skin on a weapon (the weapon is not in your online inventory), "
				.. "weapon skin on lasgun (its operative is not synced)",
			Plan.describe({ operatives = { account } }, short_name)
		)
	end)

	it("skips curio slots the online operative has not unlocked at its level", function()
		live.profiles = { profile(OPERATIVE, HUMAN, { current_level = 15 }) }
		local plan = Plan.build({
			characters = {
				[OPERATIVE] = { inventory = { slot_attachment_1 = "gear-curio-a", slot_attachment_2 = "gear-curio-b" } },
			},
		}, live)
		local entry = plan.operatives[1]
		assert.are.same({ slot_attachment_1 = "gear-curio-a" }, entry.gear)
		assert.are.same({ slot_attachment_2 = "opens at level 16, the online operative is level 15" }, skips(entry))
		live.profiles = { profile(OPERATIVE, HUMAN, { current_level = 16 }) }
		plan =
			Plan.build({ characters = { [OPERATIVE] = { inventory = { slot_attachment_2 = "gear-curio-b" } } } }, live)
		assert.are.same({ slot_attachment_2 = "gear-curio-b" }, plan.operatives[1].gear)
	end)

	it("never wears one gear id in two slots of the resulting loadout", function()
		-- Online curio a sits in slot 1; offline it moved to slot 2 behind an offline-only curio.
		live.profiles[1].loadout_item_ids.slot_attachment_1 = "gear-curio-a"
		local plan = Plan.build({
			characters = {
				[OPERATIVE] = {
					inventory = { slot_attachment_1 = "gear-offline-only", slot_attachment_2 = "gear-curio-a" },
				},
			},
		}, live)
		local entry = plan.operatives[1]
		assert.are.same({}, entry.gear)
		assert.are.equal(0, entry.changes)
		assert.are.same({
			slot_attachment_1 = "not in your online inventory",
			slot_attachment_2 = "already worn in another slot",
		}, skips(entry))

		-- A swap moves both curios at once and stays valid.
		live.profiles[1].loadout_item_ids.slot_attachment_2 = "gear-curio-b"
		plan = Plan.build({
			characters = {
				[OPERATIVE] = { inventory = { slot_attachment_1 = "gear-curio-b", slot_attachment_2 = "gear-curio-a" } },
			},
		}, live)
		assert.are.same(
			{ slot_attachment_1 = "gear-curio-b", slot_attachment_2 = "gear-curio-a" },
			plan.operatives[1].gear
		)
	end)

	it(
		"skips trees the stock builder refuses: a node over its rank, an exclusive pair, incompatible talents",
		function()
			local cases = {
				{ "3;1|2|0", "a talent above its maximum rank" },
				{ "3;3|1|0,5|1|0", "two talents of one exclusive group" },
				{ "3;1|1|0,6|1|0", "two incompatible talents" },
			}
			for _, case in ipairs(cases) do
				local plan = Plan.build({ characters = { [OPERATIVE] = { vocation = { talents = case[1] } } } }, live)
				assert.is_nil(plan.operatives[1].talents.talents, case[1])
				assert.are.same({ talents = case[2] }, skips(plan.operatives[1]), case[1])
			end
			local plan = Plan.build({ characters = { [OPERATIVE] = { vocation = { talents = "3;4|2|0" } } } }, live)
			assert.are.same({ d = { tier = 2, choice = 0 } }, plan.operatives[1].talents.talents.node_tiers)
		end
	)
end)

describe("FullSoloSync prepare", function()
	local state = { characters = { [OPERATIVE] = { inventory = { slot_primary = "gear-primary" } } } }

	local function slot(generation, fields)
		local value =
			{ version = 1, generation = generation, capture_sha256 = "c", account_sub = ACCOUNT, state = state }
		for key, field in pairs(fields or {}) do
			value[key] = field
		end
		return encode(value)
	end

	local function prepare(slots, fields)
		files = { [dir .. "FULLSOLO_SAVE"] = "fullsolo-local-save\n" }
		for name, bytes in pairs(slots) do
			files[dir .. name] = bytes
		end
		reset_live()
		local env = { io = mock_io, json = json, dir = dir, account_id = ACCOUNT }
		for key, value in pairs(live) do
			env[key] = value
		end
		for key, value in pairs(fields or {}) do
			env[key] = value
		end
		return Plan.prepare(env)
	end

	it("plans from the newest valid slot of the signed-in account", function()
		local plan = prepare({ ["slot-a.json"] = slot(2), ["slot-b.json"] = slot(1, { state = {} }) })
		assert.are.same({ slot_primary = "gear-primary" }, plan.operatives[1].gear)
		plan = prepare({ ["slot-a.json"] = "{trunc", ["slot-b.json"] = slot(1) })
		assert.are.equal(1, #plan.operatives, "a torn older slot hid the valid one")
	end)

	it("treats a slot whose state breaks the offline loader's rules as damaged", function()
		local inventory = { slot_gear_head = "gear-hat" }
		local damaged = {
			{ deleted = false, characters = { [OPERATIVE] = { inventory = inventory } } },
			{ deleted = { [OTHER] = 1 }, characters = { [OPERATIVE] = { inventory = inventory } } },
			{ created = { [CREATED] = "x" }, characters = { [OPERATIVE] = { inventory = inventory } } },
			{ characters = { [OPERATIVE] = { inventory = inventory, wallet = 5 } } },
			{ weapon_skins = { ["gear-primary"] = 5 }, characters = { [OPERATIVE] = { inventory = inventory } } },
			{ weapon_trinkets = { ["gear-primary"] = { ["receiver.barrel"] = SKULL } } },
			{ characters = { [OPERATIVE] = { inventory = { slot_gear_head = 7 } } } },
			{ characters = { [OPERATIVE] = { vocation = { talents = "3;", extra = "x" } } } },
			{ characters = { [OPERATIVE] = { character_height = 0 } } },
			{ characters = { inventory } },
		}
		for index, broken in ipairs(damaged) do
			local plan, reason = prepare({ ["slot-a.json"] = slot(2, { state = broken }) })
			assert.is_nil(plan, index)
			assert.are.equal("no valid save slot", reason, index)
			-- The offline loader falls back to the intact older slot; so does the plan.
			plan = prepare({ ["slot-a.json"] = slot(2, { state = broken }), ["slot-b.json"] = slot(1) })
			assert.are.same({ slot_primary = "gear-primary" }, plan.operatives[1].gear, index)
			assert.are.equal(ACCOUNT, plan.account)
		end
	end)

	it("plans nothing for another account", function()
		local plan, reason = prepare({ ["slot-a.json"] = slot(1) }, { account_id = "someone-else" })
		assert.is_nil(plan)
		assert.are.equal("the save belongs to another account", reason)
		assert.is_nil((prepare({ ["slot-a.json"] = slot(1) }, { account_id = false })))
	end)

	it("plans nothing while FullSoloOffline is loaded", function()
		local plan, reason = prepare({ ["slot-a.json"] = slot(1) }, { offline = true })
		assert.is_nil(plan)
		assert.are.equal("FullSoloOffline is loaded", reason)
	end)

	it("plans nothing from a missing, damaged or ambiguous save", function()
		local cases = {
			{ {}, "no save slot" },
			{ { ["slot-a.json"] = "{trunc", ["slot-b.json"] = "" }, "no valid save slot" },
			{ { ["slot-a.json"] = slot(1, { generation = 0 }) }, "no valid save slot" },
			{ { ["slot-a.json"] = slot(1, { state = "x" }) }, "no valid save slot" },
			{ { ["slot-a.json"] = slot(3), ["slot-b.json"] = slot(3) }, "both save slots hold the same generation" },
			{
				{ ["slot-a.json"] = slot(2), ["slot-b.json"] = slot(1, { version = 2 }) },
				"unsupported save version in slot-b.json",
			},
			{
				{ ["slot-a.json"] = slot(2), ["slot-b.json"] = slot(1, { account_sub = "someone-else" }) },
				"the save slots belong to different bindings",
			},
		}
		for _, case in ipairs(cases) do
			local plan, reason = prepare(case[1])
			assert.is_nil(plan)
			assert.are.equal(case[2], reason)
		end
		files = {}
		assert.are.same({ nil, "no local save" }, { Plan.read_save(mock_io, json, dir) })
		files = { [dir .. "FULLSOLO_SAVE"] = "something else", [dir .. "slot-a.json"] = slot(1) }
		assert.are.same({ nil, "save marker unreadable or unexpected" }, { Plan.read_save(mock_io, json, dir) })
	end)
end)

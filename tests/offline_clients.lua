-- Run from the repository root: luajit tests/offline_clients.lua.
-- Contract test: the game's own backend clients, loaded from the decompiled source, build every
-- save-writing request and parse the router's answers. Only Managers.backend (forwarding to the router)
-- and the engine globals the loaded modules touch are stood in. A Darktide patch that changes a path,
-- method, body or response field the clients use fails here. Only synthetic data; no account exports or
-- original transport are opened. DARKTIDE_SOURCE names the decompiled checkout (default ../Darktide-Source-Code).
dofile("tests/dml.lua")
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local Creation = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/creation.lua")
local Stores = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua")
local failures = 0
local function check(condition, message)
	if not condition then
		failures = failures + 1
		io.stderr:write("FAIL ", message, "\n")
	end
end

local root = os.getenv("DARKTIDE_SOURCE") or "../Darktide-Source-Code"
local probe = io.open(root .. "/scripts/foundation/utilities/promise.lua", "rb")
if not probe then
	io.stderr:write("FAIL decompiled source not found at ", root, " (set DARKTIDE_SOURCE)\n")
	os.exit(1)
end
probe:close()

-- require("scripts/...") loads the decompiled file: its UTF-8 BOM stripped, its path as chunkname.
table.insert(package.loaders, 2, function(name)
	if name:sub(1, 8) ~= "scripts/" then
		return nil
	end
	local file = io.open(root .. "/" .. name .. ".lua", "rb")
	if not file then
		return "\n\tno decompiled file " .. name .. ".lua under " .. root
	end
	local bytes = file:read("*a")
	file:close()
	if bytes:sub(1, 3) == "\239\187\191" then
		bytes = bytes:sub(4)
	end
	return assert(loadstring(bytes, "@" .. name .. ".lua"))
end)

-- Engine globals the loaded modules touch, each verified at e46b8926c.
Application = {} -- error.lua:15,26 assign Application.warning and Application.error into it.
BUILD = "release" -- error.lua:16,27 and promise.lua:274: release skips console_send and Script.do_error_break.
local engine_logs = {}
local function engine_log(category, message, ...)
	engine_logs[#engine_logs + 1] = tostring(category) .. " " .. tostring(message) .. " " .. table.concat({ ... }, " ")
end
-- log.lua:207-275 binds Log.error, Log.warning, Log.info and Log.debug (category, format, ...).
Log = { error = engine_log, warning = engine_log, info = engine_log, debug = engine_log }
-- parameter_resolver.lua:7 and default_dev_parameters.lua:4635-4637 (default false), read at commendations.lua:41.
DevParameters = { disable_achievement_backend_update = false }

require("scripts/foundation/utilities/error")
require("scripts/foundation/utilities/class")
require("scripts/foundation/utilities/settings") -- the global settings() fallback_items.lua:72 calls.
require("scripts/foundation/utilities/table")
require("scripts/foundation/utilities/string") -- string.starts_with in backend_utilities.lua:192 and fetch_link.
-- Game modules the clients require at load but the tested functions never call: crafting_settings.lua
-- (Items; rarity_settings.lua:37 needs the engine's Color) and mastery.lua:5,7. Any use fails loudly.
for _, name in ipairs({
	"scripts/utilities/items",
	"scripts/settings/item/rarity_settings",
	"scripts/utilities/mastery",
	"scripts/settings/ui/ui_settings",
}) do
	package.loaded[name] = setmetatable({}, {
		__index = function(_, key)
			error("stand-in " .. name .. "." .. tostring(key), 2)
		end,
	})
end
local Promise = require("scripts/foundation/utilities/promise")
local MasterItems = require("scripts/backend/master_items")
local CraftingSettings = require("scripts/settings/item/crafting_settings")
local clients = {}
for name, path in pairs({
	account = "account",
	characters = "characters",
	commendations = "commendations",
	contracts = "contracts",
	crafting = "crafting",
	gear = "gear",
	grudge_marks = "grudge_marks",
	mastery = "mastery",
	player_rewards = "player_rewards",
	store = "store",
	tracks = "tracks",
	wallet = "wallet",
}) do
	clients[name] = require("scripts/backend/" .. path)
end

-- Synthetic dataset, built as tests/offline_crafting_spec.lua, offline_rewards_spec.lua, offline_stores_spec.lua and
-- offline_penances_spec.lua build theirs.
local function id(n)
	return string.format("00000000-0000-0000-0000-%012x", n)
end
local account_id, veteran_id, template_id, dauntless_id = id(1), id(2), id(3), id(4)
-- Gear ids in version 4 form, as the game mints them; Router.migrate_gear_ids rewrites other forms on load.
local function gear_id(n)
	return string.format("00000000-0000-4000-8000-%012x", n)
end
local axe_gear, lasgun_gear, small_gear = gear_id(0x101), gear_id(0x102), gear_id(0x103)
local gadget_gear, insignia_gear = gear_id(0x104), gear_id(0x105)
local axe_track, lasgun_track = id(0x201), id(0x202)
local penance_track = "dec942ce-b6ba-439c-95e2-022c5d71394d" -- achievements_manager.lua:679
local character_path = "/data/" .. account_id .. "/characters/"
local data, manifest = {}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
local function entry(name, path, body)
	data[name] = body
	manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
end
for _, name in ipairs(Router.required) do
	entry(name, "/fixture/" .. name, {})
end
manifest.files["authentication.json"] = { kind = "promise" }
manifest.files["selected_character.json"] = { kind = "promise" }
data.authentication = { sub = account_id, account_name = "synthetic" }
data.selected_character = veteran_id
data.account = { sub = account_id, characterSlots = 5, rename = {} }
manifest.files["account.json"].request_path = "/data/" .. account_id .. "/account"
-- account.lua:131-145 GET <account>/data/core.
entry("account_core", "/data/" .. account_id .. "/account/data/core", {
	data = {
		{
			typePath = { "core" },
			value = {
				selected_character = veteran_id,
				has_created_first_character = true,
				has_completed_onboarding = true,
			},
		},
	},
})
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = {} }
entry("characters", "/data/" .. account_id .. "/characters", {
	characters = {
		{
			id = veteran_id,
			archetype = "veteran",
			inventory = { slot_primary = axe_gear, slot_attachment_1 = gadget_gear },
			name = "a",
			gender = "male",
			selected_voice = "v",
			character_height = 1,
			lore = {},
		},
		{
			id = template_id,
			archetype = "zealot",
			inventory = { slot_insignia = insignia_gear },
			name = "b",
			gender = "male",
			selected_voice = "v",
			character_height = 1,
			lore = {},
		},
		-- dauntless_archetype.lua:52-58 at 53cc427f: female only, the one archetype with a second body build.
		{
			id = dauntless_id,
			archetype = "dauntless",
			body_build = "standard",
			inventory = {},
			name = "c",
			gender = "female",
			selected_voice = "v",
			character_height = 1,
			lore = {},
		},
	},
})
local curve = {}
for level = 1, 30 do
	curve[level] = (level - 1) * 1000
end
entry("experience_table_character", "/data/experience-table/character", { levelCurve = curve })
data.progression = {
	progressionInfo = {
		{
			id = veteran_id,
			type = "character",
			currentLevel = 30,
			talentPoints = 30,
			expertisePoints = 0,
			currentXp = 29000,
			currentXpInLevel = 0,
			neededXpForNextLevel = -1,
		},
	},
}
-- characters.lua:204-208,354,382 GET <characters>/<id>/data/narrative.
entry("character_narrative." .. veteran_id, character_path .. veteran_id .. "/data/narrative", { data = {} })
data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
data.game_settings = { properties = {} }
data.version_status = { allowed = true }
-- Account wallets (wallet.lua:22-28). owner names the account: offer.lua:76 posts to wallet.owner, and
-- store_service.lua:288-304,366-381 hands make_purchase an account wallet for credits and marks.
entry("account_wallets", "/data/" .. account_id .. "/account/wallets", {
	wallets = {
		{ owner = account_id, balance = { type = "credits", amount = 100000 }, lastTransactionId = 1 },
		{ owner = account_id, balance = { type = "marks", amount = 1000 }, lastTransactionId = 1 },
		{ owner = account_id, balance = { type = "plasteel", amount = 400 }, lastTransactionId = 1 },
		{ owner = account_id, balance = { type = "diamantine", amount = 100 }, lastTransactionId = 1 },
	},
})
for name, suffix in pairs({
	character_access = "/access",
	character_difficulty = "/difficulty",
	character_journey_skip = "/campaigns/player-journey/skip",
}) do
	entry(name .. "." .. template_id, character_path .. template_id .. suffix, { access = {} })
end

-- Catalogue shapes as master_items_download holds them (fact sheet section 3).
local weapons = {
	shivs = "content/items/weapons/player/melee/dual_shivs_p1_m1",
	autogun = "content/items/weapons/player/ranged/autogun_p1_m1",
	axe = "content/items/weapons/player/melee/combataxe_p2_m1",
	lasgun = "content/items/weapons/player/ranged/lasgun_p1_m1",
}
local frame, trinket, track_frame = "frame_a", "trinket_a", "frame_b"
local catalogue = {
	insignia = { slots = { "slot_insignia" } },
	face = { slots = { "slot_body_face" }, always_owned = true },
	[frame] = { slots = { "slot_portrait_frame" } },
	[trinket] = { slots = { "slot_trinket_1" } },
	[track_frame] = { slots = { "slot_portrait_frame" } },
}
local templates, unlock_level = {}, { shivs = 1, autogun = 1, axe = 2, lasgun = 5 }
for short, master in pairs(weapons) do
	local melee = master:find("/melee/", 1, true) ~= nil
	catalogue[master] = {
		slots = { melee and "slot_primary" or "slot_secondary" },
		weapon_template = short .. "_template",
		trait_category = "bespoke_" .. short,
		item_type = melee and "WEAPON_MELEE" or "WEAPON_RANGED",
	}
	templates[short .. "_template"] = { base_stats = { a = {}, b = {}, c = {}, d = {}, e = {} } }
	for index = 1, 3 do
		catalogue["content/items/traits/bespoke_" .. short .. "/blessing_" .. index] = { item_type = "TRAIT" }
	end
end
catalogue[weapons.axe].parent_pattern = "combataxe_p2"
catalogue[weapons.lasgun].parent_pattern = "lasgun_p1"
local function perk(kind, n)
	return "content/items/perks/" .. kind .. "_common/perk_" .. n
end
local function blessing(short, n)
	return "content/items/traits/bespoke_" .. short .. "/blessing_" .. n
end
for index = 1, 3 do
	catalogue[perk("melee", index)] = { item_type = "PERK", weapon_type_restriction = { "melee_common" } }
	catalogue[perk("ranged", index)] = { item_type = "PERK", weapon_type_restriction = { "ranged_common" } }
	catalogue[perk("gadget", index)] = { item_type = "PERK", weapon_type_restriction = { "gadget_defensive" } }
end
local gadget = "content/items/gadgets/defensive_gadget_1"
catalogue[gadget] =
	{ item_type = "GADGET", slots = { "slot_attachment_1" }, trait_restrictions = { "gadget_defensive" } }
catalogue["content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"] =
	{ item_type = "PERK", weapon_type_restriction = { "gadget_defensive" } }
data.master_items_download = catalogue

-- The gear page (gear.lua:42-55): backend_utilities.lua:71-98 reads page.size and _links.
local function stats(value)
	local list = {}
	for n = 1, 5 do
		list[n] = { name = "stat_" .. n, value = value }
	end
	return list
end
local function gear(uuid, master, owner, slot, overrides)
	return {
		uuid = uuid,
		characterId = owner,
		slots = { slot },
		masterDataInstance = { id = master, overrides = overrides },
	}
end
local page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
entry("gear_page_a", page, {
	_embedded = {
		items = {
			gear(axe_gear, weapons.axe, veteran_id, "slot_primary", {
				rarity = 2,
				baseItemLevel = 100,
				itemLevel = 110,
				base_stats = stats(0.2),
				perks = { { id = perk("melee", 1), rarity = 1 } },
				traits = {},
			}),
			gear(lasgun_gear, weapons.lasgun, veteran_id, "slot_secondary", {
				rarity = 3,
				baseItemLevel = 200,
				itemLevel = 235,
				base_stats = stats(0.4),
				perks = { { id = perk("ranged", 1), rarity = 1 } },
				traits = { { id = blessing("lasgun", 1), rarity = 1 } },
			}),
			gear(small_gear, weapons.lasgun, veteran_id, "slot_secondary", {
				rarity = 2,
				baseItemLevel = 100,
				itemLevel = 110,
				base_stats = stats(0.2),
				perks = { { id = perk("ranged", 2), rarity = 1 } },
				traits = {},
			}),
			gear(
				gadget_gear,
				gadget,
				veteran_id,
				"slot_attachment_1",
				{ rarity = 1, baseItemLevel = 50, itemLevel = 50, perks = {}, traits = {} }
			),
			gear(insignia_gear, "insignia", template_id, "slot_insignia", {}),
		},
	},
	page = { size = 500 },
	_links = { self = { href = page } },
})

-- Crafting settings and mastery tracks as tests/offline_crafting_spec.lua holds them.
local function costs(currency, amounts)
	local start = {}
	for key, amount in pairs(amounts) do
		start[key] = { { type = currency, amount = amount } }
	end
	return { startCost = start }
end
local span =
	{ baseItemLevelSpan = { min = 0, max = 400, scale = 1 }, costScalingSpan = { min = 1, max = 3, scale = 1 } }
data.crafting_costs = {
	costs = {
		weapon = {
			baseItemLevelSpan = span.baseItemLevelSpan,
			costScalingSpan = span.costScalingSpan,
			rarityUpgrade = costs("plasteel", { ["1"] = 100, ["2"] = 200, ["3"] = 300, ["4"] = 400 }),
			perkReplace = costs("credits", { ["1"] = 1000, ["2"] = 2000, ["3"] = 3000, ["4"] = 4000 }),
			traitReplace = costs("diamantine", { ["1"] = 10, ["2"] = 20, ["3"] = 30, ["4"] = 40 }),
			addExpertise = costs(
				"credits",
				{ ["1"] = 10, ["10"] = 20, ["20"] = 30, ["30"] = 40, ["40"] = 50, ["50"] = 60 }
			),
		},
		gadget = {
			baseItemLevelSpan = span.baseItemLevelSpan,
			costScalingSpan = span.costScalingSpan,
			rarityUpgrade = costs("plasteel", { ["1"] = 50 }),
			traitReplace = {},
			addExpertise = {},
		},
	},
}
data.crafting_trait_costs = {
	tierCosts = { ["1"] = 1, ["2"] = 2, ["3"] = 3, ["4"] = 4 },
	tierThresholds = { ["1"] = 1, ["2"] = 3, ["3"] = 6, ["4"] = 100 },
}
data.crafting_mastery_settings = {
	extractMastery = {
		baseReward = 50,
		masteryXpPerExpertiseLevel = 10,
		minimumExpertiseLevel = 10,
		minimumRarity = 1,
		patternMatchMultiplier = 2,
	},
}
data.account_traits = {
	bespoke_axe = {
		numRanks = 4,
		stickerBook = { [blessing("axe", 1)] = 241, [blessing("axe", 2)] = 243, [blessing("axe", 3)] = 112 },
	},
	bespoke_lasgun = { numRanks = 4, stickerBook = { [blessing("lasgun", 1)] = 241 } },
}
local function track(track_id, pattern, category)
	return {
		id = track_id,
		data = { pattern = pattern, trait_category = category },
		tiers = {
			{
				xpLimit = 0,
				rewards = {
					perk_unlock = { data = { perk_rank = 1 } },
					expertise_point = { data = { expertise_cap = 10 } },
				},
			},
			{
				xpLimit = 100,
				rewards = { mastery_points = { stats = { points = 10 } }, perk_unlock_2 = { data = { perk_rank = 2 } } },
			},
			{ xpLimit = 300, rewards = { expertise_point_2 = { data = { expertise_cap = 30 } } } },
			{ xpLimit = 600, rewards = { perk_unlock_3 = { data = { perk_rank = 4 } } } },
		},
	}
end
entry("mastery_tracks", "/tracks/category/mastery", {
	tracks = {
		track(axe_track, "combataxe_p2", "bespoke_axe"),
		track(lasgun_track, "lasgun_p1", "bespoke_lasgun"),
	},
})
entry("track_states", "/data/" .. account_id .. "/trackstate", {
	tracks = {
		{
			id = axe_track,
			characters = {},
			claims = { ["0"] = { "expertise_point", "perk_unlock" } },
			state = { xpTracked = 150, rewarded = 0, rewardedNodes = {} },
		},
	},
})

-- Penances as tests/offline_penances_spec.lua holds them: the commendations GETs, the penance track and its state.
local function item(master)
	return { masterId = master, rewardType = "item" }
end
entry("commendations", "/data/" .. account_id .. "/account/commendations?includeAll=true&includeStats=false", {
	commendations = {
		{ id = "missions_1", complete = false, trigger = "server", score = 10, rewards = { item(frame) } },
		{
			id = "missions_3",
			complete = false,
			trigger = "server",
			score = 5,
			rewards = { item(trinket), item(frame) },
		},
		{ id = "done_1", complete = true, trigger = "server", score = 40, rewards = { item(frame) } },
	},
})
entry(
	"stats",
	"/data/" .. account_id .. "/account/commendations?includeAll=false&includeStats=true",
	{ stats = { { stat = "missions", value = 3 } }, commendations = {} }
)
local function tier(xp, master)
	return { xpLimit = xp, rewards = { reward_1 = { id = master, type = "item", characterLocked = false } } }
end
entry(
	"track_" .. penance_track,
	"/tracks/" .. penance_track,
	{ id = penance_track, tiers = { tier(0, frame), tier(50, track_frame), tier(100, trinket) } }
)
entry(
	"track_state_" .. penance_track,
	"/data/" .. account_id .. "/trackstate/" .. penance_track .. "?errorOnEmpty=false",
	{
		track = {
			id = penance_track,
			claims = { ["0"] = { "reward_1" } },
			state = { xpTracked = 45, rewarded = 0, rewardedNodes = {} },
		},
	}
)

-- The captured veteran's armoury (tests/offline_stores_spec.lua).
local bespoke = "credits_store_bespoke_weapons_veteran"
local function bespoke_offer(short, group, amount)
	return {
		offerId = "bespoke-" .. short,
		entitlement = { id = "entitlement-" .. short },
		state = "active",
		sku = { category = "item_instance", name = short },
		price = { id = "bespoke-" .. short, priority = 1, amount = { type = "credits", amount = amount } },
		description = {
			id = "random-item",
			gearId = "bespoke-gear-" .. short,
			lootChoices = { weapons[short] },
			overrides = {},
			rotation = "n/a",
			type = "weapon",
			properties = { costGroup = group, rarity = "common" },
		},
	}
end
entry(
	"storefront_" .. bespoke .. "." .. veteran_id,
	"/store/storefront/" .. bespoke .. "?characterId=" .. veteran_id .. "&accountId=" .. account_id,
	{
		name = bespoke,
		catalog = { id = "catalog-bespoke" },
		personal = {},
		public = {
			bespoke_offer("shivs", "starter-random", 9200),
		},
	}
)

-- Game tables read through require, as verified at e46b8926c: archetypes.lua (breed; name_limits at 53cc427f),
-- weapon_unlock_settings.lua:14-25, weapon template base_stats, rank_settings.lua:17-68,
-- player_progression_unlocks.lua:10 and rarity_settings.lua (perk and trait counts, indices 0-6).
-- body_builds as 53cc427f lists them (veteran_archetype.lua:50-52, dauntless_archetype.lua:55-58).
local unlocks = { veteran = {} }
for short, level in pairs(unlock_level) do
	unlocks.veteran[level] = unlocks.veteran[level] or {}
	table.insert(unlocks.veteran[level], weapons[short])
end
table.sort(unlocks.veteran[1])
local ranks = { [0] = { perk_rating = { weapon = 0, gadget = 0 }, trait_rating = { weapon = 0, gadget = 0 } } }
for rank, ratings in ipairs({ { 10, 10, 25 }, { 15, 15, 35 }, { 20, 20, 45 }, { 25, 30, 60 } }) do
	ranks[rank] = {
		perk_rating = { weapon = ratings[1], gadget = ratings[2] },
		trait_rating = { weapon = ratings[3], gadget = ratings[3] },
	}
end
local rarities = {}
for index, counts in pairs({
	[0] = { 0, 0, 0, 0 },
	{ 0, 0, 0, 0 },
	{ 1, 0, 0, 1 },
	{ 1, 1, 1, 1 },
	{ 2, 1, 2, 1 },
	{ 2, 2, 3, 1 },
	{ 2, 2, 3, 1 },
}) do
	rarities[index] = {
		weapon = { num_perks = counts[1], num_traits = counts[2] },
		gadget = { num_perks = counts[3], num_traits = counts[4] },
	}
end
local game_tables = {
	["scripts/settings/archetype/archetypes"] = {
		veteran = { breed = "human", name_limits = { max_length = 8 }, body_builds = { "standard" } },
		-- requires_dlc as dauntless_archetype.lua:46 and adamant_archetype.lua:41 set it.
		dauntless = { body_builds = { "standard", "muscular" }, requires_dlc = "dauntless" },
		adamant = { requires_dlc = "adamant" },
	},
	["scripts/settings/weapon_unlock/weapon_unlock_settings"] = unlocks,
	["scripts/settings/equipment/weapon_templates/weapon_templates"] = templates,
	["scripts/settings/item/rank_settings"] = ranks,
	["scripts/settings/item/rarity_settings"] = rarities,
	["scripts/settings/player/player_progression_unlocks"] = { gadget_slot_1 = 8 },
	-- grudge_marks_configs.lua:5-56 at 53cc427f keys the bundled configs.
	["scripts/settings/boss/grudge_marks/grudge_marks_configs"] = { maelstrom_5 = {}, havoc_40 = {} },
}
local function game_require(path)
	return assert(game_tables[path], path)
end
local issued = 0
local function new_id()
	issued = issued + 1
	return string.format("00000000-0000-4000-8000-%012x", 0x1000 + issued)
end
local now = 1800000000000 + 1234 -- a Friday, 08:00 UTC
local creation = Creation.new(game_require, new_id)
local stores = Stores.new(game_require, new_id, function()
	return now
end)

-- Deterministic Lua-literal codec and in-memory io standing in for cjson and the game's io
-- (tests/offline_save_spec.lua), so every write goes through Save's validation, write and reload.
local function encode(value)
	local kind = type(value)
	if kind == "string" then
		return string.format("%q", value)
	end
	if kind == "number" then
		return string.format("%.17g", value)
	end
	if kind == "boolean" then
		return tostring(value)
	end
	if kind ~= "table" then
		error("cannot encode " .. kind)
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
local dir = "./../mods/FullSoloSave/"
local files = { [dir .. "FULLSOLO_SAVE"] = "fullsolo-local-save" }
local mock_io = {
	open = function(path, mode)
		if mode == "wb" then
			local buffer = {}
			files[path] = ""
			return {
				write = function(_, bytes)
					buffer[#buffer + 1] = bytes
					files[path] = table.concat(buffer)
					return true
				end,
				close = function()
					return true
				end,
			}
		end
		if files[path] == nil then
			return nil, "missing"
		end
		local bytes = files[path]
		return {
			read = function()
				return bytes
			end,
			close = function()
				return true
			end,
		}
	end,
}
local binding = { capture_sha256 = manifest.capture_sha256, account_sub = account_id }
local logs = {}
local function log(message)
	logs[#logs + 1] = message
end
local function caller_state()
	return "StateMainMenu", "synthetic.lua:1"
end

-- Managers.backend as early.lua installs it: authenticate resolves the dataset's account (early.lua:409-417,
-- backend_manager.lua:228), title_request and url_request are the router's (Router.install,
-- backend_manager.lua:369,458), get_server_time reads the clock (backend_manager.lua:554-562, read at
-- store.lua:202 and store_front.lua:117) and the master data items cache serves the catalogue to
-- MasterItems (master_items.lua:446-456; master_data.lua:26; cache_wrapper.lua:90-100).
local items_cache = {
	get_cached = function()
		return catalogue
	end,
	get_version = function()
		return "v"
	end,
}
local store, router
local backend = {
	authenticate = function()
		return Promise.resolved(router.authentication())
	end,
	get_server_time = function()
		return now
	end,
	interfaces = { master_data = {
		items_cache = function()
			return items_cache
		end,
	} },
}
Managers = { backend = backend }
-- A cold restart: Save.open and Router.new as early.lua calls them, with the game's Promise.
local function open()
	local first = #logs + 1
	store = Save.open(
		mock_io,
		{ encode = encode, decode = decode },
		dir,
		binding,
		function(state)
			return Router.validate_state(data, state, creation)
		end,
		log,
		function(state)
			return Router.migrate_gear_ids(data, state, Stores.gear_id)
		end
	)
	if not store then
		error("save refused: " .. table.concat(logs, "; ", first))
	end
	check(store.enabled, "save enabled")
	router = assert(Router.new(data, manifest, Promise, log, caller_state, store, creation, stores, game_require))
	Router.install(backend, router)
	-- early.lua:199: the selection write is the router's, not account.lua:38-42's PUT.
	clients.account.set_selected_character = router.select_character
end
open()

-- Callbacks are deferred (promise.lua:37-43); the engine drains them with Promise.update every frame
-- (state_game.lua:387, promise.lua:360-373).
local function settle(promise)
	for _ = 1, 50 do
		if promise.state ~= "pending" then
			break
		end
		Promise.update(0, 0)
	end
	Promise.update(0, 0)
	return promise.state, promise.value
end
local function describe(value)
	if type(value) ~= "table" then
		return tostring(value)
	end
	return tostring(value.description or value.message or value.code)
end
-- The resolved value of a client call, or nil after recording why it did not resolve.
local function resolved(promise, message)
	local state, value = settle(promise)
	if state ~= "fulfilled" then
		check(false, message .. " (" .. tostring(state) .. ": " .. describe(value) .. ")")
		return nil
	end
	return value
end
local function rejected(promise)
	return settle(promise) == "rejected"
end
local function logged(text)
	for _, line in ipairs(logs) do
		if line:find(text, 1, true) then
			return true
		end
	end
	return false
end

local account = clients.account:new()
local characters = clients.characters:new()
local commendations = clients.commendations:new()
local contracts = clients.contracts:new()
local crafting = clients.crafting:new()
local gear_client = clients.gear:new()
local grudge_marks = clients.grudge_marks:new()
local mastery = clients.mastery:new()
local player_rewards = clients.player_rewards:new()
local store_client = clients.store:new()
local tracks = clients.tracks:new()
local wallet_client = clients.wallet:new()

local function all_gear()
	return resolved(gear_client:fetch(), "gear fetch") or {}
end
local function account_wallet(currency)
	for _, wallet in ipairs(resolved(wallet_client:account_wallets(), "account wallets") or {}) do
		if wallet.balance.type == currency then
			return wallet
		end
	end
end
local function profile(character_id)
	return resolved(characters:fetch_account_character(account_id, character_id, true, true), "account character") or {}
end

-- GrudgeMarks.settings_by_template returns the body. PacingManager honors use_local
-- and keeps the bundled config/templates for a supported Havoc or Maelstrom key.
for _, request in ipairs({ { "maelstrom_5" }, { "havoc_40", "1.14.1" } }) do
	local result = resolved(grudge_marks:settings_by_template(unpack(request)), "grudge marks settings")
	check(
		result and result.use_local == true and not result.config and not result.templates,
		"grudge marks settings do not select local configuration"
	)
end
local grudge_path = "/data/grudge-marks/settings/maelstrom_5"
check(rejected(backend:url_request("https://remote.example" .. grudge_path)), "remote grudge settings accepted")
check(rejected(backend:title_request(grudge_path .. "?other=1")), "unexpected grudge settings query accepted")
check(rejected(backend:title_request("/data/grudge-marks/settings/unknown")), "unknown grudge settings key accepted")

-- Appearance: profile_utils builds the loaded profile from the backend character's body_build and
-- character_height; the Barber writes both (character_appearance_view.lua:2973-2994).
check(
	resolved(characters:set_character_body_build(dauntless_id, "muscular"), "body build") ~= nil,
	"body build write refused"
)
check(resolved(characters:set_character_height(dauntless_id, 1.05), "height") ~= nil, "height write refused")
local barbered = profile(dauntless_id).character or {}
check(
	barbered.body_build == "muscular" and barbered.character_height == 1.05,
	"body build or height not served in fresh profile"
)
local untouched = profile(veteran_id).character or {}
check(untouched.body_build == nil and untouched.character_height == 1, "appearance affected another operative")
local before_appearance_rejections = store.generation
check(rejected(characters:set_character_body_build(id(99), "standard")), "unknown operative body build accepted")
check(rejected(characters:set_character_body_build(dauntless_id, "not-a-body-build")), "invalid body build accepted")
check(
	rejected(characters:set_character_body_build(veteran_id, "muscular")),
	"unsupported archetype body build accepted"
)
check(
	rejected(backend:title_request("/data/" .. id(98) .. "/characters/" .. dauntless_id .. "/bodybuild", {
		method = "PUT",
		body = { body_build = "standard" },
	})),
	"body build request for another account accepted"
)
check(
	rejected(backend:title_request(character_path .. veteran_id .. "/bodybuild", {
		method = "PUT",
		body = { body_build = "standard", unexpected = true },
	})),
	"body build write with unexpected field accepted"
)
for _, values in ipairs({
	{ character_height = 0 },
	{ character_height = -1 },
	{ character_height = "1" },
	{ character_height = math.huge },
	{ character_height = 1, unexpected = true },
}) do
	check(
		rejected(backend:title_request(character_path .. veteran_id .. "/data/personal", {
			method = "PUT",
			body = { data = values },
		})),
		"invalid height write accepted"
	)
end
check(store.generation == before_appearance_rejections, "rejected requests changed the save")

-- Crafting (crafting.lua:10-32,128-213). crafting_service.lua:54-61,120-127,142-149,271-275 read results.items[i].gear
-- and crafting_mechanicus views the item instance; :319-320 reads details.amounts[track_id].
local plasteel = account_wallet("plasteel").balance.amount
local result = resolved(crafting:upgrade_weapon_rarity(axe_gear), "upgradeWeaponRarity")
local crafted = result and result.items[1]
check(
	crafted
		and crafted.gear_id == axe_gear
		and crafted.rarity == 3
		and crafted.gear.masterDataInstance.overrides.rarity == 3,
	"upgrade result not an item instance of rarity 3"
)
check(logged("op=upgradeWeaponRarity saved"), "upgrade not saved")
check(account_wallet("plasteel").balance.amount == plasteel - 300, "upgrade not debited")
result = resolved(crafting:replace_perk_in_weapon(axe_gear, 1, perk("melee", 2), 1), "replaceTrait perks")
crafted = result and result.items[1]
check(crafted and crafted.perks and crafted.perks[1].id == perk("melee", 2), "replaced perk not in the item instance")

-- Mastery tier claim (tracks.lua:54-64): mastery_service.lua:534 claims, :403-404 reads the state back.
check(resolved(tracks:claim_track_tier(axe_track, 1), "mastery tier claim") ~= nil, "mastery tier not claimed")
local axe_state = resolved(tracks:get_track_state(axe_track), "axe track state")
check(axe_state and axe_state.state.rewarded == 1 and axe_state.claims["1"] ~= nil, "claimed mastery tier not served")

-- Blessing purchase (mastery.lua:10-24, called by mastery_service.lua:433-440): the sticker book
-- (crafting.lua:62-90) shows the bought rank as seen afterwards.
local seen = CraftingSettings.trait_sticker_book_enum.seen
local book = resolved(crafting:trait_sticker_book("bespoke_axe"), "sticker book")
check(book and book[blessing("axe", 3)][1] ~= seen, "blessing seen before purchase")
check(
	resolved(mastery:purchase_trait("bespoke_axe", blessing("axe", 3), 1), "blessing purchase") ~= nil,
	"blessing not bought"
)
book = resolved(crafting:trait_sticker_book("bespoke_axe"), "sticker book after purchase")
check(
	book and book[blessing("axe", 3)][1] == seen and book[blessing("axe", 3)][2] ~= seen,
	"bought blessing rank not seen"
)

result = resolved(crafting:replace_trait_in_weapon(axe_gear, 1, blessing("axe", 3), 1), "replaceTrait traits")
crafted = result and result.items[1]
check(
	crafted and crafted.traits and crafted.traits[1].id == blessing("axe", 3),
	"replaced blessing not in the item instance"
)
result = resolved(crafting:add_weapon_expertise(axe_gear, 5), "addExpertise")
check(
	result and result.items[1] and result.items[1].gear.masterDataInstance.overrides.baseItemLevel == 110,
	"expertise not raised"
)
result = resolved(crafting:extract_weapon_mastery(axe_track, { lasgun_gear }), "extractMastery")
check(
	result and result.details.amounts[axe_track] == 250 and #result.items == 0,
	"extract result not read as the service reads it"
)
local owned = all_gear()
local axe = owned[axe_gear] and owned[axe_gear].masterDataInstance.overrides
check(
	axe
		and axe.rarity == 3
		and axe.perks[1].id == perk("melee", 2)
		and axe.traits[1].id == blessing("axe", 3)
		and owned[lasgun_gear] == nil,
	"crafting not served by the gear fetch"
)

-- Inventory, talents and narrative of the veteran. profile_synchronizer_host.lua:237-244 and
-- profile_utils.lua:44,83,508-527 read character.inventory, character.vocation and _embedded.items.
check(
	resolved(characters:equip_items_in_slots(veteran_id, { slot_secondary = small_gear }, {}), "equip") ~= nil,
	"equip refused"
)
check(
	resolved(characters:set_talents_v2(veteran_id, { packed_talents = "talent_a,talent_b" }, nil), "talents") ~= nil,
	"talents refused"
)
local fetched = profile(veteran_id)
local listed = false
for _, gear_item in pairs(fetched._embedded and fetched._embedded.items or {}) do
	listed = listed or gear_item.uuid == small_gear
end
check(
	fetched.character and fetched.character.inventory.slot_secondary == small_gear and listed,
	"equipped gear not served"
)
-- inventory_background_view.lua:897-951 and items.lua:1211-1218 empty a slot through characters.lua:57-67.
local function served_slot()
	local character = profile(veteran_id).character
	return character and character.inventory.slot_secondary
end
check(
	resolved(characters:unequip_slots(veteran_id, { slot_secondary = true }), "unequip") ~= nil and served_slot() == nil,
	"emptied slot still served"
)
check(
	resolved(characters:equip_items_in_slots(veteran_id, { slot_secondary = small_gear }, {}), "equip again") ~= nil
		and served_slot() == small_gear,
	"emptied slot not filled again"
)
check(
	fetched.character and fetched.character.vocation and fetched.character.vocation.talents == "talent_a,talent_b",
	"talents not served"
)
-- narrative_manager.lua:128,182-213 writes events and stories and reads them back by name.
check(
	resolved(characters:set_narrative_event_completed(veteran_id, "event_a", true), "narrative event") ~= nil,
	"event refused"
)
check(
	resolved(characters:set_narrative_story_chapter(veteran_id, "story_a", 2), "narrative story") ~= nil,
	"story refused"
)
check(
	resolved(characters:set_narrative_data(veteran_id, { event_b = true }, { story_b = 1 }), "narrative data") ~= nil,
	"narrative data refused"
)
local narrative = resolved(characters:get_narrative(veteran_id), "narrative") or {}
check(
	narrative.events
		and (narrative.events.event_a == true or narrative.events.event_a == "true")
		and (narrative.events.event_b == true or narrative.events.event_b == "true")
		and narrative.stories
		and narrative.stories.story_a == 2
		and narrative.stories.story_b == 1,
	"narrative not served"
)

-- Penances. stats_manager.lua:834-840 and achievements_manager.lua:403-408,496-498 send arrays of
-- Commendations:create_update shapes; achievements_manager.lua:330-363 reads them back.
local function update(stats_list, completed)
	return { commendations:create_update(account_id, stats_list, completed) }
end
check(
	resolved(
		commendations:bulk_update_commendations(
			update({ { isPlatformStat = false, stat = "missions", value = 25 } }, {})
		),
		"stats update"
	) ~= nil,
	"stats update refused"
)
check(resolved(
	commendations:bulk_update_commendations(update({}, {
		{ complete = true, stat = "none", id = "missions_1" },
		{ complete = true, stat = "none", id = "missions_3" },
	})),
	"completion"
) ~= nil, "completion refused")
local served = resolved(commendations:get_commendations(account_id, true, false), "commendations") or {}
local complete = {}
for _, commendation in ipairs(served.commendations or {}) do
	complete[commendation.id] = commendation.complete
end
check(complete.missions_1 == true and complete.missions_3 == true, "completed penances not served")
served = resolved(commendations:get_commendations(account_id, false, true), "stats") or {}
check(served.stats and served.stats[1].stat == "missions" and served.stats[1].value == 25, "penance stat not served")
-- player_rewards.lua:6-46; penance_overview_view.lua:3352-3450 reads body.rewards, body.claimBatch and
-- each bundle's id and sourceInfo.sourceIdentifier.
local bundles = resolved(player_rewards:get_penance_rewards_by_source(), "reward bundles") or {}
local bundle_ids = {}
for _, bundle in ipairs(bundles) do
	bundle_ids[bundle.penance_id] = bundle.reward_bundle.id
end
check(bundle_ids.missions_1 == "missions_1" and bundle_ids.missions_3 == "missions_3", "reward bundles not listed")
local claimed = resolved(player_rewards:claim_bundle_reward("missions_1"), "penance claim")
local reward = claimed and claimed.body.rewards and claimed.body.rewards[1]
check(
	reward and reward.type == "item" and reward.id == frame and reward.gearId and MasterItems.item_exists(reward.id),
	"penance reward not read as the view reads it"
)
local batch = resolved(player_rewards:claim_bundle_reward({ "missions_3", "done_1" }), "batch claim")
batch = batch and batch.body.claimBatch
check(
	batch and batch.missions_3.claim and #batch.missions_3.claim == 2 and batch.done_1.issue ~= nil,
	"batch claim not read"
)
owned = all_gear()
check(
	reward and owned[reward.gearId] and owned[reward.gearId].masterDataInstance.id == frame,
	"penance reward gear not served"
)
-- Penance track (penance_overview_view.lua:1987,3559-3572 reads body.rewards of the tier claim).
claimed = resolved(tracks:claim_track_tier(penance_track, 1), "penance tier claim")
reward = claimed and claimed.body.rewards and claimed.body.rewards[1]
check(reward and reward.type == "item" and reward.id == track_frame, "penance tier reward not read")
local penance_state = resolved(tracks:get_track_state(penance_track), "penance track state")
check(penance_state and penance_state.state.rewarded == 1, "claimed penance tier not served")

-- Character creation (characters.lua:87-108): character_create.lua:1452-1453 and profiles_service.lua:90-96
-- need the created character with its id. At 53cc427f newCharacter is the creator's whole profile
-- (character_create.lua:1449-1492), so it also carries body_build and runtime_talents (:211-227).
local function new_character(body_build)
	return {
		archetype = "veteran",
		name = "New",
		gender = "male",
		selected_voice = "v",
		character_height = 1,
		breed = "human",
		lore = { backstory = {} },
		inventory = { slot_body_face = { id = "face" } },
		body_build = body_build,
		runtime_talents = {},
	}
end
check(rejected(characters:create(new_character("muscular"))), "body build of another archetype accepted at creation")
local created = resolved(characters:create(new_character("standard")), "create")
local created_id = created and created.id
check(created_id and created.archetype == "veteran", "created character not returned")
local found
for _, character in ipairs(resolved(characters:fetch(), "characters") or {}) do
	if character.id == created_id then
		found = character
	end
end
check(found and found.body_build == "standard", "created character not listed with its body build")

-- Store purchases (offer.lua:54-95 through store.lua:185-206 and store_front.lua:6-19). vendor_view_base.lua:749,
-- 811-816 reads result.offer.state and items[].uuid; store_service.lua:253-276 turns each item into gear.
local storefront = created_id and resolved(store_client:get_veteran_credits_store(0, created_id), "credits store")
local offer = storefront and storefront:personal_offers()[1]
local credits = account_wallet("credits")
local before = credits.balance.amount
local bought = offer and resolved(offer:make_purchase(credits), "personal purchase")
local bought_item = bought and bought.items[1]
check(
	bought
		and bought.offer.state == "owned"
		and bought_item.uuid == offer.description.gearId
		and bought_item.gear_id == bought_item.uuid
		and MasterItems.get_item_instance(bought_item, bought_item.uuid).gear_id == bought_item.uuid,
	"personal purchase not read"
)
check(
	offer
		and credits.balance.amount == before - offer.price.amount.amount
		and account_wallet("credits").balance.amount == credits.balance.amount,
	"personal purchase not debited"
)
owned = all_gear()
check(
	bought_item and owned[bought_item.uuid] and owned[bought_item.uuid].characterId == created_id,
	"purchased gear not served"
)
storefront = resolved(store_client:get_veteran_credits_store(0, created_id), "credits store again")
check(storefront and storefront:personal_offers()[1].state == "owned", "bought offer not owned")
-- Brunt's armoury: a public offer bought by priceId; the offer stays for sale.
local armoury = resolved(store_client:get_veteran_credits_goods_store(0, veteran_id), "armoury")
offer = armoury and armoury:public_offers()[1]
credits = account_wallet("credits")
before = credits.balance.amount
bought = offer and resolved(offer:make_purchase(credits), "armoury purchase")
bought_item = bought and bought.items[1]
check(
	bought
		and bought.offer.state == "active"
		and bought_item.gear_id
		and bought_item.masterDataInstance.id == weapons.shivs
		and account_wallet("credits").balance.amount == before - 9200,
	"armoury purchase not read"
)
owned = all_gear()
check(
	bought_item and owned[bought_item.gear_id] and owned[bought_item.gear_id].characterId == veteran_id,
	"armoury gear not served"
)

-- Contracts (contracts.lua:6-34). contracts_view.lua:133-160,314-318,335-389 reads tasks, rerollCost and
-- fulfilled, and passes the credits wallet's lastTransactionId; store_service.lua:503-512,534-547 reads
-- rerollCost and the completed contract's reward.
local contract = resolved(contracts:get_current_contract(veteran_id, nil, true), "contract") or { tasks = {} }
check(
	#contract.tasks == 5
		and contract.rerollCost
		and contract.rerollCost.type == "credits"
		and contract.reward
		and not contract.fulfilled,
	"created contract not read"
)
credits = account_wallet("credits")
local refreshed = resolved(contracts:reroll_task(veteran_id, contract.tasks[1].id, credits.lastTransactionId), "reroll")
check(
	refreshed and refreshed.tasks[1].id ~= contract.tasks[1].id and refreshed.rerollCost.amount > 0,
	"rerolled contract not read"
)
check(account_wallet("credits").lastTransactionId == credits.lastTransactionId + 1, "reroll not saved")
check(rejected(contracts:complete_contract(veteran_id)), "unfulfilled contract completed")
-- Each mission counts enough kills, bosses and pickups for any recorded task, without a death.
local played = { stats = { session_boss_kills = 6, session_deaths = 0, grimoire_carried = 16 } }
for _, stat in ipairs({
	"cultist_killed_with_melee",
	"cultist_killed_with_ranged",
	"renegade_killed_with_melee",
	"renegade_killed_with_ranged",
}) do
	played.stats["team_" .. stat] = 1000
end
for mission = 1, 40 do
	contract = resolved(contracts:get_current_contract(veteran_id, nil, false), "contract progress") or {}
	if contract.fulfilled then
		break
	end
	router.mission_complete({ mission }, "won", 5, { plasteel = 1000, diamantine = 500 }, nil, played)
end
check(contract.fulfilled, "contract not fulfilled by missions")
local marks = account_wallet("marks").balance.amount
local completed = resolved(contracts:complete_contract(veteran_id), "complete contract")
check(
	completed
		and completed.rewarded
		and completed.reward.type == "marks"
		and account_wallet("marks").balance.amount == marks + completed.reward.amount,
	"completed contract not read"
)

-- Operative selection (account_service.lua:218-219; account.lua:44-46,131-145 reads it back).
check(rejected(account:set_selected_character(id(0x999))), "unknown operative selected")
check(settle(account:set_selected_character(template_id)) == "fulfilled", "selection refused")
check(resolved(account:get_selected_character(), "selection") == template_id, "selection not served")

-- A cold restart: every write above comes back from the save through the same clients.
open()
check(logged("SAVE loaded generation="), "save not reloaded")
owned = all_gear()
axe = owned[axe_gear] and owned[axe_gear].masterDataInstance.overrides
check(
	axe
		and axe.rarity == 3
		and axe.traits[1].id == blessing("axe", 3)
		and owned[lasgun_gear] == nil
		and bought_item
		and owned[bought_item.gear_id],
	"gear lost on reload"
)
check(resolved(account:get_selected_character(), "selection after reload") == template_id, "selection lost on reload")
contract = resolved(contracts:get_current_contract(veteran_id, nil, false), "contract after reload")
check(contract and contract.rewarded, "contract lost on reload")
narrative = resolved(characters:get_narrative(veteran_id), "narrative after reload") or {}
check(narrative.stories and narrative.stories.story_a == 2, "narrative lost on reload")
fetched = profile(veteran_id)
check(
	fetched.character
		and fetched.character.inventory.slot_secondary == small_gear
		and fetched.character.vocation.talents == "talent_a,talent_b",
	"inventory or talents lost on reload"
)
barbered = profile(dauntless_id).character or {}
check(barbered.body_build == "muscular" and barbered.character_height == 1.05, "body build or height lost on reload")
check(Router.validate_state(data, store.state, creation), "saved state refused")

-- Havoc (issue #12): the game's havoc.lua and orders.lua clients against the router with havoc.lua's object,
-- for an account whose core data shows Havoc unlocked (havoc_service.lua:7,142,195-198). summary reads the
-- service's default cadence status (backend/havoc.lua:83; havoc_service.lua:57-66).
local Havoc = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/havoc.lua")
Managers.data_service = { havoc = require("scripts/managers/data_service/services/havoc_service") }
data.account_core.data[1].value.havoc_unlock_status = 2
data.havoc_settings = {
	minPrivateParticipants = 2,
	rankSystem = {
		charges = 3,
		maxRank = 40,
		startingRank = 1,
		basePromotionRate = 1,
		baseDemotionRate = 1,
		gapBasedPromotionRateMultiplier = { { minGap = 0, maxGap = 100, rateMultiplier = 1 } },
	},
}
local havoc_tables = {
	["scripts/settings/mission/mission_templates"] = { map_a = {} },
	["scripts/settings/circumstance/circumstance_templates"] = { mutator_havoc_tougher_skin = { ui = {} } },
}
local havoc = assert(Havoc.new(
	function(path)
		return assert(havoc_tables[path], path)
	end,
	data.havoc_settings,
	function(rank)
		return string.format("map_a;%d;default;mixed;mutator_havoc_tougher_skin;7.1;3;3", rank)
	end,
	function()
		return now
	end,
	new_id
))
store = assert(Save.open(mock_io, { encode = encode, decode = decode }, dir, binding, function(state)
	return Router.validate_state(data, state, creation, havoc)
end, log))
router = assert(
	Router.new(data, manifest, Promise, log, caller_state, store, creation, stores, game_require, nil, nil, havoc)
)
Router.install(backend, router)
local havoc_client, orders_client = require("scripts/backend/havoc"):new(), require("scripts/backend/orders"):new()
check((resolved(havoc_client:eligible(), "havoc eligible") or {}).eligible == true, "havoc eligibility not read")
local havoc_latest = resolved(havoc_client:latest(), "havoc latest") or {}
check(
	havoc_latest.id
		and havoc_latest.is_active
		and not havoc_latest.is_rewarded
		and havoc_latest.rank == 1
		and havoc_latest.end_time > now / 1000,
	"havoc week not read"
)
local havoc_orders = resolved(orders_client:orders_by_order_type("havoc"), "havoc orders") or {}
local havoc_order = havoc_orders[1] or { data = {}, blueprint = { template = {}, flags = {} } }
check(
	havoc_order.data.rank == 1
		and havoc_order.charges == 3
		and havoc_order.blueprint.template.id == "map_a"
		and havoc_order.blueprint.flags["havoc-circ-mutator_havoc_tougher_skin"],
	"havoc order not read"
)
local havoc_week = resolved(havoc_client:status_by_id(havoc_latest.id), "havoc week status") or {}
check(havoc_week.havoc_stats and havoc_week.havoc_stats.rank.week == 0, "havoc week status not read")
local havoc_summary = resolved(havoc_client:summary(), "havoc summary") or { cadence_status = {} }
check(
	havoc_summary.cadence_status.active == true
		and havoc_summary.current_order
		and havoc_summary.current_order.id == havoc_order.id,
	"havoc summary not read"
)
local havoc_mission = resolved(
	orders_client:activate_order_by_id(havoc_order.id, { { accountId = account_id } }),
	"havoc activation"
) or {}
check(
	havoc_mission.id
		and (resolved(orders_client:check_ongoing_missions(), "havoc missions") or {})[1].id == havoc_mission.id,
	"activated havoc mission not read"
)
check(rejected(orders_client:activate_order_by_id(havoc_order.id, {})), "second havoc activation accepted")
check(router.havoc_mission(havoc_mission.id).havoc_data == store.state.havoc.order.data, "havoc mission context")
check(
	resolved(havoc_client:delete_personal_mission(havoc_mission.id), "havoc cancel") ~= nil
		and resolved(orders_client:order_by_id(havoc_order.id), "havoc order by id").body.order.charges == 2,
	"havoc cancel not read"
)
check(
	resolved(havoc_client:reject_order(havoc_order.id), "havoc revoke") ~= nil
		and (resolved(orders_client:orders_by_order_type("havoc"), "havoc orders after revoke") or {})[1].id
			~= havoc_order.id,
	"havoc revoke not read"
)
-- PUT synchronize with no ended week unpaid (issue #34, router havoc_routes.claim): the highest rank and no
-- rewards (backend/havoc.lua:144-160), and the wallets stay as they were.
local wallets_before = encode(store.state.wallets or {})
local havoc_sync = resolved(havoc_client:sync(), "havoc synchronize") or {}
check(
	havoc_sync.highest_rank == store.state.havoc.highest
		and type(havoc_sync.rewards) == "table"
		and #havoc_sync.rewards == 0,
	"havoc synchronize with nothing due not read"
)
check(encode(store.state.wallets or {}) == wallets_before, "havoc synchronize with nothing due paid")
-- Requests FullSolo cannot answer stay denied.
check(rejected(havoc_client:fetch_paged_history(havoc_latest.id, 2)), "havoc history served")
check(Router.validate_state(data, store.state, creation, havoc), "saved havoc state refused")
-- DLC licences (issue #15): a Realms joiner on a DLC archetype runs local_dlc_verification_state.lua:20-33, which
-- passes only when every product of DLCLicense.licensed_products_get has a whitelisted status (:72-86). The
-- account owns dauntless, as early.lua's owns_dlc would answer, and not adamant.
local DLCLicense = require("scripts/backend/dlc_license")
router = assert(
	Router.new(
		data,
		manifest,
		Promise,
		log,
		caller_state,
		store,
		Creation.new(game_require, new_id, function(dlc_id)
			return dlc_id == "dauntless"
		end),
		stores,
		game_require
	)
)
Router.install(backend, router)
local function licence(owner, archetype)
	return DLCLicense.licensed_products_get(owner, { archetype = { name = archetype } }, "steam")
end
local licensed = resolved(licence(account_id, "dauntless"), "owned DLC licence") or {}
local whitelisted = type(licensed.products) == "table" and #licensed.products > 0
for _, product in ipairs(licensed.products or {}) do
	local listed_status = false
	for _, status in ipairs(DLCLicense.CLIENT_GET_DLC_STATUS_WHITELIST) do
		listed_status = listed_status or product.status == status
	end
	whitelisted = whitelisted and listed_status
end
check(whitelisted, "owned DLC archetype not licensed")
local _, unowned = settle(licence(account_id, "adamant"))
check(
	type(unowned) == "table" and unowned.error_code == "failed_dlc_license_check_backend",
	"unowned DLC archetype not refused as the backend's failure"
)
check(rejected(licence(id(98), "dauntless")), "another account's licence served")

if failures > 0 then
	for _, line in ipairs(engine_logs) do
		io.stderr:write("LOG ", line, "\n")
	end
	io.stderr:write(failures, " failure(s)\n")
	os.exit(1)
end
print("offline clients: ok")

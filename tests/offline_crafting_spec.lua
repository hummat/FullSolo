-- Run from the repository root with busted on LuaJIT: busted tests/offline_crafting_spec.lua.
-- Issues #8 and #9: crafting at Hadron and weapon mastery over the local save. Only synthetic data;
-- no account exports or original transport are opened.
dofile("tests/dml.lua")
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local Stores = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua")

-- Verified Promise constructors and settled fields: promise.lua:66-72,480-494.
local Promise = {
	resolved = function(value)
		return { state = "fulfilled", value = value }
	end,
	rejected = function(value)
		return { state = "rejected", value = value }
	end,
}
local function id(n)
	return string.format("00000000-0000-0000-0000-%012x", n)
end
local account_id, veteran_id, zealot_id = id(1), id(2), id(3)
local axe_gear, lasgun_gear, small_gear, gadget_gear, foreign_gear =
	id(0x101), id(0x102), id(0x103), id(0x104), id(0x105)
local axe_track, lasgun_track = id(0x201), id(0x202)
local page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
local crafting_path = "/data/" .. account_id .. "/account/crafting"
local wallets_path = "/data/" .. account_id .. "/account/wallets"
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
data.account_core = {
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
}
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = {} }
data.characters = {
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
			id = zealot_id,
			archetype = "zealot",
			inventory = { slot_primary = foreign_gear },
			name = "b",
			gender = "male",
			selected_voice = "v",
			character_height = 1,
			lore = {},
		},
	},
}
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
entry(
	"character_narrative." .. veteran_id,
	"/data/" .. account_id .. "/characters/" .. veteran_id .. "/narrative",
	{ data = {} }
)
data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
data.game_settings = { properties = {} }
data.version_status = { allowed = true }
data.stats = { stats = {}, commendations = {} }
data.commendations = { commendations = {} }
entry("account_wallets", wallets_path, {
	wallets = {
		{ balance = { type = "credits", amount = 5000 }, lastTransactionId = 1 },
		{ balance = { type = "plasteel", amount = 400 }, lastTransactionId = 1 },
		{ balance = { type = "diamantine", amount = 100 }, lastTransactionId = 1 },
	},
})

-- Catalogue shapes as master_items_download holds them (fact sheet section 3), plus parent_pattern.
local axe = "content/items/weapons/player/melee/combataxe_p2_m1"
local lasgun = "content/items/weapons/player/ranged/lasgun_p1_m1"
local gadget = "content/items/gadgets/defensive_gadget_1"
local catalogue = {
	[axe] = {
		item_type = "WEAPON_MELEE",
		slots = { "slot_primary" },
		trait_category = "bespoke_axe",
		parent_pattern = "combataxe_p2",
	},
	[lasgun] = {
		item_type = "WEAPON_RANGED",
		slots = { "slot_secondary" },
		trait_category = "bespoke_lasgun",
		parent_pattern = "lasgun_p1",
	},
	[gadget] = { item_type = "GADGET", slots = { "slot_attachment_1" }, trait_restrictions = { "gadget_defensive" } },
	["content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"] = {
		item_type = "PERK",
		weapon_type_restriction = { "gadget_defensive" },
	},
}
local function perk(kind, n)
	return "content/items/perks/" .. kind .. "_common/perk_" .. n
end
local function blessing(kind, n)
	return "content/items/traits/bespoke_" .. kind .. "/blessing_" .. n
end
for n = 1, 3 do
	for _, kind in ipairs({ "melee", "ranged", "gadget" }) do
		catalogue[perk(kind, n)] =
			{ item_type = "PERK", weapon_type_restriction = { kind == "gadget" and "gadget_defensive" or kind } }
	end
	for _, kind in ipairs({ "axe", "lasgun" }) do
		catalogue[blessing(kind, n)] = { item_type = "TRAIT" }
	end
end
data.master_items_download = catalogue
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
entry("gear_page_a", page, {
	_embedded = {
		items = {
			-- Expertise level 3 (total 100), itemLevel = baseItemLevel + perk rating 10.
			gear(axe_gear, axe, veteran_id, "slot_primary", {
				rarity = 2,
				baseItemLevel = 100,
				itemLevel = 110,
				base_stats = stats(0.2),
				perks = { { id = perk("melee", 1), rarity = 1 } },
				traits = {},
			}),
			-- Expertise level 20 (total 200).
			gear(lasgun_gear, lasgun, veteran_id, "slot_secondary", {
				rarity = 3,
				baseItemLevel = 200,
				itemLevel = 235,
				base_stats = stats(0.4),
				perks = { { id = perk("ranged", 1), rarity = 1 } },
				traits = { { id = blessing("lasgun", 1), rarity = 1 } },
			}),
			gear(small_gear, lasgun, veteran_id, "slot_secondary", {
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
			gear(foreign_gear, axe, zealot_id, "slot_primary", {
				rarity = 2,
				baseItemLevel = 100,
				itemLevel = 110,
				base_stats = stats(0.2),
				perks = { { id = perk("melee", 1), rarity = 1 } },
				traits = {},
			}),
		},
	},
	_links = {},
})

-- Crafting settings as GET /data/account/crafting/costs, /data/crafting/traits/costs and the mastery
-- settings hold them (crafting.lua:38-50,92-126): a cost multiplier of 1.5 at baseItemLevel 100.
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
-- Sticker book (crafting.lua:62-90): bits 4-7 mark ranks 1-4 valid, bits 0-3 seen.
data.account_traits = {
	bespoke_axe = {
		numRanks = 4,
		stickerBook = { [blessing("axe", 1)] = 241, [blessing("axe", 2)] = 243, [blessing("axe", 3)] = 112 },
	},
	bespoke_lasgun = { numRanks = 4, stickerBook = { [blessing("lasgun", 1)] = 241 } },
}
-- Mastery tracks and states (tracks.lua:18-52,98-104): four tiers, rewards named as the dataset names them.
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

-- Game tables read through require, as verified at e46b8926c: rank_settings.lua:17-68 and
-- rarity_settings.lua (per-rarity perk and trait counts, indices 0-6).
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
local game_tables =
	{ ["scripts/settings/item/rank_settings"] = ranks, ["scripts/settings/item/rarity_settings"] = rarities }
local function game_require(path)
	return assert(game_tables[path], path)
end
local stores = Stores.new(game_require, function()
	error("no ids issued")
end, function()
	return 0
end)

-- Deterministic Lua-literal codec and in-memory io standing in for cjson and the game's io
-- (tests/offline_save_spec.lua), so crafted state goes through Save's write, read-back and reload.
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
local function open()
	local store, reason = Save.open(mock_io, { encode = encode, decode = decode }, dir, binding, function(state)
		return Router.validate_state(data, state)
	end, log)
	if not store then
		error("save refused: " .. tostring(reason))
	end
	assert.is_true(store.enabled, "save enabled")
	return assert(Router.new(data, manifest, Promise, log, caller_state, store, nil, stores))
end
local router
local function request(path, options)
	local result = router:title_request(path, options)
	return result.state == "fulfilled" and result.value.body or nil, result
end
local function craft(body)
	return request(crafting_path, { method = "POST", body = body })
end
local function logged(text)
	for _, line in ipairs(logs) do
		if line:find(text, 1, true) then
			return true
		end
	end
	return false
end
local function denied(body, reason)
	logs = {}
	local response = craft(body)
	assert.is_true(response == nil and logged("denied (" .. reason .. ")"), "denied " .. reason)
end
local function balances()
	local result = {}
	for _, wallet in ipairs(request(wallets_path).wallets) do
		result[wallet.balance.type] = wallet.balance.amount
	end
	return result
end
local function served(uuid)
	for _, item in ipairs(request(page)._embedded.items) do
		if item.uuid == uuid then
			return item.masterDataInstance.overrides
		end
	end
end
local function track_state(track_id)
	for _, state in ipairs(request("/data/" .. account_id .. "/trackstate").tracks) do
		if state.id == track_id then
			return state.state
		end
	end
end
local function contains(list, value)
	for _, item in ipairs(list) do
		if item == value then
			return true
		end
	end
	return false
end

describe("offline crafting", function()
	-- Shared across the sections below, which run in file order over one save.
	local before, axe_item, tiers, lasgun_tiers

	it("denies ops no Hadron view sends, unknown ops, unknown and foreign gear", function()
		router = open()
		denied({ op = "rerollPerk", gearId = axe_gear }, "rerollPerk not offered by the UI")
		denied({ op = "invented" }, "unknown op")
		denied({ op = "upgradeWeaponRarity", gearId = id(0x999) }, "upgradeWeaponRarity unknown gear")
		denied({ op = "upgradeWeaponRarity", gearId = foreign_gear }, "upgradeWeaponRarity foreign gear")
		denied({ op = "upgradeWeaponRarity", gearId = gadget_gear }, "upgradeWeaponRarity wrong item type")
	end)

	it("upgrades weapon rarity with a blessing from the pool and debits plasteel", function()
		-- upgradeWeaponRarity: rarity 3 adds one blessing of rank 1 or 2 from the weapon's pool; cost
		-- rarityUpgrade["2"] = 200 x 1.5 plasteel.
		before = balances()
		logs = {}
		local response = craft({ op = "upgradeWeaponRarity", gearId = axe_gear })
		assert.is_true(response and response.items[1].uuid == axe_gear and #response.traits == 0, "upgrade response")
		assert.is_true(
			logged("REQUEST POST /data/<id>/account/crafting op=upgradeWeaponRarity saved state="),
			"upgrade log"
		)
		axe_item = served(axe_gear)
		local added = axe_item.traits[1]
		assert.is_true(axe_item.rarity == 3 and #axe_item.traits == 1 and #axe_item.perks == 1, "upgrade slots")
		assert.is_true(
			added
				and catalogue[added.id]
				and added.id:find("bespoke_axe", 1, true)
				and (added.rarity == 1 or added.rarity == 2),
			"upgrade blessing from pool"
		)
		assert.is_true(axe_item.itemLevel == 110 + ranks[added.rarity].trait_rating.weapon, "upgrade itemLevel")
		assert.is_true(balances().plasteel == before.plasteel - 300, "upgrade debit")
	end)

	it("upgrades gadget rarity with an inate trait", function()
		-- upgradeGadgetRarity: rarity 2 holds one inate trait; cost 50 x 1.25 rounded plasteel.
		local response = craft({ op = "upgradeGadgetRarity", gearId = gadget_gear })
		local gadget_item = served(gadget_gear)
		assert.is_true(
			response
				and gadget_item.rarity == 2
				and #gadget_item.traits == 1
				and gadget_item.traits[1].value == 0.5
				and gadget_item.itemLevel == 50,
			"gadget upgrade"
		)
		assert.is_true(balances().plasteel == before.plasteel - 300 - 63, "gadget upgrade debit")
	end)

	it("refuses an unaffordable upgrade without changes", function()
		-- Unaffordable: rarityUpgrade["3"] = 450 plasteel exceeds the 37 left; nothing changes.
		denied({ op = "upgradeWeaponRarity", gearId = axe_gear }, "upgradeWeaponRarity insufficient balance")
		assert.is_true(
			served(axe_gear).rarity == 3 and balances().plasteel == before.plasteel - 363,
			"refused upgrade kept state"
		)
	end)

	it("replaces perks up to the rank the mastery unlocks", function()
		-- replaceTrait perks: the mastery's perk unlock caps the rank (tier 0 claimed: rank 1).
		denied({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "perks",
			traitIndex = 0,
			traitId = perk("melee", 2),
			traitTier = 2,
		}, "replaceTrait rank locked")
		denied({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "perks",
			traitIndex = 0,
			traitId = perk("ranged", 2),
			traitTier = 1,
		}, "replaceTrait not in pool")
		denied({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "perks",
			traitIndex = 0,
			traitId = perk("melee", 1),
			traitTier = 1,
		}, "replaceTrait wasteful")
		local response = craft({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "perks",
			traitIndex = 0,
			traitId = perk("melee", 2),
			traitTier = 1,
		})
		axe_item = served(axe_gear)
		assert.is_true(
			response
				and axe_item.perks[1].id == perk("melee", 2)
				and axe_item.perks[1].rarity == 1
				and axe_item.perks[1].modified == 1,
			"replace perk"
		)
		assert.is_true(balances().credits == before.credits - 1500, "replace perk debit")
	end)

	it("claims reached mastery tiers and unlocks perk rank 2", function()
		-- Mastery claims: tier 1 is reached (xp 150), tier 2 is not.
		tiers = "/data/" .. account_id .. "/tracks/" .. axe_track .. "/tiers/"
		assert.is_true(request(tiers .. "2", { method = "POST" }) == nil, "unreached tier refused")
		assert.is_true(request(tiers .. "1", { method = "POST" }) ~= nil, "tier claimed")
		local axe_state = track_state(axe_track)
		assert.is_true(axe_state.rewarded == 1 and axe_state.xpTracked == 150, "claim served")
		local claimed = request("/data/" .. account_id .. "/trackstate").tracks[1].claims["1"]
		assert.is_true(
			claimed and contains(claimed, "mastery_points") and contains(claimed, "perk_unlock_2"),
			"claimed tier rewards"
		)
		local response = craft({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "perks",
			traitIndex = 0,
			traitId = perk("melee", 3),
			traitTier = 2,
		})
		assert.is_true(
			response and served(axe_gear).perks[1].rarity == 2 and served(axe_gear).itemLevel == axe_item.itemLevel + 5,
			"perk rank 2 after claim"
		)
		assert.is_true(balances().credits == before.credits - 1500 - 3000, "rank 2 perk debit")
	end)

	it("replaces blessings with a seen rank of the sticker book", function()
		-- replaceTrait blessings: a seen rank of the sticker book.
		local held = served(axe_gear).traits[1].id
		local seen = held == blessing("axe", 1) and blessing("axe", 2) or blessing("axe", 1)
		local level_before = served(axe_gear).itemLevel - ranks[served(axe_gear).traits[1].rarity].trait_rating.weapon
		local response = craft({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "traits",
			traitIndex = 0,
			traitId = seen,
			traitTier = 1,
		})
		assert.is_true(
			response and served(axe_gear).traits[1].id == seen and served(axe_gear).itemLevel == level_before + 25,
			"replace blessing"
		)
		assert.is_true(balances().diamantine == before.diamantine - 15, "replace blessing debit")
		denied({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "traits",
			traitIndex = 0,
			traitId = blessing("axe", 3),
			traitTier = 1,
		}, "replaceTrait blessing not seen")
		denied({
			op = "replaceTrait",
			gearId = gadget_gear,
			traitType = "traits",
			traitIndex = 0,
			traitId = "content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness",
			traitTier = 1,
		}, "replaceTrait wrong item type")
	end)

	it("buys the next valid blessing rank within the claimed mastery points", function()
		-- Blessing purchase: the next valid rank within the claimed mastery points (10), spent 4.
		local traits = "/data/"
			.. account_id
			.. "/account/traits/bespoke_axe/"
			.. blessing("axe", 3):gsub("/", "%%2F")
			.. "/tiers/"
		assert.is_true(request(traits .. "2", { method = "PUT" }) == nil, "skipped rank refused")
		assert.is_true(request(traits .. "1", { method = "PUT" }) ~= nil, "blessing bought")
		assert.is_true(
			request("/data/" .. account_id .. "/account/traits/bespoke_axe").stickerBook[blessing("axe", 3)] == 113,
			"bought rank served"
		)
		local response = craft({
			op = "replaceTrait",
			gearId = axe_gear,
			traitType = "traits",
			traitIndex = 0,
			traitId = blessing("axe", 3),
			traitTier = 1,
		})
		assert.is_true(response and served(axe_gear).traits[1].id == blessing("axe", 3), "bought blessing applied")
	end)

	it("adds expertise up to the cap", function()
		-- addExpertise: levels 4 and 5 cost addExpertise["1"] twice, unscaled; the cap is 10 levels.
		local credits = balances().credits
		local response = craft({ op = "addExpertise", gearId = axe_gear, newLevel = 5 })
		axe_item = served(axe_gear)
		local total = 0
		for _, stat in ipairs(axe_item.base_stats) do
			total = total + stat.value
		end
		assert.is_true(
			response
				and stores.expertise_level(axe_item) == 5
				and math.floor(total * 100 + 0.5) == 110
				and axe_item.baseItemLevel == 110,
			"expertise raised"
		)
		assert.is_true(balances().credits == credits - 20, "expertise debit")
		denied({ op = "addExpertise", gearId = axe_gear, newLevel = 11 }, "addExpertise expertise locked")
		denied({ op = "addExpertise", gearId = axe_gear, newLevel = 5 }, "addExpertise invalid expertise level")
	end)

	it("extracts mastery from unequipped gear and serves the derived track state", function()
		-- extractMastery: equipped gear stays; an unequipped lasgun yields 50 + 20 x 10 into the axe track.
		denied({ op = "extractMastery", trackId = axe_track, gearIds = { axe_gear } }, "extractMastery equipped gear")
		denied(
			{ op = "extractMastery", trackId = axe_track, gearIds = { small_gear, small_gear } },
			"extractMastery duplicate gear"
		)
		local response = craft({ op = "extractMastery", trackId = axe_track, gearIds = { lasgun_gear } })
		assert.is_true(
			response and response.details.amounts[axe_track] == 250 and #response.items == 0,
			"extract response"
		)
		assert.is_true(served(lasgun_gear) == nil and track_state(axe_track).xpTracked == 400, "extracted")
		denied({ op = "extractMastery", trackId = axe_track, gearIds = { lasgun_gear } }, "extractMastery unknown gear")
		-- The own pattern doubles: (50 + 3 x 10) x 2 into a track without a captured state.
		response = craft({ op = "extractMastery", trackId = lasgun_track, gearIds = { small_gear } })
		assert.is_true(
			response and response.details.amounts[lasgun_track] == 160 and track_state(lasgun_track).xpTracked == 160,
			"extract pattern match"
		)
		local derived = request("/data/" .. account_id .. "/trackstate/" .. lasgun_track .. "?errorOnEmpty=false")
		assert.is_true(
			derived and derived.track.state.xpTracked == 160 and derived.track.state.rewarded == -1,
			"derived track state"
		)
		assert.is_true((request("/tracks/" .. lasgun_track) or {}).id == lasgun_track, "derived track")
		lasgun_tiers = "/data/" .. account_id .. "/tracks/" .. lasgun_track .. "/tiers/"
		assert.is_true(request(lasgun_tiers .. "0", { method = "POST" }) ~= nil, "lasgun tier claimed")
		-- The real capture of a never-played track's state is a 204 with an empty body; saved progress is served
		-- over it, as the end-of-round claims read it (mastery_service.lua:397-417).
		local lasgun_state = "/data/" .. account_id .. "/trackstate/" .. lasgun_track .. "?errorOnEmpty=false"
		entry("track_state_" .. lasgun_track, lasgun_state, {})
		manifest.files["track_state_" .. lasgun_track .. ".json"].envelope.status = 204
		router = open()
		local over_empty = request(lasgun_state)
		assert.is_true(
			over_empty
				and over_empty.track
				and over_empty.track.state.xpTracked == 160
				and over_empty.track.state.rewarded == 0,
			"saved track state not served over an empty capture"
		)
	end)

	it("serves perk metadata for the item's pool at every rank", function()
		-- Perk metadata (view_element_perks_item.lua:264-318): the item's pool at every rank.
		local meta = request("/data/crafting/items/" .. axe:gsub("/", "%%2F") .. "/meta")
		assert.is_true(
			meta and #meta.perks[4].perks == 3 and contains(meta.perks[1].perks, perk("melee", 1)),
			"perk metadata"
		)
	end)

	it("credits mission mastery xp to the equipped weapon's track", function()
		-- Mission mastery xp: the equipped axe's track gains the challenge's mastery xp up to its last tier. The result lists
		-- it as the end-of-round track card does (progression_manager.lua:493-529): slot, start, gain, track, category.
		logs = {}
		local axe_start = (track_state(axe_track) or {}).xpTracked or 0
		local mission = router.mission_complete({}, "won", 1, { plasteel = 0, diamantine = 0 })
		assert.is_true(mission ~= nil, "mission reward")
		assert.is_true(
			logged("REWARD mastery tracks=1 xp=+14400") and track_state(axe_track).xpTracked == 600,
			"mission mastery xp"
		)
		local credited = mission and mission.mastery or {}
		assert.is_true(
			#credited == 1
				and credited[1].weapon_slot == "slot_primary"
				and credited[1].trackId == axe_track
				and credited[1].masteryId == "bespoke_axe"
				and credited[1].startXp == axe_start
				and axe_start < 600
				and credited[1].gainedXp == 600 - axe_start,
			"credited track not reported with its start and gain"
		)
		assert.is_true(
			request(tiers .. "2", { method = "POST" }) ~= nil
				and request(tiers .. "3", { method = "POST" }) ~= nil
				and request(tiers .. "4", { method = "POST" }) == nil,
			"claims follow mission xp"
		)
		-- A board entry's mission size scales its mastery xp: online op_train at challenge 2, size 0.45, paid 6480.
		local story = { credits = 1880, xp = 1125, circumstance_xp = 170, side_mission_xp = 0, size = 0.45, label = "" }
		router.mission_complete({}, "won", 2, { plasteel = 0, diamantine = 0 }, story)
		assert.is_true(logged("REWARD mastery tracks=1 xp=+6480"), "a board entry's mastery xp not scaled by its size")
		-- The loss of fm_cargo at 43.7 percent in the report shared on 2026-12-26.
		router.mission_complete({}, "lost", 3, { plasteel = 0, diamantine = 0 }, nil, { completion = 0.43705017089844 })
		assert.is_true(logged("REWARD mastery tracks=1 xp=+4195"), "a loss's mastery xp not scaled by its completion")
	end)

	it("reloads crafted gear, removals, wallets, mastery and the sticker book from the save", function()
		-- Reload: crafted overrides, removed gear, wallets, mastery and the sticker book come back from the save.
		local expected = { axe = served(axe_gear), gadget = served(gadget_gear), wallets = balances() }
		router = open()
		assert.is_true(logged("SAVE loaded generation="), "save reloaded")
		axe_item = served(axe_gear)
		assert.is_true(
			axe_item.rarity == 3
				and axe_item.baseItemLevel == 110
				and axe_item.itemLevel == expected.axe.itemLevel
				and axe_item.traits[1].id == blessing("axe", 3)
				and axe_item.perks[1].id == perk("melee", 3),
			"crafted gear persisted"
		)
		assert.is_true(
			served(gadget_gear).rarity == 2 and served(lasgun_gear) == nil and served(small_gear) == nil,
			"gadget and removal persisted"
		)
		local wallets = balances()
		assert.is_true(
			wallets.credits == expected.wallets.credits
				and wallets.plasteel == expected.wallets.plasteel
				and wallets.diamantine == expected.wallets.diamantine,
			"debits persisted"
		)
		assert.is_true(
			track_state(axe_track).rewarded == 3 and track_state(lasgun_track).xpTracked == 160,
			"mastery persisted"
		)
		assert.is_true(
			request("/data/" .. account_id .. "/trackstate").tracks[1].claims["3"] ~= nil,
			"claims persisted"
		)
	end)

	it("loads the save over a re-synced or retired mastery capture", function()
		-- Game-data re-sync (tools/resync.py GAME_DATA replaces track_states): the newer capture holds more lasgun
		-- xp than the save and none of the save's claims. The save still loads, the higher xp and the union of
		-- claims are served, and claims continue from the served xp.
		data.track_states.tracks[#data.track_states.tracks + 1] = {
			id = lasgun_track,
			characters = {},
			claims = {},
			state = { xpTracked = 300, rewarded = -1, rewardedNodes = {} },
		}
		assert.is_true(
			Router.validate_state(data, { mastery = { [lasgun_track] = { xp = 160, rewarded = 0 } } }),
			"stale saved xp accepted"
		)
		router = open()
		local lasgun_entry
		for _, state in ipairs(request("/data/" .. account_id .. "/trackstate").tracks) do
			if state.id == lasgun_track then
				lasgun_entry = state
			end
		end
		assert.is_true(
			lasgun_entry
				and lasgun_entry.state.xpTracked == 300
				and lasgun_entry.state.rewarded == 0
				and lasgun_entry.claims["0"] ~= nil,
			"re-synced progress served"
		)
		assert.is_true(
			request(lasgun_tiers .. "2", { method = "POST" }) == nil
				and request(lasgun_tiers .. "1", { method = "POST" }) ~= nil
				and request(lasgun_tiers .. "2", { method = "POST" }) ~= nil
				and request(lasgun_tiers .. "3", { method = "POST" }) == nil,
			"claims continue from re-synced xp"
		)
		-- A later re-sync whose mastery list lacks the lasgun track (its weapon left the game): the save, which
		-- holds lasgun progress and claims, still loads, and the track's captured state is served as captured.
		local lasgun_listing = table.remove(data.mastery_tracks.tracks, 2)
		local reopened, retired_router = pcall(open)
		assert.is_true(reopened, "save with a retired track refused: " .. tostring(retired_router))
		if reopened then
			router = retired_router
			local retired = track_state(lasgun_track)
			assert.is_true(
				retired and retired.xpTracked == 300 and retired.rewarded == -1,
				"retired track not served as captured"
			)
		end
		data.mastery_tracks.tracks[2] = lasgun_listing
		router = open()
	end)

	it("refuses tampered crafting deltas", function()
		-- Router.validate_state refuses tampered crafting deltas.
		local function refused(state, problem)
			local ok, reason = Router.validate_state(data, state)
			assert.is_true(not ok and reason == problem, "tamper " .. problem .. " got " .. tostring(reason))
		end
		refused({ gear_crafted = { [axe_gear] = { rarity = 9 } } }, "gear_crafted rarity invalid")
		refused(
			{ gear_crafted = { [axe_gear] = { perks = { { id = perk("melee", 3), rarity = 5 } } } } },
			"gear_crafted perks invalid"
		)
		-- Issue #4: a perk a later catalogue lacks stays saved; the client drops it from the item (master_items.lua:92-120).
		assert.is_true(
			Router.validate_state(
				data,
				{ gear_crafted = { [axe_gear] = { perks = { { id = "content/items/perks/removed", rarity = 1 } } } } }
			),
			"crafted perk a later catalogue lacks refused"
		)
		refused({ gear_crafted = { [axe_gear] = { slots = {} } } }, "gear_crafted unknown-field")
		refused({ gear_crafted = { [id(0x999)] = { rarity = 2 } } }, "gear_crafted not-craftable")
		refused({ gear_removed = { [axe_gear] = true } }, "gear_removed equipped-gear")
		refused({ mastery = { [axe_track] = { xp = 601, rewarded = 0 } } }, "mastery xp out-of-range")
		refused({ mastery = { [axe_track] = { xp = -1, rewarded = 0 } } }, "mastery xp out-of-range")
		refused({ mastery = { [axe_track] = { xp = 150, rewarded = -2 } } }, "mastery rewarded out-of-range")
		refused({ mastery = { [axe_track] = { xp = 150, rewarded = 2 } } }, "mastery rewarded out-of-range")
		refused({ mastery = { [id(0x999)] = { xp = -1, rewarded = -1 } } }, "mastery wrong-type")
		refused({ mastery = { invented = { xp = 1, rewarded = -1 } } }, "mastery unknown-track")
		refused({ blessings = { bespoke_axe = { [blessing("axe", 3)] = 8 } } }, "blessings invalid-rank")
		refused({ blessings = { bespoke_axe = { [blessing("lasgun", 1)] = 1 } } }, "blessings unknown-blessing")
		assert.is_true(
			Router.validate_state(data, { mastery = { [axe_track] = { xp = 600, rewarded = 3 } } }),
			"valid mastery accepted"
		)
	end)
end)

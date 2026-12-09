-- Run from the repository root: luajit tests/offline_stores.lua.
-- Issue #7: generated credits stores of operatives created offline and Brunt's armoury. Only
-- synthetic data; no account exports or original transport are opened.
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Creation = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/creation.lua")
local Stores = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua")
local failures = 0
local function check(condition, message)
	if not condition then failures = failures + 1; io.stderr:write("FAIL ", message, "\n") end
end

-- Verified Promise constructors and settled fields: promise.lua:66-72,480-494.
local Promise = {
	resolved = function(value) return { state = "fulfilled", value = value } end,
	rejected = function(value) return { state = "rejected", value = value } end,
}
local account_id = "00000000-0000-0000-0000-000000000001"
local veteran_id = "00000000-0000-0000-0000-000000000002"
local template_id = "00000000-0000-0000-0000-000000000003"
local character_path = "/data/" .. account_id .. "/characters/"
local page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
local data, manifest = {}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
local function entry(name, path, body)
	data[name] = body
	manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
end
for _, name in ipairs(Router.required) do entry(name, "/fixture/" .. name, {}) end
manifest.files["authentication.json"] = { kind = "promise" }
manifest.files["selected_character.json"] = { kind = "promise" }
data.authentication = { sub = account_id, account_name = "synthetic" }
data.selected_character = veteran_id
data.account = { sub = account_id, characterSlots = 5, rename = {} }
manifest.files["account.json"].request_path = "/data/" .. account_id .. "/account"
data.account_core = { data = { { typePath = { "core" }, value = { selected_character = veteran_id,
	has_created_first_character = true, has_completed_onboarding = true } } } }
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = {} }
data.characters = { characters = {
	{ id = veteran_id, archetype = "veteran", inventory = { slot_primary = "gear-1" }, name = "a", gender = "male",
		selected_voice = "v", character_height = 1, lore = {} },
	{ id = template_id, archetype = "zealot", inventory = { slot_insignia = "gear-2" }, name = "b", gender = "male",
		selected_voice = "v", character_height = 1, lore = {} },
} }
-- A cumulative 30-level curve (progression.lua:12-16); the captured veteran sits at level 30.
local curve = {}
for level = 1, 30 do curve[level] = (level - 1) * 1000 end
entry("experience_table_character", "/data/experience-table/character", { levelCurve = curve })
data.progression = { progressionInfo = { { id = veteran_id, type = "character", currentLevel = 30, talentPoints = 30,
	expertisePoints = 0, currentXp = 29000, currentXpInLevel = 0, neededXpForNextLevel = -1 } } }
data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
data.game_settings = { properties = {} }
data.version_status = { allowed = true }
data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
data.crafting_mastery_settings = { extractMastery = {} }
data.stats = { stats = {}, commendations = {} }
data.commendations = { commendations = {} }
entry("character_narrative." .. veteran_id, character_path .. veteran_id .. "/narrative", { data = {} })
entry("account_wallets", "/data/" .. account_id .. "/account/wallets", { wallets = {
	{ balance = { type = "credits", amount = 100000 }, lastTransactionId = 1 } } })
entry("gear_page_a", page, { _embedded = { items = {
	{ uuid = "gear-1", slots = { "slot_primary" }, masterDataInstance = { id = "content/items/weapons/player/melee/dual_shivs_p1_m1" } },
	{ uuid = "gear-2", slots = { "slot_insignia" }, masterDataInstance = { id = "insignia" } },
} }, _links = {} })
-- The creation template's journey GETs (mission_board.lua:241-292).
for name, suffix in pairs({ character_access = "/access", character_difficulty = "/difficulty",
	character_journey_skip = "/campaigns/player-journey/skip" }) do
	entry(name .. "." .. template_id, character_path .. template_id .. suffix, { access = {} })
end

-- Catalogue shapes as master_items_download holds them (fact sheet section 3).
local weapons = {
	shivs = "content/items/weapons/player/melee/dual_shivs_p1_m1",
	autogun = "content/items/weapons/player/ranged/autogun_p1_m1",
	axe = "content/items/weapons/player/melee/combataxe_p2_m1",
	lasgun = "content/items/weapons/player/ranged/lasgun_p1_m1",
	chainsword = "content/items/weapons/player/melee/chainsword_p1_m1",
}
local catalogue = {
	insignia = { slots = { "slot_insignia" } },
	face = { slots = { "slot_body_face" }, always_owned = true },
}
local templates, unlock_level = {}, { shivs = 1, autogun = 1, axe = 2, lasgun = 5, chainsword = 12 }
for short, id in pairs(weapons) do
	local melee = id:find("/melee/", 1, true) ~= nil
	catalogue[id] = { slots = { melee and "slot_primary" or "slot_secondary" }, weapon_template = short .. "_template",
		trait_category = "bespoke_" .. short, item_type = melee and "WEAPON_MELEE" or "WEAPON_RANGED" }
	templates[short .. "_template"] = { base_stats = { [short .. "_dps_stat"] = {}, [short .. "_a_stat"] = {},
		[short .. "_b_stat"] = {}, [short .. "_c_stat"] = {}, [short .. "_d_stat"] = {} } }
	for index = 1, 3 do
		catalogue["content/items/traits/bespoke_" .. short .. "/blessing_" .. index] = { item_type = "TRAIT",
			weapon_type_restriction = { "other_name" } }
	end
end
for index = 1, 3 do
	catalogue["content/items/perks/melee_common/perk_" .. index] = { item_type = "PERK", weapon_type_restriction = { "melee_common" } }
	catalogue["content/items/perks/ranged_common/perk_" .. index] = { item_type = "PERK", weapon_type_restriction = { "ranged_common" } }
	catalogue["content/items/gadgets/defensive_gadget_" .. index] = { item_type = "GADGET",
		slots = { "slot_attachment_1", "slot_attachment_2", "slot_attachment_3" },
		trait_restrictions = { "gadget_defensive", "gadget_teamplay", "gadget_utility" } }
	catalogue["content/items/perks/gadget_common/perk_" .. index] = { item_type = "PERK",
		weapon_type_restriction = { "gadget_defensive" } }
end
catalogue["content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"] = { item_type = "PERK",
	weapon_type_restriction = { "gadget_defensive", "gadget_teamplay" } }
catalogue["content/items/traits/gadget_inate_trait/trait_inate_gadget_other"] = { item_type = "PERK",
	weapon_type_restriction = { "gadget_offensive" } }
data.master_items_download = catalogue
-- The captured veteran's armoury, shaped as capture 10 holds it (fact sheet section 5).
local bespoke = "credits_store_bespoke_weapons_veteran"
local function bespoke_offer(short, group, amount)
	return { offerId = "bespoke-" .. short, entitlement = { id = "entitlement-" .. short }, state = "active",
		sku = { category = "item_instance", name = short },
		price = { id = "bespoke-" .. short, priority = 1, amount = { type = "credits", amount = amount } },
		description = { id = "random-item", gearId = "bespoke-gear-" .. short, lootChoices = { weapons[short] },
			overrides = {}, rotation = "n/a", type = "weapon", properties = { costGroup = group, rarity = "common" } } }
end
entry("storefront_" .. bespoke .. "." .. veteran_id, "/store/storefront/" .. bespoke .. "?characterId=" .. veteran_id
	.. "&accountId=" .. account_id, { name = bespoke, catalog = { id = "catalog-bespoke" }, personal = {}, public = {
		bespoke_offer("shivs", "starter-random", 9200), bespoke_offer("chainsword", "late-random", 11600) } })

-- Game tables read through require, as verified at e46b8926c: archetypes.lua (breed; name_limits at 53cc427f),
-- weapon_unlock_settings.lua:14-25, weapon template base_stats, rank_settings.lua:17-68 and
-- player_progression_unlocks.lua:10.
local unlocks = { veteran = {} }
for short, level in pairs(unlock_level) do
	unlocks.veteran[level] = unlocks.veteran[level] or {}
	table.insert(unlocks.veteran[level], weapons[short])
end
table.sort(unlocks.veteran[1])
local ranks = {}
for rank, ratings in ipairs({ { 10, 10, 25, 25 }, { 15, 15, 35, 35 }, { 20, 20, 45, 45 }, { 25, 30, 60, 60 } }) do
	ranks[rank] = { perk_rating = { weapon = ratings[1], gadget = ratings[2] },
		trait_rating = { weapon = ratings[3], gadget = ratings[4] } }
end
local game_tables = {
	["scripts/settings/archetype/archetypes"] = { veteran = { breed = "human", name_limits = { max_length = 8 } } },
	["scripts/settings/weapon_unlock/weapon_unlock_settings"] = unlocks,
	["scripts/settings/equipment/weapon_templates/weapon_templates"] = templates,
	["scripts/settings/item/rank_settings"] = ranks,
	["scripts/settings/player/player_progression_unlocks"] = { gadget_slot_1 = 8 },
}
local function game_require(path) return assert(game_tables[path], path) end
local issued = 0
local function new_id()
	issued = issued + 1
	return string.format("00000000-0000-0000-0000-%012x", 0x100 + issued)
end
local hour = 3600000
local now = 1796400000000 + 1234 -- inside an hour
local creation = Creation.new(game_require, new_id)
local stores = Stores.new(game_require, new_id, function() return now end)

local logs = {}
local function log(message) logs[#logs + 1] = message end
local function caller_state() return "StateMainMenu", "synthetic.lua:1" end
-- Mock store honouring the save.lua contract: commit validates a deep copy before replacing state.
local function mock_store(state)
	local store = { enabled = true, generation = 0, state = state or {} }
	function store:commit(mutate)
		local draft = Router.copy(self.state)
		mutate(draft)
		if not Router.validate_state(data, draft, creation) then return false end
		self.state, self.generation = draft, self.generation + 1
		return true
	end
	return store
end
local store = mock_store()
local router = assert(Router.new(data, manifest, Promise, log, caller_state, store, creation, stores))
local function request(path, options)
	local result = router:title_request(path, options)
	return result.state == "fulfilled" and result.value.body or nil, result
end
local made = request("/data/" .. account_id .. "/characters", { method = "POST", body = { newCharacter = {
	archetype = "veteran", name = "New", gender = "male", selected_voice = "v", character_height = 1, breed = "human",
	lore = { backstory = {} }, inventory = { slot_body_face = { id = "face" } } } } })
assert(made, "created operative refused")
local created_id = made.characterId
local function store_path(name, id, personal)
	return "/store/storefront/" .. name .. "?accountId=" .. account_id .. "&characterId=" .. id .. (personal and "&personal=true" or "")
end
local credits_path = store_path("credits_store_veteran", created_id, true)
local function credits() return (request(credits_path)) end
local function balance()
	for _, wallet in ipairs(request("/data/" .. account_id .. "/account/wallets").wallets) do
		if wallet.balance.type == "credits" then return wallet.balance.amount, wallet.lastTransactionId end
	end
end
local function served_gear(uuid)
	for _, item in ipairs(request(page)._embedded.items) do
		if item.uuid == uuid then return item end
	end
end
local function buy(name, id, fields)
	local _, transaction = balance()
	local body = { storeName = name, characterId = id, latestTransactionId = transaction, ownedSkus = {} }
	for key, value in pairs(fields) do body[key] = value end
	return request("/store/" .. account_id .. "/wallets/" .. account_id .. "/purchases", { method = "POST", body = body })
end
-- The latest REQUEST line (the first denial adds a FIRST line after it).
local function denied_with(reason)
	for index = #logs, 1, -1 do
		if logs[index]:find("REQUEST ", 1, true) then return logs[index]:find("denied (" .. reason .. ")", 1, true) ~= nil end
	end
	return false
end

-- The credits rule every generated weapon must meet (stores.lua): stats from the template, a credits
-- share of budget(characterLevel), and the price formula with the family's tier.
local function budget(level) return 115 + (380 - 115) * (math.min(level, 30) - 1) / 29 end
local function round5(value) return 5 * math.floor(value / 5 + 0.5) end
local short_of, tiers = {}, { shivs = 1.226, chainsword = 1.226 }
for short, id in pairs(weapons) do short_of[id] = short end
local function valid_weapon(offer, level)
	local overrides, short = offer.description.overrides, short_of[offer.description.id]
	if not short or offer.description.type ~= "weapon" or overrides.characterLevel ~= math.max(level, unlock_level[short]) then
		return false
	end
	local base, sum = overrides.baseItemLevel, 0
	for _, stat in ipairs(overrides.base_stats) do
		if not templates[short .. "_template"].base_stats[stat.name] or stat.value < 0.02 - 1e-9 or stat.value > 0.80 + 1e-9 then
			return false
		end
		sum = sum + stat.value
	end
	local cap = budget(overrides.characterLevel)
	return #overrides.base_stats == 5 and math.floor(sum * 100 + 0.5) == base
		and base >= math.floor(0.75 * cap) and base <= math.ceil(0.83 * cap)
		and overrides.rarity == 1 + #overrides.traits + #overrides.perks
		and offer.price.amount.amount == round5(overrides.itemLevel * 19.81 * 1.439 ^ (overrides.rarity - 1) * (tiers[short] or 1))
end

-- A created level-1 operative: 25 active rarity-1 weapons of its level-1 and level-2 unlocks, the
-- rotation ending at the next full hour.
local level_one = credits()
check(level_one and #level_one.personal == 25 and level_one.name == "credits_store_veteran"
	and level_one.currentRotationEnd == string.format("%d", (math.floor(now / hour) + 1) * hour), "level-1 store not served")
for _, offer in ipairs(level_one and level_one.personal or {}) do
	local short = short_of[offer.description.id]
	check(offer.state == "active" and offer.description.overrides.rarity == 1 and short and unlock_level[short] <= 2
		and offer.description.overrides.itemLevel == offer.description.overrides.baseItemLevel
		and valid_weapon(offer, 1), "level-1 offer breaks the credits rule")
end
-- The same rotation serves the same offers; the next hour serves others.
now = now + hour - 2000
local again = credits()
check(again and again.personal[7].offerId == level_one.personal[7].offerId
	and again.personal[7].description.overrides.baseItemLevel == level_one.personal[7].description.overrides.baseItemLevel
	and again.catalog.id == level_one.catalog.id, "same rotation regenerated other offers")
now = now + 2000
local next_rotation = credits()
check(next_rotation and next_rotation.personal[7].offerId ~= level_one.personal[7].offerId
	and tonumber(next_rotation.currentRotationEnd) == tonumber(level_one.currentRotationEnd) + hour, "next rotation not new")

-- Buying a generated offer debits credits, adds the gear, shows it owned and survives a reload.
local bought_offer = next_rotation.personal[3]
local before = balance()
local result = buy("credits_store_veteran", created_id, { offerId = bought_offer.offerId, catalogId = next_rotation.catalog.id })
local gear_id = bought_offer.description.gearId
check(result and result.offer.state == "owned" and result.items[1].uuid == gear_id
	and balance() == before - bought_offer.price.amount.amount, "generated offer purchase not applied")
check(served_gear(gear_id) and served_gear(gear_id).characterId == created_id
	and served_gear(gear_id).masterDataInstance.overrides.baseItemLevel == bought_offer.description.overrides.baseItemLevel,
	"bought gear not served")
check(credits().personal[3].state == "owned", "bought offer not shown owned")
check(not buy("credits_store_veteran", created_id, { offerId = bought_offer.offerId, catalogId = next_rotation.catalog.id })
	and denied_with("already purchased"), "generated offer bought twice")
local restarted_store = mock_store(Router.copy(store.state))
local restarted = assert(Router.new(data, manifest, Promise, log, caller_state, restarted_store, creation, stores))
check(Router.validate_state(data, restarted_store.state, creation)
	and restarted:title_request(credits_path).value.body.personal[3].state == "owned", "purchase lost on reload")
now = now + hour
check(Router.validate_state(data, store.state, creation) and served_gear(gear_id), "past-rotation gear refused")

-- Level 30: gadgets join, rarity 2 and 3 weapons carry catalogue perks and blessings that fit.
store.state.progression = { [created_id] = { currentXp = 29000 } }
local level_thirty = credits()
local gadgets, rarities = 0, {}
for _, offer in ipairs(level_thirty and level_thirty.personal or {}) do
	local overrides = offer.description.overrides
	if offer.description.type == "gadget" then
		gadgets = gadgets + 1
		local trait, perk = overrides.traits[1], overrides.perks[1]
		check(catalogue[offer.description.id] and offer.description.id:match("defensive_gadget_%d$")
			and trait.id == "content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"
			and math.floor(trait.value * 100 + 0.5) == overrides.baseItemLevel
			and overrides.baseItemLevel >= 59 and overrides.baseItemLevel <= 72
			and overrides.itemLevel == overrides.baseItemLevel + (perk and 20 or 0)
			and (not perk or perk.id:match("^content/items/perks/gadget_common/"))
			and offer.price.amount.amount == round5(overrides.itemLevel * (perk and 75.8 or 52.7)), "gadget breaks its rule")
	else
		rarities[overrides.rarity] = (rarities[overrides.rarity] or 0) + 1
		local short = short_of[offer.description.id]
		local kind = catalogue[offer.description.id].slots[1] == "slot_primary" and "melee_common" or "ranged_common"
		local ratings = 0
		for _, perk in ipairs(overrides.perks) do
			check(catalogue[perk.id] and perk.id:find("/perks/" .. kind .. "/", 1, true), "perk does not fit the weapon")
			ratings = ratings + ranks[perk.rarity].perk_rating.weapon
		end
		for _, trait in ipairs(overrides.traits) do
			check(catalogue[trait.id] and trait.id:find("/traits/bespoke_" .. short .. "/", 1, true), "blessing does not fit the weapon")
			ratings = ratings + ranks[trait.rarity].trait_rating.weapon
		end
		check(valid_weapon(offer, 30) and overrides.itemLevel == overrides.baseItemLevel + ratings, "level-30 weapon breaks its rule")
	end
end
check(gadgets == 2 and (rarities[2] or 0) > 0 and (rarities[3] or 0) > 0, "level-30 store lacks gadgets or rarities")

-- Brunt's armoury builds the named weapon at the buyer's level and keeps the offer for sale.
local function check_built(response, id, short, level, message)
	local item = response and response.items[1]
	local overrides = item and item.masterDataInstance.overrides
	check(item and response.offer.state == "active" and item.characterId == id and item.masterDataInstance.id == weapons[short]
		and overrides.rarity == 1 and #overrides.traits == 0 and #overrides.perks == 0 and overrides.characterLevel == level
		and overrides.itemLevel == overrides.baseItemLevel and served_gear(item.uuid) and #overrides.base_stats == 5, message)
	return item
end
before = balance()
local first = check_built(buy(bespoke, veteran_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" }),
	veteran_id, "shivs", 30, "captured operative's armoury purchase not built")
local second = check_built(buy(bespoke, veteran_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" }),
	veteran_id, "shivs", 30, "armoury offer not sold again")
check(first and second and first.uuid ~= second.uuid and balance() == before - 2 * 9200, "armoury purchases not debited")
-- A created level-1 operative: its armoury is the captured one re-priced for level 1.
store.state.progression = nil
local armoury = request(store_path(bespoke, created_id, false))
check(armoury and #armoury.public == 2 and armoury.public[1].price.amount.amount == 2240
	and armoury.public[2].price.amount.amount == 2900, "created operative's armoury not re-priced")
check_built(buy(bespoke, created_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" }),
	created_id, "shivs", 1, "created operative's armoury purchase not built")
check(not buy(bespoke, created_id, { priceId = "bespoke-chainsword", catalogId = "catalog-bespoke" })
	and denied_with("level too low"), "weapon above the operative's level sold")
local amount, transaction = balance()
store.state.wallets[account_id].credits = { amount = 100, lastTransactionId = transaction }
check(not buy(bespoke, created_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" })
	and denied_with("insufficient balance") and balance() == 100, "armoury purchase over the wallet sold")
check(amount > 100 and Router.validate_state(data, store.state, creation), "armoury gear refused by validation")
for _, line in ipairs(logs) do
	check(not line:find(account_id, 1, true) and not line:find(created_id, 1, true), "identity leaked into log")
end
if failures > 0 then os.exit(1) end
print("offline stores: ok")

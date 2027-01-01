-- Run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/offline_stores_spec.lua.
-- Issue #7: generated credits stores of operatives created offline and Brunt's armoury. Only
-- synthetic data; no account exports or original transport are opened.
describe("offline stores", function()
	dofile("tests/dml.lua")
	local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
	local Creation = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/creation.lua")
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
	local account_id = "00000000-0000-0000-0000-000000000001"
	local veteran_id = "00000000-0000-0000-0000-000000000002"
	local template_id = "00000000-0000-0000-0000-000000000003"
	local character_path = "/data/" .. account_id .. "/characters/"
	local page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
	local data, manifest =
		{}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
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
				inventory = { slot_primary = "gear-1" },
				name = "a",
				gender = "male",
				selected_voice = "v",
				character_height = 1,
				lore = {},
			},
			{
				id = template_id,
				archetype = "zealot",
				inventory = { slot_insignia = "gear-2" },
				name = "b",
				gender = "male",
				selected_voice = "v",
				character_height = 1,
				lore = {},
			},
		},
	}
	-- A cumulative 30-level curve (progression.lua:12-16); the captured veteran sits at level 30.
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
	data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
	manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
	data.game_settings = { properties = {} }
	data.version_status = { allowed = true }
	data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
	data.crafting_mastery_settings = { extractMastery = {} }
	data.stats = { stats = {}, commendations = {} }
	data.commendations = { commendations = {} }
	entry("character_narrative." .. veteran_id, character_path .. veteran_id .. "/narrative", { data = {} })
	entry(
		"account_wallets",
		"/data/" .. account_id .. "/account/wallets",
		{ wallets = {
			{ balance = { type = "credits", amount = 100000 }, lastTransactionId = 1 },
		} }
	)
	entry("gear_page_a", page, {
		_embedded = {
			items = {
				{
					uuid = "gear-1",
					slots = { "slot_primary" },
					masterDataInstance = { id = "content/items/weapons/player/melee/dual_shivs_p1_m1" },
				},
				{ uuid = "gear-2", slots = { "slot_insignia" }, masterDataInstance = { id = "insignia" } },
				-- Weapon skins the account holds, account gear as captured skins are (issue #14).
				{
					uuid = "00000000-0000-4000-8000-0000000000a1",
					slots = { "slot_weapon_skin" },
					masterDataInstance = { id = "content/items/weapons/player/skins/shivs_skin", overrides = {} },
				},
				{
					uuid = "00000000-0000-4000-8000-0000000000a2",
					slots = { "slot_weapon_skin" },
					masterDataInstance = { id = "content/items/weapons/player/skins/autogun_skin", overrides = {} },
				},
				{
					uuid = "00000000-0000-4000-8000-0000000000a3",
					slots = { "slot_trinket_1", "slot_trinket_2" },
					masterDataInstance = { id = "content/items/weapons/player/trinkets/held_trinket", overrides = {} },
				},
			},
		},
		_links = {},
	})
	-- The creation template's journey GETs (mission_board.lua:241-292).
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
		chainsword = "content/items/weapons/player/melee/chainsword_p1_m1",
	}
	local catalogue = {
		insignia = { slots = { "slot_insignia" } },
		face = { slots = { "slot_body_face" }, always_owned = true },
		frame = { slots = { "slot_portrait_frame" }, always_owned = true },
		hair_color = { slots = { "slot_body_face_hair_color", "slot_body_hair_color" }, always_owned = true },
	}
	local templates, unlock_level = {}, { shivs = 1, autogun = 1, axe = 2, lasgun = 5, chainsword = 12 }
	for short, id in pairs(weapons) do
		local melee = id:find("/melee/", 1, true) ~= nil
		catalogue[id] = {
			slots = { melee and "slot_primary" or "slot_secondary" },
			weapon_template = short .. "_template",
			trait_category = "bespoke_" .. short,
			item_type = melee and "WEAPON_MELEE" or "WEAPON_RANGED",
		}
		templates[short .. "_template"] = {
			base_stats = {
				[short .. "_dps_stat"] = {},
				[short .. "_a_stat"] = {},
				[short .. "_b_stat"] = {},
				[short .. "_c_stat"] = {},
				[short .. "_d_stat"] = {},
			},
		}
		for index = 1, 3 do
			catalogue["content/items/traits/bespoke_" .. short .. "/blessing_" .. index] =
				{ item_type = "TRAIT", weapon_type_restriction = { "other_name" } }
		end
	end
	for index = 1, 3 do
		catalogue["content/items/perks/melee_common/perk_" .. index] =
			{ item_type = "PERK", weapon_type_restriction = { "melee_common" } }
		catalogue["content/items/perks/ranged_common/perk_" .. index] =
			{ item_type = "PERK", weapon_type_restriction = { "ranged_common" } }
		catalogue["content/items/gadgets/defensive_gadget_" .. index] = {
			item_type = "GADGET",
			slots = { "slot_attachment_1", "slot_attachment_2", "slot_attachment_3" },
			trait_restrictions = { "gadget_defensive", "gadget_teamplay", "gadget_utility" },
		}
		catalogue["content/items/perks/gadget_common/perk_" .. index] =
			{ item_type = "PERK", weapon_type_restriction = { "gadget_defensive" } }
	end
	catalogue["content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"] =
		{ item_type = "PERK", weapon_type_restriction = { "gadget_defensive", "gadget_teamplay" } }
	catalogue["content/items/traits/gadget_inate_trait/trait_inate_gadget_other"] =
		{ item_type = "PERK", weapon_type_restriction = { "gadget_offensive" } }
	data.master_items_download = catalogue
	-- The captured veteran's armoury, shaped as capture 10 holds it (fact sheet section 5).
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
				bespoke_offer("chainsword", "late-random", 11600),
			},
		}
	)
	-- The veteran's credits cosmetics store, shaped as capture 14 holds it (issue #14): public offers bought by
	-- priceId, account cosmetics with version 4 gear ids, and a bundle priced at the sum of its parts'
	-- discountValue. No weapon cosmetics store is captured.
	local cosmetics = "credits_cosmetics_store_veteran"
	local outfit = {}
	for index, part in ipairs({ "upperbody", "lowerbody", "head" }) do
		local master = "content/items/characters/player/human/gear_" .. part .. "/synthetic_" .. part
		catalogue[master] = { slots = { "slot_gear_" .. part }, item_type = "GEAR_" .. part:upper() }
		outfit[part] =
			{ master = master, gear_id = string.format("00000000-0000-4000-8000-%012x", index), sku = "sku-" .. part }
	end
	local function cosmetic_description(part)
		return {
			id = outfit[part].master,
			gearId = outfit[part].gear_id,
			overrides = {},
			type = "skin",
			rotation = "n/a",
			properties = {},
		}
	end
	local function cosmetic_offer(id, amount, sku, description)
		return {
			offerId = "offer-" .. id,
			entitlement = { id = "entitlement-" .. id, type = "Permanent", limit = 0 },
			state = "active",
			sku = sku,
			media = {},
			price = { id = "price-" .. id, priority = 1, amount = { type = "credits", amount = amount } },
			description = description,
		}
	end
	local function bundled(part, discount)
		return {
			sku = { id = outfit[part].sku, category = "item_instance" },
			description = cosmetic_description(part),
			discountValue = { type = "credits", amount = discount },
		}
	end
	entry(
		"storefront_" .. cosmetics .. "." .. veteran_id,
		"/store/storefront/" .. cosmetics .. "?characterId=" .. veteran_id .. "&accountId=" .. account_id,
		{
			name = cosmetics,
			catalog = { id = "catalog-cosmetics" },
			personal = {},
			public = {
				cosmetic_offer("upper", 5000, { category = "item_instance" }, cosmetic_description("upperbody")),
				cosmetic_offer("head", 8000, { category = "item_instance" }, cosmetic_description("head")),
				cosmetic_offer("set", 7000, { category = "bundle" }, {
					id = "<n/a>",
					type = "bundle",
					overrides = {},
					properties = {},
					contents = { bundled = { bundled("upperbody", 4000), bundled("lowerbody", 3000) } },
				}),
			},
		}
	)
	-- Weapon skins fit the weapons whose weapon_template their weapon_template_restriction lists; the
	-- account holds the shivs and autogun skins, not the axe skin.
	local skins = {}
	for _, short in ipairs({ "shivs", "autogun", "axe" }) do
		skins[short] = "content/items/weapons/player/skins/" .. short .. "_skin"
		catalogue[skins[short]] = {
			slots = { "slot_weapon_skin" },
			item_type = "WEAPON_SKIN",
			weapon_template_restriction = { short .. "_template" },
		}
	end
	local shivs_skin_gear, autogun_skin_gear =
		"00000000-0000-4000-8000-0000000000a1", "00000000-0000-4000-8000-0000000000a2"
	-- Weapon trinkets: the shivs carry a live slot_trinket_1 and an unused slot_trinket_2; the shivs skin's
	-- preview item swaps them (items.lua:517-546). The account holds one trinket, not the other.
	local unused_trinket = "content/items/weapons/player/trinkets/unused_trinket"
	catalogue[weapons.shivs].attachments = {
		grip = {
			children = {
				slot_trinket_1 = { item = "content/items/weapons/player/trinkets/empty_trinket" },
				trinket_hook = { children = { slot_trinket_2 = { item = unused_trinket } } },
			},
		},
	}
	catalogue[skins.shivs].preview_item = skins.shivs .. "_preview"
	catalogue[skins.shivs .. "_preview"] = {
		attachments = {
			grip = {
				children = {
					slot_trinket_1 = { item = unused_trinket },
					trinket_hook = { children = { slot_trinket_2 = { item = "" } } },
				},
			},
		},
	}
	local trinkets = {
		held = "content/items/weapons/player/trinkets/held_trinket",
		unheld = "content/items/weapons/player/trinkets/unheld_trinket",
	}
	for _, id in pairs(trinkets) do
		catalogue[id] = { slots = { "slot_trinket_1", "slot_trinket_2" }, item_type = "WEAPON_TRINKET" }
	end
	local held_trinket_gear = "00000000-0000-4000-8000-0000000000a3"
	local grip_slot, hook_slot = "grip.children.slot_trinket_1", "grip.children.trinket_hook.children.slot_trinket_2"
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
		ranks[rank] = {
			perk_rating = { weapon = ratings[1], gadget = ratings[2] },
			trait_rating = { weapon = ratings[3], gadget = ratings[4] },
		}
	end
	local game_tables = {
		["scripts/settings/archetype/archetypes"] = { veteran = { breed = "human", name_limits = { max_length = 8 } } },
		["scripts/settings/weapon_unlock/weapon_unlock_settings"] = unlocks,
		["scripts/settings/equipment/weapon_templates/weapon_templates"] = templates,
		["scripts/settings/item/rank_settings"] = ranks,
		["scripts/settings/player/player_progression_unlocks"] = { gadget_slot_1 = 8 },
	}
	local function game_require(path)
		return assert(game_tables[path], path)
	end
	-- Version 4 ids, as the router mints gear with (router_writes.lua master_equip).
	local issued = 0
	local function new_id()
		issued = issued + 1
		return string.format("00000000-0000-4000-8000-%012x", 0x100 + issued)
	end
	local hour = 3600000
	local now = 1796400000000 + 1234 -- inside an hour
	-- The captured veteran's credits store, its rotation ending at the next full hour as captured stores do.
	local captured_end = (math.floor(now / hour) + 1) * hour
	entry(
		"storefront_credits_store_veteran." .. veteran_id,
		"/store/storefront/credits_store_veteran?characterId="
			.. veteran_id
			.. "&accountId="
			.. account_id
			.. "&personal=true",
		{
			name = "credits_store_veteran",
			catalog = { id = "catalog-captured" },
			currentRotationEnd = string.format("%d", captured_end),
			personal = {
				{
					offerId = "captured-1",
					state = "active",
					sku = { id = "sku" },
					entitlement = { id = "entitlement" },
					price = { id = "price-captured-1", priority = 1, amount = { type = "credits", amount = 100 } },
					description = {
						gearId = "captured-gear-1",
						id = weapons.shivs,
						type = "weapon",
						rotation = "day_1/24",
						properties = {},
						overrides = { rarity = 1, traits = {}, perks = {} },
					},
				},
			},
			public = {},
		}
	)
	local creation = Creation.new(game_require, new_id)
	local stores = Stores.new(game_require, new_id, function()
		return now
	end)
	local logs = {}
	local function log(message)
		logs[#logs + 1] = message
	end
	local function caller_state()
		return "StateMainMenu", "synthetic.lua:1"
	end
	-- Mock store honouring the save.lua contract: commit validates a deep copy before replacing state.
	local function mock_store(state, dataset)
		local store = { enabled = true, generation = 0, state = state or {} }
		function store:commit(mutate)
			local draft = Router.copy(self.state)
			mutate(draft)
			if not Router.validate_state(dataset or data, draft, creation) then
				return false
			end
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
	local made = request("/data/" .. account_id .. "/characters", {
		method = "POST",
		body = {
			newCharacter = {
				archetype = "veteran",
				name = "New",
				gender = "male",
				selected_voice = "v",
				character_height = 1,
				breed = "human",
				lore = { backstory = {} },
				inventory = { slot_body_face = { id = "face" } },
			},
		},
	})
	assert(made, "created operative refused")
	local created_id = made.characterId
	local function store_path(name, id, personal)
		return "/store/storefront/"
			.. name
			.. "?accountId="
			.. account_id
			.. "&characterId="
			.. id
			.. (personal and "&personal=true" or "")
	end
	local credits_path = store_path("credits_store_veteran", created_id, true)
	local function credits()
		return (request(credits_path))
	end
	local function balance()
		for _, wallet in ipairs(request("/data/" .. account_id .. "/account/wallets").wallets) do
			if wallet.balance.type == "credits" then
				return wallet.balance.amount, wallet.lastTransactionId
			end
		end
	end
	local function served_gear(uuid)
		for _, item in ipairs(request(page)._embedded.items) do
			if item.uuid == uuid then
				return item
			end
		end
	end
	local function buy(name, id, fields)
		local _, transaction = balance()
		local body = { storeName = name, characterId = id, latestTransactionId = transaction, ownedSkus = {} }
		for key, value in pairs(fields) do
			body[key] = value
		end
		return request(
			"/store/" .. account_id .. "/wallets/" .. account_id .. "/purchases",
			{ method = "POST", body = body }
		)
	end
	-- The latest REQUEST line (the first denial adds a FIRST line after it).
	local function denied_with(reason)
		for index = #logs, 1, -1 do
			if logs[index]:find("REQUEST ", 1, true) then
				return logs[index]:find("denied (" .. reason .. ")", 1, true) ~= nil
			end
		end
		return false
	end
	-- The credits rule every generated weapon must meet (stores.lua): stats from the template, a credits
	-- share of budget(characterLevel), and the price formula with the family's tier.
	local function budget(level)
		return 115 + (380 - 115) * (math.min(level, 30) - 1) / 29
	end
	local function round5(value)
		return 5 * math.floor(value / 5 + 0.5)
	end
	local short_of, tiers = {}, { shivs = 1.226, chainsword = 1.226 }
	for short, id in pairs(weapons) do
		short_of[id] = short
	end
	local function valid_weapon(offer, level)
		local overrides, short = offer.description.overrides, short_of[offer.description.id]
		if
			not short
			or offer.description.type ~= "weapon"
			or overrides.characterLevel ~= math.max(level, unlock_level[short])
		then
			return false
		end
		local base, sum = overrides.baseItemLevel, 0
		for _, stat in ipairs(overrides.base_stats) do
			if
				not templates[short .. "_template"].base_stats[stat.name]
				or stat.value < 0.02 - 1e-9
				or stat.value > 0.80 + 1e-9
			then
				return false
			end
			sum = sum + stat.value
		end
		local cap = budget(overrides.characterLevel)
		return #overrides.base_stats == 5
			and math.floor(sum * 100 + 0.5) == base
			and base >= math.floor(0.75 * cap)
			and base <= math.ceil(0.83 * cap)
			and overrides.rarity == 1 + #overrides.traits + #overrides.perks
			and offer.price.amount.amount
				== round5(overrides.itemLevel * 19.81 * 1.439 ^ (overrides.rarity - 1) * (tiers[short] or 1))
	end

	local level_one
	-- A created level-1 operative: 25 active rarity-1 weapons of its level-1 and level-2 unlocks, the
	-- rotation ending at the next full hour.
	it("serves a created level-1 operative 25 rarity-1 weapons until the next full hour", function()
		level_one = credits()
		assert.is_true(
			level_one
				and #level_one.personal == 25
				and level_one.name == "credits_store_veteran"
				and level_one.currentRotationEnd == string.format("%d", (math.floor(now / hour) + 1) * hour),
			"level-1 store not served"
		)
		for _, offer in ipairs(level_one and level_one.personal or {}) do
			local short = short_of[offer.description.id]
			assert.is_true(
				offer.state == "active"
					and offer.description.overrides.rarity == 1
					and short
					and unlock_level[short] <= 2
					and offer.description.overrides.itemLevel == offer.description.overrides.baseItemLevel
					and valid_weapon(offer, 1),
				"level-1 offer breaks the credits rule"
			)
		end
	end)

	local next_rotation
	-- The same rotation serves the same offers; the next hour serves others.
	it("serves the same offers within a rotation and new ones the next hour", function()
		now = now + hour - 2000
		local again = credits()
		local function base_level(offer)
			return offer.description.overrides.baseItemLevel
		end
		assert.is_true(
			again
				and again.personal[7].offerId == level_one.personal[7].offerId
				and base_level(again.personal[7]) == base_level(level_one.personal[7])
				and again.catalog.id == level_one.catalog.id,
			"same rotation regenerated other offers"
		)
		now = now + 2000
		next_rotation = credits()
		assert.is_true(
			next_rotation
				and next_rotation.personal[7].offerId ~= level_one.personal[7].offerId
				and tonumber(next_rotation.currentRotationEnd) == tonumber(level_one.currentRotationEnd) + hour,
			"next rotation not new"
		)
	end)

	local before
	-- Buying a generated offer debits credits, adds the gear, shows it owned and survives a reload.
	it("debits a generated purchase, serves the gear owned and keeps it on reload", function()
		local bought_offer = next_rotation.personal[3]
		before = balance()
		local result = buy(
			"credits_store_veteran",
			created_id,
			{ offerId = bought_offer.offerId, catalogId = next_rotation.catalog.id }
		)
		local gear_id = bought_offer.description.gearId
		assert.is_true(
			result
				and result.offer.state == "owned"
				and result.items[1].uuid == gear_id
				and balance() == before - bought_offer.price.amount.amount,
			"generated offer purchase not applied"
		)
		assert.is_true(
			served_gear(gear_id)
				and served_gear(gear_id).characterId == created_id
				and served_gear(gear_id).masterDataInstance.overrides.baseItemLevel
					== bought_offer.description.overrides.baseItemLevel,
			"bought gear not served"
		)
		assert.is_true(credits().personal[3].state == "owned", "bought offer not shown owned")
		assert.is_true(
			not buy(
					"credits_store_veteran",
					created_id,
					{ offerId = bought_offer.offerId, catalogId = next_rotation.catalog.id }
				) and denied_with("already purchased"),
			"generated offer bought twice"
		)
		local restarted_store = mock_store(Router.copy(store.state))
		local restarted =
			assert(Router.new(data, manifest, Promise, log, caller_state, restarted_store, creation, stores))
		assert.is_true(
			Router.validate_state(data, restarted_store.state, creation)
				and restarted:title_request(credits_path).value.body.personal[3].state == "owned",
			"purchase lost on reload"
		)
		now = now + hour
		assert.is_truthy(
			Router.validate_state(data, store.state, creation) and served_gear(gear_id),
			"past-rotation gear refused"
		)
	end)

	-- A captured operative keeps its captured credits store until the captured rotation ends, then gets a
	-- generated one. Served as captured, the ended store kept the vendor refetching every frame
	-- (vendor_view_base.lua:633-643), so its offers never showed.
	it("generates a captured operative's credits store once the captured rotation has ended", function()
		local saved_now = now
		local captured_path = store_path("credits_store_veteran", veteran_id, true)
		now = captured_end - 1
		local kept = request(captured_path)
		assert.is_true(
			kept and kept.personal[1].offerId == "captured-1" and tonumber(kept.currentRotationEnd) == captured_end,
			"captured store not served within its rotation"
		)
		now = captured_end
		local rotated = request(captured_path)
		assert.is_true(
			rotated
				and #rotated.personal == 25
				and rotated.catalog.id ~= "catalog-captured"
				and tonumber(rotated.currentRotationEnd) == captured_end + hour,
			"ended captured store not replaced by a generated one"
		)
		local cheapest = rotated.personal[1]
		for _, offer in ipairs(rotated.personal) do
			if offer.price.amount.amount < cheapest.price.amount.amount then
				cheapest = offer
			end
		end
		local amount = balance()
		local result =
			buy("credits_store_veteran", veteran_id, { offerId = cheapest.offerId, catalogId = rotated.catalog.id })
		local gear_id = cheapest.description.gearId
		assert.is_true(
			result
				and served_gear(gear_id)
				and served_gear(gear_id).characterId == veteran_id
				and balance() == amount - cheapest.price.amount.amount,
			"generated offer of a captured operative not sold"
		)
		assert.is_true(
			not buy("credits_store_veteran", veteran_id, { offerId = "captured-1", catalogId = "catalog-captured" })
				and denied_with("catalog mismatch"),
			"offer of an ended captured store sold"
		)
		now = saved_now
	end)

	-- A captured operative whose store the capture lacks, since it never opened that vendor online, gets a
	-- generated one instead of a denial.
	it("generates a captured operative's store the capture lacks", function()
		local key = "storefront_credits_store_veteran." .. veteran_id
		local captured = data[key]
		data[key] = nil
		local generated = request(store_path("credits_store_veteran", veteran_id, true))
		data[key] = captured
		assert.is_true(generated and #generated.personal == 25, "uncaptured store of a captured operative denied")
	end)

	-- An operative synced into the save can lack its armoury; another captured operative of its class has one.
	it("serves and sells a captured operative the armoury of another one of its class", function()
		local second_id = "77777777-7777-4777-8777-777777777777"
		local second = Router.copy(data.characters.characters[1])
		second.id = second_id
		for _, character in ipairs(data.characters.characters) do
			if character.id == veteran_id then
				second.archetype = character.archetype
			end
		end
		second.inventory = {}
		local synced = Router.copy(data)
		table.insert(synced.characters.characters, second)
		local synced_store = mock_store(Router.copy(store.state), synced)
		local synced_router =
			assert(Router.new(synced, manifest, Promise, log, caller_state, synced_store, creation, stores))
		local armoury = synced_router:title_request(store_path(bespoke, second_id, false))
		assert.is_true(
			armoury.state == "fulfilled" and #armoury.value.body.public == 2,
			"armoury of a captured operative without its own denied"
		)
		local bought =
			synced_router:title_request("/store/" .. account_id .. "/wallets/" .. account_id .. "/purchases", {
				method = "POST",
				body = {
					storeName = bespoke,
					characterId = second_id,
					latestTransactionId = select(2, balance()),
					ownedSkus = {},
					priceId = "bespoke-shivs",
					catalogId = "catalog-bespoke",
				},
			})
		assert.is_true(
			bought.state == "fulfilled" and bought.value.body.items[1].characterId == second_id,
			"borrowed armoury offer not sold"
		)
	end)

	-- Level 30: gadgets join, rarity 2 and 3 weapons carry catalogue perks and blessings that fit.
	it("adds gadgets and fitting perks and blessings at level 30", function()
		store.state.progression = { [created_id] = { currentXp = 29000 } }
		local level_thirty = credits()
		local gadgets, rarities = 0, {}
		for _, offer in ipairs(level_thirty and level_thirty.personal or {}) do
			local overrides = offer.description.overrides
			if offer.description.type == "gadget" then
				gadgets = gadgets + 1
				local trait, perk = overrides.traits[1], overrides.perks[1]
				assert.is_true(
					catalogue[offer.description.id]
						and offer.description.id:match("defensive_gadget_%d$")
						and trait.id == "content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"
						and math.floor(trait.value * 100 + 0.5) == overrides.baseItemLevel
						and overrides.baseItemLevel >= 59
						and overrides.baseItemLevel <= 72
						and overrides.itemLevel == overrides.baseItemLevel + (perk and 20 or 0)
						and (not perk or perk.id:match("^content/items/perks/gadget_common/"))
						and offer.price.amount.amount == round5(overrides.itemLevel * (perk and 75.8 or 52.7)),
					"gadget breaks its rule"
				)
			else
				rarities[overrides.rarity] = (rarities[overrides.rarity] or 0) + 1
				local short = short_of[offer.description.id]
				local kind = catalogue[offer.description.id].slots[1] == "slot_primary" and "melee_common"
					or "ranged_common"
				local ratings = 0
				for _, perk in ipairs(overrides.perks) do
					assert.is_truthy(
						catalogue[perk.id] and perk.id:find("/perks/" .. kind .. "/", 1, true),
						"perk does not fit the weapon"
					)
					ratings = ratings + ranks[perk.rarity].perk_rating.weapon
				end
				for _, trait in ipairs(overrides.traits) do
					assert.is_truthy(
						catalogue[trait.id] and trait.id:find("/traits/bespoke_" .. short .. "/", 1, true),
						"blessing does not fit the weapon"
					)
					ratings = ratings + ranks[trait.rarity].trait_rating.weapon
				end
				assert.is_true(
					valid_weapon(offer, 30) and overrides.itemLevel == overrides.baseItemLevel + ratings,
					"level-30 weapon breaks its rule"
				)
			end
		end
		assert.is_true(
			gadgets == 2 and (rarities[2] or 0) > 0 and (rarities[3] or 0) > 0,
			"level-30 store lacks gadgets or rarities"
		)
	end)

	local check_built
	local first
	-- Brunt's armoury builds the named weapon at the buyer's level and keeps the offer for sale.
	it("builds Brunt's armoury weapon at the buyer's level and keeps the offer", function()
		check_built = function(response, id, short, level, message)
			local item = response and response.items[1]
			local overrides = item and item.masterDataInstance.overrides
			assert.is_true(
				item
					and response.offer.state == "active"
					and item.characterId == id
					and item.masterDataInstance.id == weapons[short]
					and overrides.rarity == 1
					and #overrides.traits == 0
					and #overrides.perks == 0
					and overrides.characterLevel == level
					and overrides.itemLevel == overrides.baseItemLevel
					and served_gear(item.uuid)
					and #overrides.base_stats == 5,
				message
			)
			return item
		end
		before = balance()
		first = check_built(
			buy(bespoke, veteran_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" }),
			veteran_id,
			"shivs",
			30,
			"captured operative's armoury purchase not built"
		)
		local second = check_built(
			buy(bespoke, veteran_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" }),
			veteran_id,
			"shivs",
			30,
			"armoury offer not sold again"
		)
		assert.is_true(
			first and second and first.uuid ~= second.uuid and balance() == before - 2 * 9200,
			"armoury purchases not debited"
		)
	end)

	-- A created level-1 operative: its armoury is the captured one re-priced for level 1.
	it("re-prices the armoury for a created level-1 operative", function()
		store.state.progression = nil
		local armoury = request(store_path(bespoke, created_id, false))
		assert.is_true(
			armoury
				and #armoury.public == 2
				and armoury.public[1].price.amount.amount == 2240
				and armoury.public[2].price.amount.amount == 2900,
			"created operative's armoury not re-priced"
		)
		check_built(
			buy(bespoke, created_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" }),
			created_id,
			"shivs",
			1,
			"created operative's armoury purchase not built"
		)
		assert.is_true(
			not buy(bespoke, created_id, { priceId = "bespoke-chainsword", catalogId = "catalog-bespoke" })
				and denied_with("level too low"),
			"weapon above the operative's level sold"
		)
		local amount, transaction = balance()
		store.state.wallets[account_id].credits = { amount = 100, lastTransactionId = transaction }
		assert.is_true(
			not buy(bespoke, created_id, { priceId = "bespoke-shivs", catalogId = "catalog-bespoke" })
				and denied_with("insufficient balance")
				and balance() == 100,
			"armoury purchase over the wallet sold"
		)
		assert.is_true(
			amount > 100 and Router.validate_state(data, store.state, creation),
			"armoury gear refused by validation"
		)
	end)

	local buy_cosmetic
	-- Issue #14: the captured credits cosmetics store serves every operative, created ones included.
	it("serves the captured credits cosmetics store to every operative", function()
		local served_cosmetics = request(store_path(cosmetics, created_id, false))
		assert.is_true(
			served_cosmetics
				and #served_cosmetics.public == 3
				and served_cosmetics._links.self.href == store_path(cosmetics, created_id, false)
				and (request(store_path(cosmetics, veteran_id, false)) or {}).name == cosmetics,
			"cosmetics store not served"
		)
		-- The cryptic and dauntless tabs come with personal=true (store.lua:92-97).
		local personal_cosmetics = request(store_path(cosmetics, veteran_id, true))
		assert.is_true(
			personal_cosmetics
				and #personal_cosmetics.public == 3
				and personal_cosmetics._links.self.href == store_path(cosmetics, veteran_id, true),
			"cosmetics store asked with personal=true not served"
		)
		assert.is_true(
			not request(store_path("credits_weapon_cosmetics_store_veteran", veteran_id, false))
				and denied_with("uncaptured store"),
			"uncaptured weapon cosmetics store served"
		)
		assert.is_true(
			not request(store_path("premium_store_skins_veteran", veteran_id, false)),
			"premium store served"
		)
		local _, latest = balance()
		store.state.wallets[account_id].credits = { amount = 12000, lastTransactionId = latest }
		buy_cosmetic = function(id, fields)
			fields.catalogId = fields.catalogId or "catalog-cosmetics"
			return buy(cosmetics, id, fields)
		end
	end)

	-- A bought cosmetic is account gear: debited, served without characterId, equippable and kept after a restart.
	it("sells a cosmetic as account gear", function()
		local bought_upper = buy_cosmetic(veteran_id, { priceId = "price-upper" })
		assert.is_true(
			bought_upper
				and bought_upper.offer.state == "owned"
				and bought_upper.amount.amount == 5000
				and #bought_upper.items == 1
				and bought_upper.items[1].uuid == outfit.upperbody.gear_id
				and balance() == 7000,
			"cosmetic purchase not applied"
		)
		local upper = served_gear(outfit.upperbody.gear_id)
		assert.is_true(
			upper
				and upper.characterId == nil
				and upper.masterDataInstance.id == outfit.upperbody.master
				and upper.slots[1] == "slot_gear_upperbody",
			"bought cosmetic not served as account gear"
		)
		assert.is_true(
			not buy_cosmetic(created_id, { priceId = "price-upper" })
				and denied_with("already owned")
				and balance() == 7000,
			"owned cosmetic sold again"
		)
	end)

	-- A bundle holding an owned part costs its other parts' discountValue and must name the owned part's sku.
	it("prices a bundle by its unowned parts and keeps cosmetics after a restart", function()
		assert.is_true(
			not buy_cosmetic(veteran_id, { priceId = "price-set" }) and denied_with("owned skus mismatch"),
			"bundle sold without its owned skus"
		)
		local bought_set = buy_cosmetic(veteran_id, { priceId = "price-set", ownedSkus = { outfit.upperbody.sku } })
		assert.is_true(
			bought_set
				and bought_set.amount.amount == 3000
				and #bought_set.items == 1
				and bought_set.items[1].uuid == outfit.lowerbody.gear_id
				and balance() == 4000,
			"bundle not sold at its discounted price"
		)
		assert.is_true(
			not buy_cosmetic(veteran_id, { priceId = "price-head" })
				and denied_with("insufficient balance")
				and balance() == 4000,
			"cosmetic over the wallet sold"
		)
		assert.is_true(
			not buy(
					"premium_store_skins_veteran",
					veteran_id,
					{ priceId = "price-head", catalogId = "catalog-cosmetics" }
				) and balance() == 4000,
			"premium store purchase accepted"
		)
		local equipped = request(
			character_path .. veteran_id .. "/inventory/",
			{ method = "PUT", body = { { instanceId = outfit.upperbody.gear_id, slotId = "slot_gear_upperbody" } } }
		)
		assert.is_true(equipped ~= nil, "bought cosmetic not equippable")
		local cold_store = mock_store(Router.copy(store.state))
		local cold = assert(Router.new(data, manifest, Promise, log, caller_state, cold_store, creation, stores))
		local fetched = cold:title_request(
			character_path .. veteran_id .. "?includeInventoryDetails=true&includeProgressionDetails=true"
		)
		local cold_items = {}
		for _, item in ipairs(fetched.state == "fulfilled" and fetched.value.body._embedded.items or {}) do
			cold_items[item.uuid] = item
		end
		local cold_wallets = cold:title_request("/data/" .. account_id .. "/account/wallets").value.body.wallets
		assert.is_true(
			fetched.state == "fulfilled"
				and fetched.value.body.character.inventory.slot_gear_upperbody == outfit.upperbody.gear_id
				and cold_items[outfit.upperbody.gear_id]
				and cold_wallets[1].balance.amount == 4000,
			"cosmetic lost on restart"
		)
	end)

	-- The save names only cosmetics the captured stores sell, with their own items.
	it("refuses saves naming unsold cosmetics", function()
		local forged = Router.copy(store.state)
		forged.cosmetics["00000000-0000-4000-8000-0000000000ff"] = outfit.head.master
		local misnamed = Router.copy(store.state)
		misnamed.cosmetics[outfit.lowerbody.gear_id] = outfit.head.master
		assert.is_true(
			not Router.validate_state(data, forged, creation) and not Router.validate_state(data, misnamed, creation),
			"unsold cosmetic accepted by validation"
		)
	end)

	-- The inventory equips an always-owned item by master id (inventory_background_view.lua:905-916,936-938): the
	-- account's gear of that master, else gear added once and shared from then on.
	it("equips always-owned items by master id and keeps them after a restart", function()
		local function equip(id, slot, master)
			return request(
				character_path .. id .. "/inventory/",
				{ method = "PUT", body = { { masterId = master, slotId = slot } } }
			)
		end
		local function inventory(of, id)
			local fetched =
				of:title_request(character_path .. id .. "?includeInventoryDetails=true&includeProgressionDetails=true")
			return fetched.state == "fulfilled" and fetched.value.body.character.inventory or {}
		end
		local face = inventory(router, created_id).slot_body_face
		assert.is_true(
			face ~= nil
				and equip(veteran_id, "slot_body_face", "face") ~= nil
				and inventory(router, veteran_id).slot_body_face == face
				and store.state.master_gear == nil,
			"the account's gear of an always-owned item not reused"
		)
		assert.is_true(equip(veteran_id, "slot_portrait_frame", "frame") ~= nil, "always-owned frame not equipped")
		local frame = inventory(router, veteran_id).slot_portrait_frame
		local added = served_gear(frame)
		assert.is_true(
			store.state.master_gear[frame] == "frame"
				and added
				and added.characterId == nil
				and added.masterDataInstance.id == "frame"
				and added.slots[1] == "slot_portrait_frame",
			"always-owned frame not added as account gear"
		)
		assert.is_true(
			equip(created_id, "slot_portrait_frame", "frame") ~= nil
				and inventory(router, created_id).slot_portrait_frame == frame
				and next(store.state.master_gear, next(store.state.master_gear)) == nil,
			"added frame not shared"
		)
		assert.is_true(
			not equip(veteran_id, "slot_insignia", "insignia") and denied_with("not an always-owned item"),
			"item that is not always owned equipped by master id"
		)
		assert.is_true(
			not equip(veteran_id, "slot_insignia", "frame") and denied_with("item does not fit the slot"),
			"frame equipped outside its slots"
		)
		local cold = assert(
			Router.new(
				data,
				manifest,
				Promise,
				log,
				caller_state,
				mock_store(Router.copy(store.state)),
				creation,
				stores
			)
		)
		assert.is_true(inventory(cold, veteran_id).slot_portrait_frame == frame, "added frame lost on restart")
		local unowned = Router.copy(store.state)
		unowned.master_gear["00000000-0000-4000-8000-0000000000fe"] = "insignia"
		local taken = Router.copy(store.state)
		taken.master_gear[outfit.head.gear_id] = "frame"
		assert.is_true(
			not Router.validate_state(data, unowned, creation) and not Router.validate_state(data, taken, creation),
			"save adding gear for an item that is not always owned, or under a taken id, accepted"
		)
	end)

	-- The Barber sends every changed slot in one request. Recorded gear of a hair colour lists only the hair, so
	-- facial hair of the same colour needs gear of its own.
	it("gives hair and facial hair the same colour", function()
		local own_data = Router.copy(data)
		local own_store = mock_store(Router.copy(store.state), own_data)
		local hair = "00000000-0000-4000-8000-0000000000fd"
		for name, body in pairs(own_data) do
			if name:match("^gear_page_") and not (body._links and body._links.next) then
				table.insert(
					body._embedded.items,
					{ uuid = hair, slots = { "slot_body_hair_color" }, masterDataInstance = { id = "hair_color" } }
				)
			end
		end
		local own = assert(Router.new(own_data, manifest, Promise, log, caller_state, own_store, creation, stores))
		local result = own:title_request(character_path .. veteran_id .. "/inventory/", {
			method = "PUT",
			body = {
				{ masterId = "hair_color", slotId = "slot_body_hair_color" },
				{ masterId = "hair_color", slotId = "slot_body_face_hair_color" },
			},
		})
		assert.is_true(result.state == "fulfilled", "the Barber's hair colours refused")
		local worn = own_store.state.characters[veteran_id].inventory
		assert.is_true(worn.slot_body_hair_color == hair, "recorded hair colour not reused")
		assert.is_true(
			own_store.state.master_gear[worn.slot_body_face_hair_color] == "hair_color",
			"facial hair colour not added as account gear"
		)
		assert.is_true(Router.validate_state(own_data, own_store.state, creation), "saved colours refused on reload")
	end)

	it("deletes a created operative whose always-owned gear another operative wears", function()
		local own_store = mock_store(Router.copy(store.state))
		local own = assert(Router.new(data, manifest, Promise, log, caller_state, own_store, creation, stores))
		local face = own_store.state.characters[veteran_id].inventory.slot_body_face
		assert.is_true(own_store.state.created[created_id].gear[face] ~= nil, "fixture face is not the created one's")
		local result = own:title_request(character_path .. created_id, { method = "DELETE" })
		assert.is_true(result.state == "fulfilled", "deletion refused for a shared always-owned item")
		assert.is_true(
			(own_store.state.created or {})[created_id] == nil and own_store.state.master_gear[face] == "face",
			"shared face not kept as account gear"
		)
		assert.is_true(Router.validate_state(data, own_store.state, creation), "save after the deletion refused")
	end)

	local put_skin
	local weapon_id
	-- Issue #14: a held skin that fits the weapon is applied, served after a restart and removed again.
	it("applies, keeps and removes a held weapon skin that fits", function()
		local function skin_path(weapon)
			return "/data/" .. account_id .. "/account/gear/" .. weapon .. "/overrides/slot_weapon_skin"
		end
		put_skin = function(weapon, ref)
			return request(skin_path(weapon), { method = "PUT", body = ref and { itemRef = ref } or nil })
		end
		local function skin_of(item)
			return item and item.masterDataInstance.overrides and item.masterDataInstance.overrides.slot_weapon_skin
		end
		weapon_id = first and first.uuid or "missing"
		local skinned = put_skin(weapon_id, shivs_skin_gear)
		assert.is_true(
			skinned
				and skinned.item.uuid == weapon_id
				and skin_of(skinned.item) == skins.shivs
				and skin_of(served_gear(weapon_id)) == skins.shivs
				and store.state.weapon_skins[weapon_id] == skins.shivs,
			"weapon skin not applied"
		)
		assert.is_true(
			not put_skin(weapon_id, autogun_skin_gear) and denied_with("skin does not fit"),
			"unfitting skin applied"
		)
		assert.is_true(
			not put_skin(weapon_id, "00000000-0000-4000-8000-0000000000a9") and denied_with("unowned cosmetic"),
			"unheld skin applied"
		)
		assert.is_true(
			not put_skin(weapon_id, outfit.upperbody.gear_id) and denied_with("unowned cosmetic"),
			"non-skin gear applied as a skin"
		)
		assert.is_true(
			not put_skin("00000000-0000-4000-8000-0000000000a8", shivs_skin_gear) and denied_with("not a weapon"),
			"skin applied to unknown gear"
		)
		assert.is_true(
			not put_skin(shivs_skin_gear, shivs_skin_gear) and denied_with("not a weapon"),
			"skin applied to a skin"
		)
		local skin_store = mock_store(Router.copy(store.state))
		local skin_restart =
			assert(Router.new(data, manifest, Promise, log, caller_state, skin_store, creation, stores))
		local restarted_weapon
		for _, item in ipairs(skin_restart:title_request(page).value.body._embedded.items) do
			if item.uuid == weapon_id then
				restarted_weapon = item
			end
		end
		assert.is_true(skin_of(restarted_weapon) == skins.shivs, "weapon skin lost on restart")
		local unskinned = put_skin(weapon_id, nil)
		assert.is_true(
			unskinned
				and skin_of(unskinned.item) == nil
				and skin_of(served_gear(weapon_id)) == nil
				and store.state.weapon_skins[weapon_id] == "",
			"weapon skin not removed"
		)
	end)

	-- The save names only held skins that fit known weapons.
	it("refuses saves naming skins that do not fit", function()
		local function skin_state(weapon, skin)
			local state = Router.copy(store.state)
			state.weapon_skins[weapon] = skin
			return state
		end
		assert.is_true(
			Router.validate_state(data, skin_state(weapon_id, skins.shivs), creation)
				and not Router.validate_state(data, skin_state(weapon_id, skins.axe), creation)
				and not Router.validate_state(data, skin_state(weapon_id, skins.autogun), creation)
				and not Router.validate_state(
					data,
					skin_state("00000000-0000-4000-8000-0000000000a8", skins.shivs),
					creation
				),
			"weapon skin validation wrong"
		)
	end)

	local put_trinket
	local trinket_of
	-- Issue #14: a held trinket is attached at the slot the client picks for the weapon and its skin, served
	-- after a restart and removed again.
	it("attaches a held trinket at the slot the client picks", function()
		local function trinket_path(weapon, slot)
			return "/data/" .. account_id .. "/account/gear/" .. weapon .. "/overrides/attachments." .. slot .. ".item"
		end
		put_trinket = function(weapon, slot, ref)
			return request(trinket_path(weapon, slot), { method = "PUT", body = ref and { itemRef = ref } or nil })
		end
		trinket_of = function(item, slot)
			local node = item and item.masterDataInstance.overrides and item.masterDataInstance.overrides.attachments
			for key in slot:gmatch("[^.]+") do
				node = type(node) == "table" and node[key] or nil
			end
			return type(node) == "table" and node.item or nil
		end
		local trinketed = put_trinket(weapon_id, grip_slot, held_trinket_gear)
		assert.is_true(
			trinketed
				and trinketed.item.uuid == weapon_id
				and trinket_of(trinketed.item, grip_slot) == trinkets.held
				and trinket_of(served_gear(weapon_id), grip_slot) == trinkets.held,
			"weapon trinket not applied"
		)
		assert.is_true(
			not put_trinket(weapon_id, hook_slot, held_trinket_gear) and denied_with("not the trinket slot"),
			"trinket applied at a slot the weapon does not use"
		)
		assert.is_true(
			not put_trinket(weapon_id, grip_slot, shivs_skin_gear) and denied_with("unowned cosmetic"),
			"skin applied as a trinket"
		)
		assert.is_true(
			not put_trinket(weapon_id, grip_slot, "00000000-0000-4000-8000-0000000000a9")
				and denied_with("unowned cosmetic"),
			"unheld trinket applied"
		)
		assert.is_true(
			not put_trinket("00000000-0000-4000-8000-0000000000a8", grip_slot, held_trinket_gear)
				and denied_with("not a weapon"),
			"trinket applied to unknown gear"
		)
	end)

	-- With the skin on, the client attaches at the skin's live slot.
	it("moves the trinket slot with the skin and keeps trinkets after a restart", function()
		put_skin(weapon_id, shivs_skin_gear)
		assert.is_true(
			put_trinket(weapon_id, hook_slot, held_trinket_gear)
				and not put_trinket(weapon_id, grip_slot, held_trinket_gear)
				and trinket_of(served_gear(weapon_id), hook_slot) == trinkets.held,
			"trinket slot ignores the skin"
		)
		local trinket_restart = assert(
			Router.new(
				data,
				manifest,
				Promise,
				log,
				caller_state,
				mock_store(Router.copy(store.state)),
				creation,
				stores
			)
		)
		local restarted_trinkets
		for _, item in ipairs(trinket_restart:title_request(page).value.body._embedded.items) do
			if item.uuid == weapon_id then
				restarted_trinkets = item
			end
		end
		assert.is_true(
			trinket_of(restarted_trinkets, grip_slot) == trinkets.held
				and trinket_of(restarted_trinkets, hook_slot) == trinkets.held,
			"weapon trinket lost on restart"
		)
		local untrinketed = put_trinket(weapon_id, hook_slot, nil)
		assert.is_true(
			untrinketed
				and trinket_of(untrinketed.item, hook_slot) == nil
				and trinket_of(served_gear(weapon_id), hook_slot) == nil
				and store.state.weapon_trinkets[weapon_id][hook_slot] == "",
			"weapon trinket not removed"
		)
	end)

	-- The save names only held trinkets at the weapon's trinket slots.
	it("refuses saves naming trinkets outside the weapon's trinket slots", function()
		local function trinket_state(weapon, slot, trinket)
			local state = Router.copy(store.state)
			state.weapon_trinkets[weapon] = state.weapon_trinkets[weapon] or {}
			state.weapon_trinkets[weapon][slot] = trinket
			return state
		end
		assert.is_true(
			Router.validate_state(data, trinket_state(weapon_id, grip_slot, trinkets.held), creation)
				and not Router.validate_state(data, trinket_state(weapon_id, grip_slot, trinkets.unheld), creation)
				and not Router.validate_state(
					data,
					trinket_state(weapon_id, "grip.slot_trinket_1", trinkets.held),
					creation
				)
				and not Router.validate_state(
					data,
					trinket_state(weapon_id, "grip.children.slot_primary", trinkets.held),
					creation
				)
				and not Router.validate_state(
					data,
					trinket_state("00000000-0000-4000-8000-0000000000a8", grip_slot, trinkets.held),
					creation
				),
			"weapon trinket validation wrong"
		)
	end)

	it("leaks no identity into the log", function()
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true) and not line:find(created_id, 1, true),
				"identity leaked into log"
			)
		end
	end)
end)

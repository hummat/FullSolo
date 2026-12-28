-- Run from the repository root with busted on LuaJIT: busted tests/offline_rewards_spec.lua.
-- Issues #7 and #9: mission item rewards, Melk's contracts and the marks store of an operative created
-- offline, through the router and the local save. Only synthetic data; no account exports or original
-- transport are opened.
dofile("tests/dml.lua")
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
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
local function id(n)
	return string.format("00000000-0000-0000-0000-%012x", n)
end
local account_id, veteran_id, template_id, stranger_id = id(1), id(2), id(3), id(4)
local character_path = "/data/" .. account_id .. "/characters/"
local wallets_path = "/data/" .. account_id .. "/account/wallets"
local page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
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
-- Account wallets as wallet.lua:14-27 serves them; credits low enough to refuse a third reroll.
entry("account_wallets", wallets_path, {
	wallets = {
		{ balance = { type = "credits", amount = 600 }, lastTransactionId = 1 },
		{ balance = { type = "marks", amount = 1000 }, lastTransactionId = 1 },
		{ balance = { type = "plasteel", amount = 0 }, lastTransactionId = 1 },
		{ balance = { type = "diamantine", amount = 0 }, lastTransactionId = 1 },
	},
})
entry("gear_page_a", page, {
	_embedded = {
		items = {
			{
				uuid = "gear-1",
				slots = { "slot_primary" },
				masterDataInstance = { id = "content/items/weapons/player/melee/dual_shivs_p1_m1" },
			},
			{ uuid = "gear-2", slots = { "slot_insignia" }, masterDataInstance = { id = "insignia" } },
		},
	},
	_links = {},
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
local catalogue =
	{ insignia = { slots = { "slot_insignia" } }, face = { slots = { "slot_body_face" }, always_owned = true } }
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
for index = 1, 3 do
	catalogue["content/items/perks/melee_common/perk_" .. index] =
		{ item_type = "PERK", weapon_type_restriction = { "melee_common" } }
	catalogue["content/items/perks/ranged_common/perk_" .. index] =
		{ item_type = "PERK", weapon_type_restriction = { "ranged_common" } }
	catalogue["content/items/perks/gadget_common/perk_" .. index] =
		{ item_type = "PERK", weapon_type_restriction = { "gadget_defensive" } }
end
local gadget = "content/items/gadgets/defensive_gadget_1"
catalogue[gadget] =
	{ item_type = "GADGET", slots = { "slot_attachment_1" }, trait_restrictions = { "gadget_defensive" } }
catalogue["content/items/traits/gadget_inate_trait/trait_inate_gadget_toughness"] =
	{ item_type = "PERK", weapon_type_restriction = { "gadget_defensive" } }
data.master_items_download = catalogue

-- Game tables read through require, as verified at e46b8926c: archetypes.lua (breed; name_limits at 53cc427f),
-- weapon_unlock_settings.lua:14-25, weapon template base_stats, rank_settings.lua:17-68,
-- player_progression_unlocks.lua:10 and rarity_settings.lua (perk and trait counts, indices 0-6).
local unlocks = { veteran = {} }
for short, level in pairs(unlock_level) do
	unlocks.veteran[level] = unlocks.veteran[level] or {}
	table.insert(unlocks.veteran[level], weapons[short])
end
table.sort(unlocks.veteran[1])
local ranks = {}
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
	["scripts/settings/archetype/archetypes"] = { veteran = { breed = "human", name_limits = { max_length = 8 } } },
	["scripts/settings/weapon_unlock/weapon_unlock_settings"] = unlocks,
	["scripts/settings/equipment/weapon_templates/weapon_templates"] = templates,
	["scripts/settings/item/rank_settings"] = ranks,
	["scripts/settings/item/rarity_settings"] = rarities,
	["scripts/settings/player/player_progression_unlocks"] = { gadget_slot_1 = 8 },
}
local function game_require(path)
	return assert(game_tables[path], path)
end
-- Version 4 UUIDs, as Application.guid gives the adapter in the game.
local issued = 0
local function new_id()
	issued = issued + 1
	return string.format("00000000-0000-4000-8000-%012x", 0x1000 + issued)
end
local now = 1800000000000 + 1234 -- a Friday, 08:00 UTC
local week_end = 1800230400000 - 1 -- the last ms before the following Monday 00:00 UTC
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
local codec = { encode = encode, decode = decode }
local logs = {}
local function log(message)
	logs[#logs + 1] = message
end
local function caller_state()
	return "StateMainMenu", "synthetic.lua:1"
end
-- Save.open as early.lua calls it.
local function validate(state)
	return Router.validate_state(data, state, creation)
end
local function migrate(state)
	return Router.migrate_gear_ids(data, state, Stores.gear_id)
end
local store, router
local function open()
	store = assert(Save.open(mock_io, codec, dir, binding, validate, log, migrate))
	assert.is_true(store.enabled, "save enabled")
	router = assert(Router.new(data, manifest, Promise, log, caller_state, store, creation, stores))
end
local function request(path, options)
	local result = router:title_request(path, options)
	return result.state == "fulfilled" and result.value.body or nil, result
end
local function logged(text)
	for _, line in ipairs(logs) do
		if line:find(text, 1, true) then
			return true
		end
	end
	return false
end
-- The latest REQUEST line (a first denial adds a FIRST line after it).
local function denied_with(reason)
	for index = #logs, 1, -1 do
		if logs[index]:find("REQUEST ", 1, true) then
			return logs[index]:find("denied (" .. reason .. ")", 1, true) ~= nil
		end
	end
	return false
end
local function wallet(currency)
	for _, held in ipairs(request(wallets_path).wallets) do
		if held.balance.type == currency then
			return held.balance.amount, held.lastTransactionId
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
local function won()
	return router.mission_complete({}, "won", 5, { plasteel = 1000, diamantine = 500 })
end
local contract_path = character_path .. veteran_id .. "/contracts/current"
local complete_path = contract_path .. "/complete"

describe("offline rewards", function()
	-- Shared across the sections below, which run in file order over one save.
	local contract, completed, drop, created_id, marks_path, marks_store, bought, top, contract_id

	it("creates a week's contract of five observable tasks", function()
		open()
		-- Contracts (contracts.lua:6-34). Without one, createIfMissing=false is the 404 contracts_service.lua:34-44
		-- reads as "none"; createIfMissing=true creates and saves five observable tasks for the week.
		local _, missing = request(contract_path .. "?createIfMissing=false")
		assert.is_true(missing.state == "rejected" and missing.value.code == 404, "missing contract not a 404")
		contract = request(contract_path .. "?createIfMissing=true")
		assert.is_true(
			contract
				and contract.contract
				and #contract.contract.tasks == 5
				and contract.contract.refreshTime == string.format("%d", week_end)
				and contract.contract.rerollCost.type == "credits"
				and contract.contract.rerollCost.amount == 0
				and contract.contract.reward.type == "marks"
				and contract.contract.reward.amount == 1000
				and not contract.contract.fulfilled,
			"contract not created"
		)
		contract = contract and contract.contract or { tasks = {} }
		local kinds = {}
		for _, task in ipairs(contract.tasks) do
			local criteria = task.criteria
			local kind = criteria.taskType .. tostring(criteria.resourceTypes and criteria.resourceTypes[1])
			assert.is_true(
				criteria.value == 0 and not task.fulfilled and not kinds[kind],
				"progressed or repeated task created"
			)
			kinds[kind] = true
		end
		assert.is_true(
			(request(contract_path .. "?createIfMissing=false") or {}).contract.id == contract.id,
			"created contract not served again"
		)
	end)

	it("rerolls tasks against the wallet's transaction id and balance", function()
		-- Reroll (contracts_view.lua:133-160): the first is free, the next costs more, the wallet's
		-- lastTransactionId must match and moves on, a fulfilled task cannot be rerolled, and an unaffordable
		-- reroll is refused without a change.
		local function reroll(task_id, transaction)
			return request(
				contract_path .. "/tasks/" .. task_id .. "?lastTransactionId=" .. transaction,
				{ method = "DELETE" }
			)
		end
		local credits, transaction = wallet("credits")
		local first = reroll(contract.tasks[1].id, transaction)
		local refreshed = first and first.refreshedContract
		assert.is_true(
			refreshed
				and refreshed.tasks[1].id ~= contract.tasks[1].id
				and refreshed.tasks[1].criteria.complexity == contract.tasks[1].criteria.complexity
				and (refreshed.tasks[1].criteria.taskType .. tostring(
					refreshed.tasks[1].criteria.resourceTypes and refreshed.tasks[1].criteria.resourceTypes[1]
				)) ~= (contract.tasks[1].criteria.taskType .. tostring(
					contract.tasks[1].criteria.resourceTypes and contract.tasks[1].criteria.resourceTypes[1]
				))
				and refreshed.rerollCost.amount > 0,
			"free reroll not applied"
		)
		local after, moved = wallet("credits")
		assert.is_true(
			after == credits and moved == transaction + 1,
			"free reroll changed credits or kept the transaction id"
		)
		assert.is_true(
			not reroll(contract.tasks[2].id, transaction) and denied_with("stale transaction"),
			"stale reroll accepted"
		)
		local cost = refreshed and refreshed.rerollCost.amount or 0
		local second = reroll(contract.tasks[2].id, moved)
		assert.is_true(
			second and second.refreshedContract.tasks[2].id ~= contract.tasks[2].id,
			"paid reroll not applied"
		)
		local left, last = wallet("credits")
		assert.is_true(left == credits - cost and last == moved + 1, "reroll not debited")
		contract = (request(contract_path .. "?createIfMissing=false") or {}).contract or contract
		assert.is_true(
			left < contract.rerollCost.amount
				and not reroll(contract.tasks[3].id, last)
				and denied_with("insufficient balance")
				and wallet("credits") == left,
			"unaffordable reroll accepted"
		)
	end)

	it("counts task progress by type and pays the fulfilled contract once", function()
		-- Task progress (issue #30) on a contract holding each task type: CompleteMissions counts a won mission,
		-- CollectResource the counted materials and the rest the mission's stats; a fulfilled task pays its marks
		-- at once. Completing before every task is fulfilled is refused.
		local function task(n, kind, count, fields)
			local criteria = { taskType = kind, count = count, value = 0, complexity = "medium" }
			for key, value in pairs(fields or {}) do
				criteria[key] = value
			end
			return {
				id = id(0x100 + n),
				fulfilled = false,
				rewarded = false,
				reward = { type = "marks", amount = 10 * n },
				criteria = criteria,
			}
		end
		assert.is_true(
			store:commit(function(draft)
				draft.contracts[veteran_id] = {
					id = id(0x200),
					rotation = "week",
					creationTime = string.format("%d", now),
					refreshTime = string.format("%d", week_end),
					reward = { type = "marks", amount = 1000 },
					rerollCost = { type = "credits", amount = 0 },
					fulfilled = false,
					rewarded = false,
					tasks = {
						task(1, "CompleteMissions", 2),
						task(2, "CompleteMissionsNoDeath", 1),
						task(3, "KillBosses", 2),
						task(4, "KillMinions", 10, { enemyType = "cultist", weaponType = "melee" }),
						task(5, "KillMinions", 5, { enemyType = "renegade", weaponType = "ranged" }),
						task(6, "CollectPickup", 3, { pickupType = "grimoire", pickupTypes = { "grimoire", "tome" } }),
						task(7, "CollectResource", 1000, { resourceTypes = { "plasteel" } }),
					},
				}
			end),
			"contract with every task type refused"
		)
		local function play(outcome, stats)
			return router.mission_complete(
				{},
				outcome,
				5,
				{ plasteel = 1000, diamantine = 500 },
				nil,
				{ stats = stats }
			)
		end
		local function values()
			local served = (request(contract_path .. "?createIfMissing=false") or {}).contract or { tasks = {} }
			local list = {}
			for index, held in ipairs(served.tasks) do
				list[index] = held.criteria.value
			end
			return table.concat(list, " "), served
		end
		local marks = wallet("marks")
		logs = {}
		play("won", {
			team_cultist_killed_with_melee = 4,
			team_renegade_killed_with_melee = 50,
			session_boss_kills = 1,
			session_deaths = 1,
			grimoire_carried = 1,
			scriptures_carried = 1,
		})
		assert.is_true(
			values() == "1 0 1 4 0 2 1000"
				and wallet("marks") == marks + 70
				and logged("CONTRACT progress tasks=5 fulfilled=1/7 marks=+70"),
			"won mission's tasks not counted by their stats"
		)
		assert.is_true(
			not request(complete_path, { method = "POST" }) and denied_with("contract unfulfilled"),
			"unfulfilled contract completed"
		)
		router.mission_complete(
			{},
			"lost",
			5,
			{ plasteel = 100, diamantine = 0 },
			nil,
			{ stats = { session_boss_kills = 5, session_deaths = 0 }, completion = 0.5 }
		)
		play("won", nil)
		assert.is_true(values() == "2 0 1 4 0 2 1000", "lost mission counted, or stat tasks counted without stats")
		play("won", {
			team_cultist_killed_with_melee = 20,
			team_renegade_killed_with_ranged = 5,
			session_boss_kills = 3,
			session_deaths = 0,
			grimoire_carried = 2,
			scriptures_carried = 0,
		})
		local final, progressed = values()
		assert.is_true(
			final == "2 1 2 10 5 3 1000"
				and progressed.fulfilled
				and not progressed.rewarded
				and wallet("marks") == marks + 280,
			"contract not fulfilled by its tasks"
		)
		marks = wallet("marks")
		completed = request(complete_path, { method = "POST" })
		assert.is_true(
			completed and completed.contract.rewarded and wallet("marks") == marks + 1000,
			"contract reward not paid exactly"
		)
		assert.is_true(
			not request(complete_path, { method = "POST" }) and denied_with("already rewarded"),
			"contract completed twice"
		)
	end)

	it("saves and serves a won mission's weapon as the operative's gear", function()
		-- Every won mission drops one weapon (stores.mission_drop), as every recorded online win did.
		local result = won()
		drop = result and result.drop
		assert.is_true(drop and logged("REWARD drop rarity="), "a won mission dropped no weapon")
		-- The drop: saved as gear of the operative, served on the gear page with the reported overrides.
		drop = drop or {}
		local item = drop.gear_id and served_gear(drop.gear_id)
		assert.is_true(
			item
				and item.characterId == veteran_id
				and item.masterDataInstance.id == drop.master_id
				and item.masterDataInstance.overrides.rarity == drop.overrides.rarity
				and catalogue[drop.master_id]
				and item.slots[1] == catalogue[drop.master_id].slots[1],
			"drop not served as the operative's gear"
		)
	end)

	it("rolls a won mission's weapon like the recorded online ones", function()
		-- 25 online drops (stores.lua DROP_RARITY): rarity by challenge, baseItemLevel 0.87-0.96 of the level's
		-- budget and rank 1 perks and blessings up to operative level 15.
		local allowed = { { 1, 2, 3 }, { 1, 2, 3 }, { 3, 4 }, { 4 }, { 4 } }
		for challenge, rarities_allowed in ipairs(allowed) do
			for _, level in ipairs({ 1, 15, 30 }) do
				local seen = {}
				for roll = 1, 60 do
					local master_id, overrides =
						stores.mission_drop(catalogue, data.characters.characters[1], level, challenge, "roll" .. roll)
					assert(master_id, "no weapon")
					local perks, traits = overrides.perks, overrides.traits
					seen[overrides.rarity] = true
					assert.are.equal(rarities[overrides.rarity].weapon.num_perks, #perks, "perks off the rarity")
					assert.are.equal(rarities[overrides.rarity].weapon.num_traits, #traits, "blessings off the rarity")
					assert.is_true(#perks < 2 or perks[1].id ~= perks[2].id, "one perk twice")
					local budget = 115 + 265 * (overrides.characterLevel - 1) / 29
					local base, rating = overrides.baseItemLevel, 0
					assert.is_true(base >= 0.87 * budget - 1 and base <= 0.96 * budget + 1, "base level off budget")
					for _, perk in ipairs(perks) do
						assert.is_true(level > 15 or perk.rarity == 1, "perk rank above the recorded one")
						rating = rating + ranks[perk.rarity].perk_rating.weapon
					end
					for _, trait in ipairs(traits) do
						assert.is_true(level > 15 or trait.rarity == 1, "blessing rank above the recorded one")
						rating = rating + ranks[trait.rarity].trait_rating.weapon
					end
					assert.are.equal(base + rating, overrides.itemLevel, "itemLevel without the perk ratings")
				end
				local expected = {}
				for _, rarity in ipairs(rarities_allowed) do
					expected[rarity] = true
				end
				assert.are.same(expected, seen)
			end
		end
	end)

	it("generates and sells the marks store of an operative created offline", function()
		-- Marks store of an operative created offline (store.lua:120-146), generated and sold like the credits store.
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
		created_id = made.characterId
		marks_path = "/store/storefront/marks_store_veteran?accountId="
			.. account_id
			.. "&characterId="
			.. created_id
			.. "&personal=true"
		marks_store = request(marks_path)
		local gadgets = 0
		assert.is_true(
			marks_store
				and marks_store.name == "marks_store_veteran"
				and #marks_store.personal == 10
				and marks_store.currentRotationEnd
					== string.format("%d", (math.floor(now / 86400000) + 1) * 86400000 - 1),
			"created operative's marks store not served"
		)
		for _, offer in ipairs(marks_store and marks_store.personal or {}) do
			local overrides = offer.description.overrides
			if offer.description.type == "gadget" then
				gadgets = gadgets + 1
				assert.is_true(overrides.rarity == 2 and #overrides.traits == 1, "level-1 marks gadget not rarity 2")
			else
				assert.is_true(
					overrides.rarity == 1 and (overrides.characterLevel > 1 or overrides.baseItemLevel == 115),
					"level-1 marks weapon off budget"
				)
			end
			assert.is_true(
				offer.price.amount.type == "marks"
					and offer.price.amount.amount > 0
					and offer.price.amount.amount % 5 == 0,
				"marks offer not priced in marks"
			)
		end
		assert.is_true(gadgets == 1, "marks store without one gadget")
		bought = marks_store and marks_store.personal[1]
		local marks, transaction = wallet("marks")
		local purchase = bought
			and request("/store/" .. account_id .. "/wallets/" .. account_id .. "/purchases", {
				method = "POST",
				body = {
					storeName = "marks_store_veteran",
					characterId = created_id,
					offerId = bought.offerId,
					catalogId = marks_store.catalog.id,
					latestTransactionId = transaction,
					ownedSkus = {},
				},
			})
		local spent, after_purchase = wallet("marks")
		assert.is_true(
			purchase
				and purchase.offer.state == "owned"
				and spent == marks - bought.price.amount.amount
				and after_purchase == transaction + 1,
			"marks offer not debited"
		)
		assert.is_true(
			bought
				and served_gear(bought.description.gearId)
				and served_gear(bought.description.gearId).characterId == created_id
				and request(marks_path).personal[1].state == "owned",
			"marks purchase not served"
		)
		-- At level 30 every offer is rarity 5: weapons at the full budget, the gadget with three perks.
		top = stores.marks_store(catalogue, { id = veteran_id, archetype = "veteran" }, 30)
		for _, offer in ipairs(top and top.personal or {}) do
			local overrides = offer.description.overrides
			assert.is_true(
				overrides.rarity == 5
					and (
						offer.description.type == "gadget" and #overrides.perks == 3
						or overrides.baseItemLevel == 380 and #overrides.perks == 2 and #overrides.traits == 2
					),
				"level-30 marks offer not rarity 5"
			)
		end
		assert.is_true(top and #top.personal == 10, "level-30 marks store not generated")
	end)

	it("reloads the drop, the completed contract and the marks purchase from the save", function()
		-- Reload: the drop, the completed contract and the marks purchase come back from the save.
		contract_id = completed and completed.contract.id
		open()
		assert.is_true(logged("SAVE loaded generation="), "save not reloaded")
		assert.is_true(
			drop.gear_id
				and served_gear(drop.gear_id)
				and served_gear(drop.gear_id).masterDataInstance.id == drop.master_id,
			"drop lost on reload"
		)
		local reloaded = (request(contract_path .. "?createIfMissing=false") or {}).contract
		assert.is_true(reloaded and reloaded.id == contract_id and reloaded.rewarded, "contract lost on reload")
		assert.is_true(bought and served_gear(bought.description.gearId) ~= nil, "marks purchase lost on reload")
	end)

	it("mints version 4 gear ids and migrates ids minted before", function()
		-- Issue #21: generated stores mint gear ids in version 4 form, the only form math.is_uuid
		-- (math.lua:723-731) and so the client's inventory take.
		local V4 = "^"
			.. string.rep("%x", 8)
			.. "%-"
			.. string.rep("%x", 4)
			.. "%-4"
			.. string.rep("%x", 3)
			.. "%-[89ab]"
			.. string.rep("%x", 3)
			.. "%-"
			.. string.rep("%x", 12)
			.. "$"
		local credits_store = request(
			"/store/storefront/credits_store_veteran?accountId="
				.. account_id
				.. "&characterId="
				.. created_id
				.. "&personal=true"
		)
		for _, storefront in ipairs({ marks_store or false, top or false, credits_store or false }) do
			assert.is_true(storefront and #storefront.personal > 0, "generated store not served")
			for _, offer in ipairs(storefront and storefront.personal or {}) do
				assert.is_true(offer.description.gearId:match(V4) ~= nil, "generated gear id not version 4")
			end
		end
		-- A save from before the fix holds the bought item, equipped and crafted, under the id the stores
		-- minted then: the served id with version and variant digits outside version 4 form.
		local gear_id = bought and bought.description.gearId or new_id()
		local old_id = gear_id:sub(1, 14)
			.. "2"
			.. gear_id:sub(16, 19)
			.. string.format("%x", tonumber(gear_id:sub(20, 20), 16) - 8)
			.. gear_id:sub(21)
		local slot = bought and catalogue[bought.description.id].slots[1] or "slot_secondary"
		local kept = files[dir .. "slot-a.json"]
		local function old_save(also_new)
			local state = Router.copy(store.state)
			state.gear_added[old_id], state.gear_added[gear_id] =
				state.gear_added[gear_id], also_new and state.gear_added[gear_id] or nil
			state.gear_crafted = { [old_id] = { rarity = 2 } }
			state.characters = state.characters or {}
			state.characters[created_id] = state.characters[created_id] or {}
			state.characters[created_id].inventory = { [slot] = old_id }
			files[dir .. "slot-a.json"] = encode({
				version = 1,
				generation = store.generation + 1,
				capture_sha256 = binding.capture_sha256,
				account_sub = account_id,
				state = state,
			})
		end
		-- A rewritten id that names gear the save already holds refuses the save.
		logs = {}
		old_save(true)
		assert.is_true(
			not Save.open(mock_io, codec, dir, binding, validate, log, migrate)
				and logged("SAVE refused gear id migration collision in slot a"),
			"colliding gear id migration not refused"
		)
		files[dir .. "slot-a.json"] = kept
		-- Otherwise loading rewrites the id everywhere; the offer stays owned and its other values unchanged.
		old_save(false)
		open()
		assert.is_true(logged("SAVE migrated gear ids n=1"), "old gear id not migrated")
		local migrated = served_gear(gear_id)
		assert.is_true(
			migrated
				and not served_gear(old_id)
				and migrated.characterId == created_id
				and migrated.masterDataInstance.overrides.rarity == 2,
			"migrated gear not served"
		)
		local listed
		for _, character in ipairs(request("/fixture/characters").characters) do
			if character.id == created_id then
				listed = character
			end
		end
		assert.is_true(listed and listed.inventory[slot] == gear_id, "migrated gear not equipped")
		local offer = request(marks_path).personal[1]
		assert.is_true(
			bought
				and offer.state == "owned"
				and offer.offerId == bought.offerId
				and offer.sku.id == bought.sku.id
				and offer.price.id == bought.price.id
				and offer.price.amount.amount == bought.price.amount.amount
				and offer.description.gearId == gear_id
				and offer.description.overrides.baseItemLevel == bought.description.overrides.baseItemLevel,
			"migrated purchase not owned"
		)
	end)

	it("rotates a paid contract out past its refresh time", function()
		-- Rotation: past refreshTime a paid contract is gone and the next one runs to the following week.
		now = week_end + 1
		local _, expired = request(contract_path .. "?createIfMissing=false")
		assert.is_true(expired.state == "rejected" and expired.value.code == 404, "expired contract served")
		local renewed = request(contract_path .. "?createIfMissing=true")
		assert.is_true(
			renewed
				and renewed.contract.id ~= contract_id
				and renewed.contract.refreshTime == string.format("%d", week_end + 7 * 86400000),
			"next week's contract not created"
		)
	end)

	it("refuses tampered saves and passes the saved state", function()
		-- Tampered saves are refused; the saved state passes.
		assert.is_true(Router.validate_state(data, store.state, creation), "saved state refused")
		local function tampered(change, message)
			local state = Router.copy(store.state)
			change(state, state.contracts[veteran_id])
			assert.is_true(not Router.validate_state(data, state, creation), message)
		end
		tampered(function(_, saved)
			saved.tasks[1].criteria.value = saved.tasks[1].criteria.count + 1
		end, "progress over count accepted")
		tampered(function(_, saved)
			-- A type FullSolo never generates, whatever the drawn contract's first task is.
			saved.tasks[1].criteria.taskType = "CompleteHavoc"
		end, "unobserved task type accepted")
		tampered(function(_, saved)
			saved.tasks[1].fulfilled = true
		end, "fulfilled task below its count accepted")
		tampered(function(_, saved)
			saved.rewarded = true
		end, "unfulfilled contract marked rewarded")
		tampered(function(_, saved)
			saved.reward.type = "credits"
		end, "contract reward in credits accepted")
		tampered(function(_, saved)
			saved.tasks[2].id = saved.tasks[1].id
		end, "duplicate task id accepted")
		tampered(function(state, saved)
			state.contracts[stranger_id] = saved
		end, "contract of an unknown operative accepted")
	end)

	it("logs no identities", function()
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true)
					and not line:find(veteran_id, 1, true)
					and not line:find(created_id, 1, true),
				"identity leaked into log"
			)
		end
	end)
end)

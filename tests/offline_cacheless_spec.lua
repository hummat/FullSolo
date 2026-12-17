-- Run from the repository root with busted on LuaJIT: busted tests/offline_cacheless_spec.lua.
-- Issue #27: data without a capture, as tools/cache_data.py builds it from the game's HTTP cache. A new
-- account without operatives starts to the creator, creates one, saves the account-core flags the client
-- writes and plays its first mission. Only synthetic data; no account exports or original transport.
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
local account_id = "00000000-0000-4000-8000-000000000001"
local account_path = "/data/" .. account_id
local characters_path = account_path .. "/characters"
local core_path = account_path .. "/account/data/core"
local wallets_path = account_path .. "/account/wallets"
local catalogue_url = "https://catalogue.example/items/versions/7/c.json"
local data, manifest = {}, { capture_sha256 = string.rep("c", 64), manifest_sha256 = string.rep("d", 64), files = {} }
local function entry(name, path, body)
	data[name] = body
	manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
end
-- The entries cache_data.py writes, in its shapes and request paths.
data.authentication = { sub = account_id, account_name = "FullSolo" }
manifest.files["authentication.json"] = { kind = "promise" }
data.selected_character = ""
manifest.files["selected_character.json"] = { kind = "promise" }
entry("account", account_path .. "/account", { sub = account_id, characterSlots = 5, rename = {} })
entry("account_core", core_path, {
	data = {
		{ typePath = { "core" }, value = { has_created_first_character = false, has_completed_onboarding = false } },
	},
})
entry("account_legal", account_path .. "/account/data/legal", {
	data = { { typePath = { "legal" }, value = { privacy_policy = 1, cross_play_support = 1 } } },
})
entry("account_migrations", account_path .. "/account/migrations/status", { status = { hasPending = false } })
entry("account_traits", account_path .. "/account/traits/", {})
entry("characters", characters_path, { characters = {} })
entry("progression", account_path .. "/progression", {
	progressionInfo = { { id = account_id, type = "account", currentLevel = 1, currentXp = 0 } },
})
entry("account_wallets", wallets_path, {
	wallets = {
		{ balance = { type = "credits", amount = 0 }, lastTransactionId = 0, owner = account_id },
		{ balance = { type = "marks", amount = 0 }, lastTransactionId = 0, owner = account_id },
		{ balance = { type = "plasteel", amount = 0 }, lastTransactionId = 0, owner = account_id },
		{ balance = { type = "diamantine", amount = 0 }, lastTransactionId = 0, owner = account_id },
	},
})
entry(
	"stats",
	account_path .. "/account/commendations?includeStats=true&includeAll=false",
	{ stats = {}, commendations = {} }
)
entry(
	"commendations",
	account_path .. "/account/commendations?includeStats=false&includeAll=true",
	{ stats = {}, commendations = {} }
)
entry("gear_page_0123456789ab", "/v2" .. account_path .. "/account/gear?limit=500", {
	_embedded = { items = {} },
	_links = {},
})
entry("master_items_metadata", "/master-data/meta/items", { playerItems = { version = "7", href = catalogue_url } })
entry("game_settings", "/game-settings", { properties = {} })
entry("session_settings", "/gameplay/config/sessions", {})
entry("version_status", "/game-version/status", { allowed = true })
entry("crafting_costs", "/data/account/crafting/costs", { costs = { weapon = {}, gadget = {} } })
entry("crafting_trait_costs", "/data/crafting/costs/traits/purchase", {})
entry("crafting_mastery_settings", "/data/crafting/settings/mastery", { extractMastery = {} })
entry("havoc_settings", "/data/havoc/settings", { rankSystem = { charges = 3, startingRank = 1, maxRank = 40 } })
local curve = {}
for level = 1, 30 do
	curve[level] = (level - 1) * 1000
end
entry("experience_table_character", "/data/experience-table/character", { levelCurve = curve })

-- FullSolo's campaigns list in the recorded shape (cache_data.py CAMPAIGNS), cut to a linear journey that holds
-- every player-journey mission the access rule names (router_story.lua ACCESS_CATEGORIES, ACCESS_UNLOCKS).
local journey = { "km_station", "dm_stockpile", "km_enforcer", "cm_habs", "dm_propaganda", "fm_cargo" }
journey[#journey + 1] = "fm_armoury"
journey[#journey + 1] = "km_heresy"
local function reference(index)
	return {
		campaign = "player-journey",
		mission = journey[index],
		category = "story",
		circumstance = { string.format("player_journey_%02d", index) },
		missionGiver = { "sergeant_a" },
		flags = { "noqp_start", "campaign:player-journey" },
	}
end
local missions = {}
for index in ipairs(journey) do
	local mission = reference(index)
	mission.parents = index > 1 and { reference(index - 1) } or nil
	mission.children = journey[index + 1] and { reference(index + 1) } or nil
	missions[index] = mission
end
entry("campaigns", "/data/campaigns", { campaigns = { { id = "player-journey", active = true, missions = missions } } })

-- Catalogue shapes as master_items_download holds them (fact sheet section 3): a level-1 melee and ranged
-- weapon for the creator's starter gear and an always-owned face.
local weapons = {
	shivs = "content/items/weapons/player/melee/dual_shivs_p1_m1",
	autogun = "content/items/weapons/player/ranged/autogun_p1_m1",
}
local catalogue = { face = { slots = { "slot_body_face" }, always_owned = true } }
local templates = {}
for short, master in pairs(weapons) do
	local melee = master:find("/melee/", 1, true) ~= nil
	catalogue[master] = {
		slots = { melee and "slot_primary" or "slot_secondary" },
		weapon_template = short .. "_template",
		trait_category = "bespoke_" .. short,
		item_type = melee and "WEAPON_MELEE" or "WEAPON_RANGED",
	}
	templates[short .. "_template"] = { base_stats = { a = {}, b = {}, c = {}, d = {}, e = {} } }
end
entry("master_items_download", catalogue_url, catalogue)

-- Game tables read through require, as the reward spec verifies them (tests/offline_rewards_spec.lua), and
-- mission_templates.lua: the board's maps (mechanism adventure, coop_complete_objective) and one other.
local level_one = { weapons.autogun, weapons.shivs }
table.sort(level_one)
local ranks = {}
for rank, ratings in ipairs({ { 10, 10, 25 }, { 15, 15, 35 }, { 20, 20, 45 }, { 25, 30, 60 } }) do
	ranks[rank] = {
		perk_rating = { weapon = ratings[1], gadget = ratings[2] },
		trait_rating = { weapon = ratings[3], gadget = ratings[3] },
	}
end
local rarities = {}
for index = 0, 6 do
	rarities[index] = { weapon = { num_perks = 0, num_traits = 0 }, gadget = { num_perks = 0, num_traits = 0 } }
end
local game_tables = {
	["scripts/settings/archetype/archetypes"] = { veteran = { breed = "human", name_limits = { max_length = 8 } } },
	["scripts/settings/weapon_unlock/weapon_unlock_settings"] = { veteran = { [1] = level_one } },
	["scripts/settings/equipment/weapon_templates/weapon_templates"] = templates,
	["scripts/settings/item/rank_settings"] = ranks,
	["scripts/settings/item/rarity_settings"] = rarities,
	["scripts/settings/player/player_progression_unlocks"] = { gadget_slot_1 = 8 },
	["scripts/settings/mission/mission_templates"] = {
		km_station = { mechanism_name = "adventure", game_mode_name = "coop_complete_objective" },
		dm_stockpile = { mechanism_name = "adventure", game_mode_name = "coop_complete_objective" },
		tg_shooting_range = { mechanism_name = "onboarding", game_mode_name = "shooting_range" },
	},
}
local function game_require(path)
	return assert(game_tables[path], path)
end
local issued = 0
local function new_id()
	issued = issued + 1
	return string.format("00000000-0000-4000-8000-%012x", 0x1000 + issued)
end
local creation = Creation.new(game_require, new_id)
local stores = Stores.new(game_require, new_id, function()
	return 1800000000000
end)

-- Lua-literal codec and in-memory io standing in for cjson and the game's io (tests/offline_save_spec.lua).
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
local function validate(state)
	return Router.validate_state(data, state, creation)
end
local function migrate(state)
	return Router.migrate_gear_ids(data, state, Stores.gear_id)
end
local store, router
-- Save.open and Router.new as early.lua calls them, with the game's require.
local function open()
	store = assert(Save.open(mock_io, codec, dir, binding, validate, log, migrate))
	assert.is_true(store.enabled, "save enabled")
	router = assert(
		Router.new(data, manifest, Promise, log, caller_state, store, creation, stores, game_require, function() end),
		"capture-less data refused"
	)
end
local function request(path, options)
	local result = router:title_request(path, options)
	return result.state == "fulfilled" and result.value.body or nil, result
end
local function put_core(values)
	local _, result = request(core_path, { method = "PUT", body = { data = values } })
	return result.state == "fulfilled"
end
local function core()
	return request(core_path).data[1].value
end
local function access(id, key)
	for _, held in ipairs(request(characters_path .. "/" .. id .. "/access").access) do
		if held.key == key and (held.campaign ~= nil or held.type ~= "mission") then
			return held
		end
	end
end
local function credits()
	for _, held in ipairs(request(wallets_path).wallets) do
		if held.balance.type == "credits" then
			return held.balance.amount
		end
	end
end

describe("data without a capture", function()
	local created_id

	it("validates an account without operatives and none selected", function()
		local valid, errors = Router.validate(data, manifest)
		assert.is_true(valid, errors and table.concat(errors, ", "))
		data.characters.characters[1] = {
			id = "00000000-0000-4000-8000-0000000000ff",
			archetype = "veteran",
			inventory = {},
			name = "a",
			gender = "male",
			selected_voice = "v",
			character_height = 1,
			lore = {},
		}
		local refused, problems = Router.validate(data, manifest)
		data.characters.characters[1] = nil
		assert.is_true(
			not refused and table.concat(problems, ", "):find("missing-selection", 1, true) ~= nil,
			"an unselected account with operatives passed"
		)
	end)

	it("serves the main menu a new account", function()
		open()
		assert.is_true(#request(characters_path).characters == 0, "operatives served")
		local value = core()
		assert.is_true(
			value.has_created_first_character == false and value.selected_character == nil,
			"new account core not served"
		)
		assert.is_true(credits() == 0, "wallet not served")
		local status = request("/game-version/status?svnRev=1&gameVersion=1.14.3&platform=win32")
		assert.is_true(status and status.allowed == true, "client version refused")
	end)

	it("creates an operative from FullSolo's access rule", function()
		local made = request(characters_path, {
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
		assert(made, "creation refused: " .. tostring(logs[#logs]))
		created_id = made.characterId
		assert.is_true(#request(characters_path).characters == 1, "created operative not listed")
		local first, armoury = access(created_id, "km_station"), access(created_id, "armoury")
		assert.is_true(first.unlocked == true and first.completed ~= true, "first journey mission locked")
		assert.is_true(armoury.unlocked == false, "armoury open before the first mission")
		local board = 0
		for _, held in ipairs(request(characters_path .. "/" .. created_id .. "/access").access) do
			if held.category == "common" then
				board = board + 1
				assert.is_true(held.key ~= "tg_shooting_range", "non-adventure template on the board")
			end
		end
		assert.is_true(board == 2, "board entries not one per adventure map")
	end)

	it("saves the account-core flags the client writes", function()
		-- state_main_menu.lua:359-361 and narrative_stories.lua:161-165 send "true" (account.lua:18-32).
		assert.is_true(put_core({ has_created_first_character = "true" }), "first-operative flag refused")
		assert.is_true(put_core({ has_completed_onboarding = "true" }), "onboarding flag refused")
		assert.is_true(put_core({ selected_character = created_id }), "selection refused")
		local generation = store.generation
		for _, values in ipairs({
			{ has_created_first_character = "false" },
			{ has_created_first_character = 1 },
			{ havoc_unlock_status = "true" },
			{ selected_character = "00000000-0000-4000-8000-0000000000ff" },
			{},
		}) do
			assert.is_false(put_core(values), "invalid account-core write accepted")
		end
		assert.is_true(store.generation == generation, "invalid account-core write changed the save")
		assert.is_true(data.account_core.data[1].value.has_completed_onboarding == false, "dataset mutated")
		open()
		local value = core()
		assert.is_true(
			value.has_created_first_character == true
				and value.has_completed_onboarding == true
				and value.selected_character == created_id,
			"account core not served from the save"
		)
		assert.is_true(Router.validate_state(data, { account_core = { has_completed_onboarding = true } }, creation))
		assert.is_false(Router.validate_state(data, { account_core = { has_completed_onboarding = false } }, creation))
		assert.is_false(Router.validate_state(data, { account_core = { other = true } }, creation))
	end)

	it("pays the created operative's first mission and completes its story entry", function()
		local result = router.mission_complete(
			{},
			"won",
			1,
			{ plasteel = 0, diamantine = 0 },
			nil,
			{ mission_name = "km_station", circumstance_name = "player_journey_01", resistance = 1 }
		)
		assert(result, "mission not paid: " .. tostring(logs[#logs]))
		assert.is_true(credits() > 0, "no credits granted")
		assert.is_true(result.experience and result.experience.gained > 0, "no XP granted")
		assert.is_true(access(created_id, "km_station").completed == true, "story entry not completed")
		assert.is_true(access(created_id, "armoury").unlocked == true, "armoury still locked")
		assert.is_true(access(created_id, "dm_stockpile").unlocked == true, "next journey mission locked")
	end)
end)

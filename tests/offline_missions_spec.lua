-- Run from the repository root with busted on LuaJIT: busted tests/offline_missions_spec.lua.
-- Issue #12: the generated mission board and the reward of a mission started from it, through
-- missions.lua, the router and the local save. Only synthetic data; no account exports or original
-- transport are opened.
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local Stores = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua")
local Missions = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/missions.lua")

-- Game settings as the board reads them: mission_templates.lua (mechanism_name, game_mode_name,
-- mission_brief_vo.vo_profile), circumstance_templates.lua and mission_objective_templates.lua
-- (side_mission.objectives, mission_manager.lua:22-23). hunting_grounds_01 is left out of the
-- circumstances, so the board must never offer it.
local templates = {
	op_train = { mechanism_name = "adventure", game_mode_name = "coop_complete_objective" },
	psykhanium = { mechanism_name = "adventure", game_mode_name = "survival" },
	exp_wastes = { mechanism_name = "expedition", game_mode_name = "expedition" },
}
for index = 1, 12 do
	templates[string.format("map_%02d", index)] = {
		mechanism_name = "adventure",
		game_mode_name = "coop_complete_objective",
		mission_brief_vo = index % 2 == 0 and { vo_profile = "pilot_a" } or nil,
	}
end
local circumstances = {}
for _, name in ipairs({
	"default",
	"darkness_01",
	"hunting_grounds_less_resistance_01",
	"more_resistance_01",
	"toxic_gas_01",
	"ventilation_purge_01",
	"ventilation_purge_with_snipers_01",
	"waves_of_specials_01",
	"waves_of_specials_less_resistance_01",
	"waves_of_specials_more_resistance_01",
}) do
	circumstances[name] = {}
end
local game_tables = {
	["scripts/settings/mission/mission_templates"] = templates,
	["scripts/settings/circumstance/circumstance_templates"] = circumstances,
	["scripts/settings/mission_objective/mission_objective_templates"] = {
		side_mission = { objectives = {
			side_mission_tome = {},
			side_mission_grimoire = {},
		} },
	},
}
local function game_require(path)
	return assert(game_tables[path], path)
end
local rotation = Missions.ROTATION_MS
local now = 1250000 * rotation + 1234
local missions = Missions.new(game_require, Stores.generator, function()
	return now
end)

-- Lua-literal encoding that compares boards by value.
local function encode(value)
	local kind = type(value)
	if kind == "string" then
		return string.format("%q", value)
	end
	if kind == "number" then
		return string.format("%.17g", value)
	end
	if kind ~= "table" then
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

describe("offline missions", function()
	-- Shared across the sections below, which run in file order.
	local board, index, expires_s

	it("builds one board per rotation", function()
		-- Deterministic within a rotation; the next rotation is another board.
		board, index, expires_s = missions.board()
		assert.is_true(
			board and index == 1250000 and expires_s == math.floor((rotation - 1234) / 1000),
			"board not built"
		)
		local again = Missions.new(game_require, Stores.generator, function()
			return now
		end).board(now + rotation - 1235)
		assert.is_true(encode(again) == encode(board), "board differs within its rotation")
		local next_board = missions.board(now + rotation)
		assert.is_true(
			next_board and next_board.missions[1].id ~= board.missions[1].id,
			"next rotation repeats the board"
		)
		board.missions[1].map = "changed"
		assert.is_true(missions.board().missions[1].map ~= "changed", "served board shares the cache")
		board = missions.board()
	end)

	it("offers only entries the view shows and the game can start", function()
		-- Every entry is one the view shows and the game can start (mission_board_view_logic.lua:14-35,726-763).
		local dangers = { ["2,2"] = 1, ["3,3"] = 2, ["4,4"] = 3, ["5,4"] = 4, ["5,5"] = 5 }
		local ids, maps, pages = {}, {}, {}
		local side_objectives =
			game_tables["scripts/settings/mission_objective/mission_objective_templates"].side_mission.objectives
		assert.is_true(
			board.refreshAt == string.format("%d", (index + 1) * rotation) and #board.missions >= 18,
			"board shape"
		)
		for _, entry in ipairs(board.missions) do
			local template = templates[entry.map]
			local danger = dangers[entry.challenge .. "," .. entry.resistance]
			assert.is_true(
				template and template.game_mode_name == "coop_complete_objective" and entry.map ~= "op_train",
				"invalid map " .. entry.map
			)
			assert.is_true(circumstances[entry.circumstance] ~= nil, "unknown circumstance " .. entry.circumstance)
			assert.is_true(
				entry.sideMission == nil or side_objectives[entry.sideMission] ~= nil,
				"unknown side mission"
			)
			assert.is_true(
				danger ~= nil and entry.category == "common" and entry.missionSize == 1 and entry.requiredLevel == 1,
				"invalid entry"
			)
			assert.is_true(
				tonumber(entry.start) <= now
					and now < tonumber(entry.expiry)
					and tonumber(entry.expiry) < tonumber(board.refreshAt),
				"entry outside its rotation"
			)
			assert.is_true(
				entry.missionGiver == (template and template.mission_brief_vo and "pilot_a" or "sergeant_a"),
				"wrong mission giver"
			)
			assert.is_true(
				(entry.flags.altered ~= nil) == (entry.circumstance ~= "default")
					and (entry.flags.side ~= nil) == (entry.sideMission ~= nil)
					and (entry.extraRewards.sideMission ~= nil) == (entry.sideMission ~= nil),
				"flags disagree with the entry"
			)
			assert.is_true(not ids[entry.id], "duplicate id")
			ids[entry.id] = true
			maps[entry.map] = true
			pages[danger or 0] = true
		end
		local map_count = 0
		for _ in pairs(maps) do
			map_count = map_count + 1
		end
		assert.is_true(
			map_count == 9 and pages[1] and pages[2] and pages[3],
			"board does not spread maps and danger levels"
		)
		assert.is_true(
			missions.entry(board.missions[3].id).id == board.missions[3].id and not missions.entry("unknown"),
			"entry lookup"
		)
		-- An entry stays startable right after its rotation ended (the view may still show it).
		assert.is_true(
			missions.entry(board.missions[3].id, now + rotation) ~= nil
				and not missions.entry(board.missions[3].id, now + 2 * rotation),
			"entry lookup across rotations"
		)
		local context = Missions.context(board.missions[1])
		assert.is_true(
			context.mission_name == board.missions[1].map
				and context.challenge == board.missions[1].challenge
				and context.circumstance_name == board.missions[1].circumstance
				and context.side_mission == (board.missions[1].sideMission or "default"),
			"mission context"
		)
	end)

	it("lists story entries of the campaigns with the recorded amounts", function()
		-- Story entries (issue #28): every mission and known circumstance of the campaigns list at the five danger
		-- levels, with the amounts of the recorded boards. op_train's entries scale by its mission size, and the
		-- twins mission's flag starts it with SoloPlay's pacing control.
		templates.km_enforcer_twins = { mechanism_name = "adventure", game_mode_name = "coop_complete_objective" }
		circumstances.story_spillway_01, circumstances.story_nomansland_01, circumstances.player_journey_010 =
			{}, {}, {}
		local campaigns = {
			campaigns = {
				{
					id = "spillway",
					missions = {
						{
							mission = "map_01",
							circumstance = { "story_spillway_01" },
							missionGiver = { "contract_vendor_a" },
							flags = { "noqp_start", "campaign:spillway" },
						},
					},
				},
				{
					id = "no-mans-land",
					missions = {
						{
							mission = "op_train",
							circumstance = { "story_nomansland_01", "unknown_story" },
							missionGiver = { "sergeant_a" },
							flags = { "noqp_start", "campaign:no-mans-land" },
						},
						{ mission = "unknown_map", circumstance = { "story_nomansland_01" } },
					},
				},
				{
					id = "player-journey",
					missions = {
						{
							mission = "km_enforcer_twins",
							circumstance = { "player_journey_010" },
							missionGiver = { "explicator_a" },
							flags = { "noqp_start", "campaign:player-journey", "activate_twins-100" },
						},
					},
				},
			},
		}
		local story_missions = Missions.new(game_require, Stores.generator, function()
			return now
		end, campaigns)
		local stories, story_count, common_count = {}, 0, 0
		for _, story in ipairs(story_missions.board().missions) do
			if story.category == "story" then
				stories[story.map .. "|" .. story.circumstance .. "|" .. story.challenge .. "," .. story.resistance] =
					story
				story_count = story_count + 1
			else
				common_count = common_count + 1
			end
		end
		local function amounts(key)
			local story = stories[key]
			return story
				and string.format(
					"%d/%d/%d/%d",
					story.credits,
					story.xp,
					story.extraRewards.circumstance.credits,
					story.extraRewards.circumstance.xp
				)
		end
		assert.is_true(
			story_count == 15 and common_count == #board.missions,
			"story entries: one per mission, known circumstance and danger"
		)
		assert.is_true(
			amounts("map_01|story_spillway_01|4,4") == "14820/4250/3705/1245"
				and amounts("op_train|story_nomansland_01|2,2") == "1880/955/0/170"
				and amounts("op_train|story_nomansland_01|5,5") == "11025/2555/0/490"
				and amounts("km_enforcer_twins|player_journey_010|5,4") == "19950/5450/0/4280",
			"story amounts differ from the record"
		)
		local cargo = stories["map_01|story_spillway_01|4,4"] or {}
		assert.is_true(
			cargo.missionGiver == "contract_vendor_a"
				and cargo.flags
				and cargo.flags["campaign:spillway"]
				and cargo.flags.altered
				and cargo.flags.noqp_start
				and cargo.requiredLevel == 1
				and cargo.sideMission == nil
				and cargo.missionSize == 1,
			"story entry shape"
		)
		assert.is_true(cargo.id and story_missions.entry(cargo.id) ~= nil, "story entry not startable")
		local twins = stories["km_enforcer_twins|player_journey_010|5,4"]
		assert.is_true(
			twins
				and Missions.context(twins).pacing_control
				and Missions.context(twins).pacing_control.activate_twins == true
				and cargo.map
				and Missions.context(cargo).pacing_control == nil,
			"twins pacing control"
		)
	end)

	it("offers one Maelstrom pair on its own map", function()
		-- Maelstrom entries (issue #31): one pair of a flash mission the game knows at both dangers, on a map no
		-- common entry uses, with the recorded amounts of flash_mission_07, started as a Maelstrom mission.
		local flash_tables, flash_circumstances =
			{}, { flash_mission_07 = {}, high_flash_mission_07 = {}, flash_mission_02 = {} }
		for name, value in pairs(circumstances) do
			flash_circumstances[name] = value
		end
		for path, value in pairs(game_tables) do
			flash_tables[path] = value
		end
		flash_tables["scripts/settings/circumstance/circumstance_templates"] = flash_circumstances
		local flash_board = Missions.new(
			function(path)
				return assert(flash_tables[path], path)
			end,
			Stores.generator,
			function()
				return now
			end
		).board() or { missions = {} }
		local flashes, common_maps = {}, {}
		for _, item in ipairs(flash_board.missions) do
			if item.category == "maelstrom" then
				flashes[#flashes + 1] = item
			else
				common_maps[item.map] = true
			end
		end
		local low_flash, high_flash =
			flashes[1] or { flags = {}, extraRewards = {} }, flashes[2] or { flags = {}, extraRewards = {} }
		assert.is_true(
			#flashes == 2 and low_flash.map == high_flash.map and not common_maps[low_flash.map],
			"one Maelstrom pair on its own map"
		)
		assert.is_true(
			low_flash.circumstance == "flash_mission_07"
				and low_flash.challenge == 4
				and low_flash.resistance == 4
				and high_flash.circumstance == "high_flash_mission_07"
				and high_flash.challenge == 5
				and high_flash.resistance == 5,
			"Maelstrom circumstances and dangers"
		)
		local function flash_amounts(item)
			local extra = item.extraRewards.circumstance or {}
			return string.format(
				"%s/%s/%s/%s",
				tostring(item.credits),
				tostring(item.xp),
				tostring(extra.credits),
				tostring(extra.xp)
			)
		end
		assert.is_true(
			flash_amounts(low_flash) == "14820/4250/14820/2905" and flash_amounts(high_flash) == "24500/5550/31850/4905",
			"Maelstrom amounts differ from the record"
		)
		assert.is_true(
			low_flash.flags.flash
				and low_flash.flags.altered
				and low_flash.sideMission == nil
				and low_flash.missionSize == 1
				and Missions.context(low_flash).is_flash == true
				and Missions.context(board.missions[1]).is_flash == nil,
			"Maelstrom entry shape and context"
		)
	end)

	-- Router and save as offline_rewards_spec.lua builds them; the save opens in the first section that serves.
	local Promise = {
		resolved = function(value)
			return { state = "fulfilled", value = value }
		end,
		rejected = function(value)
			return { state = "rejected", value = value }
		end,
	}
	local account_id, veteran_id = "00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"
	local wallets_path = "/data/" .. account_id .. "/account/wallets"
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
				inventory = {},
				name = "a",
				gender = "male",
				selected_voice = "v",
				character_height = 1,
				lore = {},
			},
		},
	}
	local curve = {}
	for level = 1, 30 do
		curve[level] = (level - 1) * 10000
	end
	entry("experience_table_character", "/data/experience-table/character", { levelCurve = curve })
	data.progression = {
		progressionInfo = {
			{
				id = veteran_id,
				type = "character",
				currentLevel = 1,
				talentPoints = 0,
				expertisePoints = 0,
				currentXp = 0,
				currentXpInLevel = 0,
				neededXpForNextLevel = 10000,
			},
		},
	}
	data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
	manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
	data.master_items_download = {}
	data.game_settings = { properties = {} }
	data.version_status = { allowed = true }
	data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
	data.crafting_mastery_settings = { extractMastery = {} }
	data.stats = { stats = {}, commendations = {} }
	data.commendations = { commendations = {} }
	entry(
		"account_wallets",
		wallets_path,
		{ wallets = { { balance = { type = "credits", amount = 1000 }, lastTransactionId = 1 } } }
	)
	entry(
		"character_narrative." .. veteran_id,
		"/data/" .. account_id .. "/characters/" .. veteran_id .. "/narrative",
		{ data = {} }
	)
	entry(
		"gear_page_a",
		"/v2/data/" .. account_id .. "/account/gear?limit=500",
		{ _embedded = { items = {} }, _links = {} }
	)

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
	local logs = {}
	local function log(message)
		logs[#logs + 1] = message
	end
	local function caller_state()
		return "StateGameplay", "synthetic.lua:1"
	end
	local store, router
	local function request(path)
		local result = router:title_request(path, { method = "GET" })
		return result.state == "fulfilled" and result.value or nil
	end
	local function credits()
		for _, held in ipairs(request(wallets_path).body.wallets) do
			if held.balance.type == "credits" then
				return held.balance.amount
			end
		end
	end
	local function xp()
		return request("/fixture/progression").body.progressionInfo[1].currentXp
	end
	local materials = { plasteel = 0, diamantine = 0 }

	it("serves the board with its headers and resolves the view's other GETs", function()
		store = assert(
			Save.open(
				mock_io,
				{ encode = encode, decode = decode },
				dir,
				{ capture_sha256 = manifest.capture_sha256, account_sub = account_id },
				function(state)
					return Router.validate_state(data, state, nil)
				end,
				log
			)
		)
		router = assert(Router.new(data, manifest, Promise, log, caller_state, store, nil, nil, nil, nil, missions))
		-- The served board carries the headers mission_board.lua:188-196 reads, and the view's other two GETs resolve.
		local served = request("/mission-board")
		assert.is_true(
			served
				and served.body.refreshAt == board.refreshAt
				and #served.body.missions == #board.missions
				and served.headers["server-time"] == string.format("%d", now)
				and served.headers["cache-control"] == "max-age=" .. expires_s,
			"board not served"
		)
		local bonus = request("/mission-board/rewards")
		assert.is_true(
			bonus and bonus.body.missions.credits == 1 and bonus.body.missions.xp == 1,
			"board rewards not served"
		)
		local event = request("/mission-event")
		assert.is_true(event and event.body.event == nil, "mission event not served")
	end)

	it("pays a board mission its entry and extras, and a lost one nothing", function()
		-- A board mission pays its entry: base plus circumstance extra, plus the side extra only when the side
		-- objective was completed. Find an entry with both extras.
		local chosen
		for _, candidate in ipairs(board.missions) do
			if candidate.extraRewards.circumstance and candidate.extraRewards.sideMission then
				chosen = candidate
				break
			end
		end
		chosen = chosen or board.missions[#board.missions]
		local extra = chosen.extraRewards
		local base_credits = chosen.credits + (extra.circumstance and extra.circumstance.credits or 0)
		local base_xp = chosen.xp + (extra.circumstance and extra.circumstance.xp or 0)
		local before_credits, before_xp = credits(), xp()
		assert.is_true(
			router.mission_complete({}, "won", chosen.challenge, materials, missions.reward(chosen, false)) ~= nil,
			"board reward not saved"
		)
		assert.is_true(
			credits() == before_credits + base_credits and xp() == before_xp + base_xp,
			"board entry reward not credited"
		)
		local board_logged = false
		for _, line in ipairs(logs) do
			if line:find("REWARD won", 1, true) and line:find("board index=" .. chosen.displayIndex, 1, true) then
				board_logged = true
			end
		end
		assert.is_true(board_logged, "board reward not logged")
		if extra.sideMission then
			before_credits, before_xp = credits(), xp()
			local rewarded =
				router.mission_complete({}, "won", chosen.challenge, materials, missions.reward(chosen, true))
			assert.is_true(
				credits() == before_credits + base_credits + extra.sideMission.credits
					and xp() == before_xp + base_xp + extra.sideMission.xp,
				"side mission extra not credited"
			)
			-- The end-of-round experience card shows the extras apart from the base (end_player_view_blueprints.lua:502-509).
			local experience = rewarded and rewarded.experience
			assert.is_true(
				experience
					and experience.from_side_mission == extra.sideMission.xp
					and experience.from_circumstance == (extra.circumstance and extra.circumstance.xp or 0)
					and experience.gained == base_xp + extra.sideMission.xp,
				"board experience extras not reported"
			)
		end
		-- A lost board mission pays nothing.
		before_credits = credits()
		router.mission_complete({}, "lost", chosen.challenge, materials, missions.reward(chosen, true))
		assert.is_true(credits() == before_credits, "lost board mission paid")
	end)

	it("keeps the challenge medians for any other mission", function()
		-- Any other mission keeps the challenge medians (router.lua REWARD_CREDITS/REWARD_XP at challenge 5).
		local before_credits, before_xp = credits(), xp()
		router.mission_complete({}, "won", 5, materials)
		assert.is_true(credits() == before_credits + 19950 and xp() == before_xp + 5450, "median reward changed")
	end)

	it("denies the board without its settings", function()
		-- Without its settings the board is denied, not served empty.
		local bare = Missions.new(
			function(path)
				error(path)
			end,
			Stores.generator,
			function()
				return now
			end
		)
		assert.is_true(bare.board() == nil, "board built without settings")
	end)

	it("logs no identities", function()
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true) and not line:find(veteran_id, 1, true),
				"identity leaked into log"
			)
		end
	end)
end)

-- The hub's mission board offline (issue #12). Darktide 53cc427f: the board view reads GET /mission-board
-- (mission_board.lua:188-196), its bonus multipliers from GET /mission-board/rewards (:217-223) and the
-- current event from GET /mission-event (mission_happenings.lua:16-20), and starts the selected entry
-- through MissionBoardService.start_mission (mission_board_service.lua:71-73; early.lua starts it locally).
-- The server's board generator is unknown. Every rule below is FullSolo's own, fitted to the boards of the
-- online records (tools/records.py): common entries of mission size 1, their credits and xp by danger
-- level, circumstance and side mission, how entries group, the Maelstrom pair and the story entries of the
-- campaigns list.
-- Each rule names its evidence. Pure Lua: game settings are read through the `require` given to
-- Missions.new while a board is built, when the main menu has loaded them.
local Missions = {}

local MISSION_TEMPLATES = "scripts/settings/mission/mission_templates"
local CIRCUMSTANCE_TEMPLATES = "scripts/settings/circumstance/circumstance_templates"
local OBJECTIVE_TEMPLATES = "scripts/settings/mission_objective/mission_objective_templates"

-- One board per fixed window. The recorded entries lasted 1260-1500 s (expiry - start); FullSolo's
-- rotation is 24 minutes, every entry lives the whole window and the board refreshes at its end.
Missions.ROTATION_MS = 1440000
-- Maps per board, each giving a danger 1 group and a danger 2-5 group; the records held 16-18 groups.
local MAPS_PER_BOARD = 9
-- The board's danger levels as the view pages them (danger_settings.lua:3-89; mission_board_view_logic.lua:
-- 726-756 shows a mission only on the page of its exact challenge and resistance).
local DANGERS = { { 2, 2 }, { 3, 3 }, { 4, 4 }, { 5, 4 }, { 5, 5 } }
-- Base credits and xp of a size 1 common entry per danger level; every recorded entry had these.
local BASE = { { 4180, 2000 }, { 7440, 3100 }, { 14820, 4250 }, { 19950, 5450 }, { 24500, 5550 } }
-- Circumstances of the danger 1 group with their recorded weights (17, 4 and 1 of 22 groups) and extra
-- credits and xp (extraRewards.circumstance).
local LOW = {
	{ name = "default", weight = 17 },
	{ name = "waves_of_specials_less_resistance_01", weight = 4, extra = { [1] = { 1880, 570 } } },
	{ name = "hunting_grounds_less_resistance_01", weight = 1, extra = { [1] = { 835, 380 } } },
}
-- Circumstances of the danger 2-5 group, the danger levels the records offered each at, and its extra
-- credits and xp there; each is picked with equal weight.
local DARKNESS = { [2] = { 3720, 1350 }, [3] = { 7410, 1870 }, [4] = { 9975, 2410 }, [5] = { 12250, 2455 } }
local HIGH = {
	{ name = "default", dangers = { 2, 3, 4 } },
	{ name = "darkness_01", dangers = { 2, 3, 4, 5 }, extra = DARKNESS },
	{ name = "hunting_grounds_01", dangers = { 2, 3, 4, 5 }, extra = DARKNESS },
	{
		name = "more_resistance_01",
		dangers = { 2, 3, 4, 5 },
		extra = { [2] = { 5950, 1800 }, [3] = { 11855, 2490 }, [4] = { 15960, 3210 }, [5] = { 19600, 3270 } },
	},
	{
		name = "toxic_gas_01",
		dangers = { 2, 3, 4, 5 },
		extra = { [2] = { 4465, 1650 }, [3] = { 8890, 2285 }, [4] = { 11970, 2945 }, [5] = { 14700, 3000 } },
	},
	{ name = "ventilation_purge_01", dangers = { 2, 3 }, extra = { [2] = { 2605, 750 }, [3] = { 5185, 1040 } } },
	{
		name = "ventilation_purge_with_snipers_01",
		dangers = { 4, 5 },
		extra = { [4] = { 11970, 3210 }, [5] = { 14700, 3270 } },
	},
	{
		name = "waves_of_specials_01",
		dangers = { 2, 3, 4 },
		extra = { [2] = { 4465, 1800 }, [3] = { 8890, 2490 }, [4] = { 11970, 3210 } },
	},
	{ name = "waves_of_specials_more_resistance_01", dangers = { 5 }, extra = { [5] = { 26950, 4360 } } },
}
-- Side missions of a map's groups with their recorded weights (50, 35 and 25 of 110 entries) and extra
-- credits and xp (extraRewards.sideMission) per danger level.
local SIDES = {
	{ weight = 10 },
	{
		name = "side_mission_tome",
		weight = 7,
		extra = { { 835, 760 }, { 1490, 1200 }, { 2965, 1660 }, { 3990, 2140 }, { 4900, 2180 } },
	},
	{
		name = "side_mission_grimoire",
		weight = 5,
		extra = { { 2510, 475 }, { 4465, 750 }, { 8890, 1040 }, { 11970, 1340 }, { 14700, 1365 } },
	},
}
-- Maps left off the common entries. The operations maps (operations_mission_templates.lua) were recorded
-- on common entries only at a reduced mission size whose rewards FullSolo has not fitted; km_enforcer_twins
-- needs SoloPlay's pacing override (SoloPlaySettings.lua:112-123), which only a flagged story entry carries.
local EXCLUDED = { op_train = true, op_no_mans_land = true, km_enforcer_twins = true }
-- Story entries (issue #28). Each of the nine recorded boards listed every mission of the captured campaigns
-- list (GET /data/campaigns), with each of its circumstances, at the five danger levels: category story,
-- the list's first mission giver and its flags plus altered, requiredLevel 1, no side mission. Credits
-- were the common BASE and xp 100 plus BASE less 100, both scaled by the mission size of the two
-- operations maps (STORY_SIZE). The circumstance extras were a share per circumstance (STORY) of those
-- credits and of that xp less 100. Rounded to 5, this reproduces 939 of the 975 recorded story entries.
-- The other 36 are the operations maps at the dangers where the scaled xp ends in .5 (issue #33): four of
-- those six amounts were rounded down, two (op_train at danger 4 and 5) up, and no rounding rule tried
-- reproduces both, so FullSolo serves the recorded xp of the four rounded down (STORY_XP, by danger).
local STORY_SIZE = { op_train = 0.45, op_no_mans_land = 0.75 }
local STORY_XP = { op_train = { [3] = 1965 }, op_no_mans_land = { [3] = 3210, [4] = 4110, [5] = 4185 } }
local STORY = {
	player_journey_01 = { 0.25, 0 },
	player_journey_02 = { 0.2, 0.1 },
	player_journey_03 = { 0.15, 0.2 },
	player_journey_04 = { 0.1, 0.3 },
	player_journey_05 = { 0.05, 0.4 },
	player_journey_06_A = { 0, 0.5 },
	player_journey_06_B = { 0, 0.5 },
	player_journey_07_A = { 0, 0.6 },
	player_journey_07_B = { 0, 0.6 },
	player_journey_08 = { 0, 0.8 },
	player_journey_09 = { 0, 0.8 },
	player_journey_010 = { 0, 0.8 },
	player_journey_011_A = { 0, 0.8 },
	player_journey_011_B = { 0, 0.8 },
	player_journey_012_A = { 0, 0.8 },
	player_journey_013_A = { 0, 0.8 },
	player_journey_014 = { 0, 0.8 },
	story_spillway_01 = { 0.25, 0.3 },
	story_spillway_02 = { 0.25, 0.3 },
	story_spillway_03 = { 0.25, 0.3 },
	story_nomansland_01 = { 0, 0.2 },
	story_nomansland_02 = { 0, 0.2 },
	story_nomansland_03 = { 0, 0.2 },
}
-- Maelstrom entries (issue #31). Each of the six distinct recorded boards carried one Maelstrom pair on a
-- map none of its common entries used: flash_mission_NN at danger 3 (4,4) and high_flash_mission_NN at
-- danger 5 (5,5), category maelstrom, flags flash and altered, the map's briefing voice, no side mission,
-- mission size 1, the common BASE credits and xp. The circumstance extras were a share of those credits
-- and of that xp less 100, per flash mission (MAELSTROM: credit shares at danger 3 and 5, then xp shares).
-- The records hold 3 of the game's 19 flash missions (flash_mission_circumstance_template.lua); FullSolo
-- pays the other 16 the shares of flash_mission_03, the middle of the three.
local MAELSTROM = {
	["01"] = { { 2.0, 2.5 }, { 2.0, 2.5 } },
	["03"] = { { 1.1, 1.4 }, { 0.8, 1.0 } },
	["07"] = { { 1.0, 1.3 }, { 0.7, 0.9 } },
}
-- Mortis Trials (issue #35). Every recorded board carried five entries on psykhanium, one per danger level:
-- category horde, mission giver training_ground_psyker_a, flag random_twin-0, mission size 1, requiredLevel 1,
-- the common BASE credits and xp, circumstance default, and at danger 5 waves_of_specials_more_resistance_01
-- with the flag altered and that circumstance's common extra (HIGH). The Psykhanium terminal lists one entry
-- per danger (horde_play_view.lua:268-300) and starts its id (:244-250).
local HORDE = {
	map = "psykhanium",
	giver = "training_ground_psyker_a",
	flag = "random_twin-0",
	top = { name = "waves_of_specials_more_resistance_01", extra = { 26950, 4360 } },
}
-- Expeditions (issue #36). Every recorded board listed each node of the expedition track (GET
-- /tracks/category/expedition, tracks[1].nodes) at danger 2 to 5: category expedition on exp_wastes, mission
-- giver tech_priest_a, mission size 1, requiredLevel 1, the common BASE credits and xp, the flags
-- exped-node-<nodeId> (expedition_service.lua:999-1013 lists a node's entries by it) and exped-mods-<a;b;...>
-- (:773-790 shows the minor modifiers it names), plus altered on a circumstance other than default. Each
-- node kept one circumstance and one modifier list across the boards of a rotation; neither is in the track.
-- The eight recorded nodes (two rotations) had the settings of EXPEDITION_NODES; FullSolo deals them to the
-- served track's nodes in an order seeded by the track id, so a node keeps its settings for the track.
-- At danger 5 the circumstance was its auric form (EXPEDITION_CIRCUMSTANCES top). The circumstance extra
-- was a share of the credits and of the xp less 100, rounded to 5: share at danger 2 to 4, top_share at 5;
-- a share of 0 lists no extra. What the modifiers change in play is unknown offline: the local expedition
-- template runs (mechanism_expedition.lua:151-170 when the settings request fails).
local EXPEDITION = { map = "exp_wastes", giver = "tech_priest_a", dangers = { 2, 3, 4, 5 } }
local EXPEDITION_NODES = {
	{ "default", "locs_03;opps_02" },
	{ "default", "enemies_01;locs_01;extract_01" },
	{ "default", "timer_01;extract_01" },
	{ "default", "opps_03;timer_02;locs_01;extract_01" },
	{ "exps_storm", "theme_01" },
	{ "exps_dawn", "theme_02;timer_01" },
	{ "exps_dark", "enemies_01;timer_01;locs_01;extract_01;theme_01" },
	{ "exps_dark", "locs_03;opps_02;drops_01;theme_01" },
}
local EXPEDITION_CIRCUMSTANCES = {
	default = { top = "exps_auric", share = 0, top_share = 0.5 },
	exps_dark = { top = "exps_dark_au", share = 0, top_share = 0.5 },
	exps_dawn = { top = "exps_dawn_au", share = 0, top_share = 0.5 },
	exps_storm = { top = "exps_storm_au", share = 0.3, top_share = 0.8 },
}
local UUID = "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$"

local function copy(value)
	if type(value) ~= "table" then
		return value
	end
	local result = {}
	for key, child in pairs(value) do
		result[key] = copy(child)
	end
	return result
end

local function weighted(rng, options)
	local total = 0
	for _, option in ipairs(options) do
		total = total + option.weight
	end
	local roll = rng.integer(1, total)
	for _, option in ipairs(options) do
		roll = roll - option.weight
		if roll <= 0 then
			return option
		end
	end
end

local function pair(extra)
	return extra and { credits = extra[1], xp = extra[2] } or nil
end

local function round5(value)
	return 5 * math.floor(value / 5 + 0.5)
end

-- The node id of an expedition entry's exped-node flag (expedition_service.lua:999-1013), or nil.
function Missions.expedition_node(entry)
	for flag in pairs(entry.flags or {}) do
		local node = type(flag) == "string" and flag:match("^exped%-node%-(.+)$")
		if node then
			return node
		end
	end
end

-- The mechanism context that starts a board entry, as SoloPlay builds one (SoloPlay.lua:110-136) and
-- mechanism_adventure.lua:60-114 reads it on a local host. The story entry of km_enforcer_twins carries
-- the flag activate_twins-100 and gets the pacing control SoloPlay sets for that mission, which the twins
-- mutator reads (SoloPlaySettings.lua:112-123; mutator_toxic_gas_twins.lua:115-126). A Maelstrom entry
-- (flag flash) starts as one, which selects the Maelstrom Grudge Marks (grudge_marks_utils.lua:27-60).
-- A Mortis Trial entry starts as SoloPlay's trial does (SoloPlay.lua:138-142). An expedition entry starts at
-- its first location on its node, the fields mechanism_expedition.lua:43-97 reads besides the common ones.
function Missions.context(entry)
	return {
		mission_name = entry.map,
		challenge = entry.challenge,
		resistance = entry.resistance,
		circumstance_name = entry.circumstance,
		side_mission = entry.sideMission or "default",
		mission_giver_vo_override = entry.missionGiver,
		pacing_control = entry.flags and entry.flags["activate_twins-100"] and { activate_twins = true } or nil,
		is_flash = entry.flags and entry.flags.flash and true or nil,
		current_location_index = entry.category == "expedition" and 1 or nil,
		expedition_node_id = entry.category == "expedition" and Missions.expedition_node(entry) or nil,
	}
end

-- generator: stores.lua's Stores.generator; now_ms: the client's server time in ms; campaigns: the captured
-- campaigns list body, or nil for a board without story entries; expedition_tracks: the captured body of
-- GET /tracks/category/expedition, or nil for a board without expedition entries.
function Missions.new(require, generator, now_ms, campaigns, expedition_tracks)
	local missions = {}
	missions.now = now_ms
	local function setting(path)
		local ok, value = pcall(require, path)
		return ok and type(value) == "table" and value or nil
	end

	-- The board's maps: adventure missions of the coop game mode (mission_templates.lua; the view drops a
	-- map MissionTemplates lacks, mission_board_view_logic.lua:14-35), sorted for a stable order.
	local function pool(templates)
		local maps = {}
		for name, template in pairs(templates) do
			if
				type(name) == "string"
				and not EXCLUDED[name]
				and type(template) == "table"
				and template.mechanism_name == "adventure"
				and template.game_mode_name == "coop_complete_objective"
			then
				maps[#maps + 1] = name
			end
		end
		table.sort(maps)
		return maps
	end
	-- Options whose circumstance or side mission the game knows (the view hides an unknown circumstance,
	-- mission_board_view_logic.lua:761-763; mission_manager.lua:22-23 reads side_mission.objectives).
	local function known(options, names)
		local result = {}
		for _, option in ipairs(options) do
			if not option.name or (names and names[option.name]) then
				result[#result + 1] = option
			end
		end
		return result
	end

	-- The nodes of the served expedition track with their EXPEDITION_NODES settings: { id, circumstance,
	-- mods } in track order, or nil without a track. The track is the first of the captured list with a
	-- UUID id and nodes, the one the router serves.
	local expedition_nodes
	for _, track in
		ipairs(
			type(expedition_tracks) == "table"
					and type(expedition_tracks.tracks) == "table"
					and expedition_tracks.tracks
				or {}
		)
	do
		if
			type(track) == "table"
			and type(track.id) == "string"
			and track.id:match(UUID)
			and type(track.nodes) == "table"
			and #track.nodes > 0
		then
			local order = {}
			for i = 1, #EXPEDITION_NODES do
				order[i] = i
			end
			local rng = generator("expedition-nodes|" .. track.id)
			for i = #order, 2, -1 do
				local j = rng.integer(1, i)
				order[i], order[j] = order[j], order[i]
			end
			expedition_nodes = {}
			for i, node in ipairs(track.nodes) do
				if type(node) == "table" and type(node.nodeId) == "string" then
					local settings = EXPEDITION_NODES[order[(i - 1) % #order + 1]]
					expedition_nodes[#expedition_nodes + 1] =
						{ id = node.nodeId, circumstance = settings[1], mods = settings[2] }
				end
			end
			break
		end
	end

	local boards = {}
	-- The board of rotation `index`, or nil and a reason. Cached for the current and previous rotation.
	local function build(index)
		if boards[index] then
			return boards[index]
		end
		local templates = setting(MISSION_TEMPLATES)
		local objectives = setting(OBJECTIVE_TEMPLATES)
		local circumstances = setting(CIRCUMSTANCE_TEMPLATES)
		if not (templates and circumstances) then
			return nil, "mission settings unavailable"
		end
		local maps = pool(templates)
		if #maps == 0 then
			return nil, "no adventure missions"
		end
		local low, high = known(LOW, circumstances), known(HIGH, circumstances)
		local sides =
			known(SIDES, objectives and type(objectives.side_mission) == "table" and objectives.side_mission.objectives)
		if #low == 0 or #high == 0 then
			return nil, "board circumstances unknown"
		end
		local rng = generator("mission-board|" .. index)
		for i = #maps, 2, -1 do
			local j = rng.integer(1, i)
			maps[i], maps[j] = maps[j], maps[i]
		end
		local start, expiry = index * Missions.ROTATION_MS, (index + 1) * Missions.ROTATION_MS - 1
		local entries = {}
		local function add(map, circumstance, dangers, side, category)
			local brief = type(templates[map].mission_brief_vo) == "table" and templates[map].mission_brief_vo
			for _, danger in ipairs(dangers) do
				local altered = circumstance.name ~= "default"
				local entry = {
					id = rng.uuid(),
					map = map,
					challenge = DANGERS[danger][1],
					resistance = DANGERS[danger][2],
					circumstance = circumstance.name,
					category = category or "common",
					credits = BASE[danger][1],
					xp = BASE[danger][2],
					start = string.format("%d", start),
					expiry = string.format("%d", expiry),
					requiredLevel = 1,
					-- The template's briefing voice, as SoloPlay picks it (SoloPlay.lua:98-108).
					missionGiver = brief and brief.vo_profile or "sergeant_a",
					missionSize = 1,
					displayIndex = #entries + 1,
					flags = {},
					extraRewards = {
						circumstance = pair(altered and circumstance.extra and circumstance.extra[danger]),
						sideMission = pair(side.name and side.extra[danger]),
					},
					sideMission = side.name,
				}
				-- mission_board_view_blueprints.lua:1712-1718 reads flags.side; the records set altered too.
				if altered then
					entry.flags.altered = {}
				end
				if side.name then
					entry.flags.side = {}
				end
				if category == "maelstrom" then
					entry.flags.flash = {}
				end
				entries[#entries + 1] = entry
			end
		end
		for i = 1, math.min(MAPS_PER_BOARD, #maps) do
			local side = weighted(rng, sides)
			add(maps[i], weighted(rng, low), { 1 }, side)
			local circumstance = high[rng.integer(1, #high)]
			add(maps[i], circumstance, circumstance.dangers, side)
		end
		-- One Maelstrom pair (MAELSTROM) on the next map of the shuffle, which no common entry uses.
		local flashes = {}
		for name in pairs(circumstances) do
			local number = type(name) == "string" and name:match("^flash_mission_(%d+)$")
			if number and circumstances["high_" .. name] then
				flashes[#flashes + 1] = number
			end
		end
		table.sort(flashes)
		local flash_map = maps[MAPS_PER_BOARD + 1]
		local number = flash_map and #flashes > 0 and flashes[rng.integer(1, #flashes)]
		if number then
			local share = MAELSTROM[number] or MAELSTROM["03"]
			for i, danger in ipairs({ 3, 5 }) do
				local extra = { round5(share[1][i] * BASE[danger][1]), round5(share[2][i] * (BASE[danger][2] - 100)) }
				add(
					flash_map,
					{ name = (i == 2 and "high_" or "") .. "flash_mission_" .. number, extra = { [danger] = extra } },
					{ danger },
					{},
					"maelstrom"
				)
			end
		end
		-- Story entries for every campaign mission and circumstance the game knows (STORY).
		local campaign_list = type(campaigns) == "table"
				and type(campaigns.campaigns) == "table"
				and campaigns.campaigns
			or {}
		for _, campaign in ipairs(campaign_list) do
			for _, mission in
				ipairs(type(campaign) == "table" and type(campaign.missions) == "table" and campaign.missions or {})
			do
				local map = type(mission) == "table" and mission.mission
				if
					type(map) == "string"
					and type(templates[map]) == "table"
					and type(mission.circumstance) == "table"
				then
					local size = STORY_SIZE[map] or 1
					local flags = { altered = {} }
					for _, flag in ipairs(type(mission.flags) == "table" and mission.flags or {}) do
						flags[flag] = {}
					end
					local giver = type(mission.missionGiver) == "table" and mission.missionGiver[1] or "sergeant_a"
					for _, circumstance in ipairs(mission.circumstance) do
						local share = STORY[circumstance]
						for danger, levels in ipairs(circumstances[circumstance] and DANGERS or {}) do
							local credits, xp = BASE[danger][1] * size, (BASE[danger][2] - 100) * size
							entries[#entries + 1] = {
								id = rng.uuid(),
								map = map,
								challenge = levels[1],
								resistance = levels[2],
								circumstance = circumstance,
								category = "story",
								credits = round5(credits),
								xp = STORY_XP[map] and STORY_XP[map][danger] or round5(100 + xp),
								start = string.format("%d", start),
								expiry = string.format("%d", expiry),
								requiredLevel = 1,
								missionGiver = giver,
								missionSize = size,
								displayIndex = #entries + 1,
								flags = copy(flags),
								extraRewards = {
									circumstance = share
										and { credits = round5(share[1] * credits), xp = round5(share[2] * xp) },
								},
							}
						end
					end
				end
			end
		end
		-- An entry of a terminal's own category (HORDE, EXPEDITION): size 1, no side mission, `flags` plus
		-- altered on a circumstance other than default, `extra` the circumstance's { credits, xp } or nil.
		local function terminal_entry(map, giver, category, danger, circumstance, extra, flags)
			if circumstance ~= "default" then
				flags.altered = {}
			end
			entries[#entries + 1] = {
				id = rng.uuid(),
				map = map,
				challenge = DANGERS[danger][1],
				resistance = DANGERS[danger][2],
				circumstance = circumstance,
				category = category,
				credits = BASE[danger][1],
				xp = BASE[danger][2],
				start = string.format("%d", start),
				expiry = string.format("%d", expiry),
				requiredLevel = 1,
				missionGiver = giver,
				missionSize = 1,
				displayIndex = #entries + 1,
				flags = flags,
				extraRewards = { circumstance = pair(extra) },
			}
		end
		-- Mortis Trials (HORDE), when the game knows the map.
		if type(templates[HORDE.map]) == "table" then
			for danger = 1, #DANGERS do
				local top = danger == #DANGERS and circumstances[HORDE.top.name] and HORDE.top
				terminal_entry(
					HORDE.map,
					HORDE.giver,
					"horde",
					danger,
					top and top.name or "default",
					top and top.extra,
					{ [HORDE.flag] = {} }
				)
			end
		end
		-- Expedition entries (EXPEDITION) for every node of the served track, when the game knows the map. A
		-- circumstance the game lacks falls back to default, an auric form it lacks to the node's circumstance.
		if expedition_nodes and type(templates[EXPEDITION.map]) == "table" then
			for _, node in ipairs(expedition_nodes) do
				local name = circumstances[node.circumstance] and node.circumstance or "default"
				local rule = EXPEDITION_CIRCUMSTANCES[name]
				for _, danger in ipairs(EXPEDITION.dangers) do
					local circumstance, share = name, rule.share
					if danger == #DANGERS and circumstances[rule.top] then
						circumstance, share = rule.top, rule.top_share
					end
					local extra = share > 0
						and { round5(share * BASE[danger][1]), round5(share * (BASE[danger][2] - 100)) }
					terminal_entry(EXPEDITION.map, EXPEDITION.giver, "expedition", danger, circumstance, extra, {
						["exped-node-" .. node.id] = {},
						["exped-mods-" .. node.mods] = {},
					})
				end
			end
		end
		local board = {
			_links = { self = { href = "/mission-board" }, mission = { templated = true, href = "/{missionId}" } },
			refreshAt = string.format("%d", (index + 1) * Missions.ROTATION_MS),
			missions = entries,
		}
		boards[index] = board
		for k in pairs(boards) do
			if k < index - 1 or k > index + 1 then
				boards[k] = nil
			end
		end
		return board
	end

	function missions.rotation(now)
		return math.floor((now or now_ms()) / Missions.ROTATION_MS)
	end
	-- The board body as served (a copy: mission_board_service.lua:35-56 writes into each mission), its
	-- rotation and the seconds until it refreshes; nil and a reason without a board.
	function missions.board(now)
		now = now or now_ms()
		local index = missions.rotation(now)
		local board, problem = build(index)
		if not board then
			return nil, problem
		end
		return copy(board), index, math.max(math.floor(((index + 1) * Missions.ROTATION_MS - now) / 1000), 0)
	end
	-- The entry with this id on the current or the previous board (the view may still show it at the turn
	-- of a rotation), or nil.
	function missions.entry(id, now)
		local index = missions.rotation(now)
		for _, k in ipairs({ index, index - 1 }) do
			local board = build(k)
			for _, entry in ipairs(board and board.missions or {}) do
				if entry.id == id then
					return copy(entry)
				end
			end
		end
	end
	missions.context = Missions.context
	-- FullSolo's payout of a won board entry (a lost one pays a share of it, router_api.lua LOSS_SHARE): its
	-- credits and xp plus the circumstance's extra, as the view
	-- totals them (view_element_mission_board_objectives_info.lua:368-374), plus the side mission's extra
	-- only when the side objective was completed (`side_done`). Online the server receives the side result
	-- (sideMissions[1].win, session_stat_events.lua:24-26); how it pays is unobserved. circumstance_xp and
	-- side_mission_xp are the extras inside xp, for the end-of-round experience card; size is the entry's
	-- mission size, which scales its mastery xp (router_api.lua MASTERY_XP).
	function missions.reward(entry, side_done)
		local credits, xp, circumstance_xp, side_mission_xp = entry.credits, entry.xp, 0, 0
		local extra = entry.extraRewards or {}
		if extra.circumstance then
			credits, circumstance_xp = credits + extra.circumstance.credits, extra.circumstance.xp
		end
		if side_done and extra.sideMission then
			credits, side_mission_xp = credits + extra.sideMission.credits, extra.sideMission.xp
		end
		return {
			credits = credits,
			xp = xp + circumstance_xp + side_mission_xp,
			circumstance_xp = circumstance_xp,
			side_mission_xp = side_mission_xp,
			size = entry.missionSize or 1,
			label = "index="
				.. entry.displayIndex
				.. " map="
				.. entry.map
				.. " circumstance="
				.. entry.circumstance
				.. " side="
				.. (entry.sideMission and (side_done and "won" or "lost") or "none"),
		}
	end
	return missions
end

return Missions

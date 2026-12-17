-- FullSoloOffline router part: story missions and access lists, FullSolo's access rule, threat levels, legal
-- acceptances and account core flags. router.lua loads it through Mods.file.dofile with the parts' shared `lib` table
-- as its argument.
local lib = ...
local copy = lib.copy
local indexes = lib.indexes
local natural = lib.natural
local only_fields = lib.only_fields

-- Story missions (issue #28). GET /data/campaigns (mission_board.lua:225-234) lists each campaign's missions
-- with the circumstance the mission is played with in it: km_station with player_journey_01, fm_cargo with
-- player_journey_06_B in the player journey and with story_spillway_01 in Spillway. Returns
-- { [campaign id] = { [mission] = circumstance names } }.
function indexes.story(data)
	local index = {}
	local campaigns = type(data.campaigns) == "table" and data.campaigns.campaigns
	for _, campaign in ipairs(type(campaigns) == "table" and campaigns or {}) do
		local missions = type(campaign) == "table" and type(campaign.id) == "string" and campaign.missions
		for _, mission in ipairs(type(missions) == "table" and missions or {}) do
			if
				type(mission) == "table"
				and type(mission.mission) == "string"
				and type(mission.circumstance) == "table"
			then
				index[campaign.id] = index[campaign.id] or {}
				index[campaign.id][mission.mission] = mission.circumstance
			end
		end
	end
	return index
end

-- The campaign of a mission played with a circumstance, or nil when it is no story mission.
local function story_campaign(index, mission_name, circumstance_name)
	for campaign, missions in pairs(index) do
		for _, name in ipairs(missions[mission_name] or {}) do
			if name == circumstance_name then
				return campaign
			end
		end
	end
end

local function access_key(entry)
	return tostring(entry.type) .. "|" .. tostring(entry.key) .. "|" .. tostring(entry.campaign)
end

-- An operative's access list (mission_board.lua:100-168 reads it; a hub facility opens only when its entry
-- is unlocked, narrative_stories.lua:11-19) with the story missions FullSolo saved as completed,
-- { [campaign] = { [mission] = true } }. In all eight access responses of the online record of 2026-12-09,
-- around three won Spillway missions, a campaign was completed exactly when all its mission entries were,
-- and an entry was unlocked exactly when every prerequisite (type, key, campaign) was completed. FullSolo
-- applies these rules and never locks or uncompletes an entry. Changes `access` in place and returns it.
local function progress_access(access, completed)
	local listed, open = {}, {}
	for _, entry in ipairs(access) do
		if type(entry) == "table" and entry.type == "mission" and entry.campaign ~= nil then
			if (completed[entry.campaign] or {})[entry.key] then
				entry.completed = true
			end
			listed[entry.campaign] = true
			if entry.completed ~= true then
				open[entry.campaign] = true
			end
		end
	end
	local done = {}
	for _, entry in ipairs(access) do
		if type(entry) == "table" then
			if entry.type == "campaign" and listed[entry.key] and not open[entry.key] then
				entry.completed = true
			end
			if entry.completed == true then
				done[access_key(entry)] = true
			end
		end
	end
	for _, entry in ipairs(access) do
		if type(entry) == "table" and entry.unlocked ~= true then
			-- No prerequisites: unlocked. A list of entries: unlocked once all are completed. Any other shape
			-- stays locked.
			local prerequisites, met = entry.prerequisites, true
			if prerequisites ~= nil then
				met = type(prerequisites) == "table"
				local count = 0
				for _ in pairs(met and prerequisites or {}) do
					count = count + 1
				end
				met = met and count == #prerequisites
				for _, prerequisite in ipairs(met and prerequisites or {}) do
					met = met and type(prerequisite) == "table" and done[access_key(prerequisite)] == true
				end
			end
			if met then
				entry.unlocked = true
			end
		end
	end
	return access
end

-- A created operative's access list from any operative's list: each campaign and its missions not completed,
-- or with `skipped` the player journey and its missions completed, and each entry unlocked exactly when its
-- prerequisites are completed. With `skipped`, applied to each of the five progressed operatives' lists of the
-- capture that holds an operative created online with the journey skipped, this gives that operative's
-- captured list. Without, it opens only the entries without prerequisites (in the record's lists the journey,
-- its first mission km_station and the group finder); no record holds an operative before its skip choice,
-- so that list is FullSolo's rule.
local function created_access(access, skipped)
	local result = copy(access)
	for _, entry in ipairs(result) do
		if type(entry) == "table" then
			if entry.type == "campaign" then
				entry.completed = skipped and entry.key == "player-journey"
			elseif entry.type == "mission" and entry.campaign ~= nil then
				entry.completed = skipped and entry.campaign == "player-journey"
			end
			entry.unlocked = false
		end
	end
	return progress_access(result, {})
end

-- FullSolo's access list without a captured one (issue #27), which created_access turns into a created
-- operative's. Fitted to the access lists of the online record of 2026-12-12 (a new operative's before and
-- after its journey skip), whose 110 entries it reproduces in keys and prerequisites, except that FullSolo
-- also requires dm_stockpile for the common Spillway entry (the record requires only the Spillway campaign's
-- last mission, which itself follows dm_stockpile). The server's own rule is unknown.
-- - Story entries: each mission of the campaigns list (GET /data/campaigns), required after its listed parents;
--   a campaign after the parents of its missions that lie in another campaign.
-- - Board entries: every map the board offers (the client's adventure missions of the coop game mode,
--   mission_templates.lua, as missions.lua picks them) in each category of ACCESS_CATEGORIES, required after
--   that category's player-journey mission and after the map's own story entry: the player journey's mission
--   on the map, else the mission on the map of the campaign named after it (Spillway's last mission).
-- - ACCESS_UNLOCKS: hub facilities, game modes and group finder tags, each after one player-journey mission.
local MISSION_TEMPLATES = "scripts/settings/mission/mission_templates"
local ACCESS_CATEGORIES = { { "common", "dm_stockpile" }, { "maelstrom", "km_heresy" }, { "event", "cm_habs" } }
local ACCESS_UNLOCKS = {
	{ "hub_facility", "armoury", "km_station" },
	{ "hub_facility", "commissary", "dm_stockpile" },
	{ "hub_facility", "omnissiah", "km_enforcer" },
	{ "hub_facility", "requisitorium", "dm_propaganda" },
	{ "game_mode", "group_finder" },
	{ "game_mode", "quickplay", "dm_stockpile" },
	{ "game_mode", "training_grounds", "km_station" },
	{ "game_mode", "hordes", "fm_cargo" },
	{ "game_mode", "expedition", "fm_armoury" },
	{ "group_finder", "tag_maelstrom", "km_heresy" },
	{ "group_finder", "tag_horde", "fm_cargo" },
	{ "group_finder", "tag_expedition", "fm_armoury" },
}
-- Returns the list from a campaigns body and the mission templates, or nil when either lacks what the rule
-- names (a campaigns mission without name, campaign or flags, or a missing player-journey mission).
local function rule_access(campaigns, templates)
	local listed = type(campaigns) == "table" and campaigns.campaigns
	if type(listed) ~= "table" or type(templates) ~= "table" then
		return nil
	end
	local function story_mission(mission)
		return type(mission) == "table"
			and type(mission.mission) == "string"
			and type(mission.campaign) == "string"
			and type(mission.flags) == "table"
	end
	-- An entry's prerequisite naming a story mission, in the access list's shape.
	local function reference(mission)
		return {
			type = "mission",
			key = mission.mission,
			campaign = mission.campaign,
			category = "story",
			data = { flags = copy(mission.flags) },
		}
	end
	local access, story = {}, {}
	for _, campaign in ipairs(listed) do
		local id = type(campaign) == "table" and campaign.id
		if type(id) ~= "string" or type(campaign.missions) ~= "table" then
			return nil
		end
		local entry, outside = { type = "campaign", key = id }, {}
		access[#access + 1] = entry
		story[id] = {}
		for _, mission in ipairs(campaign.missions) do
			if not story_mission(mission) or mission.campaign ~= id then
				return nil
			end
			story[id][mission.mission] = mission
			local prerequisites = {}
			for _, parent in ipairs(type(mission.parents) == "table" and mission.parents or {}) do
				if not story_mission(parent) then
					return nil
				end
				prerequisites[#prerequisites + 1] = reference(parent)
				if parent.campaign ~= id then
					outside[#outside + 1] = reference(parent)
				end
			end
			access[#access + 1] = {
				type = "mission",
				key = mission.mission,
				campaign = id,
				category = "story",
				data = { flags = copy(mission.flags) },
				prerequisites = prerequisites[1] and prerequisites or nil,
			}
		end
		entry.prerequisites = outside[1] and outside or nil
	end
	local journey = story["player-journey"]
	if not journey then
		return nil
	end
	local maps = {}
	for name, template in pairs(templates) do
		if
			type(name) == "string"
			and type(template) == "table"
			and template.mechanism_name == "adventure"
			and template.game_mode_name == "coop_complete_objective"
		then
			maps[#maps + 1] = name
		end
	end
	table.sort(maps)
	for _, category in ipairs(ACCESS_CATEGORIES) do
		local base = journey[category[2]]
		if not base then
			return nil
		end
		for _, map in ipairs(maps) do
			local own = journey[map] or story[map] and story[map][map]
			local prerequisites = { reference(base) }
			if own and own ~= base then
				prerequisites[2] = reference(own)
			end
			access[#access + 1] = { type = "mission", key = map, category = category[1], prerequisites = prerequisites }
		end
	end
	for _, unlock in ipairs(ACCESS_UNLOCKS) do
		local entry = { type = unlock[1], key = unlock[2] }
		if unlock[3] then
			if not journey[unlock[3]] then
				return nil
			end
			entry.prerequisites = { reference(journey[unlock[3]]) }
		end
		access[#access + 1] = entry
	end
	return access
end

-- The difficulty that created operative was served before its first mission.
local CREATED_DIFFICULTY = {
	difficulty = {
		current = { challenge = 2, resistance = 2, name = "uprising" },
		next = { streak = 0, resistance = 3, challenge = 3, progress = 0, target = 100, name = "malice" },
	},
}

-- Threat levels (issue #29). The client reads GET <characters>/<id>/difficulty as { current, next }
-- (mission_board.lua:251-264): the board unlocks each page up to current (mission_board_view_logic.lua:
-- 719-756) and shows next's progress toward the following level (:290-312). How the server moves it is
-- unknown. FullSolo's rule, fitted to the progress answers of the 2026-12-09 record and the 1.8.0 and
-- 1.10.0 patch notes: a mission counts when played at the current level or above. A win adds the next
-- level's `gain` (4, 5, 7 and 10 wins, as community guides list), THREAT_BONUS for each other operative
-- that has the next level unlocked (at most two; 1.10.0's "small bonus", "doubled" for two) and
-- THREAT_BONUS from the third win in a row on (1.10.0's streak bonus). Reaching the target unlocks the
-- level; the following one starts at 0 and the streak goes on. A loss ends the streak and takes
-- THREAT_LOSS (1.8.0: "reduce your progress slightly"; the recorded loss came at 0). This reproduces each
-- recorded step: 40 for each of the first two wins toward Malice, the unlock at the third, 35 for the
-- fourth toward Heresy and 30 after two wins toward Auric, if the account's other operatives had the
-- bonus levels. The split between base gain and bonuses is FullSolo's.
local THREAT_LEVELS = {
	{ challenge = 2, resistance = 2, name = "uprising" },
	{ challenge = 3, resistance = 3, name = "malice", gain = 30 },
	{ challenge = 4, resistance = 4, name = "heresy", gain = 20 },
	{ challenge = 5, resistance = 4, name = "damnation", gain = 15 },
	{ challenge = 5, resistance = 5, name = "auric", gain = 10 },
}
local THREAT_TARGET, THREAT_BONUS, THREAT_LOSS = 100, 5, 5

local function threat_index(level)
	if type(level) ~= "table" then
		return nil
	end
	for index, entry in ipairs(THREAT_LEVELS) do
		if entry.name == level.name and entry.challenge == level.challenge and entry.resistance == level.resistance then
			return index
		end
	end
end

-- The difficulty answer after a mission at `challenge` and `resistance`; `others` counts the other
-- operatives with the next level unlocked. nil when the mission changes nothing.
local function threat_after(difficulty, result, challenge, resistance, others)
	local index = threat_index(difficulty.current)
	local level, following = THREAT_LEVELS[index], THREAT_LEVELS[index + 1]
	if not following or challenge < level.challenge or resistance < level.resistance then
		return nil
	end
	local previous = type(difficulty.next) == "table" and difficulty.next or {}
	local progress = natural(previous.progress) and previous.progress or 0
	local streak = natural(previous.streak) and previous.streak or 0
	if result == "won" then
		streak = streak + 1
		progress = progress + following.gain + THREAT_BONUS * math.min(others, 2) + (streak >= 3 and THREAT_BONUS or 0)
	elseif progress == 0 and streak == 0 then
		return nil
	else
		progress, streak = math.max(progress - THREAT_LOSS, 0), 0
	end
	if progress >= THREAT_TARGET then
		index, progress = index + 1, 0
		level, following = THREAT_LEVELS[index], THREAT_LEVELS[index + 1]
	end
	return {
		current = { challenge = level.challenge, resistance = level.resistance, name = level.name },
		next = following and {
			challenge = following.challenge,
			resistance = following.resistance,
			name = following.name,
			progress = progress,
			target = THREAT_TARGET,
			streak = streak,
		} or nil,
	}
end

-- A saved answer as threat_after leaves it.
local function threat_valid(difficulty)
	if type(difficulty) ~= "table" or not only_fields(difficulty, { current = true, next = true }) then
		return false, "wrong-type"
	end
	local index = threat_index(difficulty.current)
	if not index or not only_fields(difficulty.current, { challenge = true, resistance = true, name = true }) then
		return false, "unknown-level"
	end
	local next_level = difficulty.next
	if not THREAT_LEVELS[index + 1] then
		if next_level ~= nil then
			return false, "next-past-top"
		end
		return true
	end
	if
		threat_index(next_level) ~= index + 1
		or not only_fields(
			next_level,
			{ challenge = true, resistance = true, name = true, progress = true, target = true, streak = true }
		)
		or not natural(next_level.progress)
		or next_level.progress >= THREAT_TARGET
		or next_level.target ~= THREAT_TARGET
		or not natural(next_level.streak)
	then
		return false, "next-invalid"
	end
	return true
end

local function threat_log(difficulty)
	local following = difficulty.next
	-- stylua would join the parenthesized concatenation into one 135-column line.
	-- stylua: ignore
	return "THREAT current="
		.. difficulty.current.name
		.. (following and (" next=" .. following.name .. " progress=" .. following.progress
			.. "/" .. following.target .. " streak=" .. following.streak) or "")
end

-- The title's legal acceptances (issue #13; state_title.lua:171-365 at 53cc427f): privacy policy, EULA and
-- cross-play, each a version count the client writes as the served count + 1, or 1 (:236,295,343). FullSolo
-- keeps any positive count; the server's own rule is unknown.
local LEGAL_FIELDS = { privacy_policy = true, eula = true, cross_play_support = true }
local function legal_acceptance(values)
	if type(values) ~= "table" or next(values) == nil or not only_fields(values, LEGAL_FIELDS) then
		return false
	end
	for _, value in pairs(values) do
		if not natural(value) or value < 1 then
			return false
		end
	end
	return true
end

-- The account core flags a new account sets (issue #27): creation sends has_created_first_character
-- (state_main_menu.lua:359-361), the onboarding's last chapter has_completed_onboarding (narrative_stories.lua:
-- 161-165,393; account_service.lua:231-241). account.lua:18-32 writes each as the string "true" and the client
-- reads true and "true" alike (account_service.lua:151,203-207). The save field `account_core` keeps them as true;
-- the client never clears either.
local CORE_FLAGS = { has_created_first_character = true, has_completed_onboarding = true }
local function core_flags(values)
	if type(values) ~= "table" or next(values) == nil or not only_fields(values, CORE_FLAGS) then
		return false
	end
	for _, value in pairs(values) do
		if value ~= true then
			return false
		end
	end
	return true
end

lib.story_campaign = story_campaign
lib.progress_access = progress_access
lib.created_access = created_access
lib.MISSION_TEMPLATES = MISSION_TEMPLATES
lib.rule_access = rule_access
lib.CREATED_DIFFICULTY = CREATED_DIFFICULTY
lib.threat_index = threat_index
lib.threat_after = threat_after
lib.threat_valid = threat_valid
lib.threat_log = threat_log
lib.legal_acceptance = legal_acceptance
lib.core_flags = core_flags

return lib

-- Mission reward reports: what one online mission paid the player, saved for FullSolo's reward fits once the
-- player agrees (FullSoloControl.lua). A report keeps only the fields named below from the mission and the local
-- participant of the game's end-of-round report (progression_manager.lua:71-108,205-208,735-746; card kinds and
-- reward fields in dummy_session_report.lua:75-365), and adds the team size, the game version and the mission's
-- mechanism, circumstance and side mission. Every kept value is a number, a boolean or a short name; anything
-- else, and any field not named, stays out, so a report holds no names, account or session ids or account totals.
-- Its own id is random (Reports.report_id).
-- Darktide-Source-Code 185d23f0 (1.14.3).
local Reports = {}

Reports.FORMAT = 1

-- Account, character, gear, track and session ids are UUIDs.
local UUID = string.rep("%x", 8)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 12)
-- Steam ids, timestamps and other long counters.
local LONG_NUMBER = string.rep("%d", 10)

-- A finite number, a boolean, or a short name such as a mission, an item template or a currency; nil for
-- anything else.
local function plain(value)
	local kind = type(value)
	if kind == "boolean" then
		return value
	elseif kind == "number" then
		return value == value and value ~= math.huge and value ~= -math.huge and value or nil
	elseif
		kind == "string"
		and #value <= 128
		and not value:find("[^%w_./%-]")
		and not value:find(UUID)
		and not value:find(LONG_NUMBER)
	then
		return value
	end
end

-- Copies the fields the schema names: true keeps a plain value, a table copies a nested table by that schema,
-- and { each = schema } copies each entry of a list. A missing field stays missing.
local function pick(source, schema)
	if type(source) ~= "table" then
		return nil
	end
	local copy = {}
	if schema.each then
		for _, entry in ipairs(source) do
			copy[#copy + 1] = pick(entry, schema.each)
		end
		return copy
	end
	for key, field in pairs(schema) do
		if field == true then
			copy[key] = plain(source[key])
		else
			copy[key] = pick(source[key], field)
		end
	end
	return copy
end

local LARGE_SMALL = { large = true, small = true }
local MISSION = {
	missionName = true,
	challenge = true,
	resistance = true,
	win = true,
	endReason = true,
	percentageComplete = true,
	missionSize = true,
	appliedEvent = true,
	resources = { diamantine = LARGE_SMALL, plasteel = LARGE_SMALL },
	sideMissions = { each = { missionName = true, count = true, win = true } },
	-- Havoc: the rank played, but not the order's owner (progression_manager.lua:359-361).
	gameModeDetails = { type = true, rankPlayed = true },
}
local MODIFIERS = {
	credits = true,
	gearInsteadOfWeapon = true,
	rareLoot = true,
	sideMissionCredit = true,
	sideMissionXp = true,
	xp = true,
}
-- A card's target is checked apart: only "character" or "account" stays, and the level only on a character's
-- card, since an account level-up card holds the account's level (dummy_session_report.lua:174-184).
local REWARD_CARD = {
	kind = true,
	level = true,
	rewards = {
		each = {
			amount = true,
			currency = true,
			rewardType = true,
			source = true,
			masterId = true,
			trackType = true,
			fromDifficulty = true,
			toDifficulty = true,
			pointsEarnedFromMission = true,
			pointsLostFromMission = true,
			rank = true,
			charges = true,
			statType = true,
			lootRetrieved = true,
			details = {
				fromCircumstance = true,
				fromSideMission = true,
				fromSideMissionBonus = true,
				fromTotalBonus = true,
				total = true,
			},
			overrides = { rarity = true, itemLevel = true, baseItemLevel = true, characterLevel = true },
			reward = { xp = true },
			trackDetails = { mastery = true, slot = true },
		},
	},
}
local CARD_TARGETS = { character = true, account = true }

local function reward_cards(cards)
	if type(cards) ~= "table" then
		return nil
	end
	local copy = {}
	for _, card in ipairs(cards) do
		local kept = pick(card, REWARD_CARD)
		if kept then
			kept.target = CARD_TARGETS[card.target] and card.target or nil
			kept.level = kept.target == "character" and kept.level or nil
			copy[#copy + 1] = kept
		end
	end
	return copy
end

-- The experience each progression entry gained instead of its totals, and the operative's level.
local function progression(entries)
	if type(entries) ~= "table" then
		return nil
	end
	local copy = {}
	for _, entry in ipairs(entries) do
		if type(entry) == "table" then
			local gained = type(entry.currentXp) == "number"
				and type(entry.startXp) == "number"
				and entry.currentXp - entry.startXp
			copy[#copy + 1] = {
				type = plain(entry.type),
				gainedXp = gained and plain(gained) or nil,
				currentLevel = entry.type == "character" and plain(entry.currentLevel) or nil,
			}
		end
	end
	return copy
end

-- A report's own id: the first 16 hex digits of a random (version 4) GUID, so a report shared twice can be told
-- apart from two missions that paid the same. Any other GUID gives none, since a version 1 GUID holds the time
-- and the network card's address.
function Reports.report_id(guid)
	if
		type(guid) ~= "string"
		or not guid:find("^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-[89abAB]%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$")
	then
		return nil
	end
	return guid:gsub("%-", ""):sub(1, 16):lower()
end

-- The mission's mechanism, circumstance and side mission, only while the client is still connected to the
-- report's session: it fetches the report with the connection's session id
-- (game_mode_coop_complete_objective.lua:176-185), and its mechanism data then is what that session's server
-- synced (mechanism_adventure.lua:155-185). So the data of a later mission doesn't land in an earlier mission's
-- report. The data's own session_id is no use on a client: the server's game mode end sets it, and in the
-- online session of 2026-12-18 that came after the report, as nil.
local function mission_context(mechanism, session_id)
	local data = type(mechanism) == "table" and mechanism.data
	if type(data) ~= "table" or session_id == nil or mechanism.session_id ~= session_id then
		return {}
	end
	return { mechanism = mechanism.name, circumstance = data.circumstance_name, side_mission = data.side_mission }
end

-- eor: the end-of-round report; account_id: the local player's (ProgressionManager._parse_report picks the
-- participant the same way); game_version: APPLICATION_SETTINGS.game_version; mechanism: the mechanism manager's
-- name and data (mechanism_manager.lua:158-160,398-400) and the connection's session_id
-- (connection_manager.lua:336-342) as { name, data, session_id }; id: Reports.report_id's. Returns the report,
-- or nil and the reason.
function Reports.build(eor, account_id, game_version, mechanism, id)
	local mission = type(eor) == "table" and eor.mission
	local participants = type(eor) == "table" and type(eor.team) == "table" and eor.team.participants
	if type(mission) ~= "table" or type(participants) ~= "table" then
		return nil, "the report has no mission or team"
	end
	if type(account_id) ~= "string" or account_id == "" then
		return nil, "no signed-in account"
	end
	local participant
	for _, entry in ipairs(participants) do
		if type(entry) == "table" and entry.accountId == account_id then
			if participant then
				return nil, "the report has several participants for the signed-in account"
			end
			participant = entry
		end
	end
	if not participant then
		return nil, "the report has no participant for the signed-in account"
	end
	-- rewardModifiers holds one entry per participant, keyed by its account or character id.
	local modifiers = type(mission.rewardModifiers) == "table" and mission.rewardModifiers or {}
	local details = type(participant.characterDetails) == "table" and participant.characterDetails or {}
	local seconds = mission.playTimeSeconds
	local context = mission_context(mechanism, eor.sessionId)
	return {
		format = Reports.FORMAT,
		-- Not a plain value: 16 hex digits can hold a run of 10 decimal digits.
		id = id,
		game_version = plain(game_version),
		mechanism = plain(context.mechanism),
		circumstance = plain(context.circumstance),
		side_mission = plain(context.side_mission),
		team_size = #participants,
		archetype = plain(details.archetype),
		minutes = type(seconds) == "number" and plain(math.floor(seconds / 60 + 0.5)) or nil,
		mission = pick(mission, MISSION),
		modifiers = pick(modifiers[participant.accountId] or modifiers[participant.characterId], MODIFIERS),
		progression = progression(participant.progression),
		reward_cards = reward_cards(participant.rewardCards),
	}
end

-- The reports file holds one report per line. Returns the reports after the first `shared` ones as whole lines
-- of at most max_bytes in total, how many it took and how many it left. A report longer than max_bytes, which
-- only an edited file holds, is never taken.
function Reports.batch(text, shared, max_bytes)
	-- size: the lines taken and the newlines between them; -1 since the first line needs none.
	local lines, size, index, left = {}, -1, 0, 0
	for line in text:gmatch("[^\n]+") do
		index = index + 1
		if index > shared then
			if left == 0 and size + 1 + #line <= max_bytes then
				lines[#lines + 1] = line
				size = size + 1 + #line
			else
				left = left + 1
			end
		end
	end
	return table.concat(lines, "\n"), #lines, left
end

function Reports.count(text)
	local _, count = text:gsub("[^\n]+", "")
	return count
end

-- The state file: consent=yes or no (absent until the player answers), account=the account that answered,
-- shared=reports already copied for sharing, offered=reports there were when FullSolo last offered to share them.
function Reports.parse_state(text)
	local state = { shared = 0, offered = 0 }
	for key, value in (text or ""):gmatch("(%a+)=([^\r\n]*)") do
		local number = tonumber(value)
		if key == "consent" and (value == "yes" or value == "no") then
			state.consent = value
		elseif key == "account" and value ~= "" then
			state.account = value
		elseif (key == "shared" or key == "offered") and number then
			state[key] = math.max(0, math.floor(number))
		end
	end
	return state
end

function Reports.format_state(state)
	return string.format(
		"consent=%s\naccount=%s\nshared=%d\noffered=%d\n",
		state.consent or "",
		state.account or "",
		state.shared,
		state.offered
	)
end

return Reports

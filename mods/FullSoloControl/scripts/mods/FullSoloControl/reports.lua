-- Mission reward reports: what one online mission paid the player, saved for FullSolo's reward fits once the
-- player agrees (FullSoloControl.lua). A report copies the mission and the local participant's reward cards,
-- progression and session statistics from the game's end-of-round report (progression_manager.lua:71-108,735-746;
-- the eor body of gameplay_session.lua:24-44), and adds the team size, the game version and the UTC day. It holds
-- no names, no ids and no running totals that would tie it to one account.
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
local WHOLE_UUID = "^" .. UUID .. "$"
-- Fields that would tie a report to one account: wallet transaction counters, account and character experience
-- totals and mastery track totals (a track card's current). The mission's startTime becomes the report's day.
local DROPPED = {
	txnId = true,
	startTime = true,
	startXp = true,
	currentXp = true,
	currentXpInLevel = true,
	neededXpForNextLevel = true,
	current = true,
}

local function scrub_string(s)
	return (s:gsub(UUID, "<id>"):gsub("%d%d%d%d%d%d%d%d%d%d+", "<n>"))
end

-- A copy without the DROPPED fields and without fields whose value is an id; other ids become <id>.
local function scrub(value)
	if type(value) == "string" then
		return scrub_string(value)
	end
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for key, item in pairs(value) do
		local named = type(key) == "string"
		if not (named and (DROPPED[key] or type(item) == "string" and item:find(WHOLE_UUID))) then
			copy[named and scrub_string(key) or key] = scrub(item)
		end
	end
	return copy
end

-- The experience each progression entry gained instead of its totals.
local function progression(entries)
	local copy = {}
	for _, entry in ipairs(type(entries) == "table" and entries or {}) do
		if type(entry) == "table" then
			local scrubbed = scrub(entry)
			if type(entry.currentXp) == "number" and type(entry.startXp) == "number" then
				scrubbed.gainedXp = entry.currentXp - entry.startXp
			end
			copy[#copy + 1] = scrubbed
		end
	end
	return copy
end

-- eor: the end-of-round report; account_id: the local player's (ProgressionManager._parse_report picks the
-- participant the same way); game_version: APPLICATION_SETTINGS.game_version; date: os.date. Returns the report,
-- or nil and the reason.
function Reports.build(eor, account_id, game_version, date)
	local mission = type(eor) == "table" and eor.mission
	local participants = type(eor) == "table" and type(eor.team) == "table" and eor.team.participants
	if type(mission) ~= "table" or type(participants) ~= "table" then
		return nil, "the report has no mission or team"
	end
	local participant
	for _, entry in ipairs(participants) do
		if type(entry) == "table" and entry.accountId == account_id then
			participant = entry
		end
	end
	if not participant then
		return nil, "the report has no participant for the signed-in account"
	end
	-- rewardModifiers holds one entry per participant, keyed by its account or character id.
	local modifiers = type(mission.rewardModifiers) == "table" and mission.rewardModifiers or {}
	local played = {}
	for key, value in pairs(mission) do
		if key ~= "rewardModifiers" then
			played[key] = value
		end
	end
	local details = type(participant.characterDetails) == "table" and participant.characterDetails or {}
	local started = tonumber(mission.startTime)
	return {
		format = Reports.FORMAT,
		game_version = game_version,
		day = date("!%Y-%m-%d", started and math.floor(started / 1000)),
		team_size = #participants,
		archetype = details.archetype,
		mission = scrub(played),
		modifiers = scrub(modifiers[participant.accountId] or modifiers[participant.characterId]),
		progression = progression(participant.progression),
		reward_cards = scrub(participant.rewardCards),
		statistics = scrub(participant.sessionStatistics),
	}
end

-- The reports file holds one report per line. Returns the reports after the first `shared` ones as whole lines
-- of at most max_bytes in total (a longer single report goes alone), how many it took and how many it left.
function Reports.batch(text, shared, max_bytes)
	local lines, size, index, left = {}, 0, 0, 0
	for line in text:gmatch("[^\n]+") do
		index = index + 1
		if index > shared then
			if #lines == 0 then
				lines[1] = line
				size = #line
			elseif left == 0 and size + 1 + #line <= max_bytes then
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

-- The state file: consent=yes or no (absent until the player answers), shared=reports already copied for
-- sharing, offered=reports there were when FullSolo last offered to share them.
function Reports.parse_state(text)
	local state = { shared = 0, offered = 0 }
	for key, value in (text or ""):gmatch("(%a+)=([^\r\n]*)") do
		local number = tonumber(value)
		if key == "consent" and (value == "yes" or value == "no") then
			state.consent = value
		elseif (key == "shared" or key == "offered") and number then
			state[key] = math.max(0, math.floor(number))
		end
	end
	return state
end

function Reports.format_state(state)
	return string.format("consent=%s\nshared=%d\noffered=%d\n", state.consent or "", state.shared, state.offered)
end

return Reports

-- Run from the repository root with busted on LuaJIT: busted tests/control_reports_spec.lua.
-- Privacy boundary of FullSoloControl's mission reports: a report keeps only the named fields of what the mission
-- paid the local player. The fixture follows a recorded online report's shape (GET /gameplay/sessions/<id>/eor,
-- 2026-12-09) and carries identifying values in kept and dropped places.
local Reports = dofile("mods/FullSoloControl/scripts/mods/FullSoloControl/reports.lua")
local has_cjson, cjson = pcall(require, "cjson")
local json = has_cjson and cjson or require("dkjson")

local ACCOUNT = "0a1b2c3d-0000-4000-8000-000000000001"
local CHARACTER = "0a1b2c3d-0000-4000-8000-000000000002"
local OTHER_ACCOUNT = "0a1b2c3d-0000-4000-8000-000000000003"
local GEAR = "0a1b2c3d-0000-4000-8000-0000000000bb"
local SESSION = "0a1b2c3d-0000-4000-8000-0000000000cc"
-- The mechanism manager's name and data for the mission the report is about, and the connection's session. On a
-- client the data has no session_id yet when the report arrives.
local MECHANISM = {
	name = "adventure",
	session_id = SESSION,
	data = {
		mission_name = "spillway",
		circumstance_name = "hunting_grounds_01",
		side_mission = "side_mission_grimoire",
	},
}

-- Every path a report may hold; [] stands for a list entry.
local ALLOWED = {}
for path in
	([[
format id game_version mechanism circumstance side_mission team_size archetype minutes
mission mission.missionName mission.challenge mission.resistance mission.win mission.endReason
mission.percentageComplete mission.missionSize mission.appliedEvent mission.resources
mission.gameModeDetails mission.gameModeDetails.type mission.gameModeDetails.rankPlayed
mission.resources.diamantine mission.resources.diamantine.large mission.resources.diamantine.small
mission.resources.plasteel mission.resources.plasteel.large mission.resources.plasteel.small
mission.sideMissions mission.sideMissions[] mission.sideMissions[].missionName mission.sideMissions[].count
mission.sideMissions[].win
modifiers modifiers.credits modifiers.gearInsteadOfWeapon modifiers.rareLoot modifiers.sideMissionCredit
modifiers.sideMissionXp modifiers.xp
progression progression[] progression[].type progression[].gainedXp progression[].currentLevel
reward_cards reward_cards[] reward_cards[].kind reward_cards[].level reward_cards[].target
reward_cards[].rewards reward_cards[].rewards[]
]]):gmatch("%S+")
do
	ALLOWED[path] = true
end
for field in
	([[
amount currency rewardType source masterId trackType fromDifficulty toDifficulty pointsEarnedFromMission
pointsLostFromMission rank charges statType lootRetrieved details details.fromCircumstance details.fromSideMission
details.fromSideMissionBonus details.fromTotalBonus details.total overrides overrides.rarity overrides.itemLevel
overrides.baseItemLevel overrides.characterLevel reward reward.xp trackDetails trackDetails.mastery
trackDetails.slot
]]):gmatch("%S+")
do
	ALLOWED["reward_cards[].rewards[]." .. field] = true
end

local function paths(value, prefix, found)
	for key, item in pairs(value) do
		local path = type(key) == "number" and prefix .. "[]" or (prefix == "" and key or prefix .. "." .. key)
		found[#found + 1] = path
		if type(item) == "table" then
			paths(item, path, found)
		end
	end
	return found
end

local function participant(account, name, xp)
	return {
		accountId = account,
		characterId = CHARACTER,
		characterDetails = { archetype = "broker", name = name, prison_number = "1234-5678" },
		progression = {
			{ id = CHARACTER, type = "character", startXp = 8115, currentXp = 8115 + xp, currentLevel = 6 },
			{ id = account, type = "account", startXp = 1279235, currentXp = 1279235 + xp, currentLevel = 18 },
		},
		rewardCards = {
			{
				kind = "track",
				target = account,
				secretCardField = "card-junk",
				rewards = {
					{
						rewardType = "track",
						trackId = GEAR,
						trackType = "mastery",
						trackDetails = { mastery = "bespoke_shotgun_p2", slot = "slot_primary" },
						current = { xp = 38901, tier = 4 },
						reward = { xp = 19200 },
					},
				},
			},
			{
				kind = "salary",
				target = "character",
				rewards = {
					{
						rewardType = "currency",
						currency = "credits",
						source = "76561198012345678",
						amount = 9300,
						secretRewardField = "reward-junk",
						details = { txnId = 21661, total = 9300, fromCircumstance = 1860, [GEAR] = 5 },
					},
				},
			},
			{
				kind = "weaponDrop",
				rewards = {
					{
						rewardType = "gear",
						gearId = GEAR,
						masterId = "content/items/" .. GEAR,
						overrides = { rarity = 3, itemLevel = 186, perks = { { id = "perk-junk" } } },
					},
				},
			},
			{
				kind = "havocOrder",
				rewards = {
					{
						fromPoints = 40411,
						toPoints = 40422,
						pointsEarnedFromMission = 11,
						statChanges = { { fromValue = 50533, toValue = 50544 } },
					},
				},
			},
			{ kind = "levelUp", level = 7, target = "character", rewards = {} },
			{ kind = "levelUp", level = 3301, target = "account", rewards = {} },
		},
		sessionStatistics = { { typePath = "team_kills", sessionValue = { none = 1472 } } },
	}
end

local function eor(participants)
	return {
		sessionId = SESSION,
		serverDetails = { properties = { ip = "203.0.113.7" } },
		mission = {
			missionName = "spillway",
			challenge = 3,
			resistance = 3,
			win = true,
			playTimeSeconds = 1310,
			startTime = "1796843252199",
			[GEAR] = "uuid-key-junk",
			gameModeDetails = { type = "havoc", ownerId = ACCOUNT, rankPlayed = 12 },
			rewardModifiers = { [OTHER_ACCOUNT] = { xp = 0 }, [ACCOUNT] = { xp = 0.1, credits = 0 } },
		},
		team = { participants = participants },
	}
end

describe("mission reports", function()
	it("keep only the named fields of what the mission paid the local player", function()
		local report = assert(
			Reports.build(
				eor({ participant(OTHER_ACCOUNT, "Teammate Name", 999), participant(ACCOUNT, "Own Name", 4000) }),
				ACCOUNT,
				"1.14.3",
				MECHANISM,
				Reports.report_id("9F0E1D2C-3B4A-4958-A766-554433221100")
			)
		)

		for _, path in ipairs(paths(report, "", {})) do
			assert.is_true(ALLOWED[path], path .. " is not a report field")
		end
		local text = json.encode(report)
		assert.is_nil(text:find("%x%x%x%x%x%x%x%x%-%x%x%x%x%-"), "an id leaked: " .. text)
		for _, leak in ipairs({
			"Own Name",
			"Teammate Name",
			"1234-5678",
			"203.0.113.7",
			"1796843252199",
			"76561198012345678",
			"content/items",
			"junk",
			"1279235",
			"38901",
			"21661",
			"40411",
			"40422",
			"50533",
			"1472",
			"3301",
		}) do
			assert.is_nil(text:find(leak, 1, true), leak .. " leaked: " .. text)
		end

		assert.are.equal("9f0e1d2c3b4a4958", report.id, "the report's id: the GUID's first 16 hex digits")
		assert.are.equal("hunting_grounds_01", report.circumstance)
		assert.are.same({ type = "havoc", rankPlayed = 12 }, report.mission.gameModeDetails)
		assert.are.equal(7, report.reward_cards[5].level, "an operative's level-up")
		assert.are.equal(22, report.minutes)
		assert.are.same({ xp = 0.1, credits = 0 }, report.modifiers, "the local participant's reward modifiers")
		assert.are.same({
			{ type = "character", gainedXp = 4000, currentLevel = 6 },
			{ type = "account", gainedXp = 4000 },
		}, report.progression)
		assert.are.equal(19200, report.reward_cards[1].rewards[1].reward.xp, "the mastery a weapon earned")
		assert.are.same({
			rewardType = "currency",
			currency = "credits",
			amount = 9300,
			details = { total = 9300, fromCircumstance = 1860 },
		}, report.reward_cards[2].rewards[1])
		assert.are.equal("character", report.reward_cards[2].target)
		assert.are.equal(11, report.reward_cards[4].rewards[1].pointsEarnedFromMission)
	end)

	for _, case in ipairs({
		{ "without a signed-in account", nil, { participant(ACCOUNT, "Own Name", 1) } },
		{ "without the signed-in account's participant", ACCOUNT, { participant(OTHER_ACCOUNT, "Other", 1) } },
		{
			"with two participants for the signed-in account",
			ACCOUNT,
			{
				participant(ACCOUNT, "Own Name", 1),
				participant(ACCOUNT, "Own Name", 1),
			},
		},
	}) do
		it("save nothing " .. case[1], function()
			local report, reason = Reports.build(eor(case[3]), case[2], "1.14.3", MECHANISM)
			assert.is_nil(report)
			assert.is_string(reason)
		end)
	end

	it("take the circumstance only from the mechanism data of the report's own session", function()
		local later = { name = "adventure", session_id = "later", data = { circumstance_name = "darkness_01" } }
		-- The data's own session_id: set on a client only after the report, so it decides nothing.
		local unconnected = { name = "adventure", data = { session_id = SESSION, circumstance_name = "darkness_01" } }
		for _, mechanism in ipairs({ later, unconnected, { name = "adventure", session_id = SESSION }, false }) do
			local report = assert(Reports.build(eor({ participant(ACCOUNT, "Own Name", 1) }), ACCOUNT, "1", mechanism))
			assert.are.same({}, { report.mechanism, report.circumstance, report.side_mission })
		end
	end)

	it("take a report's id only from a random GUID", function()
		assert.are.equal("0a1b2c3d00004000", Reports.report_id(ACCOUNT))
		-- Version 1: the time, then the network card's address.
		assert.is_nil(Reports.report_id("6ba7b810-9dad-11d1-80b4-00c04fd430c8"))
		assert.is_nil(Reports.report_id("0a1b2c3d00004000800000000000000a"))
		assert.is_nil(Reports.report_id(false))
	end)

	it("share the reports not shared yet, as whole lines that fit one batch", function()
		local text = "aaaa\nbbbb\ncccc\ndddd\n"
		assert.are.same({ "bbbb\ncccc", 2, 1 }, { Reports.batch(text, 1, 9) })
		assert.are.same({ "", 0, 0 }, { Reports.batch(text, 4, 9) })
		assert.are.same({ "", 0, 4 }, { Reports.batch(text, 0, 3) }, "a report longer than the limit was taken")
		assert.are.same({ "aaaa", 1, 3 }, { Reports.batch(text, 0, 4) })
		assert.are.equal(4, Reports.count(text))
	end)

	it("read the player's answer only as yes or no", function()
		local state = Reports.parse_state("consent=yes\naccount=me\nshared=3\noffered=5\n")
		assert.are.same({ consent = "yes", account = "me", shared = 3, offered = 5 }, state)
		assert.are.same(state, Reports.parse_state(Reports.format_state(state)))
		assert.are.same({ shared = 0, offered = 0 }, Reports.parse_state(nil))
		assert.are.same({ shared = 0, offered = 0 }, Reports.parse_state("consent=\nshared=x\n"))
		assert.is_nil(Reports.parse_state("consent=maybe").consent, "an unknown answer asks again")
	end)
end)

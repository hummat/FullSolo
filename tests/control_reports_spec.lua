-- Run from the repository root with busted on LuaJIT: busted tests/control_reports_spec.lua.
-- Privacy boundary of FullSoloControl's mission reports: a report keeps what the mission paid the local player
-- and leaves out names, ids, other players and account totals. The fixture follows a recorded online report's
-- shape (GET /gameplay/sessions/<id>/eor, 2026-12-09).
local Reports = dofile("mods/FullSoloControl/scripts/mods/FullSoloControl/reports.lua")

local ACCOUNT = "0a1b2c3d-0000-4000-8000-000000000001"
local CHARACTER = "0a1b2c3d-0000-4000-8000-000000000002"
local OTHER_ACCOUNT = "0a1b2c3d-0000-4000-8000-000000000003"
local OTHER_CHARACTER = "0a1b2c3d-0000-4000-8000-000000000004"

local function participant(account, character, name, archetype, xp)
	return {
		accountId = account,
		characterId = character,
		characterDetails = { id = character, name = name, archetype = archetype, prison_number = "1234-5678" },
		progression = {
			{ id = character, type = "character", startXp = 8115, currentXp = 8115 + xp, currentLevel = 6 },
			{ id = account, type = "account", startXp = 1279235, currentXp = 1279235 + xp, currentLevel = 18 },
		},
		rewardCards = {
			{ kind = "xp", rewards = { { rewardType = "xp", source = "salary", amount = xp } } },
			{
				kind = "track",
				target = "account",
				rewards = {
					{
						rewardType = "track",
						trackId = "0a1b2c3d-0000-4000-8000-0000000000aa",
						trackType = "mastery",
						trackDetails = { mastery = "bespoke_shotgun_p2", slot = "slot_primary" },
						current = { xp = 38901, tier = 4 },
						reward = { xp = 19200 },
					},
				},
			},
			{
				kind = "salary",
				rewards = {
					{
						rewardType = "currency",
						currency = "credits",
						amount = 9300,
						details = { txnId = 2166, total = 9300, fromCircumstance = 1860 },
					},
				},
			},
			{
				kind = "weaponDrop",
				rewards = {
					{
						rewardType = "gear",
						gearId = "0a1b2c3d-0000-4000-8000-0000000000bb",
						masterId = "content/items/weapons/player/ranged/shotgun_p2_m3",
						overrides = {
							rarity = 3,
							itemLevel = 186,
							perks = { { id = "content/items/perks/ranged_common/wield_increase_stamina", rarity = 1 } },
						},
					},
				},
			},
		},
		sessionStatistics = { { typePath = "team_kills", sessionValue = { none = 1472 } } },
	}
end

local function eor()
	return {
		sessionId = "0a1b2c3d-0000-4000-8000-0000000000cc",
		serverDetails = { properties = { ip = "203.0.113.7", aws_instance_id = "i-0123456789abcdef0" } },
		mission = {
			missionName = "spillway",
			challenge = 3,
			resistance = 3,
			win = true,
			appliedEvent = "story_spillway_03",
			startTime = "1796843252199",
			rewardModifiers = {
				[OTHER_ACCOUNT] = { xp = 0, credits = 0 },
				[ACCOUNT] = { xp = 0.1, credits = 0 },
			},
		},
		team = {
			participants = {
				participant(OTHER_ACCOUNT, OTHER_CHARACTER, "Teammate Name", "zealot", 999),
				participant(ACCOUNT, CHARACTER, "Own Name", "broker", 4000),
			},
		},
	}
end

-- Every key and value of a table as text, keys sorted, so a search covers the whole report.
local function dump(value)
	if type(value) ~= "table" then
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
		parts[#parts + 1] = tostring(key) .. "=" .. dump(value[key])
	end
	return "{" .. table.concat(parts, ",") .. "}"
end

describe("mission reports", function()
	it("keep what the mission paid the local player and nothing that identifies anyone", function()
		local report = assert(Reports.build(eor(), ACCOUNT, "1.14.3-b1234567", os.date))
		local text = dump(report)

		assert.are.equal("2026-12-09", report.day, "startTime becomes the UTC day")
		assert.are.equal(2, report.team_size)
		assert.are.equal("broker", report.archetype, "the signed-in account's participant, not the first one")
		assert.are.same({ xp = 0.1, credits = 0 }, report.modifiers, "the local participant's reward modifiers")
		assert.are.equal(4000, report.progression[1].gainedXp)
		assert.are.equal(19200, report.reward_cards[2].rewards[1].reward.xp, "the mastery a weapon earned")
		assert.are.equal(9300, report.reward_cards[3].rewards[1].amount)
		local drop = report.reward_cards[4].rewards[1]
		assert.are.equal("content/items/weapons/player/ranged/shotgun_p2_m3", drop.masterId, "item templates stay")
		assert.are.equal("content/items/perks/ranged_common/wield_increase_stamina", drop.overrides.perks[1].id)
		assert.are.equal("spillway", report.mission.missionName)

		assert.is_nil(text:find("%x%x%x%x%x%x%x%x%-%x%x%x%x%-"), "no ids: " .. text)
		for _, leak in ipairs({
			"Own Name",
			"Teammate Name",
			"zealot",
			"1234-5678",
			"203.0.113.7",
			"1796843252199",
			"1279235",
			"1283235",
			"38901",
			"2166",
		}) do
			assert.is_nil(text:find(leak, 1, true), leak .. " leaked: " .. text)
		end

		local missing, reason = Reports.build(eor(), "0a1b2c3d-0000-4000-8000-0000000000dd", "1.14.3", os.date)
		assert.is_nil(missing)
		assert.is_truthy(reason:find("no participant"), "a report without the signed-in account saves nothing")
	end)

	it("share the reports not shared yet, as whole lines that fit one issue", function()
		local text = "aaaa\nbbbb\ncccc\ndddd\n"
		assert.are.same({ "bbbb\ncccc", 2, 1 }, { Reports.batch(text, 1, 9) })
		assert.are.same({ "", 0, 0 }, { Reports.batch(text, 4, 9) })
		assert.are.same({ "aaaa", 1, 3 }, { Reports.batch(text, 0, 2) }, "a report longer than the limit goes alone")
		assert.are.equal(4, Reports.count(text))
	end)

	it("read the player's answer only as yes or no", function()
		local state = Reports.parse_state("consent=yes\nshared=3\noffered=5\n")
		assert.are.same({ consent = "yes", shared = 3, offered = 5 }, state)
		assert.are.same(state, Reports.parse_state(Reports.format_state(state)))
		assert.are.same({ shared = 0, offered = 0 }, Reports.parse_state(nil))
		assert.are.same({ shared = 0, offered = 0 }, Reports.parse_state("consent=\nshared=x\n"))
		assert.is_nil(Reports.parse_state("consent=maybe").consent, "an unknown answer asks again")
	end)
end)

-- Run from the repository root with busted on LuaJIT: busted tests/offline_havoc_spec.lua.
-- Issue #12: Havoc offline through havoc.lua, the router and the local save: the terminal's requests, the
-- order's activation, FullSolo's rank rule at the mission end, the saved state across a restart, the
-- Havoc requests that stay denied, and (issue #34) the weekly reward of an ended week. Only synthetic data; no
-- account exports or original transport are opened.
dofile("tests/dml.lua")
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local Havoc = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/havoc.lua")

describe("offline havoc", function()
	-- Shared across the sections below, which run in file order over one save.
	local store, router, order, mission, current, started, saved_order

	it("names ISO weeks and parses data strings", function()
		-- The ISO weeks the captured havocStatus names: Monday 00:00 UTC to the next Monday.
		local week, start_s, end_s = Havoc.week(1777852800 * 1000 + 3600000)
		assert.is_true(
			week == "2026W19" and start_s == 1777852800 and end_s == 1777852800 + 604800,
			"week of a May Monday"
		)
		week, start_s = Havoc.week(1609459200 * 1000)
		assert.is_true(week == "2020W53" and start_s == 1609113600, "week across the new year")
		assert.is_true(
			Havoc.parse("map_a;3;default;mixed;one:two;7.1;3;3").circumstances[2] == "two"
				and not Havoc.parse("map_a;3;default;mixed;;7.1;3;3")
				and not Havoc.parse("map_a;3;default"),
			"data string parsing"
		)
	end)

	-- Game settings: two Havoc maps; circumstance templates with ui, one without (never flagged).
	local game_tables = {
		["scripts/settings/mission/mission_templates"] = {
			map_a = { mission_brief_vo = { vo_profile = "pilot_a" } },
			map_b = {},
		},
		["scripts/settings/circumstance/circumstance_templates"] = {
			mutator_havoc_tougher_skin = { ui = { display_name = "x" } },
			mutator_increased_difficulty = {},
		},
	}
	local function game_require(path)
		return assert(game_tables[path], path)
	end
	-- The game's generator writes the rank's challenge and resistance (utilities/havoc.lua:116-132); the
	-- stand-in picks the map by rank.
	local function generate(rank)
		local challenge = rank <= 10 and 3 or 4
		return string.format(
			"%s;%d;default;mixed;mutator_havoc_tougher_skin:mutator_increased_difficulty;7.1;%d;%d",
			rank % 2 == 1 and "map_a" or "map_b",
			rank,
			challenge,
			challenge
		)
	end
	local ids = 0
	local function new_id()
		ids = ids + 1
		return string.format("00000000-0000-4000-8000-%012d", 100 + ids)
	end
	local now = 1777852800 * 1000 + 3600000
	local settings = {
		minPrivateParticipants = 2,
		rankSystem = {
			charges = 3,
			maxRank = 40,
			startingRank = 1,
			startingRankAuric = 16,
			basePromotionRate = 1,
			baseDemotionRate = 1,
			gapBasedPromotionRateMultiplier = {
				{ minGap = 0, maxGap = 5, rateMultiplier = 1 },
				{ minGap = 6, maxGap = 9, rateMultiplier = 2 },
				{ minGap = 10, maxGap = 100, rateMultiplier = 3 },
			},
		},
	}
	local havoc = assert(Havoc.new(game_require, settings, generate, function()
		return now
	end, new_id))

	it("refuses a rank system without ranks", function()
		assert.is_true(Havoc.new(game_require, { rankSystem = { charges = 3 } }, generate, function()
			return now
		end, new_id) == nil, "rank system without ranks accepted")
	end)

	it("promotes faster far below the highest rank and holds the rank bounds", function()
		-- The gap rule: an order far below the highest rank won promotes faster; the top rank holds.
		local function order_state(rank, highest, charges)
			return {
				order = { id = new_id(), rank = rank, charges = charges or 2, data = generate(rank) },
				mission = { id = new_id(), start = "1" },
				highest = highest,
				week = "2026W19",
				week_rank = 0,
			}
		end
		local saved = order_state(5, 12)
		assert.is_true(havoc.finish(saved, saved.mission.id, true).order.rank == 7, "gap 7 promotes by two")
		saved = order_state(4, 20)
		assert.is_true(havoc.finish(saved, saved.mission.id, true).order.rank == 7, "gap 16 promotes by three")
		saved = order_state(40, 40)
		assert.is_true(havoc.finish(saved, saved.mission.id, true).order.rank == 40, "promotion above maxRank")
		saved = order_state(1, 0, 0)
		assert.is_true(havoc.finish(saved, saved.mission.id, false).order.rank == 1, "demotion below startingRank")
	end)

	it("seeds the first order from the captured online state", function()
		-- Seeding from the captured online state (Havoc.seed). The captured shape: no order, a summary without a
		-- current order, and a past week whose status names the order rank held then.
		local system = havoc.system
		local past = {
			havocStatus = {
				id = "2026W10",
				start = "1772409600",
				["end"] = "1773014400",
				rank = 11,
				isActive = false,
				isRewarded = false,
			},
			havocStats = { rank = { week = 10, allTime = 14 } },
			rewards = { { type = "credits", amount = 1 } },
		}
		local seed = Havoc.seed(
			{ orders = { orders = {} }, summary = { cadenceStatus = { active = true } }, latest = past },
			system
		)
		assert.is_true(
			seed.rank == 11
				and seed.charges == 3
				and seed.highest == 14
				and seed.week == "2026W10"
				and seed.week_rank == 10
				and seed.source == "latest week",
			"latest week not seeded"
		)
		seed = Havoc.seed({
			orders = { orders = { { charges = 2, data = { rank = 6 } }, { charges = 1, data = { rank = 9 } } } },
			summary = { currentOrder = { rank = "7" }, highestRank = "20" },
			latest = past,
		}, system)
		assert.is_true(
			seed.rank == 9 and seed.charges == 1 and seed.highest == 20 and seed.source == "order",
			"highest captured order not seeded"
		)
		seed = Havoc.seed({ orders = { orders = { { charges = 0, data = { rank = 9 } } } } }, system)
		assert.is_true(seed.rank == 9 and seed.charges == 3, "captured order without charges not given a full set")
		assert.is_true(
			Havoc.seed({ summary = { currentOrder = { rank = "7" } }, latest = past }, system).rank == 7,
			"summary's current order not seeded"
		)
		seed = Havoc.seed({
			latest = { havocStatus = { id = "x", rank = 99 }, havocStats = { rank = { week = -1, allTime = "a" } } },
			orders = "x",
			summary = { currentOrder = { rank = 0 } },
		}, system)
		assert.is_true(
			seed.rank == 1 and seed.highest == 0 and seed.week == nil and seed.source == "startingRank",
			"malformed capture seeded"
		)
		assert.is_true(Havoc.seed(nil, system).source == "startingRank", "missing capture not seeded at startingRank")
		-- The first order: the seeded rank and highest; the week's best only in its own week.
		local this_week =
			{ havocStatus = { id = "2026W19", rank = 11 }, havocStats = { rank = { week = 10, allTime = 14 } } }
		local seeded = assert(Havoc.new(game_require, settings, generate, function()
			return now
		end, new_id, { status = this_week }))
		assert.is_true(
			seeded.status(nil).havocStatus.rank == 11
				and seeded.status(nil).havocStats.rank.allTime == 14
				and seeded.status(nil).havocStats.rank.week == 10,
			"seed not served before the first order"
		)
		local seeded_state = assert(seeded.start())
		assert.is_true(
			seeded_state.order.rank == 11
				and seeded_state.order.charges == 3
				and seeded_state.highest == 14
				and seeded_state.week == "2026W19"
				and seeded_state.week_rank == 10
				and seeded.check(seeded_state) == nil,
			"seeded first order wrong"
		)
		seeded_state = assert(assert(Havoc.new(game_require, settings, generate, function()
			return now
		end, new_id, { latest = past })).start())
		assert.is_true(
			seeded_state.order.rank == 11 and seeded_state.highest == 14 and seeded_state.week_rank == 0,
			"past week's best carried into this week"
		)
	end)

	-- Router and save as offline_missions_spec.lua builds them, for an account the capture shows Havoc unlocked.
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
	local function decode(bytes)
		local chunk = assert(loadstring("return " .. bytes))
		setfenv(chunk, {})
		return chunk()
	end
	local Promise = {
		resolved = function(value)
			return { state = "fulfilled", value = value }
		end,
		rejected = function(value)
			return { state = "rejected", value = value }
		end,
	}
	local account_id, veteran_id = "00000000-0000-0000-0000-000000000001", "00000000-0000-0000-0000-000000000002"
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
	local core = {
		selected_character = veteran_id,
		has_created_first_character = true,
		has_completed_onboarding = true,
		havoc_unlock_status = 2,
	}
	data.account_core = { data = { { typePath = { "core" }, value = core } } }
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
				currentLevel = 30,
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
		"character_narrative." .. veteran_id,
		"/data/" .. account_id .. "/characters/" .. veteran_id .. "/narrative",
		{ data = {} }
	)
	entry(
		"gear_page_a",
		"/v2/data/" .. account_id .. "/account/gear?limit=500",
		{ _embedded = { items = {} }, _links = {} }
	)
	data.havoc_settings = settings
	-- The operative's captured wallets (wallet.lua:14-27), which the weekly reward credits. Synthetic amounts.
	local wallets_path = "/data/" .. account_id .. "/wallets?characterId=" .. veteran_id .. "&types=a"
	local wallet_start = { credits = 1000, plasteel = 20, diamantine = 30 }
	entry("character_wallets." .. veteran_id, wallets_path, {
		wallets = {
			{
				balance = { type = "credits", amount = wallet_start.credits },
				lastTransactionId = 5,
				owner = veteran_id,
			},
			{ balance = { type = "plasteel", amount = wallet_start.plasteel }, owner = veteran_id },
			{ balance = { type = "diamantine", amount = wallet_start.diamantine }, owner = veteran_id },
		},
	})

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
	local function open()
		local opened = assert(
			Save.open(
				mock_io,
				{ encode = encode, decode = decode },
				dir,
				{ capture_sha256 = manifest.capture_sha256, account_sub = account_id },
				function(state)
					return Router.validate_state(data, state, nil, havoc)
				end,
				log
			)
		)
		return opened,
			assert(Router.new(data, manifest, Promise, log, caller_state, opened, nil, nil, nil, nil, nil, havoc))
	end
	local prefix = "/data/" .. account_id .. "/"
	local function call(method, rest, body)
		return router:title_request(prefix .. rest, { method = method, body = body })
	end
	local function get(rest)
		local result = call("GET", rest)
		return result.state == "fulfilled" and result.value.body or nil
	end

	it("gives a locked account no Havoc answer", function()
		store, router = open()
		-- A locked account (havoc_unlock_status below "unlocked") gets no Havoc answer at all.
		core.havoc_unlock_status = 1
		assert.is_true(
			not get("havoc/eligible") and not get("orders/type/havoc") and store.state.havoc == nil,
			"locked account served"
		)
		core.havoc_unlock_status = 2
	end)

	it("serves eligibility and the week's status before the first order", function()
		-- Before the first order: eligible, the current week's status at startingRank, no ongoing mission.
		assert.is_true(get("havoc/eligible").eligible == true, "eligible not served")
		local latest = get("havoc/latest")
		assert.is_true(
			latest
				and latest.havocStatus.id == "2026W19"
				and latest.havocStatus.rank == 1
				and latest.havocStatus.isActive
				and not latest.havocStatus.isRewarded
				and latest.havocStats.rank.allTime == 0
				and #latest.rewards == 0,
			"latest before an order"
		)
		assert.is_true(
			#get("account/missions").missions == 0 and get("havoc/summary").cadenceStatus.active == true,
			"missions or summary"
		)
		assert.is_true(store.state.havoc == nil, "a read before the orders created state")
	end)

	it("creates the first order at startingRank with every charge", function()
		-- The first order: startingRank, every charge, the map as template id, flags for circumstances with ui only.
		local orders = get("orders/type/havoc").orders
		order = orders and orders[1]
		assert.is_true(
			order
				and #orders == 1
				and order.data.rank == 1
				and order.charges == 3
				and order.blueprint.template.id == "map_a",
			"first order"
		)
		assert.is_true(
			order
				and order.blueprint.flags["havoc-circ-mutator_havoc_tougher_skin"]
				and not order.blueprint.flags["havoc-circ-mutator_increased_difficulty"]
				and order.blueprint.flags["havoc-rank-1"],
			"order flags"
		)
		assert.is_true(store.state.havoc and get("orders/type/havoc").orders[1].id == order.id, "order not kept")
		assert.is_true(
			get("havoc/status/2026W19").havocStatus.id == "2026W19" and get("orders/" .. order.id).order.id == order.id,
			"week status or order by id"
		)
	end)

	it("spends a charge on activation and reports the ongoing mission", function()
		-- Activation spends a charge and lists the mission; a second activation reports the ongoing mission.
		local activated = call("POST", "orders/" .. order.id .. "/activate", { participants = { {} } })
		mission = activated.state == "fulfilled" and activated.value.body.mission
		assert.is_true(
			mission
				and get("orders/type/havoc").orders[1].charges == 2
				and get("account/missions").missions[1].id == mission.id,
			"activation"
		)
		local again = call("POST", "orders/" .. order.id .. "/activate", {})
		assert.is_true(
			again.state == "rejected"
				and again.value.code == 400
				and again.value.description:find("already_has_ongoing_mission", 1, true) ~= nil,
			"second activation"
		)
	end)

	it("gives the activated mission its context", function()
		-- The activated mission's context, as mechanism_adventure.lua reads it on a local host.
		local context = router.havoc_mission(mission.id)
		assert.is_true(
			context
				and context.mission_name == "map_a"
				and context.challenge == 3
				and context.resistance == 3
				and context.havoc_data == store.state.havoc.order.data
				and context.circumstance_name == "default"
				and context.mission_giver_vo_override == "pilot_a",
			"mission context"
		)
		assert.is_true(router.havoc_mission(order.id) == nil, "context for an id that is no activated mission")
	end)

	it("promotes on a win with a new order, once", function()
		-- A win promotes with a new order and every charge; repeating the end changes nothing.
		assert.is_true(router.havoc_complete(mission.id, "won") == true, "win not saved")
		local promoted = get("orders/type/havoc").orders[1]
		assert.is_true(
			promoted.data.rank == 2
				and promoted.charges == 3
				and promoted.id ~= order.id
				and #get("account/missions").missions == 0,
			"promotion"
		)
		assert.is_true(
			router.havoc_complete(mission.id, "won") == nil and get("orders/type/havoc").orders[1].id == promoted.id,
			"repeated end"
		)
		local latest = get("havoc/latest")
		assert.is_true(
			latest.havocStats.rank.week == 1 and latest.havocStats.rank.allTime == 1 and latest.havocStatus.rank == 2,
			"ranks won"
		)
	end)

	it("demotes to a new order after three losses", function()
		-- Three losses spend every charge; the last demotes to a new order.
		for attempt = 1, 3 do
			local held = get("orders/type/havoc").orders[1]
			local lost = call("POST", "orders/" .. held.id .. "/activate", {}).value.body.mission
			router.havoc_complete(lost.id, "lost")
			local after = get("orders/type/havoc").orders[1]
			if attempt < 3 then
				assert.is_true(
					after.id == held.id and after.charges == 3 - attempt and after.data.rank == 2,
					"loss " .. attempt
				)
			else
				assert.is_true(
					after.id ~= held.id and after.charges == 3 and after.data.rank == 1,
					"demotion after the last charge"
				)
			end
		end
	end)

	it("keeps a cancelled mission's charge spent and demotes on revoke", function()
		-- Cancelling the mission keeps its charge spent; revoking the order demotes (startingRank holds).
		current = get("orders/type/havoc").orders[1]
		started = call("POST", "orders/" .. current.id .. "/activate", {}).value.body.mission
		assert.is_true(
			call("DELETE", "havoc/orders/" .. current.id).state == "rejected",
			"order revoked while its mission runs"
		)
		assert.is_true(
			call("DELETE", "account/missions/" .. started.id).state == "fulfilled"
				and #get("account/missions").missions == 0
				and get("orders/" .. current.id).order.charges == 2,
			"cancel"
		)
		assert.is_true(call("DELETE", "havoc/orders/" .. current.id).state == "fulfilled", "revoke")
		local renewed = get("orders/type/havoc").orders[1]
		assert.is_true(
			renewed.id ~= current.id and renewed.data.rank == 1 and renewed.charges == 3,
			"order after revoke"
		)
		saved_order = renewed.id
	end)

	it("serves the same order after a restart", function()
		-- The state survives a restart: the same order is served by a router over the reopened save.
		store, router = open()
		assert.is_true(
			get("orders/type/havoc").orders[1].id == saved_order and get("havoc/latest").havocStats.rank.allTime == 1,
			"state lost across a restart"
		)
	end)

	it("denies requests FullSolo cannot answer without changing the order", function()
		-- Requests FullSolo cannot answer stay denied: synchronize, history, another week, personal mission reads,
		-- other order types, unknown orders and missions.
		local denied = {
			{ "GET", "havoc/status/2026W19/history?limit=2" },
			{ "GET", "havoc/status/2026W18" },
			{ "GET", "account/missions/" .. started.id },
			{ "GET", "orders/type/other" },
			{ "GET", "orders/" .. current.id },
			{ "DELETE", "havoc/orders/" .. current.id },
			{ "DELETE", "account/missions/" .. started.id },
			{ "POST", "orders/" .. current.id .. "/activate" },
		}
		for _, request in ipairs(denied) do
			assert.is_true(
				call(request[1], request[2], {}).state == "rejected",
				"served " .. request[1] .. " " .. request[2]
			)
		end
		assert.is_true(get("orders/type/havoc").orders[1].id == saved_order, "a denied request changed the order")
	end)

	it("refuses saved state the rank system rejects, and Havoc without havoc.lua", function()
		-- Saved state the rank system rejects, and a save holding Havoc without havoc.lua.
		local function tampered(change)
			local copy = decode(encode(store.state))
			change(copy.havoc)
			return Router.validate_state(data, copy, nil, havoc)
		end
		assert.is_true(Router.validate_state(data, store.state, nil, havoc), "saved state refused")
		assert.is_true(not tampered(function(h)
			h.order.rank = 41
			h.order.data = generate(41)
		end), "rank above maxRank accepted")
		assert.is_true(not tampered(function(h)
			h.order.rank = 2
		end), "rank unlike its data accepted")
		assert.is_true(not tampered(function(h)
			h.order.charges = 4
		end), "charges above the settings accepted")
		assert.is_true(not tampered(function(h)
			h.week_rank = h.highest + 1
		end), "week rank above the highest accepted")
		assert.is_true(not tampered(function(h)
			h.ended = { week = h.week, rank = 1, paid = false }
		end), "ended week not before the saved week accepted")
		assert.is_true(not tampered(function(h)
			h.ended = { week = "2026W18", rank = h.highest + 1, paid = false }
		end), "ended week rank above the highest accepted")
		assert.is_true(not Router.validate_state(data, store.state, nil, nil), "Havoc save accepted without havoc.lua")

		-- Without havoc.lua's object every Havoc request is denied.
		local bare = assert(Router.new(data, manifest, Promise, log, caller_state, store, nil, nil, nil, nil, nil, nil))
		assert.is_true(
			bare:title_request(prefix .. "havoc/eligible", { method = "GET" }).state == "rejected",
			"Havoc served without havoc.lua"
		)
	end)

	-- Issue #34: FullSolo's weekly reward, fitted to the one recorded payout (week rank 10).
	local week_s = 604800
	local function wallet()
		local body = router:title_request(wallets_path, { method = "GET" }).value.body
		local amounts = {}
		for _, entry_wallet in ipairs(body.wallets) do
			amounts[entry_wallet.balance.type] = entry_wallet.balance.amount
		end
		return amounts
	end
	local function same(rewards, credits, plasteel, diamantine)
		return #rewards == 3
			and rewards[1].type == "credits"
			and rewards[1].amount == credits
			and rewards[2].type == "plasteel"
			and rewards[2].amount == plasteel
			and rewards[3].type == "diamantine"
			and rewards[3].amount == diamantine
	end

	it("scales the weekly reward linearly in the week rank", function()
		assert.is_true(same(Havoc.week_rewards(10), 11400, 3800, 1450), "recorded payout not reproduced")
		assert.is_true(same(Havoc.week_rewards(1), 1140, 380, 145), "rank 1 not a tenth of the recorded payout")
		assert.is_true(same(Havoc.week_rewards(3), 3420, 1140, 435), "rank 3 not linear")
		assert.is_true(#Havoc.week_rewards(0) == 0, "a week without a rank pays")
		assert.is_true(select(1, Havoc.week_bounds("2026W19")) == 1777852800, "week bounds unlike Havoc.week")
		assert.is_true(select(1, Havoc.week_bounds("2021W01")) == 1609718400, "week bounds across the new year")
	end)

	it("serves last week's rank ended and unpaid, and pays it once", function()
		-- Last week reached rank 10; the clock moves into the next week.
		assert.is_true(
			store:commit(function(draft)
				draft.havoc.highest, draft.havoc.week_rank = 14, 10
			end),
			"fixture state refused"
		)
		now = now + week_s * 1000
		local latest = get("havoc/latest")
		assert.is_true(
			latest
				and latest.havocStatus.id == "2026W19"
				and latest.havocStatus.isActive == false
				and latest.havocStatus.isRewarded == false
				and tonumber(latest.havocStatus["end"]) == 1777852800 + week_s
				and tonumber(latest.havocStatus["end"]) <= now / 1000
				and latest.havocStats.rank.week == 10
				and latest.havocStats.rank.allTime == 14
				and same(latest.rewards, 11400, 3800, 1450),
			"latest not the ended, unpaid week"
		)
		local status = get("havoc/status/2026W19")
		assert.is_true(
			status and status.havocStatus.isRewarded == false and status.havocStats.rank.week == 10,
			"ended week's status"
		)
		local this_week = get("havoc/status/2026W20")
		assert.is_true(
			this_week and this_week.havocStatus.isActive and this_week.havocStats.rank.week == 0,
			"current week's status"
		)

		local claim = call("PUT", "havoc/synchronize")
		assert.is_true(
			claim.state == "fulfilled"
				and claim.value.body.highestRank == 14
				and same(claim.value.body.rewards, 11400, 3800, 1450),
			"claim did not pay the recorded payout"
		)
		latest = get("havoc/latest")
		assert.is_true(
			latest.havocStatus.id == "2026W20" and latest.havocStatus.isActive and #latest.rewards == 0,
			"latest after the claim not the current week"
		)
		assert.is_true(get("havoc/status/2026W19").havocStatus.isRewarded == true, "ended week not rewarded")

		-- The wallet holds the payout after a restart, and a second claim pays nothing.
		store, router = open()
		local paid = wallet()
		assert.is_true(
			paid.credits == wallet_start.credits + 11400
				and paid.plasteel == wallet_start.plasteel + 3800
				and paid.diamantine == wallet_start.diamantine + 1450,
			"wallet lost the payout"
		)
		local again = call("PUT", "havoc/synchronize")
		local after = wallet()
		assert.is_true(
			again.state == "fulfilled"
				and #again.value.body.rewards == 0
				and after.credits == paid.credits
				and after.plasteel == paid.plasteel
				and after.diamantine == paid.diamantine,
			"second claim paid"
		)
	end)

	it("pays nothing for a week without a rank", function()
		-- 2026W20 reached no rank; the clock moves into 2026W21.
		now = now + week_s * 1000
		local before = wallet()
		local latest = get("havoc/latest")
		assert.is_true(latest.havocStatus.id == "2026W21" and latest.havocStatus.isActive, "unranked week served ended")
		local claim = call("PUT", "havoc/synchronize")
		local after = wallet()
		assert.is_true(
			claim.state == "fulfilled" and #claim.value.body.rewards == 0 and after.credits == before.credits,
			"a week without a rank paid"
		)
	end)

	it("keeps an unpaid week across a win in the next week and pays its rank", function()
		-- 2026W21 reaches rank 3 with a win; the next week's win must not drop it before the claim.
		local held = get("orders/type/havoc").orders[1]
		local won = call("POST", "orders/" .. held.id .. "/activate", {}).value.body.mission
		assert.is_true(
			store:commit(function(draft)
				draft.havoc.week, draft.havoc.week_rank = "2026W21", 3
			end),
			"fixture state refused"
		)
		now = now + week_s * 1000
		assert.is_true(router.havoc_complete(won.id, "won") == true, "win not saved")
		local saved = store.state.havoc
		assert.is_true(
			saved.week == "2026W22"
				and saved.ended.week == "2026W21"
				and saved.ended.rank == 3
				and saved.ended.paid == false,
			"ended week dropped by the win"
		)
		local before = wallet()
		local claim = call("PUT", "havoc/synchronize")
		assert.is_true(
			claim.state == "fulfilled" and same(claim.value.body.rewards, 3420, 1140, 435),
			"rank 3 not paid linearly"
		)
		assert.is_true(wallet().credits == before.credits + 3420, "rank 3 payout not credited")
		now = 1777852800 * 1000 + 3600000
	end)

	it("logs no identities", function()
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true)
					and not line:find(veteran_id, 1, true)
					and not line:find(saved_order, 1, true),
				"identity leaked into log"
			)
		end
	end)
end)

-- Havoc offline (issue #12). Darktide 53cc427f: the hub's Havoc terminal opens havoc_background_view
-- (interaction_templates.lua:75-83) for operatives of level 30 (view_interaction.lua:9-11;
-- player_progression_unlocks.lua:13). The view reads GET latest, status/<week>, orders/type/havoc, summary
-- and account/missions (havoc_background_view.lua:264-423; backend/havoc.lua:7-184; backend/orders.lua:21-117),
-- the play view activates the order (POST orders/<id>/activate, havoc_play_view.lua:495-532) and hands the
-- mission id to the party's matchmaking (party_immaterium_manager.lua:1275-1293; early.lua hosts it locally).
-- The mission itself needs only the havoc data string the game's own generator writes
-- (utilities/havoc.lua:16-135), read on a local host from the mechanism context (mechanism_adventure.lua:81-83).
-- The server's order, rank and reward rules are unknown. FullSolo's rules below read the captured
-- settings' rankSystem (charges, maxRank, startingRank, base rates, gap multipliers; backend/havoc.lua:207-249)
-- and the one recorded weekly payout (Havoc.WEEK_REWARD), and say where they are FullSolo's own. The weekly
-- reward follows havoc_background_view.lua:270-322 (issue #34). Pure Lua: game settings are read through the
-- `require` given to Havoc.new, the data string comes from the `generate` given to it.
local Havoc = {}

local MISSION_TEMPLATES = "scripts/settings/mission/mission_templates"
local CIRCUMSTANCE_TEMPLATES = "scripts/settings/circumstance/circumstance_templates"
local UUID = "^"
	.. string.rep("%x", 8)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 12)
	.. "$"
-- havoc_service.lua:142,162,195-198: the account's core data stores the index into
-- HAVOC_UNLOCK_STATUS {"locked", "awaiting_maelstrom_completion", "unlocked"} minus one.
Havoc.UNLOCKED = 2
local WEEK_S = 604800

local function copy(value)
	if type(value) ~= "table" then
		return value
	end
	local result = {}
	for key, item in pairs(value) do
		result[key] = copy(item)
	end
	return result
end

local function whole(value, min, max)
	return type(value) == "number" and value == math.floor(value) and value >= min and (not max or value <= max)
end

-- Proleptic Gregorian date of a day count since 1970-01-01, and back (H. Hinnant's civil algorithms).
local function civil(days)
	local z = days + 719468
	local era = math.floor(z / 146097)
	local doe = z - era * 146097
	local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
	local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
	local mp = math.floor((5 * doy + 2) / 153)
	local month = mp < 10 and mp + 3 or mp - 9
	return yoe + era * 400 + (month <= 2 and 1 or 0)
end
local function days_from_civil(year)
	-- 1 January of `year`.
	local y = year - 1
	local era = math.floor(y / 400)
	local yoe = y - era * 400
	local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + 306
	return era * 146097 + doe - 719468
end

-- The ISO week holding `now_ms` as the captured havocStatus names it ("<year>W<week>", start and end in
-- seconds on Monday 00:00 UTC, end = start + one week; the one captured status had exactly this form).
-- FullSolo's Havoc cadence is that week.
function Havoc.week(now_ms)
	local days = math.floor(now_ms / 86400000)
	-- 1970-01-01 was a Thursday.
	local monday = days - (days + 3) % 7
	local thursday = monday + 3
	local year = civil(thursday)
	local week = math.floor((thursday - days_from_civil(year)) / 7) + 1
	return string.format("%dW%02d", year, week), monday * 86400, monday * 86400 + WEEK_S
end

-- Start and end in seconds of the ISO week a Havoc.week id names, its inverse. 4 January lies in week 1.
function Havoc.week_bounds(id)
	local year, week = id:match("^(%d%d%d%d)W(%d%d)$")
	local january_4 = days_from_civil(tonumber(year)) + 3
	local monday = january_4 - (january_4 + 3) % 7 + (tonumber(week) - 1) * 7
	return monday * 86400, monday * 86400 + WEEK_S
end

-- FullSolo's weekly Havoc reward (issue #34). The reward view shows the payout against the ended week's
-- havocStats.rank.week (havoc_background_view.lua:276-301), so the payout follows that rank. One online
-- record holds a payout: GET havoc/latest for an ended, unrewarded week with week rank 10 (all-time rank
-- 14, order rank 11) listed these amounts (local/data-havoc/63fbf55a6c5c/havoc_latest.json). No record holds
-- a claim or another rank, so the server's rule is unknown. FullSolo pays each currency linearly in the
-- week rank through that one payout, rounded down; a refit from more records changes only this table.
Havoc.WEEK_REWARD = {
	rank = 10,
	rewards = {
		{ type = "credits", amount = 11400 },
		{ type = "plasteel", amount = 3800 },
		{ type = "diamantine", amount = 1450 },
	},
}

-- The payout of a week ended at week rank `rank` under Havoc.WEEK_REWARD: { { type, amount } } in the
-- recorded order, empty below rank 1.
function Havoc.week_rewards(rank)
	local rewards = {}
	if not whole(rank, 1) then
		return rewards
	end
	for _, reward in ipairs(Havoc.WEEK_REWARD.rewards) do
		rewards[#rewards + 1] =
			{ type = reward.type, amount = math.floor(reward.amount * rank / Havoc.WEEK_REWARD.rank) }
	end
	return rewards
end

-- The fields of a havoc data string as Havoc.parse_data reads them (utilities/havoc.lua:137-193): mission;
-- rank; theme; faction; circumstances joined by ":"; modifiers; challenge; resistance. The generator never
-- writes an empty field (:60-114; havoc_modifier_config.lua has modifiers for every rank). Nil when malformed.
function Havoc.parse(data)
	if type(data) ~= "string" then
		return nil
	end
	local fields = {}
	for field in (data .. ";"):gmatch("([^;]*);") do
		fields[#fields + 1] = field
	end
	if #fields ~= 8 then
		return nil
	end
	for _, field in ipairs(fields) do
		if field == "" then
			return nil
		end
	end
	local rank, challenge, resistance = tonumber(fields[2]), tonumber(fields[7]), tonumber(fields[8])
	if not (fields[1]:match("^[%w_]+$") and whole(rank, 1) and whole(challenge, 1, 5) and whole(resistance, 1, 5)) then
		return nil
	end
	local circumstances = {}
	for name in fields[5]:gmatch("[^:]+") do
		circumstances[#circumstances + 1] = name
	end
	return {
		mission = fields[1],
		rank = rank,
		theme = fields[3],
		faction = fields[4],
		circumstances = circumstances,
		challenge = challenge,
		resistance = resistance,
	}
end

-- The captured settings' rank system, or nil and a reason.
function Havoc.rank_system(settings)
	local system = type(settings) == "table" and settings.rankSystem
	if type(system) ~= "table" then
		return nil, "no rank system"
	end
	if
		not (
			whole(system.maxRank, 1)
			and whole(system.charges, 1)
			and whole(system.startingRank, 1, system.maxRank)
			and whole(system.basePromotionRate, 0)
			and whole(system.baseDemotionRate, 0)
		)
	then
		return nil, "rank system invalid"
	end
	local gaps = {}
	local listed = system.gapBasedPromotionRateMultiplier
	for _, entry in ipairs(type(listed) == "table" and listed or {}) do
		if
			type(entry) ~= "table"
			or not (whole(entry.minGap, 0) and whole(entry.maxGap, 0) and whole(entry.rateMultiplier, 1))
		then
			return nil, "gap multiplier invalid"
		end
		gaps[#gaps + 1] = { min = entry.minGap, max = entry.maxGap, rate = entry.rateMultiplier }
	end
	return {
		max_rank = system.maxRank,
		charges = system.charges,
		starting_rank = system.startingRank,
		promotion = system.basePromotionRate,
		demotion = system.baseDemotionRate,
		gaps = gaps,
	}
end

-- The account's online Havoc state as the capture holds it: the bodies of GET orders/type/havoc, summary,
-- latest and status/<week> (tools/extract_local_data.py havoc_orders, havoc_summary, havoc_latest,
-- havoc_status; each may be missing). The server's rule for the order it issues after a pause is unknown.
-- FullSolo's: the first offline order continues the captured order with its charges (the highest-ranked
-- one, as havoc_background_view.lua:364-375 picks it), else the summary's current order
-- (backend/havoc.lua:65-81), else the rank the latest week's status names (backend/havoc.lua:18-26, the
-- rank of the order held then: in the one captured status it is one above that week's best), else
-- startingRank. The highest rank is the largest captured allTime or highestRank; the week's best counts
-- only in its own week. Returns { rank, charges, highest, week, week_rank, source }.
function Havoc.seed(captured, system)
	captured = type(captured) == "table" and captured or {}
	local function body(name)
		return type(captured[name]) == "table" and captured[name] or {}
	end
	local function number(value, min)
		value = tonumber(value)
		return whole(value, min, system.max_rank) and value or nil
	end
	local seed =
		{ rank = system.starting_rank, charges = system.charges, highest = 0, week_rank = 0, source = "startingRank" }
	local best
	local orders = body("orders").orders
	for _, entry in ipairs(type(orders) == "table" and orders or {}) do
		local rank = type(entry) == "table" and type(entry.data) == "table" and number(entry.data.rank, 1)
		if rank and (not best or rank > best.rank) then
			best = { rank = rank, charges = entry.charges }
		end
	end
	local current = body("summary").currentOrder
	local statuses = { body("latest"), body("status") }
	if best then
		seed.rank, seed.source = best.rank, "order"
		-- An order without charges left gets a full set: FullSolo's rule.
		if whole(best.charges, 1, system.charges) then
			seed.charges = best.charges
		end
	elseif type(current) == "table" and number(current.rank, 1) then
		seed.rank, seed.source = number(current.rank, 1), "summary"
	else
		for _, status in ipairs(statuses) do
			local rank = type(status.havocStatus) == "table" and number(status.havocStatus.rank, 1)
			if rank then
				seed.rank, seed.source = rank, "latest week"
				break
			end
		end
	end
	seed.highest = number(body("summary").highestRank, 0) or 0
	for _, status in ipairs(statuses) do
		local ranks = type(status.havocStats) == "table"
				and type(status.havocStats.rank) == "table"
				and status.havocStats.rank
			or {}
		seed.highest = math.max(seed.highest, number(ranks.allTime, 0) or 0)
		local id = type(status.havocStatus) == "table" and status.havocStatus.id
		if not seed.week and type(id) == "string" and id:match("^%d%d%d%dW%d%d$") and number(ranks.week, 0) then
			seed.week, seed.week_rank = id, number(ranks.week, 0)
		end
	end
	seed.highest = math.max(seed.highest, seed.week_rank)
	return seed
end

local ORDER_FIELDS = { id = true, rank = true, charges = true, data = true }
local MISSION_FIELDS = { id = true, start = true }
local STATE_FIELDS = { order = true, mission = true, highest = true, week = true, week_rank = true, ended = true }
local ENDED_FIELDS = { week = true, rank = true, paid = true }
local function only(entry, allowed)
	if type(entry) ~= "table" then
		return false
	end
	for key in pairs(entry) do
		if not allowed[key] then
			return false
		end
	end
	return true
end

-- settings: the captured havoc settings body; generate(rank): the game's Havoc.generate_havoc_data for a
-- rank; now_ms: the client's server time in ms; new_id: a fresh uuid; captured: the captured online state
-- Havoc.seed reads (optional). Nil and a reason without a usable rank system.
function Havoc.new(require, settings, generate, now_ms, new_id, captured)
	local system, problem = Havoc.rank_system(settings)
	if not system then
		return nil, problem
	end
	local havoc = { system = system, now = now_ms, seed = Havoc.seed(captured, system) }
	local seed = havoc.seed
	local function setting(path)
		local ok, value = pcall(require, path)
		return ok and type(value) == "table" and value or nil
	end

	-- The saved Havoc state (save field `havoc`): the current order { id, rank, charges, data }, the
	-- activated mission { id, start } until it ends or is cancelled, the highest rank won, the week and the
	-- highest rank won in it, and the latest earlier week that reached a rank { week, rank, paid } once a
	-- write after its end saved it (issue #34). A problem without ids, or nil.
	function havoc.check(saved)
		if not only(saved, STATE_FIELDS) then
			return "wrong-type"
		end
		local order = saved.order
		if not only(order, ORDER_FIELDS) or type(order.id) ~= "string" or not order.id:match(UUID) then
			return "order wrong-type"
		end
		if not whole(order.rank, 1, system.max_rank) or not whole(order.charges, 0, system.charges) then
			return "order out-of-range"
		end
		local parsed = Havoc.parse(order.data)
		if not parsed or parsed.rank ~= order.rank then
			return "order data invalid"
		end
		if saved.mission ~= nil then
			local mission = saved.mission
			if
				not only(mission, MISSION_FIELDS)
				or type(mission.id) ~= "string"
				or not mission.id:match(UUID)
				or mission.id == order.id
				or type(mission.start) ~= "string"
				or not mission.start:match("^%d+$")
			then
				return "mission wrong-type"
			end
		end
		if not whole(saved.highest, 0, system.max_rank) or not whole(saved.week_rank, 0, saved.highest) then
			return "ranks out-of-range"
		end
		if type(saved.week) ~= "string" or not saved.week:match("^%d%d%d%dW%d%d$") then
			return "week wrong-type"
		end
		local ended = saved.ended
		if
			ended ~= nil
			and (
				not only(ended, ENDED_FIELDS)
				or type(ended.week) ~= "string"
				or not ended.week:match("^%d%d%d%dW%d%d$")
				or ended.week >= saved.week
				or not whole(ended.rank, 1, saved.highest)
				or type(ended.paid) ~= "boolean"
			)
		then
			return "ended week invalid"
		end
	end

	-- A new order at `rank` with every charge, or nil and a reason.
	local function order(rank)
		local ok, data = pcall(generate, rank)
		local parsed = ok and Havoc.parse(data)
		if not parsed or parsed.rank ~= rank then
			return nil, "havoc data unavailable"
		end
		local templates = setting(MISSION_TEMPLATES)
		if not (templates and templates[parsed.mission]) then
			return nil, "unknown havoc mission"
		end
		local id = new_id()
		if type(id) ~= "string" or not id:match(UUID) then
			return nil, "id unavailable"
		end
		return { id = id, rank = rank, charges = system.charges, data = data }
	end

	-- The first state: an order at the seeded rank with the seeded charges, the captured highest rank, and the
	-- captured week's best while that week lasts (Havoc.seed; startingRank without a captured state).
	-- startingRankAuric's condition is unknown and unused.
	function havoc.start()
		local first, issue = order(seed.rank)
		if not first then
			return nil, issue
		end
		first.charges = seed.charges
		local id = Havoc.week(now_ms())
		return { order = first, highest = seed.highest, week = id, week_rank = seed.week == id and seed.week_rank or 0 }
	end
	function havoc.unlocked(status)
		return status == Havoc.UNLOCKED
	end

	-- The week's best rank (0 in another week; the seed's before the first order) and the current week.
	local function week_rank(saved)
		local id, start_s, end_s = Havoc.week(now_ms())
		local state = saved or seed
		return state.week == id and state.week_rank or 0, id, start_s, end_s
	end
	-- The saved state as of the current week. A state of an earlier week moves on to this one, and its
	-- week becomes the latest ended week, unpaid, when it reached a rank (an earlier ended week is then
	-- dropped: the view only asks for the latest). `saved` itself when nothing moves; the next write saves it.
	local function current(saved)
		local id = Havoc.week(now_ms())
		if saved.week >= id then
			return saved
		end
		local next_state = copy(saved)
		if saved.week_rank > 0 then
			next_state.ended = { week = saved.week, rank = saved.week_rank, paid = false }
		end
		next_state.week, next_state.week_rank = id, 0
		return next_state
	end

	-- The order as the views read it: id, charges, data.rank, blueprint.template.id (the map,
	-- havoc_play_view.lua:122-239) and blueprint.flags, whose havoc-circ-<name> keys must name a
	-- CircumstanceTemplates entry with ui (:219-229,241-284). The flag spelling follows the prefixes the
	-- view parses; the server's own blueprint is uncaptured.
	function havoc.served_order(saved)
		local parsed = Havoc.parse(saved.order.data)
		---@cast parsed -nil -- havoc.check parsed the saved order's data.
		local circumstances = setting(CIRCUMSTANCE_TEMPLATES) or {}
		local flags = { ["havoc-rank-" .. saved.order.rank] = true, ["havoc-faction-" .. parsed.faction] = true }
		if parsed.theme ~= "default" then
			flags["havoc-theme-" .. parsed.theme] = true
		end
		for _, name in ipairs(parsed.circumstances) do
			if type(circumstances[name]) == "table" and type(circumstances[name].ui) == "table" then
				flags["havoc-circ-" .. name] = true
			end
		end
		return {
			id = saved.order.id,
			charges = saved.order.charges,
			data = { rank = saved.order.rank },
			blueprint = {
				template = { id = parsed.mission },
				map = parsed.mission,
				challenge = parsed.challenge,
				resistance = parsed.resistance,
				flags = flags,
			},
		}
	end

	-- The current week's status (backend/havoc.lua:7-47,164-184): active and not yet rewarded, with no
	-- rewards. `saved` may be nil before the first order.
	local function active_status(saved)
		local week, id, start_s, end_s = week_rank(saved)
		return {
			havocStatus = {
				id = id,
				start = string.format("%d", start_s),
				["end"] = string.format("%d", end_s),
				rank = saved and saved.order.rank or seed.rank,
				isActive = true,
				isRewarded = false,
			},
			havocStats = { rank = { week = week, allTime = saved and saved.highest or seed.highest, cadence = week } },
			rewards = {},
		}
	end
	-- The ended week's status, shaped as the one recorded ended week: inactive, rewarded once claimed, with
	-- its payout under Havoc.WEEK_REWARD. The order rank held then is unsaved, so the current order's stands in.
	local function ended_status(state)
		local ended = state.ended
		local start_s, end_s = Havoc.week_bounds(ended.week)
		return {
			havocStatus = {
				id = ended.week,
				start = string.format("%d", start_s),
				["end"] = string.format("%d", end_s),
				rank = state.order.rank,
				isActive = false,
				isRewarded = ended.paid,
			},
			havocStats = { rank = { week = ended.rank, allTime = state.highest, cadence = ended.rank } },
			rewards = Havoc.week_rewards(ended.rank),
		}
	end
	-- GET latest: the latest ended week while it is unpaid, so the view, past its end time, claims it with
	-- PUT synchronize and reads GET status/<week> (havoc_background_view.lua:270-322); else the current week.
	function havoc.status(saved)
		local state = saved and current(saved)
		if state and state.ended and not state.ended.paid then
			return ended_status(state)
		end
		return active_status(saved)
	end
	-- GET status/<week>: the current week, or the latest ended week, paid or not (the view may read it after
	-- its claim). Nil for any other week.
	function havoc.week_status(saved, week)
		if week == Havoc.week(now_ms()) then
			return active_status(saved)
		end
		local state = saved and current(saved)
		if state and state.ended and state.ended.week == week then
			return ended_status(state)
		end
		return nil
	end
	-- PUT synchronize (backend/havoc.lua:144-160; havoc_service.lua:303-322): the latest ended week's payout,
	-- once. Returns the next state with the week paid, its payout { { type, amount } } and the ended week; nil
	-- and an empty payout when nothing is due. `saved` may be nil before the first order.
	function havoc.claim(saved)
		local state = saved and current(saved)
		if not (state and state.ended and not state.ended.paid) then
			return nil, {}
		end
		local next_state = copy(state)
		next_state.ended.paid = true
		return next_state, Havoc.week_rewards(next_state.ended.rank), next_state.ended
	end
	-- GET summary (backend/havoc.lua:49-127): FullSolo's cadence is always active.
	function havoc.summary(saved)
		local _, _, start_s, end_s = week_rank(saved)
		local body = {
			cadenceStatus = {
				active = true,
				currentCadence = {
					startDate = string.format("%d", start_s),
					endDate = string.format("%d", end_s),
					nextCadenceStartDate = string.format("%d", end_s),
				},
			},
		}
		if saved then
			local served = havoc.served_order(saved)
			body.highestRank = saved.highest
			body.currentOrder = {
				id = served.id,
				rank = saved.order.rank,
				blueprint = {
					map = served.blueprint.map,
					challenge = served.blueprint.challenge,
					resistance = served.blueprint.resistance,
					flags = served.blueprint.flags,
				},
			}
		end
		return body
	end
	-- GET account/missions (backend/orders.lua:99-117): the activated mission, read by
	-- havoc_background_view.lua:389-407. No eligibleParticipants: offline the strike team is the player.
	function havoc.ongoing(saved)
		if not (saved and saved.mission) then
			return {}
		end
		return { { id = saved.mission.id, start = saved.mission.start, depleted = false } }
	end

	-- POST orders/<id>/activate: the server spends the charge on activation (the view adds the ongoing
	-- missions back to the served charges, havoc_background_view.lua:402-403). Returns the next state and the
	-- mission, or nil and a reason; a held mission gives the reason the view reports (havoc_play_view.lua:525-529).
	function havoc.activate(saved, order_id)
		if saved.order.id ~= order_id then
			return nil, "unknown order"
		end
		if saved.mission then
			return nil, "already_has_ongoing_mission"
		end
		if saved.order.charges < 1 then
			return nil, "no charges"
		end
		local id = new_id()
		if type(id) ~= "string" or not id:match(UUID) or id == order_id then
			return nil, "id unavailable"
		end
		local next_state = copy(saved)
		next_state.order.charges = next_state.order.charges - 1
		next_state.mission = { id = id, start = string.format("%d", now_ms()) }
		return next_state, { id = id }
	end
	-- DELETE account/missions/<id> (havoc_background_view.lua:136-148): the mission is given up; its charge
	-- stays spent.
	function havoc.cancel(saved, mission_id)
		if not saved.mission or saved.mission.id ~= mission_id then
			return nil, "unknown mission"
		end
		local next_state = copy(saved)
		next_state.mission = nil
		return next_state
	end
	local function demoted(saved, reason)
		local rank = math.max(system.starting_rank, saved.order.rank - system.demotion)
		local fresh, issue = order(rank)
		if not fresh then
			return nil, issue
		end
		local next_state = copy(saved)
		next_state.order, next_state.mission = fresh, nil
		return next_state,
			"HAVOC " .. reason .. " rank=" .. saved.order.rank .. " -> " .. rank .. " charges=" .. fresh.charges
	end
	-- DELETE havoc/orders/<id>: the view revokes an order without charges after a cancel, or one the player
	-- gives up (havoc_background_view.lua:139-151). FullSolo's rule: losing the order demotes as running out
	-- of charges does, and a new order follows at once. Not while a mission is activated.
	function havoc.reject(saved, order_id)
		if saved.order.id ~= order_id then
			return nil, "unknown order"
		end
		if saved.mission then
			return nil, "mission activated"
		end
		return demoted(saved, "order revoked")
	end

	-- The end of the activated mission. FullSolo's reading of the rank system (the server's rule is
	-- uncaptured): a win promotes by basePromotionRate times the multiplier of the gap between the highest
	-- rank won and the order's rank, up to maxRank, with a new order and every charge; the order's rank
	-- becomes the highest won this week and overall when above them. A loss keeps the order with the charge
	-- spent; with no charge left it demotes by baseDemotionRate (not below startingRank) with a new order.
	-- The one captured status agrees (its order is one rank above the week's best). Returns the next state
	-- and a log line, or nil and a reason.
	function havoc.finish(saved, mission_id, won)
		if not saved.mission or saved.mission.id ~= mission_id then
			return nil, "not the activated mission"
		end
		local rank = saved.order.rank
		if not won then
			if saved.order.charges > 0 then
				local next_state = copy(saved)
				next_state.mission = nil
				return next_state, "HAVOC lost rank=" .. rank .. " charges=" .. saved.order.charges
			end
			return demoted(saved, "lost, no charges left,")
		end
		local gap, rate = math.max(saved.highest - rank, 0), 1
		for _, entry in ipairs(system.gaps) do
			if gap >= entry.min and gap <= entry.max then
				rate = entry.rate
			end
		end
		local promoted = math.min(rank + system.promotion * rate, system.max_rank)
		local fresh, issue = order(promoted)
		if not fresh then
			return nil, issue
		end
		-- A win in a later week keeps the unpaid ended week (current).
		local base = current(saved)
		local week, id = week_rank(base)
		local next_state = copy(base)
		next_state.order, next_state.mission = fresh, nil
		next_state.highest = math.max(saved.highest, rank)
		next_state.week, next_state.week_rank = id, math.max(week, rank)
		return next_state,
			"HAVOC won rank=" .. rank .. " -> " .. promoted .. " charges=" .. fresh.charges .. " gap=" .. gap
	end

	-- The mechanism context of the activated mission, as SoloPlay builds a havoc context
	-- (SoloPlay.lua:150-246) and mechanism_adventure.lua:60-109 reads it on a local host: challenge and
	-- resistance from the data string (utilities/havoc.lua:116-132); circumstances, theme, faction and
	-- modifiers come from havoc_data itself (game_mode_extension_havoc.lua:12-36; mutator_manager.lua:30-34).
	function havoc.context(saved, mission_id)
		if not saved or not saved.mission or saved.mission.id ~= mission_id then
			return nil
		end
		local parsed = Havoc.parse(saved.order.data)
		---@cast parsed -nil -- havoc.check parsed the saved order's data.
		local templates = setting(MISSION_TEMPLATES) or {}
		local brief = type(templates[parsed.mission]) == "table" and templates[parsed.mission].mission_brief_vo
		return {
			mission_name = parsed.mission,
			challenge = parsed.challenge,
			resistance = parsed.resistance,
			circumstance_name = "default",
			side_mission = "default",
			mission_giver_vo_override = type(brief) == "table" and brief.vo_profile or "sergeant_a",
			havoc_data = saved.order.data,
		}
	end
	return havoc
end

return Havoc

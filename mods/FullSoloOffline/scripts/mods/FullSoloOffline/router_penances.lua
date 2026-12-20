-- FullSoloOffline router part: penances and the penance track: captured state, the save field's checks and reward gear.
-- router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...
local V4 = lib.V4
local check_map = lib.check_map
local copy = lib.copy
local indexes = lib.indexes
local natural = lib.natural
local only_fields = lib.only_fields
local track_progress = lib.track_progress

-- Penances (issue #11). The penance track's id (achievements_manager.lua:679).
local PENANCE_TRACK = "dec942ce-b6ba-439c-95e2-022c5d71394d"

-- Penances by id from GET /data/<account>/account/commendations?includeAll=true (achievements_manager.lua:
-- 77-109,330-363): captured completion, whether the mission host computes it (trigger "server"; a
-- "backend" penance the backend derives from data FullSolo does not have), its score and the master ids
-- of its item rewards (player_rewards via achievements_manager.lua:766-793), nil when a reward is not an item.
function indexes.penances(data)
	local penances = {}
	local body = data.commendations
	for _, entry in ipairs(type(body) == "table" and type(body.commendations) == "table" and body.commendations or {}) do
		if type(entry) == "table" and type(entry.id) == "string" then
			local rewards = {}
			for _, reward in pairs(type(entry.rewards) == "table" and entry.rewards or {}) do
				if
					rewards
					and type(reward) == "table"
					and reward.rewardType == "item"
					and type(reward.masterId) == "string"
				then
					rewards[#rewards + 1] = reward.masterId
				else
					rewards = nil
				end
			end
			if rewards then
				table.sort(rewards)
			end
			penances[entry.id] = {
				complete = entry.complete == true,
				server = entry.trigger == "server",
				score = natural(entry.score) and entry.score or 0,
				rewards = rewards,
			}
		end
	end
	return penances
end

-- The penance track (GET /tracks/<id>): tiers of non-decreasing xpLimit whose rewards are all items
-- (penance_overview_view.lua:3559-3574 grants only those), with the captured xp and last claimed tier of
-- GET /data/<account>/trackstate/<id> (track.state; tracks.lua:18-44). Nil unless both are captured.
local function penance_track(data)
	local tiers = type(data["track_" .. PENANCE_TRACK]) == "table" and data["track_" .. PENANCE_TRACK].tiers
	local body = data["track_state_" .. PENANCE_TRACK]
	local entry = type(body) == "table" and body.track
	if type(tiers) ~= "table" or #tiers == 0 or type(entry) ~= "table" then
		return nil
	end
	for index, tier in ipairs(tiers) do
		if
			type(tier) ~= "table"
			or not natural(tier.xpLimit)
			or index > 1 and tier.xpLimit < tiers[index - 1].xpLimit
			or type(tier.rewards) ~= "table"
		then
			return nil
		end
		for _, reward in pairs(tier.rewards) do
			if type(reward) ~= "table" or reward.type ~= "item" or type(reward.id) ~= "string" then
				return nil
			end
		end
	end
	local xp, rewarded = track_progress(entry)
	return tiers, xp, rewarded
end

-- A tier's reward names, sorted, and their master ids in that order.
local function tier_rewards(tier)
	local names, masters = {}, {}
	for name in pairs(tier.rewards) do
		names[#names + 1] = name
	end
	table.sort(names)
	for index, name in ipairs(names) do
		masters[index] = tier.rewards[name].id
	end
	return names, masters
end

-- Backend tiers 0 .. n - 1 are claimable at an xp total: those whose xpLimit it reaches
-- (achievements_manager.lua:698-715; penance_overview_view.lua:1950-1987 claims tier index - 1).
local function reached_tiers(tiers, xp)
	local count = 0
	while tiers[count + 1] and tiers[count + 1].xpLimit <= xp do
		count = count + 1
	end
	return count
end

-- The served penance track xp: the captured xp plus the score of each penance completed offline. That the
-- track's xp is the sum of completed scores is read from the capture (the captured sum equals the captured
-- xpTracked); the server's own rule is unknown. A later recording (2026-12-20) held two completed server
-- penances whose scores its xpTracked did not include.
local function penance_xp(data, penances, saved)
	local _, xp = penance_track(data)
	xp = xp or 0
	for id in pairs(type(saved) == "table" and type(saved.completed) == "table" and saved.completed or {}) do
		xp = xp + (penances[id] and penances[id].score or 0)
	end
	return xp
end

-- Gear a claim minted: version 4 uuids that `free` accepts, exactly the reward master ids (as a multiset).
-- The claim checked the catalogue (grant_items); a later catalogue may lack the item (catalogued, issue #4).
local function minted(map, masters, free)
	if type(map) ~= "table" then
		return false
	end
	local wanted, count = {}, 0
	for _, master in ipairs(masters) do
		wanted[master] = (wanted[master] or 0) + 1
	end
	for uuid, master in pairs(map) do
		if
			type(uuid) ~= "string"
			or not uuid:match(V4)
			or type(master) ~= "string"
			or not wanted[master]
			or wanted[master] == 0
			or not free(uuid)
		then
			return false
		end
		wanted[master], count = wanted[master] - 1, count + 1
	end
	return count == #masters
end

local function stat_value(value)
	return type(value) == "number" and value == math.floor(value) and math.abs(value) < 2 ^ 53
end

-- The save field `penances`: completed = { [penance] = true } the client completed offline, stats =
-- { [stat] = value } it saved, claimed = { [penance] = { [gear uuid] = master id } } reward claims and
-- track = { ["<tier>"] = { [gear uuid] = master id } } penance track tiers claimed beyond the captured ones.
-- A completed penance is one the capture holds incomplete and the mission host computes; a claim needs its
-- completion and grants exactly its item rewards; track tiers follow the captured last tier without a gap
-- and stay below the tiers the served xp reaches. Returns a problem without ids, or nil.
local PENANCE_FIELDS = { completed = true, stats = true, claimed = true, track = true }
local function penance_problem(data, saved, free)
	if type(saved) ~= "table" or not only_fields(saved, PENANCE_FIELDS) then
		return "wrong-type"
	end
	local penances = indexes.penances(data)
	local completed = saved.completed or {}
	local ok, problem = check_map(completed, function(id, value)
		if value ~= true then
			return false, "wrong-type"
		end
		local penance = penances[id]
		if not penance or not penance.server or penance.complete then
			return false, "not-trackable"
		end
		return true
	end)
	if not ok then
		return "completed " .. problem
	end
	ok, problem = check_map(saved.stats or {}, function(name, value)
		if not name:match("^[%w_]+$") then
			return false, "wrong-name"
		end
		if not stat_value(value) then
			return false, "not-integer"
		end
		return true
	end)
	if not ok then
		return "stats " .. problem
	end
	ok, problem = check_map(saved.claimed or {}, function(id, gear)
		if not completed[id] then
			return false, "not-completed"
		end
		local rewards = penances[id].rewards
		if not rewards or #rewards == 0 then
			return false, "no-rewards"
		end
		if not minted(gear, rewards, free) then
			return false, "wrong-gear"
		end
		return true
	end)
	if not ok then
		return "claimed " .. problem
	end
	if saved.track == nil then
		return nil
	end
	local tiers, _, rewarded = penance_track(data)
	if not tiers then
		return "track uncaptured"
	end
	---@cast rewarded -nil -- penance_track returns tiers and rewarded together.
	local reached, last = reached_tiers(tiers, penance_xp(data, penances, saved)), rewarded
	ok, problem = check_map(saved.track, function(key, gear)
		local tier = key:match("^%d+$") and tonumber(key)
		if not tier or tier <= rewarded or tier >= reached then
			return false, "tier out-of-range"
		end
		local _, masters = tier_rewards(tiers[tier + 1])
		if not minted(gear, masters, free) then
			return false, "wrong-gear"
		end
		last = math.max(last, tier)
		return true
	end)
	if not ok then
		return "track " .. problem
	end
	for tier = rewarded + 1, last do
		if saved.track[tostring(tier)] == nil then
			return "track gap"
		end
	end
end

-- Penance reward gear as the gear pages serve it: the captured penance gear's shape, the master id and
-- the catalogue's slots, no operative and no overrides. By uuid.
local function penance_gear(catalogue, saved)
	local items = {}
	local function add(map)
		for uuid, master in pairs(map) do
			local entry = catalogue[master]
			items[uuid] =
				{ slots = copy(type(entry) == "table" and entry.slots or {}), masterDataInstance = { id = master } }
		end
	end
	for _, map in pairs(type(saved) == "table" and saved.claimed or {}) do
		add(map)
	end
	for _, map in pairs(type(saved) == "table" and saved.track or {}) do
		add(map)
	end
	return items
end

lib.PENANCE_TRACK = PENANCE_TRACK
lib.penance_track = penance_track
lib.tier_rewards = tier_rewards
lib.reached_tiers = reached_tiers
lib.penance_xp = penance_xp
lib.stat_value = stat_value
lib.penance_problem = penance_problem
lib.penance_gear = penance_gear

return lib

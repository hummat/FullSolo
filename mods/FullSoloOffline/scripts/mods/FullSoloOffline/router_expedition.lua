-- FullSoloOffline router part: expeditions: the save field's checks and the expedition terminal's routes. router.lua
-- loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...
local UUID = lib.UUID
local check_map = lib.check_map
local natural = lib.natural
local only_fields = lib.only_fields

-- An expedition statistics path (issue #36), segments joined by "|" under "expedition" as the client
-- builds them (expedition_service.lua:843-848; account.lua:204-217): its segments, or nil.
local function expedition_segments(path)
	if type(path) ~= "string" or (path ~= "expedition" and path:sub(1, 11) ~= "expedition|") then
		return nil
	end
	local segments = {}
	for segment in (path .. "|"):gmatch("(.-)|") do
		if not segment:match("^[%w_%-]+$") then
			return nil
		end
		segments[#segments + 1] = segment
	end
	return segments
end

-- The save field `expedition` (issue #36): claimed = { [track id] = { node ids } } in claim order and
-- statistics = { [path] = { [stat] = natural } }. Claims need not name a node of the served track: a re-sync
-- may bring another rotation, and older entries then stay as history. Returns a problem, or nil.
local EXPEDITION_FIELDS = { claimed = true, statistics = true }
local function expedition_problem(saved)
	if type(saved) ~= "table" or not only_fields(saved, EXPEDITION_FIELDS) then
		return "wrong-type"
	end
	local ok, problem = check_map(saved.claimed or {}, function(track_id, nodes)
		if not track_id:match("^" .. UUID .. "$") or type(nodes) ~= "table" then
			return false, "wrong-type"
		end
		local seen, count = {}, 0
		for _ in pairs(nodes) do
			count = count + 1
		end
		if count ~= #nodes then
			return false, "wrong-type"
		end
		for _, node_id in ipairs(nodes) do
			if type(node_id) ~= "string" or not node_id:match("^node_[%w_%-]+$") or seen[node_id] then
				return false, "wrong-node"
			end
			seen[node_id] = true
		end
		return true
	end)
	if not ok then
		return "claimed " .. problem
	end
	ok, problem = check_map(saved.statistics or {}, function(path, value)
		if not expedition_segments(path) then
			return false, "wrong-path"
		end
		return check_map(value, function(_, number)
			return natural(number), "wrong-value"
		end)
	end)
	if not ok then
		return "statistics " .. problem
	end
end

lib.expedition_problem = expedition_problem

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local copy = lib.copy
	local account = ctx.account
	local data = ctx.data
	local log = ctx.log
	local missions = ctx.missions
	local store = ctx.store
	local stores = ctx.stores
	local tracks_prefix = ctx.tracks_prefix
	local trackstate_prefix = ctx.trackstate_prefix

	-- Expeditions (issue #36): the expedition terminal's data. ExpeditionService.fetch_nodes
	-- (expedition_service.lua:874-982) reads GET /tracks/category/expedition (tracks.lua:106-112, body.tracks),
	-- then the active track's GET /tracks/<id>/graph/layout (tracks.lua:114-120, body.layout),
	-- GET /data/<account>/trackstate/<id>?errorOnEmpty=false (tracks.lua:18-44, body.track.state.rewardedNodes;
	-- the record answered 204 for an account without claims) and GET /data/<account>/account/statistics/<path>
	-- (account.lua:204-217, body.statistics as a list of { typePath, value }). A failed track list rejects
	-- fetch_nodes and the view closes (expedition_view.lua:66-141). The view then claims each node it shows
	-- unlockable by default, and the player the others (expedition_view.lua:113-121,783):
	-- POST /data/<account>/tracks/<id>/nodes/<node> (tracks.lua:122-132), whose answer
	-- expedition_service.lua:1227-1247 ignores. The global stat guards read the captured
	-- GET /globaldata/stats/<category>/all, served as captured. Saved in `expedition` (expedition_problem).
	-- Every other expedition request (claim_track_node_reward, another track's layout) stays denied.
	-- One table, so request() gains a single upvalue (LuaJIT allows 60 per function).
	local expedition_routes = {}
	local statistics_prefix = "/data/" .. account .. "/account/statistics/"
	-- The client's clock in ms (early.lua passes Managers.backend:get_server_time to both), or nil.
	function expedition_routes.now()
		local now = stores and stores.now() or missions and missions.now()
		return type(now) == "number" and now or nil
	end
	-- The served track: the first captured one with a track id and nodes (missions.lua lists its nodes'
	-- board entries by the same pick), or nil.
	function expedition_routes.track()
		local body = data.expedition_tracks
		for _, track in ipairs(type(body) == "table" and type(body.tracks) == "table" and body.tracks or {}) do
			if
				type(track) == "table"
				and type(track.id) == "string"
				and track.id:match("^" .. UUID .. "$")
				and type(track.nodes) == "table"
				and #track.nodes > 0
			then
				return track
			end
		end
	end
	function expedition_routes.node(track, node_id)
		for _, node in ipairs(track.nodes) do
			if type(node) == "table" and node.nodeId == node_id then
				return node
			end
		end
	end
	-- The served track's rotation path, expedition|campaign|<campaign>|rotation|<rotation>
	-- (expedition_service.lua:843-848), or nil when its data lacks either id.
	function expedition_routes.rotation(track)
		local ids = type(track.data) == "table" and track.data
		local path = ids
			and type(ids.campaignId) == "string"
			and type(ids.rotationId) == "string"
			and "expedition|campaign|" .. ids.campaignId .. "|rotation|" .. ids.rotationId
		return path and expedition_segments(path) and path or nil
	end
	-- A guard's name list joined into a statistics path, or nil.
	function expedition_routes.path(names)
		if type(names) ~= "table" or #names == 0 then
			return nil
		end
		for _, name in ipairs(names) do
			if type(name) ~= "string" then
				return nil
			end
		end
		local path = table.concat(names, "|")
		return expedition_segments(path) and path or nil
	end
	-- The served statistics by path: the entries the served rotation's capture answered, each replaced by the
	-- saved entry of its path, and the saved paths the capture lacks.
	function expedition_routes.statistics(track)
		local result = {}
		local rotation = expedition_routes.rotation(track)
		local recorded = rotation
			and data["expedition_statistics_" .. track.data.campaignId .. "_" .. track.data.rotationId]
		local list = type(recorded) == "table" and type(recorded.statistics) == "table" and recorded.statistics or {}
		for _, entry in ipairs(list) do
			local path = type(entry) == "table" and expedition_routes.path(entry.typePath)
			if path and type(entry.value) == "table" then
				result[path] = entry.value
			end
		end
		local saved = store.state.expedition and store.state.expedition.statistics
		for path, value in pairs(saved or {}) do
			result[path] = value
		end
		return result
	end
	-- The served track's claimed nodes: the captured ones, then the saved ones, in order without repeats.
	function expedition_routes.rewarded(track)
		local list, seen = {}, {}
		local recorded = data["track_state_" .. track.id]
		local state = type(recorded) == "table" and type(recorded.track) == "table" and recorded.track.state
		local saved = store.state.expedition and store.state.expedition.claimed
		for _, source in ipairs({
			type(state) == "table" and state.rewardedNodes or {},
			saved and saved[track.id] or {},
		}) do
			for _, node_id in ipairs(type(source) == "table" and source or {}) do
				if type(node_id) == "string" and not seen[node_id] then
					seen[node_id] = true
					list[#list + 1] = node_id
				end
			end
		end
		return list, seen
	end
	-- FullSolo's claim rule, the server's check being unrecorded: a node whose guards hold. Without
	-- guards.expression every guard must hold, as the client reads them (expedition_service.lua:207-249): a
	-- personal guard's single stat reaches its limit in the served statistics entry at the guard's name path
	-- (:440-520), a global time guard's date has passed and a global stat guard's stat reaches its limit in
	-- the captured GET /globaldata/stats/<category>/all (:525-622). A node with an expression is claimed as
	-- the client asks; its query language (ql_expression_parser.lua) is not reproduced.
	function expedition_routes.claimable(track, node)
		local guards = type(node.guards) == "table" and node.guards or {}
		if guards.expression ~= nil and guards.expression ~= "" then
			return true
		end
		local statistics = expedition_routes.statistics(track)
		for _, guard in ipairs(type(guards.personal) == "table" and guards.personal or {}) do
			local stats = type(guard) == "table"
				and guard.type == "stat"
				and type(guard.stats) == "table"
				and guard.stats
			local key, limit = next(stats or {})
			local path = stats and expedition_routes.path(guard.name)
			local value = path and type(statistics[path]) == "table" and statistics[path][key]
			if type(limit) ~= "number" or type(value) ~= "number" or value < limit then
				return false
			end
		end
		local now = expedition_routes.now()
		for _, guard in ipairs(type(guards.global) == "table" and guards.global or {}) do
			local held = false
			if type(guard) == "table" and guard.type == "time" then
				held = now ~= nil and tonumber(guard.date) ~= nil and tonumber(guard.date) <= now
			elseif type(guard) == "table" and guard.type == "stat" then
				local recorded = data["global_stats_" .. tostring(guard.category)]
				local value = type(recorded) == "table"
					and type(recorded.stats) == "table"
					and recorded.stats[guard.name]
				held = type(value) == "number" and tonumber(guard.limit) ~= nil and value >= tonumber(guard.limit)
			end
			if not held then
				return false
			end
		end
		return true
	end
	-- The served track list. The client takes the track whose validFrom..validTo (epoch ms strings) holds
	-- the server time (expedition_service.lua:809-841) and refetches at validTo (:850-855,880-882,912-917).
	-- FullSolo's rule, as no rotation after the capture is known: when the window does not hold now, both
	-- ends move by whole window lengths until it does, so the recorded rotation repeats with its track id,
	-- nodes, claims and statistics.
	function expedition_routes.tracks(track)
		local served = copy(track)
		local from, to, now = tonumber(served.validFrom), tonumber(served.validTo), expedition_routes.now()
		if from and to and now and to > from and (now < from or now >= to) then
			local shift = math.floor((now - from) / (to - from)) * (to - from)
			served.validFrom = string.format("%.0f", from + shift)
			served.validTo = string.format("%.0f", to + shift)
		end
		return { tracks = { served } }
	end
	-- The response to an expedition GET, or nil and a reason; nil without a reason for a path that is not one.
	function expedition_routes.get(path)
		local track = expedition_routes.track()
		if path == "/tracks/category/expedition" then
			if not track then
				return nil, "no expedition track"
			end
			return { status = 200, body = expedition_routes.tracks(track) }
		end
		local layout_id = path:match("^/tracks/(" .. UUID .. ")/graph/layout$")
		if layout_id and track and layout_id == track.id then
			local layout = data["track_layout_" .. track.id]
			if type(layout) ~= "table" or type(layout.layout) ~= "table" then
				return nil, "no captured layout"
			end
			return { status = 200, body = copy(layout) }
		end
		local state_id = path:sub(1, #trackstate_prefix) == trackstate_prefix
			and path:sub(#trackstate_prefix + 1):match("^(" .. UUID .. ")%?errorOnEmpty=false$")
		if state_id and track and state_id == track.id then
			local rewarded = expedition_routes.rewarded(track)
			if #rewarded == 0 then
				return { status = 204, body = {} }
			end
			local recorded = data["track_state_" .. track.id]
			local served = type(recorded) == "table" and type(recorded.track) == "table" and copy(recorded.track)
				or { id = track.id }
			served.state = type(served.state) == "table" and served.state or {}
			served.state.rewardedNodes = rewarded
			return { status = 200, body = { track = served } }
		end
		local requested = path:sub(1, #statistics_prefix) == statistics_prefix and path:sub(#statistics_prefix + 1)
		if requested and requested:sub(1, 10) == "expedition" then
			if not expedition_segments(requested) then
				return nil, "malformed statistics path"
			end
			if not track then
				return nil, "no expedition track"
			end
			-- Every entry at the path or below it: fetch_nodes reads the node entries from the rotation's
			-- answer (expedition_service.lua:957-975).
			local statistics, paths = expedition_routes.statistics(track), {}
			for stat_path in pairs(statistics) do
				if stat_path == requested or stat_path:sub(1, #requested + 1) == requested .. "|" then
					paths[#paths + 1] = stat_path
				end
			end
			table.sort(paths)
			local list = {}
			for _, stat_path in ipairs(paths) do
				list[#list + 1] = { typePath = expedition_segments(stat_path), value = copy(statistics[stat_path]) }
			end
			return { status = 200, body = { statistics = list } }
		end
	end
	-- A node claim: the save mutation, the response and the log label, or nil and a reason; nil without a
	-- reason for a path that is not one. The response repeats the node's rewards, as the recorded mastery tier
	-- claims answer with theirs; no node claim is recorded.
	function expedition_routes.write(method, path)
		if method ~= "POST" or path:sub(1, #tracks_prefix) ~= tracks_prefix then
			return nil
		end
		local track_id, node_id = path:sub(#tracks_prefix + 1):match("^(" .. UUID .. ")/nodes/([^/?]+)$")
		if not track_id then
			return nil
		end
		local track = expedition_routes.track()
		if not track or track.id ~= track_id then
			return nil, "unknown expedition track"
		end
		local node = expedition_routes.node(track, node_id)
		if not node or not node_id:match("^node_[%w_%-]+$") then
			return nil, "unknown node"
		end
		if not store.enabled then
			return nil, "save disabled"
		end
		local _, seen = expedition_routes.rewarded(track)
		if seen[node_id] then
			return nil, "node already claimed"
		end
		if not expedition_routes.claimable(track, node) then
			return nil, "node guards unmet"
		end
		return function(draft)
			draft.expedition = draft.expedition or {}
			draft.expedition.claimed = draft.expedition.claimed or {}
			local claimed = draft.expedition.claimed[track.id] or {}
			claimed[#claimed + 1] = node_id
			draft.expedition.claimed[track.id] = claimed
		end,
			{ status = 200, body = { rewards = copy(type(node.rewards) == "table" and node.rewards or {}) } },
			"EXPEDITION node claimed name=" .. tostring(node.name)
	end
	-- FullSolo's statistics rule for a won expedition on a node of the served track, the server's being
	-- unrecorded: the scopes and stat names of the session report's expeditionStats card
	-- (dummy_session_report.lua:255-361; progression_manager.lua:405-420,531-545). The all-time, campaign,
	-- rotation and node paths each count the run, add its loot to total_loot and keep the highest loot in
	-- best_loot (node guards read best_loot and total_loot, expedition_service.lua:22-49), and with the
	-- mission's danger name (danger_settings.lua) the same under count_<danger>, total_loot_<danger> and
	-- best_loot_<danger>. Unknown: what a loss counts and whether the server keeps best_loot above the node.
	function expedition_routes.played(node_id, loot, danger)
		if not store.enabled then
			return nil, "save disabled"
		end
		local track = expedition_routes.track()
		local rotation = track and expedition_routes.rotation(track)
		if not rotation then
			return nil, "no expedition track"
		end
		local node = type(node_id) == "string" and expedition_routes.node(track, node_id)
		if not node or not expedition_segments(rotation .. "|node|" .. node_id) then
			return nil, "unknown node"
		end
		if not natural(loot) then
			return nil, "malformed loot"
		end
		if danger ~= nil and not (type(danger) == "string" and danger:match("^%l+$")) then
			return nil, "malformed danger"
		end
		local served = expedition_routes.statistics(track)
		local changed = {}
		for _, path in ipairs({
			"expedition",
			"expedition|campaign|" .. track.data.campaignId,
			rotation,
			rotation .. "|node|" .. node_id,
		}) do
			local value = {}
			for key, number in pairs(type(served[path]) == "table" and served[path] or {}) do
				if type(key) == "string" and natural(number) then
					value[key] = number
				end
			end
			for _, suffix in ipairs(danger and { "", "_" .. danger } or { "" }) do
				value["count" .. suffix] = (value["count" .. suffix] or 0) + 1
				value["total_loot" .. suffix] = (value["total_loot" .. suffix] or 0) + loot
				value["best_loot" .. suffix] = math.max(value["best_loot" .. suffix] or 0, loot)
			end
			changed[path] = value
		end
		if
			not store:commit(function(draft)
				draft.expedition = draft.expedition or {}
				draft.expedition.statistics = draft.expedition.statistics or {}
				for path, value in pairs(changed) do
					draft.expedition.statistics[path] = value
				end
			end)
		then
			log("EXPEDITION statistics failed (save write failed)")
			return nil, "save write failed"
		end
		log(
			"EXPEDITION statistics saved node="
				.. tostring(node.name)
				.. " loot="
				.. loot
				.. " count="
				.. changed[rotation].count
		)
		return true
	end

	ctx.expedition_routes = expedition_routes
end

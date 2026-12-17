-- FullSoloOffline router part: penance updates, reward and track tier claims, blessings, crafting metadata and the
-- reads without a captured response of their own. router.lua loads it through Mods.file.dofile with the parts' shared
-- `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local PENANCE_TRACK = lib.PENANCE_TRACK
	local UUID = lib.UUID
	local V4 = lib.V4
	local blessing_status = lib.blessing_status
	local copy = lib.copy
	local mastery_level = lib.mastery_level
	local mastery_unlocks = lib.mastery_unlocks
	local natural = lib.natural
	local reached_tiers = lib.reached_tiers
	local section = lib.section
	local stat_value = lib.stat_value
	local tier_rewards = lib.tier_rewards
	local account = ctx.account
	local catalogue = ctx.catalogue
	local data = ctx.data
	local game_require = ctx.game_require
	local log = ctx.log
	local manifest = ctx.manifest
	local mastery_tracks = ctx.mastery_tracks
	local penance_index = ctx.penance_index
	local penance_progress = ctx.penance_progress
	local penance_state = ctx.penance_state
	local penance_tiers = ctx.penance_tiers
	local progress = ctx.progress
	local served_track_state = ctx.served_track_state
	local sticker_book = ctx.sticker_book
	local store = ctx.store
	local stores = ctx.stores
	local taken = ctx.taken
	local track_by_category = ctx.track_by_category
	local track_states = ctx.track_states

	-- commendations.lua:40-51 PATCH /commendations: an array of { accountId, stats = { { isPlatformStat = false,
	-- stat, value } }, completed = { { complete = true, stat = "none", id } } } that stats_manager.lua:809-840
	-- (changed stats at the end of a tracked session) and achievements_manager.lua:388-410,472-505 (penances
	-- the client completed) send. Neither reads the response, which is unobserved; FullSolo answers an empty
	-- body. Only this account's penances that the capture holds incomplete and the mission host computes
	-- are accepted, the ones the tracking hook (penances.lua) enables.
	local function commendation_update(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		if type(body) ~= "table" or #body == 0 then
			return nil, "malformed body"
		end
		local saved = penance_state()
		local completed, stats, details = {}, {}, {}
		for _, update in pairs(body) do
			if
				type(update) ~= "table"
				or update.accountId ~= account
				or type(update.stats) ~= "table"
				or type(update.completed) ~= "table"
			then
				return nil, "malformed update"
			end
			for _, change in pairs(update.completed) do
				if type(change) ~= "table" or change.complete ~= true or type(change.id) ~= "string" then
					return nil, "malformed completion"
				end
				local penance = penance_index[change.id]
				if not penance then
					return nil, "unknown penance"
				end
				if not penance.server then
					return nil, "penance computed by the backend"
				end
				if penance.complete then
					return nil, "penance completed online"
				end
				completed[change.id] = true
			end
			for _, change in pairs(update.stats) do
				if
					type(change) ~= "table"
					or change.isPlatformStat ~= false
					or type(change.stat) ~= "string"
					or not change.stat:match("^[%w_]+$")
					or not stat_value(change.value)
				then
					return nil, "malformed stat"
				end
				stats[change.stat] = change.value
			end
		end
		local captured_stats = {}
		for _, entry in
			ipairs(type(data.stats) == "table" and type(data.stats.stats) == "table" and data.stats.stats or {})
		do
			if type(entry) == "table" and type(entry.stat) == "string" then
				captured_stats[entry.stat] = entry.value
			end
		end
		local names, ids = {}, {}
		for name in pairs(stats) do
			names[#names + 1] = name
		end
		for id in pairs(completed) do
			ids[#ids + 1] = id
		end
		table.sort(names)
		table.sort(ids)
		for _, name in ipairs(names) do
			local old = saved.stats and saved.stats[name]
			if old == nil then
				old = captured_stats[name]
			end
			details[#details + 1] = "PENANCE stat " .. name .. " " .. tostring(old or 0) .. "->" .. stats[name]
		end
		for _, id in ipairs(ids) do
			if not (saved.completed and saved.completed[id]) then
				details[#details + 1] = "PENANCE completed " .. id
			end
		end
		return function(draft)
			draft.penances = draft.penances or {}
			if next(completed) then
				draft.penances.completed = draft.penances.completed or {}
				for id in pairs(completed) do
					draft.penances.completed[id] = true
				end
			end
			if next(stats) then
				draft.penances.stats = draft.penances.stats or {}
				for name, value in pairs(stats) do
					draft.penances.stats[name] = value
				end
			end
		end,
			{ status = 200, body = {} },
			"PENANCE progress completed=" .. #ids .. " stats=" .. #names,
			details
	end
	-- A gear uuid for a reward item: stores.new_id (Application.guid in the game) in version 4 form that
	-- names nothing yet.
	local function mint(reserved)
		local uuid = stores and stores.new_id()
		if type(uuid) ~= "string" or not uuid:match(V4) or taken(uuid) or reserved[uuid] then
			return nil
		end
		reserved[uuid] = true
		return uuid
	end
	-- Item rewards as claim responses carry them, { type = "item", id = master id, gearId }
	-- (penance_overview_view.lua:3417-3449,3559-3574; items.lua:1975-2005), and the gear map the save keeps.
	local function grant_items(masters, reserved)
		local rewards, minted_gear = {}, {}
		for _, master in ipairs(masters) do
			if type(data.master_items_download[master]) ~= "table" then
				return nil, "unknown reward item"
			end
			local uuid = mint(reserved)
			if not uuid then
				return nil, "id unavailable"
			end
			rewards[#rewards + 1] = { type = "item", id = master, gearId = uuid }
			minted_gear[uuid] = master
		end
		return rewards, minted_gear
	end
	-- player_rewards.lua:6-23 GET /data/<account>/account/rewards/commendation?limit=<n>, a HAL page
	-- (backend_utilities.lua:71-99) of reward bundles the client reads by id and sourceInfo.sourceIdentifier
	-- (penance_overview_view.lua:3296-3350,3404; achievements_manager.lua:655-677). FullSolo lists the
	-- penances completed offline whose item rewards are unclaimed and names each bundle by its penance id;
	-- the online bundle ids and any further bundle fields are unobserved. Later pages are FullSolo's own
	-- `offset` links.
	local rewards_prefix = "/data/" .. account .. "/account/rewards/"
	local function reward_bundles(path)
		local rest = path:sub(#rewards_prefix + 1)
		---@type string|number|nil, string|number|nil
		local limit, offset = rest:match("^commendation%?limit=(%d+)$"), 0
		if not limit then
			limit, offset = rest:match("^commendation%?limit=(%d+)&offset=(%d+)$")
		end
		limit, offset = tonumber(limit), tonumber(offset)
		if not limit or limit < 1 then
			return nil
		end
		local saved, ids = penance_state(), {}
		for id in pairs(saved.completed or {}) do
			local rewards = penance_index[id] and penance_index[id].rewards
			if rewards and #rewards > 0 and not (saved.claimed and saved.claimed[id]) then
				ids[#ids + 1] = id
			end
		end
		table.sort(ids)
		local items = {}
		for index = offset + 1, math.min(offset + limit, #ids) do
			items[#items + 1] =
				{ id = ids[index], sourceInfo = { source = "commendation", sourceIdentifier = ids[index] } }
		end
		local links = { self = { href = path }, first = { href = rewards_prefix .. "commendation?limit=" .. limit } }
		if offset + limit < #ids then
			links.next = { href = rewards_prefix .. "commendation?limit=" .. limit .. "&offset=" .. (offset + limit) }
		end
		return { status = 200, body = { _links = links, _embedded = { items = items }, page = { size = limit } } }
	end
	-- A penance id as logged: game data names only, never a request's arbitrary text.
	local function penance_name(id)
		return penance_index[id] and id or "<unknown>"
	end
	-- One bundle's claim: its rewards and minted gear, or nil and the refusal.
	local function claim_bundle(id, reserved)
		local saved = penance_state()
		local penance = penance_index[id]
		if not penance then
			return nil, "unknown penance"
		end
		if penance.complete then
			return nil, "completed online"
		end
		if not (saved.completed and saved.completed[id]) then
			return nil, "not complete"
		end
		if saved.claimed and saved.claimed[id] then
			return nil, "already claimed"
		end
		if not penance.rewards or #penance.rewards == 0 then
			return nil, "no item rewards"
		end
		return grant_items(penance.rewards, reserved)
	end
	-- player_rewards.lua:25-46 PUT /data/<account>/account/rewards/<bundle> answered { rewards }, or PUT
	-- .../rewards/ with { rewardIds } answered { claimBatch = { [bundle] = { claim = rewards } | { issue } } }
	-- (penance_overview_view.lua:3352-3389). A batch saves the claimable bundles and names the others' issue;
	-- with none claimable it is denied.
	local function claim_rewards(path, body)
		if not store.enabled then
			return nil, "save disabled"
		end
		local single, reserved, claimed, details = path:sub(#rewards_prefix + 1), {}, {}, {}
		local response
		if single ~= "" then
			local rewards, minted_gear = claim_bundle(single, reserved)
			if not rewards then
				return nil, minted_gear, penance_name(single)
			end
			claimed[single], response = minted_gear, { rewards = rewards }
			details[1] = "PENANCE claim saved " .. single .. " items=" .. #rewards
		else
			local ids = type(body) == "table" and body.rewardIds
			if type(ids) ~= "table" or #ids == 0 then
				return nil, "malformed body"
			end
			local batch = {}
			for _, id in ipairs(ids) do
				if type(id) ~= "string" or batch[id] then
					return nil, "malformed body"
				end
				local rewards, minted_gear = claim_bundle(id, reserved)
				if rewards then
					batch[id], claimed[id] = { claim = rewards }, minted_gear
					details[#details + 1] = "PENANCE claim saved " .. id .. " items=" .. #rewards
				else
					batch[id] = { issue = minted_gear }
					log("PENANCE claim refused " .. penance_name(id) .. " (" .. minted_gear .. ")")
				end
			end
			if not next(claimed) then
				return nil, "no claimable bundle"
			end
			response = { claimBatch = batch }
		end
		return function(draft)
			draft.penances = draft.penances or {}
			draft.penances.claimed = draft.penances.claimed or {}
			for id, minted_gear in pairs(claimed) do
				draft.penances.claimed[id] = minted_gear
			end
		end,
			{ status = 200, body = response },
			details
	end
	-- The penance track's tier claim (penance_overview_view.lua:1950-1987, backend tier = index - 1;
	-- tracks.lua:54-65): the tier after the last claimed one, which the served xp reaches. The response's
	-- item rewards become gear (penance_overview_view.lua:3559-3574; items.lua:2000-2005); online the
	-- server mints them, so the uuids are FullSolo's.
	local function claim_penance_tier(tier)
		if not penance_tiers then
			return nil, "penance track uncaptured"
		end
		local xp, rewarded = penance_progress()
		if tier ~= rewarded + 1 or tier >= reached_tiers(penance_tiers, xp) then
			log("PENANCE track tier " .. tier .. " refused (tier not claimable)")
			return nil, "tier not claimable"
		end
		local _, masters = tier_rewards(penance_tiers[tier + 1])
		local rewards, minted_gear = grant_items(masters, {})
		if not rewards then
			log("PENANCE track tier " .. tier .. " refused (" .. minted_gear .. ")")
			return nil, minted_gear
		end
		return function(draft)
			draft.penances = draft.penances or {}
			draft.penances.track = draft.penances.track or {}
			draft.penances.track[tostring(tier)] = minted_gear
		end, { status = 200, body = { rewards = rewards } }, {
			"PENANCE track tier " .. tier .. " saved items=" .. #rewards,
		}
	end

	-- tracks.lua:54-65 POST /data/<account>/tracks/<id>/tiers/<tier>: the client claims tiers in order up to
	-- the last its xp reaches (mastery_service.lua:527-604; mastery.lua:657-673) and does not read the
	-- response, which is unobserved; FullSolo answers an empty body. Rewards of claimed tiers need no grant:
	-- the mastery rewards are unlocks the client derives from claimed tiers. The penance track's tiers grant
	-- items (claim_penance_tier).
	local tracks_prefix = "/data/" .. account .. "/tracks/"
	local function claim(path)
		if not store.enabled then
			return nil, "save disabled"
		end
		local id, tier = path:sub(#tracks_prefix + 1):match("^(" .. UUID .. ")/tiers/(%d+)$")
		if id == PENANCE_TRACK then
			return claim_penance_tier(tonumber(tier))
		end
		local track = id and mastery_tracks[id]
		if not track then
			return nil, "not a mastery or penance tier"
		end
		tier = tonumber(tier)
		local xp, rewarded = progress(id)
		if tier ~= rewarded + 1 or tier >= mastery_level(track, xp) then
			return nil, "tier not claimable"
		end
		return function(draft)
			draft.mastery = draft.mastery or {}
			draft.mastery[id] = { xp = xp, rewarded = tier }
		end, { status = 200, body = {} }
	end
	-- backend/mastery.lua:10-24 PUT /data/<account>/account/traits/<category>/<name, / as %2F>/tiers/<rank>,
	-- one rank per request, response unread. The mastery view's rules (mastery_view.lua:866-905,1120-1131;
	-- mastery.lua:131-209,559-650): the next valid rank above the highest seen one; its tierCosts within the
	-- mastery points of claimed tiers (capped at what every rank of the category costs) less the points
	-- spent; a rank the spent points unlock by tierThresholds.
	local traits_prefix = "/data/" .. account .. "/account/traits/"
	local function buy_blessing(path)
		if not store.enabled then
			return nil, "save disabled"
		end
		local category, encoded, rank = path:sub(#traits_prefix + 1):match("^([%w_]+)/([^/?]+)/tiers/(%d+)$")
		local book = category and data.account_traits[category]
		if type(book) ~= "table" or type(book.stickerBook) ~= "table" or not natural(book.numRanks) then
			return nil, "unknown category"
		end
		local track = track_by_category[category]
		if not track then
			return nil, "no mastery track"
		end
		local name = encoded:gsub("%%2[Ff]", "/")
		if not natural(book.stickerBook[name]) or type(catalogue[name]) ~= "table" then
			return nil, "unknown blessing"
		end
		local tier_costs, thresholds = data.crafting_trait_costs.tierCosts, data.crafting_trait_costs.tierThresholds
		if type(tier_costs) ~= "table" or type(thresholds) ~= "table" then
			return nil, "uncaptured cost"
		end
		local function cost(value)
			return natural(tier_costs[tostring(value)]) and tier_costs[tostring(value)] or 0
		end
		local saved = store.state.blessings and store.state.blessings[category] or {}
		local spent, count, ranks, highest = 0, 0, {}, 0
		for trait, mask in pairs(book.stickerBook) do
			if natural(mask) and type(catalogue[trait]) == "table" then
				count = count + 1
				for value = 1, book.numRanks do
					local status = blessing_status(mask, saved[trait], value)
					if status == "seen" then
						spent = spent + cost(value)
					end
					if trait == name and status ~= "invalid" then
						ranks[#ranks + 1] = value
						if status == "seen" then
							highest = #ranks
						end
					end
				end
			end
		end
		rank = tonumber(rank)
		if #ranks == 0 or highest == #ranks or ranks[highest + 1] ~= rank then
			return nil, "rank not next"
		end
		local every = 0
		for value = 1, 4 do
			every = every + cost(value)
		end
		local _, _, points = mastery_unlocks(track, select(2, progress(track.id)))
		if cost(rank) > math.min(points, count * every) - spent then
			return nil, "not enough mastery points"
		end
		local unlocked = 1
		if spent > 0 then
			for _ in pairs(thresholds) do
				unlocked = unlocked + 1
			end
			unlocked = unlocked - 1
			for value = 1, unlocked do
				local threshold = thresholds[tostring(value)]
				if natural(threshold) and spent < threshold then
					unlocked = value - 1
					break
				end
			end
		end
		if rank > unlocked then
			return nil, "rank locked"
		end
		return function(draft)
			local entry = section(draft, "blessings", category)
			entry[name] = (entry[name] or 0) + 2 ^ (rank - 1)
		end, { status = 200, body = {} }
	end
	-- crafting.lua:56-60 GET /data/crafting/items/<url-encoded master>/meta, read as perks[rank].perks
	-- (view_element_perks_item.lua:264-318,419-445). FullSolo serves the item's stores.perk_pool at every
	-- rank; the server's pools per rank are unobserved.
	local function crafting_meta(path)
		local encoded = path:match("^/data/crafting/items/([^/?]+)/meta$")
		if not encoded then
			return nil, "unsupported crafting read"
		end
		if not stores then
			return nil, "stores unavailable"
		end
		local master_id = encoded:gsub("%%(%x%x)", function(hex)
			return string.char(tonumber(hex, 16))
		end)
		local pool = stores.perk_pool(catalogue, master_id)
		if not pool or #pool == 0 then
			return nil, "no perk pool"
		end
		local perks = {}
		for rank = 1, 4 do
			perks[rank] = { perks = copy(pool) }
		end
		return { status = 200, body = { perks = perks } }
	end
	-- Reads without a captured response of their own: GET /tracks/<id> serves the mastery list's track and
	-- GET /data/<account>/trackstate/<id>?errorOnEmpty=false its state (tracks.lua:18-52; mastery_service.lua:
	-- 397-417 reads both after a claim); GET /data/<account>/account/traits/<category> serves the sticker
	-- book's captured category (crafting.lua:62-73, sent without the sticker-book cache).
	local trackstate_prefix = "/data/" .. account .. "/trackstate/"
	-- hub_session.lua:35-39 GET /hub/config; the hub host reads body.circumstanceName as the hub's
	-- circumstance (mechanism_hub.lua:172-179). Online the hub server syncs the name instead
	-- (mechanism_hub.lua:43-47,399-409) and no capture holds this response; FullSolo answers with the name
	-- FullSoloProbe recorded from that sync. The server's own answer is unobserved. A name the running game
	-- has no template for (CircumstanceTemplates, network_lookup.lua:14,170) stays denied, so the hub keeps
	-- its `default` fallback (mechanism_hub.lua:180-186).
	local function hub_config()
		local name = data.hub_circumstance and data.hub_circumstance.circumstance_name
		if not name or not game_require then
			return nil
		end
		local ok, templates = pcall(game_require, "scripts/settings/circumstance/circumstance_templates")
		if not ok or type(templates) ~= "table" or type(templates[name]) ~= "table" then
			log("DATA hub circumstance " .. name .. " has no circumstance template")
			return nil
		end
		return { status = 200, body = { circumstanceName = name } }
	end
	local function derived_route(path)
		if path == "/hub/config" then
			return hub_config()
		end
		-- version_check.lua:12-34 sends the client's own version in the query. A capture's answer is served for
		-- the recorded query only; data from the game's cache (tools/cache_data.py, issue #27) has no recorded
		-- version, so its answer carries the bare path and serves every version: no server is left to refuse one.
		if
			path:match("^/game%-version/status%?")
			and manifest.files["version_status.json"].request_path == "/game-version/status"
		then
			return { status = 200, body = copy(data.version_status) }
		end
		-- grudge_marks.lua:6-16 returns the response body. PacingManager's poll
		-- (pacing_manager.lua:1338-1357) honors use_local and keeps the bundled rules
		-- and templates; no live service configuration is reproduced here. It only asks
		-- for a key of the bundled configs (grudge_marks_utils.lua:41-60 at 53cc427f).
		local prefix = "/data/grudge-marks/settings/"
		if path:sub(1, #prefix) == prefix then
			local key = path:sub(#prefix + 1)
			key = key:match("^([%w_]+)%?version=[%w._%%-]+$") or key
			local ok, configs = false, nil
			if game_require then
				ok, configs = pcall(game_require, "scripts/settings/boss/grudge_marks/grudge_marks_configs")
			end
			if ok and type(configs) == "table" and type(configs[key]) == "table" then
				return { status = 200, body = { use_local = true } }
			end
		end
		local id = path:match("^/tracks/(" .. UUID .. ")$")
		if id and mastery_tracks[id] then
			return { status = 200, body = copy(mastery_tracks[id]) }
		end
		id = path:sub(1, #trackstate_prefix) == trackstate_prefix
			and path:sub(#trackstate_prefix + 1):match("^(" .. UUID .. ")%?errorOnEmpty=false$")
		local entry = id and mastery_tracks[id] and served_track_state(id, copy(track_states[id]))
		if entry then
			return { status = 200, body = { track = entry } }
		end
		local category = path:sub(1, #traits_prefix) == traits_prefix
			and path:sub(#traits_prefix + 1):match("^([%w_]+)$")
		local book = category and data.account_traits[category]
		if type(book) == "table" and type(book.stickerBook) == "table" then
			return { status = 200, body = sticker_book(category, copy(book)) }
		end
	end

	ctx.commendation_update = commendation_update
	ctx.rewards_prefix = rewards_prefix
	ctx.reward_bundles = reward_bundles
	ctx.claim_rewards = claim_rewards
	ctx.tracks_prefix = tracks_prefix
	ctx.claim = claim
	ctx.traits_prefix = traits_prefix
	ctx.buy_blessing = buy_blessing
	ctx.crafting_meta = crafting_meta
	ctx.trackstate_prefix = trackstate_prefix
	ctx.derived_route = derived_route
end

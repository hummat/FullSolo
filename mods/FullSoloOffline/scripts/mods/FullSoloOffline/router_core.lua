-- FullSoloOffline router part: the shared served state: operatives, gear, journey and access lists, threat levels,
-- levels, captured routes, the selection, mastery and penance progress, served gear, denials and saves. router.lua
-- loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local CREATED_DIFFICULTY = lib.CREATED_DIFFICULTY
	local MISSION_TEMPLATES = lib.MISSION_TEMPLATES
	local PENANCE_TRACK = lib.PENANCE_TRACK
	local Router = lib.Router
	local UUID = lib.UUID
	local catalogued = lib.catalogued
	local copy = lib.copy
	local cosmetic_item = lib.cosmetic_item
	local created_access = lib.created_access
	local dress_weapon = lib.dress_weapon
	local flag = lib.flag
	local indexes = lib.indexes
	local level_curve = lib.level_curve
	local level_of = lib.level_of
	local natural = lib.natural
	local penance_gear = lib.penance_gear
	local penance_track = lib.penance_track
	local penance_xp = lib.penance_xp
	local progress_access = lib.progress_access
	local rule_access = lib.rule_access
	local threat_after = lib.threat_after
	local threat_index = lib.threat_index
	local tier_rewards = lib.tier_rewards
	local track_progress = lib.track_progress
	local Promise = ctx.Promise
	local caller_state = ctx.caller_state
	local data = ctx.data
	local game_require = ctx.game_require
	local log = ctx.log
	local manifest = ctx.manifest
	local notify = ctx.notify
	local store = ctx.store

	local account = data.authentication.sub
	local operatives, operative_index = indexes.operatives(data)
	local gear = indexes.gear(data)
	local offers, offer_gear = indexes.offers(data)
	local cosmetics_stores, cosmetic_offers = indexes.cosmetics(data)
	-- Purchased gear joins the captured page without a next link (gear.lua:22-32 reads all pages).
	local last_gear_page
	for name, body in pairs(data) do
		if
			name:match("^gear_page_%x+$") and not (type(body._links) == "table" and type(body._links.next) == "table")
		then
			last_gear_page = last_gear_page == nil and name or false
		end
	end
	local captured_xp, progressed = {}, {}
	for _, entry in ipairs(data.progression.progressionInfo) do
		if type(entry) == "table" and type(entry.id) == "string" then
			captured_xp[entry.id] = tonumber(entry.currentXp)
			progressed[entry.id] = true
		end
	end
	-- backend_utilities.lua:237-283 prefixes /data/<account>/characters to per-operative paths.
	local character_prefix = "/data/" .. account .. "/characters/"
	-- Operatives created offline live in the save; Router.validate_state has checked them.
	local function created_entries()
		return store.state.created or {}
	end
	local function created(id)
		local entry = created_entries()[id]
		return entry and entry.character
	end
	-- Captured operatives deleted offline (save field `deleted`) stay out of every answer, and requests
	-- naming one are denied as for an unknown id. Their ids stay taken.
	local function deleted(id)
		return store.state.deleted ~= nil and store.state.deleted[id] == true
	end
	local function operative(id)
		return operatives[id] and not deleted(id) and operatives[id] or created(id)
	end
	-- The list's entries whose id names no deleted operative, in order; captured_listed() is the captured
	-- operatives still served.
	local function without_deleted(list)
		local kept = {}
		for _, entry in ipairs(list) do
			if not (type(entry) == "table" and deleted(entry.id)) then
				kept[#kept + 1] = entry
			end
		end
		return kept
	end
	local function captured_listed()
		return without_deleted(data.characters.characters)
	end
	local function created_ids()
		local ids = {}
		for id in pairs(created_entries()) do
			ids[#ids + 1] = id
		end
		table.sort(ids)
		return ids
	end
	-- Logs name operatives by their place in the served list (created ones follow the captured ones).
	local function index_of(id)
		if operative_index[id] then
			return operative_index[id]
		end
		for index, other in ipairs(created_ids()) do
			if other == id then
				return #data.characters.characters + index
			end
		end
	end
	local function gear_item(uuid)
		local added = store.state.gear_added
		if gear[uuid] or (added and added[uuid]) then
			return gear[uuid] or added[uuid]
		end
		for _, entry in pairs(created_entries()) do
			if entry.gear[uuid] then
				return entry.gear[uuid]
			end
		end
		local cosmetics = store.state.cosmetics
		if cosmetics and cosmetics[uuid] then
			return cosmetic_item(data.master_items_download, cosmetics[uuid])
		end
		local minted = store.state.master_gear
		if minted and minted[uuid] then
			return cosmetic_item(data.master_items_download, minted[uuid])
		end
		return store.state.penances and penance_gear(data.master_items_download, store.state.penances)[uuid]
	end
	-- FullSolo's creation template: the server-filled cosmetics of the first captured operative without a
	-- progression entry (a new one, profile_utils.lua:80-82); without one the client shows its fallback items.
	local template_inventory = {}
	for _, character in ipairs(data.characters.characters) do
		if not progressed[character.id] then
			for slot, uuid in pairs(character.inventory) do
				if gear[uuid] then
					template_inventory[slot] = gear[uuid].masterDataInstance.id
				end
			end
			break
		end
	end
	local function access_body(id)
		local body = data["character_access." .. tostring(id)]
		return type(body) == "table" and type(body.access) == "table" and body or nil
	end
	-- A created operative's journey GETs (mission_board.lua:241-292): an access list created_access derives
	-- from a captured list, the selected operative's first, and the difficulty and skip answers the record's
	-- created operative was served. Without any captured list, from FullSolo's rule (rule_access) over the served
	-- campaigns list and the client's mission templates, built when first needed: the templates load with the
	-- main menu (missions.lua). Without either, creation is denied. Online a new operative
	-- starts the player journey at its first mission until it skips the journey in the hub's popup
	-- (mechanism_hub.lua:219-266). Creation saves an empty player-journey entry in `campaigns` for that, and
	-- the skip and won journey missions fill it. Operatives created by FullSolo 0.4 or earlier have no such
	-- entry and keep the access of an operative created online with the journey skipped (issue #28).
	local created_journey, skipped_journey
	local journey_source = access_body(data.selected_character)
	for _, character in ipairs(data.characters.characters) do
		journey_source = journey_source or access_body(character.id)
	end
	local function set_journey(access)
		created_journey = {
			["/access"] = { status = 200, body = { access = created_access(access, false) } },
			["/difficulty"] = { status = 200, body = copy(CREATED_DIFFICULTY) },
			["/campaigns/player-journey/skip"] = { status = 200, body = { skippable = true } },
		}
		skipped_journey = { access = created_access(access, true) }
	end
	if journey_source then
		set_journey(journey_source.access)
	end
	-- created_journey, or nil while neither a captured list nor the rule's inputs are available.
	local function journey()
		if not created_journey and game_require and data.campaigns then
			local ok, templates = pcall(game_require, MISSION_TEMPLATES)
			local access = ok and rule_access(data.campaigns, templates)
			if access then
				set_journey(access)
				log("JOURNEY access list from FullSolo's rule entries=" .. #access)
			end
		end
		return created_journey
	end
	local function journey_from_start(id)
		local saved = store.state.campaigns and store.state.campaigns[id]
		return saved ~= nil and saved["player-journey"] ~= nil
	end
	-- A created operative's access body before saved story progress, or nil.
	local function created_access_body(id)
		if not journey() then
			return nil
		end
		return journey_from_start(id) and created_journey["/access"].body or skipped_journey
	end
	local story_index = indexes.story(data)
	-- An operative's access list as served, saved story progress included, or nil.
	local function access_list(id)
		local body = access_body(id)
		if created(id) then
			body = created_access_body(id)
		end
		if not body then
			return nil
		end
		local saved = store.state.campaigns and store.state.campaigns[id]
		return progress_access(copy(body.access), saved or {})
	end
	-- Threat level progress (issue #29): the difficulty answer an operative is served (saved progress, else
	-- the captured answer, else for a created operative the record's created one) and the answer after a
	-- mission by threat_after.
	local function served_difficulty(id)
		local saved = store.state.difficulty and store.state.difficulty[id]
		if saved then
			return saved
		end
		local body = data["character_difficulty." .. tostring(id)]
		if type(body) == "table" and type(body.difficulty) == "table" then
			return body.difficulty
		end
		return created(id) and journey() and created_journey["/difficulty"].body.difficulty or nil
	end
	local function threat_progress(id, result, challenge, resistance)
		local difficulty = served_difficulty(id)
		local index = difficulty and threat_index(difficulty.current)
		if not index then
			log("THREAT unchanged (no difficulty answer)")
			return nil
		end
		local ids, others = created_ids(), 0
		for _, character in ipairs(captured_listed()) do
			ids[#ids + 1] = character.id
		end
		for _, other in ipairs(ids) do
			local answer = other ~= id and served_difficulty(other)
			local level = answer and threat_index(answer.current)
			if level and level > index then
				others = others + 1
			end
		end
		return threat_after(difficulty, result, challenge, resistance, others)
	end
	-- Without a usable curve, saved XP only moves the captured entry and no level changes.
	local curve, curve_problem = level_curve(data)
	-- Sets an entry's level fields from a saved total along the curve. Returns false instead of
	-- lowering the entry's level. The server's level-up PUT and its level rewards (progression.lua:66-83,
	-- progression_manager.lua:973-991) are not reproduced: entries never wait at neededXpForNextLevel 0.
	-- talentPoints = level is FullSolo's rule: the client takes the points from this entry only
	-- (profile_utils.lua:81,655; talent_builder_view.lua:1378-1383) and every captured level-30 entry
	-- holds 30. The server's rule below level 30 is unknown; captured points are never lowered.
	local function level_entry(entry, xp)
		---@cast curve -nil -- Callers run level_entry only with a curve.
		local level = level_of(curve, xp)
		if level < (entry.currentLevel or 1) then
			return false
		end
		entry.currentLevel = level
		entry.currentXp = xp
		entry.currentXpInLevel = xp - curve[level]
		entry.neededXpForNextLevel = curve[level + 1] and curve[level + 1] - xp or -1
		entry.eligibleForLevel = false
		entry.talentPoints = math.max(tonumber(entry.talentPoints) or 0, level)
		return true
	end
	local routes, route_names = {}, {}
	-- With a disabled store the selection lives in router memory only. A deleted selection falls back to
	-- the first served operative, which the client also picks when the selected id is not listed
	-- (profiles_service.lua:57-67); with none left it is nil, as for an account without operatives.
	ctx.selected_id = data.selected_character
	local function selection()
		local id = ctx.selected_id
		if store.enabled then
			id = store.state.selected_character or data.selected_character
		end
		if operative(id) then
			return id
		end
		local first = captured_listed()[1]
		return first and first.id or created_ids()[1]
	end
	local catalogue_url = data.master_items_metadata.playerItems.href
	for name, body in pairs(data) do
		local source = manifest.files[name .. ".json"]
		if source.kind == "http" then
			local is_url = name == "master_items_download"
			local key = Router.normalize(source.request_path, is_url)
			if not key or (is_url and source.request_path ~= catalogue_url) then
				log("DATA refused manifest/" .. name .. "/request_path mismatch")
				return false
			end
			-- Validated: a keyed entry's request names exactly its own operative.
			local owner = not is_url and Router.character_id(source.request_path) or nil
			local route = (is_url and "url " or "title ")
				.. "GET "
				.. (owner and ("character=" .. owner .. " ") or "")
				.. key
			routes[route] =
				{ status = source.envelope.status, response_time = source.envelope.response_time, body = body }
			route_names[route] = name
		end
	end
	-- Track ids the dataset holds (Router.load track_<id>, track_state_<id>). Their requests name
	-- no operative and are the same for every one, created operatives included.
	local tracks = {}
	for name in pairs(data) do
		local id = name:match("^track_(" .. UUID .. ")$") or name:match("^track_state_(" .. UUID .. ")$")
		if id then
			tracks[id] = true
		end
	end
	-- Weapon mastery (issue #9): tracks of the mastery list, their captured states and saved progress over
	-- them. Every listed track's own GETs may be served (mastery_route), so their ids are known ids.
	local mastery_tracks, track_by_pattern, track_by_category = indexes.tracks(data)
	local track_states = indexes.track_states(data)
	for id in pairs(mastery_tracks) do
		tracks[id] = true
	end
	-- Served progress: saved xp and claimed tier never lower the captured ones, so a save stays valid after
	-- a game-data re-sync brings a newer capture with more online progress (tools/resync.py GAME_DATA).
	local function progress(id)
		local xp, rewarded = track_progress(track_states[id])
		local saved = store.state.mastery and store.state.mastery[id]
		if saved then
			return math.max(xp, saved.xp), math.max(rewarded, saved.rewarded)
		end
		return xp, rewarded
	end
	-- Penances (issue #11): the captured penances, the penance track and the save field `penances`.
	local penance_index = indexes.penances(data)
	local penance_tiers, _, penance_rewarded = penance_track(data)
	local function penance_state()
		return store.state.penances or {}
	end
	-- The served penance track xp and last claimed tier.
	local function penance_progress()
		local saved, rewarded = penance_state(), penance_rewarded or -1
		for key in pairs(saved.track or {}) do
			rewarded = math.max(rewarded, tonumber(key))
		end
		return penance_xp(data, penance_index, saved), rewarded
	end
	-- The penance track state as served, claims holding each tier's reward names as the captured ones do.
	local function served_penance_track(entry)
		local saved = store.state.penances
		if not saved or not penance_tiers or type(entry) ~= "table" then
			return entry
		end
		if type(entry.state) ~= "table" then
			entry.state = {}
		end
		if type(entry.claims) ~= "table" then
			entry.claims = {}
		end
		entry.state.xpTracked, entry.state.rewarded = penance_progress()
		for key in pairs(saved.track or {}) do
			entry.claims[key] = (tier_rewards(penance_tiers[tonumber(key) + 1]))
		end
		return entry
	end
	-- A track state entry as served: the served xp and claimed tier over the captured entry, or a new entry
	-- with the captured entries' fields. Claims are the captured ones plus the tiers FullSolo claimed beyond
	-- them, each holding all its rewards as claimed, the claims the client reads per tier
	-- (mastery_service.lua:180-192), so it never claims their rewards separately.
	local function served_track_state(id, entry)
		if id == PENANCE_TRACK then
			return served_penance_track(entry)
		end
		if not (store.state.mastery and store.state.mastery[id] and mastery_tracks[id]) then
			return entry
		end
		entry = entry or { id = id, characters = {}, claims = {}, state = { rewardedNodes = {} } }
		if type(entry.state) ~= "table" then
			entry.state = {}
		end
		if type(entry.claims) ~= "table" then
			entry.claims = {}
		end
		local xp, rewarded = progress(id)
		entry.state.xpTracked, entry.state.rewarded = xp, rewarded
		local _, captured_rewarded = track_progress(track_states[id])
		for tier = captured_rewarded + 1, rewarded do
			local rewards, names = mastery_tracks[id].tiers[tier + 1].rewards, {}
			for name in pairs(type(rewards) == "table" and rewards or {}) do
				names[#names + 1] = name
			end
			table.sort(names)
			entry.claims[tostring(tier)] = names
		end
		return entry
	end
	-- A sticker-book category as served: saved bought ranks set as seen (crafting.lua:62-90).
	local function sticker_book(category, book)
		local saved = store.state.blessings and store.state.blessings[category]
		if not saved or type(book) ~= "table" or type(book.stickerBook) ~= "table" then
			return book
		end
		for name, bits in pairs(saved) do
			local mask = book.stickerBook[name]
			for rank = 1, natural(mask) and book.numRanks or 0 do
				if flag(bits, rank - 1) and not flag(mask, rank - 1) then
					mask = mask + 2 ^ (rank - 1)
				end
			end
			book.stickerBook[name] = mask
		end
		return book
	end
	-- Gear as served (issue #8): crafted overrides fields over the captured, bought or created item, nil
	-- once sacrificed or while the catalogue lacks its item (catalogued, issue #4).
	local function removed(uuid)
		return store.state.gear_removed ~= nil and store.state.gear_removed[uuid] == true
	end
	local function apply_crafted(uuid, item)
		local crafted = store.state.gear_crafted and store.state.gear_crafted[uuid]
		if crafted and type(item.masterDataInstance) == "table" then
			if type(item.masterDataInstance.overrides) ~= "table" then
				item.masterDataInstance.overrides = {}
			end
			for field, value in pairs(crafted) do
				item.masterDataInstance.overrides[field] = copy(value)
			end
		end
		return item
	end
	-- Weapon cosmetics applied offline (issue #14) over the crafted item.
	local function apply_cosmetics(uuid, item)
		local state = store.state
		return dress_weapon(
			item,
			state.weapon_skins and state.weapon_skins[uuid],
			state.weapon_trinkets and state.weapon_trinkets[uuid]
		)
	end
	-- Gear left out of every answer: sacrificed, its item missing from the catalogue, or owned by a deleted
	-- operative (gear_service.lua:109-119 drops such gear from the client's cache).
	local function hidden(uuid, item)
		return removed(uuid)
			or type(item.characterId) == "string" and deleted(item.characterId)
			or not catalogued(data.master_items_download, item)
	end
	local function served_gear(uuid)
		local item = gear_item(uuid)
		if not item or hidden(uuid, item) then
			return nil
		end
		return apply_cosmetics(uuid, apply_crafted(uuid, copy(item)))
	end
	-- Issue #4: each master id the catalogue lacks that captured or saved gear uses, logged once at startup
	-- with its gear count (master ids are game data, not account data).
	do
		local counts, masters = {}, {}
		local function note(uuid, item)
			local instance = type(item) == "table" and item.masterDataInstance
			local master = type(instance) == "table" and instance.id
			if type(master) == "string" and not removed(uuid) and not catalogued(data.master_items_download, item) then
				if not counts[master] then
					masters[#masters + 1] = master
				end
				counts[master] = (counts[master] or 0) + 1
			end
		end
		for uuid, item in pairs(gear) do
			note(uuid, item)
		end
		for uuid, item in pairs(store.state.gear_added or {}) do
			note(uuid, item)
		end
		for _, entry in pairs(created_entries()) do
			for uuid, item in pairs(entry.gear) do
				note(uuid, item)
			end
		end
		for uuid, item in pairs(penance_gear(data.master_items_download, store.state.penances)) do
			note(uuid, item)
		end
		table.sort(masters)
		for _, master in ipairs(masters) do
			log(
				"GEAR unavailable master="
					.. master
					.. " items="
					.. counts[master]
					.. " (catalogue lacks it; kept in the save, not served)"
			)
		end
	end
	local first_denial = true
	local function denied(method, path, reason)
		local state, caller = caller_state()
		local safe = Router.display_path(path)
		log(
			"REQUEST "
				.. method
				.. " "
				.. safe
				.. " denied "
				.. (reason and "(" .. reason .. ") " or "")
				.. "state="
				.. state
		)
		if first_denial then
			first_denial = false
			log("FIRST denied caller=" .. caller .. " state=" .. state)
		end
		return Promise.rejected({ code = 400, description = "FullSoloOffline denied " .. method .. " " .. safe })
	end
	-- The game's promise settles only after store:commit; save.lua logs SAVE wrote/write failed. `details`
	-- are lines logged after the commit; `notice` tells the player in game that a change of theirs was saved.
	-- A failed write always gets a notice.
	local function save(label, mutate, value, details, notice)
		local state = select(1, caller_state())
		if not store:commit(mutate) then
			log(label .. " rejected (save write failed) state=" .. state)
			notify("FullSolo could not write the local save; the change was not kept")
			return Promise.rejected({ code = 400, description = "FullSoloOffline save write failed" })
		end
		log(label .. " saved state=" .. state)
		for _, line in ipairs(details or {}) do
			log(line)
		end
		if notice then
			notify(notice)
		end
		return Promise.resolved(value)
	end

	ctx.account = account
	ctx.gear = gear
	ctx.offers = offers
	ctx.offer_gear = offer_gear
	ctx.cosmetics_stores = cosmetics_stores
	ctx.cosmetic_offers = cosmetic_offers
	ctx.last_gear_page = last_gear_page
	ctx.captured_xp = captured_xp
	ctx.character_prefix = character_prefix
	ctx.created_entries = created_entries
	ctx.created = created
	ctx.deleted = deleted
	ctx.operative = operative
	ctx.without_deleted = without_deleted
	ctx.captured_listed = captured_listed
	ctx.created_ids = created_ids
	ctx.index_of = index_of
	ctx.gear_item = gear_item
	ctx.template_inventory = template_inventory
	ctx.access_body = access_body
	ctx.journey = journey
	ctx.journey_from_start = journey_from_start
	ctx.created_access_body = created_access_body
	ctx.story_index = story_index
	ctx.access_list = access_list
	ctx.threat_progress = threat_progress
	ctx.curve = curve
	ctx.curve_problem = curve_problem
	ctx.level_entry = level_entry
	ctx.routes = routes
	ctx.route_names = route_names
	ctx.selection = selection
	ctx.catalogue_url = catalogue_url
	ctx.tracks = tracks
	ctx.mastery_tracks = mastery_tracks
	ctx.track_by_pattern = track_by_pattern
	ctx.track_by_category = track_by_category
	ctx.track_states = track_states
	ctx.progress = progress
	ctx.penance_index = penance_index
	ctx.penance_tiers = penance_tiers
	ctx.penance_state = penance_state
	ctx.penance_progress = penance_progress
	ctx.served_track_state = served_track_state
	ctx.sticker_book = sticker_book
	ctx.apply_crafted = apply_crafted
	ctx.apply_cosmetics = apply_cosmetics
	ctx.hidden = hidden
	ctx.served_gear = served_gear
	ctx.denied = denied
	ctx.save = save
end

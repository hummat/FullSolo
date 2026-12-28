-- FullSoloOffline router part: the router object Router.new returns, with FullSolo's end-of-mission reward rule.
-- router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- FullSolo's own end-of-mission amounts for challenge 1-5, not the server's: its formula is unknown.
-- Challenges 2-5 take the median credits and xp the online mission board offered at that challenge
-- (tools/records.py summary over the first record, 188 missions; mission_board.lua:7-17). The board
-- offered no challenge 1 mission, so challenge 1 repeats challenge 2.
local REWARD_CREDITS = { 4180, 4180, 7440, 14820, 19950 }
local REWARD_XP = { 2000, 2000, 3100, 4250, 5450 }
-- Weapon mastery xp a won mission of size 1 adds to each equipped weapon's track, by challenge. Four online wins
-- at challenge 3 (record of 2026-12-09) each paid 19200 per weapon whatever their circumstance, play time or
-- kills, as did seven shared on 2026-12-22. The same reports hold a win at challenge 2, which paid 14400, and one at
-- challenge 4, which paid 24000. op_train at challenge 2 (mission size 0.45, shared report of 2026-12-18) paid 6480,
-- 0.45 times 14400, so mastery scales with the size as the board's credits and xp do (missions.lua STORY_SIZE).
-- Challenge 5 is unobserved and continues the line of 4800 per challenge; challenge 1 repeats challenge 2.
local MASTERY_XP = { 14400, 14400, 19200, 24000, 28800 }
-- A lost mission pays half its win's credits, experience and mastery xp times the share of the mission's path the
-- team completed, without the flat experience a win includes (missions.lua STORY_SIZE), and no weapon. Credits and
-- experience round to 5, mastery xp down. This fits the three losses known, all at challenge 3: two in the report
-- shared on 2026-12-26 and, if its event circumstance paid half the base, the one in the record of 2026-12-09.
local LOSS_SHARE, FLAT_XP = 0.5, 100
local function round5(value)
	return 5 * math.floor(value / 5 + 0.5)
end

-- Builds the router over the shared context once every other part has registered.
return function(ctx)
	local UUID = lib.UUID
	local contract_gain = lib.contract_gain
	local copy = lib.copy
	local indexes = lib.indexes
	local inventories = lib.inventories
	local level_of = lib.level_of
	local section = lib.section
	local story_campaign = lib.story_campaign
	local threat_log = lib.threat_log
	local Promise = ctx.Promise
	local access_list = ctx.access_list
	local account = ctx.account
	local caller_state = ctx.caller_state
	local captured_xp = ctx.captured_xp
	local catalogue = ctx.catalogue
	local current_contract = ctx.current_contract
	local curve = ctx.curve
	local curve_problem = ctx.curve_problem
	local data = ctx.data
	local denied = ctx.denied
	local expedition_routes = ctx.expedition_routes
	local grant = ctx.grant
	local havoc = ctx.havoc
	local index_of = ctx.index_of
	local last_gear_page = ctx.last_gear_page
	local log = ctx.log
	local manifest = ctx.manifest
	local notify = ctx.notify
	local operative = ctx.operative
	local operative_level = ctx.operative_level
	local penance_index = ctx.penance_index
	local penance_state = ctx.penance_state
	local progress = ctx.progress
	local request = ctx.request
	local save = ctx.save
	local selection = ctx.selection
	local served_gear = ctx.served_gear
	local store = ctx.store
	local stores = ctx.stores
	local story_index = ctx.story_index
	local taken = ctx.taken
	local threat_progress = ctx.threat_progress
	local track_by_pattern = ctx.track_by_pattern
	local wallet_owner = ctx.wallet_owner

	local rewarded = setmetatable({}, { __mode = "k" })
	log(curve and "DATA leveling curve levels=" .. #curve or "DATA leveling disabled (" .. curve_problem .. ")")
	log("DATA manifest_sha256=" .. manifest.manifest_sha256 .. " capture_sha256=" .. manifest.capture_sha256)
	return {
		authentication = function()
			local auth = copy(data.authentication)
			auth.vivox_token = nil -- Chat is disabled; redacted credentials must not be replayed.
			return auth
		end,
		account_id = account,
		-- Penances the tracking hook (penances.lua) may enable: the ones the capture holds incomplete, the
		-- mission host computes and the save has not completed. Nil and a reason when progress cannot be saved.
		penances_trackable = function()
			if not store.enabled then
				return nil, "save disabled"
			end
			local result, saved = {}, penance_state().completed or {}
			for id, penance in pairs(penance_index) do
				if penance.server and not penance.complete and not saved[id] then
					result[id] = true
				end
			end
			return result
		end,
		title_request = function(_, path, options)
			return request(path, options, false)
		end,
		url_request = function(_, path, options)
			return request(path, options, true)
		end,
		-- account.lua:38-42,108-117: selection is a PUT whose response is discarded. Any captured
		-- operative is accepted; account/data/core reflects it afterwards.
		select_character = function(_, character_id)
			if not operative(character_id) then
				return denied("PUT", "/data/" .. account .. "/account/data/core")
			end
			if character_id == selection() then
				log("SELECT operative resolved locally (unchanged) state=" .. select(1, caller_state()))
				return Promise.resolved(nil)
			end
			if not store.enabled then
				ctx.selected_id = character_id
				log("SELECT operative resolved locally (changed) state=" .. select(1, caller_state()))
				return Promise.resolved(nil)
			end
			return save("SELECT operative index=" .. index_of(character_id), function(draft)
				draft.selected_character = character_id
			end, nil)
		end,
		-- A won expedition's statistics (issue #36; expedition_routes.played): node_id of the served track, loot
		-- the run's natural loot figure, danger the mission's danger name or nil. Returns true, or nil and a
		-- reason without ids; never throws.
		expedition_played = function(node_id, loot, danger)
			return expedition_routes.played(node_id, loot, danger)
		end,
		-- FullSolo's reward rule (local-save-design §4), called once per finished mission with the
		-- game mode as `mission`; materials = { plasteel = n, diamantine = n } as the tactical overlay
		-- counts them. A repeated call for the same mission grants nothing; mission_seq counts grants.
		-- board: missions.lua's reward of the board entry the mission was started from ({ credits, xp,
		-- circumstance_xp, side_mission_xp, size, label }), paid instead of the challenge medians and scaling the
		-- mastery xp by the entry's mission size; nil for missions started elsewhere (SoloPlay's menu).
		-- played: { mission_name, circumstance_name, resistance, stats, completion } of the mission, for story,
		-- threat level and contract progress (contract_gain); nil skips story and threat level progress, and threat
		-- level progress also needs resistance. completion is a lost mission's completed share, 0 to 1 (LOSS_SHARE);
		-- a loss without it pays nothing. A paid loss drops no weapon and counts for no story or contract task.
		-- Returns nil unless committed, else { drop = nil | { gear_id, master_id, overrides }, mastery = { ... },
		-- experience = nil | { gained, from_circumstance, from_side_mission, start_xp, current_xp, level, curve } }
		-- for the end-of-round cards and the tier claims (early.lua); experience is nil without a leveling curve.
		mission_complete = function(mission, result, challenge, materials, board, played)
			if rewarded[mission] then
				log("REWARD skipped (already applied)")
				return
			end
			rewarded[mission] = true
			if not store.enabled then
				log("REWARD skipped (save disabled)")
				return
			end
			local id = selection()
			local threat = played and played.resistance and threat_progress(id, result, challenge, played.resistance)
			local won = result == "won"
			local completion = result == "lost" and played and played.completion or nil
			if not won and not completion then
				if threat then
					local ok = store:commit(function(draft)
						draft.difficulty = draft.difficulty or {}
						draft.difficulty[id] = copy(threat)
					end)
					log(ok and threat_log(threat) or "THREAT failed (save write failed)")
				end
				log("REWARD none result=" .. tostring(result))
				return
			end
			local level = math.min(math.max(math.floor(challenge), 1), #REWARD_CREDITS)
			local size = board and board.size or 1
			local xp = board and board.xp or REWARD_XP[level]
			local credits = board and board.credits or REWARD_CREDITS[level]
			local circumstance_xp = board and board.circumstance_xp or 0
			local mastery_xp = math.floor(MASTERY_XP[level] * size + 0.5)
			if completion then
				local share = LOSS_SHARE * completion
				xp = round5((xp - FLAT_XP * size) * share)
				credits = round5(credits * share)
				circumstance_xp = round5(circumstance_xp * share)
				mastery_xp = math.floor(mastery_xp * share)
			end
			local amounts = {
				credits = credits,
				plasteel = materials.plasteel,
				diamantine = materials.diamantine,
			}
			-- FullSolo's mastery rule (MASTERY_XP): the mastery track of each weapon the operative holds in
			-- slot_primary and slot_secondary gains the mission's mastery xp, up to the track's last tier.
			-- Claimed tiers stay; early.lua claims the tiers reached.
			-- `mastery` lists each credited track as progression_manager.lua:493-529 reads a track reward card
			-- (weapon_slot, gainedXp, startXp, trackId, masteryId = the weapon's trait category).
			local raised, mastery = {}, {}
			local inventory = inventories(data, store.state, (indexes.created(store.state)))[id] or {}
			for _, slot in ipairs({ "slot_primary", "slot_secondary" }) do
				local item = type(inventory[slot]) == "string" and served_gear(inventory[slot])
				local master = item
					and type(item.masterDataInstance) == "table"
					and catalogue[item.masterDataInstance.id]
				local track = type(master) == "table"
					and type(master.parent_pattern) == "string"
					and track_by_pattern[master.parent_pattern]
				if track and not raised[track.id] then
					---@cast master -false, -? -- track is set only for a catalogue table.
					local track_xp, claimed = progress(track.id)
					local limit = math.max(track_xp, track.tiers[#track.tiers].xpLimit)
					raised[track.id] = { xp = math.min(track_xp + mastery_xp, limit), rewarded = claimed }
					mastery[#mastery + 1] = {
						weapon_slot = slot,
						gainedXp = raised[track.id].xp - track_xp,
						startXp = track_xp,
						trackId = track.id,
						masteryId = master.trait_category,
					}
				end
			end
			-- Mission item reward (stores.mission_drop, FullSolo's rule): saved as purchased gear is, on the
			-- last gear page, seeded by the operative and the mission count.
			local drop
			if won and (not stores or not last_gear_page) then
				log("REWARD drop unavailable (" .. (stores and "no last gear page" or "stores unavailable") .. ")")
			elseif won then
				local seed = id .. "|drop|" .. ((store.state.mission_seq or 0) + 1)
				local master_id, overrides =
					stores.mission_drop(catalogue, operative(id), operative_level(id), level, seed)
				if master_id == nil then
					log("REWARD drop skipped (" .. overrides .. ")")
				elseif master_id == false then
					log("REWARD drop none")
				else
					local uuid = stores.new_id()
					if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") or taken(uuid) then
						log("REWARD drop skipped (id unavailable)")
					else
						drop = {
							uuid = uuid,
							item = {
								characterId = id,
								slots = copy(catalogue[master_id].slots),
								masterDataInstance = { id = master_id, overrides = overrides },
							},
						}
					end
				end
			end
			-- Contract progress (contract_gain): a task reaching its count is fulfilled and pays its marks at once;
			-- the contract is fulfilled with its last task and pays its own reward on complete. A contract past its
			-- refreshTime gains nothing.
			local contract = won and current_contract(id)
			local updated, advanced, paid = nil, 0, 0
			if contract and not contract.fulfilled then
				updated = copy(contract)
				local all = true
				for _, task in ipairs(updated.tasks) do
					local criteria = task.criteria
					local gain = contract_gain(criteria, materials, played and played.stats)
					if not task.fulfilled and gain > 0 then
						advanced = advanced + 1
						criteria.value = math.min(criteria.value + gain, criteria.count)
						if criteria.value == criteria.count then
							task.fulfilled, task.rewarded = true, true
							paid = paid + task.reward.amount
						end
					end
					all = all and task.fulfilled
				end
				updated.fulfilled = all
				if paid > 0 and not wallet_owner(id, "marks") then
					log("CONTRACT progress skipped (uncaptured wallet)")
					updated = nil
				end
			end
			-- Story progress (issue #28): a won story mission (indexes.story names it by mission and circumstance)
			-- completes its entry in the operative's access list, as each won Spillway mission did in the online
			-- record. FullSolo's rule: only an unlocked entry; one played out of order (Solo Play starts any) stays.
			local story
			local campaign = won
				and played
				and story_campaign(story_index, played.mission_name, played.circumstance_name)
			if campaign then
				local before = access_list(id)
				for _, entry in ipairs(before or {}) do
					if
						type(entry) == "table"
						and entry.type == "mission"
						and entry.key == played.mission_name
						and entry.campaign == campaign
					then
						story = entry.unlocked == true
							and entry.completed ~= true
							and { campaign = campaign, before = before }
					end
				end
				if not story then
					log(
						"CAMPAIGN unchanged campaign="
							.. campaign
							.. " mission="
							.. played.mission_name
							.. (before and " (locked, completed or unlisted)" or " (no access list)")
					)
				end
			end
			local saved_progression = store.state.progression and store.state.progression[id]
			local start_xp = saved_progression and saved_progression.currentXp or captured_xp[id] or 0
			local granted
			local ok = store:commit(function(draft)
				granted = { credits = 0, plasteel = 0, diamantine = 0 }
				draft.mission_seq = (draft.mission_seq or 0) + 1
				for currency, amount in pairs(amounts) do
					granted[currency] = grant(draft, id, currency, amount)
				end
				local progression = section(draft, "progression", id)
				progression.currentXp = (progression.currentXp or captured_xp[id] or 0) + xp
				for track_id, entry in pairs(raised) do
					draft.mastery = draft.mastery or {}
					draft.mastery[track_id] = entry
				end
				if drop then
					draft.gear_added = draft.gear_added or {}
					draft.gear_added[drop.uuid] = copy(drop.item)
				end
				if story then
					local saved = section(draft, "campaigns", id)
					saved[story.campaign] = saved[story.campaign] or {}
					saved[story.campaign][played.mission_name] = true
				end
				if threat then
					draft.difficulty = draft.difficulty or {}
					draft.difficulty[id] = copy(threat)
				end
				if updated then
					draft.contracts[id] = copy(updated)
					grant(draft, id, "marks", paid)
				end
			end)
			if not ok then
				log("REWARD failed (save write failed)")
				notify("FullSolo could not save the mission reward")
				return
			end
			log(
				"REWARD "
					.. result
					.. " challenge="
					.. tostring(challenge)
					.. " credits=+"
					.. granted.credits
					.. " xp=+"
					.. xp
					.. " plasteel=+"
					.. granted.plasteel
					.. " diamantine=+"
					.. granted.diamantine
					.. (completion and string.format(" completion=%.3f", completion) or "")
					.. (board and " board " .. board.label or "")
			)
			if #mastery > 0 then
				log("REWARD mastery tracks=" .. #mastery .. " xp=+" .. mastery_xp)
			end
			if threat then
				log(threat_log(threat))
			end
			local result_drop
			if drop then
				local overrides = drop.item.masterDataInstance.overrides
				log("REWARD drop rarity=" .. overrides.rarity .. " itemLevel=" .. overrides.itemLevel)
				result_drop =
					{ gear_id = drop.uuid, master_id = drop.item.masterDataInstance.id, overrides = copy(overrides) }
			end
			if updated then
				local fulfilled = 0
				for _, task in ipairs(updated.tasks) do
					if task.fulfilled then
						fulfilled = fulfilled + 1
					end
				end
				log(
					"CONTRACT progress tasks="
						.. advanced
						.. " fulfilled="
						.. fulfilled
						.. "/"
						.. #updated.tasks
						.. " marks=+"
						.. paid
						.. (updated.fulfilled and " contract=fulfilled" or "")
				)
			elseif won and not contract then
				log("CONTRACT progress none (no current contract)")
			elseif contract and contract.fulfilled then
				log("CONTRACT progress none (contract fulfilled)")
			end
			if story then
				local after, opened = access_list(id), {}
				---@cast after -nil -- story is set only when access_list returned the list before.
				for index, entry in ipairs(after) do
					local was = story.before[index]
					if
						type(entry) == "table"
						and entry.unlocked == true
						and type(was) == "table"
						and was.unlocked ~= true
					then
						opened[#opened + 1] = tostring(entry.type) .. ":" .. tostring(entry.key)
					end
				end
				log(
					"CAMPAIGN completed campaign="
						.. story.campaign
						.. " mission="
						.. played.mission_name
						.. " unlocked="
						.. (#opened > 0 and table.concat(opened, ",") or "none")
				)
			end
			local gains = { "+" .. xp .. " XP" }
			for _, currency in ipairs({ "credits", "plasteel", "diamantine" }) do
				if granted[currency] > 0 then
					gains[#gains + 1] = "+" .. granted[currency] .. " " .. currency
				end
			end
			if updated and paid > 0 then
				gains[#gains + 1] = "+" .. paid .. " marks"
			end
			if drop then
				gains[#gains + 1] = "a weapon"
			end
			notify("FullSolo saved the mission reward: " .. table.concat(gains, ", "))
			local experience = curve
				and {
					gained = xp,
					start_xp = start_xp,
					current_xp = start_xp + xp,
					from_circumstance = circumstance_xp,
					from_side_mission = board and board.side_mission_xp or 0,
					level = level_of(curve, start_xp + xp),
					curve = copy(curve),
				}
			return { drop = result_drop, mastery = mastery, experience = experience }
		end,
		-- Havoc (issue #12): the mechanism context of the activated Havoc mission `mission_id`, or nil.
		-- early.lua starts it locally when the play view hands the id to the party's matchmaking.
		havoc_mission = function(mission_id)
			if not havoc or not store.enabled then
				return nil
			end
			return havoc.context(store.state.havoc, mission_id)
		end,
		-- The end of the local Havoc mission `mission_id`: FullSolo's rank rule (havoc.lua havoc.finish),
		-- saved once. Its credits and xp are mission_complete's (the challenge medians). True when saved.
		havoc_complete = function(mission_id, result)
			local saved = havoc and store.enabled and store.state.havoc
			if not saved then
				log(
					"HAVOC result skipped ("
						.. (not havoc and "havoc unavailable" or not store.enabled and "save disabled" or "no order")
						.. ")"
				)
				return
			end
			local next_state, label = havoc.finish(saved, mission_id, result == "won")
			if not next_state then
				log("HAVOC result skipped (" .. label .. ")")
				return
			end
			if not store:commit(function(draft)
				draft.havoc = copy(next_state)
			end) then
				log("HAVOC result failed (save write failed)")
				notify("FullSolo could not save your Havoc rank")
				return
			end
			log(label)
			notify(
				"FullSolo saved your Havoc order: rank "
					.. next_state.order.rank
					.. ", charges "
					.. next_state.order.charges
			)
			return true
		end,
	}
end

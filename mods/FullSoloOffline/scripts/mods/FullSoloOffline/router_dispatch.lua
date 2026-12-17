-- FullSoloOffline router part: the request dispatcher behind title_request and url_request. router.lua loads it through
-- Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local Router = lib.Router
	local UUID = lib.UUID
	local copy = lib.copy
	local cosmetics_store = lib.cosmetics_store
	local Promise = ctx.Promise
	local account = ctx.account
	local account_character = ctx.account_character
	local buy_blessing = ctx.buy_blessing
	local caller_state = ctx.caller_state
	local captured = ctx.captured
	local captured_listed = ctx.captured_listed
	local catalogue_url = ctx.catalogue_url
	local character_prefix = ctx.character_prefix
	local characters_path = ctx.characters_path
	local check_name = ctx.check_name
	local claim = ctx.claim
	local claim_rewards = ctx.claim_rewards
	local commendation_update = ctx.commendation_update
	local contract_get = ctx.contract_get
	local contract_path = ctx.contract_path
	local contract_write = ctx.contract_write
	local cosmetics_storefront = ctx.cosmetics_storefront
	local craft = ctx.craft
	local crafting_meta = ctx.crafting_meta
	local crafting_path = ctx.crafting_path
	local create = ctx.create
	local created = ctx.created
	local created_ids = ctx.created_ids
	local created_route = ctx.created_route
	local curve = ctx.curve
	local data = ctx.data
	local delete_operative = ctx.delete_operative
	local deleted = ctx.deleted
	local denied = ctx.denied
	local derived_route = ctx.derived_route
	local expedition_routes = ctx.expedition_routes
	local gear_prefix = ctx.gear_prefix
	local generated_currency = ctx.generated_currency
	local generated_storefront = ctx.generated_storefront
	local havoc_routes = ctx.havoc_routes
	local index_of = ctx.index_of
	local licence_routes = ctx.licence_routes
	local log = ctx.log
	local manifest = ctx.manifest
	local missions = ctx.missions
	local operative = ctx.operative
	local overlay = ctx.overlay
	local purchase = ctx.purchase
	local purchase_path = ctx.purchase_path
	local reward_bundles = ctx.reward_bundles
	local rewards_prefix = ctx.rewards_prefix
	local route_names = ctx.route_names
	local routes = ctx.routes
	local save = ctx.save
	local skip_journey = ctx.skip_journey
	local store = ctx.store
	local tracks = ctx.tracks
	local tracks_prefix = ctx.tracks_prefix
	local traits_prefix = ctx.traits_prefix
	local weapon_override = ctx.weapon_override
	local write = ctx.write

	-- Operatives whose missing progression entry has been logged. The true_level mod asks again on every
	-- hub panel update while the entry is missing (issue #39), so the 404 is logged once per operative.
	local unprogressed = {}
	-- request is at LuaJIT's 60-upvalue limit, so it reaches these through two tables.
	local request_paths = {
		purchase = purchase_path,
		characters = characters_path,
		character = character_prefix,
		crafting = crafting_path,
		rewards = rewards_prefix,
		tracks = tracks_prefix,
		traits = traits_prefix,
		gear = gear_prefix,
		progression = manifest.files["progression.json"].request_path .. "/character/",
	}
	local feature_routes = { havoc = havoc_routes, expedition = expedition_routes, licences = licence_routes }
	local function request(path, options, url)
		local method = options and options.method
		if method == nil then
			method = "GET"
		end
		if type(method) ~= "string" then
			method = "<invalid-method>"
		end
		if method ~= "GET" then
			if not url and method == "POST" and path == request_paths.purchase then
				local mutate, response = purchase(options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"REQUEST POST " .. Router.display_path(path),
					mutate,
					response,
					nil,
					"FullSolo saved your purchase"
				)
			end
			local contract_owner, contract_rest
			if not url then
				contract_owner, contract_rest = contract_path(path)
			end
			if contract_owner then
				local mutate, response, label = contract_write(method, contract_owner, contract_rest)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					label,
					mutate,
					response,
					nil,
					method == "POST" and "FullSolo saved your contract reward"
						or "FullSolo saved your new contract task"
				)
			end
			if not url and method == "POST" and path == request_paths.characters then
				local mutate, response = create(options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"CREATE operative index=" .. (#captured_listed() + #created_ids() + 1),
					mutate,
					response,
					nil,
					"FullSolo saved your new operative"
				)
			end
			local delete_id = not url
				and method == "DELETE"
				and type(path) == "string"
				and path:sub(1, #request_paths.character) == request_paths.character
				and path:sub(#request_paths.character + 1):match("^(" .. UUID .. ")$")
			if delete_id then
				local mutate, response = delete_operative(delete_id)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"DELETE operative index=" .. index_of(delete_id),
					mutate,
					response,
					nil,
					"FullSolo saved your operative's deletion"
				)
			end
			local skip_id = not url
				and method == "POST"
				and type(path) == "string"
				and path:match(
					"^"
						.. request_paths.character:gsub("%-", "%%-")
						.. "("
						.. UUID
						.. ")/campaigns/player%-journey/skip$"
				)
			if skip_id then
				local mutate, response = skip_journey(skip_id, options.body)
				if mutate == nil then
					log(
						"REQUEST POST "
							.. Router.display_path(path)
							.. " resolved (created skipped) state="
							.. select(1, caller_state())
					)
					return Promise.resolved(response)
				end
				if not mutate then
					return denied(method, path, response)
				end
				return save("CAMPAIGN skipped player-journey index=" .. index_of(skip_id), mutate, response)
			end
			-- Crafting, mastery tier claims and blessing purchases (issues #8, #9).
			if not url and method == "POST" and path == request_paths.crafting then
				local mutate, response, op = craft(options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"REQUEST POST " .. Router.display_path(path) .. " op=" .. op,
					mutate,
					response,
					nil,
					"FullSolo saved your crafting"
				)
			end
			-- Penance progress and reward claims (issue #11).
			if not url and method == "PATCH" and path == "/commendations" then
				local mutate, response, label, details = commendation_update(options.body)
				if not mutate then
					log("PENANCE progress refused (" .. response .. ")")
					return denied(method, path, response)
				end
				return save(label, mutate, response, details)
			end
			if
				not url
				and method == "PUT"
				and type(path) == "string"
				and path:sub(1, #request_paths.rewards) == request_paths.rewards
			then
				local mutate, response, details = claim_rewards(path, options.body)
				if not mutate then
					log("PENANCE claim refused " .. (details and details .. " " or "") .. "(" .. response .. ")")
					return denied(method, path, response)
				end
				return save(
					"REQUEST PUT " .. Router.display_path(path),
					mutate,
					response,
					details,
					"FullSolo saved your penance reward"
				)
			end
			-- Expedition node claims (issue #36): see expedition_routes.write.
			if not url and type(path) == "string" then
				local mutate, response, label = feature_routes.expedition.write(method, path)
				if mutate then
					return save(label, mutate, response)
				elseif response then
					return denied(method, path, response)
				end
			end
			local claim_tier = not url
				and method == "POST"
				and type(path) == "string"
				and path:sub(1, #request_paths.tracks) == request_paths.tracks
			local blessing = not url
				and method == "PUT"
				and type(path) == "string"
				and path:sub(1, #request_paths.traits) == request_paths.traits
			if claim_tier or blessing then
				local mutate, response, details
				if claim_tier then
					mutate, response, details = claim(path)
				else
					mutate, response = buy_blessing(path)
				end
				if not mutate then
					return denied(method, path, response)
				end
				return save(
					"REQUEST " .. method .. " " .. Router.display_path(path),
					mutate,
					response,
					details,
					blessing and "FullSolo saved your blessing purchase" or nil
				)
			end
			-- Weapon skins and trinkets (issue #14).
			if
				not url
				and method == "PUT"
				and type(path) == "string"
				and path:sub(1, #request_paths.gear) == request_paths.gear
			then
				if not store.enabled then
					return denied(method, path, "save disabled")
				end
				local mutate, response, notice = weapon_override(path, options.body)
				if not mutate then
					return denied(method, path, response)
				end
				return save("REQUEST PUT " .. Router.display_path(path), mutate, response, nil, notice)
			end
			-- Havoc orders and missions (issue #12).
			if not url then
				local mutate, response, label, notice = feature_routes.havoc.write(method, path)
				if mutate then
					return save(label, mutate, response, nil, notice)
				elseif mutate == false then
					log(label .. " served state=" .. select(1, caller_state()))
					return Promise.resolved(response)
				elseif response then
					local rejection = denied(method, path, response)
					if response ~= "already_has_ongoing_mission" then
						return rejection
					end
					-- havoc_service.lua:269 and havoc_play_view.lua:525-529 read this reason from the description.
					return Promise.rejected({
						code = 400,
						description = "FullSoloOffline denied "
							.. method
							.. " "
							.. Router.display_path(path)
							.. " already_has_ongoing_mission",
					})
				end
			end
			local mutate, problem
			if not url and store.enabled then
				mutate, problem = write(method, path, options.body)
			end
			if not mutate then
				return denied(method, path, problem)
			end
			return save("REQUEST " .. method .. " " .. Router.display_path(path), mutate, { status = 200, body = {} })
		end
		-- progression.lua:24-41 GET <progression>/character/<id>: backend_utilities.lua:187-199,237-242
		-- joins the progression link and "character/<id>". Served from the overlaid list entry. Online an
		-- operative missing from the list gets a level-1 entry with no XP and no talent points (online
		-- record of 2026-12-12, a Skitarii created online), which needs the curve's level-2 threshold;
		-- without a curve the 404 the client reads as "no progression" (progression.lua:30-33) stays.
		if
			not url
			and type(path) == "string"
			and path:sub(1, #request_paths.progression) == request_paths.progression
		then
			local id = path:sub(#request_paths.progression + 1):match("^(" .. UUID .. ")$")
			if not id or not operative(id) then
				return denied(method, path)
			end
			local body = copy(data.progression)
			overlay("progression", body)
			local state = select(1, caller_state())
			for _, entry in ipairs(body.progressionInfo) do
				if entry.id == id and entry.type == "character" then
					log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. state)
					return Promise.resolved({ status = 200, body = entry })
				end
			end
			if curve then
				log("REQUEST GET " .. Router.display_path(path) .. " served level 1 state=" .. state)
				return Promise.resolved({
					status = 200,
					body = {
						id = id,
						type = "character",
						currentLevel = 1,
						currentXp = 0,
						currentXpInLevel = 0,
						neededXpForNextLevel = curve[2] or -1,
						eligibleForLevel = false,
						talentPoints = 0,
						specializationTalentPoints = 0,
						expertisePoints = 0,
						unclaimedRewards = {},
					},
				})
			end
			if not unprogressed[id] then
				unprogressed[id] = true
				log(
					"REQUEST GET "
						.. Router.display_path(path)
						.. " not found (404) state="
						.. state
						.. " (logged once per operative)"
				)
			end
			return Promise.rejected({ code = 404, status = 404, description = "FullSoloOffline no progression entry" })
		end
		if not url and type(path) == "string" and path:match("^/data/crafting/items/") then
			local response, problem = crafting_meta(path)
			if not response then
				return denied(method, path, problem)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		if not url and type(path) == "string" and path:match("^/data/characters/name/") then
			local response, problem = check_name(path)
			if not response then
				return denied(method, path, problem)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		-- The hub's mission board (issue #12): the board missions.lua generates for the current rotation.
		-- mission_board.lua:188-196 also reads headers["server-time"] and the cache-control max-age
		-- (backend_utilities.lua:285-311); the view refetches at refreshAt (mission_board_view_logic.lua:111-145).
		if
			not url
			and missions
			and (path == "/mission-board" or path == "/mission-board/rewards" or path == "/mission-event")
		then
			local state = select(1, caller_state())
			if path == "/mission-board/rewards" then
				-- Bonus multipliers: mission_board_view_logic.lua:160-179 shows a value above 1 as a bonus, and
				-- its init closes the view when this fails (:76-80,991-1001). FullSolo pays no bonus.
				log("REQUEST GET /mission-board/rewards served state=" .. state .. " (no bonus)")
				return Promise.resolved({
					status = 200,
					body = { missions = { credits = 1, xp = 1, plasteel = 1, diamantine = 1 } },
				})
			elseif path == "/mission-event" then
				-- mission_happenings.lua:16-20 returns body.event; without one the board shows no event
				-- (mission_board_service.lua:28-33). FullSolo runs no events.
				log("REQUEST GET /mission-event served state=" .. state .. " (no event)")
				return Promise.resolved({ status = 200, body = {} })
			end
			local board, index, expires_s = missions.board()
			if not board then
				return denied(method, path, index)
			end
			log(
				"REQUEST GET /mission-board served state="
					.. state
					.. " generated rotation="
					.. index
					.. " missions="
					.. #board.missions
			)
			return Promise.resolved({
				status = 200,
				body = board,
				headers = {
					["server-time"] = string.format("%d", missions.now()),
					["cache-control"] = "max-age=" .. expires_s,
				},
			})
		end
		-- Mortis Trials (issue #35); no recording holds either body. account.lua:123-138 reads the account data
		-- section feature_horde as body.data, a list of typePath entries: an empty list leaves the voice lines the
		-- Psykhanium has played unset (account.lua:78-80; dialogue_system.lua:1993). hordes.lua:12-45 reads the
		-- horde settings: empty weights pick islands and buff families evenly and no buffs are deactivated
		-- (game_mode_survival.lua:440-455; horde_mission_buffs_manager.lua:139-177), as the client falls back to.
		if
			not url and (path == "/data/horde/settings" or path == "/data/" .. account .. "/account/data/feature_horde")
		then
			log(
				"REQUEST GET "
					.. Router.display_path(path)
					.. " served state="
					.. select(1, caller_state())
					.. " (empty)"
			)
			return Promise.resolved({
				status = 200,
				body = path == "/data/horde/settings" and {
					settings = { island_weights = {}, buff_family_weights = {} },
					deactivatedBuffs = { deactivatedBuffsEnabled = false, deactivatedBuffsList = {} },
				} or { data = {} },
			})
		end
		-- DLC licences (issue #15): see licence_routes.get.
		if not url then
			local body, problem = feature_routes.licences.get(path)
			if body then
				log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
				return Promise.resolved({ status = 200, body = body })
			elseif problem then
				return denied(method, path, problem)
			end
		end
		-- Havoc (issue #12): see havoc_routes.get.
		if not url then
			local body, problem = feature_routes.havoc.get(path)
			if body then
				log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
				return Promise.resolved({ status = 200, body = body })
			elseif problem then
				return denied(method, path, problem)
			end
		end
		-- Expeditions (issue #36): see expedition_routes.get.
		if not url and type(path) == "string" then
			local response, problem = feature_routes.expedition.get(path)
			if response then
				log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
				return Promise.resolved(response)
			elseif problem then
				return denied(method, path, problem)
			end
		end
		if not url and type(path) == "string" and path:sub(1, #request_paths.rewards) == request_paths.rewards then
			local response = reward_bundles(path)
			if not response then
				return denied(method, path)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		local fetched = not url and type(path) == "string" and account_character(path)
		if fetched then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(fetched)
		end
		local contract_owner, contract_rest
		if not url then
			contract_owner, contract_rest = contract_path(path)
		end
		if contract_owner then
			return contract_get(path, contract_owner, contract_rest)
		end
		local owner
		if not url then
			owner = Router.character_id(path)
		end
		if owner and deleted(owner) then
			return denied(method, path, "deleted operative")
		end
		local cosmetics_name = owner and operative(owner) and path:match("^/store/storefront/([%w_]+)%?")
		if cosmetics_store(cosmetics_name) then
			local body, problem = cosmetics_storefront(owner, cosmetics_name, path)
			if not body then
				return denied(method, path, problem)
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved({ status = 200, body = body })
		end
		local store_name = owner and path:match("^/store/storefront/([%w_]+)%?")
		if owner and (created(owner) or store_name and operative(owner) and generated_currency(owner, store_name)) then
			local response, problem
			if store_name then
				local body
				body, problem = generated_storefront(owner, store_name, path)
				response = body and { status = 200, body = body }
			else
				response = not path:find("?", 1, true) and created_route(owner, path)
			end
			if not response then
				return denied(method, path, problem or "created operative")
			end
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(response)
		end
		local key = Router.normalize(path, url)
		local wrong_id = false
		if not url and type(path) == "string" then
			for id in path:match("^[^?]*"):gmatch(UUID) do
				if id ~= account and not captured[id] and not tracks[id] then
					wrong_id = true
				end
			end
		end
		-- A request naming an operative only reaches that operative's entry, never an unkeyed route.
		local route = key
			and owner ~= false
			and (url and "url " or "title ") .. "GET " .. (owner and ("character=" .. owner .. " ") or "") .. key
		local response = route and routes[route]
		local derived = not response
			and not wrong_id
			and not url
			and owner == nil
			and type(path) == "string"
			and derived_route(path)
		if derived then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. select(1, caller_state()))
			return Promise.resolved(derived)
		end
		if wrong_id or not response or (url and path ~= catalogue_url) then
			return denied(method, path)
		end
		log("REQUEST GET " .. Router.display_path(key) .. " served state=" .. select(1, caller_state()))
		local served = copy(response)
		overlay(route_names[route], served.body)
		return Promise.resolved(served)
	end

	ctx.request = request
end

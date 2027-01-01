-- FullSoloOffline router part: the read side: saved deltas over captured bodies, operative levels and the store fronts
-- served. router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local Router = lib.Router
	local UUID = lib.UUID
	local copy = lib.copy
	local cosmetic_item = lib.cosmetic_item
	local natural = lib.natural
	local owns = lib.owns
	local penance_gear = lib.penance_gear
	local progress_access = lib.progress_access
	local account = ctx.account
	local apply_cosmetics = ctx.apply_cosmetics
	local apply_crafted = ctx.apply_crafted
	local captured_listed = ctx.captured_listed
	local cosmetics_stores = ctx.cosmetics_stores
	local created = ctx.created
	local created_entries = ctx.created_entries
	local created_ids = ctx.created_ids
	local curve = ctx.curve
	local data = ctx.data
	local hidden = ctx.hidden
	local index_of = ctx.index_of
	local last_gear_page = ctx.last_gear_page
	local level_entry = ctx.level_entry
	local log = ctx.log
	local mastery_tracks = ctx.mastery_tracks
	local operative = ctx.operative
	local selection = ctx.selection
	local served_track_state = ctx.served_track_state
	local sticker_book = ctx.sticker_book
	local store = ctx.store
	local stores = ctx.stores
	local without_deleted = ctx.without_deleted

	-- Read side (local-save-design §2): saved deltas over a copy of the captured body.
	local function overlay(name, body)
		local state = store.state
		if name == "account_core" then
			-- account.lua:44-46,131-145: get_selected_character reads this entry on every call.
			local id = selection()
			body.data[1].value.selected_character = id
			-- account_service.lua:128-151,203-207 reads the saved flags (issue #27).
			for field, value in pairs(state.account_core or {}) do
				body.data[1].value[field] = value
			end
			log("SERVE core selected_index=" .. (id and index_of(id) or "none"))
		elseif name == "account_legal" then
			-- account.lua:131-145: the legal check reads each acceptance from this entry (state_title.lua:178-195).
			for field, value in pairs(state.legal or {}) do
				body.data[1].value[field] = value
			end
		elseif name == "account_migrations" then
			-- account.lua:181-205 POSTs a pending migration, and a blocking one refused fails the sign-in. The
			-- online session that recorded it sent it right after this answer and waited for a blocking one before
			-- it fetched the operatives (account_service.lua:99-130). Later recordings keep the base's answer
			-- (resync.py merge_game_data).
			body.status.hasPending = false
		elseif name == "characters" then
			-- profiles_service.lua:27-75 builds each profile from inventory and vocation. Created
			-- operatives follow the captured ones, without vocation until a talent write.
			body.characters = without_deleted(body.characters)
			for _, id in ipairs(created_ids()) do
				body.characters[#body.characters + 1] = copy(created(id))
			end
			for _, character in ipairs(body.characters) do
				local saved = state.characters and state.characters[character.id]
				if saved then
					for slot, gear_id in pairs(saved.inventory or {}) do
						character.inventory[slot] = gear_id or nil
					end
					if saved.body_build then
						character.body_build = saved.body_build
					end
					if saved.character_height then
						character.character_height = saved.character_height
					end
					if saved.vocation then
						character.vocation = character.vocation or {}
						for field, packed in pairs(saved.vocation) do
							character.vocation[field] = packed
						end
					end
				end
			end
		elseif name == "progression" then
			-- progression.lua:43-58. With a curve a saved total re-derives the level; without one
			-- currentXpInLevel moves with currentXp and the captured level stays.
			body.progressionInfo = without_deleted(body.progressionInfo)
			local listed = {}
			for _, entry in ipairs(body.progressionInfo) do
				local saved = state.progression and state.progression[entry.id]
				listed[entry.id] = true
				if saved and saved.currentXp and not (curve and level_entry(entry, saved.currentXp)) then
					local gained = saved.currentXp - (tonumber(entry.currentXp) or 0)
					entry.currentXp = saved.currentXp
					if type(entry.currentXpInLevel) == "number" then
						entry.currentXpInLevel = entry.currentXpInLevel + gained
					end
				end
			end
			-- An operative captured or created without an entry gets one with the captured entries' keys
			-- once it has saved XP; the other fields hold what a fresh level-1 operative has.
			local ids = {}
			for _, character in ipairs(captured_listed()) do
				ids[#ids + 1] = character.id
			end
			for _, id in ipairs(created_ids()) do
				ids[#ids + 1] = id
			end
			for _, id in ipairs(curve and state.progression and ids or {}) do
				local saved = state.progression[id]
				if saved and saved.currentXp and not listed[id] then
					local entry = {
						id = id,
						type = "character",
						specializationTalentPoints = 0,
						expertisePoints = 0,
						unclaimedRewards = {},
					}
					level_entry(entry, saved.currentXp)
					body.progressionInfo[#body.progressionInfo + 1] = entry
				end
			end
		elseif name == "account_wallets" or name:match("^character_wallets%.") then
			local owner = name == "account_wallets" and account or name:match("^character_wallets%.(.+)$")
			local saved = state.wallets and state.wallets[owner]
			for _, wallet in ipairs(saved and body.wallets or {}) do
				local entry = type(wallet.balance) == "table" and saved[wallet.balance.type]
				if entry then
					wallet.balance.amount = entry.amount
					if entry.lastTransactionId ~= nil then
						wallet.lastTransactionId = entry.lastTransactionId
					end
				end
			end
		elseif name:match("^character_narrative%.") or name:match("^character_narrative_events%.") then
			-- characters.lua:186-196: entries keyed by typePath[2]; values merge per name. The
			-- narrative|events GET (characters.lua:382-385) carries the events section only.
			local saved = state.narrative and state.narrative[name:match("%.(" .. UUID .. ")$")]
			local kinds = name:match("^character_narrative_events%.") and { "events" } or { "events", "stories" }
			for _, kind in ipairs(saved and kinds or {}) do
				if saved[kind] then
					local target
					for _, entry in ipairs(body.data) do
						if
							type(entry) == "table"
							and type(entry.typePath) == "table"
							and entry.typePath[1] == "narrative"
							and entry.typePath[2] == kind
							and type(entry.value) == "table"
						then
							target = entry.value
						end
					end
					if not target then
						target = {}
						body.data[#body.data + 1] = { typePath = { "narrative", kind }, value = target }
					end
					for key, value in pairs(saved[kind]) do
						target[key] = value
					end
				end
			end
		elseif name:match("^character_access%.") then
			-- Story missions completed offline (issue #28).
			local saved = state.campaigns and state.campaigns[name:match("%.(" .. UUID .. ")$")]
			if saved and type(body.access) == "table" then
				progress_access(body.access, saved)
			end
		elseif name:match("^storefront_") then
			-- vendor_view_base.lua:749,774: a bought offer shows as state "owned".
			for _, offer in ipairs(type(body.personal) == "table" and body.personal or {}) do
				if owns(state, offer) then
					offer.state = "owned"
				end
			end
		elseif name:match("^gear_page_%x+$") then
			if
				name == last_gear_page
				and (state.gear_added or state.created or state.penances or state.cosmetics or state.master_gear)
			then
				-- Created gear, penance rewards, bought cosmetics and always-owned items equipped by master id join
				-- purchased gear, as the record's pages served it after creation.
				local items, uuids = {}, {}
				for uuid, item in pairs(state.gear_added or {}) do
					items[uuid] = item
				end
				for _, entry in pairs(created_entries()) do
					for uuid, item in pairs(entry.gear) do
						items[uuid] = item
					end
				end
				for uuid, item in pairs(penance_gear(data.master_items_download, state.penances)) do
					items[uuid] = item
				end
				for _, map in ipairs({ state.cosmetics or {}, state.master_gear or {} }) do
					for uuid, master_id in pairs(map) do
						items[uuid] = cosmetic_item(data.master_items_download, master_id)
					end
				end
				for uuid in pairs(items) do
					uuids[#uuids + 1] = uuid
				end
				table.sort(uuids)
				for _, uuid in ipairs(uuids) do
					local item = copy(items[uuid])
					item.uuid = uuid
					body._embedded.items[#body._embedded.items + 1] = item
				end
			end
			-- Hidden gear leaves its page; crafted gear carries its crafted overrides (gear.lua:10-34).
			local kept = {}
			for _, item in ipairs(body._embedded.items) do
				if type(item) ~= "table" then
					kept[#kept + 1] = item
				elseif not hidden(item.uuid, item) then
					kept[#kept + 1] = apply_cosmetics(item.uuid, apply_crafted(item.uuid, item))
				end
			end
			body._embedded.items = kept
		elseif name == "account_traits" then
			for category, book in pairs(body) do
				sticker_book(category, book)
			end
		elseif name == "track_states" then
			-- tracks.lua:18-52 reads body.tracks; saved tracks without a captured state follow the captured ones.
			if type(body.tracks) ~= "table" then
				body.tracks = {}
			end
			local listed, ids = {}, {}
			for index, entry in ipairs(body.tracks) do
				if type(entry) == "table" and type(entry.id) == "string" then
					listed[entry.id] = true
					body.tracks[index] = served_track_state(entry.id, entry)
				end
			end
			for id in pairs(state.mastery or {}) do
				if not listed[id] and mastery_tracks[id] then
					ids[#ids + 1] = id
				end
			end
			table.sort(ids)
			for _, id in ipairs(ids) do
				body.tracks[#body.tracks + 1] = served_track_state(id, nil)
			end
		elseif name:match("^track_state_") and type(body) == "table" then
			-- A never-played track's capture is a 204 with an empty body; saved progress fills it.
			body.track =
				served_track_state(name:match("(" .. UUID .. ")$"), type(body.track) == "table" and body.track or nil)
		elseif name == "commendations" and state.penances and state.penances.completed then
			-- achievements_manager.lua:346-363 reads complete per entry; a penance completed offline is complete.
			for _, entry in ipairs(type(body.commendations) == "table" and body.commendations or {}) do
				if type(entry) == "table" and state.penances.completed[entry.id] then
					entry.complete = true
				end
			end
		elseif name == "stats" and state.penances and state.penances.stats then
			-- stats_manager.lua:254-270 reads body.stats {stat, value}; saved values replace captured ones.
			local saved, listed, names = state.penances.stats, {}, {}
			if type(body.stats) ~= "table" then
				body.stats = {}
			end
			for _, entry in ipairs(body.stats) do
				if type(entry) == "table" and saved[entry.stat] ~= nil then
					entry.value, listed[entry.stat] = saved[entry.stat], true
				end
			end
			for stat in pairs(saved) do
				if not listed[stat] then
					names[#names + 1] = stat
				end
			end
			table.sort(names)
			for _, stat in ipairs(names) do
				body.stats[#body.stats + 1] = { stat = stat, value = saved[stat] }
			end
		elseif name:match("^character_difficulty%.") and type(body) == "table" then
			-- mission_board.lua:251-264 reads body.difficulty; saved threat progress replaces the answer.
			local saved = state.difficulty and state.difficulty[name:match("(" .. UUID .. ")$")]
			if saved then
				body.difficulty = copy(saved)
			end
		end
	end
	-- The operative's level as served: its progression entry after saved XP, else level 1
	-- (profile_utils.lua:80-82 reads a missing entry as level 1).
	local function operative_level(id)
		local body = copy(data.progression)
		overlay("progression", body)
		for _, entry in ipairs(body.progressionInfo) do
			if
				type(entry) == "table"
				and entry.id == id
				and entry.type == "character"
				and natural(entry.currentLevel)
			then
				return math.max(entry.currentLevel, 1)
			end
		end
		return 1
	end
	-- An operative's generated stores (stores.lua): its credits or marks store (generated_currency says
	-- when), and the armoury of an operative without a captured one, the first captured operative's of its
	-- archetype re-priced for its level. Nil and a reason without ids.
	local function generated_store(id, currency)
		if not stores then
			return nil, "stores unavailable"
		end
		local generate = currency == "marks" and stores.marks_store or stores.credits_store
		return generate(data.master_items_download, operative(id), operative_level(id))
	end
	local function generated_armoury(id)
		if not stores then
			return nil, "stores unavailable"
		end
		local archetype = operative(id).archetype
		for _, character in ipairs(data.characters.characters) do
			local source = character.archetype == archetype
				and data["storefront_credits_store_bespoke_weapons_" .. archetype .. "." .. character.id]
			if type(source) == "table" and type(source.public) == "table" then
				return stores.armoury(source, operative_level(id))
			end
		end
		return nil, "uncaptured store"
	end
	-- The generated store an operative's personal storefront name stands for: "credits" or "marks".
	local function personal_store(id, name)
		local archetype = operative(id).archetype
		if name == "credits_store_" .. archetype then
			return "credits"
		end
		if name == "marks_store_" .. archetype then
			return "marks"
		end
	end
	-- The currency of an operative's generated personal store, or nil when that store is not generated.
	-- A created operative's stores are always generated. A captured operative keeps its captured store
	-- until currentRotationEnd passes on the client's clock, then gets generated ones, since online the
	-- offers rotate and vendor_view_base.lua:633-643 refetches every frame once the end has passed. A
	-- captured operative whose store the capture lacks (never opened online) gets a generated one at once.
	local function generated_currency(id, name)
		local currency = personal_store(id, name)
		if created(id) or not currency then
			return currency
		end
		local captured_store = data["storefront_" .. name .. "." .. id]
		local ending = type(captured_store) == "table" and tonumber(captured_store.currentRotationEnd)
		local now = stores and stores.now()
		if captured_store == nil or ending and now and ending <= now then
			return currency
		end
	end
	-- Whether FullSolo generates an operative's store: every store of a created one, and a captured one's
	-- personal stores (generated_currency) and an armoury the capture lacks.
	local function generates_store(id, name)
		return created(id)
			or generated_currency(id, name)
			or name == "credits_store_bespoke_weapons_" .. operative(id).archetype
				and data["storefront_" .. name .. "." .. id] == nil
	end
	-- store.lua:185-206 GET /store/storefront/<name>?accountId&characterId[&personal=true]: the credits
	-- store (store.lua:60-62) and Melk's marks store (store.lua:120-146) with personal=true, the armoury
	-- without (store.lua:32-34). Cosmetics stores are cosmetics_storefront's. Captured operatives reach
	-- this only for the stores generates_store names.
	local function generated_storefront(id, name, path)
		local currency = personal_store(id, name)
		if not currency and name ~= "credits_store_bespoke_weapons_" .. operative(id).archetype then
			return nil, "created operative"
		end
		local self_href = "/store/storefront/"
			.. name
			.. "?accountId="
			.. account
			.. "&characterId="
			.. id
			.. (currency and "&personal=true" or "")
		if Router.normalize(path, false) ~= Router.normalize(self_href, false) then
			return nil, "created operative"
		end
		local body, problem
		if currency then
			body, problem = generated_store(id, currency)
		else
			body, problem = generated_armoury(id)
		end
		if not body then
			return nil, problem
		end
		body._links = { self = { href = self_href }, config = { href = "/store/storefront/" .. name .. "/config" } }
		-- vendor_view_base.lua:749,774: a bought offer shows as state "owned".
		for _, offer in ipairs(type(body.personal) == "table" and body.personal or {}) do
			if owns(store.state, offer) then
				offer.state = "owned"
			end
		end
		if currency then
			log("STORE " .. currency .. " generated level=" .. operative_level(id) .. " offers=" .. #body.personal)
		end
		return body
	end
	-- A credits cosmetics store for any operative, captured or created: the captured body of that store
	-- (indexes.cosmetics), whoever's characterId it was captured with. Each operative opening the vendor
	-- asks for every archetype's tab with its own characterId (store_service.lua:117-120,178-243), and a
	-- capture holds each store once. That the server serves the same public offers to every operative is
	-- FullSolo's assumption. The body is served as captured: capture 14 lists cosmetics its gear already
	-- holds as active too, and the client marks them owned from the gear list (cosmetics_vendor_view.lua:
	-- 697-743; vendor_view_base.lua:580-631). The client asks for the cryptic and dauntless stores with
	-- personal=true and for the others without (store.lua:72-101).
	local function cosmetics_storefront(id, name, path)
		local self_href = "/store/storefront/" .. name .. "?accountId=" .. account .. "&characterId=" .. id
		local requested = Router.normalize(path, false)
		if requested ~= Router.normalize(self_href, false) then
			self_href = self_href .. "&personal=true"
			if requested ~= Router.normalize(self_href, false) then
				return nil, "malformed store request"
			end
		end
		local source = cosmetics_stores[name]
		if not source then
			return nil, "uncaptured store"
		end
		local body = copy(source)
		body._links = { self = { href = self_href }, config = { href = "/store/storefront/" .. name .. "/config" } }
		return body
	end

	ctx.overlay = overlay
	ctx.operative_level = operative_level
	ctx.generated_store = generated_store
	ctx.generated_armoury = generated_armoury
	ctx.generated_currency = generated_currency
	ctx.generates_store = generates_store
	ctx.generated_storefront = generated_storefront
	ctx.cosmetics_storefront = cosmetics_storefront
end

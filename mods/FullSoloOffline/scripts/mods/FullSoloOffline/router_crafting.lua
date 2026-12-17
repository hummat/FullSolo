-- FullSoloOffline router part: crafting at Hadron. router.lua loads it through Mods.file.dofile with the parts' shared
-- `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local CRAFTED = lib.CRAFTED
	local blessing_status = lib.blessing_status
	local captured_wallet = lib.captured_wallet
	local copy = lib.copy
	local indexes = lib.indexes
	local inventories = lib.inventories
	local mastery_unlocks = lib.mastery_unlocks
	local natural = lib.natural
	local scaled_costs = lib.scaled_costs
	local section = lib.section
	local account = ctx.account
	local data = ctx.data
	local mastery_tracks = ctx.mastery_tracks
	local progress = ctx.progress
	local selection = ctx.selection
	local served_gear = ctx.served_gear
	local store = ctx.store
	local stores = ctx.stores
	local track_by_pattern = ctx.track_by_pattern

	-- Crafting at Hadron (issue #8). crafting.lua:10-32,128-213 POST /data/<account>/account/crafting {op, ...}
	-- (backend_utilities.lua:237-291 builds the account link). The client turns body.items[] and
	-- body.traits[] into item instances, so both must be lists; the item ops read items[i].gear, extraction
	-- details.amounts[trackId] (crafting_service.lua:150-343). Served: the ops the Hadron views send
	-- (crafting_mechanicus_settings.lua:495-500 recipes_ui_order and the barter view). rerollPerk, extractTrait
	-- and fuseTraits have no view sending them and stay denied. The server's rolls are unknown; item results
	-- follow stores.lua's rules. Each op returns the delta and the response, or nil and a reason without ids.
	local crafting_path = "/data/" .. account .. "/account/crafting"
	local catalogue = data.master_items_download
	local function contains(list, value)
		for _, entry in ipairs(list or {}) do
			if entry == value then
				return true
			end
		end
		return false
	end
	-- Gear the selected operative crafts: served, its own, a weapon or gadget the crafting views accept
	-- (crafting_mechanicus_settings.lua:13-15 refuses no_crafting). A served copy with its uuid, its master
	-- and whether it is a gadget, or nil and a reason.
	local function craftable(uuid)
		if type(uuid) ~= "string" then
			return nil, "malformed body"
		end
		local item = served_gear(uuid)
		if not item then
			return nil, "unknown gear"
		end
		if item.characterId ~= selection() then
			return nil, "foreign gear"
		end
		local master = type(item.masterDataInstance) == "table" and catalogue[item.masterDataInstance.id]
		local kind = type(master) == "table" and master.item_type
		if kind ~= "WEAPON_MELEE" and kind ~= "WEAPON_RANGED" and kind ~= "GADGET" then
			return nil, "not craftable"
		end
		---@cast master -false -- It has an item_type, so it is a catalogue table.
		if master.no_crafting then
			return nil, "not craftable"
		end
		if type(item.masterDataInstance.overrides) ~= "table" then
			item.masterDataInstance.overrides = {}
		end
		item.uuid = uuid
		return item, master, kind == "GADGET"
	end
	-- An op's start cost for a key, scaled as the client scales it before it debits its wallet cache by the
	-- same amounts (store_service.lua:549-564). Nil when not captured.
	local function item_costs(gadget, operation, key, overrides)
		local config = data.crafting_costs.costs[gadget and "gadget" or "weapon"]
		local section_costs = type(config) == "table"
			and type(config[operation]) == "table"
			and config[operation].startCost
		return type(section_costs) == "table" and scaled_costs(section_costs[key], overrides.baseItemLevel, config)
			or nil
	end
	-- The debit of a cost list, or nil and a reason. Each currency comes from the wallet the capture holds it
	-- in, the operative's else the account's (store_service.lua:366 combines both), as the mission reward
	-- credits it. Nothing is debited when any balance falls short.
	local function charge(costs)
		local id, changes = selection(), {}
		for _, cost in ipairs(costs) do
			local owner = captured_wallet(data, id, cost.type) and id
				or captured_wallet(data, account, cost.type) and account
			if not owner then
				return nil, "uncaptured wallet"
			end
			local key = owner .. "/" .. cost.type
			local wallet = captured_wallet(data, owner, cost.type)
			---@cast wallet -nil -- owner was chosen for its captured wallet.
			local saved = changes[key]
				or store.state.wallets and store.state.wallets[owner] and store.state.wallets[owner][cost.type]
				or {}
			local balance = saved.amount or wallet.balance.amount
			if balance < cost.amount then
				return nil, "insufficient balance"
			end
			local transaction = saved.lastTransactionId or wallet.lastTransactionId
			changes[key] = {
				owner = owner,
				currency = cost.type,
				amount = balance - cost.amount,
				lastTransactionId = natural(transaction) and transaction + 1 or nil,
			}
		end
		return function(draft)
			for _, change in pairs(changes) do
				section(draft, "wallets", change.owner)[change.currency] = {
					amount = change.amount,
					lastTransactionId = change.lastTransactionId,
				}
			end
		end
	end
	-- An item op's delta and response: the crafted overrides fields saved, the cost debited, the gear served
	-- back as items[1] (the crafting views show items[1] as the result).
	local function crafted(item, overrides, costs)
		local pay, problem = charge(costs)
		if not pay then
			return nil, problem
		end
		local change = {}
		for _, field in ipairs(CRAFTED) do
			change[field] = copy(overrides[field])
		end
		item.masterDataInstance.overrides = overrides
		return function(draft)
			pay(draft)
			draft.gear_crafted = draft.gear_crafted or {}
			draft.gear_crafted[item.uuid] = change
		end, { status = 200, body = { items = { item }, traits = {} } }
	end
	-- crafting.lua:35-47 upgrade<Weapon|Gadget>Rarity {gearId}: stores.upgraded; cost rarityUpgrade keyed by
	-- the current rarity (crafting_mechanicus_settings.lua:96-105).
	local function upgrade(body, gadget_op)
		local item, master, gadget = craftable(body.gearId)
		if not item then
			return nil, master
		end
		if gadget ~= gadget_op then
			return nil, "wrong item type"
		end
		local overrides = item.masterDataInstance.overrides
		local result, problem = stores.upgraded(
			catalogue,
			item.masterDataInstance.id,
			overrides,
			item.uuid .. "|rarity|" .. tostring(overrides.rarity)
		)
		if not result then
			return nil, problem
		end
		local costs = item_costs(gadget, "rarityUpgrade", tostring(overrides.rarity), overrides)
		if not costs then
			return nil, "uncaptured cost"
		end
		return crafted(item, result, costs)
	end
	-- crafting.lua:65-86 replaceTrait {traitType, traitIndex (0-based), traitId, traitTier}, the views' checks
	-- (crafting_mechanicus_settings.lua:319-376,431-470): blessings on weapons only; never an id another slot
	-- holds nor the held id at a rank not above it; perk ranks up to the mastery's perk unlock (4 without a
	-- mastery, view_element_perks_item.lua:264-318); blessing ranks the sticker book holds seen. FullSolo
	-- also requires the id in the item's pool (stores.perk_pool, stores.trait_pool). The new entry carries
	-- modified = 1 as captured crafted gear does (items.lua:1748-1812 reads it); itemLevel trades the old
	-- entry's rating for the new one. Cost perkReplace or traitReplace keyed by the new rank.
	local function replace(body)
		local item, master, gadget = craftable(body.gearId)
		if not item then
			return nil, master
		end
		local list, index, id, tier = body.traitType, body.traitIndex, body.traitId, body.traitTier
		if list ~= "perks" and list ~= "traits" then
			return nil, "unknown trait type"
		end
		if list == "traits" and gadget then
			return nil, "wrong item type"
		end
		local overrides, master_id = item.masterDataInstance.overrides, item.masterDataInstance.id
		local entries = type(overrides[list]) == "table" and overrides[list]
		if not entries or not natural(index) or type(entries[index + 1]) ~= "table" then
			return nil, "unknown slot"
		end
		if not natural(tier) or tier < 1 or tier > 4 then
			return nil, "invalid rank"
		end
		local pool = list == "perks" and stores.perk_pool(catalogue, master_id)
			or stores.trait_pool(catalogue, master_id)
		if type(id) ~= "string" or not contains(pool, id) then
			return nil, "not in pool"
		end
		for slot, entry in ipairs(entries) do
			if type(entry) == "table" and entry.id == id and (slot ~= index + 1 or (entry.rarity or 0) >= tier) then
				return nil, "wasteful"
			end
		end
		if list == "perks" then
			local track = type(master.parent_pattern) == "string" and track_by_pattern[master.parent_pattern]
			local cap = track and mastery_unlocks(track, select(2, progress(track.id))) or 4
			if tier > cap then
				return nil, "rank locked"
			end
		else
			local category = master.trait_category
			local book = data.account_traits[category]
			local mask = type(book) == "table" and type(book.stickerBook) == "table" and book.stickerBook[id]
			local saved = store.state.blessings and store.state.blessings[category]
			if not natural(mask) or blessing_status(mask, saved and saved[id], tier) ~= "seen" then
				return nil, "blessing not seen"
			end
		end
		local costs = item_costs(gadget, list == "perks" and "perkReplace" or "traitReplace", tostring(tier), overrides)
		if not costs then
			return nil, "uncaptured cost"
		end
		local result = copy(overrides)
		local held = result[list][index + 1]
		result[list][index + 1] = { id = id, rarity = tier, modified = 1 }
		if type(result.itemLevel) == "number" then
			local gained, lost = stores.rating(gadget, list, tier), stores.rating(gadget, list, held.rarity or 0)
			if not gained or not lost then
				return nil, "game settings unavailable"
			end
			result.itemLevel = result.itemLevel + gained - lost
		end
		return crafted(item, result, costs)
	end
	-- crafting.lua:197-204 addExpertise {newLevel}: the absolute level (crafting_mechanicus_settings.lua:
	-- 293-297), above the current one and up to the mastery's expertise cap (10 levels without a mastery,
	-- mastery.lua:332-362), raised by stores.expertised. Cost: the weapon addExpertise start cost of each
	-- added level's tens ("1" below 10), unscaled (crafting_mechanicus_settings.lua:233-277).
	local function expertise(body)
		local item, master, gadget = craftable(body.gearId)
		if not item then
			return nil, master
		end
		if gadget then
			return nil, "wrong item type"
		end
		local overrides, level = item.masterDataInstance.overrides, body.newLevel
		local current = stores.expertise_level(overrides)
		if not current then
			return nil, "no base stats"
		end
		if not natural(level) or level <= current then
			return nil, "invalid expertise level"
		end
		local track = type(master.parent_pattern) == "string" and track_by_pattern[master.parent_pattern]
		local cap = 10
		if track then
			cap = select(2, mastery_unlocks(track, select(2, progress(track.id))))
		end
		if level > cap then
			return nil, "expertise locked"
		end
		local config = data.crafting_costs.costs.weapon
		local start = type(config.addExpertise) == "table" and config.addExpertise.startCost
		local totals, costs = {}, {}
		for step = current + 1, level do
			local list = type(start) == "table" and start[tostring(math.max(math.floor(step / 10) * 10, 1))]
			if type(list) ~= "table" or #list == 0 then
				return nil, "uncaptured cost"
			end
			for _, cost in ipairs(list) do
				if type(cost) ~= "table" or type(cost.type) ~= "string" or not natural(cost.amount) then
					return nil, "uncaptured cost"
				end
				if not totals[cost.type] then
					costs[#costs + 1] = cost.type
				end
				totals[cost.type] = (totals[cost.type] or 0) + cost.amount
			end
		end
		for index, currency in ipairs(costs) do
			costs[index] = { type = currency, amount = totals[currency] }
		end
		local result, problem = stores.expertised(overrides, level, item.uuid .. "|expertise|" .. level)
		if not result then
			return nil, problem
		end
		return crafted(item, result, costs)
	end
	-- crafting.lua:206-212 extractMastery {gearIds, trackId}, at most 41 per request (crafting_service.lua:
	-- 284-343). The barter view offers the operative's unequipped weapons with a mastery pattern, rarity above
	-- minimumRarity and expertise from minimumExpertiseLevel (barter view :367-392) and previews
	-- baseReward + ((expertise - minimum) / 10 + 1) x masteryXpPerExpertiseLevel per item, x the pattern
	-- multiplier for the track's own pattern (:1087-1100, which reads that multiplier under another name and
	-- falls back to 6; FullSolo takes the captured patternMatchMultiplier). The gear is removed and the xp
	-- added to the track up to its last tier's xpLimit (no captured track holds more).
	local function extract(body)
		local track_id, ids = body.trackId, body.gearIds
		local track = type(track_id) == "string" and mastery_tracks[track_id]
		if not track then
			return nil, "unknown track"
		end
		local count = 0
		for _ in pairs(type(ids) == "table" and ids or {}) do
			count = count + 1
		end
		if count == 0 or count ~= #ids or count > 41 then
			return nil, "malformed body"
		end
		local settings = data.crafting_mastery_settings.extractMastery
		local base, per_level, minimum =
			settings.baseReward, settings.masteryXpPerExpertiseLevel, settings.minimumExpertiseLevel
		local min_rarity, multiplier = settings.minimumRarity, settings.patternMatchMultiplier
		if
			not (
				natural(base)
				and natural(per_level)
				and natural(minimum)
				and natural(min_rarity)
				and natural(multiplier)
			)
		then
			return nil, "uncaptured settings"
		end
		local inventory = inventories(data, store.state, (indexes.created(store.state)))[selection()] or {}
		local seen, total = {}, 0
		for _, uuid in ipairs(ids) do
			if seen[uuid] then
				return nil, "duplicate gear"
			end
			seen[uuid] = true
			local item, master, gadget = craftable(uuid)
			if not item then
				return nil, master
			end
			if gadget or type(master.parent_pattern) ~= "string" then
				return nil, "no mastery pattern"
			end
			for _, held in pairs(inventory) do
				if held == uuid then
					return nil, "equipped gear"
				end
			end
			local overrides = item.masterDataInstance.overrides
			local level = stores.expertise_level(overrides)
			if not natural(overrides.rarity) or overrides.rarity < min_rarity + 1 then
				return nil, "rarity too low"
			end
			if not level or level * 10 < minimum then
				return nil, "expertise too low"
			end
			local xp = base + ((level * 10 - minimum) / 10 + 1) * per_level
			total = total + (master.parent_pattern == track.data.pattern and xp * multiplier or xp)
		end
		local xp, rewarded = progress(track_id)
		local gained = math.min(xp + math.floor(total), math.max(xp, track.tiers[#track.tiers].xpLimit)) - xp
		return function(draft)
			draft.gear_removed = draft.gear_removed or {}
			for _, uuid in ipairs(ids) do
				draft.gear_removed[uuid] = true
				if draft.gear_crafted then
					draft.gear_crafted[uuid] = nil
				end
			end
			draft.mastery = draft.mastery or {}
			draft.mastery[track_id] = { xp = xp + gained, rewarded = rewarded }
		end, { status = 200, body = { items = {}, traits = {}, details = { amounts = { [track_id] = gained } } } }
	end
	local operations = {
		upgradeWeaponRarity = function(body)
			return upgrade(body, false)
		end,
		upgradeGadgetRarity = function(body)
			return upgrade(body, true)
		end,
		replaceTrait = replace,
		addExpertise = expertise,
		extractMastery = extract,
	}
	local unoffered = { rerollPerk = true, extractTrait = true, fuseTraits = true }
	-- Returns the delta, the response and the op name, or nil and a reason naming a known op only.
	local function craft(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		local op = type(body) == "table" and body.op
		if unoffered[op] then
			return nil, op .. " not offered by the UI"
		end
		if not operations[op] then
			return nil, "unknown op"
		end
		if not stores then
			return nil, op .. " stores unavailable"
		end
		local mutate, response = operations[op](body)
		if not mutate then
			return nil, op .. " " .. response
		end
		return mutate, response, op
	end

	ctx.crafting_path = crafting_path
	ctx.catalogue = catalogue
	ctx.craft = craft
end

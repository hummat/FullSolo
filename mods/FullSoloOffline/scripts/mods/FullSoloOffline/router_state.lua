-- FullSoloOffline router part: the save's validation (Router.validate_state), the gear id migration
-- (Router.migrate_gear_ids) and the save sections route handlers write. router.lua loads it through Mods.file.dofile
-- with the parts' shared `lib` table as its argument.
local lib = ...
local Router = lib.Router
local UUID = lib.UUID
local V4 = lib.V4
local blessing_status = lib.blessing_status
local captured_wallet = lib.captured_wallet
local catalogued = lib.catalogued
local check_map = lib.check_map
local contract_problem = lib.contract_problem
local core_flags = lib.core_flags
local cosmetic_item = lib.cosmetic_item
local expedition_problem = lib.expedition_problem
local flag = lib.flag
local indexes = lib.indexes
local inventories = lib.inventories
local legal_acceptance = lib.legal_acceptance
local mastery_level = lib.mastery_level
local natural = lib.natural
local offered_gear = lib.offered_gear
local only_fields = lib.only_fields
local penance_gear = lib.penance_gear
local penance_problem = lib.penance_problem
local skin_fits = lib.skin_fits
local threat_valid = lib.threat_valid
local track_progress = lib.track_progress
local trinket_slot_of = lib.trinket_slot_of
local trinket_slots = lib.trinket_slots
local valid_height = lib.valid_height
local valid_list = lib.valid_list

local state_fields = {
	selected_character = true,
	characters = true,
	progression = true,
	wallets = true,
	narrative = true,
	mission_seq = true,
	purchased_offers = true,
	gear_added = true,
	created = true,
	gear_crafted = true,
	gear_removed = true,
	mastery = true,
	blessings = true,
	contracts = true,
	penances = true,
	cosmetics = true,
	master_gear = true,
	legal = true,
	account_core = true,
	weapon_skins = true,
	weapon_trinkets = true,
	havoc = true,
	campaigns = true,
	difficulty = true,
	deleted = true,
	expedition = true,
}

-- Operatives created offline (save field `created`, issue #5) by id, and their gear by uuid.
function indexes.created(state)
	local characters, gear = {}, {}
	for id, entry in pairs(type(state.created) == "table" and state.created or {}) do
		characters[id] = entry.character
		for uuid, item in pairs(entry.gear) do
			gear[uuid] = item
		end
	end
	return characters, gear
end

-- Local save deltas may name captured or created operatives, captured, purchased or created gear
-- and captured wallets. Purchased offer ids and gear no current offer names are history from an
-- earlier store rotation. Crafting (issue #8) may change weapon and gadget overrides, sacrifice gear no
-- operative holds, raise captured mastery tracks and mark captured blessing ranks bought. Problems
-- never carry ids. `data` must already pass Router.validate.
-- `creation` is creation.lua's object; without it a save holding created operatives is refused.
-- `havoc` is havoc.lua's object; without it a save holding a Havoc order is refused.
function Router.validate_state(data, state, creation, havoc)
	if type(state) ~= "table" then
		return false, "state wrong-type"
	end
	for key in pairs(state) do
		if not state_fields[key] then
			return false, "state unknown-field"
		end
	end
	local operatives = indexes.operatives(data)
	local gear = indexes.gear(data)
	local offers, offer_by_gear = indexes.offers(data)
	local offered = offered_gear(data)
	local _, cosmetic_offers = indexes.cosmetics(data)
	local account = data.authentication.sub
	local purchased = type(state.purchased_offers) == "table" and state.purchased_offers or {}
	local added = type(state.gear_added) == "table" and state.gear_added or {}
	-- Each created entry passes creation.check; its id and gear uuids name nothing captured, purchased,
	-- sellable or created elsewhere.
	if state.created ~= nil then
		if not creation then
			return false, "created unavailable"
		end
		local seen = {}
		local function taken(id)
			return id == account
				or operatives[id]
				or gear[id]
				or added[id]
				or offer_by_gear[id]
				or cosmetic_offers[id]
				or seen[id]
		end
		local ok, problem = check_map(state.created, function(id, entry)
			if not id:match("^" .. UUID .. "$") then
				return false, "wrong-id"
			end
			if taken(id) then
				return false, "taken-id"
			end
			seen[id] = true
			local valid, issue = creation.check(id, entry, data.master_items_download)
			if not valid then
				return false, issue
			end
			for uuid in pairs(entry.gear) do
				if taken(uuid) or state.created[uuid] then
					return false, "taken-id"
				end
				seen[uuid] = true
			end
			return true
		end)
		if not ok then
			return false, "created " .. problem
		end
	end
	local created, created_gear = indexes.created(state)
	local function operative(id)
		return operatives[id] or created[id]
	end
	-- Penance reward gear: uuids nothing else in the dataset or the save names.
	local penance_items = {}
	if state.penances ~= nil then
		local seen = {}
		local problem = penance_problem(data, state.penances, function(uuid)
			if
				uuid == account
				or operatives[uuid]
				or gear[uuid]
				or added[uuid]
				or offer_by_gear[uuid]
				or offered[uuid]
				or created[uuid]
				or created_gear[uuid]
				or cosmetic_offers[uuid]
				or seen[uuid]
			then
				return false
			end
			seen[uuid] = true
			return true
		end)
		if problem then
			return false, "penances " .. problem
		end
		penance_items = penance_gear(data.master_items_download, state.penances)
	end
	-- Bought cosmetics (issue #14): { [gear id] = master id } of offers the captured credits cosmetics
	-- stores sell, never captured gear.
	local cosmetic_items = {}
	if state.cosmetics ~= nil then
		local ok, problem = check_map(state.cosmetics, function(uuid, master_id)
			if type(master_id) ~= "string" then
				return false, "wrong-type"
			end
			if cosmetic_offers[uuid] == nil then
				return false, "unoffered-gear"
			end
			if cosmetic_offers[uuid] ~= master_id then
				return false, "wrong-master"
			end
			if gear[uuid] or added[uuid] or created_gear[uuid] or penance_items[uuid] or offer_by_gear[uuid] then
				return false, "taken-gear"
			end
			cosmetic_items[uuid] = cosmetic_item(data.master_items_download, master_id)
			return true
		end)
		if not ok then
			return false, "cosmetics " .. problem
		end
	end
	-- Gear minted for an always-owned item equipped by master id (router_writes.lua master_equip):
	-- { [gear id] = master id }, version 4 ids naming nothing else. The item must be always owned while the
	-- catalogue holds it (issue #4).
	local master_items = {}
	if state.master_gear ~= nil then
		local ok, problem = check_map(state.master_gear, function(uuid, master_id)
			if type(master_id) ~= "string" then
				return false, "wrong-type"
			end
			if not uuid:match(V4) then
				return false, "wrong-id"
			end
			if
				uuid == account
				or operatives[uuid]
				or created[uuid]
				or gear[uuid]
				or added[uuid]
				or created_gear[uuid]
				or penance_items[uuid]
				or cosmetic_items[uuid]
				or offer_by_gear[uuid]
				or offered[uuid]
				or cosmetic_offers[uuid]
			then
				return false, "taken-gear"
			end
			local master = data.master_items_download[master_id]
			if type(master) == "table" and master.always_owned ~= true then
				return false, "not-always-owned"
			end
			master_items[uuid] = cosmetic_item(data.master_items_download, master_id)
			return true
		end)
		if not ok then
			return false, "master_gear " .. problem
		end
	end
	-- Weapon cosmetics applied offline (issue #14). weapon_skins is { [weapon gear id] = skin master id,
	-- or "" once removed }. weapon_trinkets is { [weapon gear id] = { [trinket path] = trinket master id,
	-- or "" once removed } }, the path dotted below the weapon's attachments as the request names it.
	-- Captured weapons keep these master ids in overrides.slot_weapon_skin and overrides.attachments.
	-- FullSolo's rule (the server's is unknown) is that the account holds gear of that master in the slot.
	-- A skin must also fit the weapon (skin_fits). A trinket path must end in a trinket slot, and in one of
	-- the weapon item's trinket slots when the catalogue holds the item.
	local held = {}
	for _, map in ipairs({ gear, added, created_gear, penance_items, cosmetic_items }) do
		for _, item in pairs(map) do
			local instance = type(item) == "table" and item.masterDataInstance
			if type(instance) == "table" and type(instance.id) == "string" then
				for _, slot in ipairs(type(item.slots) == "table" and item.slots or {}) do
					held[slot] = held[slot] or {}
					held[slot][instance.id] = true
				end
			end
		end
	end
	local function weapon_of(uuid)
		return gear[uuid] or added[uuid] or created_gear[uuid] or penance_items[uuid]
	end
	if state.weapon_skins ~= nil then
		local ok, problem = check_map(state.weapon_skins, function(uuid, skin)
			local weapon = weapon_of(uuid)
			if not weapon then
				return false, "unknown-gear"
			end
			if type(skin) ~= "string" then
				return false, "wrong-type"
			end
			if skin == "" then
				return true
			end
			if not (held.slot_weapon_skin or {})[skin] then
				return false, "unowned-skin"
			end
			if skin_fits(data.master_items_download, weapon, skin) == false then
				return false, "unfitting-skin"
			end
			return true
		end)
		if not ok then
			return false, "weapon_skins " .. problem
		end
	end
	if state.weapon_trinkets ~= nil then
		local ok, problem = check_map(state.weapon_trinkets, function(uuid, trinkets)
			local weapon = weapon_of(uuid)
			if not weapon then
				return false, "unknown-gear"
			end
			local instance = type(weapon.masterDataInstance) == "table" and weapon.masterDataInstance
			local master = instance and data.master_items_download[instance.id]
			local slots = type(master) == "table" and trinket_slots(master.attachments)
			return check_map(trinkets, function(path, trinket)
				local slot_id = trinket_slot_of(path)
				if not slot_id or slots and (not slots[slot_id] or slots[slot_id].path ~= path) then
					return false, "unknown-slot"
				end
				if type(trinket) ~= "string" then
					return false, "wrong-type"
				end
				if trinket ~= "" and not (held[slot_id] or {})[trinket] then
					return false, "unowned-trinket"
				end
				return true
			end)
		end)
		if not ok then
			return false, "weapon_trinkets " .. problem
		end
	end
	-- Captured operatives deleted offline: { [captured id] = true }. A deleted created operative leaves
	-- `created` instead. Every answer leaves a deleted operative out, so it cannot be the selected one.
	if state.deleted ~= nil then
		local ok, problem = check_map(state.deleted, function(id, value)
			if value ~= true then
				return false, "wrong-type"
			end
			if not operatives[id] then
				return false, "unknown-operative"
			end
			return true
		end)
		if not ok then
			return false, "deleted " .. problem
		end
	end
	if
		state.selected_character ~= nil
		and (not operative(state.selected_character) or state.deleted and state.deleted[state.selected_character])
	then
		return false, "selected_character unknown-operative"
	end
	if state.mission_seq ~= nil and not natural(state.mission_seq) then
		return false, "mission_seq not-natural"
	end
	if state.legal ~= nil and not legal_acceptance(state.legal) then
		return false, "legal wrong-shape"
	end
	if state.account_core ~= nil and not core_flags(state.account_core) then
		return false, "account_core wrong-shape"
	end
	local catalogue = data.master_items_download
	local tracks = indexes.tracks(data)
	local track_states = indexes.track_states(data)
	local equipped = {}
	for _, inventory in pairs(inventories(data, state, created)) do
		for _, uuid in pairs(inventory) do
			equipped[uuid] = true
		end
	end
	-- Gear whose item the catalogue lacks (catalogued, issue #4) keeps its saved crafting and sacrifice.
	local function craftable(uuid)
		local item = gear[uuid] or added[uuid] or created_gear[uuid]
		if type(item) ~= "table" or type(item.masterDataInstance) ~= "table" then
			return false
		end
		if not catalogued(catalogue, item) then
			return true
		end
		local kind = catalogue[item.masterDataInstance.id].item_type
		return kind == "WEAPON_MELEE" or kind == "WEAPON_RANGED" or kind == "GADGET"
	end
	-- A blessing or perk a later catalogue lacks stays saved: the client drops it from the item
	-- (master_items.lua:92-120,135), and crafting checks the catalogue when it writes one.
	local function trait_entry(entry)
		return only_fields(entry, { id = true, rarity = true, value = true, modified = true })
			and type(entry.id) == "string"
			and natural(entry.rarity)
			and entry.rarity >= 1
			and entry.rarity <= 4
			and (entry.value == nil or type(entry.value) == "number")
			and (entry.modified == nil or entry.modified == 1)
	end
	local function stat_entry(entry)
		return only_fields(entry, { name = true, value = true })
			and type(entry.name) == "string"
			and type(entry.value) == "number"
			and entry.value >= 0
			and entry.value <= 1
	end
	local checks = {
		characters = function(id, entry)
			local character = operative(id)
			if not character then
				return false, "unknown-operative"
			end
			return check_map(entry, function(field, value)
				if field == "inventory" then
					-- The item must fit the slot; the operative need not have held the slot before. Gear whose item
					-- the catalogue lacks stays equipped unchecked: penance gear takes its slots from the catalogue.
					return check_map(value, function(slot, gear_id)
						if gear_id == false then
							return true -- emptied offline (the router's unequip)
						end
						local item = gear[gear_id]
							or added[gear_id]
							or created_gear[gear_id]
							or penance_items[gear_id]
							or cosmetic_items[gear_id]
							or master_items[gear_id]
						if not item then
							return false, "unknown-gear"
						end
						local fits = false
						for _, name in ipairs(type(item.slots) == "table" and item.slots or {}) do
							fits = fits or name == slot
						end
						if not fits and catalogued(catalogue, item) then
							return false, "wrong-slot"
						end
						return true
					end)
				elseif field == "body_build" then
					-- Archetype settings are not loaded when the save is, so only the type is checked here;
					-- the /bodybuild write checked the value against the operative's archetype.
					if type(value) ~= "string" then
						return false, "wrong-body-build"
					end
					return true
				elseif field == "character_height" then
					if not valid_height(value) then
						return false, "invalid-height"
					end
					return true
				elseif field == "vocation" then
					return check_map(value, function(name, packed)
						if name ~= "talents" and name ~= "expertise" then
							return false, "unknown-field"
						end
						if type(packed) ~= "string" then
							return false, "not-string"
						end
						return true
					end)
				end
				return false, "unknown-field"
			end)
		end,
		progression = function(id, entry)
			if not operative(id) then
				return false, "unknown-operative"
			end
			return check_map(entry, function(field, value)
				if field ~= "currentXp" then
					return false, "unknown-field"
				end
				if not natural(value) then
					return false, "not-natural"
				end
				return true
			end)
		end,
		wallets = function(owner, entry)
			if owner ~= account and not operatives[owner] then
				return false, "unknown-owner"
			end
			return check_map(entry, function(currency, wallet)
				if not captured_wallet(data, owner, currency) then
					return false, "uncaptured-wallet"
				end
				if type(wallet) ~= "table" then
					return false, "wrong-type"
				end
				for field in pairs(wallet) do
					if field ~= "amount" and field ~= "lastTransactionId" then
						return false, "unknown-field"
					end
				end
				if not natural(wallet.amount) then
					return false, "amount not-natural"
				end
				if wallet.lastTransactionId ~= nil and not natural(wallet.lastTransactionId) then
					return false, "lastTransactionId not-natural"
				end
				return true
			end)
		end,
		narrative = function(id, entry)
			-- Only operatives whose narrative is captured or created empty, so the merged read can be served.
			if not created[id] and (not operatives[id] or data["character_narrative." .. id] == nil) then
				return false, "unknown-operative"
			end
			return check_map(entry, function(kind, values)
				-- narrative_manager.lua:182-213: stories hold chapter backend ids, events booleans.
				local expected = kind == "events" and "boolean" or kind == "stories" and "number"
				if not expected then
					return false, "unknown-field"
				end
				return check_map(values, function(_, value)
					if type(value) ~= expected then
						return false, "wrong-type"
					end
					return true
				end)
			end)
		end,
		-- Any id: one no current store names is a purchase from an earlier rotation. Ownership of a
		-- current offer also needs its gear (owns).
		purchased_offers = function(_, value)
			if value ~= true then
				return false, "wrong-type"
			end
			return true
		end,
		-- Purchased gear as the gear pages serve it (gear.lua:10-34 keys it by uuid), never captured.
		-- Gear of a current offer is that purchased offer's gearId. Gear no current offer names was
		-- bought in an earlier rotation: it must name a known operative. The catalogue need not hold its
		-- item (catalogued, issue #4).
		gear_added = function(uuid, item)
			if gear[uuid] then
				return false, "captured-gear"
			end
			local offer_id = offer_by_gear[uuid]
			if offer_id and purchased[offer_id] ~= true or not offer_id and offered[uuid] then
				return false, "unpurchased-gear"
			end
			if type(item) ~= "table" then
				return false, "wrong-type"
			end
			for field in pairs(item) do
				if field ~= "characterId" and field ~= "slots" and field ~= "masterDataInstance" then
					return false, "unknown-field"
				end
			end
			local owner = offer_id and offers[offer_id].operative or operative(item.characterId) and item.characterId
			if not owner or item.characterId ~= owner then
				return false, "wrong-operative"
			end
			local slots, count = item.slots, 0
			if type(slots) ~= "table" or #slots == 0 then
				return false, "slots wrong-type"
			end
			for _, slot in pairs(slots) do
				if type(slot) ~= "string" then
					return false, "slots wrong-type"
				end
				count = count + 1
			end
			if count ~= #slots then
				return false, "slots wrong-type"
			end
			local master = item.masterDataInstance
			if
				type(master) ~= "table"
				or type(master.overrides) ~= "table"
				or type(master.id) ~= "string"
				or offer_id and master.id ~= offers[offer_id].offer.description.id
			then
				return false, "wrong-master"
			end
			for field in pairs(master) do
				if field ~= "id" and field ~= "overrides" then
					return false, "unknown-field"
				end
			end
			return true
		end,
		-- Crafted overrides fields of known weapon or gadget gear.
		gear_crafted = function(uuid, crafted)
			if not craftable(uuid) then
				return false, "not-craftable"
			end
			if type(crafted) ~= "table" then
				return false, "wrong-type"
			end
			for field, value in pairs(crafted) do
				local ok
				if field == "rarity" then
					ok = natural(value) and value >= 1 and value <= 5
				elseif field == "baseItemLevel" or field == "itemLevel" then
					ok = natural(value)
				elseif field == "perks" or field == "traits" then
					ok = valid_list(value, trait_entry)
				elseif field == "base_stats" or field == "expertise_stat_increases" then
					ok = valid_list(value, stat_entry)
				else
					return false, "unknown-field"
				end
				if not ok then
					return false, field .. " invalid"
				end
			end
			return true
		end,
		-- Sacrificed gear: known weapons no operative holds.
		gear_removed = function(uuid, value)
			if value ~= true then
				return false, "wrong-type"
			end
			if not craftable(uuid) then
				return false, "not-craftable"
			end
			if equipped[uuid] then
				return false, "equipped-gear"
			end
			return true
		end,
		-- Weapon mastery tracks only: xp up to the last tier's xpLimit (or the captured xp above it), claims up
		-- to the last tier the served xp reaches. The router serves the higher of captured and saved progress,
		-- so saved progress below the captured one is a save from before a game-data re-sync, not an error.
		-- A track id the mastery list lacks is one a later re-sync retired with its weapon: its progress stays
		-- saved with a shape check only and is not served.
		mastery = function(id, entry)
			if type(entry) ~= "table" or not only_fields(entry, { xp = true, rewarded = true }) then
				return false, "wrong-type"
			end
			local track = tracks[id]
			if not track then
				if type(id) ~= "string" or not id:match("^" .. UUID .. "$") then
					return false, "unknown-track"
				end
				local claimed = entry.rewarded
				if
					natural(entry.xp)
					and type(claimed) == "number"
					and claimed == math.floor(claimed)
					and claimed >= -1
				then
					return true
				end
				return false, "wrong-type"
			end
			local xp, rewarded = track_progress(track_states[id])
			if not natural(entry.xp) or entry.xp > math.max(xp, track.tiers[#track.tiers].xpLimit) then
				return false, "xp out-of-range"
			end
			local claimed = entry.rewarded
			if
				type(claimed) ~= "number"
				or claimed ~= math.floor(claimed)
				or claimed < -1
				or claimed > rewarded and claimed >= mastery_level(track, math.max(xp, entry.xp))
			then
				return false, "rewarded out-of-range"
			end
			return true
		end,
		-- Bought blessing ranks as sticker-book seen bits of captured, valid ranks.
		blessings = function(category, entry)
			local book = type(data.account_traits[category]) == "table" and data.account_traits[category]
			if not book or type(book.stickerBook) ~= "table" or not natural(book.numRanks) then
				return false, "unknown-category"
			end
			return check_map(entry, function(name, bits)
				local mask = book.stickerBook[name]
				if not natural(mask) then
					return false, "unknown-blessing"
				end
				if not natural(bits) or bits == 0 or bits >= 2 ^ book.numRanks then
					return false, "bits invalid"
				end
				for rank = 1, book.numRanks do
					if flag(bits, rank - 1) and blessing_status(mask, nil, rank) == "invalid" then
						return false, "invalid-rank"
					end
				end
				return true
			end)
		end,
		-- Melk's contract of a captured or created operative.
		contracts = function(id, contract)
			if not operative(id) then
				return false, "unknown-operative"
			end
			local problem = contract_problem(contract)
			if problem then
				return false, problem
			end
			return true
		end,
		-- Story missions completed offline (issue #28), by campaign and mission. A game-data re-sync replaces
		-- the campaigns list, so names it no longer holds stay valid; served access lists apply only the
		-- names they list, and mission_complete saves only listed ones.
		campaigns = function(id, entry)
			if not operative(id) then
				return false, "unknown-operative"
			end
			return check_map(entry, function(campaign, missions)
				if type(campaign) ~= "string" then
					return false, "wrong-type"
				end
				return check_map(missions, function(mission, value)
					if type(mission) ~= "string" or value ~= true then
						return false, "wrong-type"
					end
					return true
				end)
			end)
		end,
		-- Threat level progress (issue #29) of a captured or created operative.
		difficulty = function(id, entry)
			if not operative(id) then
				return false, "unknown-operative"
			end
			return threat_valid(entry)
		end,
	}
	for name, check in pairs(checks) do
		if state[name] ~= nil then
			local ok, problem = check_map(state[name], check)
			if not ok then
				return false, name .. " " .. problem
			end
		end
	end
	-- Havoc (issue #12): the saved order, activated mission and ranks within the captured rank system.
	if state.havoc ~= nil then
		if not havoc then
			return false, "havoc unavailable"
		end
		local problem = havoc.check(state.havoc)
		if problem then
			return false, "havoc " .. problem
		end
	end
	-- Expeditions (issue #36): claimed nodes and statistics (expedition_problem).
	if state.expedition ~= nil then
		local problem = expedition_problem(state.expedition)
		if problem then
			return false, "expedition " .. problem
		end
	end
	return true
end

-- Issue #21: before Stores.gear_id the generated stores minted gear ids outside version 4 form, which
-- the client's inventory drops. A save's gear ids in another form are rewritten with `gear_id`
-- (Stores.gear_id) wherever the save names gear: the keys of gear_added, gear_crafted, gear_removed and
-- each created operative's gear, and the values of each saved and created inventory. Regenerated offers
-- carry the same rewritten ids, so purchases stay owned. Returns the number of rewritten ids, or nil and
-- a reason without ids when a rewritten id would name something the save or the dataset already names.
-- Runs on a loaded save before Router.validate_state, which then checks the result as any save. Penance
-- reward gear was always minted in version 4 form, so its ids are only reserved here.
function Router.migrate_gear_ids(data, state, gear_id)
	if type(state) ~= "table" then
		return 0
	end
	local keyed, inventories_of = {}, {}
	for _, field in ipairs({ "gear_added", "gear_crafted", "gear_removed", "weapon_skins", "weapon_trinkets" }) do
		if type(state[field]) == "table" then
			keyed[#keyed + 1] = state[field]
		end
	end
	local function inventory_of(holder)
		if type(holder) == "table" and type(holder.inventory) == "table" then
			inventories_of[#inventories_of + 1] = holder.inventory
		end
	end
	for _, entry in pairs(type(state.characters) == "table" and state.characters or {}) do
		inventory_of(entry)
	end
	-- Every id the dataset or the save names, gear or not; gear the ids the save names as gear.
	local named, gear = { [data.authentication.sub] = true }, {}
	for id, entry in pairs(type(state.created) == "table" and state.created or {}) do
		named[id] = true
		if type(entry) == "table" then
			if type(entry.gear) == "table" then
				keyed[#keyed + 1] = entry.gear
			end
			inventory_of(entry.character)
		end
	end
	for id in pairs(indexes.operatives(data)) do
		named[id] = true
	end
	for id in pairs(indexes.gear(data)) do
		named[id] = true
	end
	for id in pairs(offered_gear(data)) do
		named[id] = true
	end
	-- Bought cosmetics keep their version 4 store ids; a migrated id must not take one.
	for id in pairs(select(2, indexes.cosmetics(data))) do
		named[id] = true
	end
	for _, maps in pairs(type(state.penances) == "table" and { state.penances.claimed, state.penances.track } or {}) do
		for _, map in pairs(type(maps) == "table" and maps or {}) do
			for id in pairs(type(map) == "table" and map or {}) do
				named[id] = true
			end
		end
	end
	for _, map in ipairs(keyed) do
		for id in pairs(map) do
			named[id], gear[id] = true, true
		end
	end
	for _, inventory in ipairs(inventories_of) do
		for _, id in pairs(inventory) do
			named[id], gear[id] = true, true
		end
	end
	local renamed, claimed, count = {}, {}, 0
	for id in pairs(gear) do
		if type(id) == "string" and id:match("^" .. UUID .. "$") and not id:match(V4) then
			local new = gear_id(id)
			if named[new] or claimed[new] then
				return nil, "gear id migration collision"
			end
			renamed[id], claimed[new], count = new, true, count + 1
		end
	end
	if count == 0 then
		return 0
	end
	for _, map in ipairs(keyed) do
		local moved = {}
		for id, value in pairs(map) do
			if renamed[id] then
				moved[id] = value
			end
		end
		for id, value in pairs(moved) do
			map[id], map[renamed[id]] = nil, value
		end
	end
	for _, inventory in ipairs(inventories_of) do
		for slot, id in pairs(inventory) do
			if renamed[id] then
				inventory[slot] = renamed[id]
			end
		end
	end
	return count
end

local function section(state, name, id)
	state[name] = state[name] or {}
	state[name][id] = state[name][id] or {}
	return state[name][id]
end

lib.section = section

return lib

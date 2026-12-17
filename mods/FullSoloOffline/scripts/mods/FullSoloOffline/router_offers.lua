-- FullSoloOffline router part: served inventories, the personal store offers FullSolo sells, credits cosmetics and
-- weapon cosmetics. router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...
local UUID = lib.UUID
local V4 = lib.V4
local copy = lib.copy
local indexes = lib.indexes
local natural = lib.natural

-- Served inventories by operative: captured or created inventory with saved slot changes. A saved slot of
-- false was emptied offline (the router's unequip) and is served empty.
local function inventories(data, state, created)
	local result = {}
	local function add(id, inventory)
		result[id] = {}
		for slot, uuid in pairs(type(inventory) == "table" and inventory or {}) do
			result[id][slot] = uuid
		end
		local saved = state.characters and state.characters[id]
		for slot, uuid in pairs(type(saved) == "table" and type(saved.inventory) == "table" and saved.inventory or {}) do
			result[id][slot] = uuid or nil
		end
	end
	for _, character in ipairs(data.characters.characters) do
		add(character.id, character.inventory)
	end
	for id, character in pairs(created) do
		add(id, character.inventory)
	end
	return result
end

-- Offers FullSolo can sell: personal offers of captured credits_store_<archetype> and
-- marks_store_<archetype> storefronts (store.lua:36-62,120-146 fetch them with personal=true) whose
-- description is a pre-rolled item (gearId, master id, overrides) the catalogue knows with slots.
-- random-item and cosmetics offers are rolled or granted by the server and stay out of this index;
-- the armoury's random-item offers are sold through armoury_purchase (router_purchases.lua).
-- Offer ids and gear ids occurring more than once are dropped. Returns offers by offerId
-- ({offer, storefront, operative}) and offer ids by gearId.
function indexes.offers(data)
	local offers, by_gear, offer_count, gear_count = {}, {}, {}, {}
	for name, body in pairs(data) do
		local store_name, operative = name:match("^storefront_([%w_]+)%.(" .. UUID .. ")$")
		if
			store_name
			and (store_name:match("^credits_store_%a+$") or store_name:match("^marks_store_%a+$"))
			and type(body) == "table"
			and body.name == store_name
			and type(body.personal) == "table"
		then
			for _, offer in ipairs(body.personal) do
				local description = type(offer) == "table" and offer.description
				local price = type(offer) == "table" and type(offer.price) == "table" and offer.price.amount
				local master = type(description) == "table"
					and type(description.id) == "string"
					and data.master_items_download[description.id]
				if
					type(description) == "table"
					and type(offer.offerId) == "string"
					and offer.state == "active"
					and type(description.gearId) == "string"
					and description.id ~= "random-item"
					and type(description.overrides) == "table"
					and type(master) == "table"
					and type(master.slots) == "table"
					and type(price) == "table"
					and type(price.type) == "string"
					and natural(price.amount)
				then
					offer_count[offer.offerId] = (offer_count[offer.offerId] or 0) + 1
					gear_count[description.gearId] = (gear_count[description.gearId] or 0) + 1
					offers[offer.offerId] = { offer = offer, storefront = body, operative = operative }
					by_gear[description.gearId] = offer.offerId
				end
			end
		end
	end
	for offer_id, entry in pairs(offers) do
		local gear_id = entry.offer.description.gearId
		if offer_count[offer_id] > 1 or gear_count[gear_id] > 1 then
			offers[offer_id] = nil
		end
	end
	for gear_id, offer_id in pairs(by_gear) do
		if not offers[offer_id] then
			by_gear[gear_id] = nil
		end
	end
	return offers, by_gear
end

-- Gear ids of every captured personal offer, sellable or not.
local function offered_gear(data)
	local gear_ids = {}
	for name, body in pairs(data) do
		if name:match("^storefront_") and type(body) == "table" and type(body.personal) == "table" then
			for _, offer in ipairs(body.personal) do
				local description = type(offer) == "table" and offer.description
				if type(description) == "table" and description.gearId ~= nil then
					gear_ids[description.gearId] = true
				end
			end
		end
	end
	return gear_ids
end

-- The save owns a captured offer when it bought that offer's gear. A purchased offer id alone may
-- be history: after a re-sync (tools/resync.py) the stores come from a newer rotation, and
-- marks_store offer ids recur across rotations with new gear.
local function owns(state, offer)
	local description = type(offer) == "table" and offer.description
	return type(description) == "table"
		and state.purchased_offers ~= nil
		and state.purchased_offers[offer.offerId] == true
		and state.gear_added ~= nil
		and state.gear_added[description.gearId] ~= nil
end

-- Credits cosmetics (issue #14). The cosmetics vendor fetches credits_cosmetics_store_<archetype> and
-- credits_weapon_cosmetics_store_<archetype> without personal offers and reads their public offers
-- (store.lua:72-134; store_service.lua:237-243), one tab per archetype, each with the current operative's
-- characterId (cosmetics_vendor_view.lua:681-691; store_service.lua:117-120). The premium stores
-- (premium_store_*, aquilas) are not among them and stay denied.
local function cosmetics_store(name)
	return type(name) == "string"
		and (name:match("^credits_cosmetics_store_%a+$") or name:match("^credits_weapon_cosmetics_store_%a+$"))
			~= nil
end

-- A captured body of a cosmetics store: its own name, a catalog id and a public offer list.
local function cosmetics_body(name, body)
	return type(body) == "table"
			and body.name == name
			and type(body.public) == "table"
			and type(body.catalog) == "table"
			and type(body.catalog.id) == "string"
			and body
		or nil
end

-- One cosmetic of an offer or bundle entry: a version 4 gear id (the client drops others, issue #21) and a
-- master id without overrides (every captured cosmetics offer holds none). With a catalogue, only an item
-- it holds with slots is sold; the save keeps a bought cosmetic whose item a later catalogue lacks (issue #4).
local function cosmetic_entry(catalogue, description)
	local master = type(description) == "table"
		and type(description.id) == "string"
		and (not catalogue or catalogue[description.id])
	if
		not master
		or catalogue and (type(master) ~= "table" or type(master.slots) ~= "table")
		or type(description.gearId) ~= "string"
		or not description.gearId:match(V4)
		or type(description.overrides) ~= "table"
		or next(description.overrides) ~= nil
	then
		return nil
	end
	return { gear_id = description.gearId, master_id = description.id }
end

-- What a cosmetics offer sells, as a list of cosmetic entries, or nil when FullSolo cannot sell it: an
-- active offer priced in credits, either an item_instance or a bundle whose entries each carry a sku id
-- and a credits discountValue (cosmetics_vendor_view.lua:697-742; vendor_view_base.lua:466-631).
local function cosmetic_entries(catalogue, offer)
	local price = type(offer) == "table" and type(offer.price) == "table" and offer.price
	local amount = price and type(price.amount) == "table" and price.amount
	local sku, description = price and offer.sku, price and offer.description
	---@cast price -false -- Read only past `not amount`; amount is set only when price is a table.
	if
		not amount
		or offer.state ~= "active"
		or amount.type ~= "credits"
		or not natural(amount.amount)
		or type(price.id) ~= "string"
		or type(sku) ~= "table"
		or type(description) ~= "table"
	then
		return nil
	end
	if sku.category == "item_instance" then
		local entry = cosmetic_entry(catalogue, description)
		return entry and { entry } or nil
	end
	local bundled = sku.category == "bundle" and type(description.contents) == "table" and description.contents.bundled
	if type(bundled) ~= "table" or #bundled == 0 then
		return nil
	end
	local entries = {}
	for index, info in ipairs(bundled) do
		local entry = type(info) == "table" and cosmetic_entry(catalogue, info.description)
		local discount = entry and info.discountValue
		if
			not entry
			or type(info.sku) ~= "table"
			or type(info.sku.id) ~= "string"
			or type(discount) ~= "table"
			or discount.type ~= "credits"
			or not natural(discount.amount)
		then
			return nil
		end
		entry.sku_id, entry.discount = info.sku.id, discount.amount
		entries[index] = entry
	end
	return entries
end

-- The captured cosmetics stores by name (the first capture in name order when several operatives
-- fetched one) and the master id of every gear id they sell. A gear id sold as two items is dropped.
function indexes.cosmetics(data)
	local stores, items, conflicts, names = {}, {}, {}, {}
	for name in pairs(data) do
		names[#names + 1] = name
	end
	table.sort(names)
	for _, name in ipairs(names) do
		local store_name = name:match("^storefront_([%w_]+)%." .. UUID .. "$")
		local body = cosmetics_store(store_name) and cosmetics_body(store_name, data[name])
		if body then
			stores[store_name] = stores[store_name] or body
			for _, offer in ipairs(body.public) do
				for _, entry in ipairs(cosmetic_entries(nil, offer) or {}) do
					if items[entry.gear_id] and items[entry.gear_id] ~= entry.master_id then
						conflicts[entry.gear_id] = true
					end
					items[entry.gear_id] = entry.master_id
				end
			end
		end
	end
	for gear_id in pairs(conflicts) do
		items[gear_id] = nil
	end
	return stores, items
end

-- A bought cosmetic as the gear pages serve it: the captured cosmetics' shape, account gear without
-- characterId (gear_service.lua:250-262 lists such gear for every operative), no overrides.
local function cosmetic_item(catalogue, master_id)
	local entry = catalogue[master_id]
	return {
		slots = copy(type(entry) == "table" and entry.slots or {}),
		masterDataInstance = { id = master_id, overrides = {} },
	}
end

local function has_slot(item, slot)
	for _, name in ipairs(type(item) == "table" and type(item.slots) == "table" and item.slots or {}) do
		if name == slot then
			return true
		end
	end
	return false
end

-- Weapon skins (issue #14): the inventory lists a skin for a weapon when the skin's
-- weapon_template_restriction holds the weapon master's weapon_template (inventory_weapon_cosmetics_view.lua:
-- 684-686,868-877). True or false when the catalogue holds both items, nil when it lacks one (issue #4).
local function skin_fits(catalogue, weapon, skin_master)
	local instance = type(weapon) == "table" and weapon.masterDataInstance
	local weapon_master = type(instance) == "table" and catalogue[instance.id]
	local skin = catalogue[skin_master]
	if type(weapon_master) ~= "table" or type(skin) ~= "table" then
		return nil
	end
	local template, restriction = weapon_master.weapon_template, skin.weapon_template_restriction
	if type(template) ~= "string" or type(restriction) ~= "table" then
		return false
	end
	for _, name in ipairs(restriction) do
		if name == template then
			return true
		end
	end
	return false
end

-- Weapon trinkets (issue #14): the trinket slots of an item's attachments as Items finds them
-- (items.lua:442-499), slot_trinket_1 and slot_trinket_2 nodes outside any other item slot, as
-- { [slot id] = { path = dotted path below attachments, node = node } }. Items skips the keys of
-- ItemSlotSettings, which are all slot_* names (item_slot_settings.lua), so FullSolo skips any slot_* key.
local TRINKET_SLOTS = { "slot_trinket_1", "slot_trinket_2" }
local function trinket_slots(attachments)
	local slots = {}
	local function walk(node, prefix)
		for key, child in pairs(node) do
			if type(key) == "string" and type(child) == "table" then
				local path = prefix and prefix .. "." .. key or key
				if key == TRINKET_SLOTS[1] or key == TRINKET_SLOTS[2] then
					slots[key] = slots[key] or { path = path, node = child }
				elseif not key:match("^slot_") then
					walk(child, path)
				end
			end
		end
	end
	if type(attachments) == "table" then
		walk(attachments)
	end
	return slots
end

-- The slot id a trinket path ends in, nil for any other path.
local function trinket_slot_of(path)
	local slot_id = type(path) == "string" and path:match("([^.]+)$")
	return (slot_id == TRINKET_SLOTS[1] or slot_id == TRINKET_SLOTS[2]) and slot_id or nil
end

-- The path the client attaches a trinket at (items.lua:517-546,1188-1197): the weapon item's slot of the
-- first trinket slot that the layout item does not mark unused. The layout item is the preview item of the
-- weapon's skin, or the weapon item itself without one. Nil when the catalogue lacks the weapon item or no
-- slot is live.
local UNUSED_TRINKET = "content/items/weapons/player/trinkets/unused_trinket" -- items.lua:440
local function live_trinket_path(catalogue, weapon)
	local instance = weapon.masterDataInstance
	local master = catalogue[instance.id]
	if type(master) ~= "table" then
		return nil
	end
	local skin_id = type(instance.overrides) == "table" and instance.overrides.slot_weapon_skin
		or master.slot_weapon_skin
	local skin = type(skin_id) == "string" and catalogue[skin_id]
	---@type table|false
	local layout = type(skin) == "table" and type(skin.preview_item) == "string" and catalogue[skin.preview_item]
	if type(layout) ~= "table" then
		layout = master
	end
	local layout_slots, master_slots = trinket_slots(layout.attachments), trinket_slots(master.attachments)
	for _, slot_id in ipairs(TRINKET_SLOTS) do
		local slot = layout_slots[slot_id]
		local name = slot and (type(slot.node.item) == "table" and slot.node.item.name or slot.node.item)
		if slot and name ~= UNUSED_TRINKET then
			return master_slots[slot_id] and master_slots[slot_id].path
		end
	end
	return nil
end

-- Weapon cosmetics applied offline on a gear item (issue #14). A skin master id replaces
-- overrides.slot_weapon_skin, and trinkets by path set their attachment's item. "" drops the override,
-- so the catalogue item's own value shows (master_items.lua:122-137 merges overrides over the catalogue
-- item).
local function dress_weapon(item, skin, trinkets)
	local instance = item.masterDataInstance
	if type(instance) ~= "table" or skin == nil and trinkets == nil then
		return item
	end
	if type(instance.overrides) ~= "table" then
		instance.overrides = {}
	end
	local overrides = instance.overrides
	if skin ~= nil then
		overrides.slot_weapon_skin = skin ~= "" and skin or nil
	end
	for path, trinket in pairs(trinkets or {}) do
		if type(overrides.attachments) ~= "table" then
			overrides.attachments = {}
		end
		local node = overrides.attachments
		for key in path:gmatch("[^.]+") do
			if type(node[key]) ~= "table" then
				node[key] = {}
			end
			node = node[key]
		end
		node.item = trinket ~= "" and trinket or nil
	end
	return item
end

lib.inventories = inventories
lib.offered_gear = offered_gear
lib.owns = owns
lib.cosmetics_store = cosmetics_store
lib.cosmetic_entries = cosmetic_entries
lib.cosmetic_item = cosmetic_item
lib.has_slot = has_slot
lib.skin_fits = skin_fits
lib.trinket_slots = trinket_slots
lib.trinket_slot_of = trinket_slot_of
lib.live_trinket_path = live_trinket_path
lib.dress_weapon = dress_weapon

return lib

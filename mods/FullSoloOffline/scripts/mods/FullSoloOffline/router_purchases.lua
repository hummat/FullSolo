-- FullSoloOffline router part: store purchases: personal offers, the armoury, cosmetics, weapon cosmetics and wallet
-- grants. router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local UUID = lib.UUID
	local captured_wallet = lib.captured_wallet
	local copy = lib.copy
	local cosmetic_entries = lib.cosmetic_entries
	local cosmetic_item = lib.cosmetic_item
	local cosmetics_store = lib.cosmetics_store
	local dress_weapon = lib.dress_weapon
	local has_slot = lib.has_slot
	local live_trinket_path = lib.live_trinket_path
	local natural = lib.natural
	local only_fields = lib.only_fields
	local owns = lib.owns
	local section = lib.section
	local skin_fits = lib.skin_fits
	local trinket_slot_of = lib.trinket_slot_of
	local account = ctx.account
	local cosmetic_offers = ctx.cosmetic_offers
	local cosmetics_stores = ctx.cosmetics_stores
	local created = ctx.created
	local created_entries = ctx.created_entries
	local data = ctx.data
	local gear = ctx.gear
	local gear_item = ctx.gear_item
	local generated_armoury = ctx.generated_armoury
	local generated_currency = ctx.generated_currency
	local generated_store = ctx.generated_store
	local generates_store = ctx.generates_store
	local last_gear_page = ctx.last_gear_page
	local offer_gear = ctx.offer_gear
	local offers = ctx.offers
	local operative = ctx.operative
	local operative_level = ctx.operative_level
	local served_gear = ctx.served_gear
	local store = ctx.store
	local stores = ctx.stores

	-- An id or uuid already naming the account, an operative, gear or a sellable offer's gear.
	local function taken(id)
		if id == account or operative(id) or gear_item(id) or offer_gear[id] or cosmetic_offers[id] then
			return true
		end
		for _, entry in pairs(created_entries()) do
			if entry.gear[id] then
				return true
			end
		end
		return false
	end
	-- offer.lua:54-94, store_service.lua:288-307: POST /store/<account>/wallets/<owner>/purchases
	-- {storeName, catalogId, priceId | offerId, characterId, latestTransactionId, ownedSkus}. Credits
	-- and marks are combined_wallets entries (store_service.lua:366-381), account wallets first, so the
	-- owner is the account. Sold: indexes.offers offers of captured operatives and the generated credits
	-- store of created ones (the item is the offer's description), and armoury weapons (built here).
	-- Each returns the delta and the response, or nil and a reason without ids.
	local purchase_path = "/store/" .. account .. "/wallets/" .. account .. "/purchases"
	-- The account wallet's debit, or nil and a reason. offer.lua:73,82-83: the client sends its cached
	-- lastTransactionId and then debits that wallet.
	local function debit(body, price)
		local wallet = captured_wallet(data, account, price.type)
		if not wallet then
			return nil, "uncaptured wallet"
		end
		local state = store.state
		local saved = state.wallets and state.wallets[account] and state.wallets[account][price.type] or {}
		local balance = saved.amount or wallet.balance.amount
		local transaction = saved.lastTransactionId or wallet.lastTransactionId
		if not natural(transaction) or body.latestTransactionId ~= transaction then
			return nil, "stale transaction"
		end
		if balance < price.amount then
			return nil, "insufficient balance"
		end
		return function(draft)
			section(draft, "wallets", account)[price.type] = {
				amount = balance - price.amount,
				lastTransactionId = transaction + 1,
			}
		end
	end
	local function personal_purchase(id, body)
		local offer_id, name = body.offerId, body.storeName
		if body.priceId ~= nil or type(offer_id) ~= "string" then
			return nil, "not a personal offer"
		end
		if type(name) ~= "string" or not (name:match("^credits_store_%a+$") or name:match("^marks_store_%a+$")) then
			return nil, "store not sold locally"
		end
		local offer
		local currency = generated_currency(id, name)
		if created(id) or currency then
			if not currency then
				return nil, "store not sold locally"
			end
			local storefront, problem = generated_store(id, currency)
			if not storefront then
				return nil, problem
			end
			if storefront.catalog.id ~= body.catalogId then
				return nil, "catalog mismatch"
			end
			for _, entry in ipairs(storefront.personal) do
				if entry.offerId == offer_id then
					offer = entry
				end
			end
			if not offer then
				return nil, "unknown offer"
			end
		else
			local storefront = data["storefront_" .. name .. "." .. id]
			if type(storefront) ~= "table" or storefront.name ~= name then
				return nil, "uncaptured store"
			end
			if type(storefront.catalog) ~= "table" or storefront.catalog.id ~= body.catalogId then
				return nil, "catalog mismatch"
			end
			local entry = offers[offer_id]
			if not entry or entry.storefront ~= storefront then
				for _, other in ipairs(type(storefront.personal) == "table" and storefront.personal or {}) do
					if type(other) == "table" and other.offerId == offer_id then
						return nil, "offer not sold locally"
					end
				end
				return nil, "unknown offer"
			end
			offer = entry.offer
		end
		if not last_gear_page then
			return nil, "no last gear page"
		end
		local state = store.state
		local description, price = offer.description, offer.price.amount
		if owns(state, offer) then
			return nil, "already purchased"
		end
		local gear_id = description.gearId
		if gear[gear_id] or (state.gear_added and state.gear_added[gear_id]) or currency and taken(gear_id) then
			return nil, "gear exists"
		end
		local charge, problem = debit(body, price)
		if not charge then
			return nil, problem
		end
		local item = {
			characterId = id,
			slots = copy(data.master_items_download[description.id].slots),
			masterDataInstance = { id = description.id, overrides = copy(description.overrides) },
		}
		-- store_service.lua:253-276 turns each items[] entry into gear; vendor_view_base.lua:749,811-813
		-- reads offer.state and items[].uuid.
		local owned = copy(offer)
		owned.state = "owned"
		local bought = copy(item)
		bought.gearId, bought.uuid = gear_id, gear_id
		return function(draft)
			charge(draft)
			draft.purchased_offers = draft.purchased_offers or {}
			draft.purchased_offers[offer_id] = true
			draft.gear_added = draft.gear_added or {}
			draft.gear_added[gear_id] = copy(item)
		end, { status = 200, body = { amount = copy(price), offer = owned, items = { bought } } }
	end
	-- Brunt's armoury: a public offer bought by priceId (offer.lua:54-94) yields a weapon of
	-- lootChoices[1] (credits_goods_vendor_view.lua:201-205,346-357) built by stores.built_weapon with a
	-- fresh gear id. What the server returns is not captured; the offer stays active, so it sells again.
	local function armoury_purchase(id, body)
		local name, price_id = body.storeName, body.priceId
		if not stores then
			return nil, "store not sold locally"
		end
		if body.offerId ~= nil or type(price_id) ~= "string" then
			return nil, "not a public offer"
		end
		local storefront, problem
		if generates_store(id, name) then
			storefront, problem = generated_armoury(id)
		else
			storefront = data["storefront_" .. name .. "." .. id]
		end
		if type(storefront) ~= "table" or storefront.name ~= name or type(storefront.public) ~= "table" then
			return nil, problem or "uncaptured store"
		end
		if type(storefront.catalog) ~= "table" or storefront.catalog.id ~= body.catalogId then
			return nil, "catalog mismatch"
		end
		local offer
		for _, entry in ipairs(storefront.public) do
			if type(entry) == "table" and type(entry.price) == "table" and entry.price.id == price_id then
				offer = entry
			end
		end
		if not offer then
			return nil, "unknown offer"
		end
		local description, price = offer.description, offer.price.amount
		local master_id = type(description) == "table"
			and type(description.lootChoices) == "table"
			and description.lootChoices[1]
		local master = type(master_id) == "string" and data.master_items_download[master_id]
		if
			offer.state ~= "active"
			or type(offer.sku) ~= "table"
			or offer.sku.category ~= "item_instance"
			or type(master) ~= "table"
			or type(master.slots) ~= "table"
			or type(price) ~= "table"
			or type(price.type) ~= "string"
			or not natural(price.amount)
		then
			return nil, "offer not sold locally"
		end
		-- The view shows only unlock-list weapons and disables buying below the unlock level
		-- (credits_goods_vendor_view.lua:214-243,428).
		local unlock_level = stores.unlock_level(operative(id).archetype, master_id)
		if not unlock_level then
			return nil, "weapon not in unlock list"
		end
		local level = operative_level(id)
		if level < unlock_level then
			return nil, "level too low"
		end
		if not last_gear_page then
			return nil, "no last gear page"
		end
		local charge, refusal = debit(body, price)
		if not charge then
			return nil, refusal
		end
		local uuid = stores.new_id()
		if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") or taken(uuid) then
			return nil, "id unavailable"
		end
		local overrides, issue = stores.built_weapon(data.master_items_download, master_id, level, uuid)
		if not overrides then
			return nil, issue
		end
		local item = {
			characterId = id,
			slots = copy(master.slots),
			masterDataInstance = { id = master_id, overrides = overrides },
		}
		local bought = copy(item)
		bought.gearId, bought.uuid = uuid, uuid
		return function(draft)
			charge(draft)
			draft.gear_added = draft.gear_added or {}
			draft.gear_added[uuid] = copy(item)
		end, { status = 200, body = { amount = copy(price), offer = copy(offer), items = { bought } } }
	end
	-- Credits cosmetics (issue #14): a public offer bought by priceId (offer.lua:54-94) yields the gear
	-- its description names, gear id included, as account gear without characterId like captured
	-- cosmetics. The client counts a cosmetic owned when that gear id is in its gear list and asks only
	-- for the unowned parts of a bundle: ownedSkus lists the owned parts' sku ids and the price drops by
	-- their discountValue (vendor_view_base.lua:580-631; cosmetics_vendor_view.lua:697-743). FullSolo
	-- charges that discounted price and grants the unowned parts; the server's bundle rule is unknown.
	local function cosmetic_purchase(id, body)
		local price_id = body.priceId
		if body.offerId ~= nil or type(price_id) ~= "string" then
			return nil, "not a public offer"
		end
		local storefront = cosmetics_stores[body.storeName]
		if not storefront then
			return nil, "uncaptured store"
		end
		if storefront.catalog.id ~= body.catalogId then
			return nil, "catalog mismatch"
		end
		local offer
		for _, entry in ipairs(storefront.public) do
			if type(entry) == "table" and type(entry.price) == "table" and entry.price.id == price_id then
				offer = entry
			end
		end
		if not offer then
			return nil, "unknown offer"
		end
		local entries = cosmetic_entries(data.master_items_download, offer)
		if not entries then
			return nil, "offer not sold locally"
		end
		local amount, owned_skus, granted = offer.price.amount.amount, {}, {}
		for _, entry in ipairs(entries) do
			if cosmetic_offers[entry.gear_id] ~= entry.master_id or offer_gear[entry.gear_id] then
				return nil, "offer not sold locally"
			end
			if gear_item(entry.gear_id) then
				-- gear_service.lua:250-262: an owned cosmetic is account gear or this operative's.
				local held = served_gear(entry.gear_id)
				if not held or type(held.characterId) == "string" and held.characterId ~= id then
					return nil, "gear exists"
				end
				if not entry.sku_id then
					return nil, "already owned"
				end
				owned_skus[entry.sku_id] = true
				amount = amount - entry.discount
			else
				granted[#granted + 1] = entry
			end
		end
		if #granted == 0 then
			return nil, "already owned"
		end
		-- offer.lua:74 sends the client's owned_skus; they must name exactly the owned parts.
		local listed, count = type(body.ownedSkus) == "table" and body.ownedSkus or {}, 0
		for _ in pairs(listed) do
			count = count + 1
		end
		if count ~= #listed then
			return nil, "owned skus mismatch"
		end
		for _, sku_id in ipairs(listed) do
			if owned_skus[sku_id] ~= true then
				return nil, "owned skus mismatch"
			end
			owned_skus[sku_id] = false
		end
		for _, open in pairs(owned_skus) do
			if open then
				return nil, "owned skus mismatch"
			end
		end
		if amount < 0 then
			return nil, "offer not sold locally"
		end
		if not last_gear_page then
			return nil, "no last gear page"
		end
		local price = { type = "credits", amount = amount }
		local charge, problem = debit(body, price)
		if not charge then
			return nil, problem
		end
		local items = {}
		for index, entry in ipairs(granted) do
			local item = cosmetic_item(data.master_items_download, entry.master_id)
			item.gearId, item.uuid = entry.gear_id, entry.gear_id
			items[index] = item
		end
		-- vendor_view_base.lua:749 sets the offer's state from the response.
		local owned = copy(offer)
		owned.state = "owned"
		return function(draft)
			charge(draft)
			draft.cosmetics = draft.cosmetics or {}
			for _, entry in ipairs(granted) do
				draft.cosmetics[entry.gear_id] = entry.master_id
			end
		end, { status = 200, body = { amount = price, offer = owned, items = items } }
	end
	-- Weapon cosmetics (issue #14): PUT <account>/gear/<weapon>/overrides/<field> {itemRef = gear id}
	-- attaches gear as the weapon's override; the same PUT without a body removes it (gear.lua:125-140).
	-- The field is slot_weapon_skin for a skin (items.lua:1180-1186) and attachments.<trinket path>.item
	-- for a trinket (items.lua:1188-1209). GearService reads the weapon back from body.item with its uuid
	-- (gear_service.lua:376-391). The server's checks are unknown. FullSolo attaches gear the operative's
	-- gear list holds (account gear or the weapon owner's, gear_service.lua:250-262) in the slot: a skin
	-- whose catalogue item fits the weapon (skin_fits), a trinket at the path the client attaches one at
	-- for the weapon and its served skin (live_trinket_path). Every other override stays denied.
	-- Returns the delta, the response and the notice, or nil and a reason without ids.
	local gear_prefix = "/data/" .. account .. "/account/gear/"
	local function weapon_override(path, body)
		local uuid, field = path:sub(#gear_prefix + 1):match("^(" .. UUID .. ")/overrides/(.+)$")
		local trinket_path = field and field:match("^attachments%.(.+)%.item$")
		local slot_id = field == "slot_weapon_skin" and field or trinket_slot_of(trinket_path)
		if not slot_id then
			return nil, "override not sold locally"
		end
		local catalogue = data.master_items_download
		local weapon = served_gear(uuid)
		local master = weapon and catalogue[weapon.masterDataInstance.id]
		if type(master) ~= "table" or type(master.weapon_template) ~= "string" then
			return nil, "not a weapon"
		end
		---@cast weapon -nil -- master is a table only for a served weapon.
		if trinket_path and trinket_path ~= live_trinket_path(catalogue, weapon) then
			return nil, "not the trinket slot"
		end
		local attached = ""
		if body ~= nil then
			local ref = type(body) == "table" and only_fields(body, { itemRef = true }) and body.itemRef
			if type(ref) ~= "string" then
				return nil, "malformed body"
			end
			local item = served_gear(ref)
			if
				not item
				or not has_slot(item, slot_id)
				or type(item.characterId) == "string" and item.characterId ~= weapon.characterId
			then
				return nil, "unowned cosmetic"
			end
			if not trinket_path and not skin_fits(catalogue, weapon, item.masterDataInstance.id) then
				return nil, "skin does not fit"
			end
			attached = item.masterDataInstance.id
		end
		local served = copy(weapon)
		if trinket_path then
			dress_weapon(served, nil, { [trinket_path] = attached })
		else
			dress_weapon(served, attached)
		end
		served.uuid = uuid
		return function(draft)
			if trinket_path then
				draft.weapon_trinkets = draft.weapon_trinkets or {}
				draft.weapon_trinkets[uuid] = draft.weapon_trinkets[uuid] or {}
				draft.weapon_trinkets[uuid][trinket_path] = attached
			else
				draft.weapon_skins = draft.weapon_skins or {}
				draft.weapon_skins[uuid] = attached
			end
		end,
			{ status = 200, body = { item = served } },
			trinket_path and "FullSolo saved your weapon trinket" or "FullSolo saved your weapon skin"
	end
	local function purchase(body)
		if not store.enabled then
			return nil, "save disabled"
		end
		if type(body) ~= "table" then
			return nil, "malformed body"
		end
		local id = body.characterId
		local character = type(id) == "string" and operative(id)
		if not character then
			return nil, "unknown operative"
		end
		if body.storeName == "credits_store_bespoke_weapons_" .. character.archetype then
			return armoury_purchase(id, body)
		end
		if cosmetics_store(body.storeName) then
			return cosmetic_purchase(id, body)
		end
		return personal_purchase(id, body)
	end

	-- The wallet a currency is paid into: the operative's when the capture holds it there, else the
	-- account's (store_service.lua:366 combines both). Nil without a captured wallet.
	local function wallet_owner(id, currency)
		return captured_wallet(data, id, currency) and id or captured_wallet(data, account, currency) and account or nil
	end
	-- Credits an amount; lastTransactionId moves on as the client's cached wallet does (store_service.lua:
	-- 450-472). Returns the amount granted, 0 without a captured wallet.
	local function grant(draft, id, currency, amount)
		local owner = wallet_owner(id, currency)
		if not owner or amount <= 0 then
			return 0
		end
		local wallet = captured_wallet(data, owner, currency)
		---@cast wallet -nil -- wallet_owner names an owner only with a captured wallet.
		local saved = section(draft, "wallets", owner)[currency] or {}
		local transaction = saved.lastTransactionId or wallet.lastTransactionId
		draft.wallets[owner][currency] = {
			amount = (saved.amount or wallet.balance.amount) + amount,
			lastTransactionId = type(transaction) == "number" and transaction + 1 or nil,
		}
		return amount
	end

	ctx.taken = taken
	ctx.purchase_path = purchase_path
	ctx.debit = debit
	ctx.gear_prefix = gear_prefix
	ctx.weapon_override = weapon_override
	ctx.purchase = purchase
	ctx.wallet_owner = wallet_owner
	ctx.grant = grant
end

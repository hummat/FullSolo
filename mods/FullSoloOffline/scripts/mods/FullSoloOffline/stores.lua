-- Vendor stores for operatives created offline (issue #7). Darktide e46b8926c: the credits vendor reads
-- the personal offers of GET /store/storefront/credits_store_<archetype> and Brunt's armoury the public
-- offers of credits_store_bespoke_weapons_<archetype> (store.lua:8-62,185-206; store_service.lua:229-235).
-- Melk's marks store is marks_store_<archetype> with personal=true (store.lua:120-146). Also mission item
-- rewards and Melk's contracts (issues #7, #9).
-- The server's generator is unknown. Every rule below is FullSolo's own, fitted to capture 10 (the
-- level-1 and level-30 stores) and the online creation record; each names its evidence.
-- Pure Lua: game settings are read through the `require` given to Stores.new while a store is served,
-- when the main menu has loaded them.
local Stores = {}

local HOUR_MS = 3600000
local OFFER_COUNT = 25
local GADGET_OFFERS = 2
local DAY_MS, WEEK_MS = 86400000, 604800000
-- Marks stores hold baseItemLevel 115 at characterLevel 1 and 380 at 30 for every weapon; FullSolo
-- interpolates linearly between them (three observed credits points at characterLevel 1-3 fit it).
local BUDGET_FIRST, BUDGET_LAST, LAST_LEVEL = 115, 380, 30
-- Credits weapons of every rarity hold 0.75-0.83 of that budget (capture 10, level 1 and 30 stores).
local CREDITS_SHARE_LOW, CREDITS_SHARE_HIGH = 0.75, 0.83
-- base_stats values in hundredths: observed 0.02-0.80, the cap 0.80 (weapon_stats.lua:94-100 reads 0-1).
local STAT_MIN, STAT_MAX = 2, 80
-- Rarity weights r1/r2/r3 at level 30: the pooled counts of the five level-30 credits stores; level 1
-- stores hold rarity 1 only. Rarity = 1 + #traits + #perks held for every captured offer.
local RARITY_LAST = { 25, 38, 52 }
-- Credits weapon perks: rank 3 is the median observed; traits rank 1 or 2 (most observed r3 traits).
local WEAPON_PERK_RANK = 3
local TRAIT_RANKS = { 1, 2 }
-- Credits gadgets at level 30: inate trait value 0.59-0.72 (rank 3 on 9 of 10), gadget perks rank 3 or
-- 4 (FullSolo takes 3). The level-1 marks gadget's 0.18 is 0.59 scaled by budget(1)/budget(30).
local GADGET_VALUE_LOW, GADGET_VALUE_HIGH = 0.59, 0.72
local INATE_RANK, GADGET_PERK_RANK = 3, 3
-- Credits price per itemLevel: weapons 19.81 x 1.439^(rarity-1) x the family's tier, gadgets 52.7 at
-- rarity 2 and 75.8 at rarity 3, rounded to 5 (capture 10's 150 credits offers: 84 exact, all within 0.3%).
local WEAPON_PRICE, RARITY_PRICE = 19.81, 1.439
local GADGET_PRICE = { [2] = 52.7, [3] = 75.8 }
-- Tier by weapon family (master name without _mN): every capture-10 credits offer of a family carried
-- the same ratio. Families not listed, and those observed at 1.0, price at 1.0.
local TIERS = {
	autopistol_p1 = 1.065,
	dual_autopistols_p1 = 1.065,
	forcesword_p1 = 1.065,
	forcesword_2h_p1 = 1.065,
	ogryn_rippergun_p1 = 1.065,
	shotgun_p1 = 1.065,
	shotgun_p2 = 1.065,
	shotgun_p3 = 1.065,
	stubrevolver_p1 = 1.065,
	ogryn_powermaul_slabshield_p1 = 1.13,
	ogryn_thumper_p1 = 1.13,
	boltpistol_p1 = 1.226,
	chainaxe_p1 = 1.226,
	chainsword_p1 = 1.226,
	dual_shivs_p1 = 1.226,
	ogryn_gauntlet_p1 = 1.226,
	ogryn_heavystubber_p1 = 1.226,
	ogryn_pickaxe_2h_p1 = 1.226,
	plasmagun_p1 = 1.226,
	powermaul_p1 = 1.226,
	powermaul_p2 = 1.226,
	powermaul_shield_p1 = 1.226,
	powersword_2h_p1 = 1.226,
	shotpistol_shield_p1 = 1.226,
	thunderhammer_2h_p1 = 1.226,
}
-- Armoury prices by properties.costGroup: the level-1 broker and level-30 stores of capture 10 (static
-- per offer). good-random was only seen at level 30; its level-1 price keeps the starter ratio.
local ARMOURY_PRICES = {
	["starter-random"] = { 2240, 9200 },
	["early-random"] = { 2460, 10000 },
	["late-random"] = { 2900, 11600 },
	["good-random"] = { 10800 * 2240 / 9200, 10800 },
}
local UNLOCKS = "scripts/settings/weapon_unlock/weapon_unlock_settings"
local TEMPLATES = "scripts/settings/equipment/weapon_templates/weapon_templates"
local RANKS = "scripts/settings/item/rank_settings"
local PROGRESSION_UNLOCKS = "scripts/settings/player/player_progression_unlocks"
local RARITIES = "scripts/settings/item/rarity_settings"
-- Expertise (items.lua:685-722): level = floor((total - 80) / 6), total the base_stats sum in hundredths
-- (items.lua:660-683), at most 50 levels.
local EXPERTISE_BASE, EXPERTISE_STEP, EXPERTISE_MAX = 80, 6, 50
-- Marks stores (capture 10): 10 personal offers, one a defensive gadget, offer rotation "day" and
-- currentRotationEnd the last ms of the UTC day; weapons rarity 1 at characterLevel 1 and 5 at 30 (FullSolo
-- moves it linearly between) with baseItemLevel exactly budget(characterLevel).
local MARKS_OFFERS = 10
-- Marks per itemLevel: weapons 1.118 x 1.439^(rarity-1) x the credits tier (the tier-1 families of the
-- level-30 stores within 0.1%, other families within 10%); gadgets 3.25 at rarity 2 and 9.41 at rarity 5,
-- geometric between (both observed rarities within 0.3%). Rounded to 5 as every captured price.
local MARKS_WEAPON_PRICE = 1.118
local MARKS_GADGET_PRICE, MARKS_GADGET_STEP = 3.25, (9.41 / 3.25) ^ (1 / 3)
-- Mission item rewards (FullSolo's rule): a won mission gives one weapon with chance DROP_CHANCE[challenge],
-- from the credits store's pool at the operative's level. Fitted to the 25 online drops known: 8 in the record
-- of 2026-12-09 (challenge 3), the op_train win of a report shared on 2026-12-18 (challenge 2), 9 wins shared
-- on 2026-12-22 (one at challenge 2, seven at 3, one at 4) and 7 shared on 2026-12-26 (five at 2, two at 3).
-- Every win paid one weapon.
local DROP_CHANCE = { 1, 1, 1, 1, 1 }
-- Rarity odds by challenge, each row summing to 1. Challenge 2 paid one of rarity 1, two of rarity 2 and four of
-- rarity 3, challenge 3 ten of rarity 3 and seven of rarity 4, challenge 4 one of rarity 4. Challenge 1 repeats 2
-- and challenge 5 repeats 4; both are unobserved.
local DROP_RARITY = {
	{ 1 / 7, 2 / 7, 4 / 7 },
	{ 1 / 7, 2 / 7, 4 / 7 },
	{ 0, 0, 10 / 17, 7 / 17 },
	{ 0, 0, 0, 1 },
	{ 0, 0, 0, 1 },
}
-- The drops held 0.870-0.965 of budget(characterLevel).
local DROP_SHARE_LOW, DROP_SHARE_HIGH = 0.87, 0.96
-- The drops, all at operative level 1-15, had 20 of 24 perks at rank 1, the others at rank 2, and each blessing at
-- rank 1. Above that level the ranks are unobserved, and a drop takes the credits store's.
local DROP_OBSERVED_LEVEL = 15
local DROP_PERK_RANK, DROP_TRAIT_RANKS = 1, { 1 }
-- Melk's contracts (issue #30). Each row is a task the record's 12 contracts (60 tasks) hold: its type, its
-- resource, its complexity, count and marks, and how many recorded tasks had them (`weight`). A
-- KillMinions task takes one of the record's enemy and weapon pairs; a CollectPickup task counts grimoires
-- and tomes, as each recorded one. Every recorded contract paid 1000 marks and had five tasks, no two of
-- one type and resource. FullSolo's rules: a task is drawn in proportion to `weight`, a reroll keeps the
-- complexity, and the credits reroll cost (free first, then REROLL_STEP more per reroll).
local CONTRACT_TASKS = 5
local CONTRACT_KINDS = {
	{ taskType = "CompleteMissions", complexity = "medium", count = 8, marks = 310, weight = 8 },
	{ taskType = "CompleteMissionsNoDeath", complexity = "easy", count = 1, marks = 120, weight = 2 },
	{ taskType = "CompleteMissionsNoDeath", complexity = "medium", count = 3, marks = 280, weight = 1 },
	{ taskType = "CompleteMissionsNoDeath", complexity = "hard", count = 6, marks = 580, weight = 3 },
	{ taskType = "KillBosses", complexity = "easy", count = 2, marks = 160, weight = 1 },
	{ taskType = "KillBosses", complexity = "medium", count = 4, marks = 370, weight = 4 },
	{ taskType = "KillBosses", complexity = "hard", count = 6, marks = 510, weight = 2 },
	{ taskType = "KillMinions", complexity = "easy", count = 500, marks = 100, weight = 1 },
	{ taskType = "KillMinions", complexity = "medium", count = 750, marks = 230, weight = 4 },
	{ taskType = "KillMinions", complexity = "hard", count = 1000, marks = 530, weight = 8 },
	{ taskType = "CollectPickup", complexity = "easy", count = 4, marks = 150, weight = 2 },
	{ taskType = "CollectPickup", complexity = "hard", count = 16, marks = 700, weight = 8 },
	{
		taskType = "CollectResource",
		resource = "plasteel",
		complexity = "medium",
		count = 400,
		marks = 290,
		weight = 8,
	},
	{ taskType = "CollectResource", resource = "plasteel", complexity = "hard", count = 750, marks = 600, weight = 2 },
	{
		taskType = "CollectResource",
		resource = "diamantine",
		complexity = "easy",
		count = 100,
		marks = 160,
		weight = 2,
	},
	{
		taskType = "CollectResource",
		resource = "diamantine",
		complexity = "medium",
		count = 200,
		marks = 370,
		weight = 1,
	},
	{
		taskType = "CollectResource",
		resource = "diamantine",
		complexity = "hard",
		count = 350,
		marks = 700,
		weight = 3,
	},
}
local MINION_TARGETS =
	{ { "cultist", "melee" }, { "cultist", "ranged" }, { "renegade", "melee" }, { "renegade", "ranged" } }
local CONTRACT_REWARD, REROLL_STEP = 1000, 500

local function copy(value)
	if type(value) ~= "table" then
		return value
	end
	local result = {}
	for key, child in pairs(value) do
		result[key] = copy(child)
	end
	return result
end

local function round(value)
	return math.floor(value + 0.5)
end
local function round5(value)
	return 5 * round(value / 5)
end
-- Share of the way from level 1 to level 30, capped at both ends.
local function progress(level)
	return math.min(math.max((level - 1) / (LAST_LEVEL - 1), 0), 1)
end
local function budget(level)
	return BUDGET_FIRST + (BUDGET_LAST - BUDGET_FIRST) * progress(level)
end

-- Park-Miller generator seeded from a string, so a seed always yields the same sequence. Every seed
-- byte passes a non-linear mix (the product of the 16-bit halves), so seeds that differ only in a
-- counter (mission drops, rotations) do not start shifted copies of one sequence; a linear hash gave
-- runs of over a hundred missions without a drop.
local MODULUS = 2147483647
local function mix(value)
	value = value * 48271 % MODULUS
	return (value + math.floor(value / 65536) * (value % 65536)) % MODULUS
end
local function generator(seed)
	local state = 0
	for index = 1, #seed do
		state = mix((state * 31 + seed:byte(index)) % MODULUS)
	end
	if state == 0 then
		state = 1
	end
	local function step()
		state = state * 48271 % MODULUS
		return state
	end
	for _ = 1, 4 do
		step()
	end
	local rng = {}
	function rng.uniform()
		return (step() - 1) / (MODULUS - 1)
	end
	function rng.integer(low, high)
		return low + step() % (high - low + 1)
	end
	function rng.pick(list)
		return list[rng.integer(1, #list)]
	end
	function rng.uuid()
		local digits = {}
		for index = 1, 8 do
			digits[index] = string.format("%04x", rng.integer(0, 65535))
		end
		local hex = table.concat(digits)
		return hex:sub(1, 8)
			.. "-"
			.. hex:sub(9, 12)
			.. "-"
			.. hex:sub(13, 16)
			.. "-"
			.. hex:sub(17, 20)
			.. "-"
			.. hex:sub(21, 32)
	end
	return rng
end
-- The same generator for missions.lua's board rotations.
Stores.generator = generator

-- A generated id as a version 4 UUID, the only form the client takes for a gear id: math.is_uuid
-- (math.lua:723-731) wants version digit 4 and variant digit 8-b, and the inventory drops any other gear
-- id (inventory_background_view.lua:3632), leaving its slot empty (issue #21). Every captured gear id has
-- that form. Only those two digits change, so a version 4 id maps to itself and the generator's
-- sequence stays as it was.
function Stores.gear_id(id)
	return id:sub(1, 14)
		.. "4"
		.. id:sub(16, 19)
		.. string.format("%x", 8 + tonumber(id:sub(20, 20), 16) % 4)
		.. id:sub(21)
end

-- Catalogue entries the stores draw from, as sorted id lists (master_items_download keys):
-- weapon blessings are TRAIT entries in traits/<weapon master trait_category>/ (all 142 captured
-- blessings sit there; their weapon_type_restriction does not always name the weapon's pattern),
-- weapon perks PERK entries in perks/melee_common/ and perks/ranged_common/, gadget perks
-- perks/gadget_common/, gadget inate traits the PERK entries in traits/gadget_inate_trait/, and the
-- gadgets the defensive_gadget_N masters, the only ones the credits stores sold.
local indexes = setmetatable({}, { __mode = "k" })
local function catalogue_index(catalogue)
	if indexes[catalogue] then
		return indexes[catalogue]
	end
	local found = { traits = {}, melee = {}, ranged = {}, gadget_perks = {}, inate = {}, gadgets = {} }
	local perk_lists = { melee_common = found.melee, ranged_common = found.ranged, gadget_common = found.gadget_perks }
	for id, item in pairs(catalogue) do
		if type(id) == "string" and type(item) == "table" then
			local trait_directory = id:match("^content/items/traits/([%w_]+)/[%w_]+$")
			local perk_directory = id:match("^content/items/perks/([%w_]+)/[%w_]+$")
			if trait_directory == "gadget_inate_trait" and item.item_type == "PERK" then
				found.inate[#found.inate + 1] = id
			elseif trait_directory and item.item_type == "TRAIT" then
				found.traits[trait_directory] = found.traits[trait_directory] or {}
				table.insert(found.traits[trait_directory], id)
			elseif perk_directory and perk_lists[perk_directory] and item.item_type == "PERK" then
				table.insert(perk_lists[perk_directory], id)
			elseif
				id:match("^content/items/gadgets/defensive_gadget_%d+$")
				and type(item.slots) == "table"
				and #item.slots > 0
				and type(item.trait_restrictions) == "table"
			then
				found.gadgets[#found.gadgets + 1] = id
			end
		end
	end
	for _, list in pairs(found.traits) do
		table.sort(list)
	end
	for _, name in ipairs({ "melee", "ranged", "gadget_perks", "inate", "gadgets" }) do
		table.sort(found[name])
	end
	indexes[catalogue] = found
	return found
end

-- Entries whose weapon_type_restriction shares a name with a gadget master's trait_restrictions
-- (health is teamplay-only; the captured defensive gadgets allow defensive, teamplay and utility).
local function fitting(catalogue, ids, restrictions)
	local result = {}
	for _, id in ipairs(ids) do
		local allowed = catalogue[id].weapon_type_restriction
		local fits = false
		for _, name in ipairs(type(allowed) == "table" and allowed or {}) do
			for _, restriction in ipairs(restrictions) do
				fits = fits or name == restriction
			end
		end
		if fits then
			result[#result + 1] = id
		end
	end
	return result
end

-- total hundredths split over count stats, each in STAT_MIN..STAT_MAX, by random shares; nil when
-- the total cannot be split.
local function split(rng, total, count)
	if total < STAT_MIN * count or total > STAT_MAX * count then
		return nil
	end
	local weights, sum = {}, 0
	for index = 1, count do
		weights[index] = 0.5 + rng.uniform()
		sum = sum + weights[index]
	end
	local values, given, spare = {}, 0, total - STAT_MIN * count
	for index = 1, count do
		values[index] = math.min(STAT_MAX, STAT_MIN + math.floor(spare * weights[index] / sum))
		given = given + values[index]
	end
	while given < total do
		local index = rng.integer(1, count)
		if values[index] < STAT_MAX then
			values[index] = values[index] + 1
			given = given + 1
		end
	end
	return values
end

local function weapon_tier(master_id)
	return TIERS[(master_id:match("([^/]+)$"):gsub("_m%d+$", ""))] or 1
end

-- require: the game's require. new_id: a fresh UUID string (early.lua passes Application.guid).
-- now_ms: the client's server time in ms (early.lua passes Managers.backend:get_server_time).
function Stores.new(require, new_id, now_ms)
	local stores = { new_id = new_id }

	local function setting(path)
		local ok, value = pcall(require, path)
		return ok and type(value) == "table" and value or nil
	end
	-- weapon_unlock_settings.lua:14-25: [archetype][level] = master ids. credits_goods_vendor_view.lua:
	-- 214-230 takes the first level that lists the weapon as its requirement.
	local function unlocks(archetype)
		local all = setting(UNLOCKS)
		return all and type(all[archetype]) == "table" and all[archetype] or nil
	end
	function stores.unlock_level(archetype, master_id)
		local found
		for level, items in pairs(unlocks(archetype) or {}) do
			for _, item in ipairs(type(level) == "number" and type(items) == "table" and items or {}) do
				if item == master_id and (not found or level < found) then
					found = level
				end
			end
		end
		return found
	end

	-- Base stat names of a master's weapon template (weapon_templates.lua:5-33 by name;
	-- weapon_stats.lua:94-100 matches item base_stats to template.base_stats by name), sorted.
	local function stat_names(catalogue, master_id)
		local master = catalogue[master_id]
		local templates = setting(TEMPLATES)
		local template = type(master) == "table"
			and templates
			and type(master.weapon_template) == "string"
			and templates[master.weapon_template]
		local stats = type(template) == "table" and template.base_stats
		if type(stats) ~= "table" then
			return nil
		end
		local names = {}
		for stat in pairs(stats) do
			if type(stat) == "string" then
				names[#names + 1] = stat
			end
		end
		table.sort(names)
		return #names > 0 and names or nil
	end

	-- A rarity-1 weapon at a characterLevel: baseItemLevel a share of budget(characterLevel) between
	-- share_low and share_high, the credits store's by default, split into base_stats as the captured
	-- { name, value } list. Overrides keys as captured (ver 2).
	local function weapon_base(rng, names, character_level, share_low, share_high)
		share_low, share_high = share_low or CREDITS_SHARE_LOW, share_high or CREDITS_SHARE_HIGH
		local share = share_low + (share_high - share_low) * rng.uniform()
		local base = round(budget(character_level) * share)
		local values = split(rng, base, #names)
		if not values then
			return nil
		end
		local stats = {}
		for index, name in ipairs(names) do
			stats[index] = { name = name, value = values[index] / 100 }
		end
		return {
			ver = 2,
			characterLevel = character_level,
			rarity = 1,
			baseItemLevel = base,
			itemLevel = base,
			traits = {},
			perks = {},
			base_stats = stats,
		}
	end

	-- Weapon pool of an archetype at a level: unlocks up to the next level (the level-1 broker stores held
	-- level-1 and level-2 unlocks only), each with its unlock level, base stat names and perk list; sorted.
	local function weapon_pool(catalogue, archetype_unlocks, level)
		local pool = {}
		for unlock_level, items in pairs(archetype_unlocks) do
			for _, master_id in
				ipairs(
					type(unlock_level) == "number" and unlock_level <= level + 1 and type(items) == "table" and items
						or {}
				)
			do
				local master = catalogue[master_id]
				local names = stat_names(catalogue, master_id)
				local slot = type(master) == "table" and type(master.slots) == "table" and master.slots[1]
				if names and (slot == "slot_primary" or slot == "slot_secondary") then
					pool[#pool + 1] = {
						id = master_id,
						level = unlock_level,
						names = names,
						master = master,
						perks = slot == "slot_primary" and "melee" or "ranged",
					}
				end
			end
		end
		table.sort(pool, function(a, b)
			return a.level < b.level or a.level == b.level and a.id < b.id
		end)
		return pool
	end
	-- Defensive gadgets with inate traits fitting their trait_restrictions, and their fitting perks.
	local function gadget_pool(catalogue)
		local found, gadgets = catalogue_index(catalogue), {}
		for _, master_id in ipairs(found.gadgets) do
			local restrictions = catalogue[master_id].trait_restrictions
			local inate = fitting(catalogue, found.inate, restrictions)
			if #inate > 0 then
				gadgets[#gadgets + 1] =
					{ id = master_id, inate = inate, perks = fitting(catalogue, found.gadget_perks, restrictions) }
			end
		end
		return gadgets
	end
	-- Rarity weights move linearly from all rarity 1 at level 1 to the level-30 weights.
	local function rarity_weights(level)
		local weights, total = {}, 0
		for _, weight in ipairs(RARITY_LAST) do
			total = total + weight
		end
		for rarity, weight in ipairs(RARITY_LAST) do
			weights[rarity] = (rarity == 1 and 1 - progress(level) or 0) + progress(level) * weight / total
		end
		return weights
	end
	-- A weapon of a pool entry at an operative level, or nil and a reason: base stats at the higher of the
	-- level and the weapon's unlock level, rarity 1-4 drawn by the weights. Rolled as the credits store does
	-- unless `rule` names { share_low, share_high, perk_rank, trait_ranks }.
	local function rolled_weapon(rng, catalogue, ranks, weapon, level, weights, rule)
		local found = catalogue_index(catalogue)
		rule = rule or {}
		local overrides = weapon_base(rng, weapon.names, math.max(level, weapon.level), rule.share_low, rule.share_high)
		if not overrides then
			return nil, "stat budget infeasible"
		end
		local draw, rarity = rng.uniform(), 1
		while rarity < #weights and draw >= weights[rarity] do
			draw = draw - weights[rarity]
			rarity = rarity + 1
		end
		-- Rarity 2: one perk; rarity 3: a trait and a perk; rarity 4: a trait and two perks. itemLevel adds
		-- RankSettings ratings (rank_settings.lua:17-68), as every captured rarity 2, 3 and 5 offer does.
		local perks, traits = found[weapon.perks], found.traits[weapon.master.trait_category]
		local perk_rank = rule.perk_rank or WEAPON_PERK_RANK
		if rarity >= 2 and #perks > 0 then
			local first = rng.integer(1, #perks)
			overrides.perks[1] = { id = perks[first], rarity = perk_rank }
			if rarity >= 3 and traits and #traits > 0 then
				local rank = rng.pick(rule.trait_ranks or TRAIT_RANKS)
				overrides.traits[1] = { id = rng.pick(traits), rarity = rank }
				overrides.itemLevel = overrides.itemLevel + ranks[rank].trait_rating.weapon
			end
			if rarity >= 4 and #perks > 1 then
				local second = rng.integer(1, #perks - 1)
				overrides.perks[2] = { id = perks[second < first and second or second + 1], rarity = perk_rank }
			end
			overrides.itemLevel = overrides.itemLevel + #overrides.perks * ranks[perk_rank].perk_rating.weapon
		end
		overrides.rarity = 1 + #overrides.perks + #overrides.traits
		return overrides
	end

	-- The level-1 broker offer's fields (fact sheet section 1); the client reads offerId, state, price,
	-- sku.category and description (vendor_view_base.lua:472-513; offer.lua:54-94).
	local function offer(rng, sku_name, kind, rotation, master_id, overrides, price, currency)
		return {
			offerId = rng.uuid(),
			entitlement = { id = rng.uuid(), type = "Permanent", limit = 0 },
			state = "active",
			sku = {
				id = rng.uuid(),
				assetId = "",
				dlcReq = {},
				displayPriority = 0,
				metadata = {},
				workflowState = "releasable",
				tags = {},
				category = "item_instance",
				internalName = sku_name,
				description = sku_name,
				name = sku_name,
			},
			price = {
				id = rng.uuid(),
				priceFormula = "dynamic_price_formula",
				priority = 0,
				amount = { type = currency, amount = price },
			},
			description = {
				gearId = Stores.gear_id(rng.uuid()),
				overrides = overrides,
				id = master_id,
				rotation = rotation,
				type = kind,
				properties = {},
			},
			media = {},
		}
	end

	-- The credits store of a created operative at a level, or nil and a reason without ids. Rotation:
	-- hourly by the client's clock, as online (currentRotationEnd the next full hour in ms; the vendor
	-- view refetches when it passes, vendor_view_base.lua:633-643). Offers follow from (operative id,
	-- rotation, level), so a store is served the same until the hour ends or the operative levels.
	function stores.credits_store(catalogue, character, level)
		local now = now_ms()
		if type(now) ~= "number" or now ~= now then
			return nil, "clock unavailable"
		end
		local ranks, progression, archetype_unlocks =
			setting(RANKS), setting(PROGRESSION_UNLOCKS), unlocks(character.archetype)
		if not ranks or not progression or not archetype_unlocks then
			return nil, "game settings unavailable"
		end
		local rotation = math.floor(now / HOUR_MS)
		local rng = generator(character.id .. "|" .. rotation .. "|" .. level)
		local pool = weapon_pool(catalogue, archetype_unlocks, level)
		if #pool == 0 then
			return nil, "no weapons"
		end
		-- Gadgets once the first curio slot is unlocked (player_progression_unlocks.lua:10 gadget_slot_1;
		-- narrative_stories.lua:543-546): the level-30 stores held 2 among 25, the level-1 ones none.
		local gadgets = type(progression.gadget_slot_1) == "number"
				and level >= progression.gadget_slot_1
				and gadget_pool(catalogue)
			or {}
		local gadget_count = #gadgets > 0 and GADGET_OFFERS or 0
		local weights = rarity_weights(level)
		local offers = {}
		local sku_name = "credit_store_" .. character.archetype .. "_all_weapons"
		for _ = 1, OFFER_COUNT - gadget_count do
			local weapon = rng.pick(pool)
			local overrides, problem = rolled_weapon(rng, catalogue, ranks, weapon, level, weights)
			if not overrides then
				return nil, problem
			end
			local price = round5(
				overrides.itemLevel * WEAPON_PRICE * RARITY_PRICE ^ (overrides.rarity - 1) * weapon_tier(weapon.id)
			)
			offers[#offers + 1] = offer(rng, sku_name, "weapon", "day_1/24", weapon.id, overrides, price, "credits")
		end
		for _ = 1, gadget_count do
			local gadget = rng.pick(gadgets)
			local share = GADGET_VALUE_LOW + (GADGET_VALUE_HIGH - GADGET_VALUE_LOW) * rng.uniform()
			local base = round(100 * share * budget(level) / BUDGET_LAST)
			-- Gadgets: baseItemLevel = 100 x the inate value; itemLevel adds only the perk rating.
			local overrides = {
				ver = 2,
				characterLevel = level,
				rarity = 2,
				baseItemLevel = base,
				itemLevel = base,
				traits = { { id = rng.pick(gadget.inate), value = base / 100, rarity = INATE_RANK } },
				perks = {},
			}
			if rng.integer(2, 3) == 3 and #gadget.perks > 0 then
				overrides.perks[1] = { id = rng.pick(gadget.perks), rarity = GADGET_PERK_RANK }
				overrides.itemLevel = base + ranks[GADGET_PERK_RANK].perk_rating.gadget
				overrides.rarity = 3
			end
			local price = round5(overrides.itemLevel * GADGET_PRICE[overrides.rarity])
			offers[#offers + 1] =
				offer(rng, "credit_store_device", "gadget", "day", gadget.id, overrides, price, "credits")
		end
		local name = "credits_store_" .. character.archetype
		return {
			name = name,
			catalog = { id = generator(character.id .. "|catalog").uuid(), name = name },
			currentRotationEnd = string.format("%d", (rotation + 1) * HOUR_MS),
			rerollsThisRotation = 0,
			personal = offers,
			public = {},
		}
	end

	-- Melk's marks store of a created operative at a level, or nil and a reason without ids. Daily by the
	-- client's clock (currentRotationEnd the last ms of the UTC day, as captured). Nine weapons of the
	-- credits pool at baseItemLevel budget(level) and one defensive gadget valued as the credits gadgets
	-- (the captured level-1 gadget, 0.20, fits that scale), each raised by stores.upgraded to rarity
	-- 1 + round(4 x progress(level)), gadgets at least 2. The public random-item offers are not generated.
	function stores.marks_store(catalogue, character, level)
		local now = now_ms()
		if type(now) ~= "number" or now ~= now then
			return nil, "clock unavailable"
		end
		local archetype_unlocks = unlocks(character.archetype)
		if not setting(RANKS) or not setting(RARITIES) or not archetype_unlocks then
			return nil, "game settings unavailable"
		end
		local day = math.floor(now / DAY_MS)
		local rng = generator(character.id .. "|marks|" .. day .. "|" .. level)
		local pool = weapon_pool(catalogue, archetype_unlocks, level)
		if #pool == 0 then
			return nil, "no weapons"
		end
		local gadgets = gadget_pool(catalogue)
		local target = 1 + round(4 * progress(level))
		local function raise(master_id, overrides, rarity)
			while overrides.rarity < rarity do
				local raised, problem = stores.upgraded(catalogue, master_id, overrides, rng.uuid())
				if not raised then
					return nil, problem
				end
				overrides = raised
			end
			return overrides
		end
		local offers = {}
		local gadget_count = #gadgets > 0 and 1 or 0
		local sku_name = "marks_store_all_reward_" .. character.archetype
		for _ = 1, MARKS_OFFERS - gadget_count do
			local weapon = rng.pick(pool)
			local character_level = math.max(level, weapon.level)
			local base = round(budget(character_level))
			local values = split(rng, base, #weapon.names)
			if not values then
				return nil, "stat budget infeasible"
			end
			local stats = {}
			for index, name in ipairs(weapon.names) do
				stats[index] = { name = name, value = values[index] / 100 }
			end
			local overrides, problem = raise(weapon.id, {
				ver = 2,
				characterLevel = character_level,
				rarity = 1,
				baseItemLevel = base,
				itemLevel = base,
				traits = {},
				perks = {},
				base_stats = stats,
			}, target)
			if not overrides then
				return nil, problem
			end
			local price = round5(
				overrides.itemLevel
					* MARKS_WEAPON_PRICE
					* RARITY_PRICE ^ (overrides.rarity - 1)
					* weapon_tier(weapon.id)
			)
			offers[#offers + 1] = offer(rng, sku_name, "weapon", "day", weapon.id, overrides, price, "marks")
		end
		for _ = 1, gadget_count do
			local gadget = rng.pick(gadgets)
			local share = GADGET_VALUE_LOW + (GADGET_VALUE_HIGH - GADGET_VALUE_LOW) * rng.uniform()
			local base = round(100 * share * budget(level) / BUDGET_LAST)
			local overrides, problem = raise(gadget.id, {
				ver = 2,
				characterLevel = level,
				rarity = 2,
				baseItemLevel = base,
				itemLevel = base,
				traits = { { id = rng.pick(gadget.inate), value = base / 100, rarity = INATE_RANK } },
				perks = {},
			}, math.max(target, 2))
			if not overrides then
				return nil, problem
			end
			local price = round5(overrides.itemLevel * MARKS_GADGET_PRICE * MARKS_GADGET_STEP ^ (overrides.rarity - 2))
			offers[#offers + 1] =
				offer(rng, "ordo_ingot_store_device", "gadget", "day", gadget.id, overrides, price, "marks")
		end
		local name = "marks_store_" .. character.archetype
		return {
			name = name,
			catalog = { id = generator(character.id .. "|marks catalog").uuid(), name = name },
			currentRotationEnd = string.format("%d", (day + 1) * DAY_MS - 1),
			rerollsThisRotation = 0,
			personal = offers,
			public = {},
		}
	end

	-- A won mission's item reward (DROP_CHANCE) for an operative at a level and challenge 1-5: false
	-- without a drop, else the master id and overrides; nil and a reason without ids when it cannot be rolled.
	function stores.mission_drop(catalogue, character, level, challenge, seed)
		local rng = generator(seed)
		if rng.uniform() >= (DROP_CHANCE[challenge] or 0) then
			return false
		end
		local ranks, archetype_unlocks = setting(RANKS), unlocks(character.archetype)
		if not ranks or not archetype_unlocks then
			return nil, "game settings unavailable"
		end
		local pool = weapon_pool(catalogue, archetype_unlocks, level)
		if #pool == 0 then
			return nil, "no weapons"
		end
		local weapon = rng.pick(pool)
		local observed = level <= DROP_OBSERVED_LEVEL
		local overrides, problem = rolled_weapon(rng, catalogue, ranks, weapon, level, DROP_RARITY[challenge], {
			share_low = DROP_SHARE_LOW,
			share_high = DROP_SHARE_HIGH,
			perk_rank = observed and DROP_PERK_RANK or nil,
			trait_ranks = observed and DROP_TRAIT_RANKS or nil,
		})
		if not overrides then
			return nil, problem
		end
		return weapon.id, overrides
	end

	-- Contracts as contracts.lua:6-34 serves them and contracts_view.lua:330-433 and
	-- hud_element_tactical_overlay_blueprints.lua:424-473 read them; field names and types as the record's
	-- contract bodies hold them (timestamps as strings of epoch ms).
	local function kind_key(criteria)
		return criteria.taskType
			.. "|"
			.. tostring(type(criteria.resourceTypes) == "table" and criteria.resourceTypes[1] or "")
	end
	-- A task of a type and resource the contract's tasks do not hold, of `complexity` when given.
	local function new_task(rng, tasks, complexity)
		local held, pool = {}, {}
		for _, task in ipairs(tasks) do
			held[kind_key(task.criteria)] = true
		end
		for _, kind in ipairs(CONTRACT_KINDS) do
			if
				not held[kind.taskType .. "|" .. (kind.resource or "")]
				and (not complexity or kind.complexity == complexity)
			then
				for _ = 1, kind.weight do
					pool[#pool + 1] = kind
				end
			end
		end
		if #pool == 0 then
			return nil
		end
		local kind = rng.pick(pool)
		local criteria = { taskType = kind.taskType, count = kind.count, value = 0, complexity = kind.complexity }
		if kind.resource then
			criteria.resourceTypes = { kind.resource }
		end
		if kind.taskType == "CollectPickup" then
			criteria.pickupType, criteria.pickupTypes = "grimoire", { "grimoire", "tome" }
		end
		if kind.taskType == "KillMinions" then
			local target = rng.pick(MINION_TARGETS)
			criteria.enemyType, criteria.weaponType = target[1], target[2]
		end
		return {
			id = new_id(),
			fulfilled = false,
			rewarded = false,
			reward = { type = "marks", amount = kind.marks },
			criteria = criteria,
		}
	end
	-- A new contract, or nil and a reason. Weekly rotation as the record's: refreshTime the last ms before
	-- Monday 00:00 UTC by the client's clock (epoch day 4 was a Monday).
	function stores.contract()
		local now = now_ms()
		if type(now) ~= "number" or now ~= now then
			return nil, "clock unavailable"
		end
		now = math.floor(now)
		local refresh = (math.floor((now + 3 * DAY_MS) / WEEK_MS) + 1) * WEEK_MS - 3 * DAY_MS - 1
		local contract = {
			id = new_id(),
			rotation = "week",
			creationTime = string.format("%d", now),
			refreshTime = string.format("%d", refresh),
			reward = { type = "marks", amount = CONTRACT_REWARD },
			rerollCost = { type = "credits", amount = 0 },
			fulfilled = false,
			rewarded = false,
			tasks = {},
		}
		local rng = generator(tostring(contract.id))
		for _ = 1, CONTRACT_TASKS do
			contract.tasks[#contract.tasks + 1] = new_task(rng, contract.tasks)
		end
		return contract
	end
	-- The contract with task `index` replaced by a task of another kind and the same complexity, the
	-- next reroll costing REROLL_STEP more; nil and a reason when no other kind is free.
	function stores.rerolled(contract, index)
		local result = copy(contract)
		local old = result.tasks[index]
		local task = new_task(generator(tostring(old.id) .. "|reroll"), result.tasks, old.criteria.complexity)
		if not task then
			return nil, "no other task"
		end
		result.tasks[index] = task
		result.rerollCost.amount = result.rerollCost.amount + REROLL_STEP
		return result
	end
	-- The client's clock in ms, or nil.
	function stores.now()
		local now = now_ms()
		if type(now) ~= "number" or now ~= now then
			return nil
		end
		return now
	end

	-- A captured armoury body re-priced for a level: each public offer's price by its costGroup,
	-- interpolated linearly between the level-1 and level-30 prices. Offers of other groups are dropped.
	function stores.armoury(source, level)
		local body = copy(source)
		body.public = {}
		for _, entry in ipairs(type(source.public) == "table" and source.public or {}) do
			local description = type(entry) == "table" and entry.description
			local properties = type(description) == "table" and description.properties
			local prices = type(properties) == "table" and ARMOURY_PRICES[properties.costGroup]
			if prices and type(entry.price) == "table" and type(entry.price.amount) == "table" then
				local repriced = copy(entry)
				repriced.price.amount.amount = round5(prices[1] + (prices[2] - prices[1]) * progress(level))
				body.public[#body.public + 1] = repriced
			end
		end
		return body
	end

	-- The overrides of a weapon Brunt builds: rarity 1 without traits or perks at the operative's level,
	-- base stats by the credits rule, seeded by the new gear id. Nil and a reason without ids.
	function stores.built_weapon(catalogue, master_id, level, seed)
		local names = stat_names(catalogue, master_id)
		if not names then
			return nil, "no weapon template"
		end
		local overrides = weapon_base(generator(seed), names, level)
		if not overrides then
			return nil, "stat budget infeasible"
		end
		return overrides
	end

	-- Crafting at Hadron (issue #8). The server's rolls and odds are unknown; these are FullSolo's rules on
	-- the pools, ranks and generator above.
	-- Perks a master's crafting draws from and the replace-perk view offers: the credits stores' perk
	-- pools, weapons by item_type (melee_common or ranged_common), gadgets those fitting their
	-- trait_restrictions. Nil for anything else.
	function stores.perk_pool(catalogue, master_id)
		local master, found = catalogue[master_id], catalogue_index(catalogue)
		local kind = type(master) == "table" and master.item_type
		if kind == "WEAPON_MELEE" then
			return found.melee
		end
		if kind == "WEAPON_RANGED" then
			return found.ranged
		end
		if kind == "GADGET" and type(master.trait_restrictions) == "table" then
			return fitting(catalogue, found.gadget_perks, master.trait_restrictions)
		end
	end
	-- Traits of a master: weapon blessings of traits/<trait_category>/, gadget inate traits fitting the
	-- gadget's trait_restrictions. Nil for anything else.
	function stores.trait_pool(catalogue, master_id)
		local master, found = catalogue[master_id], catalogue_index(catalogue)
		local kind = type(master) == "table" and master.item_type
		if kind == "WEAPON_MELEE" or kind == "WEAPON_RANGED" then
			return found.traits[master.trait_category]
		end
		if kind == "GADGET" and type(master.trait_restrictions) == "table" then
			return fitting(catalogue, found.inate, master.trait_restrictions)
		end
	end
	-- The itemLevel rating of one perk or trait at a rank (rank_settings.lua:17-68). Gadget traits add
	-- none, as for the credits gadgets above. Nil without the game's rank settings.
	function stores.rating(gadget, list, rank)
		local ranks = setting(RANKS)
		local entry = ranks and ranks[rank]
		if type(entry) ~= "table" then
			return nil
		end
		if list == "traits" and gadget then
			return 0
		end
		return entry[list == "traits" and "trait_rating" or "perk_rating"][gadget and "gadget" or "weapon"]
	end

	-- The overrides after a rarity upgrade, or nil and a reason without ids. The client allows it while
	-- RaritySettings[rarity + 2] exists (crafting_mechanicus_settings.lua:72-93) and previews the new rarity's
	-- perk and trait counts (rarity_settings.lua; :127-185). Missing slots are filled like the credits
	-- stores fill them: perks of rank 3, weapon blessings of rank 1 or 2, a gadget inate trait of rank 3
	-- valued baseItemLevel / 100; no id twice. itemLevel adds each new entry's rating.
	function stores.upgraded(catalogue, master_id, overrides, seed)
		local rarities = setting(RARITIES)
		if not rarities or not setting(RANKS) then
			return nil, "game settings unavailable"
		end
		local gadget = catalogue[master_id].item_type == "GADGET"
		local rarity = overrides.rarity
		if type(rarity) ~= "number" or not rarities[rarity + 2] then
			return nil, "rarity at maximum"
		end
		local counts = rarities[rarity + 1][gadget and "gadget" or "weapon"]
		local result = copy(overrides)
		result.rarity, result.perks, result.traits = rarity + 1, result.perks or {}, result.traits or {}
		local rng = generator(seed)
		local function add(list, pool, entry)
			local free = {}
			for _, id in ipairs(pool or {}) do
				local used = false
				for _, held in ipairs(result[list]) do
					used = used or held.id == id
				end
				if not used then
					free[#free + 1] = id
				end
			end
			if #free == 0 then
				return false
			end
			entry.id = rng.pick(free)
			result[list][#result[list] + 1] = entry
			if type(result.itemLevel) == "number" then
				result.itemLevel = result.itemLevel + stores.rating(gadget, list, entry.rarity)
			end
			return true
		end
		while #result.perks < counts.num_perks do
			local rank = gadget and GADGET_PERK_RANK or WEAPON_PERK_RANK
			if not add("perks", stores.perk_pool(catalogue, master_id), { rarity = rank }) then
				return nil, "perk pool exhausted"
			end
		end
		while #result.traits < counts.num_traits do
			local entry = gadget and { rarity = INATE_RANK, value = (result.baseItemLevel or 0) / 100 }
				or { rarity = rng.pick(TRAIT_RANKS) }
			if not add("traits", stores.trait_pool(catalogue, master_id), entry) then
				return nil, "trait pool exhausted"
			end
		end
		return result
	end

	-- A weapon's expertise level, or nil without base_stats.
	function stores.expertise_level(overrides)
		local stats = overrides.base_stats
		if type(stats) ~= "table" or #stats == 0 then
			return nil
		end
		local sum = 0
		for _, stat in ipairs(stats) do
			sum = sum + stat.value
		end
		return math.max(0, math.floor((round(sum * 100) - EXPERTISE_BASE) / EXPERTISE_STEP))
	end
	-- The overrides at a higher expertise level, or nil and a reason without ids. The total rises to the
	-- level's start; each added hundredth goes to a random stat below the 0.80 cap (weapon_stats.lua:94-100
	-- reads 0-1; no captured stat exceeds 0.80). expertise_stat_increases accumulates the additions, as the
	-- captured gear and the client's preview hold them (items.lua:1820-1880); baseItemLevel and itemLevel
	-- rise by the added total, as captured gear holds baseItemLevel at the total.
	function stores.expertised(overrides, level, seed)
		local current = stores.expertise_level(overrides)
		if not current then
			return nil, "no base stats"
		end
		if type(level) ~= "number" or level ~= math.floor(level) or level <= current or level > EXPERTISE_MAX then
			return nil, "invalid expertise level"
		end
		local result = copy(overrides)
		local sum = 0
		for _, stat in ipairs(result.base_stats) do
			sum = sum + stat.value
		end
		local increase = EXPERTISE_BASE + EXPERTISE_STEP * level - round(sum * 100)
		local added, open = {}, {}
		for index, stat in ipairs(result.base_stats) do
			added[index] = 0
			if round(stat.value * 100) < STAT_MAX then
				open[#open + 1] = index
			end
		end
		local rng = generator(seed)
		for _ = 1, increase do
			if #open == 0 then
				return nil, "stat budget infeasible"
			end
			local slot = rng.integer(1, #open)
			local index = open[slot]
			added[index] = added[index] + 1
			if round(result.base_stats[index].value * 100) + added[index] >= STAT_MAX then
				table.remove(open, slot)
			end
		end
		local increases = result.expertise_stat_increases or {}
		result.expertise_stat_increases = increases
		for index, stat in ipairs(result.base_stats) do
			if added[index] > 0 then
				stat.value = stat.value + added[index] / 100
				local entry
				for _, held in ipairs(increases) do
					if held.name == stat.name then
						entry = held
					end
				end
				if not entry then
					entry = { name = stat.name, value = 0 }
					increases[#increases + 1] = entry
				end
				entry.value = entry.value + added[index] / 100
			end
		end
		result.baseItemLevel = (result.baseItemLevel or round(sum * 100)) + increase
		if type(result.itemLevel) == "number" then
			result.itemLevel = result.itemLevel + increase
		end
		return result
	end

	return stores
end

return Stores

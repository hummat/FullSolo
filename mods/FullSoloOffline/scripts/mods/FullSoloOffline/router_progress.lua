-- FullSoloOffline router part: indexes of captured data, catalogue and wallet lookups, the character level curve,
-- weapon mastery, blessing ranks, crafting costs and the field checks the other parts share. router.lua loads it
-- through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...
local UUID = lib.UUID

-- Indexes of captured data and the save, one table so Router.new stays under LuaJIT's 60-upvalue limit.
local indexes = {}

-- Captured operatives by id and by list index; logs name operatives by index only.
function indexes.operatives(data)
	local by_id, index_of = {}, {}
	for index, character in ipairs(data.characters.characters) do
		by_id[character.id] = character
		index_of[character.id] = index
	end
	return by_id, index_of
end

function indexes.gear(data)
	local gear = {}
	for name, value in pairs(data) do
		if name:match("^gear_page_%x+$") then
			for _, item in pairs(value._embedded.items) do
				if type(item) == "table" and type(item.uuid) == "string" then
					gear[item.uuid] = item
				end
			end
		end
	end
	return gear
end

-- Issue #4: a game patch can remove or rename an item (master id) that captured, bought, crafted, created
-- or penance gear refers to. FullSolo's rule, the server's being unknown: such gear stays in the dataset and
-- the save untouched, so it returns once a later catalogue holds the item again, and is not served while the
-- catalogue lacks it. An equipped slot keeps naming it, which the client tolerates per source: the profile
-- built from GET /characters and the gear pages leaves the slot empty (profiles_service.lua:27-75;
-- master_items.lua:306-310 returns nil for gear the list lacks, profile_utils.lua:697-703 skips it), and
-- the mission host's profile from the operative fetch takes the slot's fallback item
-- (profile_synchronizer_host.lua:237-245; profile_utils.lua:118-126; fallback_items.lua:41-43 unarmed for
-- the weapon slots). Serving the gear instead would also fall back (master_items.lua:53-72,128), but the
-- inventory views would list it as that fallback item (gear_service.lua:259-296).
local function catalogued(catalogue, item)
	local instance = type(item) == "table" and item.masterDataInstance
	return type(instance) == "table" and type(instance.id) == "string" and type(catalogue[instance.id]) == "table"
end

-- The captured wallet entry of one owner (account id or operative id) for one currency.
-- wallet.lua:14-27: GET .../characters/<id>/wallets and .../account/wallets, body.wallets[] with
-- balance.{type,amount} and lastTransactionId.
local function captured_wallet(data, owner, currency)
	local body = owner == data.authentication.sub and data.account_wallets or data["character_wallets." .. owner]
	local wallets = type(body) == "table" and body.wallets
	if type(wallets) ~= "table" then
		return nil
	end
	for _, wallet in ipairs(wallets) do
		if
			type(wallet) == "table"
			and type(wallet.balance) == "table"
			and wallet.balance.type == currency
			and type(wallet.balance.amount) == "number"
		then
			return wallet
		end
	end
end

local function natural(value)
	return type(value) == "number" and value >= 0 and value < math.huge and value == math.floor(value)
end

-- The served character level curve, body.levelCurve of GET /data/experience-table/character
-- (progression.lua:12-16; progression_manager.lua:194-203 takes max_level = #curve). It is cumulative:
-- curve[L] is the total XP at which level L starts (end_view.lua:1227-1237 counts the entries the
-- total reaches; end_player_view.lua:759-784 shows curve[L]..curve[L+1] as the level's bar).
-- curve[1] == 0 is FullSolo's requirement: a missing entry is level 1 with no XP. The curve must
-- reproduce every captured character entry, else it is not used. Returns the curve, or nil and a
-- reason without ids. `data` must already pass Router.validate.
local function level_curve(data)
	local body = data.experience_table_character
	if body == nil then
		return nil, "curve not captured"
	end
	local curve = type(body) == "table" and body.levelCurve
	if type(curve) ~= "table" or #curve == 0 or curve[1] ~= 0 then
		return nil, "curve malformed"
	end
	local count = 0
	for _ in pairs(curve) do
		count = count + 1
	end
	if count ~= #curve then
		return nil, "curve malformed"
	end
	for level, xp in ipairs(curve) do
		if not natural(xp) or (level > 1 and xp < curve[level - 1]) then
			return nil, "curve malformed"
		end
	end
	-- Captured entries: currentXpInLevel counts from curve[currentLevel]; neededXpForNextLevel is the
	-- rest to curve[currentLevel + 1] (inventory_background_view.lua:588-592), -1 at the maximum
	-- (progression_manager.lua:941-943) and 0 while a level-up is pending (progression_manager.lua:932-939).
	for _, entry in ipairs(data.progression.progressionInfo) do
		if type(entry) == "table" and entry.type == "character" then
			local level, xp = entry.currentLevel, entry.currentXp
			if
				not natural(level)
				or curve[level] == nil
				or not natural(xp)
				or type(entry.currentXpInLevel) ~= "number"
				or xp - entry.currentXpInLevel ~= curve[level]
				or entry.neededXpForNextLevel ~= (curve[level + 1] and curve[level + 1] - xp or -1)
			then
				return nil, "curve inconsistent with captured progression"
			end
		end
	end
	return curve
end

-- The highest level whose curve entry the total reaches, capped at the curve's last level.
local function level_of(curve, xp)
	local level = 1
	while curve[level + 1] and curve[level + 1] <= xp do
		level = level + 1
	end
	return level
end

local function check_map(map, check)
	if type(map) ~= "table" then
		return false, "wrong-type"
	end
	for key, value in pairs(map) do
		if type(key) ~= "string" then
			return false, "wrong-key"
		end
		local ok, problem = check(key, value)
		if not ok then
			return false, problem
		end
	end
	return true
end

-- Weapon mastery tracks (tracks.lua:98-104 GET /tracks/category/mastery, body.tracks) by id, by data.pattern
-- and by data.trait_category. A track needs tiers of natural, non-decreasing xpLimit; penance tracks are
-- not in this list and stay read-only.
function indexes.tracks(data)
	local tracks, by_pattern, by_category = {}, {}, {}
	local body = data.mastery_tracks
	for _, track in ipairs(type(body) == "table" and type(body.tracks) == "table" and body.tracks or {}) do
		local usable = type(track) == "table"
			and type(track.id) == "string"
			and track.id:match("^" .. UUID .. "$")
			and type(track.data) == "table"
			and type(track.data.pattern) == "string"
			and type(track.tiers) == "table"
			and #track.tiers > 0
		for index, tier in ipairs(usable and track.tiers or {}) do
			usable = usable
				and type(tier) == "table"
				and natural(tier.xpLimit)
				and (index == 1 or tier.xpLimit >= track.tiers[index - 1].xpLimit)
		end
		if usable then
			tracks[track.id] = track
			by_pattern[track.data.pattern] = track
			if type(track.data.trait_category) == "string" then
				by_category[track.data.trait_category] = track
			end
		end
	end
	return tracks, by_pattern, by_category
end

-- Captured track states (GET /data/<account>/trackstate, body.tracks[]) by track id.
function indexes.track_states(data)
	local states = {}
	local body = data.track_states
	for _, entry in ipairs(type(body) == "table" and type(body.tracks) == "table" and body.tracks or {}) do
		if type(entry) == "table" and type(entry.id) == "string" and type(entry.state) == "table" then
			states[entry.id] = entry
		end
	end
	return states
end

-- A track state's xp and last claimed tier: state.xpTracked and state.rewarded, -1 when none is claimed
-- (mastery_service.lua:66-67).
local function track_progress(entry)
	local state = entry and entry.state or {}
	return natural(state.xpTracked) and state.xpTracked or 0, type(state.rewarded) == "number" and state.rewarded or -1
end

-- The mastery level at an xp total: the tiers whose xpLimit it reaches (mastery.lua:300-330). Tiers
-- 0 .. level - 1 can be claimed (mastery.lua:657-673).
local function mastery_level(track, xp)
	local level = 0
	while track.tiers[level + 1] and track.tiers[level + 1].xpLimit <= xp do
		level = level + 1
	end
	return level
end

-- A reward's type, read from its name; hidden rewards, trait_unlock and mark_unlock_2 have none
-- (mastery_service.lua:13-48).
local function reward_kind(name, reward)
	if
		type(reward) ~= "table"
		or type(reward.display) == "table" and reward.display.visibility == "hidden"
		or name == "mark_unlock_2"
		or name == "trait_unlock"
	then
		return nil
	end
	for _, kind in ipairs({ "perk_unlock", "mastery_points", "expertise_point", "currency", "mark_unlock", "cosmetic" }) do
		if name:find(kind, 1, true) then
			return kind
		end
	end
	return name
end

-- What the claimed tiers 0 .. rewarded unlock, as the client reads them: the highest perk rank (mastery.lua:
-- 211-238, at least 1, at most 4), the expertise cap in levels of the last tier granting one (mastery.lua:
-- 332-362, 10 without), and the mastery points (mastery.lua:131-157).
local function mastery_unlocks(track, rewarded)
	local perk_rank, expertise_cap, points = 1, 10, 0
	for tier = 1, rewarded + 1 do
		local rewards = track.tiers[tier] and track.tiers[tier].rewards
		local tier_cap
		for name, reward in pairs(type(rewards) == "table" and rewards or {}) do
			local kind, values = reward_kind(name, reward), type(reward) == "table" and reward.data
			local stats = type(reward) == "table" and reward.stats
			if kind == "perk_unlock" and type(values) == "table" and type(values.perk_rank) == "number" then
				perk_rank = math.max(perk_rank, math.min(values.perk_rank, 4))
			elseif kind == "expertise_point" and type(values) == "table" and natural(values.expertise_cap) then
				tier_cap = math.max(tier_cap or 0, values.expertise_cap)
			elseif kind == "mastery_points" and type(stats) == "table" and natural(stats.points) then
				points = points + stats.points
			end
		end
		expertise_cap = tier_cap or expertise_cap
	end
	return perk_rank, expertise_cap, points
end

-- Bit `index` (0-based) of a natural number; the sticker book packs per-rank flags (crafting.lua:62-90).
local function flag(mask, index)
	return math.floor(mask / 2 ^ index) % 2 == 1
end

-- The sticker-book status of a blessing rank: invalid while bit rank+3 is clear, else seen while bit
-- rank-1 is set, else unseen (crafting.lua:62-90). `bits` are the ranks FullSolo saved as bought.
local function blessing_status(mask, bits, rank)
	if not flag(mask, rank + 3) then
		return "invalid"
	end
	return (flag(mask, rank - 1) or bits and flag(bits, rank - 1)) and "seen" or "unseen"
end

-- The cost the client computes for an item op: each start cost scaled by the item's baseItemLevel
-- (crafting_mechanicus_settings.lua:17-63; math.lua:62-84,128-134 remap clamps, round is half up). Nil
-- for a malformed or empty list.
local function scaled_costs(start, base_item_level, config)
	local span, scaling = config.baseItemLevelSpan, config.costScalingSpan
	if type(start) ~= "table" or #start == 0 or type(span) ~= "table" or type(scaling) ~= "table" then
		return nil
	end
	local scale = span.scale or 1
	local in_min, in_max = span.minInt or span.min or 1 * scale, span.maxInt or span.max or 380 * scale
	local out_min, out_max = scaling.minInt or scaling.min or 1 * scale, scaling.maxInt or scaling.max or 1 * scale
	for _, value in ipairs({ scale, in_min, in_max, out_min, out_max }) do
		if type(value) ~= "number" then
			return nil
		end
	end
	if in_min == in_max or scale == 0 then
		return nil
	end
	local level =
		math.min(math.max((base_item_level or 380) * scale, math.min(in_min, in_max)), math.max(in_min, in_max))
	local share = (level - in_min) / (in_max - in_min)
	local multiplier = (out_min * (1 - share) + out_max * share) / scale
	local costs = {}
	for index, cost in ipairs(start) do
		if type(cost) ~= "table" or type(cost.type) ~= "string" or not natural(cost.amount) then
			return nil
		end
		costs[index] = { type = cost.type, amount = math.floor(cost.amount * multiplier + 0.5) }
	end
	return costs
end

-- The overrides fields crafting writes (save field gear_crafted); the rest stay as captured or bought.
local CRAFTED = { "rarity", "baseItemLevel", "itemLevel", "perks", "traits", "base_stats", "expertise_stat_increases" }

-- A dense list of tables each passing `valid`.
local function valid_list(list, valid)
	if type(list) ~= "table" then
		return false
	end
	local count = 0
	for _ in pairs(list) do
		count = count + 1
	end
	if count ~= #list then
		return false
	end
	for _, entry in ipairs(list) do
		if type(entry) ~= "table" or not valid(entry) then
			return false
		end
	end
	return true
end

local function only_fields(entry, allowed)
	for field in pairs(entry) do
		if not allowed[field] then
			return false
		end
	end
	return true
end

-- A character height as creation.lua accepts one: a finite positive number. The client keeps it within
-- the breed's range (character_create.lua:583-594,763); the server's own check is unknown.
local function valid_height(value)
	return type(value) == "number" and value == value and value > 0 and value ~= math.huge
end

lib.indexes = indexes
lib.catalogued = catalogued
lib.captured_wallet = captured_wallet
lib.natural = natural
lib.level_curve = level_curve
lib.level_of = level_of
lib.check_map = check_map
lib.track_progress = track_progress
lib.mastery_level = mastery_level
lib.mastery_unlocks = mastery_unlocks
lib.flag = flag
lib.blessing_status = blessing_status
lib.scaled_costs = scaled_costs
lib.CRAFTED = CRAFTED
lib.valid_list = valid_list
lib.only_fields = only_fields
lib.valid_height = valid_height

return lib

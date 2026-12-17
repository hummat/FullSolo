-- Operatives created offline (issue #5). Darktide e46b8926c: CharacterCreate._generate_backend_profile
-- (character_create.lua:1395-1438) builds newCharacter, Characters.create (characters.lua:87-108) posts it
-- to /data/<account>/characters and needs body.character.id back, and the new profile is built from that
-- character and the gear pages fetched afterwards (profiles_service.lua:90-96,138-149). The shapes below
-- copy one online creation record; rules marked as FullSolo's are not the server's, which are unknown.
-- Pure Lua: game settings are read through the `require` given to Creation.new only while an operative is
-- created, when the main menu has loaded them (profiles_service.lua:3, progression_manager.lua:15).
local Creation = {}
local UUID = string.rep("%x", 8)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 12)

-- newCharacter as the record shows it. id is the client's Application.guid() (character_create.lua:1435);
-- the server answered with its own id, so FullSolo generates one too. career and abilities are not
-- kept: the server answered other abilities, and the client builds a profile without either
-- (profile_utils.lua:650-707). companion is the adamant default profile's { name }
-- (character_create.lua:100-105); the server stored it as { name, serial_number }, but serial_number is
-- server-only and no client code reads it (profile_utils.lua:102,676,723 read companion.name), so
-- FullSolo stores the name alone. cryptic voice_effects { vox_effect_01..03 = 0..100 } (character_create.lua:
-- 103-109,825-833 at 7c172513) are kept as sent: no online record holds them, but the client reads them back
-- unchanged from the character (profile_utils.lua:102,681; dialogue_extension.lua:187,313-316).
-- Darktide 53cc427f (1.14.1) adds two fields, because _generate_backend_profile copies the creator's whole
-- profile (character_create.lua:1449-1492 at 53cc427f): body_build, which set_archetype draws from the
-- archetype's body_builds (:512-523,894-899,915-927) and character_to_profile reads back
-- (profile_utils.lua:661-692), and runtime_talents, always {} in the creator (:163,227). FullSolo keeps
-- body_build and drops runtime_talents, which the client fills only in a mission
-- (profile_synchronizer_host.lua:290) and character_to_profile starts empty.
local REQUEST_FIELDS = {
	id = "string",
	archetype = "string",
	name = "string",
	gender = "string",
	selected_voice = "string",
	character_height = "number",
	career = "table",
	abilities = "table",
	breed = "string",
	lore = "table",
	inventory = "table",
	companion = "table",
	body_build = "string",
	runtime_talents = "table",
	voice_effects = "table",
}
local REQUIRED = { "archetype", "name", "gender", "selected_voice", "character_height", "breed", "lore", "inventory" }
-- The character entry as GET /characters serves a new operative, minus server-only fields the client
-- never reads (prison_number, personal, statistics, memberships, abilities, _links).
local CHARACTER_FIELDS = {
	id = "string",
	archetype = "string",
	name = "string",
	gender = "string",
	selected_voice = "string",
	character_height = "number",
	breed = "string",
	lore = "table",
	inventory = "table",
	companion = "table",
	body_build = "string",
	voice_effects = "table",
}
-- Only an operative of a companion archetype has a companion, and only a cryptic one voice effects;
-- operatives created before 1.14.1 have no body_build, which the client reads as standard
-- (player_character_body.lua:96).
local OPTIONAL_FIELDS = { companion = true, body_build = true, voice_effects = true }
-- The creator gives voice effects to cryptic alone (DEFAULT_PROFILE_DATA_BY_ARCHETYPE, character_create.lua:97-110);
-- the three sliders range over 0..100 (voice_effects_cryptic.lua:3-27).
local VOICE_EFFECT_ARCHETYPES = { cryptic = true }
local VOICE_EFFECTS = { "vox_effect_01", "vox_effect_02", "vox_effect_03" }
-- Starter weapons hold these slots; the server fills them, the client never sends them.
local WEAPON_SLOTS = { "slot_primary", "slot_secondary" }
-- Starter overrides as the record shows them for both broker starters.
local STARTER = { characterLevel = 1, no_crafting = true, itemLevel = 85, rarity = 1 }
-- FullSolo's rule: the record's starter base stats sum to 1.4 per weapon (0.3 and 0.25 values whose
-- assignment follows no rule FullSolo can derive), so each stat gets an equal share of 1.4.
local STAT_TOTAL = 1.4

local function contains(list, value)
	if type(list) ~= "table" then
		return false
	end
	for _, entry in ipairs(list) do
		if entry == value then
			return true
		end
	end
	return false
end

-- Catalogue items list the archetypes, breeds and genders they fit (character_create.lua:698-703 loops
-- them); a missing or empty list allows all, as for weapons, emotes and default cosmetics.
local function allows(list, value)
	return type(list) ~= "table" or next(list) == nil or contains(list, value)
end

local function fits(master, slot, character)
	return type(master) == "table"
		and contains(master.slots, slot)
		and allows(master.archetypes, character.archetype)
		and allows(master.breeds, character.breed)
		and allows(master.genders, character.gender)
end

local function string_map(map)
	if type(map) ~= "table" then
		return false
	end
	for key, value in pairs(map) do
		if type(key) ~= "string" or type(value) ~= "string" then
			return false
		end
	end
	return true
end

-- lore = { backstory = { [field] = option_id } } (character_create.lua:1474-1499 reads backstory).
local function valid_lore(lore)
	if type(lore) ~= "table" then
		return false
	end
	for key, section in pairs(lore) do
		if type(key) ~= "string" or not string_map(section) then
			return false
		end
	end
	return true
end

-- companion = { name } and nothing else.
local function valid_companion(companion)
	for field in pairs(companion) do
		if field ~= "name" then
			return false
		end
	end
	return type(companion.name) == "string"
end

-- voice_effects = { vox_effect_01, vox_effect_02, vox_effect_03 }, each a number in 0..100, nothing else.
local function valid_voice_effects(effects)
	if type(effects) ~= "table" then
		return false
	end
	local count = 0
	for _ in pairs(effects) do
		count = count + 1
	end
	if count ~= #VOICE_EFFECTS then
		return false
	end
	for _, name in ipairs(VOICE_EFFECTS) do
		local value = effects[name]
		if type(value) ~= "number" or not (value >= 0 and value <= 100) then
			return false
		end
	end
	return true
end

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

-- UTF-8 characters, as the name input counts them (broker_archetype.lua:100-103 max_length).
local function name_length(name)
	local _, continuation = name:gsub("[\128-\191]", "")
	return #name - continuation
end

-- Characters.check_name url-encodes the name into the path (characters.lua:402-419).
function Creation.decode_name(encoded)
	if type(encoded) ~= "string" or encoded:find("%%[^%x]") or encoded:find("%%%x?$") then
		return nil
	end
	return (encoded:gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

-- A gear item as the gear pages serve a new operative's gear: uuid key, catalogue slots, master id;
-- starter weapons also carry overrides and the operative's id, cosmetics carry neither.
local function check_item(id, character, item, catalogue)
	if type(item) ~= "table" then
		return false, "gear wrong-type"
	end
	for field in pairs(item) do
		if field ~= "slots" and field ~= "masterDataInstance" and field ~= "characterId" then
			return false, "gear unknown-field"
		end
	end
	local instance = item.masterDataInstance
	if type(instance) ~= "table" or type(instance.id) ~= "string" then
		return false, "gear wrong-master"
	end
	for field in pairs(instance) do
		if field ~= "id" and field ~= "overrides" then
			return false, "gear unknown-field"
		end
	end
	local master = catalogue[instance.id]
	if type(item.slots) ~= "table" or #item.slots == 0 then
		return false, "gear slots wrong-type"
	end
	local count = 0
	for _ in pairs(item.slots) do
		count = count + 1
	end
	if count ~= #item.slots then
		return false, "gear slots wrong-type"
	end
	-- An item a later catalogue lacks (a game patch removed it, router_progress.lua catalogued, issue #4) keeps
	-- its saved slots unchecked; the router does not serve it until the catalogue holds it again.
	for _, slot in ipairs(item.slots) do
		if master ~= nil and not fits(master, slot, character) then
			return false, "gear does-not-fit"
		end
	end
	local overrides = instance.overrides
	if (overrides ~= nil) ~= (item.characterId ~= nil) then
		return false, "gear wrong-owner"
	end
	if overrides == nil then
		return true
	end
	if item.characterId ~= id or type(overrides) ~= "table" then
		return false, "gear wrong-owner"
	end
	for field, value in pairs(overrides) do
		if field ~= "base_stats" and STARTER[field] ~= value then
			return false, "gear wrong-overrides"
		end
	end
	for field in pairs(STARTER) do
		if overrides[field] == nil then
			return false, "gear wrong-overrides"
		end
	end
	if type(overrides.base_stats) ~= "table" or #overrides.base_stats == 0 then
		return false, "gear wrong-overrides"
	end
	for _, stat in ipairs(overrides.base_stats) do
		if type(stat) ~= "table" or type(stat.name) ~= "string" or type(stat.value) ~= "number" then
			return false, "gear wrong-overrides"
		end
	end
	return true
end

-- A saved created operative { character, gear = { [uuid] = item } } (save field `created`). Checks its
-- own shape against the catalogue; uniqueness against everything else is the router's. No ids in problems.
function Creation.check(id, entry, catalogue)
	if type(entry) ~= "table" then
		return false, "wrong-type"
	end
	for field in pairs(entry) do
		if field ~= "character" and field ~= "gear" then
			return false, "unknown-field"
		end
	end
	local character, gear = entry.character, entry.gear
	if type(character) ~= "table" or type(gear) ~= "table" then
		return false, "wrong-type"
	end
	for field, value in pairs(character) do
		if not CHARACTER_FIELDS[field] then
			return false, "character unknown-field"
		end
		if type(value) ~= CHARACTER_FIELDS[field] then
			return false, "character wrong-type"
		end
	end
	for field in pairs(CHARACTER_FIELDS) do
		if character[field] == nil and not OPTIONAL_FIELDS[field] then
			return false, "character missing-field"
		end
	end
	if character.id ~= id then
		return false, "character id-mismatch"
	end
	if not valid_lore(character.lore) then
		return false, "character wrong-lore"
	end
	if character.companion and not valid_companion(character.companion) then
		return false, "character wrong-companion"
	end
	if
		character.voice_effects ~= nil
		and not (VOICE_EFFECT_ARCHETYPES[character.archetype] and valid_voice_effects(character.voice_effects))
	then
		return false, "character wrong-voice-effects"
	end
	for uuid, item in pairs(gear) do
		if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") then
			return false, "gear wrong-id"
		end
		local ok, problem = check_item(id, character, item, catalogue)
		if not ok then
			return false, problem
		end
	end
	for slot, uuid in pairs(character.inventory) do
		local item = gear[uuid]
		if type(slot) ~= "string" or not item then
			return false, "inventory unknown-gear"
		end
		if not contains(item.slots, slot) then
			return false, "inventory wrong-slot"
		end
	end
	for _, slot in ipairs(WEAPON_SLOTS) do
		local item = gear[character.inventory[slot]]
		if not item or item.characterId ~= id then
			return false, "inventory missing-starter"
		end
	end
	return true
end

-- require: the game's require. new_id: returns a fresh UUID string (early.lua passes Application.guid,
-- which the client itself uses for newCharacter.id). owns_dlc(dlc_id): whether the account owns a DLC,
-- as the game's class selection decides it (early.lua); without it every DLC archetype is refused.
-- creation.owns_dlc exposes it for the router's DLC licence answer.
function Creation.new(require, new_id, owns_dlc)
	local creation = { check = Creation.check, decode_name = Creation.decode_name, owns_dlc = owns_dlc }

	-- Settings of one archetype, or nil and a reason. archetypes.lua:6-21 keys archetypes by name;
	-- each has breed and name_limits.max_length (broker_archetype.lua:26,109-112 at 53cc427f, which
	-- renamed name_input) and requires_dlc (broker_archetype.lua:43); companion_name_limits.max_length
	-- only where the archetype has a companion (adamant_archetype.lua:100-104; broker_archetype.lua:30
	-- sets it nil). weapon_unlock_settings.lua:14-25 maps [archetype][level] to master ids.
	function creation.archetype(name)
		local ok, archetypes = pcall(require, "scripts/settings/archetype/archetypes")
		if not ok or type(archetypes) ~= "table" then
			return nil, "archetypes unavailable"
		end
		local archetype = archetypes[name]
		if type(archetype) ~= "table" then
			return nil, "unknown archetype"
		end
		local input = archetype.name_limits
		local max_length = type(input) == "table" and input.max_length
		if type(archetype.breed) ~= "string" or type(max_length) ~= "number" then
			return nil, "archetype settings malformed"
		end
		local companion_input = archetype.companion_name_limits
		local max_companion_length = type(companion_input) == "table" and companion_input.max_length or nil
		if companion_input ~= nil and type(max_companion_length) ~= "number" then
			return nil, "archetype settings malformed"
		end
		local unlocks_ok, unlocks = pcall(require, "scripts/settings/weapon_unlock/weapon_unlock_settings")
		local level_one = unlocks_ok
			and type(unlocks) == "table"
			and type(unlocks[name]) == "table"
			and unlocks[name][1]
		if type(level_one) ~= "table" then
			return nil, "no level-1 weapons"
		end
		return {
			breed = archetype.breed,
			max_name_length = max_length,
			max_companion_name_length = max_companion_length,
			requires_dlc = archetype.requires_dlc,
			level_one = level_one,
		}
	end

	-- Whether an archetype offers a body build: the creator and the Barber offer archetype.body_builds
	-- (character_create.lua:1077-1081 at 53cc427f; dauntless_archetype.lua:55-58 lists standard and muscular).
	function creation.body_build_permitted(archetype_name, body_build)
		local ok, archetypes = pcall(require, "scripts/settings/archetype/archetypes")
		local archetype = ok and type(archetypes) == "table" and archetypes[archetype_name]
		return type(archetype) == "table" and contains(archetype.body_builds, body_build)
	end

	-- Base stat names of a weapon template (dual_shivs_p1_m1.lua:1194-1460 weapon_template.base_stats;
	-- weapon_stats.lua:94-95 matches item base_stats to them by name), sorted, or nil.
	local function stat_names(template_name)
		local ok, templates = pcall(require, "scripts/settings/equipment/weapon_templates/weapon_templates")
		local template = ok
			and type(templates) == "table"
			and type(template_name) == "string"
			and templates[template_name]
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

	-- The name check's answer (characters.lua:402-419; character_appearance_view.lua:1838-1851 reads
	-- permitted). FullSolo checks only the length: the server's profanity and reserved-name filters
	-- are not reproduced. Returns permitted, or nil and a reason.
	function creation.name_permitted(name, archetype_name)
		local rules, problem = creation.archetype(archetype_name)
		if not rules then
			return nil, problem
		end
		local length = name_length(name)
		return length > 0 and length <= rules.max_name_length
	end

	-- The companion name check (profiles_service.lua:234-235 sends nameType=comp and no archetype), by
	-- length alone like name_permitted. Without an archetype in the query, FullSolo's rule is the largest
	-- companion_name_limits.max_length among archetypes that have one; adamant is the only one at 53cc427f.
	-- Returns permitted, or nil and a reason.
	function creation.companion_name_permitted(name)
		local ok, archetypes = pcall(require, "scripts/settings/archetype/archetypes")
		if not ok or type(archetypes) ~= "table" then
			return nil, "archetypes unavailable"
		end
		local max_length
		for _, archetype in pairs(archetypes) do
			local input = type(archetype) == "table" and archetype.companion_name_limits
			if type(input) == "table" and type(input.max_length) == "number" then
				max_length = math.max(max_length or input.max_length, input.max_length)
			end
		end
		if not max_length then
			return nil, "no companion archetype"
		end
		local length = name_length(name)
		return length > 0 and length <= max_length
	end

	-- Builds { character, gear } from newCharacter, or returns nil and a reason without ids.
	-- context: catalogue (master_items_download), template (slot -> master id of the creation
	-- template's inventory), owned(master_id), taken(uuid).
	function creation.build(request, context)
		for field, value in pairs(request) do
			if not REQUEST_FIELDS[field] then
				return nil, "unsupported field"
			end
			if type(value) ~= REQUEST_FIELDS[field] then
				return nil, "malformed field"
			end
		end
		for _, field in ipairs(REQUIRED) do
			if request[field] == nil then
				return nil, "missing field"
			end
		end
		local rules, problem = creation.archetype(request.archetype)
		if not rules then
			return nil, problem
		end
		-- A DLC archetype (dlc_utils.lua:50-75) only when the game's own ownership check owns its DLC.
		if rules.requires_dlc ~= nil and not (owns_dlc and owns_dlc(rules.requires_dlc)) then
			return nil, "archetype not owned"
		end
		if request.breed ~= rules.breed then
			return nil, "breed mismatch"
		end
		if request.body_build ~= nil and not creation.body_build_permitted(request.archetype, request.body_build) then
			return nil, "body build not permitted"
		end
		if not creation.name_permitted(request.name, request.archetype) then
			return nil, "name not permitted"
		end
		local companion = request.companion
		if companion ~= nil then
			if not rules.max_companion_name_length then
				return nil, "unsupported field"
			end
			if not valid_companion(companion) then
				return nil, "malformed field"
			end
			local length = name_length(companion.name)
			if length == 0 or length > rules.max_companion_name_length then
				return nil, "companion name not permitted"
			end
		end
		local voice_effects = request.voice_effects
		if
			voice_effects ~= nil
			and not (VOICE_EFFECT_ARCHETYPES[request.archetype] and valid_voice_effects(voice_effects))
		then
			return nil, "voice effects not permitted"
		end
		local height = request.character_height
		if height ~= height or height <= 0 or height == math.huge then
			return nil, "malformed field"
		end
		if not valid_lore(request.lore) then
			return nil, "malformed field"
		end
		local catalogue = context.catalogue
		local id = new_id()
		if type(id) ~= "string" or not id:match("^" .. UUID .. "$") or context.taken(id) then
			return nil, "id unavailable"
		end
		local character = {
			id = id,
			archetype = request.archetype,
			name = request.name,
			gender = request.gender,
			selected_voice = request.selected_voice,
			character_height = height,
			breed = request.breed,
			lore = copy(request.lore),
			inventory = {},
			companion = companion and { name = companion.name },
			body_build = request.body_build,
			voice_effects = copy(voice_effects),
		}
		local gear, used = {}, { [id] = true }
		local function add(slot, master_id, overrides)
			local uuid = new_id()
			if type(uuid) ~= "string" or not uuid:match("^" .. UUID .. "$") or used[uuid] or context.taken(uuid) then
				return false
			end
			used[uuid] = true
			gear[uuid] = {
				slots = copy(catalogue[master_id].slots),
				masterDataInstance = { id = master_id, overrides = overrides },
				characterId = overrides and id or nil,
			}
			character.inventory[slot] = uuid
			return true
		end
		-- Requested cosmetics and body parts: FullSolo's ownership rule follows the creator's own filter
		-- (character_create.lua:645-676): always_owned items, or masters the account already owns as gear.
		for slot, choice in pairs(request.inventory) do
			if
				type(slot) ~= "string"
				or contains(WEAPON_SLOTS, slot)
				or type(choice) ~= "table"
				or type(choice.id) ~= "string"
				or next(choice, next(choice)) ~= nil
			then
				return nil, "malformed inventory"
			end
			local master = catalogue[choice.id]
			if not fits(master, slot, character) then
				return nil, "item does not fit"
			end
			if master.always_owned ~= true and not context.owned(choice.id) then
				return nil, "item not owned"
			end
			if not add(slot, choice.id) then
				return nil, "id unavailable"
			end
		end
		-- The server also filled emotes, end-of-round, portrait frame, title, insignia and backpack.
		-- FullSolo's rule: the creation template's master ids for slots the request leaves empty, where
		-- they fit the new operative; others stay empty and the client shows its fallback items.
		for slot, master_id in pairs(context.template) do
			if
				character.inventory[slot] == nil
				and not contains(WEAPON_SLOTS, slot)
				and fits(catalogue[master_id], slot, character)
				and not add(slot, master_id)
			then
				return nil, "id unavailable"
			end
		end
		-- The creator shows a Skitarii's servo skull in its always-owned scanning gear but strips that item
		-- from the upload (character_create.lua:78-87, character_creator_only), and the client's fallback
		-- for the slot is the dog's empty gear (fallback_items.lua:30), which leaves the skull invisible.
		-- FullSolo's rule: an empty companion gear slot takes the always-owned catalogue item that fits the
		-- new operative (the lowest master id if several do; the catalogue holds one per companion).
		if character.inventory.slot_companion_gear_full == nil then
			local default
			for master_id, master in pairs(catalogue) do
				if
					master.always_owned == true
					and fits(master, "slot_companion_gear_full", character)
					and (default == nil or master_id < default)
				then
					default = master_id
				end
			end
			if default and not add("slot_companion_gear_full", default) then
				return nil, "id unavailable"
			end
		end
		-- FullSolo's rule: the first level-1 unlock that fits each weapon slot (the record's broker got
		-- both of its two level-1 unlocks), with the record's starter overrides.
		for _, slot in ipairs(WEAPON_SLOTS) do
			local starter
			for _, master_id in ipairs(rules.level_one) do
				if not starter and fits(catalogue[master_id], slot, character) then
					starter = master_id
				end
			end
			local names = starter and stat_names(catalogue[starter].weapon_template)
			if not names then
				return nil, "no starter weapon"
			end
			local overrides = copy(STARTER)
			overrides.base_stats = {}
			for index, stat in ipairs(names) do
				overrides.base_stats[index] = { name = stat, value = STAT_TOTAL / #names }
			end
			if not add(slot, starter, overrides) then
				return nil, "id unavailable"
			end
		end
		local entry = { character = character, gear = gear }
		local ok, issue = Creation.check(id, entry, catalogue)
		if not ok then
			return nil, "built operative invalid (" .. issue .. ")"
		end
		return entry
	end

	return creation
end

return Creation

-- Run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/offline_router_operatives_spec.lua.
-- The offline router (tests/offline_router_fixture.lua): operative creation, journey skip, story and threat level
-- progress, and deletion.
-- Only synthetic data. No account exports or original transport are opened.
describe("offline router", function()
	local fixture = dofile("tests/offline_router_fixture.lua")(assert)
	local Router = fixture.Router
	local Creation = fixture.Creation
	local Promise = fixture.Promise
	local account_id = fixture.account_id
	local character_id = fixture.character_id
	local other_id = fixture.other_id
	local foreign_id = fixture.foreign_id
	local character_path = fixture.character_path
	local next_page = fixture.next_page
	local storefront_path = fixture.storefront_path
	local logs = fixture.logs
	local log = fixture.log
	local caller_state = fixture.caller_state
	local mock_store = fixture.mock_store
	local rejected = fixture.rejected
	local put = fixture.put
	local has_log = fixture.has_log
	local track_paths = fixture.track_paths
	local add_tracks = fixture.add_tracks
	local curve_dataset = fixture.curve_dataset
	local leveled = fixture.leveled
	local reward = fixture.reward
	-- The leveling spec's dataset whose curve does not reproduce the captured entry; it holds no access list.
	local curve_data, curve_manifest = curve_dataset(400)

	local creating_data, creating_manifest
	local issued
	local creation
	local creating_store
	local creating
	-- Operative creation (issue #5): characters.lua:87-108 POST, characters.lua:402-419 name check. The
	-- second operative has no progression entry, so its cosmetics are the template.
	it("creates an operative from the captured template", function()
		creating_data, creating_manifest = curve_dataset(1500)
		local function per_character(id, name, suffix, body)
			creating_data[name .. "." .. id] = body
			creating_manifest.files[name .. "." .. id .. ".json"] = {
				kind = "http",
				request_path = character_path .. id .. suffix,
				envelope = { status = 200 },
			}
		end
		-- Story progress (issue #28): access lists in the record's shape, both operatives early in the player journey.
		do
			local km_station = { type = "mission", key = "km_station", campaign = "player-journey" }
			for _, id in ipairs({ character_id, other_id }) do
				per_character(id, "character_access", "/access", {
					access = {
						{ type = "campaign", key = "player-journey", completed = false, unlocked = true },
						{ type = "campaign", key = "spillway", completed = false, unlocked = true },
						{
							type = "mission",
							key = "km_station",
							campaign = "player-journey",
							completed = false,
							unlocked = true,
						},
						{
							type = "mission",
							key = "dm_stockpile",
							campaign = "player-journey",
							completed = false,
							unlocked = false,
							prerequisites = { km_station },
						},
						{ type = "hub_facility", key = "armoury", unlocked = false, prerequisites = { km_station } },
						-- Malformed prerequisites (a keyed object, a string) keep their entries locked.
						{
							type = "hub_facility",
							key = "barber",
							unlocked = false,
							prerequisites = { first = km_station },
						},
						{ type = "hub_facility", key = "contracts", unlocked = false, prerequisites = "km_station" },
						{
							type = "mission",
							key = "fm_cargo",
							campaign = "spillway",
							completed = false,
							unlocked = true,
						},
						{ type = "mission", key = "cm_habs", unlocked = true },
					},
					_links = { self = { href = "captured" } },
				})
			end
		end
		per_character(other_id, "character_difficulty", "/difficulty", {
			difficulty = {
				current = { challenge = 4, resistance = 4, name = "heresy" },
				next = { challenge = 5, resistance = 4, name = "damnation", progress = 0, target = 100, streak = 0 },
			},
		})
		per_character(other_id, "character_journey_skip", "/campaigns/player-journey/skip", { skippable = true })
		per_character(character_id, "character_journey_skip", "/campaigns/player-journey/skip", { skippable = false })
		-- The campaigns list (mission_board.lua:225-234): fm_cargo is a Spillway mission only with its circumstance.
		creating_data.campaigns = {
			campaigns = {
				{
					id = "player-journey",
					missions = {
						{ mission = "km_station", circumstance = { "player_journey_01" } },
						{ mission = "dm_stockpile", circumstance = { "player_journey_02" } },
					},
				},
				{ id = "spillway", missions = { { mission = "fm_cargo", circumstance = { "story_spillway_01" } } } },
			},
		}
		creating_manifest.files["campaigns.json"] =
			{ kind = "http", request_path = "/data/campaigns", envelope = { status = 200 } }
		creating_data.characters.characters[2].inventory.slot_insignia = "gear-5"
		-- The template operative is an Arbites, which shows the account owns the adamant DLC.
		creating_data.characters.characters[2].archetype = "adamant"
		local creating_items = creating_data.gear_page_b._embedded.items
		creating_items[#creating_items + 1] =
			{ uuid = "gear-5", slots = { "slot_insignia" }, masterDataInstance = { id = "insignia" } }
		local masters = creating_data.master_items_download
		masters.insignia = { slots = { "slot_insignia" } }
		masters.face = { slots = { "slot_body_face" }, always_owned = true }
		masters.ogryn_face = { slots = { "slot_body_face" }, always_owned = true, breeds = { "ogryn" } }
		masters.tattoo = { slots = { "slot_body_tattoo" } }
		masters.melee = { slots = { "slot_primary" }, weapon_template = "melee_template" }
		masters.ranged = { slots = { "slot_secondary" }, weapon_template = "ranged_template" }
		-- The game tables creation reads through require: archetypes.lua:6-24 (breed, name_limits.max_length,
		-- requires_dlc, companion_name_limits.max_length), weapon_unlock_settings.lua:14-31 ([archetype][level]
		-- master ids), weapon template base_stats.
		local game_tables = {
			["scripts/settings/archetype/archetypes"] = {
				veteran = { breed = "human", name_limits = { max_length = 6 } },
				broker = { breed = "human", name_limits = { max_length = 6 }, requires_dlc = "broker" },
				-- adamant_archetype.lua:26 breed, :41 requires_dlc, :96-99 name_limits, :100-104 companion_name_limits
				-- (53cc427f).
				adamant = {
					breed = "human",
					name_limits = { max_length = 18 },
					companion_name_limits = { max_length = 15 },
					requires_dlc = "adamant",
				},
				-- cryptic_archetype.lua:27 breed, :45 requires_dlc, :96-101 name_limits (7c172513).
				cryptic = { breed = "cryptic", name_limits = { max_length = 18 }, requires_dlc = "cryptic" },
			},
			["scripts/settings/weapon_unlock/weapon_unlock_settings"] = {
				veteran = { { "melee", "ranged" } },
				broker = { { "melee", "ranged" } },
				adamant = { { "melee", "ranged" } },
				cryptic = { { "melee", "ranged" } },
			},
			["scripts/settings/equipment/weapon_templates/weapon_templates"] = {
				melee_template = { base_stats = { a = {}, b = {}, c = {}, d = {} } },
				ranged_template = { base_stats = { x = {} } },
			},
		}
		issued = {}
		-- The game's ownership check (early.lua owns_dlc) owns adamant and cryptic, not broker.
		creation = Creation.new(function(path)
			return assert(game_tables[path], path)
		end, function()
			issued[#issued + 1] = string.format("00000000-0000-0000-0000-%012x", 0x100 + #issued)
			return issued[#issued]
		end, function(dlc_id)
			return dlc_id == "adamant" or dlc_id == "cryptic"
		end)
		add_tracks(creating_data, creating_manifest)
		creating_store = mock_store(true, creating_data, creation)
		creating = Router.new(creating_data, creating_manifest, Promise, log, caller_state, creating_store, creation)
		assert(creating)
		local function name_check(name, archetype)
			return creating:title_request("/data/characters/name/" .. name .. "/check?archetype=" .. archetype)
		end
		assert.is_true(name_check("Ab%20cd", "veteran").value.body.permitted == true, "valid name not permitted")
		assert.is_true(name_check("Abcdefg", "veteran").value.body.permitted == false, "overlong name permitted")
		rejected(name_check("Abc", "unknown"), "name check for an unknown archetype answered")
	end)

	local create
	-- The companion name check sends nameType=comp alone (profiles_service.lua:234-235) and is held to the
	-- largest companion name limit, in UTF-8 characters.
	it("checks a companion name with nameType=comp alone against the largest limit", function()
		local function companion_check(name)
			return creating:title_request("/data/characters/name/" .. name .. "/check?nameType=comp")
		end
		assert.is_true(
			companion_check(string.rep("%C3%84", 15)).value.body.permitted == true,
			"valid companion name not permitted"
		)
		assert.is_true(
			companion_check(string.rep("a", 16)).value.body.permitted == false,
			"overlong companion name permitted"
		)
		rejected(
			creating:title_request("/data/characters/name/Abc/check?nameType=comp&archetype=veteran"),
			"companion name check with an archetype answered"
		)
		rejected(creating:title_request("/data/characters/name/Abc/check?nameType=other"), "unknown name type answered")
		local function new_character(changes)
			local request = {
				id = "client-guid",
				archetype = "veteran",
				name = "Ab cd",
				gender = "male",
				selected_voice = "voice",
				character_height = 1,
				breed = "human",
				career = {},
				abilities = { combat_ability = "x" },
				lore = { backstory = { origin = "o" } },
				inventory = { slot_body_face = { id = "face" } },
			}
			for field, value in pairs(changes or {}) do
				request[field] = value
			end
			return { newCharacter = request }
		end
		local creations_path = "/data/" .. account_id .. "/characters"
		create = function(target, changes)
			return target:title_request(creations_path, { method = "POST", body = new_character(changes) })
		end
	end)

	local created_id
	-- Refusals commit nothing: unowned or unknown items, wrong slots or breeds, unowned DLC archetypes.
	it("commits nothing on refused creations", function()
		for message, changes in pairs({
			["unowned item"] = { inventory = { slot_body_tattoo = { id = "tattoo" } } },
			["unknown item"] = { inventory = { slot_body_face = { id = "missing" } } },
			["item in a foreign slot"] = { inventory = { slot_insignia = { id = "face" } } },
			["item of another breed"] = { inventory = { slot_body_face = { id = "ogryn_face" } } },
			["requested weapon"] = { inventory = { slot_primary = { id = "melee" } } },
			["unowned DLC archetype"] = { archetype = "broker" },
			["overlong name"] = { name = "Abcdefg" },
			["voice effects on a veteran"] = {
				voice_effects = { vox_effect_01 = 1, vox_effect_02 = 2, vox_effect_03 = 3 },
			},
			["voice effect out of range"] = {
				archetype = "cryptic",
				breed = "cryptic",
				voice_effects = { vox_effect_01 = 1, vox_effect_02 = 2, vox_effect_03 = 101 },
			},
			["unknown voice effect"] = {
				archetype = "cryptic",
				breed = "cryptic",
				voice_effects = { vox_effect_01 = 1, vox_effect_02 = 2, vox_effect_03 = 3, vox_effect_04 = 4 },
			},
			["companion on a non-companion archetype"] = { companion = { name = "Rex" } },
			["empty companion name"] = { archetype = "adamant", companion = { name = "" } },
			["overlong companion name"] = { archetype = "adamant", companion = { name = string.rep("a", 16) } },
			["extra companion field"] = { archetype = "adamant", companion = { name = "Rex", serial_number = 1 } },
		}) do
			rejected(create(creating, changes), "creation accepted: " .. message)
		end
		assert.is_true(creating_store.generation == 0, "refused creation committed")
		local made = create(creating)
		assert.is_true(made.state == "fulfilled" and made.value.status == 200, "valid creation refused")
		created_id = made.value.body.characterId
		local made_character = made.value.body.character
		assert.is_true(
			created_id ~= "client-guid"
				and made_character.id == created_id
				and made_character.name == "Ab cd"
				and made_character.vocation == nil
				and made_character.companion == nil,
			"creation response malformed"
		)
	end)

	-- A Skitarii keeps the voice effects the creator sent and gets the always-owned servo skull gear the
	-- creator stripped; the saved entry passes the save's check.
	it("keeps a cryptic operative's voice effects and fills its servo skull", function()
		local effects = { vox_effect_01 = 0, vox_effect_02 = 37.5, vox_effect_03 = 100 }
		local skull =
			"content/items/characters/companion/companion_servo_skull/gear_full/cryptic_servo_skull_scanning_var_01"
		local items = {}
		for master_id, master in pairs(creating_data.master_items_download) do
			items[master_id] = master
		end
		-- master_items_download at capture 119: one always-owned gear per companion archetype.
		local function companion_gear(archetype, breed, always_owned)
			return {
				slots = { "slot_companion_gear_full" },
				archetypes = { archetype },
				breeds = { breed },
				always_owned = always_owned,
			}
		end
		items[skull] = companion_gear("cryptic", "cryptic", true)
		items[skull:gsub("scanning", "deluxe")] = companion_gear("cryptic", "cryptic", false)
		items["content/items/characters/companion/companion_dog/gear_full/companion_dog_set_03_var_01"] =
			companion_gear("adamant", "human", true)
		local entry = assert(creation.build({
			archetype = "cryptic",
			name = "Skit",
			gender = "male",
			selected_voice = "voice",
			character_height = 1,
			breed = "cryptic",
			lore = { backstory = { origin = "o" } },
			inventory = {},
			voice_effects = effects,
		}, {
			catalogue = items,
			template = {},
			owned = function()
				return false
			end,
			taken = function()
				return false
			end,
		}))
		local kept = entry.character.voice_effects
		assert.is_true(
			kept ~= effects and kept.vox_effect_01 == 0 and kept.vox_effect_02 == 37.5 and kept.vox_effect_03 == 100,
			"voice effects not kept"
		)
		local gear = entry.gear[entry.character.inventory.slot_companion_gear_full]
		assert.is_true(gear ~= nil and gear.masterDataInstance.id == skull, "servo skull gear not filled")
		assert.is_true(Creation.check(entry.character.id, entry, items), "entry refused")
		entry.character.archetype = "veteran"
		assert.is_false(Creation.check(entry.character.id, entry, items), "voice effects accepted on a veteran")
	end)

	local listed
	local created_path
	local access_entry
	-- Served afterwards: the list, the gear page with starters and template cosmetics, and the journey GETs.
	it("serves a created operative's list entry, gear and journey GETs", function()
		listed = creating:title_request("/fixture/characters").value.body.characters
		assert.is_true(#listed == 3 and listed[3].id == created_id, "created operative not listed")
		local page_items = {}
		for _, entry in ipairs(creating:title_request(next_page).value.body._embedded.items) do
			page_items[entry.uuid] = entry
		end
		local primary = page_items[listed[3].inventory.slot_primary]
		local secondary = page_items[listed[3].inventory.slot_secondary]
		local insignia = page_items[listed[3].inventory.slot_insignia]
		local face = page_items[listed[3].inventory.slot_body_face]
		assert.is_true(
			primary
				and primary.characterId == created_id
				and primary.masterDataInstance.id == "melee"
				and #primary.masterDataInstance.overrides.base_stats == 4
				and primary.masterDataInstance.overrides.base_stats[1].value == 0.35
				and primary.masterDataInstance.overrides.itemLevel == 85,
			"melee starter not served"
		)
		assert.is_true(
			secondary
				and secondary.masterDataInstance.id == "ranged"
				and secondary.masterDataInstance.overrides.base_stats[1].value == 1.4,
			"ranged starter not served"
		)
		assert.is_true(
			insignia
				and insignia.masterDataInstance.id == "insignia"
				and insignia.characterId == nil
				and face
				and face.masterDataInstance.id == "face",
			"requested or template cosmetics not served"
		)
		created_path = character_path .. created_id
		access_entry = function(target, id, kind, key)
			for _, entry in ipairs(target:title_request(character_path .. id .. "/access").value.body.access) do
				if entry.type == kind and entry.key == key then
					return entry
				end
			end
		end
	end)

	-- A created operative starts the player journey at its first mission, as online before the hub's skip popup
	-- (mechanism_hub.lua:219-266), and its skip completes the journey. One created by FullSolo 0.4 or earlier
	-- has no saved journey entry and keeps the access of an operative created online with the journey skipped.
	it("starts a created operative at the journey's first mission and saves its journey skip", function()
		assert.is_true(
			creating:title_request(created_path .. "/access").value.body._links == nil
				and access_entry(creating, created_id, "mission", "km_station").unlocked == true
				and access_entry(creating, created_id, "mission", "km_station").completed == false
				and access_entry(creating, created_id, "mission", "dm_stockpile").unlocked == false
				and access_entry(creating, created_id, "hub_facility", "armoury").unlocked == false
				and access_entry(creating, created_id, "campaign", "player-journey").completed == false,
			"created operative not at the journey's first mission"
		)
		assert.is_true(
			creating:title_request(created_path .. "/difficulty").value.body.difficulty.current.challenge == 2
				and creating:title_request(created_path .. "/campaigns/player-journey/skip").value.body.skippable
					== true,
			"created journey GETs not served"
		)
		assert.is_true(
			#creating:title_request(created_path .. "/wallets").value.body.wallets == 0
				and #creating:title_request(created_path .. "/data/narrative").value.body.data == 0,
			"created defaults not served"
		)
		rejected(creating:title_request(created_path .. "/unknown"), "uncaptured created route served")
		local function skip()
			return creating:title_request(
				created_path .. "/campaigns/player-journey/skip",
				{ method = "POST", body = { player_journey_option_popup = true } }
			)
		end
		local saved_journey = creating_store.state.campaigns[created_id]
		creating_store.state.campaigns[created_id] = nil
		local before = creating_store.generation
		local earlier = skip()
		assert.is_true(
			earlier.state == "fulfilled"
				and earlier.value.status == 202
				and creating_store.generation == before
				and access_entry(creating, created_id, "campaign", "player-journey").completed == true
				and access_entry(creating, created_id, "hub_facility", "armoury").unlocked == true
				and access_entry(creating, created_id, "campaign", "spillway").completed == false,
			"earlier created operative lost its skipped journey"
		)
		creating_store.state.campaigns[created_id] = saved_journey
		local skipped = skip()
		assert.is_true(
			skipped.state == "fulfilled"
				and skipped.value.status == 202
				and access_entry(creating, created_id, "campaign", "player-journey").completed == true
				and access_entry(creating, created_id, "mission", "dm_stockpile").completed == true
				and access_entry(creating, created_id, "hub_facility", "armoury").unlocked == true
				and access_entry(creating, created_id, "mission", "fm_cargo").completed == false,
			"journey skip of a created operative not saved"
		)
	end)

	-- Playing it: selection, equip, talents, narrative events and leveling all save over the created entry.
	it("saves selection, equip, talents, narrative and leveling over a created operative", function()
		assert.is_true(
			creating.select_character(nil, created_id).state == "fulfilled",
			"created operative selection rejected"
		)
		assert.is_true(
			put(
				creating,
				created_path .. "/inventory/",
				{ { instanceId = listed[3].inventory.slot_primary, slotId = "slot_primary" } }
			).state == "fulfilled",
			"created gear equip rejected"
		)
		rejected(
			put(creating, created_path .. "/inventory/", { { instanceId = "gear-4", slotId = "slot_primary" } }),
			"other operative's gear equipped"
		)
		local created_fetch =
			creating:title_request(created_path .. "?includeInventoryDetails=true&includeProgressionDetails=true")
		assert.is_true(
			created_fetch.state == "fulfilled"
				and created_fetch.value.body.character.id == created_id
				and #created_fetch.value.body._embedded.items > 0
				and created_fetch.value.body._embedded.progression == nil,
			"created operative fetch not served"
		)
		assert.is_true(
			put(creating, created_path .. "/data/vocation", { data = { talents = "new-talents" } }).state == "fulfilled",
			"created talents rejected"
		)
		assert.is_true(
			put(creating, created_path .. "/data/narrative|events", { data = { level_unlock = "true" } }).state
				== "fulfilled",
			"created narrative event rejected"
		)
		assert.is_true(
			creating:title_request("/fixture/characters").value.body.characters[3].vocation.talents == "new-talents",
			"created talents not served"
		)
		assert.is_true(
			creating:title_request(created_path .. "/data/narrative|events").value.body.data[1].value.level_unlock
				== true,
			"created narrative event not served"
		)
	end)

	-- Mastery and penance state are account-level: the created operative's session gets the captured bodies.
	it("serves account-level mastery and penance state to a created operative", function()
		for name, path in pairs(track_paths) do
			local response = creating:title_request(path)
			assert.is_true(
				response.state == "fulfilled" and response.value.body.tag == name,
				"track entry not served to a created operative: " .. name
			)
		end
		reward(creating, 1)
		leveled(creating, created_id, 2, 2000, 1000, 1000, "created operative not leveled")
	end)

	-- Story progress (issue #28): a won story mission completes its unlocked entry, and what it gates unlocks.
	it("completes won story missions and unlocks what they gate", function()
		do
			local function story(target, outcome, mission_name, circumstance_name)
				target.mission_complete(
					{},
					outcome,
					1,
					{ plasteel = 0, diamantine = 0 },
					nil,
					{ mission_name = mission_name, circumstance_name = circumstance_name }
				)
			end
			story(creating, "won", "fm_cargo", "story_spillway_01")
			assert.is_true(
				access_entry(creating, created_id, "mission", "fm_cargo").completed == true
					and access_entry(creating, created_id, "campaign", "spillway").completed == true,
				"created operative's story mission not completed"
			)
			assert.is_true(
				creating.select_character(nil, character_id).state == "fulfilled",
				"captured operative selection rejected"
			)
			story(creating, "won", "dm_stockpile", "player_journey_02")
			story(creating, "lost", "km_station", "player_journey_01")
			story(creating, "won", "km_station", "default")
			assert.is_true(
				access_entry(creating, character_id, "mission", "dm_stockpile").completed == false
					and access_entry(creating, character_id, "mission", "km_station").completed == false
					and access_entry(creating, character_id, "hub_facility", "armoury").unlocked == false,
				"story mission completed while locked, lost or without its circumstance"
			)
			story(creating, "won", "km_station", "player_journey_01")
			assert.is_true(
				access_entry(creating, character_id, "mission", "km_station").completed == true
					and access_entry(creating, character_id, "hub_facility", "armoury").unlocked == true
					and access_entry(creating, character_id, "mission", "dm_stockpile").unlocked == true
					and access_entry(creating, character_id, "campaign", "player-journey").completed == false,
				"won journey mission did not open the armoury"
			)
			assert.is_true(
				access_entry(creating, character_id, "hub_facility", "barber").unlocked == false
					and access_entry(creating, character_id, "hub_facility", "contracts").unlocked == false,
				"entry with malformed prerequisites unlocked"
			)
			assert.is_true(
				has_log(
					"CAMPAIGN completed campaign=player-journey mission=km_station unlocked=mission:dm_stockpile,hub_facility:armoury"
				),
				"story completion not logged"
			)
			-- A captured operative's journey skip saves the whole journey as completed, only when its captured skip
			-- GET is skippable and the client's confirmation body comes with it (mission_board.lua:279-316).
			local function skip_post(id, body)
				return creating:title_request(
					character_path .. id .. "/campaigns/player-journey/skip",
					{ method = "POST", body = body }
				)
			end
			rejected(skip_post(other_id, nil), "journey skip without its confirmation accepted")
			rejected(
				skip_post(character_id, { player_journey_option_popup = true }),
				"journey skip of an unskippable operative accepted"
			)
			assert.is_true(
				access_entry(creating, other_id, "campaign", "player-journey").completed == false
					and access_entry(creating, character_id, "mission", "dm_stockpile").completed == false,
				"refused journey skip changed the save"
			)
			local captured_skip = skip_post(other_id, { player_journey_option_popup = true })
			assert.is_true(
				captured_skip.state == "fulfilled"
					and captured_skip.value.status == 202
					and access_entry(creating, other_id, "campaign", "player-journey").completed == true
					and access_entry(creating, other_id, "hub_facility", "armoury").unlocked == true,
				"journey skip of a captured operative not saved"
			)
			assert.is_true(
				creating.select_character(nil, created_id).state == "fulfilled",
				"created operative reselection rejected"
			)
		end
	end)

	local served_threat
	-- Threat levels (issue #29): a mission at the current level or above counts. A win adds the next level's
	-- gain, 5 while other_id has that level (Heresy) and 5 from the third win in a row; a loss ends the streak
	-- and takes 5; 100 unlocks the level.
	it("tracks threat level progress, streaks and unlocks", function()
		served_threat = function(target, id)
			local answer = target:title_request(character_path .. id .. "/difficulty").value.body.difficulty
			return answer.current.name
				.. " "
				.. answer.next.name
				.. " "
				.. answer.next.progress
				.. " "
				.. answer.next.streak
		end
		do
			local function play(outcome, challenge, resistance)
				creating.mission_complete(
					{},
					outcome,
					challenge,
					{ plasteel = 0, diamantine = 0 },
					nil,
					{ mission_name = "cm_habs", circumstance_name = "default", resistance = resistance }
				)
			end
			play("won", 3, 3)
			play("won", 2, 2)
			play("lost", 3, 3)
			play("won", 1, 1)
			assert.is_true(
				served_threat(creating, created_id) == "uprising malice 65 0",
				"threat progress wrong after wins, a loss and a win below the current level"
			)
			play("won", 3, 3)
			assert.is_true(
				served_threat(creating, created_id) == "malice heresy 0 1",
				"threat level not unlocked at the target"
			)
			play("won", 3, 3)
			play("won", 3, 3)
			assert.is_true(
				served_threat(creating, created_id) == "malice heresy 55 3"
					and served_threat(creating, other_id) == "heresy damnation 0 0",
				"threat streak bonus wrong or progress shared"
			)
			assert.is_true(
				has_log("THREAT current=malice next=heresy progress=55/100 streak=3"),
				"threat progress not logged"
			)
		end
	end)

	local arbites_id
	-- An Arbites keeps its companion's name; serial_number stays server-only.
	it("keeps an Arbites companion's name without its serial number", function()
		local arbites = create(creating, { archetype = "adamant", companion = { name = "Rex" } })
		assert.is_true(
			arbites.state == "fulfilled" and arbites.value.body.character.companion.name == "Rex",
			"Arbites creation refused"
		)
		arbites_id = arbites.value.body.characterId
		assert.is_true(
			Router.validate_state(creating_data, creating_store.state, creation),
			"created save refused on reload"
		)
	end)

	-- A fresh router over the saved state (a cold restart) still serves it.
	it("serves created operatives and their progress after a cold restart", function()
		local restarted_store = mock_store(true, creating_data, creation)
		restarted_store.state = Router.copy(creating_store.state)
		local restarted =
			Router.new(creating_data, creating_manifest, Promise, log, caller_state, restarted_store, creation)
		assert(restarted)
		local function listed_by_id(target, id)
			for _, entry in ipairs(target:title_request("/fixture/characters").value.body.characters) do
				if entry.id == id then
					return entry
				end
			end
		end
		assert.is_true(
			listed_by_id(restarted, created_id)
				and restarted:title_request("/fixture/account_core").value.body.data[1].value.selected_character
					== created_id,
			"created operative lost on restart"
		)
		local listed_arbites = listed_by_id(restarted, arbites_id)
		assert.is_true(
			listed_arbites and listed_arbites.companion.name == "Rex" and listed_arbites.companion.serial_number == nil,
			"created companion lost on restart"
		)
		assert.is_true(
			access_entry(restarted, character_id, "hub_facility", "armoury").unlocked == true
				and access_entry(restarted, created_id, "campaign", "spillway").completed == true,
			"story progress lost on restart"
		)
		assert.is_true(served_threat(restarted, created_id) == "malice heresy 55 3", "threat progress lost on restart")
	end)

	local tampered
	-- Tampered saves: foreign gear in a created inventory, a taken id, or no creation rules.
	it("refuses tampered saves", function()
		tampered = Router.copy(creating_store.state)
		tampered.created[created_id].character.inventory.slot_primary = "gear-1"
		assert.is_true(
			not Router.validate_state(creating_data, tampered, creation),
			"created inventory naming foreign gear accepted"
		)
		tampered = Router.copy(creating_store.state)
		tampered.created[other_id] = tampered.created[created_id]
		tampered.created[created_id] = nil
		assert.is_true(
			not Router.validate_state(creating_data, tampered, creation),
			"created operative reusing a captured id accepted"
		)
		tampered = Router.copy(creating_store.state)
		tampered.created[arbites_id].character.companion.serial_number = 7
		assert.is_true(
			not Router.validate_state(creating_data, tampered, creation),
			"created companion with extra fields accepted"
		)
		tampered = Router.copy(creating_store.state)
		tampered.campaigns[character_id]["player-journey"].km_station = "yes"
		assert.is_true(
			not Router.validate_state(creating_data, tampered, creation),
			"story progress of the wrong type accepted"
		)
	end)

	-- A mission a game-data re-sync dropped from the campaigns list keeps the save valid.
	it("accepts retired missions and refuses other invalid progress", function()
		tampered = Router.copy(creating_store.state)
		tampered.campaigns[character_id]["player-journey"].retired = true
		assert.is_true(
			Router.validate_state(creating_data, tampered, creation),
			"story progress for a retired mission refused"
		)
		tampered = Router.copy(creating_store.state)
		tampered.campaigns[foreign_id] = { spillway = { fm_cargo = true } }
		assert.is_true(
			not Router.validate_state(creating_data, tampered, creation),
			"story progress for an unknown operative accepted"
		)
		tampered = Router.copy(creating_store.state)
		tampered.difficulty[created_id].next.progress = 100
		assert.is_true(
			not Router.validate_state(creating_data, tampered, creation),
			"threat progress at its target accepted"
		)
		assert.is_true(
			not Router.validate_state(creating_data, creating_store.state),
			"created operatives accepted without creation rules"
		)
	end)

	-- characterSlots caps the operatives (main_menu_view.lua:452-456).
	it("caps creation at characterSlots", function()
		creating_data.account.characterSlots = 3
		rejected(create(creating), "creation beyond characterSlots accepted")
	end)

	local delete_operative
	local listed_ids
	-- The main menu's deletion (characters.lua:163-169): a created operative leaves the save with its gear.
	it("deletes a created operative with its gear", function()
		delete_operative = function(target, id)
			return target:title_request(character_path .. id, { method = "DELETE" })
		end
		listed_ids = function(target)
			local ids = {}
			for _, entry in ipairs(target:title_request("/fixture/characters").value.body.characters) do
				ids[entry.id] = entry
			end
			return ids
		end
		local arbites_gear = listed_ids(creating)[arbites_id].inventory
		local deleted = delete_operative(creating, arbites_id)
		assert.is_true(
			deleted.state == "fulfilled" and deleted.value.status == 200,
			"created operative's deletion refused"
		)
		assert.is_true(has_log("DELETE operative index=4 saved state=StateTitle"), "deletion not logged")
		local ids = listed_ids(creating)
		assert.is_true(
			not ids[arbites_id] and ids[created_id] ~= nil and ids[other_id] ~= nil,
			"deleted operative still listed"
		)
		local page = {}
		for _, entry in ipairs(creating:title_request(next_page).value.body._embedded.items) do
			page[entry.uuid] = true
		end
		for slot, uuid in pairs(arbites_gear) do
			assert.is_true(not page[uuid], "deleted operative's gear still served: " .. slot)
		end
		assert.is_true(
			creating_store.state.created[arbites_id] == nil
				and Router.validate_state(creating_data, creating_store.state, creation),
			"save after deleting a created operative refused on reload"
		)
	end)

	-- A captured operative joins `deleted`: every answer leaves it out, requests naming it are denied, its
	-- slot is free and the selection falls back to the first listed operative.
	it("hides a deleted captured operative everywhere and frees its slot", function()
		local other_path = character_path .. other_id
		assert.is_true(creating.select_character(nil, other_id).state == "fulfilled", "selection refused")
		assert.is_true(creating_store.state.campaigns[other_id] ~= nil, "fixture lacks saved progress")
		-- A saved delta on the operative's own gear (a removed skin) goes with it.
		creating_store.state.weapon_skins = { ["gear-4"] = "" }
		rejected(create(creating), "creation accepted without a free slot")
		local deleted = delete_operative(creating, other_id)
		assert.is_true(
			deleted.state == "fulfilled" and deleted.value.status == 200,
			"captured operative's deletion refused"
		)
		local state = creating_store.state
		assert.is_true(
			state.deleted[other_id] == true
				and state.campaigns[other_id] == nil
				and state.selected_character == nil
				and state.weapon_skins == nil,
			"deletion did not drop the operative's saved entries"
		)
		assert.is_true(not listed_ids(creating)[other_id], "deleted captured operative still listed")
		for _, entry in ipairs(creating:title_request("/fixture/progression").value.body.progressionInfo) do
			assert.is_true(entry.id ~= other_id, "deleted operative's progression served")
		end
		assert.is_true(
			creating:title_request("/fixture/account_core").value.body.data[1].value.selected_character == character_id,
			"selection did not fall back to the first listed operative"
		)
		local page = {}
		for _, entry in ipairs(creating:title_request(next_page).value.body._embedded.items) do
			page[entry.uuid] = true
		end
		assert.is_true(
			not page["gear-4"] and page["gear-5"],
			"deleted operative's own gear served or account gear lost"
		)
		for _, path in ipairs({
			other_path .. "/access",
			storefront_path("credits_store_zealot", other_id),
			other_path .. "/narrative",
			other_path .. "/difficulty",
			other_path .. "?includeInventoryDetails=true&includeProgressionDetails=true",
			other_path .. "/contracts/current?createIfMissing=false",
		}) do
			rejected(creating:title_request(path), "request naming a deleted operative served: " .. path)
		end
		rejected(put(creating, other_path .. "/data/vocation", { data = { talents = "x" } }), "deleted talents saved")
		rejected(creating.select_character(nil, other_id), "deleted operative selected")
		rejected(
			creating:title_request(
				other_path .. "/campaigns/player-journey/skip",
				{ method = "POST", body = { player_journey_option_popup = true } }
			),
			"deleted operative's journey skipped"
		)
		rejected(delete_operative(creating, other_id), "deleted operative deleted again")
		local made = create(creating)
		assert.is_true(made.state == "fulfilled", "freed slot not available for creation")
		assert.is_true(
			Router.validate_state(creating_data, creating_store.state, creation),
			"save after deleting a captured operative refused on reload"
		)
		local restarted_store = mock_store(true, creating_data, creation)
		restarted_store.state = Router.copy(creating_store.state)
		local restarted =
			Router.new(creating_data, creating_manifest, Promise, log, caller_state, restarted_store, creation)
		assert(restarted)
		assert.is_true(not listed_ids(restarted)[other_id], "deleted operative listed after a restart")
		-- A created operative's template insignia has no characterId; while another operative wears it the
		-- created operative's deletion is refused.
		local insignia = listed[3].inventory.slot_insignia
		assert.is_true(
			put(
				restarted,
				character_path .. character_id .. "/inventory/",
				{ { instanceId = insignia, slotId = "slot_insignia" } }
			).state == "fulfilled",
			"template insignia not equipped"
		)
		rejected(delete_operative(restarted, created_id), "deletion taking another operative's worn gear accepted")
		assert.is_true(
			has_log(
				"REQUEST DELETE /data/<id>/characters/<id> denied (gear equipped by another operative) state=StateTitle"
			),
			"worn gear refusal not logged"
		)
		-- With the dataset's selected operative deleted too, the selection falls back to the first listed one.
		assert.is_true(delete_operative(restarted, character_id).state == "fulfilled", "second deletion refused")
		assert.is_true(
			restarted:title_request("/fixture/account_core").value.body.data[1].value.selected_character == created_id,
			"selection did not fall back past deleted captured operatives"
		)
		for _, entry in ipairs(restarted:title_request("/fixture/progression").value.body.progressionInfo) do
			assert.is_true(entry.id ~= character_id, "deleted operative's captured progression served")
		end
	end)

	-- Unknown, foreign or non-operative ids are denied and change nothing; tampered deletions are refused.
	it("denies deleting unknown operatives and refuses tampered deletions", function()
		local before = creating_store.generation
		rejected(delete_operative(creating, foreign_id), "foreign operative deleted")
		rejected(delete_operative(creating, account_id), "account deleted as an operative")
		rejected(
			creating:title_request(character_path .. character_id .. "/x", { method = "DELETE" }),
			"operative subpath deleted"
		)
		assert.is_true(creating_store.generation == before, "denied deletion committed")
		assert.is_true(listed_ids(creating)[character_id] ~= nil, "denied deletion hid an operative")
		for message, change in pairs({
			["foreign id"] = function(state)
				state.deleted[foreign_id] = true
			end,
			["created id"] = function(state)
				state.deleted[created_id] = true
			end,
			["non-true value"] = function(state)
				state.deleted[other_id] = 1
			end,
			["deleted selection"] = function(state)
				state.selected_character = other_id
			end,
		}) do
			local tampered_state = Router.copy(creating_store.state)
			change(tampered_state)
			assert.is_true(
				not Router.validate_state(creating_data, tampered_state, creation),
				"tampered deletion accepted: " .. message
			)
		end
	end)

	-- Without a new operative, creation goes on without template cosmetics.
	it("creates without template cosmetics when no new operative was captured", function()
		do
			local untemplated_data = Router.copy(creating_data)
			local fresh = Router.copy(untemplated_data.progression.progressionInfo[1])
			fresh.id, fresh.currentLevel, fresh.currentXp, fresh.currentXpInLevel, fresh.neededXpForNextLevel =
				other_id, 1, 0, 0, 1000
			untemplated_data.progression.progressionInfo[2] = fresh
			local untemplated = Router.new(
				untemplated_data,
				creating_manifest,
				Promise,
				log,
				caller_state,
				mock_store(true, untemplated_data, creation),
				creation
			)
			assert(untemplated)
			local made_without = create(untemplated)
			assert.is_true(
				made_without.state == "fulfilled" and made_without.value.body.character.inventory.slot_insignia == nil,
				"creation without a new operative refused or given template cosmetics"
			)
		end
	end)

	-- Without any captured access list, creation stays denied.
	it("denies creation without a captured access list", function()
		local templateless = Router.new(
			curve_data,
			curve_manifest,
			Promise,
			log,
			caller_state,
			mock_store(true, curve_data, creation),
			creation
		)
		assert(templateless)
		rejected(create(templateless), "creation without a captured access list accepted")
		for _, line in ipairs(logs) do
			for _, id in ipairs(issued) do
				assert.is_true(not line:find(id, 1, true), "created id leaked into log")
			end
		end
		fixture.ids_unlogged()
	end)
end)

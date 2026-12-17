-- Run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/offline_router_spec.lua.
-- Only synthetic data. No account exports or original transport are opened.
describe("offline router", function()
	dofile("tests/dml.lua")
	local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
	local Creation = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/creation.lua")
	-- Verified Promise constructors and settled fields: Darktide ba6c148f,
	-- scripts/foundation/utilities/promise.lua:66-72,480-494. No invented engine methods.
	local Promise = {
		resolved = function(value)
			return { state = "fulfilled", value = value }
		end,
		rejected = function(value)
			return { state = "rejected", value = value }
		end,
	}
	local account_id = "00000000-0000-0000-0000-000000000001"
	local character_id = "00000000-0000-0000-0000-000000000002"
	local other_id = "00000000-0000-0000-0000-000000000003"
	local foreign_id = "00000000-0000-0000-0000-000000000099"
	local character_path = "/data/" .. account_id .. "/characters/"
	local function wallets_path(id)
		return "/data/" .. account_id .. "/wallets?characterId=" .. id .. "&types=a"
	end
	local account_path = "/data/" .. account_id .. "/account"
	local catalogue = "https://catalogue.example/items/versions/v/catalogue.json?a=1&b=2"
	local first_page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
	local next_page = first_page .. "&cursor=next"
	local data, manifest =
		{}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
	for _, name in ipairs(Router.required) do
		data[name] = {}
		manifest.files[name .. ".json"] = {
			kind = "http",
			request_path = "/fixture/" .. name,
			envelope = { status = 200, response_time = 0.125 },
		}
	end
	manifest.files["authentication.json"] = { kind = "promise" }
	manifest.files["selected_character.json"] = { kind = "promise" }
	data.authentication = { sub = account_id, account_name = "synthetic", vivox_token = "<redacted>" }
	data.selected_character = character_id
	data.account = { sub = account_id, characterSlots = 5, rename = { forced = false } }
	data.account_core = {
		data = {
			{
				typePath = { "core" },
				value = {
					selected_character = character_id,
					has_created_first_character = true,
					has_completed_onboarding = true,
				},
			},
		},
	}
	data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
	data.account_migrations = { status = { hasPending = false, isBlocking = false } }
	data.characters = {
		characters = {
			{
				id = character_id,
				archetype = "veteran",
				inventory = { slot_primary = "gear-1" },
				vocation = { talents = "packed-talents" },
				name = "synthetic",
				gender = "male",
				selected_voice = "voice",
				character_height = 1,
				lore = {},
				narrative = {},
			},
			{
				id = other_id,
				archetype = "zealot",
				inventory = { slot_primary = "gear-2" },
				vocation = { talents = "other-talents" },
				name = "second",
				gender = "female",
				selected_voice = "voice",
				character_height = 1,
				lore = {},
				narrative = {},
			},
		},
	}
	data.progression = {
		progressionInfo = {
			{
				id = character_id,
				type = "character",
				currentLevel = 30,
				talentPoints = 30,
				expertisePoints = 0,
				currentXp = 100,
				currentXpInLevel = 0,
			},
			{
				id = other_id,
				type = "character",
				currentLevel = 5,
				talentPoints = 5,
				expertisePoints = 0,
				currentXp = 7,
			},
		},
	}
	data.master_items_metadata = { playerItems = { href = catalogue, version = "v" } }
	data.master_items_download = { weapon = { name = "weapon", item_type = "WEAPON", slots = { "slot_primary" } } }
	data.game_settings = { properties = {} }
	data.version_status = { allowed = true }
	data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
	data.crafting_mastery_settings = { extractMastery = {} }
	data.stats = { stats = {}, commendations = {} }
	data.commendations = { commendations = {} }
	-- Per-operative entries: <entry>.<id>.json, keyed by the id their captured request names.
	local function per_operative(name, id, path, body)
		data[name .. "." .. id] = body
		manifest.files[name .. "." .. id .. ".json"] =
			{ kind = "http", request_path = path, envelope = { status = 200 } }
	end
	-- Narrative entries as captured: characters.lua:186-196 keys data[] by typePath[2].
	per_operative(
		"character_narrative",
		character_id,
		character_path .. character_id .. "/narrative",
		{ tag = "first", data = { { typePath = { "narrative", "events" }, value = { event_old = true } } } }
	)
	per_operative(
		"character_narrative",
		other_id,
		character_path .. other_id .. "/narrative",
		{ tag = "other", data = {} }
	)
	-- Wallet bodies as wallet.lua:14-27 reads them. Synthetic split: plasteel sits in the first
	-- operative's wallet, so the reward must pick each currency's captured owner.
	per_operative("character_wallets", character_id, wallets_path(character_id), {
		tag = "first",
		wallets = {
			{ balance = { type = "plasteel", amount = 10 }, lastTransactionId = 3, owner = character_id },
		},
	})
	data.account_wallets = {
		wallets = {
			{ balance = { type = "credits", amount = 1000 }, lastTransactionId = 7, owner = account_id },
			{ balance = { type = "diamantine", amount = 50 }, lastTransactionId = 2, owner = account_id },
			{ balance = { type = "coins", amount = 5 }, owner = account_id },
		},
	}
	manifest.files["account_wallets.json"] =
		{ kind = "http", request_path = account_path .. "/wallets", envelope = { status = 200 } }
	data.gear_page_a = {
		_embedded = {
			items = {
				{ uuid = "gear-1", slots = { "slot_primary" }, masterDataInstance = { id = "weapon" } },
				{ uuid = "gear-3", slots = { "slot_secondary" }, masterDataInstance = { id = "weapon" } },
			},
		},
		_links = { next = { href = next_page } },
	}
	data.gear_page_b = {
		_embedded = {
			items = {
				{ uuid = "gear-2", slots = { "slot_primary" }, masterDataInstance = { id = "weapon" } },
				{
					uuid = "gear-4",
					slots = { "slot_primary" },
					characterId = other_id,
					masterDataInstance = { id = "weapon" },
				},
			},
		},
		_links = {},
	}
	manifest.files["gear_page_a.json"] = { kind = "http", request_path = first_page, envelope = { status = 200 } }
	manifest.files["gear_page_b.json"] = { kind = "http", request_path = next_page, envelope = { status = 200 } }
	manifest.files["account.json"].request_path = account_path
	manifest.files["master_items_download.json"].request_path = catalogue
	manifest.files["stats.json"].request_path = account_path .. "/commendations?includeStats=true&includeAll=false"
	manifest.files["commendations.json"].request_path = account_path
		.. "/commendations?includeStats=false&includeAll=true"
	-- Storefronts as store.lua:185-204 fetches them; offers shaped as offer.lua:6-11,54-75 reads them.
	local function offer(offer_id, gear_id, master_id, amount)
		return {
			offerId = offer_id,
			state = "active",
			sku = { id = "sku" },
			entitlement = { id = "entitlement" },
			description = {
				gearId = gear_id,
				id = master_id,
				type = "weapon",
				rotation = "day",
				properties = {},
				overrides = { rarity = 3, traits = {}, perks = {} },
			},
			price = { id = "price-" .. offer_id, amount = { type = "credits", amount = amount }, priority = 1 },
		}
	end
	local function storefront_path(name, id)
		return "/store/storefront/" .. name .. "?personal=true&characterId=" .. id .. "&accountId=" .. account_id
	end
	local function storefront(name, id, personal)
		per_operative(
			"storefront_" .. name,
			id,
			storefront_path(name, id),
			{ name = name, catalog = { id = "catalog-" .. name }, personal = personal, public = {} }
		)
	end
	storefront("credits_store_veteran", character_id, {
		offer("offer-1", "gear-new", "weapon", 500),
		offer("offer-dear", "gear-dear", "weapon", 100000),
		offer("offer-random", "gear-random", "random-item", 10),
	})
	storefront("credits_store_zealot", other_id, { offer("offer-other", "gear-other", "weapon", 10) })
	storefront(
		"credits_store_bespoke_weapons_veteran",
		character_id,
		{ offer("offer-bespoke", "gear-bespoke", "weapon", 10) }
	)
	local purchase_path = "/store/" .. account_id .. "/wallets/" .. account_id .. "/purchases"
	local function buy(target, store_name, offer_id, latest, owner, path)
		return target:title_request(path or purchase_path, {
			method = "POST",
			body = {
				storeName = store_name,
				catalogId = "catalog-" .. store_name,
				offerId = offer_id,
				characterId = owner or character_id,
				latestTransactionId = latest,
				ownedSkus = {},
			},
		})
	end
	local logs = {}
	local function log(message)
		logs[#logs + 1] = message
	end
	local function caller_state()
		return "StateTitle", "synthetic.lua:1"
	end

	local router
	local original_calls
	-- Mock store honouring the save.lua contract: commit mutates a deep copy, validates it with the
	-- router's validate_state, and only then replaces state and generation. `fail` forces a write failure.
	local function mock_store(enabled, source, creation)
		local store = { enabled = enabled, generation = 0, state = {}, fail = false }
		function store:commit(mutate)
			if not self.enabled then
				return false, "save disabled"
			end
			local draft = Router.copy(self.state)
			mutate(draft)
			local ok, problem = Router.validate_state(source or data, draft, creation)
			if not ok then
				return false, "invalid state: " .. problem
			end
			if self.fail then
				log("SAVE write failed (synthetic)")
				return false, "write failed"
			end
			self.state, self.generation = draft, self.generation + 1
			log("SAVE wrote generation=" .. self.generation)
			return true
		end
		return store
	end

	it("constructs a router from a valid synthetic dataset", function()
		router = Router.new(data, manifest, Promise, log, caller_state, mock_store(false))
		assert.is_true(router ~= nil, "valid synthetic dataset refused")
		assert(router)
		original_calls = 0
	end)

	local original_transport
	local backend
	local rejected
	local first
	-- Verified transport wrapper methods: backend_manager.lua:369-433,458-483.
	it("serves only captured GETs, exactly, without shared tables", function()
		original_transport = function()
			original_calls = original_calls + 1
			return Promise.resolved({ body = { official = true } })
		end
		backend = { title_request = original_transport, url_request = original_transport }
		Router.install(backend, router)
		rejected = function(result, message)
			assert.is_true(result and result.state == "rejected", message)
		end
		rejected(backend:title_request("/unknown"), "unknown GET escaped boundary")
		for _, method in ipairs({ "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "CONNECT", "TRACE", "get", "" }) do
			rejected(
				backend:title_request(account_path, { method = method }),
				"non-GET title request accepted: " .. method
			)
			rejected(backend:url_request(catalogue, { method = method }), "non-GET URL request accepted: " .. method)
		end
		rejected(backend:title_request(account_path, { method = false }), "invalid false method accepted")
		rejected(backend:url_request(catalogue, { method = false }), "invalid false URL method accepted")
		first = backend:title_request(account_path)
		local second = backend:title_request(account_path, { method = "GET" })
		assert.is_true(
			first.state == "fulfilled" and first.value.status == 200 and first.value.response_time == 0.125,
			"native value envelope not preserved"
		)
		assert.is_true(
			first.value.body.characterSlots == 5 and first.value.headers == nil,
			"body or header exclusion broken"
		)
		assert.is_true(first.value ~= second.value and first.value.body ~= second.value.body, "response tables shared")
		first.value.body.rename.forced = true
		assert.is_true(
			second.value.body.rename.forced == false and data.account.rename.forced == false,
			"nested response mutation leaked"
		)
		rejected(backend:title_request("/data/" .. foreign_id .. "/account"), "unknown account id accepted")
		rejected(backend:title_request(character_path .. foreign_id .. "/narrative"), "unknown character id accepted")
		rejected(backend:title_request(wallets_path(foreign_id)), "unknown characterId query accepted")
		rejected(backend:title_request(account_path .. "?extra=1"), "uncaptured query collapsed")
		assert.is_true(
			backend:title_request(account_path .. "/commendations?includeAll=false&includeStats=true").state
				== "fulfilled",
			"query ordering changed route"
		)
		rejected(
			backend:title_request(account_path .. "/commendations?includeStats=true&includeAll=true"),
			"query distinction lost"
		)
		assert.is_true(backend:title_request(next_page).state == "fulfilled", "captured pagination missing")
		rejected(backend:title_request(first_page .. "&cursor=unknown"), "unknown pagination accepted")
		assert.is_true(backend:url_request(catalogue).state == "fulfilled", "exact catalogue URL rejected")
		rejected(
			backend:url_request((catalogue:gsub("catalogue.example", "official.example"))),
			"other URL host accepted"
		)
		rejected(backend:url_request((catalogue:gsub("catalogue.json", "other.json"))), "other catalogue path accepted")
		rejected(
			backend:url_request((catalogue:gsub("a=1&b=2", "b=2&a=1"))),
			"URL allowlist was normalized instead of exact"
		)
		rejected(backend:title_request(catalogue), "URL escaped into title transport")
		local character_response = backend:title_request("/fixture/characters")
		assert.is_true(
			#character_response.value.body.characters == 2
				and character_response.value.body.characters[1].id == character_id
				and character_response.value.body.characters[2].id == other_id,
			"captured operatives not all served"
		)
		assert.is_true(
			router.authentication().sub == account_id and router.authentication().vivox_token == nil,
			"auth identity or credential exclusion broken"
		)
	end)

	local wallets
	local core_selection
	-- Per-operative routes serve only the named operative's entry and never fall back to another one.
	it("serves per-operative routes only for the named operative", function()
		local narrative = backend:title_request(character_path .. character_id .. "/narrative")
		assert.is_true(
			narrative.state == "fulfilled" and narrative.value.body.tag == "first",
			"selected narrative not served"
		)
		narrative = backend:title_request(character_path .. other_id .. "/narrative")
		assert.is_true(
			narrative.state == "fulfilled" and narrative.value.body.tag == "other",
			"second narrative not served"
		)
		wallets = backend:title_request("/data/" .. account_id .. "/wallets?types=a&characterId=" .. character_id)
		assert.is_true(
			wallets.state == "fulfilled" and wallets.value.body.tag == "first",
			"characterId query route not served"
		)
		rejected(backend:title_request(wallets_path(other_id)), "operative without entry got another operative's data")
		rejected(
			backend:title_request(character_path .. character_id .. "/narrative?characterId=" .. other_id),
			"conflicting operative ids accepted"
		)
		core_selection = function()
			local core = backend:title_request("/fixture/account_core")
			return core.state == "fulfilled" and core.value.body.data[1].value.selected_character
		end
	end)

	-- account.lua:38-46,108-145: selection is a PUT resolving nil; get_selected_character reads core.
	it("resolves operative selection locally and reports it through core", function()
		local selection = router.select_character(nil, character_id)
		assert.is_true(
			selection.state == "fulfilled" and selection.value == nil,
			"unchanged operative selection rejected"
		)
		assert.is_truthy(
			logs[#logs]:find("SELECT operative resolved locally (unchanged)", 1, true),
			"unchanged selection not logged"
		)
		selection = router.select_character(nil, other_id)
		assert.is_true(
			selection.state == "fulfilled" and selection.value == nil,
			"second captured operative selection rejected"
		)
		assert.is_truthy(
			logs[#logs]:find("SELECT operative resolved locally (changed)", 1, true),
			"changed selection not logged"
		)
		assert.is_true(core_selection() == other_id, "account/data/core does not report the new selection")
		assert.is_true(
			data.account_core.data[1].value.selected_character == character_id,
			"selection mutated the dataset"
		)
		rejected(router.select_character(nil, foreign_id), "foreign operative selection accepted")
		assert.is_true(core_selection() == other_id, "denied selection changed the selection")
	end)

	local put
	local inventory_path
	local vocation_path
	local events_path
	local stories_path
	-- A disabled store (no marker) keeps every write denied; only the selection lives in memory.
	it("denies every write while the store is disabled", function()
		put = function(target, path, body)
			return target:title_request(path, { method = "PUT", body = body })
		end
		inventory_path = character_path .. character_id .. "/inventory/"
		vocation_path = character_path .. character_id .. "/data/vocation"
		events_path = character_path .. character_id .. "/data/narrative|events"
		stories_path = character_path .. character_id .. "/data/narrative|stories"
		rejected(
			put(backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } }),
			"disabled store accepted equip"
		)
		rejected(put(backend, vocation_path, { data = { talents = "new" } }), "disabled store accepted talents")
		rejected(put(backend, events_path, { data = { event_new = "true" } }), "disabled store accepted narrative")
		local reward_logs = #logs
		router.mission_complete({}, "won", 3, { plasteel = 1, diamantine = 1 })
		assert.is_true(
			logs[#logs] == "REWARD skipped (save disabled)" and #logs == reward_logs + 1,
			"disabled store reward not skipped"
		)
		rejected(buy(backend, "credits_store_veteran", "offer-1", 7), "disabled store accepted a purchase")
		assert.is_true(
			logs[#logs] == "REQUEST POST /store/<id>/wallets/<id>/purchases denied (save disabled) state=StateTitle",
			"disabled store purchase not logged"
		)
	end)

	local store
	local notices
	local saving
	local saved_backend
	local served
	local served_operative
	-- Enabled store: each listed write goes through commit and shows in served reads.
	it("commits writes through the enabled store and keeps state on failed commits", function()
		store = mock_store(true)
		notices = {}
		saving = Router.new(data, manifest, Promise, log, caller_state, store, nil, nil, nil, function(text)
			notices[#notices + 1] = text
		end)
		assert(saving)
		saved_backend = {}
		Router.install(saved_backend, saving)
		served = function(path)
			local response = saved_backend:title_request(path)
			assert.is_true(response.state == "fulfilled", "served read rejected")
			return response.value.body
		end
		local function served_selection()
			return served("/fixture/account_core").data[1].value.selected_character
		end
		served_operative = function(index)
			return served("/fixture/characters").characters[index]
		end
		assert.is_true(
			saving.select_character(nil, other_id).state == "fulfilled"
				and store.state.selected_character == other_id
				and store.generation == 1,
			"selection not committed"
		)
		assert.is_true(served_selection() == other_id, "saved selection not served")
		assert.is_true(logs[#logs] == "SERVE core selected_index=2", "served selection not logged by index")
		store.fail = true
		rejected(saving.select_character(nil, character_id), "failed selection commit resolved the promise")
		assert.is_true(
			served_selection() == other_id and store.generation == 1,
			"failed commit changed the served selection"
		)
		rejected(
			put(saved_backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } }),
			"failed equip commit resolved the promise"
		)
		assert.is_true(
			served_operative(1).inventory.slot_primary == "gear-1",
			"failed equip changed the served inventory"
		)
		assert.is_true(
			#notices == 2 and notices[2] == "FullSolo could not write the local save; the change was not kept",
			"failed writes not shown in game"
		)
		store.fail = false
		assert.is_true(saving.select_character(nil, character_id).state == "fulfilled", "reselection rejected")
	end)

	local generation
	-- characters.lua:32-55: equip by instanceId; masterId and unknown or unfitting gear are denied.
	it("equips by instanceId and denies masterId, unknown and unfitting gear", function()
		local equipped = put(saved_backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } })
		assert.is_true(
			equipped.state == "fulfilled" and served_operative(1).inventory.slot_primary == "gear-2",
			"equip not served"
		)
		assert.is_true(data.characters.characters[1].inventory.slot_primary == "gear-1", "equip mutated the dataset")
		generation = store.generation
		rejected(
			put(saved_backend, inventory_path, { { masterId = "weapon", slotId = "slot_primary" } }),
			"masterId equip accepted"
		)
		rejected(
			put(saved_backend, inventory_path, { { instanceId = "gear-unknown", slotId = "slot_primary" } }),
			"unknown gear equip accepted"
		)
		rejected(
			put(saved_backend, inventory_path, { { instanceId = "gear-3", slotId = "slot_primary" } }),
			"gear equipped in a slot it does not fit"
		)
		rejected(
			put(saved_backend, inventory_path, { { instanceId = "gear-4", slotId = "slot_primary" } }),
			"another operative's gear equipped"
		)
		rejected(
			put(saved_backend, inventory_path, { { instanceId = "gear-1", slotId = "slot_unknown" } }),
			"unknown slot equipped"
		)
		rejected(
			put(
				saved_backend,
				character_path .. foreign_id .. "/inventory/",
				{ { instanceId = "gear-1", slotId = "slot_primary" } }
			),
			"foreign operative equip accepted"
		)
		assert.is_true(
			store.generation == generation and served_operative(1).inventory.slot_primary == "gear-2",
			"denied equip changed the save"
		)
	end)

	-- An item goes into an empty slot it fits: a created operative's curio and clothing slots start empty.
	it("equips an item into an empty slot it fits", function()
		assert.is_true(
			put(saved_backend, inventory_path, { { instanceId = "gear-3", slotId = "slot_secondary" } }).state
					== "fulfilled"
				and served_operative(1).inventory.slot_secondary == "gear-3",
			"equip into an empty slot refused"
		)
	end)

	-- characters.lua:57-67: the inventory empties a slot with one DELETE per slot, as when a cosmetic is removed.
	it("empties a filled slot over the captured one and fills it again on the next equip", function()
		local slot_path = inventory_path .. "slot_primary"
		assert.is_true(
			saved_backend:title_request(slot_path, { method = "DELETE" }).state == "fulfilled"
				and served_operative(1).inventory.slot_primary == nil,
			"the emptied slot is still served, or the captured item came back"
		)
		generation = store.generation
		rejected(saved_backend:title_request(slot_path, { method = "DELETE" }), "an empty slot emptied")
		rejected(
			saved_backend:title_request(
				character_path .. foreign_id .. "/inventory/slot_primary",
				{ method = "DELETE" }
			),
			"a foreign operative's slot emptied"
		)
		assert.is_true(store.generation == generation, "a denied unequip changed the save")
		assert.is_true(
			put(saved_backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } }).state
					== "fulfilled"
				and served_operative(1).inventory.slot_primary == "gear-2",
			"the emptied slot was not equipped again"
		)
	end)

	-- characters.lua:147-151: the profile synchronizer's fetch after an equip gets the saved loadout,
	-- whichever order pairs() gave its parameters.
	it("serves the saved loadout to the profile fetch after an equip", function()
		local fetched = saved_backend:title_request(
			character_path .. character_id .. "?includeProgressionDetails=true&includeInventoryDetails=true"
		)
		local fetched_items = {}
		for _, item in ipairs(fetched.state == "fulfilled" and fetched.value.body._embedded.items or {}) do
			fetched_items[item.uuid] = item
		end
		assert.is_true(
			fetched.state == "fulfilled"
				and fetched.value.body.character.inventory.slot_primary == "gear-2"
				and fetched_items["gear-2"]
				and fetched_items["gear-2"].masterDataInstance.id == "weapon"
				and fetched_items["gear-3"]
				and fetched.value.body._embedded.progression.currentLevel == 30,
			"operative fetch after equip not served"
		)
		rejected(
			saved_backend:title_request(
				character_path .. foreign_id .. "?includeInventoryDetails=true&includeProgressionDetails=true"
			),
			"foreign operative fetch served"
		)
		rejected(
			saved_backend:title_request(character_path .. character_id .. "?includeInventoryDetails=true"),
			"partial operative fetch served"
		)
	end)

	-- characters.lua:171-176: talents round-trip as opaque packed strings.
	it("round-trips talents as opaque packed strings", function()
		assert.is_true(
			put(saved_backend, vocation_path, { data = { talents = "new-talents", expertise = "new-expertise" } }).state
				== "fulfilled",
			"talents write rejected"
		)
		assert.is_true(
			served_operative(1).vocation.talents == "new-talents"
				and served_operative(1).vocation.expertise == "new-expertise"
				and served_operative(2).vocation.talents == "other-talents",
			"talents not served"
		)
		rejected(put(saved_backend, vocation_path, { data = { talents = 5 } }), "non-string talents accepted")
		rejected(put(saved_backend, vocation_path, { data = { points = "x" } }), "unknown vocation field accepted")
	end)

	-- characters.lua:205-217: narrative events and stories merge into the served narrative.
	it("merges narrative events and stories into the served narrative", function()
		assert.is_true(
			put(saved_backend, events_path, { data = { event_new = "true" } }).state == "fulfilled",
			"narrative event rejected"
		)
		assert.is_true(
			put(saved_backend, stories_path, { data = { story_new = 3 } }).state == "fulfilled",
			"narrative story rejected"
		)
		rejected(
			put(saved_backend, events_path, { data = { event_bad = "maybe" } }),
			"invalid narrative event accepted"
		)
		local narrative_body = served(character_path .. character_id .. "/narrative")
		assert.is_true(
			narrative_body.data[1].value.event_old == true
				and narrative_body.data[1].value.event_new == true
				and narrative_body.data[2].typePath[2] == "stories"
				and narrative_body.data[2].value.story_new == 3,
			"saved narrative not merged"
		)
		assert.is_true(
			data["character_narrative." .. character_id].data[2] == nil,
			"narrative merge mutated the dataset"
		)
	end)

	-- Every other write stays denied.
	it("denies every other write", function()
		generation = store.generation
		rejected(
			put(saved_backend, account_path .. "/data/core", { data = { selected_character = other_id } }),
			"core PUT accepted"
		)
		rejected(
			saved_backend:title_request(vocation_path, { method = "POST", body = { data = { talents = "x" } } }),
			"POST accepted"
		)
		rejected(
			put(saved_backend, character_path .. character_id .. "/data/statistics", { data = { kills = 1 } }),
			"unlisted character data accepted"
		)
		rejected(saved_backend:url_request(catalogue, { method = "PUT", body = {} }), "URL write accepted")
		assert.is_true(store.generation == generation, "denied write changed the save")
	end)

	-- state_title.lua:235-237,294-296,342-344 (53cc427f) accept through account.lua:108-117 PUT .../account/data/legal
	-- {data={<field>=count}}; account.lua:131-145 reads the merged entry back. Kept in the save, over the capture.
	it("saves legal acceptance over the captured entry", function()
		do
			local legal_url = "/fixture/account_legal"
			local function served_legal()
				return served(legal_url).data[1].value
			end
			assert.is_true(served_legal().eula == nil, "EULA accepted before the player accepted it")
			assert.is_true(
				put(saved_backend, legal_url, { data = { eula = 1 } }).state == "fulfilled"
					and store.state.legal.eula == 1,
				"EULA acceptance not saved"
			)
			assert.is_true(
				served_legal().eula == 1 and served_legal().privacy_policy == 1,
				"saved EULA not merged into the captured entry"
			)
			assert.is_true(data.account_legal.data[1].value.eula == nil, "EULA acceptance mutated the dataset")
			assert.is_true(
				put(saved_backend, legal_url, { data = { cross_play_support = 1 } }).state == "fulfilled"
					and served_legal().eula == 1
					and served_legal().cross_play_support == 1,
				"second acceptance dropped the first"
			)
			generation = store.generation
			for _, body in ipairs({
				{ data = { eula = 0 } },
				{ data = { eula = "1" } },
				{ data = { eula = 1.5 } },
				{ data = {} },
				{ data = { rename = 1 } },
				{ data = { eula = 1 }, extra = true },
				{ eula = 1 },
				"eula",
			}) do
				rejected(put(saved_backend, legal_url, body), "invalid legal acceptance accepted")
			end
			rejected(
				saved_backend:title_request(legal_url, { method = "POST", body = { data = { eula = 1 } } }),
				"legal POST accepted"
			)
			assert.is_true(store.generation == generation, "invalid legal acceptance changed the save")
			assert.is_true(
				not Router.validate_state(data, { legal = { eula = -1 } })
					and not Router.validate_state(data, { legal = {} })
					and not Router.validate_state(data, { legal = { other = 1 } })
					and Router.validate_state(data, { legal = { eula = 2 } }),
				"saved legal acceptance not validated"
			)
			-- After a restart the saved acceptance is still served, so the popup does not return.
			local reloaded_store = mock_store(true)
			reloaded_store.state = Router.copy(store.state)
			local reloaded_backend = {}
			Router.install(reloaded_backend, Router.new(data, manifest, Promise, log, caller_state, reloaded_store))
			local reloaded_legal = reloaded_backend:title_request(legal_url)
			assert.is_true(
				reloaded_legal.state == "fulfilled" and reloaded_legal.value.body.data[1].value.eula == 1,
				"saved EULA acceptance not served after a reload"
			)
			-- A disabled store keeps the legal write denied.
			rejected(put(backend, legal_url, { data = { eula = 1 } }), "disabled store accepted the EULA")
			assert.is_true(backend:title_request(legal_url).value.body.data[1].value.eula == nil, "denied EULA served")
		end
	end)

	local has_log
	local mission
	local wallet
	-- Reward hook: FullSolo amounts once per mission; nothing on a loss.
	it("rewards a won mission once and nothing on a loss", function()
		has_log = function(line)
			for _, entry in ipairs(logs) do
				if entry == line then
					return true
				end
			end
			return false
		end
		mission = {}
		saving.mission_complete(mission, "won", 3, { plasteel = 25, diamantine = 10 })
		assert.is_true(
			has_log("REWARD won challenge=3 credits=+7440 xp=+3100 plasteel=+25 diamantine=+10"),
			"reward not logged"
		)
		local shown = #notices
		assert.is_true(
			notices[shown] == "FullSolo saved the mission reward: +3100 XP, +7440 credits, +25 plasteel, +10 diamantine",
			"reward not shown in game"
		)
		wallet = function(body, currency)
			for _, entry in ipairs(body.wallets) do
				if entry.balance.type == currency then
					return entry
				end
			end
		end
		local function rewarded_state(credits, diamantine, plasteel, xp, message)
			local account_wallets = served(account_path .. "/wallets")
			local operative_wallets = served(wallets_path(character_id))
			local progression = served("/fixture/progression").progressionInfo[1]
			assert.is_true(
				wallet(account_wallets, "credits").balance.amount == credits
					and wallet(account_wallets, "diamantine").balance.amount == diamantine
					and wallet(operative_wallets, "plasteel").balance.amount == plasteel
					and progression.currentXp == xp
					and progression.currentXpInLevel == xp - 100,
				message
			)
		end
		rewarded_state(8440, 60, 35, 3200, "won mission not credited")
		assert.is_true(
			wallet(served(account_path .. "/wallets"), "credits").lastTransactionId == 8
				and wallet(served(account_path .. "/wallets"), "coins").lastTransactionId == nil,
			"transaction ids not advanced"
		)
		assert.is_true(
			store.state.mission_seq == 1 and served("/fixture/progression").progressionInfo[2].currentXp == 7,
			"reward not applied once to the selected operative"
		)
		saving.mission_complete(mission, "won", 3, { plasteel = 25, diamantine = 10 })
		rewarded_state(8440, 60, 35, 3200, "same mission rewarded twice")
		saving.mission_complete({}, "lost", 3, nil)
		rewarded_state(8440, 60, 35, 3200, "lost mission rewarded")
		store.fail = true
		saving.mission_complete({}, "won", 1, { plasteel = 0, diamantine = 0 })
		assert.is_true(logs[#logs] == "REWARD failed (save write failed)", "failed reward not logged")
		assert.is_true(
			#notices == shown + 1 and notices[#notices] == "FullSolo could not save the mission reward",
			"repeated, lost or failed mission shown wrongly in game"
		)
		rewarded_state(8440, 60, 35, 3200, "failed reward commit changed the save")
		store.fail = false
		saving.mission_complete({}, "won", 9, { plasteel = 0, diamantine = 0 })
		assert.is_true(
			has_log("REWARD won challenge=9 credits=+19950 xp=+5450 plasteel=+0 diamantine=+0"),
			"challenge not clamped"
		)
		rewarded_state(28390, 60, 35, 8650, "second mission not credited")
		assert.is_true(store.state.mission_seq == 2, "mission sequence not advanced")
	end)

	-- Vendor purchases: pre-rolled personal offers only, debited from the account wallet.
	it("sells pre-rolled personal offers from the account wallet", function()
		local function credits_state()
			local credits = wallet(served(account_path .. "/wallets"), "credits")
			return credits.balance.amount, credits.lastTransactionId
		end
		local function served_gear(uuid)
			for _, item in ipairs(served(next_page)._embedded.items) do
				if item.uuid == uuid then
					return item
				end
			end
		end
		local function served_offer(offer_id)
			for _, entry in ipairs(served(storefront_path("credits_store_veteran", character_id)).personal) do
				if entry.offerId == offer_id then
					return entry
				end
			end
		end
		local function unchanged(amount, transaction, generation_before, state, message)
			local served_amount, served_transaction = credits_state()
			assert.is_true(
				served_amount == amount
					and served_transaction == transaction
					and store.generation == generation_before
					and served_offer("offer-1").state == state
					and (served_gear("gear-new") ~= nil) == (state == "owned"),
				message
			)
		end
		generation = store.generation
		store.fail = true
		rejected(
			buy(saved_backend, "credits_store_veteran", "offer-1", 9),
			"failed purchase commit resolved the promise"
		)
		unchanged(28390, 9, generation, "active", "failed purchase commit changed the served state")
		store.fail = false
		rejected(buy(saved_backend, "credits_store_veteran", "offer-1", 8), "stale transaction id accepted")
		assert.is_truthy(logs[#logs]:find("denied (stale transaction)", 1, true), "stale transaction reason not logged")
		unchanged(28390, 9, generation, "active", "stale purchase changed the served state")
		local bought = buy(saved_backend, "credits_store_veteran", "offer-1", 9)
		local result = bought.state == "fulfilled" and bought.value.body
		local item = result and result.items[1]
		assert.is_true(
			result
				and result.amount.amount == 500
				and result.amount.type == "credits"
				and result.offer.state == "owned"
				and #result.items == 1
				and item.gearId == "gear-new"
				and item.uuid == "gear-new"
				and item.characterId == character_id
				and item.slots[1] == "slot_primary"
				and item.masterDataInstance.id == "weapon"
				and item.masterDataInstance.overrides.rarity == 3,
			"purchase response not as offer.lua reads it"
		)
		assert.is_true(
			logs[#logs] == "REQUEST POST /store/<id>/wallets/<id>/purchases saved state=StateTitle",
			"purchase not logged"
		)
		unchanged(27890, 10, generation + 1, "owned", "purchase not served")
		local added = served_gear("gear-new")
		assert.is_true(
			added
				and added.characterId == character_id
				and added.masterDataInstance.id == "weapon"
				and added.slots[1] == "slot_primary",
			"purchased gear served without its fields"
		)
		assert.is_true(
			data["storefront_credits_store_veteran." .. character_id].personal[1].state == "active"
				and #data.gear_page_b._embedded.items == 2,
			"purchase mutated the dataset"
		)
		generation = store.generation
		for _, case in ipairs({
			{ "already purchased", { "credits_store_veteran", "offer-1", 10 } },
			{ "insufficient balance", { "credits_store_veteran", "offer-dear", 10 } },
			{ "offer not sold locally", { "credits_store_veteran", "offer-random", 10 } },
			{ "unknown offer", { "credits_store_veteran", "offer-unknown", 10 } },
			{ "uncaptured store", { "credits_store_ogryn", "offer-1", 10 } },
			{ "uncaptured store", { "credits_store_zealot", "offer-other", 10 } },
			{ "uncaptured store", { "credits_store_veteran", "offer-1", 10, other_id } },
			{ "unknown operative", { "credits_store_veteran", "offer-1", 10, foreign_id } },
			{ "store not sold locally", { "credits_store_bespoke_weapons_veteran", "offer-bespoke", 10 } },
		}) do
			local reason, args = case[1], case[2]
			rejected(buy(saved_backend, args[1], args[2], args[3], args[4]), "purchase accepted: " .. reason)
			assert.is_true(
				logs[#logs]
					== "REQUEST POST /store/<id>/wallets/<id>/purchases denied (" .. reason .. ") state=StateTitle",
				"purchase denial not logged: " .. reason
			)
			unchanged(27890, 10, generation, "owned", "denied purchase changed the served state: " .. reason)
		end
		rejected(
			saved_backend:title_request(purchase_path, {
				method = "POST",
				body = {
					storeName = "credits_store_veteran",
					catalogId = "catalog-credits_store_veteran",
					priceId = "price-offer-dear",
					characterId = character_id,
					latestTransactionId = 10,
				},
			}),
			"public offer purchase accepted"
		)
		rejected(
			buy(
				saved_backend,
				"credits_store_veteran",
				"offer-dear",
				10,
				nil,
				"/store/" .. account_id .. "/wallets/" .. character_id .. "/purchases"
			),
			"operative wallet purchase accepted"
		)
		unchanged(27890, 10, generation, "owned", "denied purchase changed the served state")
		assert.is_true(
			put(saved_backend, inventory_path, { { instanceId = "gear-new", slotId = "slot_primary" } }).state
					== "fulfilled"
				and served_operative(1).inventory.slot_primary == "gear-new",
			"purchased gear not equippable"
		)
	end)

	-- validate_state guards the save file itself.
	it("guards the save file with validate_state", function()
		assert.is_true(Router.validate_state(data, store.state), "committed state invalid")
		for _, bad in ipairs({
			{ selected_character = foreign_id },
			{ characters = { [character_id] = { inventory = { slot_primary = "gear-unknown" } } } },
			{ characters = { [foreign_id] = { vocation = { talents = "x" } } } },
			{ characters = { [character_id] = { vocation = { talents = 1 } } } },
			{ wallets = { [account_id] = { credits = { amount = -1 } } } },
			{ wallets = { [account_id] = { credits = { amount = 1.5 } } } },
			{ wallets = { [account_id] = { marks = { amount = 1 } } } },
			{ wallets = { [foreign_id] = { credits = { amount = 1 } } } },
			{ unknown = true },
			{
				purchased_offers = { ["offer-1"] = true },
				gear_added = {
					["gear-random"] = {
						characterId = character_id,
						slots = { "slot_primary" },
						masterDataInstance = { id = "weapon", overrides = {} },
					},
				},
			},
			{ purchased_offers = { ["offer-1"] = "yes" } },
			{ characters = { [character_id] = { inventory = { slot_primary = "gear-new" } } } },
			{
				gear_added = {
					["gear-new"] = {
						characterId = character_id,
						slots = { "slot_primary" },
						masterDataInstance = { id = "weapon", overrides = {} },
					},
				},
			},
			{
				purchased_offers = { ["offer-1"] = true },
				gear_added = {
					["gear-1"] = {
						characterId = character_id,
						slots = { "slot_primary" },
						masterDataInstance = { id = "weapon", overrides = {} },
					},
				},
			},
			{
				purchased_offers = { ["offer-1"] = true },
				gear_added = {
					["gear-new"] = {
						characterId = other_id,
						slots = { "slot_primary" },
						masterDataInstance = { id = "weapon", overrides = {} },
					},
				},
			},
		}) do
			assert.is_true(not Router.validate_state(data, bad), "invalid saved state accepted")
		end
	end)

	local rotated
	-- Re-sync (tools/resync.py): the stores come from a newer rotation. marks_store offer ids recur
	-- across rotations with new gear, so offer-1 returns with other gear; the save's purchase is history.
	it("keeps purchases from an earlier rotation as history after a re-sync", function()
		rotated = Router.copy(data)
		rotated["storefront_credits_store_veteran." .. character_id].personal = {
			offer("offer-1", "gear-next", "weapon", 500),
			offer("offer-random", "gear-random", "random-item", 10),
		}
		assert.is_true(
			Router.validate_state(rotated, store.state),
			"save with a purchase from an earlier rotation refused"
		)
		local rotated_store = mock_store(true, rotated)
		rotated_store.state = Router.copy(store.state)
		local rotated_router = Router.new(rotated, manifest, Promise, log, caller_state, rotated_store)
		assert(rotated_router)
		local rotated_backend = {}
		Router.install(rotated_backend, rotated_router)
		local function rotated_served(path)
			return rotated_backend:title_request(path).value.body
		end
		local function rotated_gear(uuid)
			for _, entry in ipairs(rotated_served(next_page)._embedded.items) do
				if entry.uuid == uuid then
					return entry
				end
			end
		end
		local rotated_offer = rotated_served(storefront_path("credits_store_veteran", character_id)).personal[1]
		assert.is_true(
			rotated_gear("gear-new")
				and rotated_gear("gear-new").masterDataInstance.id == "weapon"
				and rotated_served("/fixture/characters").characters[1].inventory.slot_primary == "gear-new",
			"historic purchased gear not served"
		)
		assert.is_true(rotated_offer.state == "active", "new offer reusing a purchased offer id shown as owned")
		local rebought = buy(rotated_backend, "credits_store_veteran", "offer-1", 10)
		assert.is_true(
			rebought.state == "fulfilled"
				and rebought.value.body.items[1].uuid == "gear-next"
				and rotated_store.state.gear_added["gear-new"]
				and rotated_store.state.gear_added["gear-next"]
				and rotated_served(storefront_path("credits_store_veteran", character_id)).personal[1].state
					== "owned",
			"new offer reusing a purchased offer id not sold"
		)
		local logged = #logs
		rejected(buy(rotated_backend, "credits_store_veteran", "offer-1", 11), "new rotation offer bought twice")
		assert.is_truthy(
			logs[logged + 1] and logs[logged + 1]:find("denied (already purchased)", 1, true),
			"second purchase not refused as already purchased"
		)
	end)

	-- A historic item keeps the shape a purchase wrote: known operative, slots. Its master may be one a later
	-- catalogue lacks (issue #4, below).
	it("keeps the purchase shape of a historic item", function()
		for _, tamper in ipairs({
			function(entry)
				entry.characterId = foreign_id
			end,
			function(entry)
				entry.characterId = nil
			end,
			function(entry)
				entry.slots = { 1 }
			end,
			function(entry)
				entry.masterDataInstance.extra = true
			end,
		}) do
			local tampered = Router.copy(store.state)
			tamper(tampered.gear_added["gear-new"])
			assert.is_true(not Router.validate_state(rotated, tampered), "tampered historic gear accepted")
		end
	end)

	-- Gear of a current offer still needs that offer's purchase, sellable or not.
	it("requires the offer's purchase for gear of a current offer", function()
		for _, uuid in ipairs({ "gear-next", "gear-random" }) do
			local unbought = Router.copy(store.state)
			unbought.purchased_offers = nil
			unbought.gear_added[uuid] = Router.copy(unbought.gear_added["gear-new"])
			assert.is_true(not Router.validate_state(rotated, unbought), "unpurchased current offer gear accepted")
		end
	end)

	-- An unsellable offer's id in purchased_offers is history too: without its gear it owns nothing.
	it("treats an unsellable offer id in purchased_offers as history", function()
		local random_purchase = Router.copy(store.state)
		random_purchase.purchased_offers["offer-random"] = true
		assert.is_true(Router.validate_state(data, random_purchase), "purchased id of an unsellable offer refused")
	end)

	-- Issue #4: a game patch removes an item that captured gear, an equipped captured slot and saved purchased
	-- gear use. The save stays valid and unchanged, startup succeeds, the item is reported once, the gear is not
	-- served, and a catalogue holding the item again serves it again.
	it("hides gear whose item a game patch removed and serves it again once restored", function()
		do
			local function same(a, b)
				if type(a) ~= "table" or type(b) ~= "table" then
					return a == b
				end
				for key, value in pairs(a) do
					if not same(value, b[key]) then
						return false
					end
				end
				for key in pairs(b) do
					if a[key] == nil then
						return false
					end
				end
				return true
			end
			local patched = Router.copy(rotated)
			patched.master_items_download.weapon = nil
			patched.master_items_download.kept = { name = "kept", item_type = "WEAPON", slots = { "slot_secondary" } }
			patched.gear_page_a._embedded.items[2].masterDataInstance.id = "kept"
			local saved_before = Router.copy(store.state)
			assert.is_truthy(saved_before.gear_added["gear-new"], "issue #4 fixture changed")
			assert.is_true(Router.validate(patched, manifest), "dataset whose catalogue lacks an equipped item refused")
			assert.is_true(
				Router.validate_state(patched, saved_before),
				"save holding gear whose item the catalogue lacks refused"
			)
			local patched_store = mock_store(true, patched)
			patched_store.state = Router.copy(saved_before)
			local logs_before = #logs
			local patched_router = Router.new(patched, manifest, Promise, log, caller_state, patched_store)
			assert.is_true(patched_router ~= nil, "startup refused for a catalogue lacking an item")
			assert(patched_router)
			local reports = {}
			for index = logs_before + 1, #logs do
				if logs[index]:find("GEAR unavailable", 1, true) then
					reports[#reports + 1] = logs[index]
				end
			end
			assert.is_true(
				#reports == 1
					and reports[1]
						== "GEAR unavailable master=weapon items=4 (catalogue lacks it; kept in the save, not served)",
				"missing item not reported once with its gear count"
			)
			local patched_backend = {}
			Router.install(patched_backend, patched_router)
			local function page_uuids(target, path)
				local uuids = {}
				for _, gear in ipairs(target:title_request(path).value.body._embedded.items) do
					uuids[gear.uuid] = true
				end
				return uuids
			end
			local function fetched_uuids(target)
				local response = target:title_request(
					character_path .. character_id .. "?includeInventoryDetails=true&includeProgressionDetails=true"
				)
				local uuids = {}
				for _, gear in ipairs(response.value.body._embedded.items) do
					uuids[gear.uuid] = true
				end
				return uuids, response.value.body.character.inventory
			end
			local first_uuids, last_uuids =
				page_uuids(patched_backend, first_page), page_uuids(patched_backend, next_page)
			assert.is_true(
				first_uuids["gear-3"]
					and not first_uuids["gear-1"]
					and not last_uuids["gear-2"]
					and not last_uuids["gear-4"]
					and not last_uuids["gear-new"],
				"gear whose item the catalogue lacks served in the gear pages"
			)
			local patched_characters = patched_backend:title_request("/fixture/characters").value.body.characters
			assert.is_true(
				patched_characters[1].inventory.slot_primary == "gear-new"
					and patched_characters[1].inventory.slot_secondary == "gear-3"
					and patched_characters[2].inventory.slot_primary == "gear-2",
				"equipped slots of gear whose item the catalogue lacks changed"
			)
			-- The mission host's fetch lacks the gear, so the client takes the slot's fallback (profile_utils.lua:118-126).
			local fetched_gear, fetched_inventory = fetched_uuids(patched_backend)
			assert.is_true(
				fetched_gear["gear-3"] and not fetched_gear["gear-new"] and fetched_inventory.slot_primary == "gear-new",
				"operative fetch served gear whose item the catalogue lacks"
			)
			rejected(
				put(patched_backend, inventory_path, { { instanceId = "gear-1", slotId = "slot_primary" } }),
				"gear whose item the catalogue lacks equipped"
			)
			assert.is_true(
				patched_store.generation == 0 and same(patched_store.state, saved_before),
				"missing item changed the save"
			)
			local restored = Router.copy(patched)
			restored.master_items_download.weapon = Router.copy(data.master_items_download.weapon)
			local restored_store = mock_store(true, restored)
			restored_store.state = Router.copy(saved_before)
			logs_before = #logs
			local restored_router = Router.new(restored, manifest, Promise, log, caller_state, restored_store)
			assert(restored_router)
			for index = logs_before + 1, #logs do
				assert.is_true(
					not logs[index]:find("GEAR unavailable", 1, true),
					"restored item still reported missing"
				)
			end
			local restored_backend = {}
			Router.install(restored_backend, restored_router)
			first_uuids, last_uuids = page_uuids(restored_backend, first_page), page_uuids(restored_backend, next_page)
			fetched_gear = fetched_uuids(restored_backend)
			assert.is_true(
				first_uuids["gear-1"]
					and last_uuids["gear-2"]
					and last_uuids["gear-4"]
					and last_uuids["gear-new"]
					and fetched_gear["gear-new"],
				"gear not served again once the catalogue holds its item"
			)
		end
	end)

	-- A foreign entity URL present in a manifest must still fail, not become a wildcard identity.
	it("rejects a foreign entity URL present in the manifest", function()
		local foreign_manifest = Router.copy(manifest)
		foreign_manifest.files["account.json"].request_path = "/data/" .. foreign_id .. "/account"
		local foreign_router = Router.new(data, foreign_manifest, Promise, log, caller_state, mock_store(false))
		assert(foreign_router)
		rejected(
			foreign_router:title_request(foreign_manifest.files["account.json"].request_path),
			"foreign manifest entity accepted"
		)
	end)

	local missing
	it("refuses damaged or missing required data", function()
		for _, damaged in ipairs({ "<redacted>", "<opaque len=132>", "<cycle>" }) do
			local broken = Router.copy(data)
			broken.characters.characters[1].vocation.talents = damaged
			local valid = Router.validate(broken, manifest)
			assert.is_true(not valid, "required damaged talents accepted: " .. damaged)
			assert.is_true(
				Router.new(broken, manifest, Promise, log, caller_state) == nil,
				"damaged data constructed a router"
			)
		end
		missing = Router.copy(data)
		missing.authentication.sub = nil
		assert.is_true(not Router.validate(missing, manifest), "missing required identity accepted")
		missing = Router.copy(data)
		missing.characters.characters[1].vocation.talents = nil
		assert.is_true(not Router.validate(missing, manifest), "missing required talents accepted")
		missing = Router.copy(data)
		missing.gear_page_b = nil
		assert.is_true(not Router.validate(missing, manifest), "missing pagination page accepted")
		missing = Router.copy(data)
		missing.account_legal.data[1].value.privacy_policy = nil
		assert.is_true(not Router.validate(missing, manifest), "missing legal privacy_policy accepted")
	end)

	-- Every captured operative must pass the selected operative's checks.
	it("holds every captured operative to the selected operative's checks", function()
		missing = Router.copy(data)
		missing.characters.characters[2].archetype = nil
		assert.is_true(not Router.validate(missing, manifest), "malformed second operative accepted")
		assert.is_true(
			Router.new(missing, manifest, Promise, log, caller_state) == nil,
			"malformed second operative constructed a router"
		)
		missing = Router.copy(data)
		missing.characters.characters[2].vocation.talents = "<opaque len=99>"
		assert.is_true(not Router.validate(missing, manifest), "damaged second operative talents accepted")
		missing = Router.copy(data)
		missing.gear_page_b._embedded.items = {}
		assert.is_true(not Router.validate(missing, manifest), "second operative missing gear accepted")
		missing = Router.copy(data)
		missing["character_narrative." .. character_id] = nil
		assert.is_true(not Router.validate(missing, manifest), "missing selected narrative accepted")
		missing = Router.copy(data)
		missing["character_narrative." .. other_id] = nil
		assert.is_true(Router.validate(missing, manifest), "optional second narrative required")
		local keyed_manifest = Router.copy(manifest)
		keyed_manifest.files["character_narrative." .. other_id .. ".json"].request_path = character_path
			.. character_id
			.. "/narrative"
		assert.is_true(
			not Router.validate(data, keyed_manifest),
			"per-operative entry keyed to another operative accepted"
		)
		missing = Router.copy(data)
		missing["character_wallets." .. foreign_id] = { wallets = {} }
		keyed_manifest = Router.copy(manifest)
		keyed_manifest.files["character_wallets." .. foreign_id .. ".json"] = {
			kind = "http",
			request_path = wallets_path(foreign_id),
			envelope = { status = 200 },
		}
		assert.is_true(
			not Router.validate(missing, keyed_manifest),
			"per-operative entry of an uncaptured operative accepted"
		)
		keyed_manifest = Router.copy(manifest)
		keyed_manifest.files["account.json"].request_path = account_path .. "?characterId=" .. other_id
		assert.is_true(not Router.validate(data, keyed_manifest), "unkeyed entry naming an operative accepted")
		local damaged = Router.copy(data)
		damaged.authentication.sub = "<redacted>"
		damaged.characters.characters[1].vocation.talents = "<opaque len=132>"
		damaged.master_items_download.weapon.name = "<redacted>"
		local valid, issues = Router.validate(damaged, manifest)
		local reported = table.concat(issues, "\n")
		assert.is_truthy(
			not valid
				and reported:find("authentication/sub redacted", 1, true)
				and reported:find("characters/selected/vocation/talents opaque", 1, true)
				and reported:find("master_items_download/weapon/name redacted", 1, true),
			"validation did not collect all damaged fields in one pass"
		)
	end)

	local track_id
	local uncaptured_track
	local trackstate_path
	local track_paths
	local add_tracks
	local reader
	local loaded, loaded_manifest
	local journey
	local campaigns
	-- Player-journey GETs (mission_board.lua:225-292,336-386; characters.lua:382 builds narrative|events
	-- via make_account_title_request). Loaded through Router.load; each serves its own operative only.
	it("serves player-journey GETs per operative", function()
		local journey_data, journey_manifest = Router.copy(data), Router.copy(manifest)
		local journey_suffixes = {
			character_difficulty = "/difficulty",
			character_access = "/access",
			character_journey_skip = "/campaigns/player-journey/skip",
			character_narrative_events = "/data/narrative|events",
		}
		for name, suffix in pairs(journey_suffixes) do
			journey_data[name .. "." .. character_id] = { tag = name, data = {} }
			journey_manifest.files[name .. "." .. character_id .. ".json"] = {
				kind = "http",
				request_path = character_path .. character_id .. suffix,
				envelope = { status = 200 },
			}
		end
		journey_data.campaigns = { campaigns = { "synthetic" } }
		journey_manifest.files["campaigns.json"] =
			{ kind = "http", request_path = "/data/campaigns", envelope = { status = 200 } }
		journey_data.currencies = { currencies = { { name = "marks", cap = 1 } } }
		journey_manifest.files["currencies.json"] =
			{ kind = "http", request_path = "/store/currencies", envelope = { status = 200 } }
		-- Weapon mastery and penance tracks (tracks.lua:18-52,98-104): account-level GETs whose paths name
		-- track ids, which are neither the account nor an operative.
		track_id = "3333cccc-3333-3333-3333-333333333333"
		uncaptured_track = "4444dddd-4444-4444-4444-444444444444"
		trackstate_path = "/data/" .. account_id .. "/trackstate"
		track_paths = {
			mastery_tracks = "/tracks/category/mastery",
			track_states = trackstate_path,
			["track_" .. track_id] = "/tracks/" .. track_id,
			["track_state_" .. track_id] = trackstate_path .. "/" .. track_id .. "?errorOnEmpty=false",
		}
		add_tracks = function(source, source_manifest)
			for name, path in pairs(track_paths) do
				source[name] = { tag = name }
				source_manifest.files[name .. ".json"] =
					{ kind = "http", request_path = path, envelope = { status = 200 } }
			end
		end
		add_tracks(journey_data, journey_manifest)
		reader = function(source, source_manifest)
			return function(filename)
				if filename == "manifest.json" then
					return source_manifest
				end
				return source[(filename:gsub("%.json$", ""))]
			end
		end
		loaded, loaded_manifest = Router.load(reader(journey_data, journey_manifest))
		journey = Router.new(loaded, loaded_manifest, Promise, log, caller_state, mock_store(false))
		assert.is_true(journey ~= nil, "dataset with journey entries refused")
		assert(journey)
		for name, suffix in pairs(journey_suffixes) do
			local response = journey:title_request(character_path .. character_id .. suffix)
			assert.is_true(
				response.state == "fulfilled" and response.value.body.tag == name,
				"journey entry not served: " .. name
			)
			rejected(
				journey:title_request(character_path .. other_id .. suffix),
				"journey entry served another operative: " .. name
			)
			rejected(
				backend:title_request(character_path .. character_id .. suffix),
				"journey entry served without capture: " .. name
			)
		end
		campaigns = journey:title_request("/data/campaigns")
		assert.is_true(
			campaigns.state == "fulfilled" and campaigns.value.body.campaigns[1] == "synthetic",
			"captured campaigns not served"
		)
	end)

	-- A contract reroll fails when the wallet caps cannot be fetched (run 21f).
	it("serves captured currencies and track entries and nothing uncaptured", function()
		local currencies = journey:title_request("/store/currencies")
		assert.is_true(
			currencies.state == "fulfilled" and currencies.value.body.currencies[1].name == "marks",
			"captured currencies not served"
		)
		for name, path in pairs(track_paths) do
			assert.is_true(loaded[name] and loaded[name].tag == name, "track entry not loaded: " .. name)
			local response = journey:title_request(path)
			assert.is_true(
				response.state == "fulfilled" and response.value.body.tag == name,
				"track entry not served: " .. name
			)
			rejected(backend:title_request(path), "track entry served without capture: " .. name)
		end
		rejected(journey:title_request("/tracks/" .. uncaptured_track), "uncaptured track served")
		rejected(
			journey:title_request(trackstate_path .. "/" .. uncaptured_track .. "?errorOnEmpty=false"),
			"uncaptured track state served"
		)
		rejected(
			journey:title_request("/data/" .. account_id .. "/tracks/" .. track_id .. "/tiers/1", { method = "POST" }),
			"track tier claim accepted"
		)
	end)

	-- Saved narrative events show in the narrative|events GET (mission_board.lua:266-277 reads them).
	it("serves saved narrative events on the narrative|events GET", function()
		local journey_store = mock_store(true)
		local journey_saving = Router.new(loaded, loaded_manifest, Promise, log, caller_state, journey_store)
		assert(journey_saving)
		local journey_events = character_path .. character_id .. "/data/narrative|events"
		assert.is_true(
			put(journey_saving, journey_events, { data = { player_journey_option_popup = "true" } }).state
				== "fulfilled",
			"journey popup event rejected"
		)
		local events_body = journey_saving:title_request(journey_events).value.body
		assert.is_true(
			events_body.data[1].typePath[2] == "events"
				and events_body.data[1].value.player_journey_option_popup == true
				and events_body.data[2] == nil,
			"saved events not served on narrative|events"
		)
	end)

	local plain
	-- A dataset without the journey entries still loads; their GETs stay denied.
	it("loads a dataset without the journey entries and denies their GETs", function()
		loaded, loaded_manifest = Router.load(reader(data, manifest))
		assert.is_true(
			loaded.campaigns == nil and Router.validate(loaded, loaded_manifest),
			"dataset without journey entries refused"
		)
		plain = Router.new(loaded, loaded_manifest, Promise, log, caller_state, mock_store(false))
		assert(plain)
		rejected(plain:title_request("/data/campaigns"), "uncaptured campaigns served")
	end)

	-- GET /hub/config (hub_session.lua:35-39): the hub host reads body.circumstanceName (mechanism_hub.lua:172-179).
	-- Online the hub server syncs the name instead (mechanism_hub.lua:399-409); FullSoloProbe records that sync
	-- as hub_circumstance (issue #22). Without a recorded name the request stays denied.
	it("denies GET /hub/config without a recorded hub circumstance", function()
		rejected(plain:title_request("/hub/config"), "hub config served without a recorded circumstance")
	end)

	local hub_router
	-- circumstance_templates.lua keys its templates by name (hub_skulls_circumstance_template.lua:4 at 53cc427f).
	it("serves the recorded hub circumstance by template name", function()
		local function hub_require(path)
			local tables =
				{ ["scripts/settings/circumstance/circumstance_templates"] = { default = {}, hub_skulls = {} } }
			return assert(tables[path], path)
		end
		hub_router = function(name, kind)
			local source, source_manifest = Router.copy(data), Router.copy(manifest)
			source.hub_circumstance = { circumstance_name = name }
			source_manifest.files["hub_circumstance.json"] =
				{ kind = kind or "sync", label = "MechanismHub.rpc_sync_mechanism_data_hub" }
			local hub_data, hub_manifest = Router.load(reader(source, source_manifest))
			return Router.new(
				hub_data,
				hub_manifest,
				Promise,
				log,
				caller_state,
				mock_store(false),
				nil,
				nil,
				hub_require
			)
		end
		local hub = hub_router("hub_skulls")
		assert.is_true(hub ~= nil, "dataset with a recorded hub circumstance refused")
		assert(hub)
		local hub_config = hub:title_request("/hub/config")
		assert.is_true(
			hub_config.state == "fulfilled"
				and hub_config.value.status == 200
				and hub_config.value.body.circumstanceName == "hub_skulls",
			"recorded hub circumstance not served"
		)
		assert.is_true(has_log("REQUEST GET /hub/config served state=StateTitle"), "served hub config not logged")
		rejected(hub:title_request("/hub/config?x=1"), "hub config with a query served")
	end)

	-- A name the running game has no template for would load an unknown circumstance; it stays denied.
	it("denies a hub circumstance the running game has no template for", function()
		local retired = hub_router("retired_event")
		assert(retired)
		rejected(retired:title_request("/hub/config"), "hub circumstance without a template served")
		assert.is_true(
			has_log("DATA hub circumstance retired_event has no circumstance template"),
			"unknown hub circumstance not logged"
		)
		assert.is_true(hub_router("hub_skulls", "http") == nil, "hub circumstance without its sync source accepted")
	end)

	local curve_dataset
	local progression_entry
	local leveled
	local reward
	local curve_data, curve_manifest
	-- Leveling along a synthetic cumulative curve (progression.lua:12-16; end_view.lua:1227-1237). The
	-- second operative has no captured entry, as a newly created one (profile_utils.lua:80-82).
	it("levels operatives along a synthetic cumulative curve", function()
		curve_dataset = function(needed)
			local source, source_manifest = Router.copy(data), Router.copy(manifest)
			source.experience_table_character = { levelCurve = { 0, 1000, 3000, 4000, 6000, 9000 } }
			source_manifest.files["experience_table_character.json"] = {
				kind = "http",
				request_path = "/data/experience-table/character",
				envelope = { status = 200 },
			}
			source.progression.progressionInfo = {
				{
					id = character_id,
					type = "character",
					currentLevel = 2,
					currentXp = 1500,
					currentXpInLevel = 500,
					neededXpForNextLevel = needed,
					talentPoints = 2,
					specializationTalentPoints = 0,
					expertisePoints = 0,
					eligibleForLevel = false,
					unclaimedRewards = {},
				},
			}
			return Router.load(reader(source, source_manifest))
		end
		progression_entry = function(target, id)
			for _, entry in ipairs(target:title_request("/fixture/progression").value.body.progressionInfo) do
				if entry.id == id then
					return entry
				end
			end
		end
		-- The list entry as served, also checking the single-entry GET (progression.lua:24-41) serves the same.
		leveled = function(target, id, level, xp, in_level, needed, message)
			local entry = progression_entry(target, id)
			assert.is_true(
				entry
					and entry.currentLevel == level
					and entry.currentXp == xp
					and entry.currentXpInLevel == in_level
					and entry.neededXpForNextLevel == needed
					and entry.talentPoints == level
					and entry.eligibleForLevel == false,
				message
			)
			local single = target:title_request("/fixture/progression/character/" .. id)
			local same = entry and single.state == "fulfilled"
			for key, value in pairs(same and entry or {}) do
				same = same and (type(value) == "table" or single.value.body[key] == value)
			end
			assert.is_true(same, "single progression GET differs from the list: " .. message)
			return entry
		end
		reward = function(target, challenge)
			return target.mission_complete({}, "won", challenge, { plasteel = 0, diamantine = 0 })
		end
		curve_data, curve_manifest = curve_dataset(1500)
		local leveling = Router.new(curve_data, curve_manifest, Promise, log, caller_state, mock_store(true))
		assert.is_true(
			leveling ~= nil and logs[#logs - 1] == "DATA leveling curve levels=6",
			"consistent curve not used"
		)
		assert(leveling)
		assert.is_true(
			leveling:title_request("/data/experience-table/character").value.body.levelCurve[6] == 9000,
			"curve not served"
		)
		leveled(leveling, character_id, 2, 1500, 500, 1500, "captured entry changed without a reward")
		do
			local experience = reward(leveling, 1).experience
			assert.is_true(
				experience
					and experience.gained == 2000
					and experience.start_xp == 1500
					and experience.current_xp == 3500
					and experience.level == 3
					and experience.curve[6] == 9000
					and experience.from_circumstance == 0,
				"end-of-round experience not reported"
			)
		end
		leveled(leveling, character_id, 3, 3500, 500, 500, "reward did not cross one level")
		reward(leveling, 5)
		leveled(leveling, character_id, 5, 8950, 2950, 50, "reward did not cross several levels")
		reward(leveling, 5)
		leveled(leveling, character_id, 6, 14400, 5400, -1, "maximum level not capped with XP kept")
		-- Online an operative missing from the list gets a fresh level-1 entry (record of 2026-12-12), so
		-- true_level stops asking again on every panel update (issue #39).
		local fresh = leveling:title_request("/fixture/progression/character/" .. other_id)
		local entry = fresh.state == "fulfilled" and fresh.value.body
		assert.is_true(
			entry
				and entry.id == other_id
				and entry.type == "character"
				and entry.currentLevel == 1
				and entry.currentXp == 0
				and entry.currentXpInLevel == 0
				and entry.neededXpForNextLevel == 1000
				and entry.talentPoints == 0
				and entry.eligibleForLevel == false,
			"operative without entry not answered with a fresh level-1 entry"
		)
		assert.is_true(
			#leveling:title_request("/fixture/progression").value.body.progressionInfo == 1,
			"fresh entry joined the account's list"
		)
		assert.is_true(
			leveling.select_character(nil, other_id).state == "fulfilled",
			"second operative selection rejected"
		)
		reward(leveling, 1)
		local appended = leveled(leveling, other_id, 2, 2000, 1000, 1000, "operative without entry not leveled")
		assert.is_true(
			appended
				and appended.type == "character"
				and appended.specializationTalentPoints == 0
				and appended.expertisePoints == 0
				and type(appended.unclaimedRewards) == "table"
				and #leveling:title_request("/fixture/progression").value.body.progressionInfo == 2,
			"appended entry incomplete"
		)
	end)

	-- A curve that does not reproduce the captured entry leaves levels as captured.
	it("leaves levels as captured when the curve does not reproduce the entry", function()
		curve_data, curve_manifest = curve_dataset(400)
		local unleveled = Router.new(curve_data, curve_manifest, Promise, log, caller_state, mock_store(true))
		assert.is_true(
			unleveled ~= nil
				and logs[#logs - 1] == "DATA leveling disabled (curve inconsistent with captured progression)",
			"inconsistent curve refused startup or not logged"
		)
		assert(unleveled)
		assert.is_true(reward(unleveled, 1).experience == nil, "experience reported without a usable curve")
		local kept = progression_entry(unleveled, character_id)
		assert.is_true(
			kept.currentLevel == 2
				and kept.currentXp == 3500
				and kept.currentXpInLevel == 2500
				and kept.neededXpForNextLevel == 400,
			"inconsistent curve leveled"
		)
		-- Without a curve an operative missing from the list stays a 404, logged once however often a mod
		-- such as true_level asks (issue #39).
		local function missing_logs()
			local count = 0
			for _, line in ipairs(logs) do
				count = count + (line:find("not found (404)", 1, true) and 1 or 0)
			end
			return count
		end
		local logged = missing_logs()
		local missing_entry = unleveled:title_request("/fixture/progression/character/" .. other_id)
		local asked_again = unleveled:title_request("/fixture/progression/character/" .. other_id)
		assert.is_true(
			missing_entry.state == "rejected"
				and missing_entry.value.status == 404
				and asked_again.state == "rejected"
				and asked_again.value.status == 404,
			"operative without entry not a 404 without a curve"
		)
		assert.is_true(missing_logs() == logged + 1, "missing progression entry not logged exactly once")
		assert.is_true(original_calls == 0, "original transport called")
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true)
					and not line:find(character_id, 1, true)
					and not line:find(other_id, 1, true),
				"identity leaked into log"
			)
		end
	end)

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
	end)

	local producer_calls
	local steam_native
	local backend_class
	local account_client
	local expedition_service
	local online_searches
	local session_class
	local play_presses
	local main_menu_view_class
	local terminal_views
	local exit_to_main_menu_state
	local completed
	local game_mode_class
	local terminal_classes, terminal_completed = {}, nil
	local game_mode_manager_class
	local wallet_invalidations
	local early_store
	local save_opens, save_refused
	local saved_print
	local presence_myself, presence_streams
	-- Exercise every installed producer denial using only verified class methods. References
	-- below are scripts/managers/<path> at ba6c148f, also cited next to each early.lua hook.
	it("denies every installed producer and keeps the title's return values", function()
		local guards = {
			GRPCManager = { "connect_to_immaterium", "update" }, -- grpc/grpc_manager.lua:28,75
			PartyImmateriumManager = { "start", "update" }, -- party_immaterium/party_immaterium_manager.lua:246,930
			-- presence/presence_manager.lua:75,428,711,731
			PresenceManager = { "initialize", "update", "_update_platform_presence", "_delete_platform_presence" },
			PresenceEntryImmaterium = { "start_stream", "first_update_promise" }, -- presence/presence_entry_immaterium.lua:90,78
			RegionLatencyService = { "reload_cache" }, -- data_service/services/region_latency_service.lua:33
			PingManager = { "ping", "update" }, -- ping/ping_manager.lua:10,24
			LiveEventManager = { "refresh", "update" }, -- live_event/live_event_manager.lua:636,407
			DLCManager = { "initialize", "update" }, -- dlc/dlc_manager.lua:37,431
			ChatManager = { "initialize", "login", "update" }, -- chat/chat_manager.lua:84,126,286
			TelemetryManager = { "update", "register_event", "post_batch" }, -- telemetry/telemetry_manager.lua:84,100,152
			SaveManager = { "queue_save", "save" }, -- save/save_manager.lua:69,77
			-- achievements/platforms/steam_platform_achievement.lua:33,49
			SteamPlatformAchievement = { "unlock", "set_progress" },
		}
		producer_calls = 0
		local function original_producer()
			producer_calls = producer_calls + 1
		end
		-- CLASSES registry: foundation/utilities/class.lua:58-74; verified class method tables above.
		-- Engine globals go through _G: busted keeps plain global writes in an it block to that block,
		-- and early.lua and the later blocks must see them.
		_G.CLASSES = {}
		for name, methods in pairs(guards) do
			CLASSES[name] = {}
			for _, method in ipairs(methods) do
				CLASSES[name][method] = original_producer
			end
		end
		-- presence/presence_manager.lua:132-134,225-242. Without a native sign-in gRPC.get_account_id
		-- matches no account, so the stock lookup starts an immaterium stream for every account.
		presence_myself, presence_streams = {}, 0
		CLASSES.PresenceManager.presence_entry_myself = function()
			return presence_myself
		end
		CLASSES.PresenceManager.get_presence = function()
			presence_streams = presence_streams + 1
			return {}, Promise.rejected({ code = 400, description = "stream disabled" })
		end
		-- state_title.lua:441-527,632-641: original return values and sync flag are preserved.
		CLASSES.StateTitle = {
			update = function()
				return "preserved", 17
			end,
		}
		-- state_title.lua:51-63 at 53cc427f: the start check. connected() answers as the native Steam.connected does.
		steam_native = { online = false, stock_checks = 0 }
		steam_native.connected = function()
			return steam_native.online
		end
		CLASSES.StateTitle._check_start_requirements = function()
			steam_native.stock_checks = steam_native.stock_checks + 1
			return "stock"
		end
		_G.Steam = { connected = steam_native.connected }
		backend_class = {}
		for _, method in ipairs({
			"authenticate",
			"title_request",
			"url_request",
			"send_telemetry_events",
			"authenticated",
			"account_id",
			"update",
			"sync_time",
		}) do
			-- foundation/managers/backend/backend_manager.lua:57,73,228,365,369,435,458,493.
			backend_class[method] = original_transport
		end
		local account_class = { signin = original_producer } -- account_service.lua:73-202.
		-- backend/account.lua:38-42: the selection client that StateMainMenu continue awaits.
		account_client = { set_selected_character = original_transport }
		-- multiplayer/multiplayer_session_manager.lua:146-154 starts the hub session boot; :213-233 searches
		-- Immaterium and polls (online originals, which the local hub must not reach after a finished exit).
		online_searches = 0
		session_class = {
			party_immaterium_hot_join_hub_server = original_producer,
			find_available_session = function()
				online_searches = online_searches + 1
			end,
			poll_available_session = function()
				return nil
			end,
		}
		-- main_menu_view.lua:600,1076,1130-1141: the Play button the adapter presses after a mission.
		play_presses = 0
		main_menu_view_class = { _update_play_button_state = function() end }
		package.loaded["scripts/ui/views/main_menu_view/main_menu_view"] = main_menu_view_class
		-- The terminals' start checks: the board polls its issues (mission_board_view.lua:945-947,1081-1085);
		-- the Psykhanium and expedition views lock Play for a Private start alone (horde_play_view.lua:550-553,
		-- expedition_view.lua:880-891).
		terminal_views = {
			board = {
				_poll_issue_localized = function(self, issue_key, _, should_add)
					self.issues[issue_key] = should_add
				end,
			},
			horde = {
				_update_can_start_mission = function(self)
					self.locked = self._private_match
					return self.locked
				end,
			},
			expedition = {
				_update_can_start_mission = function(self)
					self.locked = self._current_match_visibility == "private"
				end,
			},
		}
		package.loaded["scripts/ui/views/mission_board_view/mission_board_view"] = terminal_views.board
		package.loaded["scripts/ui/views/horde_play_view/horde_play_view"] = terminal_views.horde
		package.loaded["scripts/ui/views/expedition_view/expedition_view"] = terminal_views.expedition
		-- game_states/game/state_exit_to_main_menu.lua: the state a left session's timeout returns.
		exit_to_main_menu_state = {}
		package.loaded["scripts/game_states/game/state_exit_to_main_menu"] = exit_to_main_menu_state
		package.loaded["scripts/foundation/utilities/promise"] = Promise
		package.loaded["scripts/foundation/managers/backend/backend_manager"] = backend_class
		package.loaded["scripts/managers/data_service/services/account_service"] = account_class
		package.loaded["scripts/backend/account"] = account_client
		package.loaded["scripts/managers/multiplayer/multiplayer_session_manager"] = session_class
		-- Board and Havoc hook targets: mission_board_service.lua:71-73; party_immaterium_manager.lua:1091-1103,1275-1293;
		-- backend/havoc.lua:213-219 (refresh_settings resolves the settings with min_participants).
		package.loaded["scripts/managers/data_service/services/mission_board_service"] =
			{ start_mission = original_producer }
		-- expedition_service.lua:1287-1319 resolves nil or the positive bonus range.
		expedition_service = {
			get_quickplay_bonus = function(self)
				local promise = Promise.resolved(self.bonus_range)
				promise.next = function(result, on_fulfilled)
					return Promise.resolved(on_fulfilled(result.value))
				end
				return promise
			end,
		}
		package.loaded["scripts/managers/data_service/services/expedition_service"] = expedition_service
		CLASSES.PartyImmateriumManager.are_all_members_in_hub = function()
			return false
		end
		CLASSES.PartyImmateriumManager.wanted_mission_selected = original_producer
		package.loaded["scripts/backend/havoc"] = {
			refresh_settings = function()
				return Promise.resolved({ min_participants = 2 })
			end,
		}
		-- game_mode_coop_complete_objective.lua:153-161: the original still runs after the reward.
		completed = {}
		game_mode_class = {
			_gamemode_complete = function(_, mission_result)
				completed[#completed + 1] = mission_result
			end,
		}
		package.loaded["scripts/managers/game_mode/game_modes/game_mode_coop_complete_objective"] = game_mode_class
		-- game_mode_survival.lua:288-308 and game_mode_expedition.lua:694-745: the Mortis Trial and expedition
		-- ends (issues #35, #36), whose originals also still run after the reward.
		terminal_completed = {}
		for name, path in pairs({
			survival = "scripts/managers/game_mode/game_modes/game_mode_survival",
			expedition = "scripts/managers/game_mode/game_modes/game_mode_expedition",
		}) do
			terminal_classes[name] = {
				_gamemode_complete = function(_, mission_result)
					terminal_completed[#terminal_completed + 1] = name .. " " .. mission_result
				end,
			}
			package.loaded[path] = terminal_classes[name]
		end
		-- game_mode_manager.lua:166-172,393-395,408-412,430-432: the client's end RPC decodes the outcome id
		-- (network_lookup.lua:220-224) and records it; the game mode answers its settings name.
		local outcomes = { "n/a", "won", "lost" }
		game_mode_manager_class = {
			rpc_game_mode_end_conditions_met = function(self, _, outcome_id)
				self._end_conditions_met_outcome = outcomes[outcome_id]
			end,
			game_mode_name = function(self)
				return self._game_mode:name()
			end,
			game_mode = function(self)
				return self._game_mode
			end,
			end_conditions_met_outcome = function(self)
				return self._end_conditions_met_outcome
			end,
		}
		package.loaded["scripts/managers/game_mode/game_mode_manager"] = game_mode_manager_class
		-- Engine members the reward hook reads: difficulty_manager.lua:68-70; hud_element_tactical_overlay.lua:2035-2044
		-- (extension:system, pickup_system.lua:1215 get_collected_materials, backend_manager.lua:611 session_setting);
		-- mission_manager.lua:65 mission_name; circumstance_manager.lua:25 circumstance_name.
		wallet_invalidations = 0
		local collected = { plasteel = { small = 2, large = 1 }, diamantine = { small = 1, large = 0 } }
		local material_values = { plasteel = { small = 5, large = 20 }, diamantine = { small = 3, large = 9 } }
		_G.Managers = {
			state = {
				difficulty = {
					get_challenge = function()
						return 2
					end,
					get_resistance = function()
						return 2
					end,
				},
				mission = {
					mission_name = function()
						return "km_station"
					end,
				},
				circumstance = {
					circumstance_name = function()
						return "default"
					end,
				},
				extension = {
					system = function(_, name)
						return name == "pickup_system"
								and {
									get_collected_materials = function()
										return collected
									end,
								}
							or nil
					end,
				},
			},
			backend = {
				session_setting = function(_, root, material, size, field)
					return root == "craftingMaterials" and field == "value" and material_values[material][size] or nil
				end,
			},
			-- store_service.lua:421-429: the wallet cache the hub drops after a mission (mechanism_hub.lua:120).
			data_service = {
				store = {
					invalidate_wallets_cache = function()
						wallet_invalidations = wallet_invalidations + 1
					end,
				},
			},
		}
		-- save.lua contract: Save.open(io, json, dir, binding, validate_state, log) -> store | nil, refusal.
		early_store = mock_store(true)
		save_opens, save_refused = {}, false
		local Save = {
			read_file = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua").read_file,
			open = function(io, json, dir, binding, validate_state, save_log)
				save_opens[#save_opens + 1] = {
					io = io,
					json = json,
					dir = dir,
					binding = binding,
					validate_state = validate_state,
					log = save_log,
				}
				if save_refused then
					return nil, "binding mismatch"
				end
				return early_store
			end,
		}
		-- DML binaries/mod_loader:19-33,145-147,198-201: retained io/debug and file loader.
		_G.Mods = {
			lua = {
				debug = debug,
				io = {
					open = function(path)
						local filename = path:match("([^/]+)$")
						if filename ~= "manifest.json" and data[filename:gsub("%.json$", "")] == nil then
							return nil
						end
						return {
							read = function()
								return filename
							end,
							close = function() end,
						}
					end,
				},
			},
			file = {
				dofile = function(path)
					return path:match("/save$") and Save
						or path:match("/creation$") and Creation
						or path:match("/stores$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua"
						)
						or path:match("/missions$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/missions.lua"
						)
						or path:match("/havoc$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/havoc.lua"
						)
						or path:match("/import$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/import.lua"
						)
						or Router
				end,
			},
		}
		-- Global cjson.decode: backend_manager.lua:244. Decoder mock maps synthetic filenames.
		_G.cjson = {
			decode = function(filename)
				return filename == "manifest.json" and manifest or data[filename:gsub("%.json$", "")]
			end,
		}
		_G.Backend = {
			is_authenticated = function()
				return false
			end,
		} -- backend_manager.lua:58,312.
		saved_print = print
		_G.print = log
		dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
		for name, methods in pairs(guards) do
			for _, method in ipairs(methods) do
				CLASSES[name][method](CLASSES[name])
			end
		end
		assert.is_true(producer_calls == 0, "disabled producer called its original")
		assert.is_true(account_class.signin ~= original_producer, "local sign-in orchestration not installed")
		local title_result, title_param = CLASSES.StateTitle.update({ _backend_data_synced = false }, 0.01, 1)
		assert.is_true(title_result == "preserved" and title_param == 17, "title observation changed return values")
	end)

	it("gives the expedition sidebar an empty range when there is no quickplay bonus", function()
		local no_bonus = expedition_service.get_quickplay_bonus({})
		assert.are.equal("fulfilled", no_bonus.state)
		assert.same({}, no_bonus.value)

		local bonus = expedition_service.get_quickplay_bonus({ bonus_range = { 10, 25 } })
		assert.same({ 10, 25 }, bonus.value)
	end)

	-- Steam offline: the title continues to the local sign-in; online the stock check runs.
	it("lets the title continue offline and runs the stock check online", function()
		assert.is_true(
			CLASSES.StateTitle._check_start_requirements({}, true) == true
				and steam_native.stock_checks == 0
				and has_log(
					"[FullSoloOffline] STEAM offline; title continues without the Steam connection check is_booting=true"
				),
			"Steam offline stopped the title"
		)
		steam_native.online = true
		assert.is_true(
			CLASSES.StateTitle._check_start_requirements({}, false) == "stock" and steam_native.stock_checks == 1,
			"Steam online skipped the stock start check"
		)
		steam_native.online = false
	end)

	-- The legal check reads the native answer: early.lua leaves Steam.connected alone.
	it("leaves Steam.connected alone and installs the local identity and save", function()
		assert.is_true(Steam.connected == steam_native.connected, "early.lua wrapped Steam.connected")
		backend_class:update(0.01, 1)
		backend_class:sync_time(1)
		rejected(backend_class:send_telemetry_events({}), "telemetry transport accepted")
		local auth = backend_class:authenticate()
		assert.is_true(
			auth.state == "fulfilled" and backend_class:authenticated() and backend_class:account_id() == account_id,
			"local identity accessors unavailable"
		)
		assert.is_true(
			account_client:set_selected_character(character_id).state == "fulfilled",
			"selection hook not installed"
		)
		local opened = save_opens[1]
		assert.is_true(
			#save_opens == 1
				and opened.io == Mods.lua.io
				and opened.json.decode == cjson.decode
				and opened.dir == "./../mods/FullSoloSave/"
				and opened.binding.capture_sha256 == manifest.capture_sha256
				and opened.binding.account_sub == account_id
				and type(opened.log) == "function",
			"store opened with wrong arguments"
		)
		assert.is_true(
			opened.validate_state({}) and not opened.validate_state({ selected_character = foreign_id }),
			"store got no router state validation"
		)
		-- The signed-in account's presence resolves locally, as the stock code answers its own account;
		-- HavocService.havoc_rank_cadence_high logged every rejection (issue #39).
		local own_entry, own_presence = CLASSES.PresenceManager:get_presence(account_id)
		local _, foreign_presence = CLASSES.PresenceManager:get_presence(foreign_id)
		assert.is_true(
			own_entry == presence_myself
				and own_presence.state == "fulfilled"
				and own_presence.value == presence_myself
				and foreign_presence.state == "rejected"
				and presence_streams == 1,
			"signed-in account's presence not answered locally"
		)
	end)

	-- Reward hook: tactical-overlay material count, difficulty challenge, once per mission, original preserved.
	it("credits a won mission once through the reward hook", function()
		local mode = {}
		game_mode_class._gamemode_complete(mode, "won", nil)
		assert.is_true(
			has_log("[FullSoloOffline] REWARD won challenge=2 credits=+4180 xp=+2000 plasteel=+30 diamantine=+3")
				and completed[1] == "won"
				and wallet_invalidations == 1,
			"reward hook did not credit the won mission"
		)
		game_mode_class._gamemode_complete(mode, "won", nil)
		game_mode_class._gamemode_complete({}, "lost", nil)
		assert.is_true(
			early_store.state.mission_seq == 1
				and early_store.state.wallets[account_id].credits.amount == 5180
				and completed[2] == "won"
				and completed[3] == "lost",
			"reward hook repeated a mission or rewarded a loss"
		)
		assert.is_true(wallet_invalidations == 1, "wallet cache dropped without a committed reward")
	end)

	-- A failed reward commit leaves the cached wallets alone.
	it("keeps the wallet cache on a failed reward commit and leaves the mission to the main menu", function()
		early_store.fail = true
		game_mode_class._gamemode_complete({}, "won", nil)
		early_store.fail = false
		assert.is_true(wallet_invalidations == 1 and completed[4] == "won", "failed reward dropped the wallet cache")
		local left_reason
		local session = {
			_session = {},
			leave = function(_, reason)
				left_reason = reason
			end,
		}
		assert.is_true(
			session_class.party_immaterium_hot_join_hub_server(session) == session._session
				and left_reason == "exit_to_main_menu"
				and producer_calls == 0,
			"mission exit tried the hub"
		)
	end)

	-- Mortis Trials and expeditions (issues #35, #36) end in their own game modes: a win started outside the
	-- board pays the challenge medians without materials, a loss nothing, and each original still runs.
	it("credits a won Mortis Trial and expedition and pays a lost one nothing", function()
		Managers.mechanism = { -- luacheck: ignore 122
			current_mechanism = function()
				return {
					mechanism_data = function()
						return {}
					end,
				}
			end,
		}
		local seq = early_store.state.mission_seq
		local before = early_store.state.wallets[account_id].credits.amount
		local invalidations = wallet_invalidations
		terminal_classes.survival._gamemode_complete({}, "won", "completed")
		terminal_classes.expedition._gamemode_complete({}, "won", "extracted")
		terminal_classes.survival._gamemode_complete({}, "lost", nil)
		terminal_classes.expedition._gamemode_complete({}, "lost", nil)
		Managers.mechanism = nil -- luacheck: ignore 122
		assert.is_true(
			has_log("[FullSoloOffline] REWARD won challenge=2 credits=+4180 xp=+2000 plasteel=+0 diamantine=+0")
				and early_store.state.mission_seq == seq + 2
				and early_store.state.wallets[account_id].credits.amount == before + 2 * 4180
				and wallet_invalidations == invalidations + 2,
			"terminal game modes did not pay their wins once each, or paid a loss"
		)
		assert.is_true(
			table.concat(terminal_completed, ",") == "survival won,expedition won,survival lost,expedition lost",
			"terminal game modes skipped their originals"
		)
	end)

	-- A joiner (issue #15) settles on the server's end RPC: a won coop mission pays the challenge medians and
	-- the team's collected materials to the selected operative, once per game mode; a loss pays no credits.
	it("credits a joiner's won coop mission once on the end RPC and pays a lost one no credits", function()
		local function joiner(name)
			return setmetatable({
				_game_mode = {
					name = function()
						return name
					end,
				},
			}, { __index = game_mode_manager_class })
		end
		local function saved()
			local state = early_store.state
			-- A currency is saved in the operative's wallet or the account's, wherever the capture holds it.
			local function amount(currency)
				local owned = state.wallets[character_id] and state.wallets[character_id][currency]
				return (owned or state.wallets[account_id][currency]).amount
			end
			return {
				seq = state.mission_seq,
				credits = amount("credits"),
				plasteel = amount("plasteel"),
				diamantine = amount("diamantine"),
				xp = state.progression[character_id].currentXp,
			}
		end
		local before = saved()
		local won = joiner("coop_complete_objective")
		won:rpc_game_mode_end_conditions_met(1, 2)
		local after = saved()
		assert.is_true(
			has_log("[FullSoloOffline] JOINER settle result=won mode=coop_complete_objective")
				and won:end_conditions_met_outcome() == "won"
				and after.seq == before.seq + 1
				and after.credits == before.credits + 4180
				and after.plasteel == before.plasteel + 30
				and after.diamantine == before.diamantine + 3
				and after.xp == before.xp + 2000,
			"the joiner's won coop mission did not pay medians and materials"
		)
		won:rpc_game_mode_end_conditions_met(1, 2)
		joiner("coop_complete_objective"):rpc_game_mode_end_conditions_met(1, 3)
		joiner("hub"):rpc_game_mode_end_conditions_met(1, 2)
		assert.are.same(after, saved(), "the joiner was paid twice for one mission, for a loss or for another mode")
	end)

	-- The main menu after the exit presses Play once, when the button is shown, enabled and on top.
	it("presses Play once when the button is usable", function()
		local play_button = {
			content = {
				visible = false,
				hotspot = {
					disabled = false,
					pressed_callback = function()
						play_presses = play_presses + 1
					end,
				},
			},
		}
		local menu_view = { _widgets_by_name = { play_button = play_button }, _is_main_menu_on_top = true }
		main_menu_view_class._update_play_button_state(menu_view)
		play_button.content.visible = true
		play_button.content.hotspot.disabled = true
		main_menu_view_class._update_play_button_state(menu_view)
		assert.is_true(play_presses == 0, "Play pressed before the button was usable")
		play_button.content.hotspot.disabled = false
		main_menu_view_class._update_play_button_state(menu_view)
		main_menu_view_class._update_play_button_state(menu_view)
		assert.is_true(play_presses == 1, "Play not pressed exactly once after the mission exit")
	end)

	-- Play after the exit starts the local hub. A left session's search (after the training grounds or Leave
	-- mission) has no session left to leave, so it goes to the main menu as its timeout does and presses Play
	-- there (mechanism_left_session.lua:58-111; state_loading.lua:177-188; mechanism_manager.lua:158,239,277,307,412).
	it("starts the local hub on Play after a mission exit and leaves a left session to the main menu", function()
		local left_session = { _left_session_done = true }
		local changed_to
		Managers.mechanism = { -- luacheck: ignore 122
			mechanism_name = function()
				return changed_to or "left_session"
			end,
			current_mechanism = function()
				return left_session
			end,
			change_mechanism = function(_, name)
				changed_to = name
			end,
			trigger_event = function() end,
			wanted_transition = function()
				return nil
			end,
		}
		local hub_session = {
			boot_singleplayer_session = function() end,
			poll_available_session = session_class.poll_available_session,
		}
		session_class.find_available_session(hub_session)
		assert.is_true(
			changed_to == "hub" and online_searches == 0,
			"Play after a mission searched online instead of the local hub"
		)
		-- In the local hub a terminal set to Private starts alone, and the player's toggles stay as they were.
		local board, horde, expedition =
			{ issues = {} }, { _private_match = true }, { _current_match_visibility = "private" }
		terminal_views.board._poll_issue_localized(
			board,
			"private_error",
			2,
			true,
			"loc_mission_board_cannot_private_match"
		)
		terminal_views.board._poll_issue_localized(board, "mission_locked", 2, true, "loc_mission_board_locked_issue")
		local horde_locked = terminal_views.horde._update_can_start_mission(horde)
		terminal_views.expedition._update_can_start_mission(expedition)
		assert.is_true(
			board.issues.private_error == false
				and board.issues.mission_locked == true
				and horde_locked == false
				and horde._private_match == true
				and expedition.locked == false
				and expedition._current_match_visibility == "private",
			"a terminal refused a Private start alone, the board dropped another issue, or a toggle changed"
		)
		changed_to, left_session._left_session_done = nil, false
		local next_state, context = session_class.find_available_session(hub_session)
		assert.is_true(
			next_state == exit_to_main_menu_state
				and type(context) == "table"
				and changed_to == nil
				and online_searches == 0,
			"a left session's search stayed on the loading screen, searched online or changed mechanism mid-transition"
		)
		local play_button = {
			content = {
				visible = true,
				hotspot = {
					disabled = false,
					pressed_callback = function()
						play_presses = play_presses + 1
					end,
				},
			},
		}
		local presses = play_presses
		main_menu_view_class._update_play_button_state({
			_widgets_by_name = { play_button = play_button },
			_is_main_menu_on_top = true,
		})
		assert.is_true(play_presses == presses + 1, "the main menu did not press Play for the Mourningstar")
		Managers.mechanism = nil -- luacheck: ignore 122
		assert.is_true(original_calls == 0, "early hooks called original transport")
	end)

	-- A refused local save (binding mismatch, both slots damaged) stops startup like a damaged dataset.
	it("stops startup when the local save is refused", function()
		save_refused = true
		dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
		assert.is_truthy(
			logs[#logs - 1] == "[FullSoloOffline] STARTUP refused: local save unavailable; native auth remains inactive"
				and logs[#logs]:find("NOTICE FullSolo is not running: it refused the local save", 1, true),
			"save refusal not logged or not shown in game"
		)
		rejected(backend_class:authenticate(), "refused save retained authentication")
		rejected(backend_class:title_request(account_path), "refused save retained title transport")
		assert.is_true(not backend_class:authenticated(), "refused save retained identity")
		save_refused = false
	end)

	-- Failed data loading keeps the preinstalled auth/transport denials, not the last router.
	it("keeps the denials when data loading fails", function()
		cjson.decode = function()
			return nil
		end
		local opens_before = #save_opens
		dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
		rejected(backend_class:authenticate(), "missing dataset retained authentication")
		rejected(backend_class:title_request(account_path), "missing dataset retained title transport")
		rejected(backend_class:url_request(catalogue), "missing dataset retained URL transport")
		assert.is_true(
			not backend_class:authenticated() and backend_class:account_id() == nil,
			"missing dataset retained identity"
		)
		assert.is_true(original_calls == 0, "failed data load called original transport")
		assert.is_true(#save_opens == opens_before, "store opened for an invalid dataset")
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true)
					and not line:find(character_id, 1, true)
					and not line:find(other_id, 1, true),
				"identity leaked into log"
			)
		end
		-- Load-bearing mutation reasoning: removing the routing denial branch fulfills unknown
		-- requests; removing validation creates a router for damaged data; removing any producer
		-- hook increments producer_calls. The assertions above exercise those behaviors directly.
		_G.print = saved_print
	end)
end)

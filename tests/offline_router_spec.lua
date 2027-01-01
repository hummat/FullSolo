-- Run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/offline_router_spec.lua.
-- The offline router (tests/offline_router_fixture.lua): core routes: captured and per-operative GETs, selection,
-- profile writes, legal acceptance, mission rewards, vendor purchases, the save's checks and gear whose item a patch
-- removed.
-- Only synthetic data. No account exports or original transport are opened.
describe("offline router", function()
	local fixture = dofile("tests/offline_router_fixture.lua")(assert)
	local Router = fixture.Router
	local Promise = fixture.Promise
	local account_id = fixture.account_id
	local character_id = fixture.character_id
	local other_id = fixture.other_id
	local foreign_id = fixture.foreign_id
	local character_path = fixture.character_path
	local wallets_path = fixture.wallets_path
	local account_path = fixture.account_path
	local catalogue = fixture.catalogue
	local first_page = fixture.first_page
	local next_page = fixture.next_page
	local data = fixture.data
	local manifest = fixture.manifest
	local offer = fixture.offer
	local storefront_path = fixture.storefront_path
	local purchase_path = fixture.purchase_path
	local buy = fixture.buy
	local logs = fixture.logs
	local log = fixture.log
	local caller_state = fixture.caller_state
	local mock_store = fixture.mock_store
	local rejected = fixture.rejected
	local put = fixture.put
	local has_log = fixture.has_log

	local router
	local original_calls

	it("constructs a router from a valid synthetic dataset", function()
		router = Router.new(data, manifest, Promise, log, caller_state, mock_store(false))
		assert.is_true(router ~= nil, "valid synthetic dataset refused")
		assert(router)
		original_calls = 0
	end)

	local original_transport
	local backend
	local first
	-- Verified transport wrapper methods: backend_manager.lua:369-433,458-483.
	it("serves only captured GETs, exactly, without shared tables", function()
		original_transport = function()
			original_calls = original_calls + 1
			return Promise.resolved({ body = { official = true } })
		end
		backend = { title_request = original_transport, url_request = original_transport }
		Router.install(backend, router)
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

	-- account.lua:181-205 answers a pending migration with a POST, and a blocking one fails the sign-in when refused.
	it("serves a migration pending at the recording as done", function()
		local pending = Router.copy(data)
		pending.account_migrations.status = { hasPending = true, isBlocking = true, latestCompleted = { index = 3 } }
		local served =
			assert(Router.new(pending, manifest, Promise, log, caller_state, mock_store(false))):title_request(
				"/fixture/account_migrations"
			).value.body.status
		assert.is_true(
			served.hasPending == false and served.latestCompleted.index == 3,
			"a recorded pending migration blocks the offline sign-in"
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

	local inventory_path
	local vocation_path
	local events_path
	local stories_path
	-- A disabled store (no marker) keeps every write denied; only the selection lives in memory.
	it("denies every write while the store is disabled", function()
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

	local mission
	local wallet
	-- Reward hook: FullSolo amounts once per mission; nothing on a loss.
	it("rewards a won mission once and nothing on a loss", function()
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

	-- Every part must return its kind through DML's Mods.file.dofile (tests/dml.lua): nil (a chunk returning
	-- nothing) or the wrong kind fails router.lua's own load, so no router serves without its dispatcher.
	it("fails the router's load when a part returns nothing or the wrong kind", function()
		local mods = _G.Mods
		finally(function()
			_G.Mods = mods
		end)
		local directory = "FullSoloOffline/scripts/mods/FullSoloOffline/"
		local parts = {
			"router_progress",
			"router_offers",
			"router_story",
			"router_contracts",
			"router_penances",
			"router_expedition",
			"router_state",
			"router_core",
			"router_reads",
			"router_writes",
			"router_purchases",
			"router_crafting",
			"router_claims",
			"router_operatives",
			"router_havoc",
			"router_dispatch",
			"router_api",
		}
		local answers = {
			function() end,
			function(loaded)
				return type(loaded) == "function" and {} or function() end
			end,
		}
		for _, broken in ipairs(parts) do
			for _, answer in ipairs(answers) do
				_G.Mods = {
					file = {
						dofile = function(path, args)
							local loaded = mods.file.dofile(path, args)
							if path == directory .. broken then
								return answer(loaded)
							end
							return loaded
						end,
					},
				}
				local ok, problem = pcall(dofile, "mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
				assert.is_true(
					not ok
						and tostring(problem):find(
								"FullSoloOffline router part " .. broken .. " failed to load",
								1,
								true
							)
							~= nil,
					"router loaded without part " .. broken
				)
			end
		end
	end)

	-- The base routes above never reached the original transport or logged the account's ids.
	it("never calls the original transport or logs account ids", function()
		assert.is_true(original_calls == 0, "original transport called")
		fixture.ids_unlogged()
	end)
end)

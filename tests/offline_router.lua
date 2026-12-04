-- Run from the repository root: luajit tests/offline_router.lua.
-- Only synthetic data. No account exports or original transport are opened.
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local failures = 0
local function check(condition, message)
	if not condition then failures = failures + 1; io.stderr:write("FAIL ", message, "\n") end
end

-- Verified Promise constructors and settled fields: Darktide ba6c148f,
-- scripts/foundation/utilities/promise.lua:66-72,480-494. No invented engine methods.
local Promise = {
	resolved = function(value) return { state = "fulfilled", value = value } end,
	rejected = function(value) return { state = "rejected", value = value } end,
}
local account_id = "00000000-0000-0000-0000-000000000001"
local character_id = "00000000-0000-0000-0000-000000000002"
local other_id = "00000000-0000-0000-0000-000000000003"
local foreign_id = "00000000-0000-0000-0000-000000000099"
local character_path = "/data/" .. account_id .. "/characters/"
local function wallets_path(id) return "/data/" .. account_id .. "/wallets?characterId=" .. id .. "&types=a" end
local account_path = "/data/" .. account_id .. "/account"
local catalogue = "https://catalogue.example/items/versions/v/catalogue.json?a=1&b=2"
local first_page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
local next_page = first_page .. "&cursor=next"
local data, manifest = {}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
for _, name in ipairs(Router.required) do
	data[name] = {}
	manifest.files[name .. ".json"] = {
		kind = "http", request_path = "/fixture/" .. name,
		envelope = { status = 200, response_time = 0.125 },
	}
end
manifest.files["authentication.json"] = { kind = "promise" }
manifest.files["selected_character.json"] = { kind = "promise" }
data.authentication = { sub = account_id, account_name = "synthetic", vivox_token = "<redacted>" }
data.selected_character = character_id
data.account = { sub = account_id, characterSlots = 5, rename = { forced = false } }
data.account_core = { data = { { typePath = { "core" }, value = {
	selected_character = character_id, has_created_first_character = true, has_completed_onboarding = true,
} } } }
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = { hasPending = false, isBlocking = false } }
data.characters = { characters = {
	{ id = character_id, archetype = "veteran", inventory = { slot_primary = "gear-1" }, vocation = { talents = "packed-talents" },
		name = "synthetic", gender = "male", selected_voice = "voice", character_height = 1, lore = {}, narrative = {} },
	{ id = other_id, archetype = "zealot", inventory = { slot_primary = "gear-2" }, vocation = { talents = "other-talents" },
		name = "second", gender = "female", selected_voice = "voice", character_height = 1, lore = {}, narrative = {} },
} }
data.progression = { progressionInfo = {
	{ id = character_id, type = "character", currentLevel = 30, talentPoints = 30, expertisePoints = 0,
		currentXp = 100, currentXpInLevel = 0 },
	{ id = other_id, type = "character", currentLevel = 5, talentPoints = 5, expertisePoints = 0, currentXp = 7 },
} }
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
	manifest.files[name .. "." .. id .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
end
-- Narrative entries as captured: characters.lua:186-196 keys data[] by typePath[2].
per_operative("character_narrative", character_id, character_path .. character_id .. "/narrative", { tag = "first",
	data = { { typePath = { "narrative", "events" }, value = { event_old = true } } } })
per_operative("character_narrative", other_id, character_path .. other_id .. "/narrative", { tag = "other", data = {} })
-- Wallet bodies as wallet.lua:14-27 reads them. Synthetic split: plasteel sits in the first
-- operative's wallet, so the reward must pick each currency's captured owner.
per_operative("character_wallets", character_id, wallets_path(character_id), { tag = "first", wallets = {
	{ balance = { type = "plasteel", amount = 10 }, lastTransactionId = 3, owner = character_id },
} })
data.account_wallets = { wallets = {
	{ balance = { type = "credits", amount = 1000 }, lastTransactionId = 7, owner = account_id },
	{ balance = { type = "diamantine", amount = 50 }, lastTransactionId = 2, owner = account_id },
	{ balance = { type = "coins", amount = 5 }, owner = account_id },
} }
manifest.files["account_wallets.json"] = { kind = "http", request_path = account_path .. "/wallets", envelope = { status = 200 } }
data.gear_page_a = {
	_embedded = { items = {
		{ uuid = "gear-1", slots = { "slot_primary" }, masterDataInstance = { id = "weapon" } },
		{ uuid = "gear-3", slots = { "slot_secondary" }, masterDataInstance = { id = "weapon" } },
	} },
	_links = { next = { href = next_page } },
}
data.gear_page_b = { _embedded = { items = {
	{ uuid = "gear-2", slots = { "slot_primary" }, masterDataInstance = { id = "weapon" } },
	{ uuid = "gear-4", slots = { "slot_primary" }, characterId = other_id, masterDataInstance = { id = "weapon" } },
} }, _links = {} }
manifest.files["gear_page_a.json"] = { kind = "http", request_path = first_page, envelope = { status = 200 } }
manifest.files["gear_page_b.json"] = { kind = "http", request_path = next_page, envelope = { status = 200 } }
manifest.files["account.json"].request_path = account_path
manifest.files["master_items_download.json"].request_path = catalogue
manifest.files["stats.json"].request_path = account_path .. "/commendations?includeStats=true&includeAll=false"
manifest.files["commendations.json"].request_path = account_path .. "/commendations?includeStats=false&includeAll=true"
-- Storefronts as store.lua:185-204 fetches them; offers shaped as offer.lua:6-11,54-75 reads them.
local function offer(offer_id, gear_id, master_id, amount)
	return { offerId = offer_id, state = "active", sku = { id = "sku" }, entitlement = { id = "entitlement" },
		description = { gearId = gear_id, id = master_id, type = "weapon", rotation = "day", properties = {},
			overrides = { rarity = 3, traits = {}, perks = {} } },
		price = { id = "price-" .. offer_id, amount = { type = "credits", amount = amount }, priority = 1 } }
end
local function storefront_path(name, id)
	return "/store/storefront/" .. name .. "?personal=true&characterId=" .. id .. "&accountId=" .. account_id
end
local function storefront(name, id, personal)
	per_operative("storefront_" .. name, id, storefront_path(name, id),
		{ name = name, catalog = { id = "catalog-" .. name }, personal = personal, public = {} })
end
storefront("credits_store_veteran", character_id, {
	offer("offer-1", "gear-new", "weapon", 500),
	offer("offer-dear", "gear-dear", "weapon", 100000),
	offer("offer-random", "gear-random", "random-item", 10),
})
storefront("credits_store_zealot", other_id, { offer("offer-other", "gear-other", "weapon", 10) })
storefront("credits_store_bespoke_weapons_veteran", character_id, { offer("offer-bespoke", "gear-bespoke", "weapon", 10) })
local purchase_path = "/store/" .. account_id .. "/wallets/" .. account_id .. "/purchases"
local function buy(target, store_name, offer_id, latest, owner, path)
	return target:title_request(path or purchase_path, { method = "POST", body = { storeName = store_name,
		catalogId = "catalog-" .. store_name, offerId = offer_id, characterId = owner or character_id,
		latestTransactionId = latest, ownedSkus = {} } })
end

local logs = {}
local function log(message) logs[#logs + 1] = message end
local function caller_state() return "StateTitle", "synthetic.lua:1" end
-- Mock store honouring the save.lua contract: commit mutates a deep copy, validates it with the
-- router's validate_state, and only then replaces state and generation. `fail` forces a write failure.
local function mock_store(enabled)
	local store = { enabled = enabled, generation = 0, state = {}, fail = false }
	function store:commit(mutate)
		if not self.enabled then return false, "save disabled" end
		local draft = Router.copy(self.state)
		mutate(draft)
		local ok, problem = Router.validate_state(data, draft)
		if not ok then return false, "invalid state: " .. problem end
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
local router = Router.new(data, manifest, Promise, log, caller_state, mock_store(false))
check(router ~= nil, "valid synthetic dataset refused")
assert(router)
local original_calls = 0
-- Verified transport wrapper methods: backend_manager.lua:369-433,458-483.
local function original_transport()
	original_calls = original_calls + 1
	return Promise.resolved({ body = { official = true } })
end
local backend = { title_request = original_transport, url_request = original_transport }
Router.install(backend, router)
local function rejected(result, message)
	check(result and result.state == "rejected", message)
end
rejected(backend:title_request("/unknown"), "unknown GET escaped boundary")
for _, method in ipairs({ "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS", "CONNECT", "TRACE", "get", "" }) do
	rejected(backend:title_request(account_path, { method = method }), "non-GET title request accepted: " .. method)
	rejected(backend:url_request(catalogue, { method = method }), "non-GET URL request accepted: " .. method)
end
rejected(backend:title_request(account_path, { method = false }), "invalid false method accepted")
rejected(backend:url_request(catalogue, { method = false }), "invalid false URL method accepted")
local first = backend:title_request(account_path)
local second = backend:title_request(account_path, { method = "GET" })
check(first.state == "fulfilled" and first.value.status == 200 and first.value.response_time == 0.125,
	"native value envelope not preserved")
check(first.value.body.characterSlots == 5 and first.value.headers == nil, "body or header exclusion broken")
check(first.value ~= second.value and first.value.body ~= second.value.body, "response tables shared")
first.value.body.rename.forced = true
check(second.value.body.rename.forced == false and data.account.rename.forced == false, "nested response mutation leaked")
rejected(backend:title_request("/data/" .. foreign_id .. "/account"), "unknown account id accepted")
rejected(backend:title_request(character_path .. foreign_id .. "/narrative"), "unknown character id accepted")
rejected(backend:title_request(wallets_path(foreign_id)), "unknown characterId query accepted")
rejected(backend:title_request(account_path .. "?extra=1"), "uncaptured query collapsed")
check(backend:title_request(account_path .. "/commendations?includeAll=false&includeStats=true").state == "fulfilled",
	"query ordering changed route")
rejected(backend:title_request(account_path .. "/commendations?includeStats=true&includeAll=true"), "query distinction lost")
check(backend:title_request(next_page).state == "fulfilled", "captured pagination missing")
rejected(backend:title_request(first_page .. "&cursor=unknown"), "unknown pagination accepted")
check(backend:url_request(catalogue).state == "fulfilled", "exact catalogue URL rejected")
rejected(backend:url_request((catalogue:gsub("catalogue.example", "official.example"))), "other URL host accepted")
rejected(backend:url_request((catalogue:gsub("catalogue.json", "other.json"))), "other catalogue path accepted")
rejected(backend:url_request((catalogue:gsub("a=1&b=2", "b=2&a=1"))), "URL allowlist was normalized instead of exact")
rejected(backend:title_request(catalogue), "URL escaped into title transport")
local character_response = backend:title_request("/fixture/characters")
check(#character_response.value.body.characters == 2 and character_response.value.body.characters[1].id == character_id
	and character_response.value.body.characters[2].id == other_id, "captured operatives not all served")
check(router.authentication().sub == account_id and router.authentication().vivox_token == nil, "auth identity or credential exclusion broken")
-- Per-operative routes serve only the named operative's entry and never fall back to another one.
local narrative = backend:title_request(character_path .. character_id .. "/narrative")
check(narrative.state == "fulfilled" and narrative.value.body.tag == "first", "selected narrative not served")
narrative = backend:title_request(character_path .. other_id .. "/narrative")
check(narrative.state == "fulfilled" and narrative.value.body.tag == "other", "second narrative not served")
local wallets = backend:title_request("/data/" .. account_id .. "/wallets?types=a&characterId=" .. character_id)
check(wallets.state == "fulfilled" and wallets.value.body.tag == "first", "characterId query route not served")
rejected(backend:title_request(wallets_path(other_id)), "operative without entry got another operative's data")
rejected(backend:title_request(character_path .. character_id .. "/narrative?characterId=" .. other_id),
	"conflicting operative ids accepted")
local function core_selection()
	local core = backend:title_request("/fixture/account_core")
	return core.state == "fulfilled" and core.value.body.data[1].value.selected_character
end
-- account.lua:38-46,108-145: selection is a PUT resolving nil; get_selected_character reads core.
local selection = router.select_character(nil, character_id)
check(selection.state == "fulfilled" and selection.value == nil, "unchanged operative selection rejected")
check(logs[#logs]:find("SELECT operative resolved locally (unchanged)", 1, true), "unchanged selection not logged")
selection = router.select_character(nil, other_id)
check(selection.state == "fulfilled" and selection.value == nil, "second captured operative selection rejected")
check(logs[#logs]:find("SELECT operative resolved locally (changed)", 1, true), "changed selection not logged")
check(core_selection() == other_id, "account/data/core does not report the new selection")
check(data.account_core.data[1].value.selected_character == character_id, "selection mutated the dataset")
rejected(router.select_character(nil, foreign_id), "foreign operative selection accepted")
check(core_selection() == other_id, "denied selection changed the selection")

-- A disabled store (no marker) keeps every write denied; only the selection lives in memory.
local function put(target, path, body) return target:title_request(path, { method = "PUT", body = body }) end
local inventory_path = character_path .. character_id .. "/inventory/"
local vocation_path = character_path .. character_id .. "/data/vocation"
local events_path = character_path .. character_id .. "/data/narrative|events"
local stories_path = character_path .. character_id .. "/data/narrative|stories"
rejected(put(backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } }), "disabled store accepted equip")
rejected(put(backend, vocation_path, { data = { talents = "new" } }), "disabled store accepted talents")
rejected(put(backend, events_path, { data = { event_new = "true" } }), "disabled store accepted narrative")
local reward_logs = #logs
router.mission_complete({}, "won", 3, { plasteel = 1, diamantine = 1 })
check(logs[#logs] == "REWARD skipped (save disabled)" and #logs == reward_logs + 1, "disabled store reward not skipped")
rejected(buy(backend, "credits_store_veteran", "offer-1", 7), "disabled store accepted a purchase")
check(logs[#logs] == "REQUEST POST /store/<id>/wallets/<id>/purchases denied (save disabled) state=StateTitle",
	"disabled store purchase not logged")

-- Enabled store: each listed write goes through commit and shows in served reads.
local store = mock_store(true)
local saving = Router.new(data, manifest, Promise, log, caller_state, store)
assert(saving)
local saved_backend = {}
Router.install(saved_backend, saving)
local function served(path)
	local response = saved_backend:title_request(path)
	check(response.state == "fulfilled", "served read rejected")
	return response.value.body
end
local function served_selection() return served("/fixture/account_core").data[1].value.selected_character end
local function served_operative(index) return served("/fixture/characters").characters[index] end
check(saving.select_character(nil, other_id).state == "fulfilled" and store.state.selected_character == other_id
	and store.generation == 1, "selection not committed")
check(served_selection() == other_id, "saved selection not served")
check(logs[#logs] == "SERVE core selected_index=2", "served selection not logged by index")
store.fail = true
rejected(saving.select_character(nil, character_id), "failed selection commit resolved the promise")
check(served_selection() == other_id and store.generation == 1, "failed commit changed the served selection")
rejected(put(saved_backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } }),
	"failed equip commit resolved the promise")
check(served_operative(1).inventory.slot_primary == "gear-1", "failed equip changed the served inventory")
store.fail = false
check(saving.select_character(nil, character_id).state == "fulfilled", "reselection rejected")
-- characters.lua:32-55: equip by instanceId; masterId and unknown or unfitting gear are denied.
local equipped = put(saved_backend, inventory_path, { { instanceId = "gear-2", slotId = "slot_primary" } })
check(equipped.state == "fulfilled" and served_operative(1).inventory.slot_primary == "gear-2", "equip not served")
check(data.characters.characters[1].inventory.slot_primary == "gear-1", "equip mutated the dataset")
local generation = store.generation
rejected(put(saved_backend, inventory_path, { { masterId = "weapon", slotId = "slot_primary" } }), "masterId equip accepted")
rejected(put(saved_backend, inventory_path, { { instanceId = "gear-unknown", slotId = "slot_primary" } }),
	"unknown gear equip accepted")
rejected(put(saved_backend, inventory_path, { { instanceId = "gear-3", slotId = "slot_primary" } }),
	"gear equipped in a slot it does not fit")
rejected(put(saved_backend, inventory_path, { { instanceId = "gear-4", slotId = "slot_primary" } }),
	"another operative's gear equipped")
rejected(put(saved_backend, inventory_path, { { instanceId = "gear-1", slotId = "slot_unknown" } }), "unknown slot equipped")
rejected(put(saved_backend, character_path .. foreign_id .. "/inventory/", { { instanceId = "gear-1", slotId = "slot_primary" } }),
	"foreign operative equip accepted")
rejected(saved_backend:title_request(inventory_path .. "slot_primary", { method = "DELETE" }), "unequip accepted")
check(store.generation == generation and served_operative(1).inventory.slot_primary == "gear-2", "denied equip changed the save")
-- characters.lua:171-176: talents round-trip as opaque packed strings.
check(put(saved_backend, vocation_path, { data = { talents = "new-talents", expertise = "new-expertise" } }).state == "fulfilled",
	"talents write rejected")
check(served_operative(1).vocation.talents == "new-talents" and served_operative(1).vocation.expertise == "new-expertise"
	and served_operative(2).vocation.talents == "other-talents", "talents not served")
rejected(put(saved_backend, vocation_path, { data = { talents = 5 } }), "non-string talents accepted")
rejected(put(saved_backend, vocation_path, { data = { points = "x" } }), "unknown vocation field accepted")
-- characters.lua:205-217: narrative events and stories merge into the served narrative.
check(put(saved_backend, events_path, { data = { event_new = "true" } }).state == "fulfilled", "narrative event rejected")
check(put(saved_backend, stories_path, { data = { story_new = 3 } }).state == "fulfilled", "narrative story rejected")
rejected(put(saved_backend, events_path, { data = { event_bad = "maybe" } }), "invalid narrative event accepted")
local narrative_body = served(character_path .. character_id .. "/narrative")
check(narrative_body.data[1].value.event_old == true and narrative_body.data[1].value.event_new == true
	and narrative_body.data[2].typePath[2] == "stories" and narrative_body.data[2].value.story_new == 3,
	"saved narrative not merged")
check(data["character_narrative." .. character_id].data[2] == nil, "narrative merge mutated the dataset")
-- Every other write stays denied.
generation = store.generation
rejected(put(saved_backend, account_path .. "/data/core", { data = { selected_character = other_id } }), "core PUT accepted")
rejected(saved_backend:title_request(vocation_path, { method = "POST", body = { data = { talents = "x" } } }), "POST accepted")
rejected(put(saved_backend, character_path .. character_id .. "/data/personal", { data = { character_height = 1 } }),
	"unlisted character data accepted")
rejected(saved_backend:url_request(catalogue, { method = "PUT", body = {} }), "URL write accepted")
check(store.generation == generation, "denied write changed the save")
-- Reward hook: FullSolo amounts once per mission; nothing on a loss.
local mission = {}
saving.mission_complete(mission, "won", 3, { plasteel = 25, diamantine = 10 })
check(logs[#logs] == "REWARD won challenge=3 credits=+900 xp=+2250 plasteel=+25 diamantine=+10", "reward not logged")
local function wallet(body, currency)
	for _, entry in ipairs(body.wallets) do
		if entry.balance.type == currency then return entry end
	end
end
local function rewarded_state(credits, diamantine, plasteel, xp, message)
	local account_wallets = served(account_path .. "/wallets")
	local operative_wallets = served(wallets_path(character_id))
	local progression = served("/fixture/progression").progressionInfo[1]
	check(wallet(account_wallets, "credits").balance.amount == credits
		and wallet(account_wallets, "diamantine").balance.amount == diamantine
		and wallet(operative_wallets, "plasteel").balance.amount == plasteel
		and progression.currentXp == xp and progression.currentXpInLevel == xp - 100, message)
end
rewarded_state(1900, 60, 35, 2350, "won mission not credited")
check(wallet(served(account_path .. "/wallets"), "credits").lastTransactionId == 8
	and wallet(served(account_path .. "/wallets"), "coins").lastTransactionId == nil, "transaction ids not advanced")
check(store.state.mission_seq == 1 and served("/fixture/progression").progressionInfo[2].currentXp == 7,
	"reward not applied once to the selected operative")
saving.mission_complete(mission, "won", 3, { plasteel = 25, diamantine = 10 })
rewarded_state(1900, 60, 35, 2350, "same mission rewarded twice")
saving.mission_complete({}, "lost", 3, nil)
rewarded_state(1900, 60, 35, 2350, "lost mission rewarded")
store.fail = true
saving.mission_complete({}, "won", 1, { plasteel = 0, diamantine = 0 })
check(logs[#logs] == "REWARD failed (save write failed)", "failed reward not logged")
rewarded_state(1900, 60, 35, 2350, "failed reward commit changed the save")
store.fail = false
saving.mission_complete({}, "won", 9, { plasteel = 0, diamantine = 0 })
check(logs[#logs] == "REWARD won challenge=9 credits=+1800 xp=+4500 plasteel=+0 diamantine=+0", "challenge not clamped")
rewarded_state(3700, 60, 35, 6850, "second mission not credited")
check(store.state.mission_seq == 2, "mission sequence not advanced")
-- Vendor purchases: pre-rolled personal offers only, debited from the account wallet.
local function credits_state()
	local credits = wallet(served(account_path .. "/wallets"), "credits")
	return credits.balance.amount, credits.lastTransactionId
end
local function served_gear(uuid)
	for _, item in ipairs(served(next_page)._embedded.items) do
		if item.uuid == uuid then return item end
	end
end
local function served_offer(offer_id)
	for _, entry in ipairs(served(storefront_path("credits_store_veteran", character_id)).personal) do
		if entry.offerId == offer_id then return entry end
	end
end
local function unchanged(amount, transaction, generation_before, state, message)
	local served_amount, served_transaction = credits_state()
	check(served_amount == amount and served_transaction == transaction and store.generation == generation_before
		and served_offer("offer-1").state == state and (served_gear("gear-new") ~= nil) == (state == "owned"), message)
end
generation = store.generation
store.fail = true
rejected(buy(saved_backend, "credits_store_veteran", "offer-1", 9), "failed purchase commit resolved the promise")
unchanged(3700, 9, generation, "active", "failed purchase commit changed the served state")
store.fail = false
rejected(buy(saved_backend, "credits_store_veteran", "offer-1", 8), "stale transaction id accepted")
check(logs[#logs]:find("denied (stale transaction)", 1, true), "stale transaction reason not logged")
unchanged(3700, 9, generation, "active", "stale purchase changed the served state")
local bought = buy(saved_backend, "credits_store_veteran", "offer-1", 9)
local result = bought.state == "fulfilled" and bought.value.body
local item = result and result.items[1]
check(result and result.amount.amount == 500 and result.amount.type == "credits" and result.offer.state == "owned"
	and #result.items == 1 and item.gearId == "gear-new" and item.uuid == "gear-new" and item.characterId == character_id
	and item.slots[1] == "slot_primary" and item.masterDataInstance.id == "weapon"
	and item.masterDataInstance.overrides.rarity == 3, "purchase response not as offer.lua reads it")
check(logs[#logs] == "REQUEST POST /store/<id>/wallets/<id>/purchases saved state=StateTitle", "purchase not logged")
unchanged(3200, 10, generation + 1, "owned", "purchase not served")
local added = served_gear("gear-new")
check(added and added.characterId == character_id and added.masterDataInstance.id == "weapon" and added.slots[1] == "slot_primary",
	"purchased gear served without its fields")
check(data["storefront_credits_store_veteran." .. character_id].personal[1].state == "active"
	and #data.gear_page_b._embedded.items == 2, "purchase mutated the dataset")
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
	check(logs[#logs] == "REQUEST POST /store/<id>/wallets/<id>/purchases denied (" .. reason .. ") state=StateTitle",
		"purchase denial not logged: " .. reason)
	unchanged(3200, 10, generation, "owned", "denied purchase changed the served state: " .. reason)
end
rejected(saved_backend:title_request(purchase_path, { method = "POST", body = { storeName = "credits_store_veteran",
	catalogId = "catalog-credits_store_veteran", priceId = "price-offer-dear", characterId = character_id,
	latestTransactionId = 10 } }), "public offer purchase accepted")
rejected(buy(saved_backend, "credits_store_veteran", "offer-dear", 10, nil,
	"/store/" .. account_id .. "/wallets/" .. character_id .. "/purchases"), "operative wallet purchase accepted")
unchanged(3200, 10, generation, "owned", "denied purchase changed the served state")
check(put(saved_backend, inventory_path, { { instanceId = "gear-new", slotId = "slot_primary" } }).state == "fulfilled"
	and served_operative(1).inventory.slot_primary == "gear-new", "purchased gear not equippable")
-- validate_state guards the save file itself.
check(Router.validate_state(data, store.state), "committed state invalid")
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
	{ purchased_offers = { ["offer-random"] = true } },
	{ purchased_offers = { ["offer-1"] = "yes" } },
	{ characters = { [character_id] = { inventory = { slot_primary = "gear-new" } } } },
	{ gear_added = { ["gear-new"] = { characterId = character_id, slots = { "slot_primary" },
		masterDataInstance = { id = "weapon", overrides = {} } } } },
	{ purchased_offers = { ["offer-1"] = true }, gear_added = { ["gear-1"] = { characterId = character_id,
		slots = { "slot_primary" }, masterDataInstance = { id = "weapon", overrides = {} } } } },
	{ purchased_offers = { ["offer-1"] = true }, gear_added = { ["gear-new"] = { characterId = other_id,
		slots = { "slot_primary" }, masterDataInstance = { id = "weapon", overrides = {} } } } },
}) do
	check(not Router.validate_state(data, bad), "invalid saved state accepted")
end

-- A foreign entity URL present in a manifest must still fail, not become a wildcard identity.
local foreign_manifest = Router.copy(manifest)
foreign_manifest.files["account.json"].request_path = "/data/" .. foreign_id .. "/account"
local foreign_router = Router.new(data, foreign_manifest, Promise, log, caller_state, mock_store(false))
assert(foreign_router)
rejected(foreign_router:title_request(foreign_manifest.files["account.json"].request_path), "foreign manifest entity accepted")

for _, damaged in ipairs({ "<redacted>", "<opaque len=132>", "<cycle>" }) do
	local broken = Router.copy(data)
	broken.characters.characters[1].vocation.talents = damaged
	local valid = Router.validate(broken, manifest)
	check(not valid, "required damaged talents accepted: " .. damaged)
	check(Router.new(broken, manifest, Promise, log, caller_state) == nil, "damaged data constructed a router")
end
local missing = Router.copy(data)
missing.authentication.sub = nil
check(not Router.validate(missing, manifest), "missing required identity accepted")
missing = Router.copy(data)
missing.characters.characters[1].vocation.talents = nil
check(not Router.validate(missing, manifest), "missing required talents accepted")
missing = Router.copy(data)
missing.gear_page_b = nil
check(not Router.validate(missing, manifest), "missing pagination page accepted")
missing = Router.copy(data)
missing.account_legal.data[1].value.privacy_policy = nil
check(not Router.validate(missing, manifest), "missing legal privacy_policy accepted")
-- Every captured operative must pass the selected operative's checks.
missing = Router.copy(data)
missing.characters.characters[2].archetype = nil
check(not Router.validate(missing, manifest), "malformed second operative accepted")
check(Router.new(missing, manifest, Promise, log, caller_state) == nil, "malformed second operative constructed a router")
missing = Router.copy(data)
missing.characters.characters[2].vocation.talents = "<opaque len=99>"
check(not Router.validate(missing, manifest), "damaged second operative talents accepted")
missing = Router.copy(data)
missing.gear_page_b._embedded.items = {}
check(not Router.validate(missing, manifest), "second operative missing gear accepted")
missing = Router.copy(data)
missing.progression.progressionInfo[2] = nil
check(not Router.validate(missing, manifest), "second operative missing progression accepted")
missing = Router.copy(data)
missing["character_narrative." .. character_id] = nil
check(not Router.validate(missing, manifest), "missing selected narrative accepted")
missing = Router.copy(data)
missing["character_narrative." .. other_id] = nil
check(Router.validate(missing, manifest), "optional second narrative required")
local keyed_manifest = Router.copy(manifest)
keyed_manifest.files["character_narrative." .. other_id .. ".json"].request_path = character_path .. character_id .. "/narrative"
check(not Router.validate(data, keyed_manifest), "per-operative entry keyed to another operative accepted")
missing = Router.copy(data)
missing["character_wallets." .. foreign_id] = { wallets = {} }
keyed_manifest = Router.copy(manifest)
keyed_manifest.files["character_wallets." .. foreign_id .. ".json"] = {
	kind = "http", request_path = wallets_path(foreign_id), envelope = { status = 200 } }
check(not Router.validate(missing, keyed_manifest), "per-operative entry of an uncaptured operative accepted")
keyed_manifest = Router.copy(manifest)
keyed_manifest.files["account.json"].request_path = account_path .. "?characterId=" .. other_id
check(not Router.validate(data, keyed_manifest), "unkeyed entry naming an operative accepted")
local damaged = Router.copy(data)
damaged.authentication.sub = "<redacted>"
damaged.characters.characters[1].vocation.talents = "<opaque len=132>"
damaged.master_items_download.weapon.name = "<redacted>"
local valid, issues = Router.validate(damaged, manifest)
local reported = table.concat(issues, "\n")
check(not valid and reported:find("authentication/sub redacted", 1, true)
	and reported:find("characters/selected/vocation/talents opaque", 1, true)
	and reported:find("master_items_download/weapon/name redacted", 1, true),
	"validation did not collect all damaged fields in one pass")

-- Player-journey GETs (mission_board.lua:225-292,336-386; characters.lua:382 builds narrative|events
-- via make_account_title_request). Loaded through Router.load; each serves its own operative only.
local journey_data, journey_manifest = Router.copy(data), Router.copy(manifest)
local journey_suffixes = {
	character_difficulty = "/difficulty", character_access = "/access",
	character_journey_skip = "/campaigns/player-journey/skip", character_narrative_events = "/data/narrative|events",
}
for name, suffix in pairs(journey_suffixes) do
	journey_data[name .. "." .. character_id] = { tag = name, data = {} }
	journey_manifest.files[name .. "." .. character_id .. ".json"] = {
		kind = "http", request_path = character_path .. character_id .. suffix, envelope = { status = 200 } }
end
journey_data.campaigns = { campaigns = { "synthetic" } }
journey_manifest.files["campaigns.json"] = { kind = "http", request_path = "/data/campaigns", envelope = { status = 200 } }
local function reader(source, source_manifest)
	return function(filename)
		if filename == "manifest.json" then return source_manifest end
		return source[(filename:gsub("%.json$", ""))]
	end
end
local loaded, loaded_manifest = Router.load(reader(journey_data, journey_manifest))
local journey = Router.new(loaded, loaded_manifest, Promise, log, caller_state, mock_store(false))
check(journey ~= nil, "dataset with journey entries refused")
assert(journey)
for name, suffix in pairs(journey_suffixes) do
	local response = journey:title_request(character_path .. character_id .. suffix)
	check(response.state == "fulfilled" and response.value.body.tag == name, "journey entry not served: " .. name)
	rejected(journey:title_request(character_path .. other_id .. suffix), "journey entry served another operative: " .. name)
	rejected(backend:title_request(character_path .. character_id .. suffix), "journey entry served without capture: " .. name)
end
local campaigns = journey:title_request("/data/campaigns")
check(campaigns.state == "fulfilled" and campaigns.value.body.campaigns[1] == "synthetic", "captured campaigns not served")
-- Saved narrative events show in the narrative|events GET (mission_board.lua:266-277 reads them).
local journey_store = mock_store(true)
local journey_saving = Router.new(loaded, loaded_manifest, Promise, log, caller_state, journey_store)
assert(journey_saving)
local journey_events = character_path .. character_id .. "/data/narrative|events"
check(put(journey_saving, journey_events, { data = { player_journey_option_popup = "true" } }).state == "fulfilled",
	"journey popup event rejected")
local events_body = journey_saving:title_request(journey_events).value.body
check(events_body.data[1].typePath[2] == "events" and events_body.data[1].value.player_journey_option_popup == true
	and events_body.data[2] == nil, "saved events not served on narrative|events")
-- A dataset without the journey entries still loads; their GETs stay denied.
loaded, loaded_manifest = Router.load(reader(data, manifest))
check(loaded.campaigns == nil and Router.validate(loaded, loaded_manifest), "dataset without journey entries refused")
local plain = Router.new(loaded, loaded_manifest, Promise, log, caller_state, mock_store(false))
assert(plain)
rejected(plain:title_request("/data/campaigns"), "uncaptured campaigns served")
check(original_calls == 0, "original transport called")
for _, line in ipairs(logs) do
	check(not line:find(account_id, 1, true) and not line:find(character_id, 1, true)
		and not line:find(other_id, 1, true), "identity leaked into log")
end

-- Exercise every installed producer denial using only verified class methods. References
-- below are scripts/managers/<path> at ba6c148f, also cited next to each early.lua hook.
local guards = {
	GRPCManager = { "connect_to_immaterium", "update" }, -- grpc/grpc_manager.lua:28,75
	PartyImmateriumManager = { "start", "update" }, -- party_immaterium/party_immaterium_manager.lua:246,930
	PresenceManager = { "initialize", "update", "_update_platform_presence", "_delete_platform_presence" }, -- presence/presence_manager.lua:75,428,711,731
	PresenceEntryImmaterium = { "start_stream", "first_update_promise" }, -- presence/presence_entry_immaterium.lua:90,78
	RegionLatencyService = { "reload_cache" }, -- data_service/services/region_latency_service.lua:33
	PingManager = { "ping", "update" }, -- ping/ping_manager.lua:10,24
	LiveEventManager = { "refresh", "update" }, -- live_event/live_event_manager.lua:636,407
	DLCManager = { "initialize", "update" }, -- dlc/dlc_manager.lua:37,431
	ChatManager = { "initialize", "login", "update" }, -- chat/chat_manager.lua:84,126,286
	TelemetryManager = { "update", "register_event", "post_batch" }, -- telemetry/telemetry_manager.lua:84,100,152
	SaveManager = { "queue_save", "save" }, -- save/save_manager.lua:69,77
	SteamPlatformAchievement = { "unlock", "set_progress" }, -- achievements/platforms/steam_platform_achievement.lua:33,49
}
local producer_calls = 0
local function original_producer() producer_calls = producer_calls + 1 end
-- CLASSES registry: foundation/utilities/class.lua:58-74; verified class method tables above.
CLASSES = {}
for name, methods in pairs(guards) do
	CLASSES[name] = {}
	for _, method in ipairs(methods) do CLASSES[name][method] = original_producer end
end
-- state_title.lua:441-527,632-641: original return values and sync flag are preserved.
CLASSES.StateTitle = { update = function() return "preserved", 17 end }
local backend_class = {}
for _, method in ipairs({ "authenticate", "title_request", "url_request", "send_telemetry_events",
	"authenticated", "account_id", "update", "sync_time" }) do
	-- foundation/managers/backend/backend_manager.lua:57,73,228,365,369,435,458,493.
	backend_class[method] = original_transport
end
local account_class = { signin = original_producer } -- account_service.lua:73-202.
-- backend/account.lua:38-42: the selection client that StateMainMenu continue awaits.
local account_client = { set_selected_character = original_transport }
-- multiplayer/multiplayer_session_manager.lua:146-154 starts the hub session boot.
local session_class = { party_immaterium_hot_join_hub_server = original_producer }
package.loaded["scripts/foundation/utilities/promise"] = Promise
package.loaded["scripts/foundation/managers/backend/backend_manager"] = backend_class
package.loaded["scripts/managers/data_service/services/account_service"] = account_class
package.loaded["scripts/backend/account"] = account_client
package.loaded["scripts/managers/multiplayer/multiplayer_session_manager"] = session_class
-- game_mode_coop_complete_objective.lua:153-161: the original still runs after the reward.
local completed = {}
local game_mode_class = { _gamemode_complete = function(_, mission_result) completed[#completed + 1] = mission_result end }
package.loaded["scripts/managers/game_mode/game_modes/game_mode_coop_complete_objective"] = game_mode_class
-- Engine members the reward hook reads: difficulty_manager.lua:68-70; hud_element_tactical_overlay.lua:2035-2044
-- (extension:system, pickup_system.lua:1215 get_collected_materials, backend_manager.lua:611 session_setting).
local wallet_invalidations = 0
local collected = { plasteel = { small = 2, large = 1 }, diamantine = { small = 1, large = 0 } }
local material_values = { plasteel = { small = 5, large = 20 }, diamantine = { small = 3, large = 9 } }
Managers = { -- luacheck: ignore 121
	state = {
		difficulty = { get_challenge = function() return 2 end },
		extension = { system = function(_, name)
			return name == "pickup_system" and { get_collected_materials = function() return collected end } or nil
		end },
	},
	backend = { session_setting = function(_, root, material, size, field)
		return root == "craftingMaterials" and field == "value" and material_values[material][size] or nil
	end },
	-- store_service.lua:421-429: the wallet cache the hub drops after a mission (mechanism_hub.lua:120).
	data_service = { store = { invalidate_wallets_cache = function() wallet_invalidations = wallet_invalidations + 1 end } },
}
-- save.lua contract: Save.open(io, json, dir, binding, validate_state, log) -> store | nil, refusal.
local early_store = mock_store(true)
local save_opens, save_refused = {}, false
local Save = { open = function(io, json, dir, binding, validate_state, save_log)
	save_opens[#save_opens + 1] = { io = io, json = json, dir = dir, binding = binding, validate_state = validate_state,
		log = save_log }
	if save_refused then return nil, "binding mismatch" end
	return early_store
end }
-- DML binaries/mod_loader:19-33,145-147,198-201: retained io/debug and file loader.
Mods = { lua = { debug = debug, io = { open = function(path)
	local filename = path:match("([^/]+)$")
	return { read = function() return filename end, close = function() end }
end } }, file = { dofile = function(path) return path:match("/save$") and Save or Router end } }
-- Global cjson.decode: backend_manager.lua:244. Decoder mock maps synthetic filenames.
cjson = { decode = function(filename)
	return filename == "manifest.json" and manifest or data[filename:gsub("%.json$", "")]
end }
Backend = { is_authenticated = function() return false end } -- backend_manager.lua:58,312.
local saved_print = print
print = log
dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
for name, methods in pairs(guards) do
	for _, method in ipairs(methods) do CLASSES[name][method](CLASSES[name]) end
end
check(producer_calls == 0, "disabled producer called its original")
check(account_class.signin ~= original_producer, "local sign-in orchestration not installed")
local title_result, title_param = CLASSES.StateTitle.update({ _backend_data_synced = false }, 0.01, 1)
check(title_result == "preserved" and title_param == 17, "title observation changed return values")
backend_class:update(0.01, 1)
backend_class:sync_time(1)
rejected(backend_class:send_telemetry_events({}), "telemetry transport accepted")
local auth = backend_class:authenticate()
check(auth.state == "fulfilled" and backend_class:authenticated() and backend_class:account_id() == account_id,
	"local identity accessors unavailable")
check(account_client:set_selected_character(character_id).state == "fulfilled", "selection hook not installed")
local opened = save_opens[1]
check(#save_opens == 1 and opened.io == Mods.lua.io and opened.json.decode == cjson.decode
	and opened.dir == "./../mods/FullSoloSave/" and opened.binding.capture_sha256 == manifest.capture_sha256
	and opened.binding.account_sub == account_id and type(opened.log) == "function", "store opened with wrong arguments")
check(opened.validate_state({}) and not opened.validate_state({ selected_character = foreign_id }),
	"store got no router state validation")
-- Reward hook: tactical-overlay material count, difficulty challenge, once per mission, original preserved.
local mode = {}
game_mode_class._gamemode_complete(mode, "won", nil)
check(logs[#logs] == "[FullSoloOffline] REWARD won challenge=2 credits=+600 xp=+1500 plasteel=+30 diamantine=+3"
	and completed[1] == "won" and wallet_invalidations == 1, "reward hook did not credit the won mission")
game_mode_class._gamemode_complete(mode, "won", nil)
game_mode_class._gamemode_complete({}, "lost", nil)
check(early_store.state.mission_seq == 1 and early_store.state.wallets[account_id].credits.amount == 1600
	and completed[2] == "won" and completed[3] == "lost", "reward hook repeated a mission or rewarded a loss")
check(wallet_invalidations == 1, "wallet cache dropped without a committed reward")
-- A failed reward commit leaves the cached wallets alone.
early_store.fail = true
game_mode_class._gamemode_complete({}, "won", nil)
early_store.fail = false
check(wallet_invalidations == 1 and completed[4] == "won", "failed reward dropped the wallet cache")
local left_reason
local session = { _session = {}, leave = function(_, reason) left_reason = reason end }
check(session_class.party_immaterium_hot_join_hub_server(session) == session._session
	and left_reason == "exit_to_main_menu" and producer_calls == 0, "mission exit tried the hub")
check(original_calls == 0, "early hooks called original transport")
-- A refused local save (binding mismatch, both slots damaged) stops startup like a damaged dataset.
save_refused = true
dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
check(logs[#logs] == "[FullSoloOffline] STARTUP refused: local save unavailable; native auth remains inactive",
	"save refusal not logged")
rejected(backend_class:authenticate(), "refused save retained authentication")
rejected(backend_class:title_request(account_path), "refused save retained title transport")
check(not backend_class:authenticated(), "refused save retained identity")
save_refused = false
-- Failed data loading keeps the preinstalled auth/transport denials, not the last router.
cjson.decode = function() return nil end
local opens_before = #save_opens
dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
rejected(backend_class:authenticate(), "missing dataset retained authentication")
rejected(backend_class:title_request(account_path), "missing dataset retained title transport")
rejected(backend_class:url_request(catalogue), "missing dataset retained URL transport")
check(not backend_class:authenticated() and backend_class:account_id() == nil, "missing dataset retained identity")
check(original_calls == 0, "failed data load called original transport")
check(#save_opens == opens_before, "store opened for an invalid dataset")
for _, line in ipairs(logs) do
	check(not line:find(account_id, 1, true) and not line:find(character_id, 1, true)
		and not line:find(other_id, 1, true), "identity leaked into log")
end
-- Load-bearing mutation reasoning: removing the routing denial branch fulfills unknown
-- requests; removing validation creates a router for damaged data; removing any producer
-- hook increments producer_calls. The assertions above exercise those behaviors directly.
print = saved_print
if failures > 0 then os.exit(1) end
print("offline router: ok")

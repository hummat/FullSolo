-- The synthetic dataset, mock store and request helpers the offline router specs share. Each call builds a
-- fresh fixture; pass busted's `assert`, which the helpers use and a dofile'd chunk does not see.
-- Only synthetic data. No account exports or original transport are opened.
return function(assert)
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
	local function rejected(result, message)
		assert.is_true(result and result.state == "rejected", message)
	end
	local function put(target, path, body)
		return target:title_request(path, { method = "PUT", body = body })
	end
	local function has_log(line)
		for _, entry in ipairs(logs) do
			if entry == line then
				return true
			end
		end
		return false
	end
	-- Weapon mastery and penance tracks (tracks.lua:18-52,98-104): account-level GETs whose paths name
	-- track ids, which are neither the account nor an operative.
	local track_id = "3333cccc-3333-3333-3333-333333333333"
	local uncaptured_track = "4444dddd-4444-4444-4444-444444444444"
	local trackstate_path = "/data/" .. account_id .. "/trackstate"
	local track_paths = {
		mastery_tracks = "/tracks/category/mastery",
		track_states = trackstate_path,
		["track_" .. track_id] = "/tracks/" .. track_id,
		["track_state_" .. track_id] = trackstate_path .. "/" .. track_id .. "?errorOnEmpty=false",
	}
	local function add_tracks(source, source_manifest)
		for name, path in pairs(track_paths) do
			source[name] = { tag = name }
			source_manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
		end
	end
	local function reader(source, source_manifest)
		return function(filename)
			if filename == "manifest.json" then
				return source_manifest
			end
			return source[(filename:gsub("%.json$", ""))]
		end
	end
	local function curve_dataset(needed)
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
	local function progression_entry(target, id)
		for _, entry in ipairs(target:title_request("/fixture/progression").value.body.progressionInfo) do
			if entry.id == id then
				return entry
			end
		end
	end
	-- The list entry as served, also checking the single-entry GET (progression.lua:24-41) serves the same.
	local function leveled(target, id, level, xp, in_level, needed, message)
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
	local function reward(target, challenge)
		return target.mission_complete({}, "won", challenge, { plasteel = 0, diamantine = 0 })
	end
	-- No log line so far names the captured account or one of its operatives.
	local function ids_unlogged()
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true)
					and not line:find(character_id, 1, true)
					and not line:find(other_id, 1, true),
				"identity leaked into log"
			)
		end
	end
	return {
		Router = Router,
		Creation = Creation,
		Promise = Promise,
		account_id = account_id,
		character_id = character_id,
		other_id = other_id,
		foreign_id = foreign_id,
		character_path = character_path,
		wallets_path = wallets_path,
		account_path = account_path,
		catalogue = catalogue,
		first_page = first_page,
		next_page = next_page,
		data = data,
		manifest = manifest,
		per_operative = per_operative,
		offer = offer,
		storefront_path = storefront_path,
		storefront = storefront,
		purchase_path = purchase_path,
		buy = buy,
		logs = logs,
		log = log,
		caller_state = caller_state,
		mock_store = mock_store,
		rejected = rejected,
		put = put,
		has_log = has_log,
		track_id = track_id,
		uncaptured_track = uncaptured_track,
		trackstate_path = trackstate_path,
		track_paths = track_paths,
		add_tracks = add_tracks,
		reader = reader,
		curve_dataset = curve_dataset,
		progression_entry = progression_entry,
		leveled = leveled,
		reward = reward,
		ids_unlogged = ids_unlogged,
	}
end

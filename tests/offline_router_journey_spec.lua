-- Run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/offline_router_journey_spec.lua.
-- The offline router (tests/offline_router_fixture.lua): player-journey GETs, captured currencies and tracks, the hub
-- circumstance and leveling along a curve.
-- Only synthetic data. No account exports or original transport are opened.
describe("offline router", function()
	local fixture = dofile("tests/offline_router_fixture.lua")(assert)
	local Router = fixture.Router
	local Promise = fixture.Promise
	local account_id = fixture.account_id
	local character_id = fixture.character_id
	local other_id = fixture.other_id
	local character_path = fixture.character_path
	local data = fixture.data
	local manifest = fixture.manifest
	local logs = fixture.logs
	local log = fixture.log
	local caller_state = fixture.caller_state
	local mock_store = fixture.mock_store
	local rejected = fixture.rejected
	local put = fixture.put
	local has_log = fixture.has_log
	local track_id = fixture.track_id
	local uncaptured_track = fixture.uncaptured_track
	local trackstate_path = fixture.trackstate_path
	local track_paths = fixture.track_paths
	local add_tracks = fixture.add_tracks
	local reader = fixture.reader
	local curve_dataset = fixture.curve_dataset
	local progression_entry = fixture.progression_entry
	local leveled = fixture.leveled
	local reward = fixture.reward
	-- The game's own transport, which the router must never call.
	local original_calls = 0
	local function original_transport()
		original_calls = original_calls + 1
		return Promise.resolved({ body = { official = true } })
	end
	-- The base dataset's router behind that transport, as offline_router_spec installs it.
	local backend = { title_request = original_transport, url_request = original_transport }
	Router.install(backend, Router.new(data, manifest, Promise, log, caller_state, mock_store(false)))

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
		add_tracks(journey_data, journey_manifest)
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

	-- An operative created or deleted during the recorded session has entries but no place in the list.
	it("leaves out the entries of an operative the recorded list lacks", function()
		local source, source_manifest = Router.copy(data), Router.copy(manifest)
		local stray = "5555eeee-5555-4555-8555-555555555555"
		source["character_access." .. stray] = { data = {} }
		source_manifest.files["character_access." .. stray .. ".json"] = {
			kind = "http",
			request_path = character_path .. stray .. "/access",
			envelope = { status = 200 },
		}
		assert.is_true(not Router.validate(source, source_manifest), "fixture entry is not a stray one")
		local router = Router.new(
			(Router.load(reader(source, source_manifest))),
			source_manifest,
			Promise,
			log,
			caller_state,
			mock_store(false)
		)
		assert(router, "a recording that created or deleted an operative refused")
		rejected(router:title_request(character_path .. stray .. "/access"), "stray operative served")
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

	local curve_data, curve_manifest
	-- Leveling along a synthetic cumulative curve (progression.lua:12-16; end_view.lua:1227-1237). The
	-- second operative has no captured entry, as a newly created one (profile_utils.lua:80-82).
	it("levels operatives along a synthetic cumulative curve", function()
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
end)

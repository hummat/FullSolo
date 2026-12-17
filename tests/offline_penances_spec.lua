-- Run from the repository root with busted on LuaJIT: busted tests/offline_penances_spec.lua.
-- Issue #11: penance progress saved from PATCH /commendations and served back after a restart, penance
-- reward claims and penance track tier claims, through the router and the local save. Only synthetic data.
dofile("tests/dml.lua")
local Router = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/router.lua")
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local Creation = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/creation.lua")
local Stores = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua")

-- Verified Promise constructors and settled fields: promise.lua:66-72,480-494.
local Promise = {
	resolved = function(value)
		return { state = "fulfilled", value = value }
	end,
	rejected = function(value)
		return { state = "rejected", value = value }
	end,
}
local function id(n)
	return string.format("00000000-0000-0000-0000-%012x", n)
end
local account_id, veteran_id = id(1), id(2)
local penance_track = "dec942ce-b6ba-439c-95e2-022c5d71394d" -- achievements_manager.lua:679
local page = "/v2/data/" .. account_id .. "/account/gear?limit=500"
local commendations_path = "/data/" .. account_id .. "/account/commendations?includeAll=true&includeStats=false"
local stats_path = "/data/" .. account_id .. "/account/commendations?includeAll=false&includeStats=true"
local track_state_path = "/data/" .. account_id .. "/trackstate/" .. penance_track .. "?errorOnEmpty=false"
local rewards_path = "/data/" .. account_id .. "/account/rewards/"
local tier_path = "/data/" .. account_id .. "/tracks/" .. penance_track .. "/tiers/"
local data, manifest = {}, { capture_sha256 = string.rep("a", 64), manifest_sha256 = string.rep("b", 64), files = {} }
local function entry(name, path, body)
	data[name] = body
	manifest.files[name .. ".json"] = { kind = "http", request_path = path, envelope = { status = 200 } }
end
for _, name in ipairs(Router.required) do
	entry(name, "/fixture/" .. name, {})
end
manifest.files["authentication.json"] = { kind = "promise" }
manifest.files["selected_character.json"] = { kind = "promise" }
data.authentication = { sub = account_id, account_name = "synthetic" }
data.selected_character = veteran_id
data.account = { sub = account_id, characterSlots = 5, rename = {} }
data.account_core = {
	data = {
		{
			typePath = { "core" },
			value = {
				selected_character = veteran_id,
				has_created_first_character = true,
				has_completed_onboarding = true,
			},
		},
	},
}
data.account_legal = { data = { { typePath = { "legal" }, value = { privacy_policy = 1 } } } }
data.account_migrations = { status = {} }
data.characters = {
	characters = {
		{
			id = veteran_id,
			archetype = "veteran",
			inventory = { slot_primary = "gear-1" },
			name = "a",
			gender = "male",
			selected_voice = "v",
			character_height = 1,
			lore = {},
		},
	},
}
data.progression = {
	progressionInfo = {
		{
			id = veteran_id,
			type = "character",
			currentLevel = 1,
			talentPoints = 0,
			expertisePoints = 0,
			currentXp = 0,
			currentXpInLevel = 0,
			neededXpForNextLevel = 1000,
		},
	},
}
data.master_items_metadata = { playerItems = { href = "https://catalogue.example/c.json", version = "v" } }
manifest.files["master_items_download.json"].request_path = "https://catalogue.example/c.json"
data.game_settings = { properties = {} }
data.version_status = { allowed = true }
entry(
	"character_narrative." .. veteran_id,
	"/data/" .. account_id .. "/characters/" .. veteran_id .. "/narrative",
	{ data = {} }
)
data.crafting_costs = { costs = { weapon = {}, gadget = {} } }
data.crafting_mastery_settings = { extractMastery = {} }
entry("gear_page_a", page, {
	_embedded = {
		items = {
			{ uuid = "gear-1", slots = { "slot_primary" }, masterDataInstance = { id = "shivs" } },
		},
	},
	_links = {},
})
local frame, trinket, track_frame, track_trinket = "frame_a", "trinket_a", "frame_b", "trinket_b"
data.master_items_download = {
	shivs = { slots = { "slot_primary" } },
	[frame] = { slots = { "slot_portrait_frame" } },
	[trinket] = { slots = { "slot_trinket_1", "slot_trinket_1" } },
	[track_frame] = { slots = { "slot_portrait_frame" } },
	[track_trinket] = { slots = { "slot_trinket_1" } },
}

-- The commendations GET with includeAll (achievements_manager.lua:330-363) and the stats GET
-- (stats_manager.lua:254-270), in the captured entry shapes.
local function item(master)
	return { masterId = master, rewardType = "item" }
end
entry("commendations", commendations_path, {
	commendations = {
		{ id = "missions_1", complete = false, trigger = "server", score = 10, rewards = { item(frame) } },
		{ id = "missions_2", complete = false, trigger = "server", score = 20, rewards = {} },
		{
			id = "missions_3",
			complete = false,
			trigger = "server",
			score = 5,
			rewards = { item(trinket), item(frame) },
		},
		{ id = "backend_1", complete = false, trigger = "backend", score = 10, rewards = { item(frame) } },
		{ id = "done_1", complete = true, trigger = "server", score = 40, rewards = { item(frame) } },
	},
})
entry("stats", stats_path, { stats = { { stat = "missions", value = 3 } }, commendations = {} })
-- The penance track (tracks.lua:46-52) and its state (tracks.lua:18-44): tier 0 claimed online,
-- tier 1 reached at 50 xp, tier 2 at 100.
local function tier(xp, master)
	return { xpLimit = xp, rewards = { reward_1 = { id = master, type = "item", characterLocked = false } } }
end
entry(
	"track_" .. penance_track,
	"/tracks/" .. penance_track,
	{ id = penance_track, tiers = { tier(0, frame), tier(50, track_frame), tier(100, track_trinket) } }
)
entry("track_state_" .. penance_track, track_state_path, {
	track = {
		id = penance_track,
		claims = { ["0"] = { "reward_1" } },
		state = { xpTracked = 45, rewarded = 0, rewardedNodes = {} },
	},
})

local issued = 0
local function new_id()
	issued = issued + 1
	return string.format("00000000-0000-4000-8000-%012x", 0x2000 + issued)
end
local function game_require(path)
	error("unexpected require " .. path)
end
local creation = Creation.new(game_require, new_id)
local stores = Stores.new(game_require, new_id, function()
	return 0
end)

-- Deterministic Lua-literal codec and in-memory io standing in for cjson and the game's io
-- (tests/offline_save_spec.lua), so every write goes through Save's validation, write and reload.
local function encode(value)
	local kind = type(value)
	if kind == "string" then
		return string.format("%q", value)
	end
	if kind == "number" then
		return string.format("%.17g", value)
	end
	if kind == "boolean" then
		return tostring(value)
	end
	if kind ~= "table" then
		error("cannot encode " .. kind)
	end
	local keys = {}
	for key in pairs(value) do
		keys[#keys + 1] = key
	end
	table.sort(keys, function(x, y)
		return tostring(x) < tostring(y)
	end)
	local parts = {}
	for _, key in ipairs(keys) do
		parts[#parts + 1] = "[" .. encode(key) .. "]=" .. encode(value[key])
	end
	return "{" .. table.concat(parts, ",") .. "}"
end
local function decode(bytes)
	local chunk = assert(loadstring("return " .. bytes))
	setfenv(chunk, {})
	return chunk()
end
local dir = "./../mods/FullSoloSave/"
local files = { [dir .. "FULLSOLO_SAVE"] = "fullsolo-local-save" }
local mock_io = {
	open = function(path, mode)
		if mode == "wb" then
			local buffer = {}
			files[path] = ""
			return {
				write = function(_, bytes)
					buffer[#buffer + 1] = bytes
					files[path] = table.concat(buffer)
					return true
				end,
				close = function()
					return true
				end,
			}
		end
		if files[path] == nil then
			return nil, "missing"
		end
		local bytes = files[path]
		return {
			read = function()
				return bytes
			end,
			close = function()
				return true
			end,
		}
	end,
}
local binding = { capture_sha256 = manifest.capture_sha256, account_sub = account_id }
local logs = {}
local function log(message)
	logs[#logs + 1] = message
end
local function caller_state()
	return "StateMainMenu", "synthetic.lua:1"
end
local store, router
-- A cold restart: Save.open and Router.new as early.lua calls them.
local function open()
	store = assert(Save.open(
		mock_io,
		{ encode = encode, decode = decode },
		dir,
		binding,
		function(state)
			return Router.validate_state(data, state, creation)
		end,
		log,
		function(state)
			return Router.migrate_gear_ids(data, state, Stores.gear_id)
		end
	))
	assert.is_true(store.enabled, "save enabled")
	router = assert(Router.new(data, manifest, Promise, log, caller_state, store, creation, stores))
end
local function request(path, options)
	local result = router:title_request(path, options)
	return result.state == "fulfilled" and result.value.body or nil, result
end
local function logged(text)
	for _, line in ipairs(logs) do
		if line:find(text, 1, true) then
			return true
		end
	end
	return false
end
local function denied_with(reason)
	for index = #logs, 1, -1 do
		if logs[index]:find("REQUEST ", 1, true) then
			return logs[index]:find("denied (" .. reason .. ")", 1, true) ~= nil
		end
	end
	return false
end
-- The bodies stats_manager.lua:834-840 and achievements_manager.lua:403-408,496-498 send.
local function patch(updates)
	return request("/commendations", { method = "PATCH", body = updates })
end
local function stats_update(stat, value)
	return { accountId = account_id, stats = { { isPlatformStat = false, stat = stat, value = value } }, completed = {} }
end
local function completion(...)
	local completed = {}
	for index, penance in ipairs({ ... }) do
		completed[index] = { complete = true, stat = "none", id = penance }
	end
	return { accountId = account_id, stats = {}, completed = completed }
end
local function claim(bundle)
	return request(rewards_path .. bundle, { method = "PUT" })
end
local function served_penance(penance)
	for _, served in ipairs(request(commendations_path).commendations) do
		if served.id == penance then
			return served
		end
	end
end
local function served_stat(stat)
	for _, served in ipairs(request(stats_path).stats) do
		if served.stat == stat then
			return served.value
		end
	end
end
local function served_gear(uuid)
	for _, gear in ipairs(request(page)._embedded.items) do
		if gear.uuid == uuid then
			return gear
		end
	end
end
local function bundles()
	return request(rewards_path .. "commendation?limit=64")._embedded.items
end

describe("offline penances", function()
	it("lists no rewards and refuses an incomplete penance's claim before any progress", function()
		open()
		-- Before any progress the reward list is empty and a claim of an incomplete penance is refused.
		assert.is_true(#bundles() == 0, "reward bundles listed without a completion")
		assert.is_true(
			not claim("missions_1")
				and denied_with("not complete")
				and logged("PENANCE claim refused missions_1 (not complete)"),
			"claim of an incomplete penance accepted"
		)
	end)

	it("refuses progress the client could not have computed without a change", function()
		-- Progress the client could not have computed is refused without a change.
		assert.is_true(
			not patch({ completion("backend_1") }) and denied_with("penance computed by the backend"),
			"backend penance completed"
		)
		assert.is_true(
			not patch({ completion("done_1") }) and denied_with("penance completed online"),
			"captured completion repeated"
		)
		local foreign = stats_update("missions", 9)
		foreign.accountId = id(9)
		assert.is_true(not patch({ foreign }) and denied_with("malformed update"), "another account's stats saved")
		assert.is_true(
			not patch({ stats_update("missions", 2.5) }) and denied_with("malformed stat"),
			"fractional stat saved"
		)
		assert.is_true(served_stat("missions") == 3, "refused updates changed a stat")
	end)

	it("saves stats and completions and serves them after a cold restart", function()
		-- Stats at the session's end, then the completions; served back after a cold restart.
		assert.is_true(patch({ stats_update("missions", 25) }) ~= nil, "stats update refused")
		assert.is_true(patch({ completion("missions_1", "missions_2") }) ~= nil, "completion refused")
		assert.is_true(
			logged("PENANCE stat missions 3->25") and logged("PENANCE completed missions_1"),
			"penance progress not logged"
		)
		open()
		assert.is_true(served_stat("missions") == 25, "saved stat not served after restart")
		assert.is_true(
			served_penance("missions_1").complete == true
				and served_penance("missions_2").complete == true
				and served_penance("missions_3").complete == false,
			"saved completion not served after restart"
		)
		-- The track's xp grows by the completed scores (45 + 10 + 20).
		local track = request(track_state_path).track
		assert.is_true(track.state.xpTracked == 75 and track.state.rewarded == 0, "penance track xp not served")
	end)

	it("grants the items of completed penances once as new gear", function()
		-- Only completed penances with item rewards are claimable; a claim grants their items as new gear.
		local listed = bundles()
		assert.is_true(
			#listed == 1 and listed[1].id == "missions_1" and listed[1].sourceInfo.sourceIdentifier == "missions_1",
			"reward bundles not listed"
		)
		local one = request(rewards_path .. "commendation?limit=1")
		assert.is_true(#one._embedded.items == 1 and one._links.next == nil, "single bundle page wrong")
		local claimed = claim("missions_1")
		local reward = claimed and claimed.rewards[1]
		assert.is_true(
			reward and reward.type == "item" and reward.id == frame and Stores.gear_id(reward.gearId) == reward.gearId,
			"penance reward not granted"
		)
		assert.is_true(logged("PENANCE claim saved missions_1"), "claim not logged")
		open()
		local granted = reward and served_gear(reward.gearId)
		assert.is_true(
			granted and granted.masterDataInstance.id == frame and granted.slots[1] == "slot_portrait_frame",
			"penance reward gear not served after restart"
		)
		assert.is_true(#bundles() == 0, "claimed bundle still listed")
		assert.is_true(not claim("missions_1") and denied_with("already claimed"), "penance reward claimed twice")
		assert.is_true(not claim("missions_2") and denied_with("no item rewards"), "penance without items claimed")
	end)

	it("saves claimable bundles of a batch claim and names the others' issue", function()
		-- A batch claim saves the claimable bundles and names the others' issue (penance_overview_view.lua:3352-3389).
		assert.is_true(patch({ completion("missions_3") }) ~= nil, "second completion refused")
		local batch = request(rewards_path, { method = "PUT", body = { rewardIds = { "missions_3", "done_1" } } })
		local result = batch and batch.claimBatch
		assert.is_true(
			result and #result.missions_3.claim == 2 and result.done_1.issue == "completed online",
			"batch claim wrong"
		)
	end)

	it("claims penance track tiers in order up to the served xp", function()
		-- Penance track tiers: in order, only those the served xp reaches (75 + 5 = 80 reaches tier 1, not 2).
		assert.is_true(
			not request(tier_path .. "2", { method = "POST" }) and denied_with("tier not claimable"),
			"tier claimed out of order"
		)
		local tier_claim = request(tier_path .. "1", { method = "POST" })
		local tier_reward = tier_claim and tier_claim.rewards[1]
		assert.is_true(
			tier_reward and tier_reward.id == track_frame and Stores.gear_id(tier_reward.gearId) == tier_reward.gearId,
			"penance track tier not granted"
		)
		open()
		local track = request(track_state_path).track
		assert.is_true(
			track.state.rewarded == 1 and track.claims["1"] and track.claims["1"][1] == "reward_1",
			"claimed tier not served"
		)
		assert.is_true(
			tier_reward and served_gear(tier_reward.gearId) ~= nil,
			"tier reward gear not served after restart"
		)
		assert.is_true(
			not request(tier_path .. "2", { method = "POST" }) and denied_with("tier not claimable"),
			"unreached tier claimed"
		)
	end)

	it("fails the save field closed", function()
		-- The save field fails closed.
		local function refused(state, problem)
			local ok, reason = Router.validate_state(data, state, creation)
			return not ok and reason == problem
		end
		assert.is_true(
			refused({ penances = { completed = { backend_1 = true } } }, "penances completed not-trackable"),
			"backend completion saved"
		)
		assert.is_true(
			refused({ penances = { completed = { done_1 = true } } }, "penances completed not-trackable"),
			"captured completion saved"
		)
		assert.is_true(
			refused({ penances = { stats = { missions = 1.5 } } }, "penances stats not-integer"),
			"fractional stat saved"
		)
		local uuid = "00000000-0000-4000-8000-00000000abcd"
		assert.is_true(
			refused({ penances = { claimed = { missions_1 = { [uuid] = frame } } } }, "penances claimed not-completed"),
			"claim without completion saved"
		)
		assert.is_true(
			refused(
				{ penances = { completed = { missions_1 = true }, claimed = { missions_1 = { [uuid] = trinket } } } },
				"penances claimed wrong-gear"
			),
			"claim with other items saved"
		)
		assert.is_true(
			refused(
				{ penances = { completed = { missions_1 = true }, claimed = { missions_1 = { ["gear-1"] = frame } } } },
				"penances claimed wrong-gear"
			),
			"claim reusing captured gear saved"
		)
		assert.is_true(
			refused(
				{ penances = { completed = { missions_1 = true }, track = { ["2"] = { [uuid] = track_trinket } } } },
				"penances track tier out-of-range"
			),
			"unreached tier saved"
		)
		assert.is_true(
			Router.validate_state(data, {
				characters = { [veteran_id] = { inventory = { slot_portrait_frame = uuid } } },
				penances = { completed = { missions_1 = true }, claimed = { missions_1 = { [uuid] = frame } } },
			}, creation),
			"claimed penance gear not equippable"
		)
	end)
end)

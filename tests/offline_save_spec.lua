-- Run from the repository root with busted on LuaJIT: busted tests/offline_save_spec.lua.
-- Boundary tests for the local save store with an in-memory io and a test-local codec.
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")

local dir = "./../mods/FullSoloSave/"
local slot_a, slot_b, marker = dir .. "slot-a.json", dir .. "slot-b.json", dir .. "FULLSOLO_SAVE"
local character_id = "00000000-0000-0000-0000-000000000002"
local foreign_id = "00000000-0000-0000-0000-000000000099"
local gear_id = "gear-uuid-0000-0001"
local binding = { capture_sha256 = string.rep("a", 64), account_sub = "00000000-0000-0000-0000-000000000001" }

-- Deterministic Lua-literal codec standing in for cjson: encode is reversible, decode raises on
-- truncated or malformed input as cjson.decode does.
local function encode(value)
	local kind = type(value)
	if kind == "string" then
		return string.format("%q", value)
	end
	if kind == "number" or kind == "boolean" then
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
local json = { encode = encode, decode = decode }

-- In-memory io: "wb" truncates on open like the C runtime; faults are injected per path.
local files, writes, logs, faults
local all_writes = {}
local function reset(initial)
	files, writes, logs, faults = {}, {}, {}, {}
	for path, bytes in pairs(initial or {}) do
		files[path] = bytes
	end
end
local mock_io = {
	open = function(path, mode)
		if mode == "wb" then
			writes[#writes + 1] = path
			all_writes[#all_writes + 1] = path
			if faults.open == path then
				return nil, "denied"
			end
			files[path] = ""
			local buffer = {}
			return {
				write = function(_, bytes)
					if faults.write == path then
						return nil, "disk full"
					end
					buffer[#buffer + 1] = bytes
					files[path] = table.concat(buffer)
					return true
				end,
				close = function()
					if faults.readback == path then
						files[path] = files[path]:sub(1, -2)
					end
					if faults.close == path then
						return nil, "close failed"
					end
					return true
				end,
			}
		end
		assert.is_true(mode == "rb", "unexpected open mode " .. tostring(mode))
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
local all_logs = {}
local function log(message)
	logs[#logs + 1] = message
	all_logs[#all_logs + 1] = message
end
local function logged(pattern)
	for _, line in ipairs(logs) do
		if line:find(pattern) then
			return true
		end
	end
	return false
end

local function validate_state(state)
	for id in pairs(state.characters or {}) do
		if id ~= character_id then
			return false, "unknown character " .. id
		end
	end
	return true
end
local function open()
	return Save.open(mock_io, json, dir, binding, validate_state, log)
end
local function equip(gear)
	return function(copy)
		copy.selected_character = character_id
		copy.characters = { [character_id] = { inventory = { slot_primary = gear } } }
	end
end
local function slot(generation, state, overrides)
	local value = {
		version = 1,
		generation = generation,
		capture_sha256 = binding.capture_sha256,
		account_sub = binding.account_sub,
		state = state or {},
	}
	for key, item in pairs(overrides or {}) do
		value[key] = item
	end
	return encode(value)
end

describe("offline save", function()
	it("disables the store and refuses commits without a marker", function()
		reset()
		local store = open()
		assert.is_true(store and store.enabled == false, "no marker: store not disabled")
		local ok, reason = store:commit(equip(gear_id))
		assert.is_true(not ok and reason == "save disabled", "no marker: commit not refused")
		assert.is_true(#writes == 0, "no marker: a file was opened for writing")
		assert.is_true(logged("^SAVE disabled %(no marker%)$"), "no marker: not logged")
	end)

	it("refuses wrong marker content rather than guessing", function()
		reset({ [marker] = "something else" })
		assert.is_true(open() == nil and logged("^SAVE refused "), "unexpected marker content was accepted")
	end)

	it("starts fresh and alternates writes a, b, a", function()
		reset({ [marker] = "fullsolo-local-save\n" })
		local store = open()
		assert.is_true(
			store and store.enabled and store.generation == 0 and next(store.state) == nil,
			"fresh: unexpected store"
		)
		assert.is_true(logged("^SAVE fresh$"), "fresh: not logged")
		assert.is_true(store:commit(equip(gear_id)) == true, "fresh: first commit failed")
		assert.is_true(store:commit(equip("gear-2")) == true, "fresh: second commit failed")
		assert.is_true(store:commit(equip("gear-3")) == true, "fresh: third commit failed")
		assert.is_true(
			writes[1] == slot_a and writes[2] == slot_b and writes[3] == slot_a,
			"slots do not alternate a, b, a"
		)
		assert.is_true(
			store.generation == 3 and store.state.characters[character_id].inventory.slot_primary == "gear-3",
			"commits did not update state and generation"
		)
		assert.is_true(logged("^SAVE wrote generation=3$"), "write not logged")
		local reopened = open()
		assert.is_true(
			reopened and reopened.generation == 3 and logged("^SAVE loaded generation=3$"),
			"reopen did not load the newest slot"
		)
		assert.is_true(
			reopened and reopened.state.characters[character_id].inventory.slot_primary == "gear-3",
			"reopen lost the state"
		)
	end)

	it("refuses a capture or account binding mismatch", function()
		for what, field in pairs({ capture = "capture_sha256", account = "account_sub" }) do
			reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, {}, { [field] = "other" }) })
			local refused, refusal = open()
			assert.is_true(
				refused == nil and refusal and refusal:find("binding mismatch") ~= nil,
				what .. " mismatch: startup not refused"
			)
			assert.is_true(logged("^SAVE refused binding mismatch"), what .. " mismatch: not logged")
			assert.is_true(#writes == 0, what .. " mismatch: a file was opened for writing")
		end
		-- A mismatch in the older slot still refuses: the directory belongs to another capture or account.
		reset({
			[marker] = "fullsolo-local-save",
			[slot_a] = slot(2),
			[slot_b] = slot(1, {}, { account_sub = "other" }),
		})
		assert.is_true(open() == nil, "mismatch in the older slot was accepted")
	end)

	it("loads the older slot when the newest is damaged and writes over the damaged one", function()
		reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, { selected_character = character_id }) })
		files[slot_b] = slot(2, { selected_character = character_id }):sub(1, 20)
		local store = open()
		assert.is_true(store and store.generation == 1, "truncated newest: older slot not loaded")
		assert.is_true(logged("^SAVE slot b damaged; using a$"), "truncated newest: damage not logged")
		assert.is_true(
			store and store:commit(equip(gear_id)) == true and writes[1] == slot_b,
			"truncated newest: next write not to slot b"
		)
		assert.is_true(
			store and store.generation == 2,
			"truncated newest: generation did not advance from the older slot"
		)
		assert.is_true(
			files[slot_a] == slot(1, { selected_character = character_id }),
			"truncated newest: the loaded slot was rewritten"
		)
		-- A slot whose state fails validation counts as damaged too.
		reset({
			[marker] = "fullsolo-local-save",
			[slot_a] = slot(3, { characters = { [foreign_id] = {} } }),
			[slot_b] = slot(2),
		})
		store = open()
		assert.is_true(
			store and store.generation == 2 and logged("^SAVE slot a damaged; using b$"),
			"invalid newest state was loaded"
		)
	end)

	it("refuses both corrupt, a lone damaged slot, equal generations or an unknown version", function()
		for what, initial in pairs({
			["both corrupt"] = { [slot_a] = "{", [slot_b] = "not json" },
			["lone damaged slot"] = { [slot_b] = slot(4):sub(1, 10) },
			["equal generations"] = { [slot_a] = slot(2), [slot_b] = slot(2) },
			["unknown version"] = { [slot_a] = slot(1, {}, { version = 2 }), [slot_b] = slot(2) },
		}) do
			initial[marker] = "fullsolo-local-save"
			reset(initial)
			assert.is_true(open() == nil, what .. ": startup not refused")
			assert.is_true(logged("^SAVE refused "), what .. ": refusal not logged")
			assert.is_true(#writes == 0, what .. ": a file was opened for writing")
		end
	end)

	it("leaves state and the newest slot unchanged when a write fails", function()
		for _, fault in ipairs({ "open", "write", "close", "readback" }) do
			reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, { selected_character = character_id }) })
			local store = open()
			local before_state, before_slot = encode(store.state), files[slot_a]
			faults[fault] = slot_b
			local ok, reason = store:commit(equip(gear_id))
			assert.is_true(ok == false and type(reason) == "string", fault .. " failure: commit not refused")
			assert.is_true(
				store.generation == 1 and encode(store.state) == before_state,
				fault .. " failure: state or generation changed"
			)
			assert.is_true(files[slot_a] == before_slot, fault .. " failure: the newest slot changed")
			assert.is_true(logged("^SAVE write failed "), fault .. " failure: not logged")
			-- The failed slot stays the target and the old slot still loads.
			faults = {}
			assert.is_true(
				store:commit(equip(gear_id)) == true and writes[#writes] == slot_b,
				fault .. " failure: retry not to the same slot"
			)
			assert.is_true(store.generation == 2, fault .. " failure: retry generation wrong")
		end
		-- A failing mutation leaves everything unchanged.
		reset({ [marker] = "fullsolo-local-save" })
		local store = open()
		local ok = store:commit(function(copy)
			copy.selected_character = character_id
			error("boom")
		end)
		assert.is_true(
			not ok and store.state.selected_character == nil and #writes == 0,
			"mutation error changed state or wrote"
		)
	end)

	it("refuses a commit whose state fails validation", function()
		reset({ [marker] = "fullsolo-local-save" })
		local store = open()
		local ok, reason = store:commit(function(copy)
			copy.characters = { [foreign_id] = {} }
		end)
		assert.is_true(not ok and reason:find("invalid state") ~= nil, "invalid state: commit not refused")
		assert.is_true(
			#writes == 0 and store.generation == 0 and store.state.characters == nil,
			"invalid state: wrote or changed state"
		)
		assert.is_true(not logged(foreign_id), "invalid state: problem text with an id was logged")
	end)

	-- Runs after the sections above so all_logs covers every log line of this file.
	it("logs no ids or bodies, including in a damaged, failing sequence", function()
		reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, { selected_character = character_id }) })
		files[slot_b] = "{"
		local store = open()
		store:commit(equip(gear_id))
		faults.write = slot_a
		assert.is_true(not store:commit(equip(gear_id)), "failing write in the log sequence succeeded")
		reset({
			[marker] = "fullsolo-local-save",
			[slot_a] = slot(1, {}, { capture_sha256 = "c" .. binding.capture_sha256 }),
		})
		open()
		for _, line in ipairs(all_logs) do
			for _, secret in ipairs({
				character_id,
				binding.account_sub,
				binding.capture_sha256,
				gear_id,
				"slot_primary",
			}) do
				assert.is_true(not line:find(secret, 1, true), "log line carries an id or body: " .. line)
			end
		end
	end)

	it("writes only to the two slot paths", function()
		assert.is_true(#all_writes > 0, "no writes observed")
		for _, path in ipairs(all_writes) do
			assert.is_true(path == slot_a or path == slot_b, "opened a non-slot path for writing: " .. path)
		end
	end)
end)

describe("offline operative import", function()
	local Import = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/import.lua")
	local import_id = string.rep("b", 64)
	local base = { binding = binding, manifest = { manifest_sha256 = string.rep("c", 64) }, validate = validate_state }
	local staged = {
		binding = {
			account_sub = binding.account_sub,
			capture_sha256 = binding.capture_sha256,
			offline_import_id = import_id,
		},
		manifest = { manifest_sha256 = string.rep("d", 64) },
		validate = function(state)
			return type(state) == "table" and state.mission_seq == 21
		end,
	}
	local pending, state, markers, dataset, choice

	before_each(function()
		reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(7, { mission_seq = 22 }) })
		pending = {
			id = import_id,
			account_sub = binding.account_sub,
			capture_sha256 = binding.capture_sha256,
			base_generation = 7,
			base_manifest_sha256 = base.manifest.manifest_sha256,
			manifest_sha256 = staged.manifest.manifest_sha256,
			operatives = {
				{
					id = character_id,
					name = "Fixture",
					archetype = "veteran",
					offline_level = 25,
					online_level = 20,
					offline_progress = true,
				},
			},
		}
		state = { mission_seq = 21 }
		markers, dataset, choice = { accept = import_id }, staged, nil
	end)

	local function start()
		return Import.resolve(base, {
			read_json = function(name)
				if name == "choice.json" then
					return choice
				end
				return name == "pending.json" and pending or state
			end,
			read = function(name)
				return markers[name]
			end,
			load_staged = function()
				return dataset
			end,
			open = function(selected, alternate)
				return Save.open(mock_io, json, dir, selected.binding, selected.validate, log, nil, alternate)
			end,
			notify = log,
		})
	end

	local function assert_base()
		local selected, store = start()
		assert.equals(base, selected)
		assert.equals(7, store.generation)
		assert.equals(22, store.state.mission_seq)
		assert.same({}, writes)
	end

	it("offers the import before consent and keeps the save while a partial choice waits for the launcher", function()
		markers.accept = nil
		local selected, store, offer = start()
		assert.equals(base, selected)
		assert.equals(7, store.generation)
		assert.equals(import_id, offer.id)
		choice = { id = import_id, operatives = { [character_id] = false }, account = true }
		local _, _, declined = start()
		assert.is_nil(declined)
		assert.same({}, writes)
	end)

	it("offers again after a save write since staging and sends the answers to the launcher", function()
		-- A mod's request at the main menu wrote generation 7 onto the generation 6 the import was staged from.
		markers.accept, pending.base_generation = nil, 6
		local _, store, offer = start()
		assert.equals(import_id, offer.id)
		local operatives = { [character_id] = true }
		assert.same({ "accept", import_id }, { Import.answers(offer, 6, operatives, true) })
		local name, content = Import.answers(offer, store.generation, operatives, true)
		assert.equals("choice.json", name, "an accept marker would be refused at the next start")
		assert.same({ id = import_id, operatives = operatives, account = true }, content)
		assert.equals("choice.json", (Import.answers(offer, 6, { [character_id] = false })))

		-- Without the launcher, the next start finds the choice still waiting and says so.
		choice = content
		start()
		assert.is_true(logged("hasn't imported the online progress you chose"))
		assert.same({}, writes)
	end)

	it("refuses an operative offer without an id or its offline progress, and a choice for another import", function()
		pending.operatives[1].id = nil
		assert_base()
		assert.is_true(logged("offline data changed"))
		pending.operatives[1].id, pending.operatives[1].offline_progress = character_id, nil
		assert_base()
		pending.operatives[1].offline_progress = false
		markers.accept, choice = nil, { id = string.rep("e", 64), operatives = {} }
		assert_base()
		assert.is_true(logged("is incomplete"))
	end)

	it("commits an accepted import to the other slot and resumes without writing again", function()
		local selected, store = start()
		assert.equals(staged, selected)
		assert.equals(8, store.generation)
		assert.same(state, store.state)
		assert.equals(import_id, decode(files[slot_b]).offline_import_id)
		assert.equals(7, decode(files[slot_a]).generation)

		selected, store = start()
		assert.equals(staged, selected)
		assert.equals(8, store.generation)
		assert.same({ slot_b }, writes)
		assert(staged.validate(store.state))
	end)

	it("commits an import of account gains alone and refuses an empty or unknown summary", function()
		pending.operatives = {}
		for _, account in ipairs({ {}, { currencies = { credits = 50 }, rank = 3 } }) do
			pending.account = account
			assert_base()
			assert.is_true(logged("offline data changed"))
		end
		pending.account = { currencies = { credits = 50, plasteel = -10 }, items = 2, penances = true, havoc = true }
		local selected, store = start()
		assert.equals(staged, selected)
		assert.equals(8, store.generation)
	end)

	it("keeps the previous data and save when the generation changed", function()
		pending.base_generation = 6
		assert_base()
		assert.is_true(logged("generation changed"))
	end)

	it("keeps the previous data and save when the account differs", function()
		pending.account_sub = foreign_id
		assert_base()
	end)

	it("keeps the previous data and save when the staged dataset is missing", function()
		dataset = nil
		assert_base()
		assert.is_true(logged("is damaged"))
	end)

	it("keeps the previous data and save when the staged state is damaged", function()
		state.mission_seq = "invalid"
		assert_base()
		assert.is_true(logged("is damaged"))
	end)

	it("keeps the old pair after a torn write and retries the import on restart", function()
		faults.readback = slot_b
		local selected, store = start()
		assert.equals(base, selected)
		assert.equals(7, store.generation)
		assert.equals(22, store.state.mission_seq)
		assert.is_true(logged("read%-back mismatch"))
		faults.readback = nil
		selected, store = start()
		assert.equals(staged, selected)
		assert.equals(8, store.generation)
		assert.same({ slot_b, slot_b }, writes)
	end)
end)

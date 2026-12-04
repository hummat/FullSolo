-- Run from the repository root: luajit tests/offline_save.lua.
-- Boundary tests for the local save store with an in-memory io and a test-local codec.
local Save = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua")
local failures = 0
local function check(condition, message)
	if not condition then failures = failures + 1; io.stderr:write("FAIL ", message, "\n") end
end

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
	if kind == "string" then return string.format("%q", value) end
	if kind == "number" or kind == "boolean" then return tostring(value) end
	if kind ~= "table" then error("cannot encode " .. kind) end
	local keys = {}
	for key in pairs(value) do keys[#keys + 1] = key end
	table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
	local parts = {}
	for _, key in ipairs(keys) do parts[#parts + 1] = "[" .. encode(key) .. "]=" .. encode(value[key]) end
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
	for path, bytes in pairs(initial or {}) do files[path] = bytes end
end
local mock_io = {
	open = function(path, mode)
		if mode == "wb" then
			writes[#writes + 1] = path
			all_writes[#all_writes + 1] = path
			if faults.open == path then return nil, "denied" end
			files[path] = ""
			local buffer = {}
			return {
				write = function(_, bytes)
					if faults.write == path then return nil, "disk full" end
					buffer[#buffer + 1] = bytes
					files[path] = table.concat(buffer)
					return true
				end,
				close = function()
					if faults.readback == path then files[path] = files[path]:sub(1, -2) end
					if faults.close == path then return nil, "close failed" end
					return true
				end,
			}
		end
		check(mode == "rb", "unexpected open mode " .. tostring(mode))
		if files[path] == nil then return nil, "missing" end
		local bytes = files[path]
		return { read = function() return bytes end, close = function() return true end }
	end,
}
local all_logs = {}
local function log(message) logs[#logs + 1] = message; all_logs[#all_logs + 1] = message end
local function logged(pattern)
	for _, line in ipairs(logs) do if line:find(pattern) then return true end end
	return false
end

local function validate_state(state)
	for id in pairs(state.characters or {}) do
		if id ~= character_id then return false, "unknown character " .. id end
	end
	return true
end
local function open() return Save.open(mock_io, json, dir, binding, validate_state, log) end
local function equip(gear) return function(copy)
	copy.selected_character = character_id
	copy.characters = { [character_id] = { inventory = { slot_primary = gear } } }
end end
local function slot(generation, state, overrides)
	local value = { version = 1, generation = generation, capture_sha256 = binding.capture_sha256,
		account_sub = binding.account_sub, state = state or {} }
	for key, item in pairs(overrides or {}) do value[key] = item end
	return encode(value)
end

-- 1. No marker: disabled, commit refused, nothing opened for writing.
reset()
local store = open()
check(store and store.enabled == false, "no marker: store not disabled")
local ok, reason = store:commit(equip(gear_id))
check(not ok and reason == "save disabled", "no marker: commit not refused")
check(#writes == 0, "no marker: a file was opened for writing")
check(logged("^SAVE disabled %(no marker%)$"), "no marker: not logged")

-- Wrong marker content refuses rather than guessing.
reset({ [marker] = "something else" })
check(open() == nil and logged("^SAVE refused "), "unexpected marker content was accepted")

-- Fresh save, then alternating writes a, b, a.
reset({ [marker] = "fullsolo-local-save\n" })
store = open()
check(store and store.enabled and store.generation == 0 and next(store.state) == nil, "fresh: unexpected store")
check(logged("^SAVE fresh$"), "fresh: not logged")
check(store:commit(equip(gear_id)) == true, "fresh: first commit failed")
check(store:commit(equip("gear-2")) == true, "fresh: second commit failed")
check(store:commit(equip("gear-3")) == true, "fresh: third commit failed")
check(writes[1] == slot_a and writes[2] == slot_b and writes[3] == slot_a, "slots do not alternate a, b, a")
check(store.generation == 3 and store.state.characters[character_id].inventory.slot_primary == "gear-3",
	"commits did not update state and generation")
check(logged("^SAVE wrote generation=3$"), "write not logged")
local reopened = open()
check(reopened and reopened.generation == 3 and logged("^SAVE loaded generation=3$"), "reopen did not load the newest slot")
check(reopened and reopened.state.characters[character_id].inventory.slot_primary == "gear-3", "reopen lost the state")

-- 2. Binding mismatch: capture or account.
for what, field in pairs({ capture = "capture_sha256", account = "account_sub" }) do
	reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, {}, { [field] = "other" }) })
	local refused, refusal = open()
	check(refused == nil and refusal and refusal:find("binding mismatch"), what .. " mismatch: startup not refused")
	check(logged("^SAVE refused binding mismatch"), what .. " mismatch: not logged")
	check(#writes == 0, what .. " mismatch: a file was opened for writing")
end
-- A mismatch in the older slot still refuses: the directory belongs to another capture or account.
reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(2), [slot_b] = slot(1, {}, { account_sub = "other" }) })
check(open() == nil, "mismatch in the older slot was accepted")

-- 3. Truncated newest slot: the older slot loads and the next write targets the truncated one.
reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, { selected_character = character_id }) })
files[slot_b] = slot(2, { selected_character = character_id }):sub(1, 20)
store = open()
check(store and store.generation == 1, "truncated newest: older slot not loaded")
check(logged("^SAVE slot b damaged; using a$"), "truncated newest: damage not logged")
check(store and store:commit(equip(gear_id)) == true and writes[1] == slot_b, "truncated newest: next write not to slot b")
check(store and store.generation == 2, "truncated newest: generation did not advance from the older slot")
check(files[slot_a] == slot(1, { selected_character = character_id }), "truncated newest: the loaded slot was rewritten")
-- A slot whose state fails validation counts as damaged too.
reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(3, { characters = { [foreign_id] = {} } }), [slot_b] = slot(2) })
store = open()
check(store and store.generation == 2 and logged("^SAVE slot a damaged; using b$"), "invalid newest state was loaded")

-- 4. Both corrupt, a lone damaged slot, or equal generations: refused, nothing written.
for what, initial in pairs({
	["both corrupt"] = { [slot_a] = "{", [slot_b] = "not json" },
	["lone damaged slot"] = { [slot_b] = slot(4):sub(1, 10) },
	["equal generations"] = { [slot_a] = slot(2), [slot_b] = slot(2) },
	["unknown version"] = { [slot_a] = slot(1, {}, { version = 2 }), [slot_b] = slot(2) },
}) do
	initial[marker] = "fullsolo-local-save"
	reset(initial)
	check(open() == nil, what .. ": startup not refused")
	check(logged("^SAVE refused "), what .. ": refusal not logged")
	check(#writes == 0, what .. ": a file was opened for writing")
end

-- 5. open/write/close failure or read-back mismatch: commit false, state and newest slot unchanged.
for _, fault in ipairs({ "open", "write", "close", "readback" }) do
	reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, { selected_character = character_id }) })
	store = open()
	local before_state, before_slot = encode(store.state), files[slot_a]
	faults[fault] = slot_b
	ok, reason = store:commit(equip(gear_id))
	check(ok == false and type(reason) == "string", fault .. " failure: commit not refused")
	check(store.generation == 1 and encode(store.state) == before_state, fault .. " failure: state or generation changed")
	check(files[slot_a] == before_slot, fault .. " failure: the newest slot changed")
	check(logged("^SAVE write failed "), fault .. " failure: not logged")
	-- The failed slot stays the target and the old slot still loads.
	faults = {}
	check(store:commit(equip(gear_id)) == true and writes[#writes] == slot_b, fault .. " failure: retry not to the same slot")
	check(store.generation == 2, fault .. " failure: retry generation wrong")
end
-- A failing mutation leaves everything unchanged.
reset({ [marker] = "fullsolo-local-save" })
store = open()
ok = store:commit(function(copy) copy.selected_character = character_id; error("boom") end)
check(not ok and store.state.selected_character == nil and #writes == 0, "mutation error changed state or wrote")

-- 7. validate_state failure: commit false, nothing written, state untouched.
reset({ [marker] = "fullsolo-local-save" })
store = open()
ok, reason = store:commit(function(copy) copy.characters = { [foreign_id] = {} } end)
check(not ok and reason:find("invalid state"), "invalid state: commit not refused")
check(#writes == 0 and store.generation == 0 and store.state.characters == nil, "invalid state: wrote or changed state")
check(not logged(foreign_id), "invalid state: problem text with an id was logged")

-- 8. Logs carry no ids or bodies, over every log line of this file plus a damaged, failing sequence.
reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, { selected_character = character_id }) })
files[slot_b] = "{"
store = open()
store:commit(equip(gear_id))
faults.write = slot_a
check(not store:commit(equip(gear_id)), "failing write in the log sequence succeeded")
reset({ [marker] = "fullsolo-local-save", [slot_a] = slot(1, {}, { capture_sha256 = "c" .. binding.capture_sha256 }) })
open()
for _, line in ipairs(all_logs) do
	for _, secret in ipairs({ character_id, binding.account_sub, binding.capture_sha256, gear_id, "slot_primary" }) do
		check(not line:find(secret, 1, true), "log line carries an id or body: " .. line)
	end
end

-- 6. Every write in this file went to one of the two slot paths.
check(#all_writes > 0, "no writes observed")
for _, path in ipairs(all_writes) do
	check(path == slot_a or path == slot_b, "opened a non-slot path for writing: " .. path)
end

if failures > 0 then
	io.stderr:write(failures, " save test failure(s)\n")
	os.exit(1)
end
print("offline save: ok")

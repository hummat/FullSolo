-- Local save for FullSoloOffline: two alternating JSON slots under a marker directory.
-- Lua cannot create directories or rename over an existing file (Windows CRT under Wine),
-- so a write goes to the slot that does not hold the newest valid generation and is read back
-- before the in-memory state moves. A torn write damages only the older slot. No fsync.
-- The store never logs ids or bodies; validate_state (from the router) checks the content.
local Save = {}

local MARKER = "FULLSOLO_SAVE"
local MARKER_CONTENT = "fullsolo-local-save"
local SLOTS = { a = "slot-a.json", b = "slot-b.json" }
local OTHER = { a = "b", b = "a" }
local VERSION = 1

local function deep_copy(value)
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for key, item in pairs(value) do
		copy[key] = deep_copy(item)
	end
	return copy
end

local function read_file(io, path)
	local file = io.open(path, "rb")
	if not file then
		return nil
	end
	local ok, bytes = pcall(file.read, file, "*a")
	pcall(file.close, file)
	if not ok or type(bytes) ~= "string" then
		return false
	end
	return bytes
end

local function is_generation(value)
	return type(value) == "number" and value >= 1 and value == math.floor(value) and value < 2 ^ 53
end

-- Returns "absent", "damaged", "refused" (with reason) or "valid" (with the decoded slot and the number
-- of ids migrate_state rewrote). migrate_state, if given, rewrites the state in place before validation
-- and returns that number, or nil and a reason that refuses the save.
local function load_slot(io, json, path, binding, validators, imports)
	local bytes = read_file(io, path)
	if bytes == nil then
		return "absent"
	end
	if not bytes then
		return "damaged"
	end
	local ok, slot = pcall(json.decode, bytes)
	if not ok or type(slot) ~= "table" then
		return "damaged"
	end
	if type(slot.version) == "number" and slot.version ~= VERSION then
		return "refused", "unsupported slot version"
	end
	if
		slot.version ~= VERSION
		or not is_generation(slot.generation)
		or type(slot.capture_sha256) ~= "string"
		or type(slot.account_sub) ~= "string"
		or type(slot.state) ~= "table"
	then
		return "damaged"
	end
	if slot.capture_sha256 ~= binding.capture_sha256 then
		return "refused", "binding mismatch (capture)"
	end
	if slot.account_sub ~= binding.account_sub then
		return "refused", "binding mismatch (account)"
	end
	local import = slot.offline_import_id
	if import ~= binding.offline_import_id then
		local alternate = imports and import == imports.id and imports
		if not alternate or slot.generation <= alternate.base_generation then
			return "damaged"
		end
		validators = alternate
	end
	local migrate_state = validators.migrate
	local migrated = 0
	if migrate_state then
		local count, problem = migrate_state(slot.state)
		if not count then
			return "refused", problem
		end
		migrated = count
	end
	local valid = validators.validate(slot.state)
	if not valid then
		return "damaged"
	end
	return "valid", slot, migrated
end

local Store = {}
Store.__index = Store

function Save.open(io, json, dir, binding, validate_state, log, migrate_state, imports)
	local function refuse(reason)
		log("SAVE refused " .. reason)
		return nil, reason
	end
	local store = setmetatable({
		_io = io,
		_json = json,
		_dir = dir,
		_binding = binding,
		_validate = validate_state,
		_log = log,
		enabled = false,
		generation = 0,
		state = {},
		_target = "a",
	}, Store)
	local marker = read_file(io, dir .. MARKER)
	if marker == nil then
		log("SAVE disabled (no marker)")
		return store
	end
	if not marker or marker:gsub("%s+$", "") ~= MARKER_CONTENT then
		return refuse("marker unreadable or unexpected")
	end
	if
		type(binding) ~= "table"
		or type(binding.capture_sha256) ~= "string"
		or type(binding.account_sub) ~= "string"
	then
		return refuse("binding unavailable")
	end
	store.import_id = binding.offline_import_id

	local validators = { validate = validate_state, migrate = migrate_state }
	local status, slots, migrated = {}, {}, {}
	for name, file in pairs(SLOTS) do
		local result, detail, count = load_slot(io, json, dir .. file, binding, validators, imports)
		if result == "refused" then
			return refuse(detail .. " in slot " .. name)
		end
		status[name], slots[name], migrated[name] = result, detail, count
	end
	store.enabled = true
	if status.a == "absent" and status.b == "absent" then
		log("SAVE fresh")
		return store
	end
	local newest
	if status.a == "valid" and status.b == "valid" then
		if slots.a.generation == slots.b.generation then
			return refuse("both slots hold the same generation")
		end
		newest = slots.a.generation > slots.b.generation and "a" or "b"
	elseif status.a == "valid" then
		newest = "a"
	elseif status.b == "valid" then
		newest = "b"
	else
		-- Neither slot is valid and at least one exists: starting fresh would drop the save.
		return refuse("no valid slot")
	end
	local other = OTHER[newest]
	if status[other] == "damaged" then
		log("SAVE slot " .. other .. " damaged; using " .. newest)
	end
	store.generation, store.state, store._target = slots[newest].generation, slots[newest].state, other
	local id = slots[newest].offline_import_id
	if imports and id == imports.id then
		store.import_id, store._validate = id, imports.validate
	end
	log("SAVE loaded generation=" .. store.generation)
	-- The rewritten ids reach the slots with the next write.
	if migrated[newest] > 0 then
		log("SAVE migrated gear ids n=" .. migrated[newest])
	end
	return store
end

-- Writes bytes to path and reads them back; returns true or false, reason (no ids).
local function write_verified(io, path, bytes)
	local file = io.open(path, "wb")
	if not file then
		return false, "open failed"
	end
	local ok, written = pcall(file.write, file, bytes)
	local closed_ok, closed = pcall(file.close, file)
	if not ok or not written then
		return false, "write failed"
	end
	if not closed_ok or not closed then
		return false, "close failed"
	end
	local back = read_file(io, path)
	if back ~= bytes then
		return false, "read-back mismatch"
	end
	return true
end
Save.read_file = read_file
Save.write_verified = write_verified

local function commit_state(self, copy, validate, import_id)
	if not self.enabled then
		return false, "save disabled"
	end
	local log = self._log
	local valid, problem = validate(copy)
	if not valid then
		log("SAVE write failed (invalid state)")
		return false, "invalid state: " .. tostring(problem)
	end
	local generation = self.generation + 1
	local encoded, bytes = pcall(self._json.encode, {
		version = VERSION,
		generation = generation,
		capture_sha256 = self._binding.capture_sha256,
		account_sub = self._binding.account_sub,
		offline_import_id = import_id,
		state = copy,
	})
	if not encoded or type(bytes) ~= "string" then
		log("SAVE write failed (encode failed)")
		return false, "encode failed"
	end
	local target = self._target
	local written, reason = write_verified(self._io, self._dir .. SLOTS[target], bytes)
	if not written then
		-- The target slot may now be torn; it stays the next target, the newest slot is untouched.
		log("SAVE write failed (" .. reason .. ")")
		return false, reason
	end
	self.state, self.generation, self._target = copy, generation, OTHER[target]
	self.import_id, self._validate = import_id, validate
	log("SAVE wrote generation=" .. generation)
	return true
end

function Store:commit(mutate)
	if not self.enabled then
		return false, "save disabled"
	end
	local copy = deep_copy(self.state)
	local ok, err = pcall(mutate, copy)
	if not ok then
		self._log("SAVE write failed (mutation error)")
		return false, "mutation error: " .. tostring(err)
	end
	return commit_state(self, copy, self._validate, self.import_id)
end

function Store:commit_import(state, import)
	if self.generation ~= import.base_generation or not is_generation(self.generation + 1) then
		return false, "save generation changed"
	end
	return commit_state(self, state, import.validate, import.id)
end

return Save

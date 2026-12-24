-- FullSoloProbe early hooks. Runs from FullSoloProbe.mod at descriptor time, before DMF
-- exists. Raw Lua only. Observes; every wrapper calls the original with all arguments
-- and returns all of its results. Only the probe's own bookkeeping runs inside pcall.
--
-- Manager creation (Darktide-Source-Code ba6c148f): StateGame._init_managers creates
-- Managers.backend (scripts/game_states/state_game.lua:205), Managers.grpc (:214) and
-- Managers.data_service (:217) during StateGame.on_enter, which precedes the first
-- StateGame.update and therefore precedes every .mod descriptor. They should already
-- exist here; the DMF script calls install_tracer() again in case they do not.

if rawget(_G, "FULLSOLO_PROBE") then
	return
end

local state = {
	current_state = nil,
	title_hook_fired = false,
	stats = {},
	order = {},
	label_count = 0,
	wrappers = setmetatable({}, { __mode = "k" }),
	done = setmetatable({}, { __mode = "k" }),
}

rawset(_G, "FULLSOLO_PROBE", state)

local MAX_LABELS = 4000
local MAX_SCHEMA_LINES = 200
local MAX_SCHEMA_DEPTH = 5
local UUID = string.rep("%x", 8)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 4)
	.. "%-"
	.. string.rep("%x", 12)

local function log(fmt, ...)
	local ok, msg = pcall(string.format, fmt, ...)

	if not ok then
		msg = "<log format error>"
	end

	local line = string.format(
		"[FullSoloProbe] f=%s st=%s %s",
		tostring(rawget(_G, "FRAME_INDEX")),
		tostring(state.current_state or "-"),
		msg
	)

	-- Darktide's print uses its message as a format string (scripts/foundation/utilities/log.lua:277-281).
	print((line:gsub("%%", "%%%%")))
end

state.log = log

-- UUIDs, long hex runs and long digit runs become placeholders.
local function redact(s)
	s = s:gsub(UUID, "<id>")
	s = s:gsub("%x+", function(run)
		if #run >= 16 then
			return "<hex>"
		end
	end)
	s = s:gsub("%d+", function(run)
		if #run >= 10 then
			return "<num>"
		end
	end)

	return s
end

state.redact = redact

-- Strip scheme and host, drop query and fragment, redact ids.
local function redact_path(path)
	if type(path) ~= "string" then
		return "<" .. type(path) .. ">"
	end

	path = path:gsub("^%a[%w+.%-]*://[^/]*", "")
	path = path:gsub("[?#].*$", "")
	path = redact(path)

	if #path > 120 then
		path = path:sub(1, 120) .. "..."
	end

	return path
end

local function steam_connected()
	local Steam = rawget(_G, "Steam")

	if Steam == nil then
		return "no_steam"
	end

	local ok, connected = pcall(function()
		return Steam.connected()
	end)

	return ok and tostring(connected) or "error"
end

local function get_class(name)
	local classes = rawget(_G, "CLASSES")
	local class_table = type(classes) == "table" and rawget(classes, name)

	if type(class_table) ~= "table" then
		local exposed = rawget(_G, "CLASS")

		class_table = type(exposed) == "table" and rawget(exposed, name)
	end

	return type(class_table) == "table" and class_table or nil
end

-- Schema logger: key names and value types only, never string or number values.
local function type_name(value)
	if type(value) == "table" then
		local mt = getmetatable(value)
		local class_name = type(mt) == "table" and rawget(mt, "__class_name")

		if type(class_name) == "string" then
			return "table<" .. class_name .. ">"
		end
	end

	return type(value)
end

local function key_name(key)
	if type(key) == "string" then
		local name = redact(key)

		if #name > 48 then
			name = name:sub(1, 48) .. "..."
		end

		return name
	end

	return "[" .. type(key) .. "]"
end

local function schema(value, label)
	local lines = 0
	local seen = {}

	local function emit(depth, text)
		lines = lines + 1

		if lines <= MAX_SCHEMA_LINES then
			log("SCHEMA %s%s", string.rep("  ", depth), text)
		end
	end

	local function walk(t, depth)
		if depth > MAX_SCHEMA_DEPTH then
			emit(depth, "<depth limit>")

			return
		end

		if seen[t] then
			emit(depth, "<cycle>")

			return
		end

		seen[t] = true

		local count, id_keys, keys = 0, false, {}

		for k in pairs(t) do
			count = count + 1
			keys[count] = k

			if type(k) == "string" and k:find(UUID) then
				id_keys = true
			end
		end

		local array_len = #t

		if id_keys or count > 40 or (array_len > 3 and array_len == count) then
			local _, sample = next(t)

			emit(depth, string.format("<%d entries%s> of %s", count, id_keys and ", id keys" or "", type_name(sample)))

			if type(sample) == "table" then
				walk(sample, depth + 1)
			end

			return
		end

		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)

		for i = 1, count do
			local k = keys[i]
			local v = t[k]

			emit(depth, key_name(k) .. ": " .. type_name(v))

			if type(v) == "table" then
				walk(v, depth + 1)
			end
		end
	end

	emit(0, tostring(label) .. ": " .. type_name(value))

	if type(value) == "table" then
		walk(value, 1)
	end

	if lines > MAX_SCHEMA_LINES then
		log("SCHEMA <%d lines truncated>", lines - MAX_SCHEMA_LINES)
	end
end

state.schema = schema

-- Call recording.
local function record(label)
	local stats = state.stats
	local s = stats[label]

	if not s then
		if state.label_count >= MAX_LABELS then
			label = "<label overflow>"
			s = stats[label]
		end

		if not s then
			s = {
				count = 0,
				first_frame = rawget(_G, "FRAME_INDEX"),
				first_state = state.current_state,
			}
			stats[label] = s
			state.order[#state.order + 1] = label
			state.label_count = state.label_count + 1
		end
	end

	s.count = s.count + 1

	if s.count <= 3 then
		log("CALL %s #%d", label, s.count)
	end

	return s.count
end

local function record_path(label, path)
	record(label .. " " .. redact_path(path))
end

-- Tracer.
local SKIP = {
	new = true,
	delete = true,
	init = true,
	destroy = true,
	__index = true,
	super = true,
	__class_name = true,
	__interfaces = true,
}

local PATH_METHODS = {
	["BackendManager.title_request"] = true,
	["BackendManager.url_request"] = true,
}

-- Player captures are numbered on request; plain online play replaces one snapshot.
-- An unmanaged load order keeps the standalone record mode unless it loads a test mod.
-- DML builds the list before the first descriptor (mods/base/mod_manager.lua _build_mod_table, _load_mod).
local function marked(name)
	local marker = Mods.lua.io.open("./../mods/FullSoloProbe/" .. name, "r")
	if marker then
		marker:close()
		return true
	end
	return false
end

local function capture_mode()
	if marked("FULLSOLO_CAPTURE") then
		return "test"
	end
	local managers = rawget(_G, "Managers")
	local mod_manager = type(managers) == "table" and rawget(managers, "mod")
	local entries = type(mod_manager) == "table" and rawget(mod_manager, "_mods")
	if type(entries) ~= "table" then
		return "test"
	end
	for _, entry in pairs(entries) do
		local name = type(entry) == "table" and entry.name
		if name == "autopilot" or name == "FullSoloOffline" then
			return "test"
		end
	end
	return marked("FULLSOLO_ONLINE") and "online" or "record"
end

local mode = capture_mode()
local record_mode, online_mode = mode == "record", mode == "online"

state.record_mode = record_mode

-- Raw capture (capture.lua). Absent capture leaves the tracer unchanged.
local loaded, capture = pcall(Mods.file.dofile, "FullSoloProbe/scripts/mods/FullSoloProbe/capture")

capture = loaded and type(capture) == "table" and capture or nil
state.capture = capture

if capture then
	if record_mode then
		-- UTC launch time; DML keeps os in Mods.lua (binaries/mod_loader:26-31).
		capture.set_name_format("record-" .. Mods.lua.os.date("!%Y%m%dT%H%M%SZ") .. "-%d.jsonl")
	elseif online_mode then
		capture.replace_file("online.jsonl")
	end

	capture.set_context(function()
		return rawget(_G, "FRAME_INDEX"), state.current_state
	end)
end

-- Online keeps later responses as well: extract_local_data.py picks the last successful record.
-- The two small identity promises supply the account and selected character; HTTP holds the rest.
local MAX_HTTP_PER_PATH = mode == "test" and 5 or math.huge
local PROMISE_SAMPLES = mode == "test" and 3 or 0
local ONLINE_PROMISES = { ["BackendManager.authenticate"] = true, ["Account.get_selected_character"] = true }

state.http_counts = {}
-- Requests the DMF script issues itself (FullSoloProbe.lua fetch_operatives). Each entry lists
-- plain substrings of the expected URL; the first matching request consumes it.
state.probe_requests = {}

local function probe_initiated(target)
	local expected = state.probe_requests

	if type(target) ~= "string" or #expected == 0 then
		return false
	end

	for i = 1, #expected do
		local parts, matched = expected[i], true

		for j = 1, #parts do
			if not target:find(parts[j], 1, true) then
				matched = false

				break
			end
		end

		if matched then
			table.remove(expected, i)

			return true
		end
	end

	return false
end

-- BackendManager.title_request answers a GET with the promise of an identical one still in flight
-- (backend_manager.lua:369-390 at 185d23f04). Only the first caller's handler runs before the game changes the
-- response: StoreFront.init puts offers that link back to their store into the body (store_front.lua:8-21).
local captured_promises = setmetatable({}, { __mode = "k" })

local function capture_http(label, target, options, promise)
	if
		online_mode
		and label == "BackendManager.url_request"
		and (type(target) ~= "string" or not target:find("/items/versions/", 1, true))
	then
		return
	end
	local key = label .. " " .. tostring(target)
	local n = (state.http_counts[key] or 0) + 1
	local initiator = probe_initiated(target) and "probe" or nil

	state.http_counts[key] = n

	if n > MAX_HTTP_PER_PATH or captured_promises[promise] then
		return
	end

	captured_promises[promise] = true

	local fields = {
		call = n,
		initiator = initiator,
		method = type(options) == "table" and options.method or "GET",
		path = capture.clean_url(target),
		request_body = type(options) == "table" and options.body or nil,
	}

	if record_mode and label == "BackendManager.url_request" then
		-- CDN downloads: the item catalogue (18 MB, the same on every launch of a game version,
		-- which its URL names) and news images. Record mode keeps the URL only.
		fields.body_omitted = true
		capture.write("http", label, fields, nil)
	else
		capture.attach(promise, "http", label, fields)
	end
end

local function is_promise(value)
	local mt = type(value) == "table" and getmetatable(value)

	return type(mt) == "table" and rawget(mt, "__class_name") == "Promise"
end

local function pass_promise(label, n, ...)
	local first = ...

	if is_promise(first) then
		pcall(capture.attach, first, "promise", label, { call = n })
	end

	return ...
end

local function make_wrapper(label, orig)
	if PATH_METHODS[label] then
		return function(self, target, options, ...)
			pcall(record_path, label, target)

			local promise = orig(self, target, options, ...)

			if capture then
				pcall(capture_http, label, target, options, promise)
			end

			return promise
		end
	end

	return function(...)
		local ok, n = pcall(record, label)

		if
			capture
			and ok
			and type(n) == "number"
			and (n <= PROMISE_SAMPLES or online_mode and ONLINE_PROMISES[label])
		then
			return pass_promise(label, n, orig(...))
		end

		return orig(...)
	end
end

local function wrap_table(tbl, prefix)
	local done = state.done[tbl]

	if not done then
		done = {}
		state.done[tbl] = done
	end

	local keys = {}

	for k, v in pairs(tbl) do
		if type(k) == "string" and type(v) == "function" and not SKIP[k] and not done[k] and not state.wrappers[v] then
			keys[#keys + 1] = k
		end
	end

	for i = 1, #keys do
		local k = keys[i]
		local wrapper = make_wrapper(prefix .. "." .. k, tbl[k])

		state.wrappers[wrapper] = true
		tbl[k] = wrapper
		done[k] = true
	end

	return #keys
end

-- Class table for a class table or class instance, else nil.
local function class_of(obj)
	if type(obj) ~= "table" then
		return nil
	end

	local name = rawget(obj, "__class_name")

	if type(name) == "string" and rawget(obj, "__index") == obj then
		return obj, name
	end

	local mt = getmetatable(obj)

	name = type(mt) == "table" and rawget(mt, "__class_name")

	if type(name) == "string" then
		return mt, name
	end

	return nil
end

local function add_trace_target(label, obj)
	local class_table, class_name = class_of(obj)

	if class_table then
		return wrap_table(class_table, class_name)
	elseif type(obj) == "table" then
		return wrap_table(obj, label)
	end

	log("TRACER skip %s (%s)", label, type(obj))

	return 0
end

state.add_trace_target = add_trace_target

-- Trace targets. Add a manager by name with one line in MANAGER_TARGETS, or a native
-- global table in NATIVE_TARGETS. backend.interfaces and data_service are expanded below.
-- Network-facing managers from docs/dependency-map.md. Private BackendInterface instances
-- (data services, ProgressionManager, online session boots) share the client classes
-- wrapped through Managers.backend.interfaces, so they need no entry here. Per-frame
-- gameplay transport (Network, RPC) is left out.
local MANAGER_TARGETS = {
	"backend",
	"grpc",
	"telemetry",
	"telemetry_events",
	"live_event",
	"presence",
	"party_immaterium",
	"narrative",
	"url_loader",
	"dlc",
	"progression",
	"save",
	"steam",
	"stats",
	"achievements",
	"chat",
	"connection",
	"multiplayer_session",
	"profile_synchronization",
	"social",
	"account",
	"ping",
	"eac_client",
}

local NATIVE_TARGETS = {
	"Backend",
	"Steam",
	"Vivox",
	"Achievement",
	"Stats",
	"Ping",
	"Friends",
	"Presence",
	"Cloud",
	"gRPC",
	"EOS",
}

local function collect_trace_targets()
	local targets, missing = {}, {}
	local managers = rawget(_G, "Managers")

	local function add(label, obj)
		if obj == nil then
			missing[#missing + 1] = label
		else
			targets[#targets + 1] = { label, obj }
		end
	end

	local function manager(name)
		return type(managers) == "table" and rawget(managers, name) or nil
	end

	-- Record mode wraps only BackendManager, whose title_request and url_request feed the capture.
	if record_mode then
		add("Managers.backend", manager("backend"))

		return targets, missing
	end

	for i = 1, #MANAGER_TARGETS do
		local name = MANAGER_TARGETS[i]

		add("Managers." .. name, manager(name))
	end

	local backend = manager("backend")
	local interfaces = type(backend) == "table" and rawget(backend, "interfaces") or nil

	if type(interfaces) == "table" then
		for name, client in pairs(interfaces) do
			add("Managers.backend.interfaces." .. tostring(name), client)
		end
	else
		missing[#missing + 1] = "Managers.backend.interfaces"
	end

	local data_service = manager("data_service")

	if type(data_service) == "table" then
		for name, service in pairs(data_service) do
			if class_of(service) then
				add("Managers.data_service." .. tostring(name), service)
			end
		end
	else
		missing[#missing + 1] = "Managers.data_service"
	end

	for i = 1, #NATIVE_TARGETS do
		local name = NATIVE_TARGETS[i]

		add(name, rawget(_G, name))
	end

	return targets, missing
end

-- Idempotent: wrap_table skips keys it already wrapped and functions that are wrappers.
local function install_tracer()
	local ok, targets, missing = pcall(collect_trace_targets)

	if not ok then
		log("TRACER collect error: %s", tostring(targets))

		return
	end

	local added = 0

	for i = 1, #targets do
		local label, obj = targets[i][1], targets[i][2]
		local wrapped_ok, n = pcall(add_trace_target, label, obj)

		if wrapped_ok then
			added = added + n
		else
			log("TRACER error on %s: %s", label, tostring(n))
		end
	end

	log(
		"TRACER install: +%d functions from %d targets; missing: %s",
		added,
		#targets,
		#missing > 0 and table.concat(missing, ",") or "none"
	)
end

state.install_tracer = install_tracer

-- Hooks.
local function hook_change_state()
	local GameStateMachine = get_class("GameStateMachine")

	if not GameStateMachine or type(GameStateMachine._change_state) ~= "function" then
		log("HOOK GameStateMachine._change_state not found")

		return
	end

	local orig = GameStateMachine._change_state

	local function before(self)
		local next_state = rawget(self, "_next_state")
		local name = type(next_state) == "table" and rawget(next_state, "__class_name")

		if type(name) == "string" then
			state.current_state = name
		end
	end

	local function after(self)
		local current = rawget(self, "_state")
		local name = current and current.__class_name

		state.current_state = name or state.current_state
		log("STATE %s -> %s", tostring(rawget(self, "_name")), tostring(name))
	end

	local function pass(self, ...)
		pcall(after, self)

		return ...
	end

	GameStateMachine._change_state = function(self, ...)
		pcall(before, self)

		return pass(self, orig(self, ...))
	end
end

local function hook_title()
	local StateTitle = get_class("StateTitle")

	if not StateTitle or type(StateTitle.on_enter) ~= "function" then
		log("HOOK StateTitle.on_enter not found")

		return
	end

	local orig = StateTitle.on_enter

	local function marker(params)
		state.title_hook_fired = true

		local is_booting = type(params) == "table" and params.is_booting

		log("TITLE StateTitle.on_enter is_booting=%s steam_connected=%s", tostring(is_booting), steam_connected())
	end

	StateTitle.on_enter = function(...)
		pcall(marker, (select(3, ...)))

		return orig(...)
	end
end

local function hook_signin()
	local AccountService = get_class("AccountService")

	if not AccountService then
		local ok, module = pcall(require, "scripts/managers/data_service/services/account_service")

		AccountService = ok and type(module) == "table" and module or nil
	end

	if not AccountService or type(AccountService.signin) ~= "function" then
		log("HOOK AccountService.signin not found")

		return
	end

	local orig = AccountService.signin

	-- signin ends in :catch, so a failed sign-in usually resolves with nil rather than rejecting.
	local function on_ok(result)
		pcall(function()
			log("SIGNIN resolved type=%s", type_name(result))
			schema(result, "signin_result")
		end)
	end

	local function on_err(err)
		pcall(function()
			local description = type(err) == "table" and err.description

			if type(description) == "string" then
				description = redact(description)

				if #description > 80 then
					description = description:sub(1, 80) .. "..."
				end
			else
				description = "<" .. type(description) .. ">"
			end

			log("SIGNIN rejected type=%s description=%s", type_name(err), description)

			if type(err) == "table" then
				schema(err, "signin_error")
			end
		end)
	end

	local function attach(promise)
		if type(promise) == "table" and type(promise.next) == "function" then
			promise:next(on_ok, on_err)
		else
			log("SIGNIN returned %s, not a promise", type_name(promise))
		end
	end

	local function pass(...)
		pcall(attach, (...))

		return ...
	end

	AccountService.signin = function(...)
		pcall(log, "SIGNIN start")

		return pass(orig(...))
	end
end

-- Install.
log(
	"DESCRIPTOR FRAME_INDEX=%s HAS_STEAM=%s steam_connected=%s mode=%s",
	tostring(rawget(_G, "FRAME_INDEX")),
	tostring(rawget(_G, "HAS_STEAM")),
	steam_connected(),
	mode
)
if capture then
	local capture_path, capture_error = capture.path()

	-- /fullsolo log takes a line with "error" as a problem.
	log("CAPTURE file=%s%s", tostring(capture_path), capture_error and " error=" .. tostring(capture_error) or "")
else
	log("CAPTURE disabled: capture.lua did not load")
end
pcall(hook_change_state)
pcall(hook_title)
pcall(hook_signin)
install_tracer()

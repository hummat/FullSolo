-- Raw local capture for FullSolo research: one JSON object per line in
-- mods/FullSoloProbe/capture-<n>.jsonl, record-<UTC launch time>-<n>.jsonl or online.jsonl.
-- Contains account, character and item data and stays on the test machine or in ignored
-- evidence/ and local/. Values under auth-secret keys (tokens, tickets, signatures) and JWT
-- strings are replaced before writing.
-- Raw Lua: loaded by early.lua at descriptor time.

local M = {}

local DIR = "./../mods/FullSoloProbe/"
local MAX_DEPTH = 24
local SECRET_KEYS = {
	"token",
	"ticket",
	"jwt",
	"password",
	"secret",
	"authorization",
	"cookie",
	"credential",
	"signature",
	"policy",
	"key-pair",
	"pem",
	"cert",
	"invite_code",
}
-- Exact keys that contain a secret substring but hold ordinary game data (legal acceptance state).
local NON_SECRET_KEYS = { privacy_policy = true }

local file, path, open_error, seq, disabled = nil, nil, nil, 0, false
local name_format = "capture-%03d.jsonl"
local replace_name
local context = function()
	return nil, nil
end

local function is_secret_key(key)
	local lower = string.lower(key)

	if NON_SECRET_KEYS[lower] then
		return false
	end

	for i = 1, #SECRET_KEYS do
		if lower:find(SECRET_KEYS[i], 1, true) then
			return true
		end
	end

	return false
end

M.is_secret_key = is_secret_key

local function clean_string(s)
	if s:sub(1, 3) == "eyJ" and #s > 40 then
		return "<jwt>"
	end

	if #s > 4096 and s:find("[%z\1-\8\11\12\14-\31]") then
		return string.format("<binary len=%d>", #s)
	end

	return s
end

-- Query parameters with secret names lose their values.
local function clean_url(url)
	if type(url) ~= "string" then
		return url
	end

	return (
		url:gsub("([%?&])([^=&]+)=([^&]*)", function(sep, key, value)
			if is_secret_key(key) then
				return sep .. key .. "=<redacted>"
			end

			return sep .. key .. "=" .. value
		end)
	)
end

M.clean_url = clean_url

local ESCAPES =
	{ ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(s)
	return '"' .. s:gsub('[%c"\\]', function(c)
		return ESCAPES[c] or string.format("\\u%04x", c:byte())
	end) .. '"'
end

-- JSON encoder for arbitrary Lua values: cycles, functions, userdata and class instances are
-- written as markers instead of failing. Secret keys are redacted at any depth.
local function encode(value, out, depth, seen)
	local t = type(value)

	if t == "string" then
		out[#out + 1] = quote(clean_string(value))
	elseif t == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			out[#out + 1] = quote(tostring(value))
		else
			out[#out + 1] = string.format("%.17g", value)
		end
	elseif t == "boolean" then
		out[#out + 1] = tostring(value)
	elseif t == "nil" then
		out[#out + 1] = "null"
	elseif t == "table" then
		if seen[value] then
			out[#out + 1] = '"<cycle>"'

			return
		end

		if depth > MAX_DEPTH then
			out[#out + 1] = '"<depth limit>"'

			return
		end

		seen[value] = true

		local count, n = 0, #value

		for _ in pairs(value) do
			count = count + 1
		end

		if n > 0 and n == count then
			out[#out + 1] = "["

			for i = 1, n do
				if i > 1 then
					out[#out + 1] = ","
				end

				encode(value[i], out, depth + 1, seen)
			end

			out[#out + 1] = "]"
		else
			local mt = getmetatable(value)
			local class_name = type(mt) == "table" and rawget(mt, "__class_name")

			out[#out + 1] = "{"

			local first = true

			if type(class_name) == "string" then
				out[#out + 1] = '"__class":' .. quote(class_name)
				first = false
			end

			for k, v in pairs(value) do
				if not first then
					out[#out + 1] = ","
				end

				first = false

				local key = tostring(k)

				out[#out + 1] = quote(key) .. ":"

				if
					type(k) == "string"
					and is_secret_key(k)
					and v ~= nil
					and type(v) ~= "boolean"
					and type(v) ~= "table"
				then
					out[#out + 1] = '"<redacted>"'
				else
					encode(v, out, depth + 1, seen)
				end
			end

			out[#out + 1] = "}"
		end

		seen[value] = nil
	else
		out[#out + 1] = quote("<" .. t .. ">")
	end
end

function M.encode(value)
	local out = {}

	encode(value, out, 0, {})

	return table.concat(out)
end

local function open()
	if file or disabled then
		return file
	end

	-- Run 3 found no global io at descriptor time; DML keeps a reference in Mods.lua.io (binaries/mod_loader:19-33).
	local mods = rawget(_G, "Mods")
	local io_lib = type(mods) == "table" and type(mods.lua) == "table" and mods.lua.io or rawget(_G, "io")

	if type(io_lib) ~= "table" or type(io_lib.open) ~= "function" then
		disabled = true
		open_error = "no io library"

		return nil
	end

	if replace_name then
		path = DIR .. replace_name
		file, open_error = io_lib.open(path, "w")
		disabled = file == nil

		return file
	end

	for n = 1, 999 do
		local candidate = DIR .. string.format(name_format, n)
		local existing = io_lib.open(candidate, "r")

		if existing then
			existing:close()
		else
			local err

			file, err = io_lib.open(candidate, "w")
			path = candidate
			open_error = err

			break
		end
	end

	disabled = file == nil

	return file
end

function M.path()
	open()

	return path, open_error
end

-- Takes a string.format pattern with one %d; call before the first write.
function M.set_name_format(format)
	name_format = format
end

-- Call before opening the file; a player launch replaces the previous online snapshot.
function M.replace_file(name)
	replace_name = name
end

function M.set_context(fn)
	context = fn
end

-- Writes one record. fields is a table of top-level fields; data is encoded under "data".
function M.write(kind, label, fields, data)
	local f = open()

	if not f then
		return false
	end

	seq = seq + 1

	local frame, state_name = context()
	local record = {
		seq = seq,
		frame = frame,
		state = state_name,
		kind = kind,
		label = label,
	}

	for k, v in pairs(fields or {}) do
		record[k] = v
	end

	local head = M.encode(record)
	local body = data ~= nil and M.encode(data) or "null"

	local ok, err = f:write(head:sub(1, -2), ',"data":', body, "}\n")

	if ok then
		ok, err = f:flush()
	end

	if not ok then
		-- A failed write can leave a truncated line; stop writing and report the first error.
		f:close()
		file, disabled, open_error = nil, true, tostring(err)

		return false
	end

	return true
end

-- Promise result capture: attaches handlers to a promise without replacing it. Scalar results of
-- methods named like secrets (get_your_standing_invite_code, _hot_join_ticket) are credentials.
function M.attach(promise, kind, label, fields)
	if type(promise) ~= "table" or type(promise.next) ~= "function" then
		return
	end

	local secret_result = type(label) == "string" and is_secret_key(label)

	promise:next(function(value)
		if secret_result and type(value) ~= "table" and value ~= nil then
			value = "<redacted>"
		end

		pcall(M.write, kind, label, fields, { ok = true, value = value })
	end, function(err)
		pcall(M.write, kind, label, fields, { ok = false, error = err })
	end)
end

return M

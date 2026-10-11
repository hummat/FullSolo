-- Redaction boundary of the probe capture (run from the repository root: luajit tests/capture_redaction.lua).
-- Secrets must never reach the JSONL file; ordinary long game strings must survive.
local capture = dofile("mods/FullSoloProbe/scripts/mods/FullSoloProbe/capture.lua")

local failures = 0

local function check(condition, message)
	if not condition then
		failures = failures + 1
		io.stderr:write("FAIL ", message, "\n")
	end
end

local function contains(haystack, needle)
	return haystack:find(needle, 1, true) ~= nil
end

local jwt = "eyJ" .. string.rep("a", 60)
local talents = string.rep("T", 140)
local encoded = capture.encode({
	vivox_token = "SECRET-1",
	body = { ticket = "SECRET-2", vivoxToken = { token = "SECRET-3" }, jwt_sign_key_id = "SECRET-4" },
	pemCerts = "SECRET-5",
	game_udp_cert = "SECRET-6",
	neutral = jwt,
	vocation = { talents = talents },
	data = { { value = { privacy_policy = "ACCEPTED-1" } } },
	url_params = { Policy = "SECRET-7", ["Key-Pair-Id"] = "SECRET-8" },
})

for i = 1, 8 do
	check(not contains(encoded, "SECRET-" .. i), "secret-key value " .. i .. " leaked")
end

check(not contains(encoded, jwt), "JWT value under a neutral key leaked")
check(contains(encoded, talents), "long non-secret game string was removed")
check(contains(encoded, "ACCEPTED-1"), "legal privacy_policy acceptance value was removed")

local url = capture.clean_url("/data/x/account?platform=steam&ticket=SECRET-9&limit=5")
check(not contains(url, "SECRET-9"), "secret query parameter leaked")
check(contains(url, "platform=steam") and contains(url, "limit=5"), "ordinary query parameters were removed")

-- Scalar promise results of secret-named methods (invite code embeds the invite token).
local written = {}

capture.write = function(_, label, _, data)
	written[label] = capture.encode(data)
end

local function settle(label, value)
	local promise = {}

	promise.next = function(_, on_ok)
		on_ok(value)
	end

	capture.attach(promise, "promise", label, nil)
end

settle("PartyImmateriumManager.get_your_standing_invite_code", "i:party:SECRET-10")
settle("PartyImmateriumManager._hot_join_ticket", "SECRET-11")
settle("PartyImmateriumManager.hot_join_party_hub_server", "aws-asg--session")

check(not contains(written["PartyImmateriumManager.get_your_standing_invite_code"], "SECRET-10"), "invite code leaked")
check(not contains(written["PartyImmateriumManager._hot_join_ticket"], "SECRET-11"), "hot-join ticket leaked")
check(contains(written["PartyImmateriumManager.hot_join_party_hub_server"], "aws-asg--session"), "non-secret scalar result was removed")

if failures > 0 then
	os.exit(1)
end

print("capture redaction: ok")

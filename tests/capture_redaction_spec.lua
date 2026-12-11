-- Redaction boundary of the probe capture (run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/capture_redaction_spec.lua).
-- Secrets must never reach the JSONL file; ordinary long game strings must survive.
describe("capture redaction", function()
	local capture = dofile("mods/FullSoloProbe/scripts/mods/FullSoloProbe/capture.lua")

	local function contains(haystack, needle)
		return haystack:find(needle, 1, true) ~= nil
	end

	it("drops secret-key values and JWTs and keeps long game strings", function()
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
			assert.is_true(not contains(encoded, "SECRET-" .. i), "secret-key value " .. i .. " leaked")
		end

		assert.is_true(not contains(encoded, jwt), "JWT value under a neutral key leaked")
		assert.is_true(contains(encoded, talents), "long non-secret game string was removed")
		assert.is_true(contains(encoded, "ACCEPTED-1"), "legal privacy_policy acceptance value was removed")
	end)

	it("drops secret query parameters and keeps ordinary ones", function()
		local url = capture.clean_url("/data/x/account?platform=steam&ticket=SECRET-9&limit=5")
		assert.is_true(not contains(url, "SECRET-9"), "secret query parameter leaked")
		assert.is_true(
			contains(url, "platform=steam") and contains(url, "limit=5"),
			"ordinary query parameters were removed"
		)
	end)

	-- Scalar promise results of secret-named methods (invite code embeds the invite token).
	it("drops scalar promise results of secret-named methods", function()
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

		assert.is_true(
			not contains(written["PartyImmateriumManager.get_your_standing_invite_code"], "SECRET-10"),
			"invite code leaked"
		)
		assert.is_true(
			not contains(written["PartyImmateriumManager._hot_join_ticket"], "SECRET-11"),
			"hot-join ticket leaked"
		)
		assert.is_true(
			contains(written["PartyImmateriumManager.hot_join_party_hub_server"], "aws-asg--session"),
			"non-secret scalar result was removed"
		)
	end)
end)

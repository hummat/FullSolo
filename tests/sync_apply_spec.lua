-- Run from the repository root with busted on LuaJIT: busted tests/sync_apply_spec.lua.
-- FullSoloSync's writes after Apply: each request waits for the previous one, checks the consent again,
-- stops at a refusal, and the notice names what already reached the account.
local Apply = dofile("mods/FullSoloSync/scripts/mods/FullSoloSync/apply.lua")

local ACCOUNT = "00000000-0000-0000-0000-000000000001"

-- A promise the test settles by hand, with Promise.next(on_fulfilled, on_rejected) (promise.lua:101).
local function deferred()
	local promise = {}
	function promise:next(on_fulfilled, on_rejected)
		self.resolve, self.reject = on_fulfilled, on_rejected
		return self
	end
	return promise
end

local sent, notices, refreshes, session, now, run

-- ProfilesService.equip_items_in_slots (profiles_service.lua:167-175),
-- TalentsService.set_talents_for_character (talents_service.lua:58-66) and
-- GearService.attach_item_as_override (gear_service.lua:376-391), each returning a promise.
local profiles, talents, gear = {}, {}, {}
function profiles.equip_items_in_slots(_, character_id, gear_ids, master_ids)
	local promise = deferred()
	sent[#sent + 1] = { call = "equip", id = character_id, gear = gear_ids, master = master_ids, promise = promise }
	return promise
end
function talents.set_talents_for_character(_, character_id, talent_info, specialization_info)
	local promise = deferred()
	sent[#sent + 1] = {
		call = "talents",
		id = character_id,
		talents = talent_info,
		expertise = specialization_info,
		promise = promise,
	}
	return promise
end
function gear.attach_item_as_override(_, item_id, attach_point, gear_id)
	local promise = deferred()
	sent[#sent + 1] = { call = "attach", id = item_id, at = attach_point, gear = gear_id, promise = promise }
	return promise
end

local function plan()
	local tree = { layout = { version = 3 }, node_tiers = { a = { tier = 1 } }, points = 1 }
	local weapon = { weapon = "gear-weapon", weapon_item = "content/items/weapons/lasgun" }
	return {
		account = ACCOUNT,
		operatives = {
			{
				character_id = "zola",
				name = "Zola",
				gear = { slot_primary = "gear-1" },
				items = {},
				talents = { talents = tree },
				cosmetics = {},
				skipped = {},
				changes = 2,
			},
			{
				character_id = "kasr",
				name = "Kasr",
				gear = {},
				items = {},
				talents = {},
				cosmetics = {},
				skipped = {},
				changes = 0,
			},
			{
				character_id = "rho",
				name = "Rho",
				gear = { slot_gear_head = "gear-2" },
				items = {},
				talents = {},
				cosmetics = {
					{
						kind = "weapon skin",
						weapon = weapon.weapon,
						weapon_item = weapon.weapon_item,
						attach_point = "slot_weapon_skin",
						gear = "gear-skin",
						item = "content/items/skins/gold",
					},
					{
						kind = "weapon trinket",
						weapon = weapon.weapon,
						weapon_item = weapon.weapon_item,
						attach_point = "attachments.receiver.slot_trinket_1.item",
					},
				},
				skipped = {},
				changes = 3,
			},
		},
	}
end

local function start()
	run = plan()
	Apply.run(run, {
		profiles = profiles,
		talents = talents,
		gear = gear,
		check = function()
			return Apply.consent_problem(session, now)
		end,
		log = function() end,
		notify = function(text)
			notices[#notices + 1] = text
		end,
		item_name = function(master_id)
			return master_id:match("([^/]+)$")
		end,
		refresh = function()
			refreshes = refreshes + 1
		end,
	})
end

local function calls()
	local out = {}
	for _, request in ipairs(sent) do
		out[#out + 1] = request.call .. " " .. request.id
	end
	return out
end

describe("FullSoloSync apply", function()
	before_each(function()
		sent, notices, refreshes = {}, {}, 0
		session = { account = ACCOUNT }
		now = { account_id = ACCOUNT }
	end)

	it("sends one write at a time and refreshes once all landed", function()
		start()
		assert.are.same({ "equip zola" }, calls(), "a write went out before the previous one resolved")
		assert.are.same({ slot_primary = "gear-1" }, sent[1].gear)
		assert.are.same({}, sent[1].master)
		sent[1].promise.resolve()
		assert.are.same({ "equip zola", "talents zola" }, calls())
		assert.are.equal(run.operatives[1].talents.talents.node_tiers, sent[2].talents.node_tiers)
		assert.is_nil(sent[2].expertise)
		sent[2].promise.resolve()
		sent[3].promise.resolve()
		assert.are.same({ "equip zola", "talents zola", "equip rho", "attach gear-weapon" }, calls())
		-- Items.equip_weapon_skin's request (items.lua:1180-1186).
		assert.are.equal("slot_weapon_skin", sent[4].at)
		assert.are.equal("gear-skin", sent[4].gear)
		sent[4].promise.resolve()
		-- Items.equip_weapon_trinket without a trinket item sends no gear id, the removal (items.lua:1206-1208).
		assert.are.equal("attachments.receiver.slot_trinket_1.item", sent[5].at)
		assert.is_nil(sent[5].gear)
		sent[5].promise.resolve()
		assert.are.equal(5, #sent)
		assert.are.equal(1, refreshes)
		assert.are.same({
			"FullSolo: applied the gear of Zola, talents of Zola, gear of Rho, weapon skin on lasgun, "
				.. "weapon trinket on lasgun",
		}, notices)
	end)

	it("stops at a refused write, refreshes and names what already landed", function()
		start()
		sent[1].promise.resolve()
		sent[2].promise.reject("409")
		assert.are.same({ "equip zola", "talents zola" }, calls())
		assert.are.equal(1, refreshes, "the menu kept the profiles from before the gear write")
		assert.are.same({
			"FullSolo: stopped before the talents of Zola: the online service refused it. "
				.. "Already applied: the gear of Zola.",
		}, notices)
	end)

	it("sends no further write once the consent ends between requests", function()
		local endings = {
			{
				"the main menu closed",
				function()
					session.ended = true
				end,
			},
			{
				"the game hit an error",
				function()
					session.error = true
				end,
			},
			{
				"FullSoloOffline is loaded",
				function()
					now.offline = true
				end,
			},
			{
				"the signed-in account changed",
				function()
					now.account_id = nil
				end,
			},
			{
				"the signed-in account changed",
				function()
					now.account_id = "someone-else"
				end,
			},
		}
		for _, ending in ipairs(endings) do
			sent, notices, refreshes = {}, {}, 0
			session = { account = ACCOUNT }
			now = { account_id = ACCOUNT }
			start()
			ending[2]()
			sent[1].promise.resolve()
			assert.are.same({ "equip zola" }, calls(), ending[1])
			assert.are.equal(0, refreshes, ending[1])
			assert.are.same({
				"FullSolo: stopped before the talents of Zola: " .. ending[1] .. ". Already applied: the gear of Zola.",
			}, notices)
		end

		-- Between two weapon cosmetics too.
		sent, notices, refreshes = {}, {}, 0
		session = { account = ACCOUNT }
		now = { account_id = ACCOUNT }
		start()
		for index = 1, 3 do
			sent[index].promise.resolve()
		end
		now.account_id = "someone-else"
		sent[4].promise.resolve()
		assert.are.equal(4, #sent, "the trinket write went out after the account changed")
		assert.are.same({
			"FullSolo: stopped before the weapon trinket on lasgun: the signed-in account changed. "
				.. "Already applied: the gear of Zola, talents of Zola, gear of Rho, weapon skin on lasgun.",
		}, notices)
	end)

	it("sends nothing when the consent ended before Apply", function()
		session.ended = true
		start()
		assert.are.same({}, calls())
		assert.are.same(
			{ "FullSolo: stopped before the gear of Zola: the main menu closed. Nothing was applied." },
			notices
		)
	end)
end)

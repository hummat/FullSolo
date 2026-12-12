-- Sends a confirmed FullSoloSync plan through the game's own clients, one request at a time, and checks
-- before every request that the player's consent still holds. The services and the consent check arrive
-- through ctx, so busted can drive it. Darktide-Source-Code 7c1725139 (1.14.2).
local Apply = {}

-- Why the consent given in the popup no longer holds, or nil. session = { account, ended, error } belongs
-- to the main menu the popup was shown in: ended once that StateMainMenu exits, error once StateError
-- begins (it logs the account out, state_error.lua:22-56). now = { offline, account_id } is read at the
-- moment of the write; the backend builds each request path from the subject signed in at dispatch
-- (backend_utilities.lua:237-242,273-281).
function Apply.consent_problem(session, now)
	if session.ended then
		return "the main menu closed"
	end
	if session.error then
		return "the game hit an error"
	end
	if now.offline then
		return "FullSoloOffline is loaded"
	end
	if type(now.account_id) ~= "string" or now.account_id ~= session.account then
		return "the signed-in account changed"
	end
end

-- The writes of a plan in order: per operative the inventory PUT, the vocation PUT, then one override
-- PUT per weapon skin or trinket, each weapon's skin before its trinkets (plan.lua plan_weapon_cosmetics).
local function writes(plan)
	local queue = {}
	for _, entry in ipairs(plan.operatives) do
		if next(entry.gear) ~= nil then
			queue[#queue + 1] = { entry = entry, kind = "gear" }
		end
		if entry.talents.talents or entry.talents.expertise then
			queue[#queue + 1] = { entry = entry, kind = "talents" }
		end
		for _, cosmetic in ipairs(entry.cosmetics) do
			queue[#queue + 1] = { entry = entry, kind = cosmetic.kind, cosmetic = cosmetic }
		end
	end
	return queue
end

local function label(write, ctx)
	if write.cosmetic then
		return write.kind .. " on " .. ctx.item_name(write.cosmetic.weapon_item)
	end
	return write.kind .. " of " .. tostring(write.entry.name or write.entry.character_id)
end

-- One request; returns the service's promise.
local function send(write, ctx)
	local entry = write.entry
	local id = entry.character_id
	local cosmetic = write.cosmetic
	if cosmetic then
		ctx.log(
			"call attach_item_as_override character=%s weapon=%s at=%s gear=%s",
			id,
			cosmetic.weapon,
			cosmetic.attach_point,
			cosmetic.gear or "none"
		)
		-- The stock skin and trinket calls (items.lua:1180-1186,1199-1209) through gear_service.lua:376-391
		-- and gear.lua:125-140: PUT <account>/gear/<weapon>/overrides/<attach point> {itemRef = gear id},
		-- without a body when the gear id is nil, which drops the override.
		return ctx.gear:attach_item_as_override(cosmetic.weapon, cosmetic.attach_point, cosmetic.gear)
	end
	if write.kind == "gear" then
		local slots = {}
		for slot, gear_id in pairs(entry.gear) do
			slots[#slots + 1] = slot .. "=" .. gear_id
		end
		table.sort(slots)
		ctx.log("call equip_items_in_slots character=%s %s", id, table.concat(slots, " "))
		-- profiles_service.lua:167-175, characters.lua:32-55. No master names: the save holds gear ids only.
		return ctx.profiles:equip_items_in_slots(id, entry.gear, {})
	end
	local info, expertise = entry.talents.talents, entry.talents.expertise
	ctx.log(
		"call set_talents_for_character character=%s talents=%s expertise=%s",
		id,
		tostring(info ~= nil),
		tostring(expertise ~= nil)
	)
	-- talents_service.lua:58-66, characters.lua:171-176,336-386.
	return ctx.talents:set_talents_for_character(
		id,
		info and { layout = info.layout, node_tiers = info.node_tiers },
		expertise and { layout = expertise.layout, node_tiers = expertise.node_tiers }
	)
end

-- Applies the plan write by write. Stops at the first refused write or broken consent; the profiles are
-- then refreshed while the consent holds, and the notice names what already reached the account.
-- ctx = { profiles (ProfilesService), talents (TalentsService), gear (GearService), check() -> consent
-- problem or nil, log(fmt, ...), notify(text), item_name(master id) -> display name,
-- refresh() (StateMainMenu._refresh_profiles, state_main_menu.lua:115-129) }.
function Apply.run(plan, ctx)
	local queue, applied = writes(plan), {}
	local index = 0

	local function finish(stopped, reason)
		if ctx.check() == nil then
			local ok, err = pcall(ctx.refresh)
			if not ok then
				ctx.log("refresh error %s", tostring(err))
			end
		end
		local names = table.concat(applied, ", ")
		if not stopped then
			ctx.log("applied writes=%d", #applied)
			ctx.notify("FullSolo: applied the " .. names)
			return
		end
		ctx.log(
			"stopped character=%s at %s reason=%s writes=%d",
			stopped.entry.character_id,
			stopped.kind,
			reason,
			#applied
		)
		ctx.notify(
			string.format("FullSolo: stopped before the %s: %s. ", label(stopped, ctx), reason)
				.. (#applied > 0 and "Already applied: the " .. names .. "." or "Nothing was applied.")
		)
	end

	local function step()
		index = index + 1
		local write = queue[index]
		if not write then
			return finish()
		end
		local problem = ctx.check()
		if problem then
			return finish(write, problem)
		end
		local called, promise = pcall(send, write, ctx)
		if not called then
			ctx.log("error character=%s %s", write.entry.character_id, tostring(promise))
			return finish(write, "the game raised an error")
		end
		-- promise.lua:101 Promise.next(on_fulfilled, on_rejected).
		promise:next(function()
			ctx.log("result %s character=%s ok", write.kind, write.entry.character_id)
			applied[#applied + 1] = label(write, ctx)
			step()
		end, function(err)
			ctx.log("result %s character=%s failed %s", write.kind, write.entry.character_id, tostring(err))
			finish(write, "the online service refused it")
		end)
	end

	step()
end

return Apply

-- FullSoloOffline router part: Havoc's terminal routes. router.lua loads it through Mods.file.dofile with the parts'
-- shared `lib` table as its argument.
local lib = ...

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local UUID = lib.UUID
	local copy = lib.copy
	local account = ctx.account
	local data = ctx.data
	local grant = ctx.grant
	local havoc = ctx.havoc
	local log = ctx.log
	local selection = ctx.selection
	local store = ctx.store
	local wallet_owner = ctx.wallet_owner

	-- Havoc (issue #12; havoc.lua): the terminal's requests for an account the capture shows unlocked
	-- (account core havoc_unlock_status, havoc_service.lua:133-198). The captured online Havoc state only
	-- seeds the first order (Havoc.seed); it is never served as captured.
	-- Paths: backend/havoc.lua:7-205,295-313 and backend/orders.lua:7-117 under /data/<account>/. The weekly
	-- reward (issue #34): an ended week with a rank is served unpaid until PUT synchronize claims it. Any other
	-- Havoc request (history, another week, personal mission reads) stays denied.
	local havoc_prefix = "/data/" .. account .. "/"
	local function havoc_ready()
		if not havoc then
			return nil, "havoc unavailable"
		end
		if not havoc.unlocked(data.account_core.data[1].value.havoc_unlock_status) then
			return nil, "havoc locked"
		end
		if not store.enabled then
			return nil, "save disabled"
		end
		return true
	end
	-- The saved state; with `first_order`, the first order is made and saved when there is none.
	local function havoc_state(first_order)
		local saved = store.state.havoc
		if saved or not first_order then
			return saved
		end
		local first, problem = havoc.start()
		if not first then
			return nil, problem
		end
		if not store:commit(function(draft)
			draft.havoc = copy(first)
		end) then
			return nil, "save write failed"
		end
		log(
			"HAVOC order created rank="
				.. first.order.rank
				.. " charges="
				.. first.order.charges
				.. " highest="
				.. first.highest
				.. " from="
				.. havoc.seed.source
		)
		return store.state.havoc
	end
	-- One table, so request() gains a single upvalue (LuaJIT allows 60 per function).
	local havoc_routes = {}
	-- The body of a Havoc GET, or nil and a reason; nil without a reason for a path that is not Havoc's.
	function havoc_routes.get(path)
		if type(path) ~= "string" or path:sub(1, #havoc_prefix) ~= havoc_prefix then
			return nil
		end
		local rest = path:sub(#havoc_prefix + 1)
		local week = rest:match("^havoc/status/([^/?]+)$")
		local order_id = rest:match("^orders/(" .. UUID .. ")$")
		if
			not (
				week
				or order_id
				or rest == "havoc/eligible"
				or rest == "havoc/latest"
				or rest == "havoc/summary"
				or rest == "orders/type/havoc"
				or rest == "account/missions"
			)
		then
			return nil
		end
		local ready, problem = havoc_ready()
		if not ready then
			return nil, problem
		end
		-- havoc_service.lua:332-351: eligible sets the presence status Play requires (:355-381).
		if rest == "havoc/eligible" then
			return { eligible = true }
		end
		local saved
		saved, problem = havoc_state(rest == "orders/type/havoc")
		if problem then
			return nil, problem
		end
		if rest == "havoc/latest" then
			return havoc.status(saved)
		end
		if rest == "havoc/summary" then
			return havoc.summary(saved)
		end
		if rest == "account/missions" then
			return { missions = havoc.ongoing(saved) }
		end
		if rest == "orders/type/havoc" then
			return { orders = { havoc.served_order(saved) } }
		end
		if week then
			local status = havoc.week_status(saved, week)
			if not status then
				return nil, "other week"
			end
			return status
		end
		-- orders.lua:7-19, read after a cancel (havoc_background_view.lua:141-146).
		if not saved or saved.order.id ~= order_id then
			return nil, "unknown order"
		end
		return { order = havoc.served_order(saved) }
	end
	-- The save mutation that stores a next Havoc state.
	function havoc_routes.saved(next_state)
		return function(draft)
			draft.havoc = copy(next_state)
		end
	end
	-- PUT havoc/synchronize: the ended week's payout under FullSolo's rule (havoc.claim, Havoc.WEEK_REWARD),
	-- credited once to the selected operative's wallets, or the account's where the capture holds the
	-- currency there (wallet_owner). The rewards list only what a captured wallet takes; the client re-reads
	-- the wallets when any is positive (havoc_service.lua:303-322). Nothing due answers an empty list.
	function havoc_routes.claim(saved)
		local next_state, due, ended = havoc.claim(saved)
		local body = { highestRank = saved and saved.highest or havoc.seed.highest, rewards = {} }
		if not next_state then
			return false, { status = 200, body = body }, "HAVOC week reward none due"
		end
		local id = selection() or account
		local line = "HAVOC week reward week=" .. ended.week .. " rank=" .. ended.rank
		for _, reward in ipairs(due) do
			if reward.amount > 0 and wallet_owner(id, reward.type) then
				body.rewards[#body.rewards + 1] = reward
				line = line .. " " .. reward.type .. "=+" .. reward.amount
			end
		end
		return function(draft)
			draft.havoc = copy(next_state)
			for _, reward in ipairs(body.rewards) do
				grant(draft, id, reward.type, reward.amount)
			end
		end,
			{ status = 200, body = body },
			line,
			"FullSolo saved your Havoc weekly reward"
	end
	-- A Havoc write: the save mutation (false for an answer that changes nothing), the response, the log
	-- label and an optional notice, or nil and a reason; nil without a reason for a path that is not Havoc's.
	-- The activation's participants are not read (offline the strike team is the player).
	function havoc_routes.write(method, path)
		if type(path) ~= "string" or path:sub(1, #havoc_prefix) ~= havoc_prefix then
			return nil
		end
		local rest = path:sub(#havoc_prefix + 1)
		local activate = method == "POST" and rest:match("^orders/(" .. UUID .. ")/activate$")
		local cancel = method == "DELETE" and rest:match("^account/missions/(" .. UUID .. ")$")
		local reject = method == "DELETE" and rest:match("^havoc/orders/(" .. UUID .. ")$")
		local sync = method == "PUT" and rest == "havoc/synchronize"
		if not (activate or cancel or reject or sync) then
			return nil
		end
		local ready, problem = havoc_ready()
		if not ready then
			return nil, problem
		end
		local saved = store.state.havoc
		if sync then
			return havoc_routes.claim(saved)
		end
		if not saved then
			return nil, "no order"
		end
		local next_state, result
		if activate then
			next_state, result = havoc.activate(saved, activate)
			if not next_state then
				return nil, result
			end
			return havoc_routes.saved(next_state),
				{ status = 200, body = { mission = result } },
				"HAVOC activated rank=" .. saved.order.rank .. " charges=" .. next_state.order.charges
		elseif cancel then
			next_state, result = havoc.cancel(saved, cancel)
			if not next_state then
				return nil, result
			end
			return havoc_routes.saved(next_state),
				{ status = 200, body = {} },
				"HAVOC mission cancelled rank=" .. saved.order.rank .. " charges=" .. saved.order.charges
		end
		next_state, result = havoc.reject(saved, reject)
		if not next_state then
			return nil, result
		end
		return havoc_routes.saved(next_state), { status = 200, body = {} }, result
	end

	ctx.havoc_routes = havoc_routes
end

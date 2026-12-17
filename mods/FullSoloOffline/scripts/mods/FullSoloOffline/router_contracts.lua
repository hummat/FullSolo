-- FullSoloOffline router part: Melk's contracts: the save field's checks and progress rule, and the contract routes.
-- router.lua loads it through Mods.file.dofile with the parts' shared `lib` table as its argument.
local lib = ...
local UUID = lib.UUID
local natural = lib.natural
local only_fields = lib.only_fields
local valid_list = lib.valid_list

-- Melk's contracts as stores.lua generates them (issues #9 and #30): the task types FullSolo observes,
-- progress within the count, a task fulfilled exactly at its count and paid then (so rewarded with it), the
-- contract fulfilled exactly when every task is and rewarded only after. No captured data is involved,
-- so a game-data re-sync never invalidates the saved contract of a known operative. Problems carry no ids.
local CONTRACT_FIELDS = {
	id = true,
	rotation = true,
	creationTime = true,
	refreshTime = true,
	reward = true,
	rerollCost = true,
	fulfilled = true,
	rewarded = true,
	tasks = true,
}
local TASK_FIELDS = { id = true, fulfilled = true, rewarded = true, reward = true, criteria = true }
local CRITERIA_FIELDS = { taskType = true, count = true, value = true, complexity = true }
local COMPLEXITIES = { easy = true, medium = true, hard = true }
local RESOURCES = { plasteel = true, diamantine = true }
-- Pickups by the team stat that counts the ones carried (stat_definitions.lua:3545-3606); minion kill tasks
-- name a sub-faction and attack type of the team_<enemy>_killed_with_<weapon> stats (:624-678).
local PICKUP_STATS = { grimoire = "grimoire_carried", tome = "scriptures_carried" }
local MINION_ENEMIES, MINION_WEAPONS = { cultist = true, renegade = true }, { melee = true, ranged = true }
local function amount_of(value, currency)
	return type(value) == "table"
		and only_fields(value, { type = true, amount = true })
		and value.type == currency
		and natural(value.amount)
end
local function epoch_ms(value)
	return type(value) == "string" and value:match("^%d+$") ~= nil
end
local function name_list(list, allowed)
	if type(list) ~= "table" or #list == 0 then
		return false
	end
	local count = 0
	for _ in pairs(list) do
		count = count + 1
	end
	if count ~= #list then
		return false
	end
	for _, name in ipairs(list) do
		if not allowed[name] then
			return false
		end
	end
	return true
end
-- Each task type's own criteria fields, as the record's contracts hold them, with their checks.
local TASK_TYPES = {
	CompleteMissions = {},
	CompleteMissionsNoDeath = {},
	KillBosses = {},
	CollectResource = {
		resourceTypes = function(value)
			return name_list(value, RESOURCES)
		end,
	},
	CollectPickup = {
		pickupTypes = function(value)
			return name_list(value, PICKUP_STATS)
		end,
		pickupType = function(value)
			return type(value) == "string" and PICKUP_STATS[value] ~= nil
		end,
	},
	KillMinions = {
		enemyType = function(value)
			return type(value) == "string" and MINION_ENEMIES[value] ~= nil
		end,
		weaponType = function(value)
			return type(value) == "string" and MINION_WEAPONS[value] ~= nil
		end,
	},
}
local function criteria_valid(criteria)
	local fields = type(criteria) == "table" and TASK_TYPES[criteria.taskType]
	if not fields then
		return false
	end
	for key in pairs(criteria) do
		if not CRITERIA_FIELDS[key] and not fields[key] then
			return false
		end
	end
	for key, check in pairs(fields) do
		if not check(criteria[key]) then
			return false
		end
	end
	return true
end
local function stat_count(value)
	return type(value) == "number" and value > 0 and value < math.huge and math.floor(value) or 0
end
-- A won mission's progress on a task (FullSolo's rule; the server's tracking is unobserved). CompleteMissions
-- counts the mission, CollectResource the listed materials the tactical overlay counted (early.lua). The rest
-- read `stats`, the mission's stats at its end (early.lua contract_stats; nil counts nothing): KillMinions
-- and KillBosses the stats the tactical overlay adds to their progress (contract_settings.lua:18-23,73-90;
-- hud_element_tactical_overlay_blueprints.lua:462-471), CollectPickup the listed pickups carried,
-- CompleteMissionsNoDeath the mission when the operative never died (session_deaths,
-- stat_definitions.lua:1497-1510).
local function contract_gain(criteria, materials, stats)
	local kind, gain = criteria.taskType, 0
	if kind == "CompleteMissions" then
		return 1
	end
	if kind == "CollectResource" then
		for _, resource in ipairs(criteria.resourceTypes) do
			gain = gain + stat_count(tonumber(materials[resource]))
		end
		return gain
	end
	if type(stats) ~= "table" then
		return 0
	end
	if kind == "CompleteMissionsNoDeath" then
		return stats.session_deaths == 0 and 1 or 0
	end
	if kind == "KillBosses" then
		return stat_count(stats.session_boss_kills)
	end
	if kind == "KillMinions" then
		return stat_count(stats["team_" .. criteria.enemyType .. "_killed_with_" .. criteria.weaponType])
	end
	for _, pickup in ipairs(criteria.pickupTypes) do
		gain = gain + stat_count(stats[PICKUP_STATS[pickup]])
	end
	return gain
end
local function contract_problem(contract)
	if type(contract) ~= "table" or not only_fields(contract, CONTRACT_FIELDS) then
		return "wrong-type"
	end
	if type(contract.id) ~= "string" or not contract.id:match("^" .. UUID .. "$") then
		return "wrong-id"
	end
	if
		contract.rotation ~= "week"
		or not epoch_ms(contract.creationTime)
		or not epoch_ms(contract.refreshTime)
		or tonumber(contract.creationTime) > tonumber(contract.refreshTime)
	then
		return "wrong-time"
	end
	if not amount_of(contract.reward, "marks") or not amount_of(contract.rerollCost, "credits") then
		return "wrong-amount"
	end
	if type(contract.fulfilled) ~= "boolean" or type(contract.rewarded) ~= "boolean" then
		return "wrong-type"
	end
	local ids, all = { [contract.id] = true }, true
	local function task_valid(task)
		if
			not only_fields(task, TASK_FIELDS)
			or type(task.id) ~= "string"
			or not task.id:match("^" .. UUID .. "$")
			or ids[task.id]
		then
			return false
		end
		ids[task.id] = true
		local criteria = task.criteria
		if not criteria_valid(criteria) then
			return false
		end
		if
			not COMPLEXITIES[criteria.complexity]
			or not natural(criteria.count)
			or criteria.count < 1
			or not natural(criteria.value)
			or criteria.value > criteria.count
		then
			return false
		end
		if
			task.fulfilled ~= (criteria.value == criteria.count)
			or task.rewarded ~= task.fulfilled
			or not amount_of(task.reward, "marks")
		then
			return false
		end
		all = all and task.fulfilled
		return true
	end
	if not valid_list(contract.tasks, task_valid) or #contract.tasks == 0 then
		return "task invalid"
	end
	if contract.fulfilled ~= all or contract.rewarded and not contract.fulfilled then
		return "wrong-state"
	end
end

lib.contract_gain = contract_gain
lib.contract_problem = contract_problem

-- Registers this part's routes over the shared context; later parts read the helpers it adds to ctx.
return function(ctx)
	local Router = lib.Router
	local captured_wallet = lib.captured_wallet
	local copy = lib.copy
	local Promise = ctx.Promise
	local account = ctx.account
	local caller_state = ctx.caller_state
	local character_prefix = ctx.character_prefix
	local data = ctx.data
	local debit = ctx.debit
	local denied = ctx.denied
	local grant = ctx.grant
	local log = ctx.log
	local operative = ctx.operative
	local save = ctx.save
	local store = ctx.store
	local stores = ctx.stores
	local wallet_owner = ctx.wallet_owner

	-- Melk's contracts (issue #9), saved per operative, captured or created. contracts.lua:6-34:
	-- GET <characters>/<char>/contracts/current?createIfMissing=<bool> answers body.contract, a 404 meaning
	-- none (contracts_service.lua:34-44); POST .../contracts/current/complete answers body.contract, whose
	-- reward the client adds to its cached wallet (store_service.lua:534-547); DELETE
	-- .../contracts/current/tasks/<task>?lastTransactionId=<n> answers body.refreshedContract, and the client
	-- debits the reroll cost and moves lastTransactionId on (store_service.lua:503-512). The client never
	-- reports progress; mission_complete tracks it.
	local function contract_path(path)
		if type(path) ~= "string" or path:sub(1, #character_prefix) ~= character_prefix then
			return nil
		end
		return path:sub(#character_prefix + 1):match("^(" .. UUID .. ")/contracts/current(.*)$")
	end
	-- The operative's current contract: the saved one until its refreshTime, and after it while fulfilled
	-- and unpaid, so the next hub visit still completes it (mechanism_hub.lua:87-102). Nil otherwise.
	local function current_contract(id)
		local contract = store.state.contracts and store.state.contracts[id]
		if not contract then
			return nil
		end
		local now = stores and stores.now()
		if not now then
			return nil
		end
		if tonumber(contract.refreshTime) < now and not (contract.fulfilled and not contract.rewarded) then
			return nil
		end
		return contract
	end
	-- get_current_contract always sends createIfMissing (contracts.lua:7-9). A missing contract is created
	-- (stores.contract) and saved only with createIfMissing=true; mechanism_hub.lua:76-89 asks so once
	-- Melk's store was visited.
	local function contract_get(path, id, rest)
		if not operative(id) or (rest ~= "?createIfMissing=true" and rest ~= "?createIfMissing=false") then
			return denied("GET", path)
		end
		if not stores then
			return denied("GET", path, "stores unavailable")
		end
		local state = select(1, caller_state())
		local contract = current_contract(id)
		if contract then
			log("REQUEST GET " .. Router.display_path(path) .. " served state=" .. state)
			return Promise.resolved({ status = 200, body = { contract = copy(contract) } })
		end
		if rest == "?createIfMissing=false" then
			log("REQUEST GET " .. Router.display_path(path) .. " not found (404) state=" .. state)
			return Promise.rejected({ code = 404, status = 404, description = "FullSoloOffline no contract" })
		end
		if not store.enabled then
			return denied("GET", path, "save disabled")
		end
		-- Rewards and reroll costs need the wallets they are paid into and from.
		if not wallet_owner(id, "marks") or not captured_wallet(data, account, "credits") then
			return denied("GET", path, "uncaptured wallet")
		end
		local created_contract, problem = stores.contract()
		if not created_contract then
			return denied("GET", path, problem)
		end
		return save("CONTRACT created tasks=" .. #created_contract.tasks, function(draft)
			draft.contracts = draft.contracts or {}
			draft.contracts[id] = copy(created_contract)
		end, { status = 200, body = { contract = created_contract } })
	end
	-- Complete and reroll: the delta, the response and the log label, or nil and a reason without ids.
	local function contract_write(method, id, rest)
		if not operative(id) then
			return nil, "unknown operative"
		end
		if not stores then
			return nil, "stores unavailable"
		end
		if not store.enabled then
			return nil, "save disabled"
		end
		local contract = current_contract(id)
		if not contract then
			return nil, "no contract"
		end
		if method == "POST" and rest == "/complete" then
			if not contract.fulfilled then
				return nil, "contract unfulfilled"
			end
			if contract.rewarded then
				return nil, "already rewarded"
			end
			local reward = contract.reward
			if not wallet_owner(id, reward.type) then
				return nil, "uncaptured wallet"
			end
			local completed = copy(contract)
			completed.rewarded = true
			return function(draft)
				grant(draft, id, reward.type, reward.amount)
				draft.contracts[id] = copy(completed)
			end,
				{ status = 200, body = { contract = completed } },
				"CONTRACT completed " .. reward.type .. "=+" .. reward.amount
		end
		local task_id, transaction = rest:match("^/tasks/(" .. UUID .. ")%?lastTransactionId=(%d+)$")
		if method ~= "DELETE" or not task_id then
			return nil, "unknown contract request"
		end
		local index
		for position, task in ipairs(contract.tasks) do
			if task.id == task_id then
				index = position
			end
		end
		if not index then
			return nil, "unknown task"
		end
		-- contracts_view.lua:230-232 offers rerolls of unfulfilled tasks only.
		if contract.tasks[index].fulfilled then
			return nil, "task fulfilled"
		end
		local cost = contract.rerollCost
		local charge, problem = debit({ latestTransactionId = tonumber(transaction) }, cost)
		if not charge then
			return nil, problem
		end
		local refreshed, issue = stores.rerolled(contract, index)
		if not refreshed then
			return nil, issue
		end
		return function(draft)
			charge(draft)
			draft.contracts[id] = copy(refreshed)
		end,
			{ status = 200, body = { refreshedContract = refreshed } },
			"CONTRACT reroll " .. cost.type .. "=-" .. cost.amount
	end

	ctx.contract_path = contract_path
	ctx.current_contract = current_contract
	ctx.contract_get = contract_get
	ctx.contract_write = contract_write
end

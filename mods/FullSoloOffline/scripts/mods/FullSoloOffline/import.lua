-- The accepted dataset stays in import/data until the launcher moves it into data.
-- The save slot is the commit record: an untagged/old slot uses the base, a slot tagged
-- with this import uses the staged dataset. Merely writing an accept marker cannot switch data.
local Import = {}

-- pending.operatives lists the operatives the import replaces, each a choice of its own with its id and
-- whether it also progressed offline, and `build` when only its look, loadout and gear changed online
-- (resync.py stage_import); pending.account what the online account
-- gained (resync.py account_changes): currencies = { [type] = gain }, items = count, penances/havoc = true.
-- An import without account changes has no account field.
local function valid_summary(operatives, account)
	account = account == nil and {} or account
	if type(operatives) ~= "table" or type(account) ~= "table" or (#operatives == 0 and next(account) == nil) then
		return false
	end
	for _, entry in ipairs(operatives) do
		if
			type(entry) ~= "table"
			or type(entry.id) ~= "string"
			or type(entry.offline_progress) ~= "boolean"
			or type(entry.name) ~= "string"
			or type(entry.archetype) ~= "string"
			or type(entry.offline_level) ~= "number"
			or type(entry.online_level) ~= "number"
		then
			return false
		end
	end
	for key, value in pairs(account) do
		if key == "currencies" and type(value) == "table" then
			for currency, gain in pairs(value) do
				if type(currency) ~= "string" or type(gain) ~= "number" then
					return false
				end
			end
		elseif
			not (key == "items" and type(value) == "number" or (key == "penances" or key == "havoc") and value == true)
		then
			return false
		end
	end
	return true
end

function Import.resolve(base, options)
	local function refuse(reason, store)
		options.notify("FullSolo skipped the online import: " .. reason .. ".")
		return base, store
	end
	local pending = options.read_json("pending.json")
	local accept = options.read("accept")
	-- A choice the popup saved that declines a part; fullsolo.py apply_import_choice applies it before a start.
	local choice = options.read_json("choice.json")
	if pending == nil and accept == nil and choice == nil then
		return base, options.open(base)
	end
	if
		type(pending) ~= "table"
		or type(pending.id) ~= "string"
		or #pending.id ~= 64
		or not pending.id:match("^%x+$")
		or (accept ~= nil and accept ~= pending.id)
		or (choice ~= nil and (type(choice) ~= "table" or choice.id ~= pending.id))
		or (accept and choice)
	then
		return refuse("the staged import is incomplete", options.open(base))
	end
	if pending.id == base.binding.offline_import_id then
		return base, options.open(base)
	end
	if choice then
		-- Only the launcher applies a saved choice, so it hasn't run since the player answered.
		options.notify(
			"FullSolo hasn't imported the online progress you chose yet: quit, run offline (Play offline) "
				.. "and start Darktide again."
		)
		return base, options.open(base)
	end
	if
		pending.base_manifest_sha256 ~= base.manifest.manifest_sha256
		or pending.capture_sha256 ~= base.binding.capture_sha256
		or pending.account_sub ~= base.binding.account_sub
		or type(pending.base_generation) ~= "number"
		or pending.base_generation < 1
		or pending.base_generation ~= math.floor(pending.base_generation)
		or pending.base_generation >= 2 ^ 53 - 1
		or not valid_summary(pending.operatives, pending.account)
	then
		return refuse("the offline data changed", options.open(base))
	end

	local staged = options.load_staged()
	local state = options.read_json("state.json")
	if
		not staged
		or staged.manifest.manifest_sha256 ~= pending.manifest_sha256
		or staged.binding.offline_import_id ~= pending.id
		or staged.binding.capture_sha256 ~= base.binding.capture_sha256
		or staged.binding.account_sub ~= base.binding.account_sub
		or type(state) ~= "table"
		or not staged.validate(state)
	then
		return refuse("the staged data or save is damaged", options.open(base))
	end
	local alternate = {
		id = pending.id,
		base_generation = pending.base_generation,
		validate = staged.validate,
		migrate = staged.migrate,
	}
	local store = options.open(base, accept and alternate or nil)
	if not store or not store.enabled then
		return refuse("the local save is unavailable", store)
	end
	if accept then
		-- A crash after a complete slot write needs no second commit. A torn slot leaves
		-- the base generation as newest, so retry the same commit against that generation.
		if store.import_id ~= pending.id then
			local ok, reason = store:commit_import(state, alternate)
			if not ok then
				return refuse(reason, store)
			end
			options.notify("FullSolo imported your online progress into your local save.")
		end
		return staged, store
	end
	-- Offered even if the save was written since staging: Import.answers sends the answers to the launcher.
	return base, store, pending
end

-- Where the popup's answers go (early.lua show_import): a file name under import/ and its content. The next
-- start commits an accept marker only onto the save the import was staged from (Store:commit_import). A
-- partial choice, or answers given after something wrote the save, go to choice.json instead, and
-- fullsolo.py apply_import_choice stages the chosen parts again onto the save as it is then. Mods can write
-- the save before the player answers: BetterMelk asks for every operative's contract at the main menu, which
-- creates them in a new week. `operatives` maps each offered id to its answer; `account` is nil without an
-- account step.
function Import.answers(pending, generation, operatives, account)
	local all = account ~= false
	for _, import in pairs(operatives) do
		all = all and import
	end
	if all and generation == pending.base_generation then
		return "accept", pending.id
	end
	return "choice.json", { id = pending.id, operatives = operatives, account = account }
end

return Import

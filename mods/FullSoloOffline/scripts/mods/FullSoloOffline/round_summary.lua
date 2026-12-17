-- The end-of-round summary of a mission FullSolo rewarded, split out of early.lua: the wallets refetched and
-- the experience, level, drop and weapon mastery cards SoloPlay's local session report lacks. new(log) returns
-- show_rewards, which early.lua calls after the host's mission end.
local Promise = require("scripts/foundation/utilities/promise")

local RoundSummary = {}

function RoundSummary.new(log)
	-- The end-of-round card of a mission item reward. end_player_view.lua:349-527,588-612 builds a weaponDrop
	-- card from rewards[1].master_id and its overrides (rarity, baseItemLevel), named as
	-- progression_manager.lua:857-917 renames the server's card. Offline the original's fetch_session_report
	-- (progression_manager.lua:71-84) takes SoloPlay's local report, set synchronously with character.rewards
	-- = {} (SoloPlay workarounds/session_report.lua:62-144); end_view.lua:305-316 hands that table to the
	-- summary view later. That path skips _parse_report, where the online drop invalidates the gear cache
	-- (progression_manager.lua:459-466), so drop the cache here (gear_service.lua:75-91).
	local function show_drop(drop)
		local report = Managers.progression and Managers.progression._session_report
		local character = type(report) == "table" and report.character
		if
			type(character) ~= "table"
			or character.local_session_report ~= true
			or type(character.rewards) ~= "table"
		then
			log("REWARD drop card skipped (no local session report)")
		else
			character.rewards[#character.rewards + 1] = {
				kind = "weaponDrop",
				rewards = {
					{
						gear_id = drop.gear_id,
						master_id = drop.master_id,
						reward_type = "gear",
						source = "weaponDrop",
						amount_gained = 0,
						overrides = drop.overrides,
					},
				},
			}
			log("REWARD drop card added")
		end
		local data_service = Managers.data_service
		if data_service and data_service.gear then
			data_service.gear:invalidate_gear_cache()
		end
	end
	-- SoloPlay hides every summary widget for its local report and skips the experience bar's setup (SoloPlay
	-- workarounds/session_report.lua:156-167). With FullSolo's experience in the report, the bar is set up as
	-- end_player_view.lua:336-346 does and its four widgets are shown again; the wallets stay hidden, since
	-- the local report has no salary card for them. The wrapper goes around on_enter, which runs that setup
	-- (:52-76): SoloPlay's hook on the setup is applied when the view is first created (dmf hooks.lua:548-562),
	-- which may be after this wrapper, so a wrapper on the setup itself could end up inside that hook.
	local experience_bar_installed = false
	local function show_experience_bar()
		if experience_bar_installed then
			return
		end
		experience_bar_installed = true
		local EndPlayerView = require("scripts/ui/views/end_player_view/end_player_view")
		local on_enter = EndPlayerView.on_enter
		EndPlayerView.on_enter = function(self, ...)
			on_enter(self, ...)
			local report = self._session_report
			local settings = type(report) == "table" and report.local_session_report and report.experience_settings
			if not settings then
				return
			end
			self._current_level = report.start_character_level
			self._starting_experience = report.starting_experience
			self._max_level = settings.max_level
			self._max_level_experience = settings.max_level_experience
			self._experience_table = settings.experience_table
			local widgets = self._widgets_by_name
			for _, name in ipairs({ "progress_bar", "current_level_text", "next_level_text", "character_progress_text" }) do
				widgets[name].visible = true
			end
			self:_update_experience_bar(0)
			widgets.experience_gain.visible = false
		end
	end
	-- The summary closes once the host's game score end time passes (state_game_score.lua:84-100), which
	-- _calculate_game_score_end sums from the participants' reward cards plus fixed delays
	-- (progression_manager.lua:1132-1222). SoloPlay's participants carry no cards (workarounds/session_report.lua:
	-- 98-109,140), which leaves FullSolo's cards no time (run 28b: the summary closed 7 s after it opened). The
	-- local participant gets one card per card the summary shows, and the end time is calculated again.
	local function retime_summary()
		local progression = Managers.progression
		local report = progression and progression._session_report
		local character = type(report) == "table" and report.character
		local participants = type(report) == "table"
			and type(report.eor) == "table"
			and type(report.eor.team) == "table"
			and report.eor.team.participants
		if type(character) ~= "table" or character.local_session_report ~= true or type(participants) ~= "table" then
			return
		end
		local cards = {}
		for _, card in ipairs(character.rewards or {}) do
			-- _get_level_up_card_time reads level and rewards of the backend's levelUp card (progression_manager.lua:
			-- 1224-1248); the backend card's rewards are empty, the weapon unlocks are counted from the level.
			cards[#cards + 1] = card.kind == "levelUp" and { kind = "levelUp", level = card.level, rewards = {} }
				or { kind = card.kind }
		end
		for _ = 1, #(character.mastery_rewards or {}) do
			cards[#cards + 1] = { kind = "track" }
		end
		local account_id = Managers.player:local_player(1):account_id()
		for _, participant in ipairs(participants) do
			if participant.accountId == account_id then
				participant.rewardCards = cards
			end
		end
		progression:_calculate_game_score_end()
	end
	-- The experience card and the new level (issue #28). Online _parse_report fills them from the report's
	-- xp card, which opens every report of the online record, and from the operative's progression
	-- (progression_manager.lua:95-108,439-445,789-798,857-917). SoloPlay's local report has neither, so the
	-- summary skipped the card and the end view kept the old level (end_view.lua:1075-1083). FullSolo adds the
	-- card as _parse_reward_cards leaves it (end_player_view_blueprints.lua:495-522 reads the details), the
	-- settings and totals _setup_progress_bar reads (end_player_view.lua:303-347), and the new level on the
	-- profile and on the player's participant entry. The start level stays SoloPlay's, the profile's level
	-- when the mission ended. Each level gained gets the record's level-up card, { kind = "levelUp", target =
	-- "character", level, rewards = {} }, after the xp card, with the archetype's weapon unlocks of that level
	-- that _parse_reward_cards adds (progression_manager.lua:913-915,950-971); the summary shows one card per
	-- unlock (end_player_view.lua:376-388).
	local function show_experience(experience)
		local progression = Managers.progression
		local report = progression and progression._session_report
		local character = type(report) == "table" and report.character
		if
			type(character) ~= "table"
			or character.local_session_report ~= true
			or type(character.rewards) ~= "table"
		then
			log("REWARD experience card skipped (no local session report)")
			return
		end
		-- The record's xp cards: { kind = "xp", rewards = { { rewardType = "xp", source = "salary", amount, details } } }.
		table.insert(character.rewards, 1, {
			kind = "xp",
			rewards = {
				{
					reward_type = "xp",
					source = "salary",
					amount_gained = experience.gained,
					details = {
						from_circumstance = experience.from_circumstance,
						from_side_mission = experience.from_side_mission,
						from_side_mission_bonus = 0,
						from_total_bonus = 0,
						total = experience.gained,
					},
				},
			},
		})
		local start_level = character.start_character_level
		for level = start_level + 1, experience.level do
			local card = { kind = "levelUp", target = "character", level = level, rewards = {} }
			progression:_add_level_up_unlocks_to_card(card)
			table.insert(character.rewards, 1 + level - start_level, card)
		end
		local curve = experience.curve
		character.experience_settings =
			{ experience_table = curve, max_level = #curve, max_level_experience = curve[#curve] }
		character.starting_experience = experience.start_xp
		character.current_experience = experience.current_xp
		character.experience_gained = experience.gained
		character.current_character_level = experience.level
		local profile = progression:_get_profile()
		if profile then
			profile.current_level = experience.level
		end
		local account_id = Managers.player:local_player(1):account_id()
		local participants = type(report.eor) == "table"
			and type(report.eor.team) == "table"
			and report.eor.team.participants
		for _, participant in ipairs(type(participants) == "table" and participants or {}) do
			for _, entry in ipairs(participant.accountId == account_id and participant.progression or {}) do
				if entry.type == "character" then
					entry.currentLevel, entry.startXp, entry.currentXp =
						experience.level, experience.start_xp, experience.current_xp
				end
			end
		end
		show_experience_bar()
		log("REWARD experience card added level=" .. start_level .. "->" .. experience.level)
	end
	-- Weapon mastery on the end-of-round card and its tier claims, as _parse_report does online with the
	-- report's track cards (progression_manager.lua:287-354), which the local report skips. `rewards` are
	-- the router's credited tracks in the shape _get_mastery_rewards builds (:493-529). The weapon slot
	-- without a credited track gets the zero-gain entry of :307-327; then every entry gets exp_per_level
	-- (mastery.lua:86-103) and claim_levels_by_new_exp claims the tiers its saved xp reaches
	-- (mastery_service.lua:537-604, through the adapter's tier-claim route). end_player_view.lua:426-475
	-- reads mastery_rewards when the summary view opens, after these promises settle.
	local function show_mastery(rewards)
		local Mastery = require("scripts/utilities/mastery")
		local progression = Managers.progression
		local service = Managers.data_service and Managers.data_service.mastery
		if not progression or not service then
			log("REWARD mastery card skipped (mastery service unavailable)")
			return
		end
		local report = progression._session_report
		local character = type(report) == "table" and report.character
		local mastery_rewards = {}
		for i = 1, #rewards do
			mastery_rewards[i] = rewards[i]
		end
		if type(character) == "table" and character.local_session_report == true then
			character.mastery_rewards = mastery_rewards
			log("REWARD mastery card added tracks=" .. #rewards)
		else
			log("REWARD mastery card skipped (no local session report)")
		end
		local weapon_slots = { slot_primary = true, slot_secondary = true }
		local mastery_promises = {}
		for i = 1, #mastery_rewards do
			weapon_slots[mastery_rewards[i].weapon_slot] = nil
			mastery_promises[i] = service:get_mastery(mastery_rewards[i].trackId)
		end
		-- progression_manager.lua:800-810: the backend profile, else the local player's in a dummy report.
		local profile = progression:_get_profile()
		for slot in pairs(weapon_slots) do
			local item = profile and profile.loadout and profile.loadout[slot]
			if item then
				mastery_promises[#mastery_promises + 1] = service
					:get_mastery_by_pattern(item.parent_pattern)
					:next(function(mastery_data)
						mastery_rewards[#mastery_rewards + 1] = {
							gainedXp = 0,
							weapon_slot = slot,
							startXp = mastery_data.current_xp,
							trackId = mastery_data.id,
							masteryId = item.trait_category,
						}
						return Promise.resolved(mastery_data)
					end)
			end
		end
		local claims = 0
		Promise.all(unpack(mastery_promises))
			:next(function(masteries_data)
				local claim_promises = {}
				for i = 1, #mastery_promises do
					local mastery_data = masteries_data[i]
					-- get_mastery resolves {} for an unknown track (mastery_service.lua:413-415); nothing to claim.
					if type(mastery_data) == "table" and next(mastery_data) ~= nil and mastery_rewards[i] then
						local mastery_reward = mastery_rewards[i]
						mastery_reward.exp_per_level = Mastery.get_weapon_xp_per_level(mastery_data)
						if mastery_reward.gainedXp == 0 then
							mastery_reward.startXp = mastery_data.current_xp or 0
						end
						claim_promises[#claim_promises + 1] = service:claim_levels_by_new_exp(mastery_data)
					end
				end
				claims = #claim_promises
				return Promise.all(unpack(claim_promises))
			end)
			:next(function(claimed)
				-- claim_levels_by_new_exp resolves the refreshed track after claiming, else nothing (:587-603).
				local count = 0
				for i = 1, claims do
					if claimed[i] ~= nil then
						count = count + 1
					end
				end
				log("REWARD mastery claims settled tracks=" .. claims .. " claimed=" .. count)
				retime_summary()
			end)
			:catch(function()
				log("REWARD mastery claims failed")
			end)
	end
	-- After a committed reward (router.mission_complete's result, nil when nothing was saved), once the mission's
	-- session report exists: the end-of-round cards. Online the hub refetches wallets after a mission
	-- (mechanism_hub.lua:120,137-140); offline that path is skipped, so drop the store service's cached wallets
	-- (store_service.lua:384-401,421-429). Progression and profiles have no client cache to drop:
	-- profiles_service.lua:27-88 refetches.
	local function show_rewards(rewarded)
		if not rewarded then
			return
		end
		local data_service = Managers.data_service
		if data_service and data_service.store then
			data_service.store:invalidate_wallets_cache()
		end
		if rewarded.experience then
			show_experience(rewarded.experience)
		end
		if rewarded.drop then
			show_drop(rewarded.drop)
		end
		if rewarded.mastery and #rewarded.mastery > 0 then
			show_mastery(rewarded.mastery)
		end
		retime_summary()
	end
	return show_rewards
end

return RoundSummary

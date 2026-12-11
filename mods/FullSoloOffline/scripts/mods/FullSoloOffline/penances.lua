-- Penance progress in an offline SoloPlay mission (issue #11). Source citations use Darktide e46b8926c.
--
-- Online the dedicated server tracks penances: it hosts the stats session and the achievements manager
-- tracks every penance there (achievements_manager.lua:163, `or DEDICATED_SERVER`). The client hosts no
-- stats session (stats_manager.lua:1033-1050 record nothing without one; hot_join_sync at :724-747 is the
-- only client caller of start_tracking_user) and its achievements manager is no host (:22-27,368-370), so
-- offline nothing advances. In a coop mission this client hosts, this module does what the server does
-- through the game's own code: StatsManager:start_session and start_tracking_user with the session and
-- user configs of stat_configs.lua:5-66, the achievements manager made host, and hook_mission_ended at the
-- mission's end. Stopping the session saves changed backend stats (stats_manager.lua:576-600,758-857) and
-- the manager saves completions (achievements_manager.lua:472-506,541-545), both through PATCH
-- /commendations, which the router keeps in the local save.
--
-- Differences from the server, all FullSolo's rules: only penances the capture holds incomplete and whose
-- trigger is "server" are tracked (Router penances_trackable); the session config leaves flash, private,
-- havoc and live-event values at their defaults, since how the server fills them is unknown; the two
-- times hook_mission_ended carries are the gameplay clock; the session stops when the mission's gameplay
-- state exits, whatever ended it.
local Penances = {}

local INIT_STEP =
	"scripts/game_states/game/gameplay_sub_states/gameplay_init_step_states/gameplay_init_step_mission_server"
local RUN_STATE = "scripts/game_states/game/gameplay_sub_states/gameplay_state_run"

-- `router` is Router.new's object, `log` early.lua's, `require` the game's.
function Penances.install(router, log, require)
	local AchievementFlags = require("scripts/settings/achievements/achievement_flags")
	local AchievementTypes = require("scripts/managers/achievements/achievement_types")
	local StatConfigParser = require("scripts/managers/stats/utility/stat_config_parser")
	local InitStep = require(INIT_STEP)
	local RunState = require(RUN_STATE)
	local active

	local function unavailable(reason)
		log("PENANCE tracking unavailable (" .. reason .. ")")
	end

	-- A penance's progress as the penance view shows it (achievement_types get_progress, for example
	-- increasing_stat_achievement.lua:38-48); nil when its type has none or it fails.
	local function progress(definition, player)
		local kind = AchievementTypes[definition.type]
		if not kind or type(kind.get_progress) ~= "function" then
			return nil
		end
		local ok, value = pcall(kind.get_progress, definition, player)
		return ok and type(value) == "number" and value or nil
	end

	-- Puts back the definitions' own flags.
	local function restore(session)
		for definition, flags in pairs(session.flags) do
			definition.flags = flags
		end
	end

	-- Logs each tracked penance whose progress moved, then stops tracking, which saves through the router.
	local function stop(why)
		local session = active
		if not session then
			return
		end
		active = nil
		local definitions = Managers.achievements:achievement_definitions()
		local ids = {}
		for id in pairs(session.progress) do
			ids[#ids + 1] = id
		end
		table.sort(ids)
		for _, id in ipairs(ids) do
			local now = progress(definitions[id], session.player)
			if now and now ~= session.progress[id] then
				log("PENANCE progress " .. id .. " " .. session.progress[id] .. "->" .. now)
			end
		end
		-- set_host(false) runs _stopped_being_host -> _untrack_achievements (achievements_manager.lua:
		-- 234-248,635-653); the misspelled call is only on the way in (:629-633).
		local ok, problem = pcall(function()
			Managers.stats:stop_session()
			Managers.achievements:set_host(false)
		end)
		restore(session)
		log(
			ok and "PENANCE tracking stopped (" .. why .. ")"
				or "PENANCE tracking stop failed (" .. tostring(problem) .. ")"
		)
	end

	local function start(params)
		local shared_state = params and params.shared_state
		if not (shared_state and shared_state.is_server) then
			return
		end
		local state = Managers.state
		local game_mode = state and state.game_mode and state.game_mode:game_mode_name()
		-- Only a coop mission (game_mode_coop_complete_objective.lua), which SoloPlay hosts locally.
		if game_mode ~= "coop_complete_objective" then
			return
		end
		if active then
			return unavailable("already tracking")
		end
		local trackable, problem = router.penances_trackable()
		if not trackable then
			return unavailable(problem)
		end
		local stats, achievements = Managers.stats, Managers.achievements
		local player = Managers.player:local_player(1)
		if not player or player:account_id() ~= router.account_id then
			return unavailable("no local player")
		end
		-- state_title.lua:628,636 added stats user 1 and achievements player 1 at startup.
		if stats:user_state(1) ~= "idle" then
			return unavailable("stats user not idle")
		end
		if stats:has_session() then
			return unavailable("stats session open")
		end
		if not achievements:has_player(1) then
			return unavailable("no achievements player")
		end
		if achievements._is_host then
			return unavailable("achievements already hosted")
		end
		local danger = state.difficulty:get_danger_settings()
		-- The mission template's mission_type is the MissionTypes key the type_<i>_missions stats compare
		-- (stat_definitions.lua:48-63,2145-2166); difficulty as session_stat_events.lua:15-16 reads it and
		-- the auric flag as game_mode_survival.lua:632-652 does.
		local session_config = {
			mission_name = state.mission:mission_name(),
			mission_type = state.mission:mission().mission_type,
			difficulty = danger and danger.difficulty or 1,
			circumstance_name = state.circumstance:circumstance_name(),
			game_mode_name = game_mode,
			is_auric_mission = danger and danger.is_auric == true or false,
		}
		-- As hot_join_sync builds it (stats_manager.lua:737-746), joined at the start.
		local user_config = {
			peer_id = player:peer_id(),
			local_player_id = 1,
			archetype_name = player:archetype_name(),
			account_id = player:account_id(),
			character_id = player:character_id(),
			joined_at = 0,
		}
		-- start_session keeps nil after a config error (stats_manager.lua:518-522), so validate first.
		problem = StatConfigParser.validate("session", session_config) or StatConfigParser.validate("user", user_config)
		if problem then
			return unavailable("config: " .. problem)
		end
		-- The server tracks every penance; any other host only those flagged allow_solo
		-- (achievements_manager.lua:163,911). The flag is set for exactly the trackable penances, on copies of
		-- the flag sets of the manager's own definitions (:77-109), and cleared on the rest.
		local session =
			{ flags = {}, progress = {}, count = 0, player = player, difficulty = session_config.difficulty }
		for id, definition in pairs(achievements:achievement_definitions()) do
			local allowed = trackable[id] == true
			if (definition.flags[AchievementFlags.allow_solo] and true or false) ~= allowed then
				local flags = {}
				for flag, value in pairs(definition.flags) do
					flags[flag] = value
				end
				flags[AchievementFlags.allow_solo] = allowed or nil
				session.flags[definition], definition.flags = definition.flags, flags
			end
			if allowed then
				session.progress[id], session.count = progress(definition, player), session.count + 1
			end
		end
		-- set_host(true) would reach _became_host, whose call to _track_achievements is misspelled
		-- (achievements_manager.lua:629-633,641-653); set the host flag and track as it means to. Session
		-- stats (those not saved to the backend) start from zero, as a client joining a mission server
		-- clears them (local_sync_stats_state.lua:25-30; stats_manager.lua:411-426).
		local ok, failure = pcall(function()
			stats:clear_session_data(1)
			stats:start_session(session_config)
			stats:start_tracking_user(1, user_config)
			achievements._is_host = true -- luacheck: ignore 122 (the manager's own host flag, :26,646)
			achievements:_track_achievements(1)
		end)
		if not ok then
			pcall(function()
				if achievements._is_host then
					achievements:set_host(false)
				end
				if stats:has_session() then
					stats:stop_session()
				end
			end)
			restore(session)
			return unavailable(tostring(failure))
		end
		active = session
		log(
			"PENANCE tracking started penances="
				.. session.count
				.. " mission="
				.. tostring(session_config.mission_name)
				.. " difficulty="
				.. tostring(session_config.difficulty)
		)
	end

	-- gameplay_init_step_mission_server.lua:7-15: on the dedicated server this step starts the mission
	-- server (Managers.mission_server, absent from the client); the local host starts tracking here.
	local on_enter = InitStep.on_enter
	InitStep.on_enter = function(self, parent, params, ...)
		local value = on_enter(self, parent, params, ...)
		local ok, failure = pcall(start, params)
		if not ok then
			unavailable(tostring(failure))
		end
		return value
	end
	-- gameplay_state_run.lua:54-75 ends the mission's gameplay for any reason; stop before its cleanup.
	local on_exit = RunState.on_exit
	RunState.on_exit = function(self, ...)
		local ok, failure = pcall(stop, "mission left")
		if not ok then
			log("PENANCE tracking stop failed (" .. tostring(failure) .. ")")
		end
		return on_exit(self, ...)
	end
	log("HOOK GameplayInitStepMissionServer.on_enter and GameplayStateRun.on_exit installed (penance tracking)")

	return {
		-- game_mode_coop_complete_objective.lua:153-161 runs once at a mission's end and hands the result to
		-- Managers.mission_server (:158-160). The client source never records hook_mission_ended, so the
		-- dedicated server must; its triggers read (won, difficulty, mission time, play time)
		-- (stat_definitions.lua:1584-1650,4995-5010,7812-7830).
		mission_ended = function(result)
			if not active then
				return
			end
			local ok, failure = pcall(function()
				local t = Managers.time:time("gameplay")
				Managers.stats:record_team("hook_mission_ended", result == "won", active.difficulty, t, t)
			end)
			log(
				ok and "PENANCE mission end recorded won=" .. tostring(result == "won")
					or "PENANCE mission end unavailable (" .. tostring(failure) .. ")"
			)
		end,
	}
end

return Penances

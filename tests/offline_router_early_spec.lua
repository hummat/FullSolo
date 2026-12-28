-- Run from the repository root:
-- luajit /usr/lib/luarocks/rocks-5.1/busted/2.3.0-1/bin/busted tests/offline_router_early_spec.lua.
-- The offline router (tests/offline_router_fixture.lua): early.lua: the installed producer denials, the local sign-in,
-- the reward hooks and the main-menu flow.
-- Only synthetic data. No account exports or original transport are opened.
describe("offline router", function()
	local fixture = dofile("tests/offline_router_fixture.lua")(assert)
	local Router = fixture.Router
	local Creation = fixture.Creation
	local Promise = fixture.Promise
	local account_id = fixture.account_id
	local character_id = fixture.character_id
	local other_id = fixture.other_id
	local foreign_id = fixture.foreign_id
	local account_path = fixture.account_path
	local catalogue = fixture.catalogue
	local data = fixture.data
	local manifest = fixture.manifest
	local logs = fixture.logs
	local log = fixture.log
	local mock_store = fixture.mock_store
	local rejected = fixture.rejected
	local has_log = fixture.has_log
	-- The game's own transport, which the router must never call.
	local original_calls = 0
	local function original_transport()
		original_calls = original_calls + 1
		return Promise.resolved({ body = { official = true } })
	end

	local producer_calls
	local steam_native
	local backend_class
	local account_client
	local expedition_service
	local online_searches
	local session_class
	local play_presses
	local main_menu_view_class
	local terminal_views
	local board_logic_class
	local exit_to_main_menu_state
	local completed
	local game_mode_class
	local terminal_classes, terminal_completed = {}, nil
	local game_mode_manager_class
	local wallet_invalidations
	local early_store
	local save_opens, save_refused
	local saved_print
	local presence_myself, presence_streams
	-- Exercise every installed producer denial using only verified class methods. References
	-- below are scripts/managers/<path> at ba6c148f, also cited next to each early.lua hook.
	it("denies every installed producer and keeps the title's return values", function()
		local guards = {
			GRPCManager = { "connect_to_immaterium", "update" }, -- grpc/grpc_manager.lua:28,75
			PartyImmateriumManager = { "start", "update" }, -- party_immaterium/party_immaterium_manager.lua:246,930
			-- presence/presence_manager.lua:75,428,711,731
			PresenceManager = { "initialize", "update", "_update_platform_presence", "_delete_platform_presence" },
			PresenceEntryImmaterium = { "start_stream", "first_update_promise" }, -- presence/presence_entry_immaterium.lua:90,78
			RegionLatencyService = { "reload_cache" }, -- data_service/services/region_latency_service.lua:33
			PingManager = { "ping", "update" }, -- ping/ping_manager.lua:10,24
			LiveEventManager = { "refresh", "update" }, -- live_event/live_event_manager.lua:636,407
			DLCManager = { "initialize", "update" }, -- dlc/dlc_manager.lua:37,431
			ChatManager = { "initialize", "login", "update" }, -- chat/chat_manager.lua:84,126,286
			TelemetryManager = { "update", "register_event", "post_batch" }, -- telemetry/telemetry_manager.lua:84,100,152
			SaveManager = { "queue_save", "save" }, -- save/save_manager.lua:69,77
			-- achievements/platforms/steam_platform_achievement.lua:33,49
			SteamPlatformAchievement = { "unlock", "set_progress" },
		}
		producer_calls = 0
		local function original_producer()
			producer_calls = producer_calls + 1
		end
		-- CLASSES registry: foundation/utilities/class.lua:58-74; verified class method tables above.
		-- Engine globals go through _G: busted keeps plain global writes in an it block to that block,
		-- and early.lua and the later blocks must see them.
		_G.CLASSES = {}
		for name, methods in pairs(guards) do
			CLASSES[name] = {}
			for _, method in ipairs(methods) do
				CLASSES[name][method] = original_producer
			end
		end
		-- presence/presence_manager.lua:132-134,225-242. Without a native sign-in gRPC.get_account_id
		-- matches no account, so the stock lookup starts an immaterium stream for every account.
		presence_myself, presence_streams = {}, 0
		CLASSES.PresenceManager.presence_entry_myself = function()
			return presence_myself
		end
		CLASSES.PresenceManager.get_presence = function()
			presence_streams = presence_streams + 1
			return {}, Promise.rejected({ code = 400, description = "stream disabled" })
		end
		-- state_title.lua:441-527,632-641: original return values and sync flag are preserved.
		CLASSES.StateTitle = {
			update = function()
				return "preserved", 17
			end,
		}
		-- state_title.lua:51-63 at 53cc427f: the start check. connected() answers as the native Steam.connected does.
		steam_native = { online = false, stock_checks = 0 }
		steam_native.connected = function()
			return steam_native.online
		end
		CLASSES.StateTitle._check_start_requirements = function()
			steam_native.stock_checks = steam_native.stock_checks + 1
			return "stock"
		end
		_G.Steam = { connected = steam_native.connected }
		backend_class = {}
		for _, method in ipairs({
			"authenticate",
			"title_request",
			"url_request",
			"send_telemetry_events",
			"authenticated",
			"account_id",
			"update",
			"sync_time",
		}) do
			-- foundation/managers/backend/backend_manager.lua:57,73,228,365,369,435,458,493.
			backend_class[method] = original_transport
		end
		local account_class = { signin = original_producer } -- account_service.lua:73-202.
		-- backend/account.lua:38-42: the selection client that StateMainMenu continue awaits.
		account_client = { set_selected_character = original_transport }
		-- multiplayer/multiplayer_session_manager.lua:146-154 starts the hub session boot; :213-233 searches
		-- Immaterium and polls (online originals, which the local hub must not reach after a finished exit).
		online_searches = 0
		session_class = {
			party_immaterium_hot_join_hub_server = original_producer,
			find_available_session = function()
				online_searches = online_searches + 1
			end,
			poll_available_session = function()
				return nil
			end,
		}
		-- main_menu_view.lua:600,1076,1130-1141: the Play button the adapter presses after a mission.
		play_presses = 0
		main_menu_view_class = { _update_play_button_state = function() end }
		package.loaded["scripts/ui/views/main_menu_view/main_menu_view"] = main_menu_view_class
		-- The terminals' start checks: the board polls its issues (mission_board_view.lua:945-947,1081-1085);
		-- the Psykhanium and expedition views lock Play for a Private start alone (horde_play_view.lua:550-553,
		-- expedition_view.lua:880-891).
		terminal_views = {
			board = {
				_poll_issue_localized = function(self, issue_key, _, should_add)
					self.issues[issue_key] = should_add
				end,
			},
			horde = {
				_update_can_start_mission = function(self)
					self.locked = self._private_match
					return self.locked
				end,
			},
			expedition = {
				_update_can_start_mission = function(self)
					self.locked = self._current_match_visibility == "private"
				end,
			},
		}
		package.loaded["scripts/ui/views/mission_board_view/mission_board_view"] = terminal_views.board
		package.loaded["scripts/ui/views/horde_play_view/horde_play_view"] = terminal_views.horde
		package.loaded["scripts/ui/views/expedition_view/expedition_view"] = terminal_views.expedition
		-- The board's quickplay and its page (mission_board_view_logic.lua:220-222,515-541,690-705): the
		-- original sends a QPCode to online matchmaking, an entry starts through start_mission_matchmaking.
		board_logic_class = {
			start_quickplay_matchmaking = original_transport,
			_get_quickplay_categories = function(_, categories)
				return categories or { "common", "event" }
			end,
			get_current_page = function(self)
				return self.page
			end,
			get_filtered_missions = function(self)
				return self.filtered
			end,
			start_mission_matchmaking = function(self, _, id)
				self.started = id
				return true
			end,
		}
		package.loaded["scripts/ui/views/mission_board_view/mission_board_view_logic"] = board_logic_class
		-- game_states/game/state_exit_to_main_menu.lua: the state a left session's timeout returns.
		exit_to_main_menu_state = {}
		package.loaded["scripts/game_states/game/state_exit_to_main_menu"] = exit_to_main_menu_state
		package.loaded["scripts/foundation/utilities/promise"] = Promise
		package.loaded["scripts/foundation/managers/backend/backend_manager"] = backend_class
		package.loaded["scripts/managers/data_service/services/account_service"] = account_class
		package.loaded["scripts/backend/account"] = account_client
		package.loaded["scripts/managers/multiplayer/multiplayer_session_manager"] = session_class
		-- Board and Havoc hook targets: mission_board_service.lua:71-73; party_immaterium_manager.lua:1091-1103,1275-1293;
		-- backend/havoc.lua:213-219 (refresh_settings resolves the settings with min_participants).
		package.loaded["scripts/managers/data_service/services/mission_board_service"] =
			{ start_mission = original_producer }
		-- expedition_service.lua:1287-1319 resolves nil or the positive bonus range.
		expedition_service = {
			get_quickplay_bonus = function(self)
				local promise = Promise.resolved(self.bonus_range)
				promise.next = function(result, on_fulfilled)
					return Promise.resolved(on_fulfilled(result.value))
				end
				return promise
			end,
		}
		package.loaded["scripts/managers/data_service/services/expedition_service"] = expedition_service
		CLASSES.PartyImmateriumManager.are_all_members_in_hub = function()
			return false
		end
		CLASSES.PartyImmateriumManager.wanted_mission_selected = original_producer
		package.loaded["scripts/backend/havoc"] = {
			refresh_settings = function()
				return Promise.resolved({ min_participants = 2 })
			end,
		}
		-- game_mode_coop_complete_objective.lua:153-161: the original still runs after the reward.
		completed = {}
		game_mode_class = {
			_gamemode_complete = function(_, mission_result)
				completed[#completed + 1] = mission_result
			end,
		}
		package.loaded["scripts/managers/game_mode/game_modes/game_mode_coop_complete_objective"] = game_mode_class
		-- game_mode_survival.lua:288-308 and game_mode_expedition.lua:694-745: the Mortis Trial and expedition
		-- ends (issues #35, #36), whose originals also still run after the reward.
		terminal_completed = {}
		for name, path in pairs({
			survival = "scripts/managers/game_mode/game_modes/game_mode_survival",
			expedition = "scripts/managers/game_mode/game_modes/game_mode_expedition",
		}) do
			terminal_classes[name] = {
				_gamemode_complete = function(_, mission_result)
					terminal_completed[#terminal_completed + 1] = name .. " " .. mission_result
				end,
			}
			package.loaded[path] = terminal_classes[name]
		end
		-- game_mode_manager.lua:166-172,393-395,408-412,430-432: the client's end RPC decodes the outcome id
		-- (network_lookup.lua:220-224) and records it; the game mode answers its settings name.
		local outcomes = { "n/a", "won", "lost" }
		game_mode_manager_class = {
			rpc_game_mode_end_conditions_met = function(self, _, outcome_id)
				self._end_conditions_met_outcome = outcomes[outcome_id]
			end,
			game_mode_name = function(self)
				return self._game_mode:name()
			end,
			game_mode = function(self)
				return self._game_mode
			end,
			end_conditions_met_outcome = function(self)
				return self._end_conditions_met_outcome
			end,
		}
		package.loaded["scripts/managers/game_mode/game_mode_manager"] = game_mode_manager_class
		-- Engine members the reward hook reads: difficulty_manager.lua:68-70; hud_element_tactical_overlay.lua:2035-2044
		-- (extension:system, pickup_system.lua:1215 get_collected_materials, backend_manager.lua:611 session_setting);
		-- mission_manager.lua:65 mission_name; circumstance_manager.lua:25 circumstance_name.
		wallet_invalidations = 0
		local collected = { plasteel = { small = 2, large = 1 }, diamantine = { small = 1, large = 0 } }
		local material_values = { plasteel = { small = 5, large = 20 }, diamantine = { small = 3, large = 9 } }
		_G.Managers = {
			state = {
				difficulty = {
					get_challenge = function()
						return 2
					end,
					get_resistance = function()
						return 2
					end,
				},
				-- main_path_manager.lua:250-256: the heroes' furthest share of the path, 0 to 1.
				main_path = {
					furthest_travel_percentage = function()
						return 0.5
					end,
				},
				mission = {
					mission_name = function()
						return "km_station"
					end,
				},
				circumstance = {
					circumstance_name = function()
						return "default"
					end,
				},
				extension = {
					system = function(_, name)
						return name == "pickup_system"
								and {
									get_collected_materials = function()
										return collected
									end,
								}
							or nil
					end,
				},
			},
			backend = {
				session_setting = function(_, root, material, size, field)
					return root == "craftingMaterials" and field == "value" and material_values[material][size] or nil
				end,
			},
			-- store_service.lua:421-429: the wallet cache the hub drops after a mission (mechanism_hub.lua:120).
			data_service = {
				store = {
					invalidate_wallets_cache = function()
						wallet_invalidations = wallet_invalidations + 1
					end,
				},
			},
		}
		-- save.lua contract: Save.open(io, json, dir, binding, validate_state, log) -> store | nil, refusal.
		early_store = mock_store(true)
		save_opens, save_refused = {}, false
		local Save = {
			read_file = dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/save.lua").read_file,
			open = function(io, json, dir, binding, validate_state, save_log)
				save_opens[#save_opens + 1] = {
					io = io,
					json = json,
					dir = dir,
					binding = binding,
					validate_state = validate_state,
					log = save_log,
				}
				if save_refused then
					return nil, "binding mismatch"
				end
				return early_store
			end,
		}
		-- DML binaries/mod_loader:19-33,145-147,198-201: retained io/debug and file loader.
		_G.Mods = {
			lua = {
				debug = debug,
				io = {
					open = function(path)
						local filename = path:match("([^/]+)$")
						if filename ~= "manifest.json" and data[filename:gsub("%.json$", "")] == nil then
							return nil
						end
						return {
							read = function()
								return filename
							end,
							close = function() end,
						}
					end,
				},
			},
			file = {
				dofile = function(path)
					return path:match("/save$") and Save
						or path:match("/creation$") and Creation
						or path:match("/stores$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/stores.lua"
						)
						or path:match("/missions$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/missions.lua"
						)
						or path:match("/havoc$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/havoc.lua"
						)
						or path:match("/import$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/import.lua"
						)
						or path:match("/round_summary$") and dofile(
							"mods/FullSoloOffline/scripts/mods/FullSoloOffline/round_summary.lua"
						)
						or Router
				end,
			},
		}
		-- Global cjson.decode: backend_manager.lua:244. Decoder mock maps synthetic filenames.
		_G.cjson = {
			decode = function(filename)
				return filename == "manifest.json" and manifest or data[filename:gsub("%.json$", "")]
			end,
		}
		_G.Backend = {
			is_authenticated = function()
				return false
			end,
		} -- backend_manager.lua:58,312.
		saved_print = print
		_G.print = log
		dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
		for name, methods in pairs(guards) do
			for _, method in ipairs(methods) do
				CLASSES[name][method](CLASSES[name])
			end
		end
		assert.is_true(producer_calls == 0, "disabled producer called its original")
		assert.is_true(account_class.signin ~= original_producer, "local sign-in orchestration not installed")
		local title_result, title_param = CLASSES.StateTitle.update({ _backend_data_synced = false }, 0.01, 1)
		assert.is_true(title_result == "preserved" and title_param == 17, "title observation changed return values")
	end)

	it("gives the expedition sidebar an empty range when there is no quickplay bonus", function()
		local no_bonus = expedition_service.get_quickplay_bonus({})
		assert.are.equal("fulfilled", no_bonus.state)
		assert.same({}, no_bonus.value)

		local bonus = expedition_service.get_quickplay_bonus({ bonus_range = { 10, 25 } })
		assert.same({ 10, 25 }, bonus.value)
	end)

	-- Steam offline: the title continues to the local sign-in; online the stock check runs.
	it("lets the title continue offline and runs the stock check online", function()
		assert.is_true(
			CLASSES.StateTitle._check_start_requirements({}, true) == true
				and steam_native.stock_checks == 0
				and has_log(
					"[FullSoloOffline] STEAM offline; title continues without the Steam connection check is_booting=true"
				),
			"Steam offline stopped the title"
		)
		steam_native.online = true
		assert.is_true(
			CLASSES.StateTitle._check_start_requirements({}, false) == "stock" and steam_native.stock_checks == 1,
			"Steam online skipped the stock start check"
		)
		steam_native.online = false
	end)

	-- The legal check reads the native answer: early.lua leaves Steam.connected alone.
	it("leaves Steam.connected alone and installs the local identity and save", function()
		assert.is_true(Steam.connected == steam_native.connected, "early.lua wrapped Steam.connected")
		backend_class:update(0.01, 1)
		backend_class:sync_time(1)
		rejected(backend_class:send_telemetry_events({}), "telemetry transport accepted")
		local auth = backend_class:authenticate()
		assert.is_true(
			auth.state == "fulfilled" and backend_class:authenticated() and backend_class:account_id() == account_id,
			"local identity accessors unavailable"
		)
		assert.is_true(
			account_client:set_selected_character(character_id).state == "fulfilled",
			"selection hook not installed"
		)
		local opened = save_opens[1]
		assert.is_true(
			#save_opens == 1
				and opened.io == Mods.lua.io
				and opened.json.decode == cjson.decode
				and opened.dir == "./../mods/FullSoloSave/"
				and opened.binding.capture_sha256 == manifest.capture_sha256
				and opened.binding.account_sub == account_id
				and type(opened.log) == "function",
			"store opened with wrong arguments"
		)
		assert.is_true(
			opened.validate_state({}) and not opened.validate_state({ selected_character = foreign_id }),
			"store got no router state validation"
		)
		-- The signed-in account's presence resolves locally, as the stock code answers its own account;
		-- HavocService.havoc_rank_cadence_high logged every rejection (issue #39).
		local own_entry, own_presence = CLASSES.PresenceManager:get_presence(account_id)
		local _, foreign_presence = CLASSES.PresenceManager:get_presence(foreign_id)
		assert.is_true(
			own_entry == presence_myself
				and own_presence.state == "fulfilled"
				and own_presence.value == presence_myself
				and foreign_presence.state == "rejected"
				and presence_streams == 1,
			"signed-in account's presence not answered locally"
		)
	end)

	-- Reward hook: tactical-overlay material count, difficulty challenge, once per mission, original preserved.
	it("credits a won mission once and a lost one by its completion through the reward hook", function()
		local mode = {}
		game_mode_class._gamemode_complete(mode, "won", nil)
		assert.is_true(
			has_log("[FullSoloOffline] REWARD won challenge=2 credits=+4180 xp=+2000 plasteel=+30 diamantine=+3")
				and completed[1] == "won"
				and wallet_invalidations == 1,
			"reward hook did not credit the won mission"
		)
		game_mode_class._gamemode_complete(mode, "won", nil)
		assert.is_true(
			early_store.state.mission_seq == 1 and early_store.state.wallets[account_id].credits.amount == 5180,
			"reward hook repeated a mission"
		)
		assert.is_true(wallet_invalidations == 1, "wallet cache dropped without a committed reward")
		game_mode_class._gamemode_complete({}, "lost", nil)
		assert.is_true(
			has_log(
				"[FullSoloOffline] REWARD lost challenge=2 credits=+1045 xp=+475 plasteel=+30 diamantine=+3 completion=0.500"
			)
				and early_store.state.mission_seq == 2
				and completed[2] == "won"
				and completed[3] == "lost"
				and wallet_invalidations == 2,
			"reward hook did not pay the lost mission by its completion"
		)
	end)

	-- A failed reward commit leaves the cached wallets alone.
	it("keeps the wallet cache on a failed reward commit and leaves the mission to the main menu", function()
		early_store.fail = true
		game_mode_class._gamemode_complete({}, "won", nil)
		early_store.fail = false
		assert.is_true(wallet_invalidations == 2 and completed[4] == "won", "failed reward dropped the wallet cache")
		local left_reason
		local session = {
			_session = {},
			leave = function(_, reason)
				left_reason = reason
			end,
		}
		assert.is_true(
			session_class.party_immaterium_hot_join_hub_server(session) == session._session
				and left_reason == "exit_to_main_menu"
				and producer_calls == 0,
			"mission exit tried the hub"
		)
	end)

	-- Mortis Trials and expeditions (issues #35, #36) end in their own game modes: a win started outside the
	-- board pays the challenge medians without materials, a loss nothing, and each original still runs.
	it("credits a won Mortis Trial and expedition and pays a lost one nothing", function()
		Managers.mechanism = { -- luacheck: ignore 122
			current_mechanism = function()
				return {
					mechanism_data = function()
						return {}
					end,
				}
			end,
		}
		local seq = early_store.state.mission_seq
		local before = early_store.state.wallets[account_id].credits.amount
		local invalidations = wallet_invalidations
		terminal_classes.survival._gamemode_complete({}, "won", "completed")
		terminal_classes.expedition._gamemode_complete({}, "won", "extracted")
		terminal_classes.survival._gamemode_complete({}, "lost", nil)
		terminal_classes.expedition._gamemode_complete({}, "lost", nil)
		Managers.mechanism = nil -- luacheck: ignore 122
		assert.is_true(
			has_log("[FullSoloOffline] REWARD won challenge=2 credits=+4180 xp=+2000 plasteel=+0 diamantine=+0")
				and early_store.state.mission_seq == seq + 2
				and early_store.state.wallets[account_id].credits.amount == before + 2 * 4180
				and wallet_invalidations == invalidations + 2,
			"terminal game modes did not pay their wins once each, or paid a loss"
		)
		assert.is_true(
			table.concat(terminal_completed, ",") == "survival won,expedition won,survival lost,expedition lost",
			"terminal game modes skipped their originals"
		)
	end)

	-- A joiner (issue #15) settles on the server's end RPC: a won coop mission pays the challenge medians and
	-- the team's collected materials to the selected operative, once per game mode; a loss pays no credits.
	it("credits a joiner's won coop mission once on the end RPC and pays a lost one no credits", function()
		local function joiner(name)
			return setmetatable({
				_game_mode = {
					name = function()
						return name
					end,
				},
			}, { __index = game_mode_manager_class })
		end
		local function saved()
			local state = early_store.state
			-- A currency is saved in the operative's wallet or the account's, wherever the capture holds it.
			local function amount(currency)
				local owned = state.wallets[character_id] and state.wallets[character_id][currency]
				return (owned or state.wallets[account_id][currency]).amount
			end
			return {
				seq = state.mission_seq,
				credits = amount("credits"),
				plasteel = amount("plasteel"),
				diamantine = amount("diamantine"),
				xp = state.progression[character_id].currentXp,
			}
		end
		local before = saved()
		local won = joiner("coop_complete_objective")
		won:rpc_game_mode_end_conditions_met(1, 2)
		local after = saved()
		assert.is_true(
			has_log("[FullSoloOffline] JOINER settle result=won mode=coop_complete_objective")
				and won:end_conditions_met_outcome() == "won"
				and after.seq == before.seq + 1
				and after.credits == before.credits + 4180
				and after.plasteel == before.plasteel + 30
				and after.diamantine == before.diamantine + 3
				and after.xp == before.xp + 2000,
			"the joiner's won coop mission did not pay medians and materials"
		)
		won:rpc_game_mode_end_conditions_met(1, 2)
		joiner("coop_complete_objective"):rpc_game_mode_end_conditions_met(1, 3)
		joiner("hub"):rpc_game_mode_end_conditions_met(1, 2)
		assert.are.same(after, saved(), "the joiner was paid twice for one mission, for a loss or for another mode")
	end)

	-- The main menu after the exit presses Play once, when the button is shown, enabled and on top.
	it("presses Play once when the button is usable", function()
		local play_button = {
			content = {
				visible = false,
				hotspot = {
					disabled = false,
					pressed_callback = function()
						play_presses = play_presses + 1
					end,
				},
			},
		}
		local menu_view = { _widgets_by_name = { play_button = play_button }, _is_main_menu_on_top = true }
		main_menu_view_class._update_play_button_state(menu_view)
		play_button.content.visible = true
		play_button.content.hotspot.disabled = true
		main_menu_view_class._update_play_button_state(menu_view)
		assert.is_true(play_presses == 0, "Play pressed before the button was usable")
		play_button.content.hotspot.disabled = false
		main_menu_view_class._update_play_button_state(menu_view)
		main_menu_view_class._update_play_button_state(menu_view)
		assert.is_true(play_presses == 1, "Play not pressed exactly once after the mission exit")
	end)

	-- Play after the exit starts the local hub. A left session's search (after the training grounds or Leave
	-- mission) has no session left to leave, so it goes to the main menu as its timeout does and presses Play
	-- there (mechanism_left_session.lua:58-111; state_loading.lua:177-188; mechanism_manager.lua:158,239,277,307,412).
	it("starts the local hub on Play after a mission exit and leaves a left session to the main menu", function()
		local left_session = { _left_session_done = true }
		local changed_to
		Managers.mechanism = { -- luacheck: ignore 122
			mechanism_name = function()
				return changed_to or "left_session"
			end,
			current_mechanism = function()
				return left_session
			end,
			change_mechanism = function(_, name)
				changed_to = name
			end,
			trigger_event = function() end,
			wanted_transition = function()
				return nil
			end,
		}
		local hub_session = {
			boot_singleplayer_session = function() end,
			poll_available_session = session_class.poll_available_session,
		}
		session_class.find_available_session(hub_session)
		assert.is_true(
			changed_to == "hub" and online_searches == 0,
			"Play after a mission searched online instead of the local hub"
		)
		-- In the local hub a terminal set to Private starts alone, and the player's toggles stay as they were.
		local board, horde, expedition =
			{ issues = {} }, { _private_match = true }, { _current_match_visibility = "private" }
		terminal_views.board._poll_issue_localized(
			board,
			"private_error",
			2,
			true,
			"loc_mission_board_cannot_private_match"
		)
		terminal_views.board._poll_issue_localized(board, "mission_locked", 2, true, "loc_mission_board_locked_issue")
		local horde_locked = terminal_views.horde._update_can_start_mission(horde)
		terminal_views.expedition._update_can_start_mission(expedition)
		assert.is_true(
			board.issues.private_error == false
				and board.issues.mission_locked == true
				and horde_locked == false
				and horde._private_match == true
				and expedition.locked == false
				and expedition._current_match_visibility == "private",
			"a terminal refused a Private start alone, the board dropped another issue, or a toggle changed"
		)
		changed_to, left_session._left_session_done = nil, false
		local next_state, context = session_class.find_available_session(hub_session)
		assert.is_true(
			next_state == exit_to_main_menu_state
				and type(context) == "table"
				and changed_to == nil
				and online_searches == 0,
			"a left session's search stayed on the loading screen, searched online or changed mechanism mid-transition"
		)
		local play_button = {
			content = {
				visible = true,
				hotspot = {
					disabled = false,
					pressed_callback = function()
						play_presses = play_presses + 1
					end,
				},
			},
		}
		local presses = play_presses
		main_menu_view_class._update_play_button_state({
			_widgets_by_name = { play_button = play_button },
			_is_main_menu_on_top = true,
		})
		assert.is_true(play_presses == presses + 1, "the main menu did not press Play for the Mourningstar")
		Managers.mechanism = nil -- luacheck: ignore 122
		assert.is_true(original_calls == 0, "early hooks called original transport")
	end)

	-- In the local hub, quickplay starts a random mission of the open board page whose category it asks for;
	-- with none there it starts nothing and says so.
	it("starts quickplay as a random mission of the board page", function()
		local function board(filtered)
			return setmetatable(
				{ page = { qp = { challenge = 2, resistance = 2 } }, filtered = filtered },
				{ __index = board_logic_class }
			)
		end
		local picked = {}
		for seed = 1, 20 do
			_G.Application = {
				guid = function()
					return "seed-" .. seed
				end,
			}
			local logic =
				board({ a = { category = "common" }, b = { category = "story" }, c = { category = "maelstrom" } })
			assert.is_true(
				board_logic_class.start_quickplay_matchmaking(logic, {}, { "common", "story" }) == true,
				"quickplay did not start a mission of the page"
			)
			picked[logic.started] = true
		end
		assert.is_true(
			picked.a and picked.b and not picked.c,
			"quickplay picked a Maelstrom mission or always the same one"
		)
		local empty = board({ c = { category = "maelstrom" } })
		assert.is_true(
			board_logic_class.start_quickplay_matchmaking(empty, {}, { "common", "story" }) == false
				and empty.started == nil
				and has_log(
					"[FullSoloOffline] NOTICE FullSolo found no mission for quickplay on this page of the board"
				),
			"quickplay without a mission on the page started one or told the player nothing"
		)
		_G.Application = nil
		assert.is_true(original_calls == 0, "quickplay called online matchmaking")
	end)

	-- A refused local save (binding mismatch, both slots damaged) stops startup like a damaged dataset.
	it("stops startup when the local save is refused", function()
		save_refused = true
		dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
		assert.is_truthy(
			logs[#logs - 1] == "[FullSoloOffline] STARTUP refused: local save unavailable; native auth remains inactive"
				and logs[#logs]:find("NOTICE FullSolo is not running: it refused the local save", 1, true),
			"save refusal not logged or not shown in game"
		)
		rejected(backend_class:authenticate(), "refused save retained authentication")
		rejected(backend_class:title_request(account_path), "refused save retained title transport")
		assert.is_true(not backend_class:authenticated(), "refused save retained identity")
		save_refused = false
	end)

	-- Failed data loading keeps the preinstalled auth/transport denials, not the last router.
	it("keeps the denials when data loading fails", function()
		cjson.decode = function()
			return nil
		end
		local opens_before = #save_opens
		dofile("mods/FullSoloOffline/scripts/mods/FullSoloOffline/early.lua")
		rejected(backend_class:authenticate(), "missing dataset retained authentication")
		rejected(backend_class:title_request(account_path), "missing dataset retained title transport")
		rejected(backend_class:url_request(catalogue), "missing dataset retained URL transport")
		assert.is_true(
			not backend_class:authenticated() and backend_class:account_id() == nil,
			"missing dataset retained identity"
		)
		assert.is_true(original_calls == 0, "failed data load called original transport")
		assert.is_true(#save_opens == opens_before, "store opened for an invalid dataset")
		for _, line in ipairs(logs) do
			assert.is_true(
				not line:find(account_id, 1, true)
					and not line:find(character_id, 1, true)
					and not line:find(other_id, 1, true),
				"identity leaked into log"
			)
		end
		-- Load-bearing mutation reasoning: removing the routing denial branch fulfills unknown
		-- requests; removing validation creates a router for damaged data; removing any producer
		-- hook increments producer_calls. The assertions above exercise those behaviors directly.
		_G.print = saved_print
	end)
end)

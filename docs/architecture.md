# Architecture and source evidence

## Research baseline

Initial inspection: 2026-10-11. These findings come from static Lua inspection, not an offline game launch.

- Darktide source: [1.13.2, `ba6c148f3c2768ca3ce20d846a12e56e2f433f3e`](https://github.com/Aussiemon/Darktide-Source-Code/commit/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e). The source README labels the game version October 6; the Git commit is dated October 8.
- SoloPlay source: [`17bffd1586d62ad485713a96f9bd75f0d2910af2`](https://github.com/deluxghost/darktide-mods/commit/17bffd1586d62ad485713a96f9bd75f0d2910af2), checked out as `~/git/darktide-mods`. Its [Nexus page](https://www.nexusmods.com/warhammer40kdarktide/mods/176) reports version 2.6.10, updated October 4, and no rewards or progression in local games.
- Mod tooling: [Darktide Mod Loader (DML) `4bd075a`](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader/tree/4bd075adf47aedaabacd114a668d45789ecd9f85), [Darktide Mod Framework (DMF) `fc08c1c`](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework/tree/fc08c1cb772f86248c7ae9e957543e801a0dbf64) and [dtkit-patch `3297d28`](https://github.com/ManShanko/dtkit-patch/tree/3297d28acf9214024cd1c49e6c86951f1a222806), checked out next to this repository.
- `make patch-check` passed in the sibling BetterBots checkout against that Darktide source revision. This checks BetterBots engine contracts; it is not a FullSolo startup or offline test.

## Existing local gameplay path

The engine has a local singleplayer session boot. [SingleplayerSessionBoot](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/multiplayer/singleplayer_session_boot.lua#L10-L18) creates a `ConnectionSingleplayer` and marks boot ready. [ConnectionSingleplayer](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/multiplayer/connection/connection_singleplayer.lua#L9-L35) distinguishes ordinary singleplay from backend-tracked singleplay.

[SoloPlay.lua](https://github.com/deluxghost/darktide-mods/blob/17bffd1586d62ad485713a96f9bd75f0d2910af2/SoloPlay/scripts/mods/SoloPlay/SoloPlay.lua) uses `boot_singleplayer_session()`, `change_mechanism()` and `trigger_event("all_players_ready")` to enter a selected mission. Its [session-report workaround](https://github.com/deluxghost/darktide-mods/blob/17bffd1586d62ad485713a96f9bd75f0d2910af2/SoloPlay/scripts/mods/SoloPlay/workarounds/session_report.lua) creates a local report with unchanged character level, zero experience and empty rewards/inventory.

This is the mission path to investigate. It does not prove that the application can reach it after a cold launch without online services.

## Startup dependencies

[StateTitle._check_start_requirements](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L50-L61) reports a Steam offline error when `HAS_STEAM` is true and `Steam.connected()` is false. Skipping the title UI does not establish an offline sign-in path.

[AccountService.signin](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/data_service/services/account_service.lua#L73-L162) authenticates, initializes the network client, then waits on more than an account token:

| Dependency | Source behavior | Offline question |
| --- | --- | --- |
| Account migrations, version status and game settings | Included in the sign-in promise chain | Which values are necessary to reach a local mission? |
| Master-item definitions | `MasterItems.refresh()` runs during sign-in | Downloaded during sign-in; see [Item definitions](#item-definitions). Does the retail build contain a usable local item database? |
| Crafting costs and Havoc settings | Both refresh before profile loading | Can the first normal mission omit these without breaking consumers? |
| Character profiles and gear | Sign-in fetches profiles and returns gear/selected profile | What is the smallest complete local character representation? |
| Immaterium | Sign-in fetches connection info and connects through gRPC; a connection error rejects sign-in | Which mission consumers depend on this connection or its state? |

[ProfilesService.fetch_all_profiles](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/data_service/services/profiles_service.lua#L27-L87) uses characters, progression, owned gear and selected-character data. A predefined loadout alone is not a complete startup replacement.

Easy Anti-Cheat is not part of the title or sign-in path in 1.13.2: `StateTitle` hardcodes `local has_eac = false` at both decision points ([L505](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L505-L511) and [L586](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L586-L591)).

## Item definitions

The retail sign-in path downloads the item catalogue, and the shipped Lua contains no local copy. [MasterItems.refresh](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/master_items.lua#L438-L444) refreshes [MasterData.items_cache](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/master_data.lua#L26-L36), which requests `/master-data/meta/items` for a version and URL and then downloads the catalogue with `url_request` ([L133-L192](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/master_data.lua#L133-L192)). [CacheWrapper.refresh](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/cache_wrapper.lua#L32-L88) keeps the result in memory only. When the first refresh fails, its fallback `_fail_on_missing_metadata` rejects, so sign-in fails at `MasterItems.refresh()`.

`MasterData._get_items_from_metadata_db` reads items through the native `Metadata` query API via [LocalItemsLoader](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/settings/equipment/local_items_loader.lua#L60-L115). No shipped Lua path calls that method; the loader's other callers are unit components that use it only when the global `EditorMasterItems` exists.

The retail runtime does expose a populated `Metadata` database for levels. [MechanismExpedition](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/mechanism/mechanisms/mechanism_expedition.lua#L25-L26) starts two `type = "level"` queries through [Expedition](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/utilities/expedition.lua#L18-L36), filtered with SQL `raw_query` strings over a JSON `properties` column, and blocks expedition setup on the results.

A local mission therefore needs item definitions from a catalogue captured from the user's own online session. Two FullSoloProbe runs answered the alternative: the retail `Metadata` database returned 190 `type = "level"` rows but 0 `type = "item"` rows, while the downloaded master-item cache held 13,348 entries ([runtime record](validation.md#runtime-record)). A captured catalogue is Fatshark data obtained through an online login. It stays in `local/`, and a run that depends on it is a warm-cache run under [validation](validation.md), not clean-install support. Community tooling for the capture route exists ([Master Items Export workflow](https://backup158.github.io/DarktideMasterItemsDumpForEWC/)); no licensed item dataset does.

## Lua and native boundaries

[BackendManager.authenticate](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L228-L343) and [BackendManager.title_request](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L369-L433) are Lua functions around external `Backend` bindings. The request wrapper returns a Lua promise. [BackendInterface](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/backend_interface.lua#L38-L71) creates the Lua service clients.

These functions offer places to substitute local data above native transport. Their presence does not establish that DMF loads early enough or that all startup dependencies pass through them. URL downloads and gRPC are separate paths. The decompiled Lua does not contain the native binding implementations.

Do not assume a DNS redirect, TLS change or binary patch is necessary. First determine the earliest reachable Lua boundary and the data its consumers need. Use native analysis if that investigation encounters a specific unresolved engine requirement.

## Mod load timing

This section reads DML `4bd075a`, DMF `fc08c1c` and Darktide `ba6c148f` statically. Two FullSoloProbe runs confirmed the order at runtime ([runtime record](validation.md#runtime-record)): the first-listed descriptor ran on engine frame 35 (37 in the second run), `StateTitle.on_enter` followed on the same frame with the probe's hook already installed, and the DMF script ran one frame later. `FRAME_INDEX` counts engine frames from process start, so its numbers differ from the `StateGame.update` frames in the table.

DML's [`binaries/mod_loader`](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader/blob/4bd075adf47aedaabacd114a668d45789ecd9f85/binaries/mod_loader#L231-L350) is a copy of `scripts/main.lua` with mod initialization added. [dtkit-patch](https://github.com/ManShanko/dtkit-patch/blob/3297d28acf9214024cd1c49e6c86951f1a222806/src/main.rs#L132-L186) splices an entry into `bundle_database.data` that registers `9ba626afa44a3aa3.patch_999` as a patch of the boot bundle; that the patch makes the game read `binaries/mod_loader` in place of `main.lua` is inferred, since the patch contents are binary and unread. Once `BootStateRequireGameScripts` updates, DML creates its `ModManager` and hooks `StateGame.update` so the manager updates before the game state machine on every frame. The [manager](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader/blob/4bd075adf47aedaabacd114a668d45789ecd9f85/mods/base/mod_manager.lua#L92-L260) loads one mod per frame in `mod_load_order.txt` order and always inserts DMF first. Loading a mod [executes its `.mod` descriptor as Lua](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader/blob/4bd075adf47aedaabacd114a668d45789ecd9f85/binaries/mod_loader#L104-L137) (`loadstring` and call); the descriptor's `run` callback follows on the next frame, and DMF's [new_mod](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework/blob/fc08c1cb772f86248c7ae9e957543e801a0dbf64/dmf/scripts/mods/dmf/modules/dmf_mod_manager.lua#L98-L138) then runs the mod's script synchronously.

The first `StateGame` frames therefore run in this order:

| `StateGame.update` frame | Mod manager (runs first) | Game state machine |
| --- | --- | --- |
| Before frame 1 | Nothing | `StateGame.on_enter` enters `StateSplash`; DML's hook makes it continue immediately |
| 1 | Reads the load order and executes DMF's `.mod` descriptor | `StateSplash.update` returns `StateTitle` |
| 2 | Runs DMF, then executes the first listed mod's `.mod` descriptor | `StateTitle.on_enter` runs the boot-time Steam check |
| 3 | Runs the first listed mod's `run` callback and DMF script | Title screen waits for input |

With Steam offline, [StateTitle._check_start_requirements](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L50-L80) reports a `SteamOfflineError`, which is [fatal while booting](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/error/errors/steam_offline_error.lua#L10-L16). An ordinary DMF mod script runs one frame after that check. The first listed mod's descriptor, however, runs as Lua on frame 2 before `StateTitle.on_enter`, so top-level code in a `.mod` file can install a hook before the check without a loader change. The probe runs confirmed the hook placement with Steam online; nobody has yet tried to change the check's outcome.

Sign-in starts only after the title screen continues ([`_continue_cb` and `_signin`](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L573-L594)). Unless `StateTitle` skips its screen (`GameParameters.mission`, a pending invite or no UI manager), a mod listed first runs its DMF script before `AccountService.signin` and can patch backend client classes beforehand.

DML's copy of `main.lua` also differs from 1.13.2: it runs `boot_state_startup_tests` after `boot_state_activate_plugins`, while the shipped [main.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/main.lua#L22-L38) runs it after `boot_state_create_boot_ui`. Modded runs use DML's order.

## Substitution layers

This is a proposed approach from static reading at `ba6c148f`; nothing here has run.

Backend data reaches game code through more than one Lua layer, and an adapter has to cover each boundary the title-to-mission path crosses:

- Native authentication. `AccountService.signin` first awaits [BackendManager.authenticate](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L228-L343), which calls the native `Backend.initialize` and `Backend.authenticate`. Downstream consumers read the resulting account id and identity state.
- Immaterium. Sign-in connects through gRPC (`Managers.grpc:connect_to_immaterium`) and rejects on a connection error; this bypasses the HTTP wrappers.
- Manager-level requests. `title_request` and `url_request` carry HTTP requests. Outside `scripts/backend`, 8 call sites in 5 files use them through `Managers.backend:`. `BackendManager` also issues its own: [update_backend_settings](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L580-L608) requests `/gameplay/config/sessions`, and `StateTitle._signin` treats its failure as a backend error.
- Interface clients. [BackendInterface.init](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/backend_interface.lua#L38-L72) creates 33 Lua clients. Five construction sites exist. `Managers.backend.interfaces` ([backend_manager.lua L49](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L49)) is referenced 145 times across 49 files for 25 of the clients. [DataServiceManager.init](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/data_service/data_service_manager.lua#L25-L30) passes a private instance to every data service, including `ProfilesService`. [ProgressionManager.init](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/progression/progression_manager.lua#L33-L35) and the Immaterium [hub](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/multiplayer/party_immaterium_hub_session_boot.lua#L21) and [mission](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/multiplayer/party_immaterium_mission_session_boot.lua#L27) session boots each create their own. The global reference count therefore undercounts interface consumers.

After `AccountService.signin` resolves, [StateTitle._signin](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L594-L667) calls `Managers.backend.interfaces.account:get()` and starts stats, achievement and backend-settings synchronization that reports a backend error on failure.

The proposed adapter replaces methods on the client classes rather than on one instance. `class()` sets `class_table.__index = class_table` ([class.lua L71](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/utilities/class.lua#L58-L74)), so a patched class method reaches every instance. It also covers authentication, the Immaterium connection and backend settings explicitly, returns values shaped like the original promise results, and lets every unreplaced method fail visibly. SoloPlay's ordinary singleplay entry stays the mission path; its backend-tracked branch is gated on `singleplay_backend_session` in [ConnectionSingleplayer](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/multiplayer/connection/connection_singleplayer.lua#L22-L35).

## Prior art

No public Darktide backend emulator or offline-boot mod was found as of 2026-10-11. Every project below still requires Steam and Fatshark sign-in.

- [Realms Server](https://www.nexusmods.com/warhammer40kdarktide/mods/1223) (deluxghost, v1.0.0-rc2, 2026-09-29) extends SoloPlay to LAN listen servers and locally hosted hubs, without rewards or progression. Its [docs](https://github.com/deluxghost/darktide-mods/tree/main/Realms/docs) are in the `darktide-mods` checkout. Fatshark [said on 2026-09-02](https://forums.fatsharkgames.com/t/are-players-allowed-to-set-up-their-own-modded-servers/125308) that the mod is being reviewed.
- [noback](https://github.com/dalokraff/noback) (Vermintide 2, 2024) replaces backend interfaces with Lua stubs and default loadouts, which is the engine-family precedent for interface-layer substitution. Steam is still required, only Adventure mode works, and user reports show crashes on interfaces it does not stub.

## Unresolved questions

- Which captured responses does a local mission boot need, and in what form? Run 4 captured the first five responses per backend path through mission end, the item catalogue, the local profile and SoloPlay's local session report ([runtime record](validation.md#runtime-record)). Run 3 showed that a SoloPlay mission end makes no backend request before matchmaking back to the hub.
- What identity/profile state do native systems require before player creation and mission loading?
- Can one normal mission start and finish without Immaterium, online stats or reward claiming?
- Can local state persist across process restarts without touching official account storage?

The client APIs describe service contracts, not the original server algorithms for rewards, item generation or store rotations. Any future local economy needs independently specified rules.

## REA's role

[REA](https://github.com/morluto/rea) exposes conventional binary analysis through MCP and a CLI. It can help inspect a native dependency once there is a concrete question and a legally obtained target binary. Its MIT license does not grant rights to the target, and its demonstrations do not establish Darktide compatibility.

FullSolo has not installed or exercised REA. Keep the first investigation in Lua; record native-tool results separately if they become necessary.

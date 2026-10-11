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

## Item definitions

The retail sign-in path downloads the item catalogue, and the shipped Lua contains no local copy. [MasterItems.refresh](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/master_items.lua#L438-L444) refreshes [MasterData.items_cache](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/master_data.lua#L26-L36), which requests `/master-data/meta/items` for a version and URL and then downloads the catalogue with `url_request` ([L133-L192](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/master_data.lua#L133-L192)). [CacheWrapper.refresh](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/cache_wrapper.lua#L32-L88) keeps the result in memory only. When the first refresh fails, its fallback `_fail_on_missing_metadata` rejects, so sign-in fails at `MasterItems.refresh()`.

`MasterData._get_items_from_metadata_db` reads items through the native `Metadata` query API via [LocalItemsLoader](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/settings/equipment/local_items_loader.lua#L60-L115). No shipped Lua path calls that method; the loader's other callers are unit components that use it only when the global `EditorMasterItems` exists. Whether the retail runtime exposes a populated `Metadata` item database is a native question.

A local mission therefore needs item definitions from one of two sources: a catalogue captured from the user's own online session, or a retail `Metadata` database if one exists. A captured catalogue is Fatshark data obtained through an online login. It stays in `local/`, and a run that depends on it is a warm-cache run under [validation](validation.md), not clean-install support.

## Lua and native boundaries

[BackendManager.authenticate](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L228-L343) and [BackendManager.title_request](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L369-L433) are Lua functions around external `Backend` bindings. The request wrapper returns a Lua promise. [BackendInterface](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/backend_interface.lua#L38-L71) creates the Lua service clients.

These functions offer places to substitute local data above native transport. Their presence does not establish that DMF loads early enough or that all startup dependencies pass through them. URL downloads and gRPC are separate paths. The decompiled Lua does not contain the native binding implementations.

Do not assume a DNS redirect, TLS change or binary patch is necessary. First determine the earliest reachable Lua boundary and the data its consumers need. Use native analysis if that investigation encounters a specific unresolved engine requirement.

## Mod load timing

This section reads DML `4bd075a`, DMF `fc08c1c` and Darktide `ba6c148f` statically. No runtime log confirms it yet.

DML's [`binaries/mod_loader`](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader/blob/4bd075adf47aedaabacd114a668d45789ecd9f85/binaries/mod_loader#L231-L350) is a copy of `scripts/main.lua` with mod initialization added; according to the DML README, its bundle patch makes the game run this copy. Once `BootStateRequireGameScripts` updates, DML creates its `ModManager` and hooks `StateGame.update` so the manager updates before the game state machine on every frame. The [manager](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Loader/blob/4bd075adf47aedaabacd114a668d45789ecd9f85/mods/base/mod_manager.lua#L92-L218) loads one mod per frame in `mod_load_order.txt` order and always inserts DMF first. DMF's [new_mod](https://github.com/Darktide-Mod-Framework/Darktide-Mod-Framework/blob/fc08c1cb772f86248c7ae9e957543e801a0dbf64/dmf/scripts/mods/dmf/modules/dmf_mod_manager.lua#L98-L138) runs a mod's script synchronously.

The first `StateGame` frames therefore run in this order:

| `StateGame.update` frame | Mod manager (runs first) | Game state machine |
| --- | --- | --- |
| Before frame 1 | Nothing | `StateGame.on_enter` enters `StateSplash`; DML's hook makes it continue immediately |
| 1 | Reads the load order and loads DMF's `.mod` file | `StateSplash.update` returns `StateTitle` |
| 2 | Runs DMF, then loads the first listed mod's `.mod` file | `StateTitle.on_enter` runs the boot-time Steam check |
| 3 | Runs the first listed mod | Title screen waits for input |

With Steam offline, [StateTitle._check_start_requirements](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L50-L80) reports a `SteamOfflineError`, which is [fatal while booting](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/error/errors/steam_offline_error.lua#L10-L16), one frame before any listed mod runs. A Steam-offline boot needs code that runs before DML's ordinary mod slots, such as a modified loader.

Sign-in starts only after the title screen continues ([`_continue_cb` and `_signin`](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L573-L594)). Unless `StateTitle` skips its screen (`GameParameters.mission`, a pending invite or no UI manager), a mod listed first runs before `AccountService.signin` and can replace backend interfaces beforehand.

DML's copy of `main.lua` also differs from 1.13.2: it runs `boot_state_startup_tests` after `boot_state_activate_plugins`, while the shipped [main.lua](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/main.lua#L22-L38) runs it after `boot_state_create_boot_ui`. Modded runs use DML's order.

## Substitution layers

This is a proposed approach from a static count at `ba6c148f`; nothing here has run.

Backend data reaches game code through three Lua layers. `BackendManager.title_request` and `url_request` carry HTTP requests; outside `scripts/backend`, only 8 call sites in 5 files use them directly. Substituting at this layer means reproducing response bodies for every path the mission needs, and the Immaterium connection itself goes through gRPC (`Managers.grpc:connect_to_immaterium` in `AccountService.signin`), not these requests.

[BackendInterface.init](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/backend_interface.lua#L38-L72) creates 33 Lua clients under `Managers.backend.interfaces`. The Lua tree references 25 of them 145 times across 49 files.

The `Managers.data_service` services wrap some of these clients, and replacing only the services misses direct interface calls. After `AccountService.signin` resolves, [StateTitle._signin](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L594-L667) calls `Managers.backend.interfaces.account:get()` before it leaves the title state, and it starts stats, achievement and backend-settings synchronization that reports a backend error on failure.

The proposed substitution point is the interface layer: replace only the methods that the title-to-mission path calls, return values shaped like the original clients' promise results, and let every other method fail visibly. The load timing above suggests a mod listed first can do this before sign-in when the title screen waits for input.

## Unresolved questions

- Does a runtime log confirm the static load order in [Mod load timing](#mod-load-timing)?
- Does the retail build contain a populated `Metadata` item database, or must item definitions come from a capture of the user's own online session?
- Which backend-interface methods does the path from title screen to mission completion call?
- What identity/profile state do native systems require before player creation and mission loading?
- Can one normal mission start and finish without Immaterium, online stats or reward claiming?
- Can local state persist across process restarts without touching official account storage?

The client APIs describe service contracts, not the original server algorithms for rewards, item generation or store rotations. Any future local economy needs independently specified rules. No complete offline backend was found in the inspected Lua tree; that is not evidence that no community implementation exists elsewhere.

## REA's role

[REA](https://github.com/morluto/rea) exposes conventional binary analysis through MCP and a CLI. It can help inspect a native dependency once there is a concrete question and a legally obtained target binary. Its MIT license does not grant rights to the target, and its demonstrations do not establish Darktide compatibility.

FullSolo has not installed or exercised REA. Keep the first investigation in Lua; record native-tool results separately if they become necessary.

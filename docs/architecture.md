# Architecture and source evidence

## Research baseline

Initial inspection: 2026-10-11. These findings come from static Lua inspection, not an offline game launch.

- Darktide source: [1.13.2, `ba6c148f3c2768ca3ce20d846a12e56e2f433f3e`](https://github.com/Aussiemon/Darktide-Source-Code/commit/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e). The source README labels the game version October 6; the Git commit is dated October 8.
- SoloPlay source: [`17bffd1586d62ad485713a96f9bd75f0d2910af2`](https://github.com/deluxghost/darktide-mods/commit/17bffd1586d62ad485713a96f9bd75f0d2910af2). Its [Nexus page](https://www.nexusmods.com/warhammer40kdarktide/mods/176) reports version 2.6.10, updated October 4, and no rewards or progression in local games.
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
| Master-item definitions | `MasterItems.refresh()` runs during sign-in | Which definitions ship locally, and which require downloads? |
| Crafting costs and Havoc settings | Both refresh before profile loading | Can the first normal mission omit these without breaking consumers? |
| Character profiles and gear | Sign-in fetches profiles and returns gear/selected profile | What is the smallest complete local character representation? |
| Immaterium | Sign-in fetches connection info and connects through gRPC; a connection error rejects sign-in | Which mission consumers depend on this connection or its state? |

[ProfilesService.fetch_all_profiles](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/managers/data_service/services/profiles_service.lua#L27-L87) uses characters, progression, owned gear and selected-character data. A predefined loadout alone is not a complete startup replacement.

## Lua and native boundaries

[BackendManager.authenticate](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L228-L343) and [BackendManager.title_request](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L369-L433) are Lua functions around external `Backend` bindings. The request wrapper returns a Lua promise. [BackendInterface](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/backend/backend_interface.lua#L38-L71) creates the Lua service clients.

These functions offer places to substitute local data above native transport. Their presence does not establish that DMF loads early enough or that all startup dependencies pass through them. URL downloads and gRPC are separate paths. The decompiled Lua does not contain the native binding implementations.

Do not assume a DNS redirect, TLS change or binary patch is necessary. First determine the earliest reachable Lua boundary and the data its consumers need. Use native analysis if that investigation encounters a specific unresolved engine requirement.

## Unresolved questions

- When can DMF run FullSolo code relative to title-state checks and backend initialization?
- Which master-item definitions and startup settings are available in a shipped installation without a prior online cache?
- What identity/profile state do native systems require before player creation and mission loading?
- Can one normal mission start and finish without Immaterium, online stats or reward claiming?
- Can local state persist across process restarts without touching official account storage?

The client APIs describe service contracts, not the original server algorithms for rewards, item generation or store rotations. Any future local economy needs independently specified rules. No complete offline backend was found in the inspected Lua tree; that is not evidence that no community implementation exists elsewhere.

## REA's role

[REA](https://github.com/morluto/rea) exposes conventional binary analysis through MCP and a CLI. It can help inspect a native dependency once there is a concrete question and a legally obtained target binary. Its MIT license does not grant rights to the target, and its demonstrations do not establish Darktide compatibility.

FullSolo has not installed or exercised REA. Keep the first investigation in Lua; record native-tool results separately if they become necessary.

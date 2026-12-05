# Milestones and validation

## Current state

FullSolo contains the observation mod `mods/FullSoloProbe` and the offline adapter `mods/FullSoloOffline`. On a Linux desktop under a network block, automated runs cold-boot to the main menu with any captured operative, start the Mourningstar through the main menu's Play button with its facilities unlocked, play SoloPlay's `cm_archives` from the main menu or the hub to a forced ending, return to the hub, credit FullSolo's own mission reward with the collected materials and buy pre-rolled vendor offers and armoury weapons. Operatives level up along the server's level curve, the game's creator makes new operatives offline with the prologue skipped, and created operatives buy from generated credits stores; one created operative reached level 30 through 27 forced wins. A local save keeps the selection, purchases, rewards, levels and created operatives across cold restarts, and a re-synced dataset keeps loading an older save (runs 8 to 18 in the [runtime record](#runtime-record)). These runs meet the acceptance criteria of milestones 3 and 4. Milestone 2 has not passed: no offline mission has ended through its own level flow, and a player's offline session decides that criterion. A created operative has no marks store or contracts, and weapon mastery and penances show the captured state without progress ([#9](https://github.com/hummat/FullSolo/issues/9)).

## 1. Map the cold-boot dependencies

Trace Steam startup, DMF loading, account sign-in, profile hydration and entry into the local singleplayer session. For each required dependency, record its consumer, data shape, source revision and whether an available Lua hook can reach it before use.

Acceptance: identify a concrete path for a predefined character into one normal mission, or name the exact unresolved native requirement. Source inspection must not count as a successful boot.

DMF load timing has a static answer in [Mod load timing](architecture.md#mod-load-timing). The [dependency map](dependency-map.md) lists the Lua-visible backend boundaries from the title screen through a SoloPlay mission and back to the main menu. Four online probe runs tested both; see the [runtime record](#runtime-record).

### FullSoloProbe run

The probe observes and changes no game behavior. Its descriptor installs raw Lua hooks before DMF exists: state transitions, `StateTitle.on_enter`, `AccountService.signin` and every method of the backend client classes, data services, network-facing managers and native tables listed in `early.lua`. The console log gets method names, call counts, frame and state, redacted request paths (no host, query or ids) and result key names with value types.

The probe also writes a raw capture to `mods/FullSoloProbe/capture-<n>.jsonl` on the test machine, one JSON object per line with `kind`, `label`, frame and state:

- `http`: every `BackendManager.title_request`/`url_request` (first five calls per path) with method, path, request body and the resolved response or error, including the master-item catalogue download.
- `promise`: the resolved value or error of the first three promise-returning calls of every traced method, which covers data-service results such as profiles and gear in the form the game consumes.
- `metadata`: decoded rows from each `/fs_items` query.
- `dump`: from `/fs_dump`, the cached master items, the local player's profile and the progression manager's session report.
- `trace`: the full call statistics from `/fs_trace`.

The capture is the account owner's own data: ids, names, inventory and bodies stay raw. Values under auth-secret keys (tokens, tickets, signatures, passwords, certificates) and JWTs are replaced before writing, because nothing offline needs them. Keep capture files in ignored `evidence/` or `local/`.

Build and check on the workstation:

```sh
make check      # luajit parse, luacheck, shellcheck, redaction/router/extractor tests
make check-netblock  # Linux network block in a private namespace (tests/test_netblock.sh)
make package    # build/FullSoloProbe.zip
```

On the test machine (on AirGPU, do steps 1, 2 and 6 over SSH following the Tailscale route in `../BetterBots/docs/dev/remote-validation.md`):

1. Extract `FullSoloProbe.zip` into the game's `mods/` directory. DML and DMF must already be installed and `bundle/bundle_database.data` patched (`tools\dtkit-patch.exe --patch .\bundle`; `toggle_darktide_mods.bat` prompts, so avoid it over SSH).
2. Make `FullSoloProbe` the first mod entry in `mods/mod_load_order.txt`, above SoloPlay and every other mod. DML skips `--` comment lines. Only the first-listed descriptor runs before `StateTitle.on_enter`, so this needs its own cold boot, separate from BetterBots' load-order runs.
3. Cold-launch normally with Steam and Fatshark services online. Continue past the title screen and wait for the main menu.
4. Start an ordinary mission through SoloPlay. In mission chat, enter `/fs_mark mission start`, then `/fs_items`, and wait for the `FullSoloProbe items:` echo (at most 120 s). Then run `/fs_items level` as a control: a non-zero level count shows that `Metadata` answers queries at that point. Run `/fs_dump` once the mission has loaded.
5. Finish the mission. On the end screen, enter `/fs_dump` again (session report) and `/fs_trace`. Take **Exit to main menu** from the system menu, wait for the operative selection screen, then quit the game.
6. Copy the newest `%APPDATA%\Fatshark\Darktide\console_logs\console-*.log` and `mods\FullSoloProbe\capture-*.jsonl` into ignored `evidence/` and filter the log for lines containing `[FullSoloProbe]`.

DMF commands need the chat box, which may not open on the title screen or main menu. The `CALL` lines record the first three calls of every label with its frame and state, so calls after the last command remain in the log.

What each line answers:

| Log tag | Question |
| --- | --- |
| `DESCRIPTOR` | Did the descriptor run, on which frame, and was Steam connected? |
| `TITLE` | Did `StateTitle.on_enter` run after the descriptor (`f=` larger or equal)? |
| `SCRIPT ... title_hook_fired=true` | Did the ordinary DMF script start after title entry? |
| `STATE` | Which game states ran, in order, with frame numbers. |
| `TRACER install` | Which managers and native tables existed at descriptor and script time. |
| `CALL` / `TRACE` | Which backend, manager and native methods ran, how often, first frame and state. |
| `SIGNIN` / `SCHEMA` | Did sign-in resolve, and which keys and value types did it return? |
| `ITEMS` | How many `type = "item"` rows the local `Metadata` database holds, how many are releasable or fallback items, and how they overlap the downloaded master-item cache. |

A missing `DESCRIPTOR` line means the mod did not load or was not listed first. `HOOK ... not found` and `TRACER error on` lines name targets the probe could not reach.

### Recording online sessions

The probe can record normal online play as the basis for FullSolo's own economy rules ([#3](https://github.com/hummat/FullSolo/issues/3)). Install it as in steps 1 and 2 above and keep the rest of your load order. When neither `autopilot` nor `FullSoloOffline` is listed, the probe runs in record mode: the `DESCRIPTOR` line shows `mode=record`, and every launch writes `mods/FullSoloProbe/record-<UTC launch time>-1.jsonl`. Runs through `tools/fullsolo-run.sh` always list one of the two and keep the capture behaviour above.

Record mode differs from a capture in five ways:

- It sends no requests of its own. The startup reads that captures make for every operative's stores and progress are skipped, so Fatshark's servers see only what the game itself asks for.
- It wraps only `BackendManager`, so normal play gets no wrappers on other managers.
- It keeps every `http` record instead of the first five per path, including the end-of-round report the game fetches after each mission (`gameplay_session.lua:41`) and the wallet, gear and progression responses that follow it.
- It writes no `promise` records, which repeat the `http` responses.
- It keeps only the URL of CDN downloads. The item catalogue alone is 18 MB per launch, and its URL names the game version.

Vendor stores, Melk's contracts and the mission board are only recorded when you open them, since the game fetches them only then. Store responses include `currentRotationEnd`, so each opened store shows how long its offers last.

In capture 9, one launch to the main menu that also made the startup reads, the responses other than the catalogue came to 2.1 MB raw and 0.26 MB gzipped. Per-mission growth is not measured yet. Records hold the same raw account data as captures, and uninstalling the game deletes `mods/`, so archive them after each session:

```sh
python3 tools/records.py archive    # copies new or grown records into ignored local/records/
python3 tools/records.py summary    # one JSON document over all archived records
```

`archive` skips identical files and replaces an archived copy only when it is a prefix of the game's file, which happens when a record grew after the last archive. Any other difference stops the archive without writing anything. `summary` aggregates end-of-round reports, mission-board offers by difficulty and circumstance, storefront offers, crafting operations and contracts. It replaces UUIDs with `<id>`, drops id fields, names and wallet balances, and refuses to print if a UUID is left. Crafting responses carry no cost, so the tool reports the wallet change between the crafting request and the next wallet refresh. The end-of-round report path comes from a link in the session response (`gameplay_session.lua:21-44`), so the tool recognises reports by their shape (`progression_manager.lua:95-99`); its mission parsing is tested only against the game's sample report until a real one is recorded.

## 2. Complete one mission without Fatshark connectivity

Use a legally obtained installation and a separate test profile. Start with one existing normal mission and a predefined character/loadout; shops, crafting and local reward calculation are outside this milestone.

Acceptance criteria:

1. Fully quit and cold-launch the game with Fatshark-service connectivity blocked for the test environment. Steam stays online for this milestone as a scope choice: the boot-time Steam check runs at `StateTitle` entry, and only a first-listed mod's descriptor code could act earlier, which is untested. Record Steam's state for each run. Reaching this milestone must not depend on an online Fatshark login in the same process.
2. Load the predefined local character and enter the existing local singleplayer mission path. Record any pre-existing caches or exported data; a warm-cache run does not prove clean-install support.
3. Finish the mission and reach a stable end state. Capture connection attempts and confirm the run had no successful Fatshark-service connections or official account writes. An automated run meets this criterion when the mission ends through its own level flow: darktide-devkit's autopilot with `--mission-end run_through` moves the player along the main path, as the game's Testify case `run_through_mission` does (`scripts/tests/test_cases/combat_test_cases.lua:103-259`), and ends only objectives that stall. The run records which objectives the level flow ended and which the autopilot ended. A run that falls back to a forced `complete_game_mode` does not pass.

Hot reload and online startup followed by disconnecting do not satisfy these criteria. If the process makes blocked service calls, record them and any effect on completion; do not claim complete service decoupling.

Automated runs decide criteria 1 and 2, the connection evidence of criterion 3, and milestones 3 and 4. They have not met criterion 3's ending through the level flow: the autopilot cannot carry out objective interactions, so it ends stalled objectives itself, and in run 8e the flow then started no further objective. A player's offline session in the `play` mode of [Automated runs](#automated-runs) decides criterion 3.

### Blocked-boot observation run

This first blocked run observes the stock sign-in failure. It installs no backend adapter and is not expected to reach a mission or pass milestone 2. Keep Steam online and leave Steam, Tailscale, OpenSSH and Moonlight unblocked.

Executable scope and launch uncertainty:

- Fatshark's [launcher troubleshooting guide](https://support.fatshark.se/hc/en-us/articles/7709665369501--PC-How-to-Resolve-Darktide-Launcher-Issues) identifies `binaries\Darktide.exe` and `launcher\Launcher.exe`. The script requires both files and blocks both. Rules belong to group `FullSolo`, use display-name prefix `FullSolo - Darktide - `, and apply to these program paths on every firewall profile, protocol and address. Outbound blocking stops the game's direct service requests; inbound blocking also prevents unsolicited connections to the selected processes.
- Runs 1-4 record normal cold launches, but the retained evidence does not establish the parent process or exact launch command. Neither DML `4bd075a` (`../Darktide-Mod-Loader/README.md:7-11`) nor dtkit-patch `3297d28` (`../dtkit-patch/README.md:4-13`) documents `-bypasslauncher`. The installation's launcher configuration has not been inspected here. Do not introduce an unverified bypass flag or change Steam launch options for this run. Use Steam's normal Play action, and record whether the launcher appears.
- Fatshark staff [confirmed a crash reporter retrying uploads](https://forums.fatsharkgames.com/t/game-launch-error/124879/2) and documented `SendCrashReports = false` in `launcher.config`. The [launcher issue topic](https://forums.fatsharkgames.com/t/known-issue-darktide-launcher-erroring-or-not-appearing-or-stuck-on-launching-screens/62816) also names `CrashifyUploader.exe`. The script finds exact filenames `CrashReporter.exe` and `CrashifyUploader.exe` within the game installation and blocks each discovered path. Their current locations and participation in these four runs are unknown. Record missing helpers and any reporter process outside these paths; do not submit a crash report. In-process Crashify transport falls under the `Darktide.exe` rule.

Steam behavior, verified contracts and assumptions:

- Valve's [API overview](https://partner.steamgames.com/doc/sdk/api) documents the Windows `steam_api[64].dll` linkage and requires a running Steam client, the correct App ID, a license and matching OS user context. [GetIPCCallCount](https://partner.steamgames.com/doc/api/ISteamUtils#GetIPCCallCount) documents IPC calls made by the game. [BLoggedOn](https://partner.steamgames.com/doc/api/ISteamUser#BLoggedOn) reports the Steam client's connection to Steam servers, not the game's connection to Fatshark.
- Valve documents [auth-session tickets and their completion callback](https://partner.steamgames.com/doc/api/ISteamUser#GetAuthSessionTicket), and a separate [Web API ticket call](https://partner.steamgames.com/doc/api/ISteamUser#GetAuthTicketForWebApi). Ticket acquisition and delivery to a service are separate operations. [BIsDlcInstalled](https://partner.steamgames.com/doc/api/ISteamApps#BIsDlcInstalled) queries ownership and installation for a client-side check; it does not grant in-game items.
- The working hypothesis is that game-to-client IPC keeps Steam connection checks, ticket acquisition and local DLC/ownership queries available while Steam's own network connection stays online. These contracts do not prove that every Steamworks call uses IPC, which ticket API Darktide's native authentication uses, or that `Steam.connected()` maps to `BLoggedOn`. None has been tested under this block. In particular, Fatshark payment/entitlement/DLC reconciliation remains a backend request, even if its Steam-side inputs work.
- At Darktide `ba6c148f`, [`scripts/game_states/game/state_title.lua:50-61`](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_title.lua#L50-L61) checks `Steam.connected()`. The probe descriptor already logs `HAS_STEAM` and `steam_connected`; preserve that line and later Steam call/error lines. Record ticket callback success/failure and DLC-query success/failure if exposed in the log, without recording ticket bytes, ownership lists or personal values. If sign-in fails before those operations, mark them unobserved, not working.

Expected result is a hypothesis from [dependency-map phase 2](dependency-map.md#2-continue-and-the-account-sign-in-promise): title entry succeeds with Steam connected, then `BackendManager.authenticate` or native `Backend.authenticate` fails or remains pending. At `ba6c148f`, [`scripts/foundation/managers/backend/backend_manager.lua:276-285,294-341`](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/foundation/managers/backend/backend_manager.lua#L276-L341) initializes native transport, awaits its authentication operation and can retry error 1006. The native timeout is unknown. A launcher failure, Steam-offline error or earlier native failure would disprove the predicted first boundary.

Procedure (Linux workstation commands use the existing Tailscale SSH route):

1. Fully quit Darktide, its launcher and crash-report helpers. Keep Steam signed in and online. Do not change the BetterBots load order or start the game before the backup and probe reinstall in step 2.
2. Set the current machine's tailnet address from `tailscale status`. Copy the firewall script, and save the load order before changing it. The SSH login must have an elevated administrator token; the script refuses all actions without one. Do not elevate Steam or the game to match the firewall session.

   ```sh
   WIN_HOST='paperspace@<tailscale-ip>'
   scp -o ProxyCommand='tailscale nc %h %p' tools/darktide-firewall.ps1 "$WIN_HOST:darktide-firewall.ps1"
   ssh -o ProxyCommand='tailscale nc %h %p' "$WIN_HOST" 'powershell -NoProfile -Command -' <<'EOF'
   $ErrorActionPreference = 'Stop'
   $g = 'C:\Program Files (x86)\Steam\steamapps\common\Warhammer 40,000 DARKTIDE'
   $backup = "$HOME\fullsolo-mod-load-order.before-block.txt"
   if (Test-Path -LiteralPath $backup) { throw 'Existing load-order backup: preserve it before continuing.' }
   Copy-Item -LiteralPath "$g\mods\mod_load_order.txt" -Destination $backup
   EOF
   ```

   After saving the original order, reinstall the current `FullSoloProbe.zip` and put `FullSoloProbe` first according to [FullSoloProbe run](#fullsoloprobe-run) steps 1-2; run 4 removed it. Keep the backup outside `mods/FullSoloProbe`. Record game/probe versions, source `ba6c148f`, current mod order, Steam state, launch options and pre-existing caches. No account export is consumed by this observation run.

3. With all game processes closed, create and inspect the block:

   ```sh
   ssh -o ProxyCommand='tailscale nc %h %p' "$WIN_HOST" 'powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\darktide-firewall.ps1" -Action Block'
   ssh -o ProxyCommand='tailscale nc %h %p' "$WIN_HOST" 'powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\darktide-firewall.ps1" -Action Status'
   ```

   The default game directory is the path above; for another installation append `-GameDir "D:\SteamLibrary\steamapps\common\Warhammer 40,000 DARKTIDE"`. Require successful Block output, all three effective profiles enabled, and enabled inbound/outbound Block rules with the correct executable paths. The script also refuses existing FullSolo rules, a stopped firewall service or policy that forbids local rules. It does not enable firewall profiles or alter unrelated rules. On any error, do not launch; run the restoration below. Partial creation deliberately leaves existing block rules in place.

4. Through Moonlight, click Play in Steam, then Play in the launcher if it appears. Start a timer when Play is clicked, note title entry time, and manually continue once. Do not bypass checks, log in online first, enter the hub or retry after restoring connectivity. If the launcher fails, stop there and collect its log. If sign-in stays pending, observe for 120 s after continue, then record a timeout observation (not proof that it would never finish) and quit. If sign-in unexpectedly reaches `StateMainMenu`, first confirm Status and executable paths again and stop if the log contains any successful backend response. With isolation intact, use SoloPlay's settings button or configured view keybind to select `cm_archives` and launch directly from the main menu, without the hub ([SoloPlay launch paths](architecture.md#soloplay-launch-paths); local `SoloPlay.lua:280-325,335-363` and `soloplay_mod_view.lua:451-466`). Record the state sequence and first failure. If a mission loads, collect `/fs_dump` and `/fs_trace`, then use the system menu **Exit to main menu** from inside the mission (local `SoloPlay/system_menu.lua:21-38`). Do not use end-screen continuation: stock [`scripts/game_states/game/state_game_score.lua:36-38`](https://github.com/Aussiemon/Darktide-Source-Code/blob/ba6c148f3c2768ca3ce20d846a12e56e2f433f3e/scripts/game_states/game/state_game_score.lua#L36-L38) at `ba6c148f` initiates hub matchmaking.
5. Record the first failure's game state, exact error text/code, time from launch and from continue, and whether sign-in rejects, returns to the title or hangs. Retain every `[FullSoloProbe]` line, especially `DESCRIPTOR`, `TITLE`, `SCRIPT`, `STATE`, `SIGNIN`, authentication calls and all `title_request` attempts. Include native transport/gRPC errors and retries even when no HTTP wrapper call appears. Record a missing descriptor as a probe/load-order failure, not an offline boundary. Preserve the complete newest console log and capture in ignored `evidence/`, plus `darktide_launcher.log` if the launcher fails; follow the existing copy steps. Redact ids as `<id>` and inspect error text for credentials before committing excerpts.
6. Before restoration, inspect Status again and record the running game/helper executable paths (Task Manager's Details tab can open each file location). Any path outside the listed rules invalidates isolation for that process. Direct Fatshark account writes cannot cross an effective outbound block on their originating game/helper processes, regardless of POST/PUT intent. This claim assumes no unblocked helper or Steam-mediated relay carries those requests; Steam Cloud, achievements and other Steam-client writes are outside the block. Any successful backend response in this cold-run log contradicts the expected block and must be investigated, including possible cached/native results; it cannot count as offline evidence. Request attempts alone are expected and do not establish a successful write. Absence of responses in a sampled capture is insufficient: keep the full console log and rule evidence.
7. Mandatory restoration, including after a crash or failed Block: close the game, launcher and crash helpers first so pending requests cannot flush when connectivity returns. Quit through the game's own menu. **A forced stop loses the console log tail and starts a crash report:** `CloseMainWindow` from the SSH session cannot reach the game window, the console log is only flushed on a clean exit, and the launcher treats the forced exit as a crash, writes `%APPDATA%\Fatshark\Darktide\crash_report.zip` and starts `launcher\CrashReporter.exe`. If a forced stop is unavoidable, copy the log first, stop CrashReporter while the block is still active, and move the new `crash_report.zip` into local evidence. Then remove only this script's FullSolo rules and inspect the result:

   ```sh
   ssh -o ProxyCommand='tailscale nc %h %p' "$WIN_HOST" 'powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\darktide-firewall.ps1" -Action Unblock'
   ssh -o ProxyCommand='tailscale nc %h %p' "$WIN_HOST" 'powershell -NoProfile -ExecutionPolicy Bypass -File "%USERPROFILE%\darktide-firewall.ps1" -Action Status'
   ssh -o ProxyCommand='tailscale nc %h %p' "$WIN_HOST" 'powershell -NoProfile -Command -' <<'EOF'
   $ErrorActionPreference = 'Stop'
   $g = 'C:\Program Files (x86)\Steam\steamapps\common\Warhammer 40,000 DARKTIDE'
   Copy-Item -LiteralPath "$HOME\fullsolo-mod-load-order.before-block.txt" -Destination "$g\mods\mod_load_order.txt" -Force
   Get-Content -LiteralPath "$g\mods\mod_load_order.txt"
   EOF
   ```

   Require `FullSolo effective rules: 0` and `FullSolo persistent rules: 0`, then confirm the original BetterBots order and probe absence from that order. Unblock selects the exact group and display-name prefix; it never removes another group's rules. If foreign rules already use the FullSolo group, it leaves rules without its prefix intact and Status will show them. Resolve that ownership conflict before another run. Retain the backup with the local evidence until restoration is confirmed.

### Linux workstation block

On a Linux workstation running Darktide through Steam and Proton, `tools/darktide-netblock.sh` replaces the Windows firewall script. Steam starts the game inside the systemd user slice `fullsolo.slice`, and an nftables table (`inet fullsolo_netblock`) drops every non-loopback packet sent or received by sockets in that slice. The slice covers every process the launch starts: the launcher, `Darktide.exe`, crash helpers and the Proton/Wine processes. Steam itself, loopback and Unix-socket IPC stay unblocked. Name lookups through a local resolver are therefore not blocked; they can reveal host names to the DNS server but cannot reach Fatshark.

Verified contract: `make check-netblock` runs the real rules in a private user and network namespace. A process in the slice gets `EPERM` for external IPv4 and IPv6 UDP, while loopback and processes outside the slice still send. **A restarted slice silently escapes the block:** nftables stores the slice's cgroup id when the rule is added, and stopping and starting the slice changed that id (10185 to 10372 on 2026-10-12). `block` records the id, and `launch` refuses to start the game when it no longer matches. Root `status` is the authoritative check: it compares the whole table with the expected ruleset. `launch` cannot read nftables as the Steam user, so from inside the slice it sends one UDP datagram each to the documentation addresses `192.0.2.1` and `2001:db8::1` and refuses unless both are rejected locally. This catches a table removed or flushed after `status` ran. It cannot prove that exactly this table caused the rejection, and a selectively altered table could pass it, so run `status` immediately before Play. A lock file next to the state file keeps `block`, `unblock` and `launch` from interleaving. Do not reload or flush the system firewall during a run: that removes the table under a running game, and only the next launch would notice. The first host run (Linux run 5b in the [runtime record](#runtime-record)) put every process of the launch in the slice and kept the game connected to the Steam client; record `steam_connected` from the probe's `DESCRIPTOR` line in every run, because a Steam failure there is not a Fatshark boundary.

**Steam moves the game out of the slice unless launch prevents it.** On the tower (2026-12-04), `steam-launch-wrapper`, which Steam puts in front of every game command, moved itself and the game into a new `app-steam-app1361210-<pid>.scope` under `app.slice` and so outside the block; the automated runner's cgroup check killed the game. The wrapper does this when `STEAM_LAUNCH_WRAPPER_SCOPE=1` is set or it gets `--scope`. The launch options did not pass `--scope`, so Steam set the variable. `launch` unsets it and pressure-vessel's equivalent, `PRESSURE_VESSEL_SYSTEMD_SCOPE`, before it starts the command. The cgroup check in step 5 still applies.

Paths observed on the first Linux install (2026-10-12): game in `~/.local/share/Steam/steamapps/common/Warhammer 40,000 DARKTIDE`, console logs in `~/.local/share/Steam/steamapps/compatdata/1361210/pfx/drive_c/users/steamuser/AppData/Roaming/Fatshark/Darktide/console_logs/`.

Mod loading on Linux uses the same official DML (`4bd075a`) and DMF as the Windows runs. dtkit-patch `3297d28` has non-Windows code paths and builds natively: `CARGO_TARGET_DIR=$PWD/local/build/dtkit-patch cargo build --release --manifest-path ../dtkit-patch/Cargo.toml`, then `local/build/dtkit-patch/release/dtkit-patch --patch "<game>/bundle"`. This matches the [DMF wiki's Linux instructions](https://github-wiki-see.page/m/Darktide-Mod-Framework/Darktide-Mod-Framework/wiki/installing-mods), which use a Linux dtkit-patch build. [darktideML-4linux](https://github.com/talon-d/darktideML-4linux) was not used: it bundles its own DML copy, last updated 2025-12-14, and a prebuilt patcher.

1. Quit the game and run `make check-netblock`. Back up `mods/mod_load_order.txt` and install the mods as in the Windows procedure.
2. Once per machine, and again after every change to `tools/darktide-netblock.sh`, run `sudo tools/install-netblock-root.sh install`. It copies the script to `/usr/local/sbin/fullsolo-netblock` (root:root, 0755) and writes `/etc/sudoers.d/fullsolo-netblock` (0440, checked with `visudo -cf`), which lets the invoking user run exactly `block`, `status` and `unblock` of that copy without a password. Sudo runs the root-owned copy because a passwordless rule for the checkout would give root to anyone who can edit it.
3. Once, put `/absolute/path/to/FullSolo/tools/darktide-launch.sh` in front of Darktide's Steam launch options and keep the rest, including `%command%`. Without a request, this prefix starts the game unchanged. If `$XDG_RUNTIME_DIR/fullsolo-launch.request` exists, the prefix renames and deletes it, so a request applies to one launch only. Content `netblock` runs the game through `fullsolo-netblock launch`; any other content, a symlink or a file owned by another user refuses the launch. Launch refuses without a matching block or when its probe datagram is not rejected. Both log their decisions to `~/.local/state/fullsolo-netblock.log`, and a successful blocked launch logs `probe rejected`. If Play does nothing, read that log.
4. As the Steam user, run `systemctl --user start fullsolo.slice`, then `sudo /usr/local/sbin/fullsolo-netblock block`. Require `verdict: blocked`. Block refuses an existing table or state file, a missing slice and a slice that already contains processes. Request the blocked launch with `printf netblock >"$XDG_RUNTIME_DIR/fullsolo-launch.request"`.
5. Immediately before Play, run `sudo /usr/local/sbin/fullsolo-netblock status` and require `verdict: blocked`. Click Play. Before pressing continue, run `status` again: the launcher, `Darktide.exe` and Wine processes must be listed in the slice, with `verdict: blocked`. Otherwise quit without continuing.
6. Quit through the game's own menu, then run `status` again and keep its drop counters with the evidence. The kernel log also records every dropped packet with its addresses under the prefix `fullsolo-netblock`; read it with `journalctl -k --grep=fullsolo-netblock` (this needs read access to the system journal). `sudo /usr/local/sbin/fullsolo-netblock unblock` refuses while any process remains in the slice. A reboot also removes the table and the state file in `/run`.

To restore the machine, remove the `darktide-launch.sh` prefix from the Steam launch options and run `sudo tools/install-netblock-root.sh uninstall`, which deletes the root copy and the sudoers rule.

### Automated runs

`tools/fullsolo-run.sh` runs the game without a player through darktide-devkit's autopilot runner, which it expects at `../darktide-devkit/tools/autopilot.sh`. The runner writes the autopilot plan, replaces the user-mod lines of `mods/mod_load_order.txt` for the run and restores them afterwards, launches through Steam and waits for the game to exit. Both modes need DML, DMF and SoloPlay installed and the launch prefix from step 3; `DARKTIDE_DIR` and `DARKTIDE_LOG_DIR` override the game and console-log directories. Each run writes to a new `evidence/<date>-<label>/` directory, including the runner's output in `autopilot.out`.

- `tools/fullsolo-run.sh capture [--label L]` runs online. It installs `build/FullSoloProbe.zip`, loads FullSoloProbe, autopilot and SoloPlay, and quits once the main menu has settled with the selected operative. It copies the console log and the probe capture written during the run, then prints the extractor command (`python3 tools/extract_local_data.py <capture> --out local/data`).
- `tools/fullsolo-run.sh offline [--label L] [--stop-at main_menu|mission|hub|hub_mission] [--duration S] [--mission-end quit|complete|run_through] [--after-end quit|main_menu|hub] [--select-operative N] [--buy-offer credits|armoury] [--equip-bought] [--create-operative ARCHETYPE] [--missions N] [--invulnerable] [--timeout S] [--save fresh|EVIDENCE_DIR]` refuses unless `build/FullSoloOffline.zip` and `build/FullSoloProbe.zip` exist and `/usr/local/sbin/fullsolo-netblock` matches `tools/darktide-netblock.sh` byte for byte. It installs both zips, starts `fullsolo.slice`, blocks and requires `verdict: blocked`, then loads FullSoloOffline, FullSoloProbe, autopilot and SoloPlay. The runner writes the launch request right before `steam -applaunch` and kills the game when its process is not in `fullsolo.slice`. `--save` sets up the [local save](#3-persist-separate-local-state); the other options go into the autopilot plan, which darktide-devkit's README describes. `hub` continues from the main menu as its Play button does, and `hub_mission` then starts a SoloPlay mission from the hub. `--after-end hub` waits after the mission until the adapter has taken the game back to the hub; `main_menu` quits at the main menu before that. `--missions N` with `hub_mission` and `--after-end hub` plays N missions in one launch, each started from the hub after the return. `--create-operative` creates an operative of that archetype through the game's creator with the prologue skipped, and the game then starts the hub. `--buy-offer credits` buys the first offer of the operative's personal credits store, `armoury` the first armoury weapon its level unlocks. `--equip-bought` then equips the bought item in its first slot, and a mission logs which item that slot holds when it starts. On every exit, including Ctrl-C and runner failures, the script deletes a leftover request, waits until the slice is empty, saves `status` with its counters and the kernel's drop log since launch, unblocks, and copies the console log, capture and save. Its summary shows the autopilot quit reason, the counters and the number of logged drops.
- `tools/fullsolo-run.sh play [--label L] [--save fresh|EVIDENCE_DIR]` is the same blocked run for a person. It loads FullSoloOffline, FullSoloProbe and SoloPlay without the autopilot, says when to start playing and waits, without a timeout, until the game exits. Quit through the game's menu. If the window closes and `Darktide.exe` keeps running, the shutdown hang of [#10](https://github.com/hummat/FullSolo/issues/10), the runner writes the game's threads to `hang-tasks.txt` in the evidence directory 60 s after the quit and kills the game at 90 s, as it does in automated runs. Crash dumps written during a run are copied there too.

If you press Ctrl-C while `offline` or `play` waits for the slice to empty, the block stays: quit the game, then run `sudo /usr/local/sbin/fullsolo-netblock unblock`. Record an automated run like a manual one, with the evidence listed below.

**`offline` fails with "The "no new privileges" flag is set" when an agent starts it.** Some agent harnesses (omp, for one) start tool processes with the kernel's `no_new_privs` flag, and sudo refuses to run under it. Start the runner through the user manager instead, which does not inherit the flag: `systemd-run --user --wait --pipe --collect --working-directory="$PWD" tools/fullsolo-run.sh offline …`.

### Adapter run (run 6)

Reuse the [blocked-boot procedure](#blocked-boot-observation-run), including its firewall inspection, cold launch, evidence collection and restoration; on Linux, use the [Linux workstation block](#linux-workstation-block) in place of the firewall script. This is a startup-boundary experiment; mission launch, mission end and exit belong to run 7, and reaching the menu does not pass milestone 2.

- Package the fresh online capture with `make package-offline OFFLINE_DATA=local/data/f16a67477a19` (substitute a new extracted directory when recapturing). Install `build/FullSoloOffline.zip` and the current probe into `mods/`. List `FullSoloOffline` first and `FullSoloProbe` second, before the other mods. Keep the dataset inside `FullSoloOffline/data/` local; the archive contains account-derived data and must not be published.
- With the firewall block active and Steam online, cold-launch and continue once. Stop at `StateMainMenu` with the captured selected operative shown. Do not enter the hub or launch a mission. A named first unmet native dependency, such as WAN initialization, is also an acceptable experimental outcome.
- Require zero native `Backend.initialize`, `Backend.authenticate`, `Backend.title_request` and `Backend.url_request` calls, and no gRPC connect. Every unserved request must log a denial; missing/damaged required fields must refuse startup.
- Retain `[FullSoloOffline]` hook installation and dataset hash, routed/denied method and normalized path, native auth state, Lua identity availability, WAN result, disabled gRPC/producers, pending sign-in waits and first denied caller/state. Retain the probe's state transitions and native call lines. Log no ids, bodies or credentials. Record unresolved title synchronization waits as well as sign-in failures.

## 3. Persist separate local state

Implement the smallest local save needed to preserve a character and its loadout. Specify local progression rules before awarding rewards.

Acceptance: save local state, quit, relaunch under the same offline conditions and observe the expected state. Verify that loading and saving cannot write to official endpoints or official account storage. Document save location and recovery behavior before testing destructive changes.

**Save location.** The adapter keeps its save in `<game>/mods/FullSoloSave/`: a marker file `FULLSOLO_SAVE` and two alternating slots, `slot-a.json` and `slot-b.json`. Each slot holds the selected operative, equipment and talent changes, narrative progress, purchases, wallet balances, experience and operatives created offline as deltas over the packaged dataset. It is bound to that dataset's capture hash and account, so a save from another capture is refused and a new capture starts a new save. The runner refuses to start while `FullSoloSave/` exists, creates it for the run, empty with `--save fresh` (the default) or seeded with the slots in `EVIDENCE_DIR/save/`, and afterwards moves it to `evidence/<date>-<label>/save/`. To continue a save, pass the last run's evidence directory to `--save`.

**Recovery.** A write goes to the slot that does not hold the newest generation and counts only after it reads back unchanged, so a torn write damages only the older slot and the next start loads the other one. When no slot is valid, or a slot has an unknown version or another binding, the adapter refuses startup instead of starting fresh. An earlier run's evidence directory restores that run's state. Without the marker the save is disabled; selections then last only for the session, and missions grant nothing.

**Reward rule.** These amounts are FullSolo's own; the server's formula is unknown. A won mission grants credits and operative experience by the difficulty's challenge level. For challenges 2 to 5 they are the median amounts the online mission board offered at that challenge in the first record (`tools/records.py summary`, 188 missions): credits 4180, 7440, 14820 or 19950 and experience 2000, 3100, 4250 or 5450. The board offered no challenge 1 mission, so challenge 1 grants the challenge 2 amounts. Side missions and circumstance bonuses grant nothing. Plasteel and diamantine are the mission's collected pickups, small and large counted as the tactical overlay counts them and valued by the captured session settings. Currencies go to the wallet the capture holds them in, which for this account is the account wallet. A lost mission grants nothing.

**Levels.** Operative levels follow the level curve the server serves at `/data/experience-table/character` (`progression.lua:12-16`), which captures hold from capture 10 on. Its 30 cumulative thresholds differ from the client's `player_experience_settings.lua`. Before using the curve the adapter checks it against every captured operative's level and experience and logs `DATA leveling curve levels=30`; a curve that does not match logs `DATA leveling disabled` and levels stay as captured. After each reward the adapter derives level, experience in the level and experience still needed from the saved total, so the client never sees a pending level-up and never sends the level-up PUT. Talent points equal the level, which is FullSolo's rule: the client shows the number the server sends, and level 30 operatives hold 30. The server's level-up rewards come with its level-up response and are not granted.

**Created operatives.** The adapter answers the character creator's `POST /data/<account>/characters` from the save when the dataset holds a creation template: a captured operative without a progression entry whose journey data the capture holds, such as the level 1 operative of capture 10. A created operative gets the template's journey data, which has the player journey skipped, empty narrative and wallets, and gear for every cosmetic slot the request names. Its starter weapons are the archetype's first level 1 melee and ranged unlocks with item level 85 and rarity 1, as online; their base stats share 1.4 evenly, which is FullSolo's rule. The name check accepts any name within the archetype's length limit, without the server's name filter. Only the skip-prologue path is supported: playing the prologue starts the onboarding mission, which has not run offline. A DLC archetype needs a captured operative of that archetype. The Arbites' companion name is accepted by length like operative names, while cryptic voice effects stay refused. A created operative's marks store and contracts stay denied ([#9](https://github.com/hummat/FullSolo/issues/9)).

**Generated stores.** These rules are FullSolo's own, fitted to the stores of capture 10 and the first record; the server's generator is unknown. A created operative's personal credits store holds 25 generated offers that change on the full hour of the wall clock, as online, and stay the same within the hour. The weapons come from the archetype's unlock list up to one level above the operative's. Their stat budget grows linearly from item level 115 at level 1 to 380 at level 30, of which a credits weapon gets 75 to 83 percent, split over its five base stats. Rarity is 1 at level 1; towards level 30 the mix moves linearly to the captured level-30 mix of rarities 1, 2 and 3. Rarity 2 adds a perk and rarity 3 a blessing and a perk, drawn from the catalogue entries that fit the weapon. From level 8, when the first curio slot opens, two of the offers are curios. Prices follow a fit to the captured prices by item level, rarity and weapon family. The adapter logs `STORE credits generated level=N offers=N`.

**Brunt's armoury.** Every operative can buy from its armoury. A created operative gets the captured armoury of its archetype, priced for its level between the captured level 1 and level 30 prices of each cost group. A purchase builds a rarity 1 weapon of the chosen type at the operative's level with the credits store's stat budget, and the offer stays available. The adapter refuses a weapon outside the archetype's unlock list, a weapon above the operative's level and a short wallet. Bought items join the save like vendor purchases.

**Mastery and penances.** From capture 11 on, the probe's capture mode reads the weapon mastery tracks, the penance track and the account's state in each through the game's `Tracks` interface (`tracks.lua:18-52,98-104`), as the inventory and penance views request them. The adapter serves them read-only. They belong to the account, so every operative sees the captured state, created ones included. Missions add no mastery or penance progress, and claims, mark switches and blessing purchases stay denied ([#9](https://github.com/hummat/FullSolo/issues/9)). A track the account has no state in answers 204 without a body online; the dataset keeps it as an empty body, which the game reads the same way.

**Re-sync.** A save stays bound to the capture it started on. After more online play, `python3 tools/resync.py game-data --base local/data/<dataset> CAPTURE.jsonl` takes the game data from the new capture: store rotations, the item catalogue, crafting costs and settings, game, session and Havoc settings, the game version status, currencies, campaigns, the level curves, and the mastery and penance tracks with their state. Operatives, levels, wallets, gear, narrative and journey data stay as the base has them, and so does the save binding, so the existing save keeps loading. The tool writes the merged dataset to `local/data/<base>+<new>/` and prints the `make package-offline` command. It refuses another account and a capture that lacks game data the base has, and it drops the stores of operatives the base does not have. Items bought offline from an earlier rotation stay owned, because the save keeps each bought item. An offer counts as owned only when its id and its gear were bought together, since marks store offer ids repeat across rotations with new gear. `python3 tools/resync.py full CAPTURE.jsonl` only extracts the capture; its dataset starts a fresh save, and the old save stays in its run's evidence directory. A patch that removes or renames an item that offline gear uses makes the adapter refuse the dataset or the save; game-data mode has no rule for that yet ([#4](https://github.com/hummat/FullSolo/issues/4)).

## 4. Use the Mourningstar and its vendors offline

Acceptance criteria:

1. From a blocked cold boot, start the Mourningstar locally with a captured operative. The hub facilities that operative had unlocked online are unlocked.
2. Buy an offer of the operative's personal credits store at the hub vendor with local currency. The purchase is written to the local save, and no write request leaves the machine.
3. After a cold restart, the bought item and the new balance are still there.

This milestone leaves out random-item offers (bespoke weapons and the random items of the marks store), cosmetics, contracts and crafting. [Later work](#later-work) lists their issues.

## Later work

GitHub issues track the remaining steps; none waits for another unless its code depends on it.

1. One played offline session decides milestone 2 ([#2](https://github.com/hummat/FullSolo/issues/2)). The blocked runs of [#1](https://github.com/hummat/FullSolo/issues/1) passed in run 10.
2. Collect data from the online game: a passive FullSoloProbe mode records economy responses during normal online play ([#3](https://github.com/hummat/FullSolo/issues/3)), and a re-sync refreshes the offline game data after online sessions, keeping offline progress by default or replacing it on request ([#4](https://github.com/hummat/FullSolo/issues/4), game-data mode run in 13a). Recording should start early, since useful distributions need many sessions.
3. Full progression offline, on rules fitted to that data: creating operatives ([#5](https://github.com/hummat/FullSolo/issues/5), run 12), levels from the game's XP table ([#6](https://github.com/hummat/FullSolo/issues/6), run 11), and generated credits stores and armoury weapons ([#7](https://github.com/hummat/FullSolo/issues/7), run 15) have run blocked; items as mission rewards (#7), crafting at Hadron ([#8](https://github.com/hummat/FullSolo/issues/8)), and weapon mastery and contracts ([#9](https://github.com/hummat/FullSolo/issues/9)) remain.

The shutdown hang after missions is [#10](https://github.com/hummat/FullSolo/issues/10). Logs place it in the engine's native teardown after Lua has finished, and the same hang occurred once in an online session without FullSolo; the runner now captures the game's threads and kills it. Each issue carries draft acceptance criteria. Work can start from a draft, and the user sets the final criteria. A Steam-offline cold boot, cosmetic purchases, additional mission modes and co-op with friends without Fatshark matchmaking have no issue yet and need their own criteria too. Do not implement any of these APIs as fake-success placeholders.

## Evidence for each runtime experiment

Record:

- Date, game version, decompiled-source commit, FullSolo commit and mod versions/order.
- Exact setup and launch steps, including Steam state, network-blocking scope and restoration steps.
- Local character/item-data provenance and cache prerequisites, with identifying account data redacted.
- Expected result, observed result and the first failure when the run fails.
- Relevant redacted log excerpts, connection evidence and local-state changes.

Keep raw logs, captures and account-derived data in ignored `evidence/` or `local/`. Commit a redacted report only after inspecting it for credentials and personal data. Never log tokens, platform tickets or authorization headers.

## Initial verification record

On 2026-10-11, the research session refreshed the sibling Darktide source to `ba6c148f` (1.13.2) and ran BetterBots' `make patch-check`, which reported `all engine anchors present`. This covers BetterBots' engine contracts only. The session performed no FullSolo runtime experiment, offline boot or REA installation.

Later on 2026-10-11, a static reading of DML `4bd075a`, DMF `fc08c1c` and dtkit-patch `3297d28` against Darktide `ba6c148f` produced the load order in [Mod load timing](architecture.md#mod-load-timing). The Darktide installation was not available on the research workstation, so no runtime log confirms it.

On 2026-10-11, a GPT-6 Astra review of commit `170b3d4` found three errors in the static reading, all confirmed against source: the data services hold a second `BackendInterface` instance, sign-in also crosses native authentication and a manager-level settings request outside the interface clients, and a first-listed mod's `.mod` descriptor executes before `StateTitle.on_enter`. Online scouts found that retail expedition code queries the native `Metadata` database for levels, and that no Darktide offline-backend project exists. `docs/architecture.md` carries the corrections.

## Runtime record

**2026-10-11, FullSoloProbe run 1.** AirGPU Windows 10 machine, Steam online, Darktide with `bundle_database.data` patched by dtkit-patch. FullSolo commit `8df3fe8`, zip SHA-256 `ee7db3a6…`. Load order: FullSoloProbe, BetterBots, SoloPlay, Tertium4Or5. Installed over SSH as described above. The player signed in, entered the online hub, started a SoloPlay mission, ran `/fs_mark mission start`, `/fs_items` and `/fs_trace`, then quit from inside the mission. The raw log is in ignored `evidence/2026-10-11-probe/`.

Observed:

- The descriptor logged `FRAME_INDEX=35 HAS_STEAM=true steam_connected=true`. `TITLE StateTitle.on_enter is_booting=true` followed on frame 35, and the DMF script reported `title_hook_fired=true` on frame 36. This confirms the static order in [Mod load timing](architecture.md#mod-load-timing).
- The tracer wrapped 1,524 functions across 82 targets. Only `Managers.eac_client` and the native `EOS` table were absent. The log contains no Lua errors from the game or the probe apart from the `fs_trace` failure below.
- `AccountService.signin` resolved with a table 10 s after it started. In order, sign-in reached native `Backend.initialize`/`authenticate`, then native `Backend.title_request` (time sync), then manager requests for account migrations, game version, game settings, master-item metadata, Immaterium connection info, crafting costs, Havoc settings and Steam payment reconciliation, then `Backend.url_request` (item catalogue), profile fetches (characters, progression, gear, account data, traits) and the gRPC Immaterium connect and presence streams. These calls match [the dependency map](dependency-map.md), phase 2.
- The main menu added region latency, party join and invite over gRPC, narrative, tracks, rewards, wallets, social lists, mail, surveys, DLC reconciliation and news images. Entering the hub went through `/matchmaker/queueticket` and hub server details, then mission-board, campaign, contract and statistics requests during hub loading.
- Loading the SoloPlay mission from the hub introduced no backend request label that had not already appeared. The tracer logs only the first three calls per label, so repeated calls during mission load are counted in `fs_trace` totals but not timed.
- `/fs_items` returned 0 `type = "item"` rows within one frame; the master-item cache held 13,348 entries.
- Quitting posted a final telemetry batch through native `Backend.send_telemetry_events`.
- `/fs_trace` failed with `invalid option '%252' to 'format'`. Darktide's `print` uses its message as a format string, and a label containing `%` broke it, which probably also dropped the `CALL` lines whose labels contained `%`. The probe now escapes `%` before printing.

Not covered: mission completion, the session report and **Exit to main menu**. The next run should finish a mission, run `/fs_items level` as a control for the 0-row item result, and run `/fs_trace` before exiting to the main menu.

**2026-10-11, FullSoloProbe run 2.** Same machine, load order and install. Probe from commit `5460f60` (percent escaping, `fs_items` type argument), zip SHA-256 `79c49740…`. The player entered the online hub, started the SoloPlay mission `cm_archives`, ran `/fs_items` and `/fs_items level`, left the mission after about five minutes and quit from the hub.

Observed:

- Load timing repeated run 1 on frames 37 and 38. Sign-in again resolved in 10 s.
- `/fs_items` returned 0 `type = "item"` rows; `/fs_items level` returned 190 rows, all decodable with `cjson`. The `Metadata` database answers queries in a mission, so the 0 item rows is a real absence: retail ships level metadata but no item definitions.
- Opening the inventory during the mission triggered gear inventory, mastery-track, track-state, character-progression and wallet requests (`inventory_background_view.lua:3317` calls `MasteryService.check_and_claim_all_masteries_levels`). No mastery level was pending, so no claim request followed.
- Leaving went through `MultiplayerSessionManager.leave` with reason `leave_mission`, `MechanismLeftSession`, gRPC `leave_party`, then a hub matchmaking ticket and hub hot-join, including a JWT ticket sent to the hub server. A SoloPlay mission left this way returns to the online hub, not the main menu.
- Write requests across the session: Steam payment, entitlement and DLC reconciliation POSTs, a `PUT /data/<id>/account/data/core` on character selection, and matchmaker POSTs for the preferred region and queue tickets. None came from the mission itself.
- Error lines: Tertium4Or5 failed to hook a missing `generate_random_name`; `ItemPackage` twice reported `Unable to find item` for a weapon skin; `EventManager` reported leftover `event_state_splash_continue` callbacks at exit. None names the probe.

Still not covered at run 2: mission completion, the session report, `/fs_trace` output and **Exit to main menu**.

**2026-10-11, FullSoloProbe run 3.** Same machine, load order and install. Probe from commit `5daec55` (raw JSONL capture), zip SHA-256 `8cae16e8…`. The game loaded the online hub five times. The first four hub sessions ended within two minutes with reason `exit_to_main_menu`; the log does not show whether the player chose these exits. From the fifth hub the player started the SoloPlay mission `cm_archives`, ran `/fs_items`, `/fs_items level` and `/fs_dump`, lost the mission and ran `/fs_trace` on the end screen. After the automatic return to the hub the player ran `/fs_trace` and `/fs_dump` again, took **Exit to main menu** and quit. Log: `evidence/2026-10-11-probe/console-2026-10-11-15.47.52-d172c48a-…log`.

Observed:

- The capture file was never written. The log shows `CAPTURE file=nil` and `DUMP wrote  to nil`; the probe reports a nil path only when it finds no global `io` library. DML keeps its own reference in `Mods.lua.io` (`binaries/mod_loader:19-33`). The probe now opens the file through `Mods.lua.io` and logs the open error. That fix has passed a mock test with global `io` removed but has not run in the game.
- From mission start to the end screen, the only backend request was `GET /data/<id>/characters/<id>/contracts/current`. `/fs_items` again returned 0 item rows and `/fs_items level` returned 190.
- Mission end: `GameModeCoopCompleteObjective` logged `result: lost` and called `fetch_session_report` with `session_id: nil`. `ProgressionManager` logged `invalid host_type singleplay`, so `_should_use_dummy_session_report` (`progression_manager.lua:168-186`) chose the dummy report, which SoloPlay replaces (`SoloPlay/workarounds/session_report.lua:62`). `session_report_success` followed without any backend request. The game then entered `StateGameScore`.
- The first backend request after mission end was `POST /matchmaker/queueticket` in `StateGameScore`, through `PartyImmateriumManager`/gRPC `latched_hub_server_matchmaking`. `StateMissionServerExit` then requested `GET /hub/sessions/<session>/serverdetails` and hot-joined the hub. Loading the hub fetched difficulty, access, campaigns, Havoc, track state, mail, account data, narrative, progression, characters, contracts, commendation rewards and tracks.
- **Exit to main menu** from the hub (`StateExitToMainMenu`, then `StateMainMenu`) requested `GET /data/<id>/progression`, `/characters`, `/account/data/core` and `/matchmaker/regions`. About 19 s after reaching the main menu, before quitting, the game sent `POST /matchmaker/preferredreef`. Reaching the main menu does not end online writes.
- `/fs_trace` reported 698 labels and about 15.7 million calls. `TRACE` lines are capped, so the log does not list every label.

Still not covered at run 3: raw response bodies and profile and session-report contents.

**2026-10-11, FullSoloProbe run 4.** Same machine and install; load order FullSoloProbe, SoloPlay, Tertium4Or5, BetterBots. Probe from commit `1db5455` (capture through `Mods.lua.io`), zip SHA-256 `89463526…`. The player selected a character, entered the hub, started the SoloPlay mission `cm_archives`, ran `/fs_items`, `/fs_items level` and `/fs_dump`, lost the mission after about two minutes, ran `/fs_dump` and `/fs_trace`, returned to the hub, took **Exit to main menu** and quit. Files: `evidence/2026-10-11-probe/console-2026-10-11-16.09.18-ffed2c80-…log` and `capture-run4-001.jsonl` (112 MB, 405 records, every line valid JSON).

Observed:

- The capture opened at descriptor time (`CAPTURE file=./../mods/FullSoloProbe/capture-001.jsonl error=nil`). It holds 132 HTTP request/response pairs, 263 promise results from 150 traced methods, both Metadata queries, six dump records from the two `/fs_dump` calls and two trace summaries.
- The item catalogue is captured twice: the raw CDN response from `/master-data/meta/items` (18.7 MB) and `MasterItems.get_cached()` with 13,348 entries. The local profile dump has 18 keys, including `loadout`, `loadout_item_data`, `talents` and `visual_loadout`.
- The second dump, taken after `gamemode_complete`, holds SoloPlay's local report: `dummy = true`, `local_session_report = true`, zero experience, empty rewards and inventory, start and current level 30, 53 team kills, 1 death, 122 s play time.
- Request sequence matched run 3. The mission sent one backend request, `GET contracts/current`. Writes during the session: Steam payment and entitlement reconcile POSTs on the title screen, the DLC reconcile POST on entering the main menu, `PUT account/data/core` (`selected_character`) at character select, `PUT characters/<id>/data/vocation` (`talents`) in the hub, and matchmaker POSTs. None came from the mission. The player quit within 20 s of the final main menu, and no `preferredreef` POST followed it.
- The capture contains no JWT or bearer string. Redaction replaced Vivox tokens, matchmaker and hub tickets, the `invite_token` field, hub `jwt_sign_key_id` and `game_udp_cert`, Immaterium `pemCerts` and the legal-data `privacy_policy` value. It missed one credential: `PartyImmateriumManager.get_your_standing_invite_code` resolves to a plain string that embeds the party invite token (`party_immaterium_manager.lua:1352,1366`), and the promise capture stored it. That record was redacted in the local file after the run. The probe now redacts scalar results of methods whose names match a secret pattern, which also covers `_hot_join_ticket` (`:596-611`).
- A rule that replaced strings of 100 or more characters without spaces also replaced 40 `vocation.talents` strings in character records, the `talents` body of the vocation PUT and three trait fields in the item catalogue. None was a secret. The rule is removed for later runs; the selected character's talents survive in the profile dump.
- Capture frame and state are taken when a promise settles, not when the request is issued. Bodies are sampled (five per path, three per method), so the capture alone cannot show that a request did not happen; the console log's `title_request` lines are the complete request list.

SoloPlay returned to the hub from the end screen in runs 3 and 4, so **Exit to main menu** was only taken from the hub.

After run 4 the probe was removed from the test machine: its line was deleted from `mods/mod_load_order.txt` (now SoloPlay, Tertium4Or5, BetterBots) and `mods/FullSoloProbe` was deleted. The remote capture was deleted after its local copy was redacted. The fixes from the review of run 4 (commit `5c5922e`: secret-named results, write errors, source-only packaging) have passed mock tests but no game run. To run the probe again, follow the steps above.

**2026-10-11, blocked observation run 5.** Same machine and install. FullSolo commit `1972c5e`; probe code from commit `5c5922e`, zip SHA-256 `7330e83c…`; `darktide-firewall.ps1` SHA-256 `56340cbd…`. `Darktide.exe` file version 1.3.808.530. Load order FullSoloProbe, BetterBots, SoloPlay, Tertium4Or5; the backed-up order was the same without the probe. `Block` created eight rules, inbound and outbound for `binaries\Darktide.exe`, `launcher\Launcher.exe`, `launcher\CrashReporter.exe` and `launcher\CrashifyUploader.exe`, and `Status` showed all eight enabled on three enabled profiles. Steam stayed online. The player clicked Play in Steam and pressed continue on the title screen three times, not once as the procedure asks. Files: `evidence/2026-10-11-blocked/console-2026-10-11-17.13.20-e8248406-…log`, `capture-blocked-001.jsonl` and `darktide_launcher.log`.

Observed:

- The launcher appeared and worked under the block. It started `Darktide.exe` with `-eac-untrusted --bundle-dir ../bundle --ini settings` and logged `Using EAC: False`.
- The descriptor logged `FRAME_INDEX=36 HAS_STEAM=true steam_connected=true`, and `StateTitle.on_enter` reported `steam_connected=true`. Blocking the game process did not trigger the title's Steam offline error.
- The first continue came at 17:13:35.198, about 16 s after the game process started. `AccountService.signin` called `BackendManager.authenticate`, then native `Backend.initialize` and `Backend.authenticate`. No `Backend.initialize() failed` line appears. Lua then polled `Backend.is_authenticated` and `Backend.get_auth_queue_position`.
- The first network operation was native: `[Backend] Making SD request to https://bsp-sup-sd.atoma-discovery.com/bishop/steam_1361210_default`, 366 ms after `Backend.authenticate`. The connection failed after 62 ms, and the native layer logged `Auth operation 1 error: 1000 Failed to connect … Could not connect to server`. The authentication promise rejected 0.43 s after continue. Only code 1006 triggers the service-discovery fallback in `BackendManager.authenticate` (`backend_manager.lua:332-341`), so the rejection reached the catch in `AccountService.signin` (`account_service.lua:176-201`), which reported `SignInError`. `StateTitle` changed from `signing_in` to `error`, and the screen showed "Backend Error" and "Error signing in".
- The log contains no `title_request`, `url_request`, gRPC call or other HTTP request. Steam ticket and DLC operations left no log lines; they are unobserved, not shown to work.
- The second and third continues (17:14:48 and 17:15:00) failed the same way, with connection failures after 41-62 ms. The capture holds six records: three `BackendManager.authenticate` rejections with code 1000 and three `AccountService.signin` results that resolved without a value after the catch.
- While the error screen showed, neither `Darktide.exe` nor `Launcher.exe` had a TCP connection. `Darktide.exe` held 32 local UDP endpoints.

Shutdown and restoration: `CloseMainWindow` from the SSH session returned false, so the game was force-stopped at about 17:16:47 after a 60 s wait. The console log ends at 17:15:01; the forced stop lost the unflushed tail of the third attempt. The launcher logged exit code `0xFFFFFFFF`, wrote `crash_report.zip` and started `launcher\CrashReporter.exe` from a blocked path. CrashReporter had no TCP connection and was stopped while the block was active. The report, one 326-byte cache file, was moved into `evidence/2026-10-11-blocked/`. `Unblock` removed eight rules, and `Status` showed 0 effective and 0 persistent rules. The load order was restored from the backup, whose hash matched, and `mods/FullSoloProbe` was deleted. The backup is kept with the local evidence.

The run confirms the predicted first boundary for this configuration: with Steam online and the game's processes blocked, sign-in stops inside native `Backend.authenticate` at its service-discovery request, before any Lua `title_request`. Resolving `BackendManager.authenticate` in Lua would skip that native operation. Whether later code needs native authenticated state, for example `Backend.is_authenticated` or `Backend.get_title_url` (`backend_manager.lua:312-314`), has not been tested.

**2026-10-11, online capture for run 6.** Same machine and install, online, with no FullSolo firewall rules. Probe code from commit `0fc6e5e`, zip SHA-256 `1219d792…`. Load order FullSoloProbe, BetterBots, SoloPlay, Tertium4Or5. The player continued from the title screen, selected the operative for the offline run in the main menu, did not enter the hub and quit through the game's menu. Files: `evidence/2026-10-11-capture6a/console-2026-10-11-17.34.44-…log` and `capture-6a-001.jsonl` (52 MB, 176 records, every line valid JSON).

Observed:

- The capture holds 57 HTTP records and 119 promise results. The writes were the stock store reconcile POSTs (payments, entitlements, DLC) and `POST /matchmaker/preferredreef`.
- It contains no JWT, bearer or party-ticket string. The only redactions are Vivox tokens, Immaterium `pemCerts`, the `invite_token` field and the standing invite code. All five characters keep their `vocation.talents` strings, the legal-data `privacy_policy` value is a number, and the item catalogue is present as a `url_request` record for its absolute CDN URL.
- The game exited cleanly and wrote no crash report. The load order was restored from the backup, whose hash matched, `mods/FullSoloProbe` was deleted and the remote copies of the capture and backup were removed.

`tools/extract_local_data.py` wrote 27 data files and a manifest to `local/data/f16a67477a19/`. Throwaway checks against that directory: the adapter router accepted it with no validation errors, served all 21 captured startup requests it routes with their recorded status, denied the Immaterium connection-info request it deliberately omits, and rejected a POST to a captured path.

**2026-10-12, Linux online check and blocked run 5b.** Laptop with Intel Iris Xe (TGL GT2), 15 GiB RAM, Arch Linux, Steam with GE-Proton10-34; Darktide reports D3D12 on the Iris Xe with 11826 MB of shared memory. The SoloPlay checkout changed for this machine: `../darktide-mods` HEAD `c365e0e`, `SoloPlay.lua` SHA-256 `0c440ed9…`. Files: `evidence/2026-10-12-linux-run5b/`.

The unmodded online launch reached `StateTitle` 31 s after start and `StateMainMenu` 61 s after start, including first-run shader compilation. In the main menu it logged rendering stalls of 4 to 14 s and at 20:06:13 crashed with `Deadlock detected while waiting on renderer thread`; the kernel logged `i915 … context reset due to GPU hang` for the game's renderer thread at the same time. The player had not quit through the game's menu, as first recorded here.

For the blocked run, the official DML `4bd075a` and DMF `fc08c1c` were installed, and `dtkit-patch` `3297d28`, built natively, patched `bundle_database.data` (SHA-256 `203abb54…` before, `d00218f7…` after; the original is kept as `bundle_database.data.bak`). Load order FullSoloProbe, SoloPlay; probe zip SHA-256 `2a4ad9ea…`, FullSolo commit `815c7eb`, `darktide-netblock.sh` SHA-256 `55534f60…`. `make check-netblock` passed, then `block` and the `status` before Play reported `verdict: blocked` for cgroup id 24795, with zero counters and an empty slice. The player pressed continue once.

Observed:

- The netblock log recorded `launching in fullsolo.slice (cgroup id 24795, probe rejected)` with Steam's full launch command, which starts `launcher/Launcher.exe`. At the title screen every process of the launch, from `reaper` and pressure-vessel to `steam.exe`, `wineserver`, the Wine services and `Darktide.exe`, was in `fullsolo.slice/run-p256643-i263353.scope`; the Steam client remained in its own `app-steam@…` service.
- DMF initialized and the probe loaded first. The descriptor logged `HAS_STEAM=true steam_connected=true`.
- With the game at the title screen, the output counter held 2 packets (78 bytes), the size of the launch check's two UDP datagrams, so no game process had sent external traffic before continue.
- Continue at 20:11:03.390 UTC followed the run-5 path: `AccountService.signin`, `BackendManager.authenticate`, native `Backend.initialize` and `Backend.authenticate`, then `[Backend] Making SD request to https://bsp-sup-sd.atoma-discovery.com/bishop/steam_1361210_default` 474 ms later. Unlike run 5 on Windows, the request did not fail at once: it logged `Connection timed out after 5006 milliseconds` and `Auth operation 1 error: 1000` at 20:11:08.918. The capture holds the `BackendManager.authenticate` rejection with code 1000 and the `AccountService.signin` result that resolved after its catch. The screen showed "Backend Error" and "Error signing in".
- After the run the output counter held 22 packets (1278 bytes): the two probe datagrams and 20 packets of 60 bytes, consistent with repeated IPv4 TCP connection attempts. The input counter stayed at 0.

The player could not reach the game menu from the error dialog and stopped the game through Steam. The console log ends at the timeout line; the stop lost its unflushed tail. No game process remained, and the slice was empty and kept cgroup id 24795.

The Linux block reproduces the Windows run-5 boundary: sign-in stops inside native `Backend.authenticate` at its service-discovery request, before any Lua `title_request`. The timeout instead of an immediate refusal is the expected TCP behavior when a locally generated SYN is dropped. That explanation is inferred from the counters and was not traced in the kernel.

**2026-10-12, adapter runs 6, 6b and 6c (Linux).** Same laptop and block as run 5b, with the table and state from that run left in place (cgroup id 24795). `build/FullSoloOffline.zip` SHA-256 `2cf6297d…`, built from dataset `local/data/f16a67477a19` (adapter source unchanged since `2b8ed8a`); probe zip `2a4ad9ea…`. Load order FullSoloOffline, FullSoloProbe, SoloPlay. FullSolo commit `41712c0`. Before runs 6 and 6b, `status` reported `verdict: blocked` with an empty slice; no `status` was taken between 6b and 6c. The netblock log recorded `probe rejected` for every launch, and the player pressed continue once in each run. Run 6 used GE-Proton10-34 at the default settings (high, 1920×1080). Run 6b used GE-Proton10-34 with `graphics_quality = "low"` at 1280×720, set in `user_settings.config` (the startup state applies that preset, `boot_state_load_render_settings.lua:57-94`, `render_settings.lua:1303-1345`). Run 6c used GE-Proton11-7 with the same low settings and mains power. Files: `evidence/2026-10-12-linux-run6/`, `run6b/`, `run6c/`; `run6c/i915-kernel.log` holds the kernel GPU messages.

Observed in all three runs:

- The adapter loaded first, reported its hooks and disabled managers, and logged `DATA … capture_sha256=f16a67477a19…` and `AUTH native_authenticated=false … (no native authentication requested)`. The descriptor logged `steam_connected=true`. In run 6, every game process was in the slice when checked at the title screen; runs 6b and 6c were not checked.
- On continue the adapter resolved sign-in locally (`AUTH local-only native_authenticated=false lua_identity_available=true`), invoked the real `ConnectionManager.initialize_wan_client` (`result=true`), served the title synchronization from the dataset and logged `SIGNIN resolved local-only`. `StateTitle` passed through `loading_packages`, `legal_verification` and `name_verification` to `done`, and the game entered `StateMainMenu`. Run 6: continue 20:15:56.689 UTC, `StateMainMenu` 20:16:16.525.
- Each run served 26 requests and denied 12. The denied paths were Havoc eligibility and latest (`FIRST denied caller=scripts/backend/havoc.lua:241` in `StateTitle`), tracks, track state, surveys, `/social`, mail, commendation rewards, and character and account wallets; their consumers logged errors and the menu continued.
- No log contains a `Backend.initialize`, `Backend.authenticate`, `Backend.title_request` or `Backend.url_request` call, a `Making SD request` line or a `GRPCManager.connect_to_immaterium` call.
- The main menu showed only the selected operative. The game received one character because `router.lua:316-321` serves `{ selected }` in place of the captured list of five; the validation in `router.lua:115-139,227-239` covers only that character. Showing the other operatives needs their data validated as well.
- Run 6: the output counter stood at 24 packets before continue (22 from run 5b plus this launch's two check datagrams) and still at 24 after the run, so no game process sent external traffic. Runs 6b and 6c together raised it to 276 packets and 330,856 bytes; their four launch datagrams account for 156 bytes, leaving 248 packets of about 1.3 KB each from an unidentified process in the slice. A dropped SYN prevents TCP from sending data, so these were probably UDP datagrams; the console logs show no request that matches them, and the counter cannot attribute them to a run, process or destination. The input counter stayed at 0.
- Each run crashed in the main menu with `Deadlock detected while waiting on renderer thread` (run 6 at 20:16:35, 6b 20:21:23, 6c 20:36:06; the menu stayed up 19, 18 and 42 s), each preceded by an i915 `context reset due to GPU hang` for the game's renderer thread. The i915 render engine's `preempt_timeout_ms` was 7500, the default. Lower settings and the newer Proton changed only the time to the hang.

Restoration: `unblock` removed the table and state file, `fullsolo.slice` was stopped, the load order was reset to the DML template, and `user_settings.config` was restored from `local/darktide-settings/user_settings.config.2026-10-12-default` (SHA-256 `8c905888…`). DML, DMF and the mods stay installed and the bundle stays patched.

Run 6 meets its startup criteria on this platform: a cold launch under a scoped block reached `StateMainMenu` with the captured operative, and no native backend sign-in, request or gRPC connect took place. Two findings stay open. The laptop's GPU cannot hold the main menu, so run 7 moves to the Windows test machine. The 248 unattributed datagrams of runs 6b and 6c need a run that records destinations, such as Windows Firewall dropped-packet logging, before any claim that the adapter makes no outbound attempts.

**2026-12-04, online capture 7a and blocked automated runs 7a, 7a-2 and 7a-3 (Linux).** Desktop with an NVIDIA RTX 4070, Arch Linux, systemd 262, Proton Experimental 11.0-100, Steam online. Game build `b819406`/139617 (Steam build id 26101089), decompiled source `e46b8926c`, SoloPlay 2.6.11. Every run went through `tools/fullsolo-run.sh` and darktide-devkit's autopilot, from run 7a-2 on at devkit `0d70696`. The online capture (`--label tower-capture7a`) produced dataset `local/data/174cc26c95f7` (27 files). `build/FullSoloOffline.zip` SHA-256 was `537c036b…` for runs 7a and 7a-2 and `c3c42347…`, with the exit hook of `260e62f`, for 7a-3; probe zip `feeac5ba…`; `darktide-netblock.sh` SHA-256 `5e6fa688…`. Load order dmf, FullSoloOffline, FullSoloProbe, autopilot, SoloPlay. Each blocked run used `--duration 60 --mission-end complete --after-end main_menu --timeout 900`: the autopilot continued once, started SoloPlay's `cm_archives` from the main menu, forced a win after 60 s with `complete_game_mode` and quit once the main menu had settled. Files: `evidence/2026-12-04-tower-run7a/`, `tower-run7a-2/` and `tower-run7a-3/`.

Two attempts failed before run 7a, and run 7a missed its cgroup check. The failed attempts' evidence is in `tower-run7a-expand-bug/` and `tower-run7a-scope-escape/`:

- systemd 262's `systemd-run --scope` expanded the `${@/…}` in the launch arguments to an empty string, so the launch failed. Fixed in `53dbc03` with `--expand-environment=no`.
- `steam-launch-wrapper` moved the game out of the slice, and the runner's cgroup check killed it before continue. Fixed in `8dd9387`; see the [Linux workstation block](#linux-workstation-block).
- Run 7a played through, but the runner never found the game process: Wine renames the game's main thread to `main` seconds after start, so `pgrep -x Darktide.exe` missed it and the cgroup check did not run. devkit `0d70696` matches the Windows command line instead, and run 7a-2 repeated 7a with the check.

Observed:

- In all three runs the adapter booted as in run 6, with `steam_connected=true`. `SELECT unchanged operative resolved locally` let SoloPlay's start continue, and the game loaded the mission through `StateLoading`. The forced win logged `gamemode_complete, result: won`, followed by `StateGameScore` and `StateMissionServerExit`.
- No run attempted a write: every request the adapter logged was a GET, and runs 7a-2 and 7a-3 each served 29. The adapter denied Havoc eligibility and latest in `StateTitle`; tracks, track state, surveys, `/social`, mail, commendation rewards and character and account wallets in `StateMainMenu`; the current contract in `GameplayStateRun`, whose HUD consumer logged a warning; and `/matchmaker/regions` in `StateGameScore`, which ended the score-state hub matchmaking before its queue-ticket POST.
- Run 7a-2: `StateMissionServerExit` started the hub hot-join, which failed with `hot_join_party_hub_failed` after another denied `/matchmaker/regions`. The error is a warning, and the game stayed in that state until the autopilot's `leave("exit_to_main_menu")` took it through `StateExitToMainMenu`, which loaded profiles from the dataset, to `StateMainMenu`.
- Run 7a-3: `StateMissionServerExit` began at 11:44:39.020 UTC and the adapter logged `EXIT no hub offline; leaving to the main menu` in the same frame. `StateExitToMainMenu` followed 34 ms later and `StateMainMenu` at 11:44:40.592. The autopilot never left; it found the main menu and quit.
- Run 7a-2 dropped 266 outgoing packets: the launch check's 2 and 264 UDP datagrams of 1328 bytes to ports 27015-27127, 8 to each of 34 /24 networks, between 11:32:56 and 11:33:09 UTC. They began within a second of `StateMainMenu`, before the mission. RDAP registers 29 of the networks to Valve and 4 to Datacamp (CDN77); one lookup failed. Size, ports and owners match Steam Datagram Relay ping probes. Runs 7a and 7a-3 dropped only the 2 check datagrams. The input counter stayed at 0 in every run.
- Each console log ends with `[Log end]`, and the runner unblocked once the slice was empty.

On this machine the SoloPlay mission path runs under the Linux block from cold boot through mission load, a win, the end screen and the return to the main menu. The win was forced, so these runs do not pass milestone 2. The 248 datagrams of about 1.3 KB in runs 6b and 6c were probably the same relay pings.

**2026-12-04, blocked launch for run 7 (Linux).** Same desktop, zips and block as run 7a-3, without the autopilot: a local script (copy in the evidence directory) ran the block, launch request, cgroup check and evidence steps of `fullsolo-run.sh offline` with load order FullSoloOffline, FullSoloProbe, SoloPlay. The game started in the slice, the player continued and the game reached `StateMainMenu` at 11:48:12.807 UTC. The player quit from the main menu 4 s later without starting a mission and deferred the played mission. The log ends with `[Log end]`, and the block dropped only the 2 check datagrams. Files: `evidence/2026-12-04-tower-run7/`.

**2026-12-04, blocked automated runs 8a to 8f (Linux).** Same desktop, Steam and Proton as run 7a. Online capture 8 (`--label tower-capture8`) added every operative's narrative, wallets and vendor storefronts and produced dataset `local/data/5fecdea3a3ee`. FullSolo was at `c0248f2` for runs 8a and 8b and at `13af106`, which adds purchases, for 8c to 8f; darktide-devkit was at `abecb57` for 8a to 8c, `10f3fff` for 8d and `20b166c` for 8e and 8f. Every run used `tools/fullsolo-run.sh offline` with a local save. 8a and 8b started with `--save fresh`, and every later run seeded its save from the previous run's evidence with `--save`, so each cold boot read what the run before it wrote. Evidence: `evidence/2026-12-04-tower-run8a/` to `tower-run8f/`.

Observed:

- 8a stopped at the main menu with `SAVE fresh`. It served 28 GETs, denied 10 and made no write.
- 8b selected the second of five operatives with `--select-operative 2`. The adapter logged `SELECT operative index=2 saved` and `SAVE wrote generation=1`. Its `run_through` mission was lost: the autopilot's kill path raised an error every frame (stale positions in `minion_death_manager.lua`), so player and bots stayed disabled. The adapter logged `REWARD none result=lost`, and after the exit the main menu showed operative 2 of 5.
- 8c cold-booted with operative 2 still selected. `--buy-offer credits` bought the first of 25 offers in that operative's personal credits store; the adapter answered `POST /store/<account>/wallets/<account>/purchases` from the save (`SAVE wrote generation=2`). The credits balance fell by the offer price and the gear count rose by one.
- 8d showed the purchase at the main menu after a cold boot. Its mission was lost at `objective_cm_archives_control_end_event` with the player netted and the bots disabled. The quit from the end screen hung in native shutdown: the log stops after a D3D12 `Render Target ... was not released` line, without `[Log end]`, and the game was killed 20 minutes later.
- 8e crossed the whole main path. The level flow started nine objectives; the autopilot ended each of them after 30 s without progress and pushed the three stages of the end event. After it ended `objective_cm_archives_absconditum_start_printing`, the flow started no further objective, although the mission template lists `printing_progress`, `collect_data` and `escape` after it. The fallback completed the mission 180 s after the path end, and the autopilot logged `mission ended by the forced completion (won)`. The adapter credited `REWARD won challenge=5 credits=+1800 xp=+4500 plasteel=+0 diamantine=+0` (`SAVE wrote generation=3`). The main menu still showed the old balance, because the store service kept its cached wallets; `264e487` drops that cache after a reward. The quit from the main menu hung in native shutdown again, and the game was killed.
- 8f showed credits 1800 higher than 8e's start after a cold boot. With `--stop-at hub` the Mourningstar loaded locally in 7 s, but the mission board logged `fetch_player_journey_data: error fetching data`: its journey-data GETs (`/data/<account>/characters/<id>/access`, `/difficulty` and `/data/campaigns`) were denied. Without that data `ViewInteraction._is_blocked` reports every hub facility as locked (`view_interaction.lua:58-118`, `mission_board_service.lua:346-357`); the run did not check the facilities.
- 8c's purchase was the only request other than a GET in the six runs. The block dropped only its 2 check datagrams in 8a, 8b and 8e; 8c, 8d and 8f dropped another 92, 462 and 396 UDP datagrams to ports 27015-27200, the Steam Datagram Relay pattern of run 7a-2.

Selection, purchases and mission rewards survive cold restarts under the block. The runs do not meet milestone 2's criterion 3: a forced completion ended run 8e's mission. Two of six runs hung in native shutdown after a long mission; the cause is unknown, and darktide-devkit `50b420f` kills a game that is still running 90 s after the autopilot quits.

**2026-12-04, online capture 9 and blocked automated runs 9a and 9b (Linux).** Same desktop as run 8. Online capture 9 (`--label tower-capture9`) added each operative's journey data (`/data/<account>/characters/<id>/access`, `/difficulty`, `/campaigns/player-journey/skip` and the narrative events) and `/data/campaigns`, and produced dataset `local/data/94adece5abad`. FullSolo was at `1a9b2e8` and darktide-devkit at `ee74b2d` for both runs. In 9a the autopilot started the hub from its own `StateMainMenu.update` hook; darktide-devkit `04a7ef8` has since replaced that hook with the Play button's path, which FullSolo `74511f6` answers with a local hub. Evidence: `evidence/2026-12-04-tower-run9a/` and `tower-run9b/`.

Observed:

- 9a started with `--save fresh`, selected operative 2 of 5 and ran `--stop-at hub --buy-offer credits`. The Mourningstar loaded about 7 s after the continue. With the journey data served, the autopilot found the credits vendor, crafting, contracts and cosmetics vendor unlocked. In the hub it bought the first of 25 offers in the operative's personal credits store through the game's store service, not through the vendor's interface; the adapter answered the purchase from the save (`SAVE wrote generation=2`), the credits balance fell by the offer price and the gear count rose by one. The credits vendor's view then opened, and the quit after the hub checks ended with `[Log end]`. The adapter served 38 GETs, denied 25 and saved 1 write. After the hub start it denied mail, commendation rewards, contracts, Havoc, tracks, social, surveys, `/hub/config` and `/mission-board`; the hub fell back to its default circumstance, and the Havoc, news and contracts services logged errors without leaving the hub. The autopilot did not open the mission board.
- 9b cold-booted from 9a's save (`SAVE loaded generation=2`) with operative 2 still selected, and the credits balance and gear count matched 9a's state after the purchase. It started a `run_through` mission from the main menu, and the autopilot collected the mission's material pickups at the start (`collected materials plasteel=34 diamantine=13`). The run reached `objective_cm_archives_archives_deep` and ended a few minutes later by a manual stop before the mission end, so it says nothing about the materials reward. It made no write request.
- The block dropped only its 2 check datagrams in both runs.

Runs 9a and 9b meet milestone 4's criteria with the autopilot's own hub start and a purchase through the store service. The Play path to the local hub, a mission started from the hub (`--stop-at hub_mission`) and a won mission with collected materials have not run yet.

**2026-12-05, blocked automated runs 10a and 10b (Linux).** Same desktop as run 9, FullSolo at `ad234ef`, darktide-devkit at `6bf7241`, dataset `local/data/94adece5abad`, `build/FullSoloOffline.zip` SHA-256 `bd184a50…`. 10a seeded its save from run 9b and ran `--stop-at hub_mission --mission-end run_through --after-end main_menu`; 10b cold-booted from 10a's save with `--stop-at main_menu`. Evidence: `evidence/2026-12-05-tower-run10a/` and `tower-run10b/`.

Observed:

- 10a loaded the save (`SAVE loaded generation=2`) with operative 2 of 5 selected. The autopilot pressed Play in the main menu; the adapter logged `HUB starting the Mourningstar locally` and the hub was reached 7 s later. The credits vendor, crafting, contracts and cosmetics vendor were unlocked, and each of their views opened.
- The autopilot then started SoloPlay's `cm_archives` from the hub. It collected the mission's material pickups in the first ten minutes, ended the eight objectives the level flow started after each stalled, and completed the mission 25 minutes after it started. The adapter logged `REWARD won challenge=5 credits=+1800 xp=+4500 plasteel=+615 diamantine=+255` and `SAVE wrote generation=3`.
- After the end screen the exit hook left to the main menu (`EXIT no hub offline`), which showed the new balances. The adapter served 41 GETs and denied 34; the run made no write request.
- 10b showed operative 2 of 5 with the same balances and gear count as the end of 10a. It served 28 GETs and denied 10.
- The block dropped 662 UDP datagrams in 10a: the 2 check datagrams and 660 of 1328 bytes to 86 ports, the Steam Datagram Relay pattern of run 7a-2. 10b dropped only the check datagrams. Both console logs end with `[Log end]`.

Runs 10a and 10b cover the blocked runs of [#1](https://github.com/hummat/FullSolo/issues/1): the Play path to the local hub, a mission started from the hub, and a materials reward that survives a cold restart. The mission still ended by forced completion.

**2026-12-05, online capture 10 and blocked automated runs 11a to 13a (Linux).** Same desktop as run 10, darktide-devkit at `f81a279` for run 12 and `6bf7241` before it. Capture 10 ran online to the main menu with the probe's capture mode, which now also reads both level curves (`evidence/2026-12-05-tower-capture10/`). It holds six operatives, the sixth a level 1 operative created online with the prologue skipped, which has no progression entry; its dataset is `local/data/4852984ad9cb`. Runs 11 and 12 used `build/FullSoloOffline.zip` SHA-256 `85688454…` from that dataset, built from the adapter of commit `5a46970` before its re-sync change to the save check; 11a used an earlier build without the new reward table. Run 13a used the same commit with the merged dataset `local/data/94adece5abad+4852984ad9cb` (SHA-256 `53adfbeb…`). Evidence: `evidence/2026-12-05-tower-run11a/` to `tower-run13a/`.

Observed:

- 11a started with `--save fresh` and reached the main menu with operative 6 of 6 at level 1. The adapter logged `DATA leveling curve levels=30`: the curve matched every captured operative.
- 11b started fresh with `--stop-at mission --mission-end complete --after-end main_menu`. The adapter logged `REWARD won challenge=5 credits=+19950 xp=+5450` and the main menu afterwards showed level 5. 11c cold-booted from 11b's save at level 5, won the same mission again and returned at level 8. Neither run sent a write request.
- 12a seeded from 11c and ran `--create-operative veteran --stop-at hub_mission --mission-end complete --after-end main_menu`. The autopilot drove the game's creator with the prologue skipped; the adapter logged `CREATE operative index=7 saved` and the game started the Mourningstar locally. In the hub the new operative was at level 1 with 24 more gear items on the account, and the four facilities opened. It won the mission from the hub and the main menu then showed operative 7 of 7 at level 5. The adapter saved the narrative writes the game sends after a skipped prologue and denied the created operative's contracts.
- 12b cold-booted from 12a's save and showed operative 7 of 7 at level 5 with the same gear count.
- 13a loaded run 10b's save, bound to capture 9, with the re-synced dataset, which holds capture 9's operatives and capture 10's stores and game data. The save loaded at generation 3, and `--buy-offer credits` bought the first offer of the new rotation: the credits balance fell by its price and the gear count rose by one.
- No run sent a write that the adapter denied. The block dropped only its 2 check datagrams in each run, and every console log ends with `[Log end]`.

These runs cover the blocked runs drafted for [#5](https://github.com/hummat/FullSolo/issues/5) and [#6](https://github.com/hummat/FullSolo/issues/6) and the game-data re-sync of [#4](https://github.com/hummat/FullSolo/issues/4). Missions still ended by forced completion; the full re-sync mode and the manual creator have not run in game.

**2026-12-05, blocked automated run 14a (Linux).** Same desktop, FullSolo at `1457e2e`, darktide-devkit at `1e9a769`, dataset `local/data/4852984ad9cb`, `build/FullSoloOffline.zip` SHA-256 `7d7a2747…`. It seeded its save from run 12b and ran `--stop-at hub_mission --mission-end complete --after-end hub` with the created operative. Evidence: `evidence/2026-12-05-tower-run14a/`.

Observed:

- The operative went from the main menu to the hub and won the mission started there (`REWARD won challenge=5`, `SAVE wrote generation=12`).
- The adapter logged `EXIT no hub offline` 8 s after the mission ended and `HUB pressing Play to return to the Mourningstar` 1.6 s later, at the main menu, then `HUB starting the Mourningstar locally`. The hub was reached 5 s after the press, and it showed the operative at level 8 with the new credits balance.
- The adapter served 49 GETs and denied 43; the run sent no write request. The block dropped only its 2 check datagrams, and the console log ends with `[Log end]`.

Run 14a covers the return to the hub after a mission, which online is a hub hot-join. The main menu shows briefly in between.

**2026-12-05, online capture 11 and blocked automated runs 15a to 16b (Linux).** Same desktop, darktide-devkit at `ad82416`, and at `5620ea1` for 16b, whose hub checks also open the inventory. Runs 15a and 15b used FullSolo at `b108de6` with dataset `local/data/4852984ad9cb` (`build/FullSoloOffline.zip` SHA-256 `1bf67752…`), and seeded their saves from run 14a and 15a. Both ran `--stop-at hub` with the created level 8 operative, 15a with `--buy-offer credits` and 15b with `--buy-offer armoury`. Capture 11 ran online to the main menu with the probe's capture mode, which now also reads the mastery and penance tracks (`evidence/2026-12-05-tower-capture11/`). Run 16a merged its game data into the base with `tools/resync.py game-data`, giving `local/data/4852984ad9cb+ca58c9ef33eb` (zip `67b788ad…`), seeded its save from 15b and ran `--stop-at hub`; 16b repeated it from 16a's save. Evidence: `evidence/2026-12-05-tower-run15a/` to `tower-run16b/`.

Observed:

- In 15a the hub served the created operative's personal credits store as 25 generated offers (`STORE credits generated level=8 offers=25`). The autopilot bought the first for 4705 credits; the save wrote, and the gear count rose by one. The credits vendor and the other facility views opened.
- In 15b the armoury listed 59 offers. The autopilot bought the first weapon unlocked at level 8, a shotgun, for 4280 credits, and the gear count rose by one again.
- Capture 11 holds 75 mastery and penance tracks with the account's state in each; 22 of the state requests answered 204 without a body. The merge replaced 41 game-data files, added 152 and kept 54 account and operative files.
- Run 16a loaded the save from 15b with the merged dataset and showed both purchases: the same wallet and gear count as at the end of 15b. The adapter served the penance track and its state at the main menu and in the hub. It denied the expedition track category, which no capture holds. No run sent a write beyond the two purchases.
- In 16b the inventory opened with the created operative and fetched the mastery tracks, the account's track state and the crafting costs; the adapter served them all. The inventory's mastery claim sent no request, and the console log holds the same 7 promise errors from denied requests as 16a's.
- 15a's block dropped 264 UDP datagrams of 1328 bytes, the Steam Datagram Relay pattern of run 7a-2, besides its 2 check datagrams; the other runs dropped only the check datagrams. All console logs end with `[Log end]`.

The store generator, the armoury rule and the prices are FullSolo's own and await the user's real run.

**2026-12-05, blocked automated runs 17a to 18c (Linux).** Same desktop and dataset as run 16 (`local/data/4852984ad9cb+ca58c9ef33eb`, zip `67b788ad…`), FullSolo at `db25892` (17a and 18a ran before its `--evidence-dir` change). darktide-devkit was at `ce0a136` for 17a and 18a, which added `--missions N`, and at `aa9f1a7` for 18b and 18c, which added the hang capture and checks `[Log end]` on the log's last line. Each run seeded its save from the one before, starting with 16b's, and used the created operative. 17a ran `--stop-at hub_mission --mission-end complete --after-end hub --missions 2 --duration 20`, 18a the same with `--missions 23`, 18b `--stop-at hub --buy-offer credits` and 18c `--stop-at hub --buy-offer armoury`. Evidence: `evidence/2026-12-05-tower-run17a/` to `tower-run18c/`.

Observed:

- 17a played two missions in one launch: each ended won after the forced completion (`REWARD won challenge=5`), the adapter took the game back to the hub through the main menu, and the autopilot started the next mission from the hub. The operative went from level 8 to 12.
- 18a played 23 missions in 28 minutes, all won, and the operative reached level 30 with the last one, after 27 wins in total since its creation. At level 30 the adapter served it with 30 talent points and no experience needed for a next level, as the captured level 30 operatives have.
- 18b served the level 30 generated store (`STORE credits generated level=30 offers=25`): 5 rarity 1, 3 rarity 2 and 15 rarity 3 weapons and 2 curios. The autopilot bought the first offer for 9405 credits.
- 18c bought a power sword from the armoury for 11600 credits, the level 30 price of its cost group.
- Each purchase wrote the save and raised the gear count by one. Every run dropped only the 2 check datagrams, and every console log ends with `[Log end]` as its last line.

These runs level a created operative from 1 to 30 offline, but every mission win was forced after 20 s in the mission and collected no materials.

**2026-12-05, blocked automated runs 19a to 19c (Linux).** Same desktop and dataset as runs 17 and 18, darktide-devkit at `aa9f1a7`. 19a ran FullSolo `c2a279c` (zip `67b788ad…`) with `--create-operative ogryn --stop-at hub --buy-offer armoury` on 18c's save. 19b and 19c ran FullSolo `cf3fd2f` (zip `d02a9649…`), which accepts the Arbites' companion name: 19b with `--create-operative adamant --stop-at hub --buy-offer credits` on 19a's save, 19c with `--stop-at hub_mission --mission-end complete --after-end hub --duration 20` on 19b's. Evidence: `evidence/2026-12-05-tower-run19a/` to `tower-run19c/`.

Observed:

- 19a created an Ogryn and entered the hub with it. The armoury offered 26 weapons at level 1, and the autopilot bought `ogryn_thumper_p1_m1` for 2240 credits. Opening the inventory fetched the new operative's progression, which the adapter answered with the 404 the client reads as no progression yet.
- 19b created an Arbites, and the save holds its companion with a name alone. The hub served its level 1 generated store (`STORE credits generated level=1 offers=25`), and the autopilot bought the first offer for 1785 credits.
- 19c loaded the Arbites after a cold boot, played the mission from the hub to a forced win and returned to the hub. The operative went from level 1 to 5. The console log does not show whether the companion spawned in the mission.
- All three runs dropped only the 2 check datagrams, and their console logs end with `[Log end]`.

With runs 12 to 19, operatives of the veteran, ogryn and Arbites archetypes have been created offline; zealot, psyker and Hive Scum creation has not run.

**2026-12-05, blocked automated runs 20a to 20c (Linux).** Same desktop and dataset as runs 17 to 19, darktide-devkit at `28c1e6b`, which added `--equip-bought`. All three runs used the Arbites with `--equip-bought --stop-at hub_mission --mission-end complete --after-end hub --duration 20`, each on the save of the run before: 20a with `--buy-offer armoury` on 19c's save and FullSolo `4595075` (zip `d02a9649…`), 20b with `--buy-offer armoury` and 20c with `--buy-offer credits` on FullSolo `ee143bf` (zip `7d48fd72…`). Evidence: `evidence/2026-12-05-tower-run20a/` to `tower-run20c/`.

Observed:

- In 20a the autopilot bought a power maul and shield from the armoury and equipped it in the primary slot; the adapter saved the equip. The game then fetched the operative with its inventory and progression details to rebuild its profile, the adapter denied that request, and the game logged `Error when fetching profile`. The mission started with the old primary weapon (`mission loadout ... mismatch`).
- At every mission start since 17a the inventory view, opened by the hub checks, had also equipped head gear into the created operative's empty head slot. The adapter denied that equip because the slot was not filled yet.
- `ee143bf` serves the fetch from the served operative list, gear and progression, and lets an item into any slot it fits.
- In 20b the autopilot bought a shotgun from the armoury and equipped it in the secondary slot. The adapter served both fetches and saved the head gear equip, and the mission spawned the operative with the shotgun (`mission loadout slot_secondary=content/items/weapons/player/ranged/shotgun_p1_m2`). The power maul equipped in 20a was still in the primary slot after the cold restart. The operative went from level 8 to 10.
- 20c bought the first offer of the level 10 generated store, a rarity 1 shotpistol and shield (`shotpistol_shield_p1_m1`) of item level 161, equipped it in the secondary slot, and the mission spawned the operative with it. No generated item of rarity 2 or above, with perks or blessings, has been equipped in a mission yet.
- 20a's block dropped 264 UDP datagrams of 1328 bytes besides its 2 check datagrams, the pattern of run 15a; 20b and 20c dropped only the check datagrams. All three console logs end with `[Log end]`.

Before `ee143bf`, an equip in the hub reached the next mission only after a cold restart.

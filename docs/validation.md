# Milestones and validation

## Current state

FullSolo contains documentation and one logging-only probe mod, `mods/FullSoloProbe`. No backend adapter, offline runtime or runtime test exists. No milestone below has passed.

## 1. Map the cold-boot dependencies

Trace Steam startup, DMF loading, account sign-in, profile hydration and entry into the local singleplayer session. For each required dependency, record its consumer, data shape, source revision and whether an available Lua hook can reach it before use.

Acceptance: identify a concrete path for a predefined character into one normal mission, or name the exact unresolved native requirement. Source inspection must not count as a successful boot.

DMF load timing has a static answer in [Mod load timing](architecture.md#mod-load-timing). The [dependency map](dependency-map.md) lists the Lua-visible backend boundaries from the title screen through a SoloPlay mission and back to the main menu. The probe below tests both with one logging-only run under normal online conditions.

### FullSoloProbe run

The probe observes and changes no game behavior. Its descriptor installs raw Lua hooks before DMF exists: state transitions, `StateTitle.on_enter`, `AccountService.signin` and every method of the backend client classes, data services, network-facing managers and native tables listed in `early.lua`. It logs method names, call counts, frame and state, redacted request paths (no host, query or ids) and result key names with value types. It never logs argument values or bodies.

Build and check on the workstation:

```sh
make check      # luajit parse + luacheck
make package    # build/FullSoloProbe.zip
```

On the test machine (on AirGPU, do steps 1, 2 and 6 over SSH following the Tailscale route in `../BetterBots/docs/dev/remote-validation.md`):

1. Extract `FullSoloProbe.zip` into the game's `mods/` directory. DML and DMF must already be installed and `bundle/bundle_database.data` patched (`tools\dtkit-patch.exe --patch .\bundle`; `toggle_darktide_mods.bat` prompts, so avoid it over SSH).
2. Make `FullSoloProbe` the first mod entry in `mods/mod_load_order.txt`, above SoloPlay and every other mod. DML skips `--` comment lines. Only the first-listed descriptor runs before `StateTitle.on_enter`, so this needs its own cold boot, separate from BetterBots' load-order runs.
3. Cold-launch normally with Steam and Fatshark services online. Continue past the title screen and wait for the main menu.
4. Start an ordinary mission through SoloPlay. In mission chat, enter `/fs_mark mission start`, then `/fs_items`, and wait for the `FullSoloProbe items:` echo (at most 120 s).
5. Finish the mission. Before leaving, enter `/fs_trace`. Take **Exit to main menu**, wait for the menu, then quit the game.
6. Copy the newest `%APPDATA%\Fatshark\Darktide\console_logs\console-*.log` into ignored `evidence/` and filter lines containing `[FullSoloProbe]`.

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

## 2. Complete one mission without Fatshark connectivity

Use a legally obtained installation and a separate test profile. Start with one existing normal mission and a predefined character/loadout; shops, crafting and local reward calculation are outside this milestone.

Acceptance criteria:

1. Fully quit and cold-launch the game with Fatshark-service connectivity blocked for the test environment. Steam stays online for this milestone as a scope choice: the boot-time Steam check runs at `StateTitle` entry, and only a first-listed mod's descriptor code could act earlier, which is untested. Record Steam's state for each run. Reaching this milestone must not depend on an online Fatshark login in the same process.
2. Load the predefined local character and enter the existing local singleplayer mission path. Record any pre-existing caches or exported data; a warm-cache run does not prove clean-install support.
3. Finish the mission and reach a stable end state. Capture connection attempts and confirm the run had no successful Fatshark-service connections or official account writes.

Hot reload and online startup followed by disconnecting do not satisfy these criteria. If the process makes blocked service calls, record them and any effect on completion; do not claim complete service decoupling.

## 3. Persist separate local state

After milestone 2 passes, implement the smallest local save needed to preserve a character and its loadout. Specify local progression rules before awarding rewards.

Acceptance: save local state, quit, relaunch under the same offline conditions and observe the expected state. Verify that loading and saving cannot write to official endpoints or official account storage. Document save location and recovery behavior before testing destructive changes.

## Later work

A Steam-offline cold boot, a local hub, equipment acquisition, crafting and additional mission modes require separate acceptance criteria after the mission and save paths work. Do not implement their APIs as fake-success placeholders during startup research.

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

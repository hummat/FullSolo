# Milestones and validation

## Current state

FullSolo contains documentation only. No FullSolo executable, mod, backend adapter or runtime test exists. No milestone below has passed.

## 1. Map the cold-boot dependencies

Trace Steam startup, DMF loading, account sign-in, profile hydration and entry into the local singleplayer session. For each required dependency, record its consumer, data shape, source revision and whether an available Lua hook can reach it before use.

Acceptance: identify a concrete path for a predefined character into one normal mission, or name the exact unresolved native requirement. Source inspection must not count as a successful boot.

DMF load timing has a static answer in [Mod load timing](architecture.md#mod-load-timing). Next development tasks: confirm it with one logging-only run under normal online conditions, logging mod-manager construction, the first descriptor evaluation, the first mod `run`, `StateTitle` entry and `AccountService.signin`, with no credentials in the logs; count `type = "item"` rows in the retail `Metadata` database with a read-only query (see [Item definitions](architecture.md#item-definitions)); and trace every backend boundary between title-screen continue and mission completion, covering both interface instances, manager-level requests, native authentication and Immaterium (see [Substitution layers](architecture.md#substitution-layers)).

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

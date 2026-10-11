# Milestones and validation

## Current state

FullSolo contains documentation only. No FullSolo executable, mod, backend adapter or runtime test exists. No milestone below has passed.

## 1. Map the cold-boot dependencies

Trace Steam startup, DMF loading, account sign-in, profile hydration and entry into the local singleplayer session. For each required dependency, record its consumer, data shape, source revision and whether an available Lua hook can reach it before use.

Acceptance: identify a concrete path for a predefined character into one normal mission, or name the exact unresolved native requirement. Source inspection must not count as a successful boot.

Next development task: establish DMF's earliest load point relative to `StateTitle._check_start_requirements` and `AccountService.signin`. Then inspect whether the shipped master-item data suffices for one selected character/loadout.

## 2. Complete one mission without Fatshark connectivity

Use a legally obtained installation and a separate test profile. Start with one existing normal mission and a predefined character/loadout; shops, crafting and local reward calculation are outside this milestone.

Acceptance criteria:

1. Fully quit and cold-launch the game with Fatshark-service connectivity blocked for the test environment. Record Steam's online/offline state separately. Reaching this milestone must not depend on an online login in the same process.
2. Load the predefined local character and enter the existing local singleplayer mission path. Record any pre-existing caches or exported data; a warm-cache run does not prove clean-install support.
3. Finish the mission and reach a stable end state. Capture connection attempts and confirm the run had no successful Fatshark-service connections or official account writes.

Hot reload and online startup followed by disconnecting do not satisfy these criteria. If the process makes blocked service calls, record them and any effect on completion; do not claim complete service decoupling.

## 3. Persist separate local state

After milestone 2 passes, implement the smallest local save needed to preserve a character and its loadout. Specify local progression rules before awarding rewards.

Acceptance: save local state, quit, relaunch under the same offline conditions and observe the expected state. Verify that loading and saving cannot write to official endpoints or official account storage. Document save location and recovery behavior before testing destructive changes.

## Later work

A local hub, equipment acquisition, crafting and additional mission modes require separate acceptance criteria after the mission and save paths work. Do not implement their APIs as fake-success placeholders during startup research.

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

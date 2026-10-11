# FullSolo

FullSolo investigates a fully offline, locally hosted Darktide game loop for game preservation. The first development target is a cold launch into one existing mission using local character and item data, without contacting Fatshark services.

The repository starts with source research and a validation plan. There is no FullSolo game implementation yet, and offline startup has not been demonstrated. SoloPlay supplies an existing local mission path; it still does not establish an offline cold boot or persistent local progression.

## Scope

Start with startup dependencies and a single predefined character/loadout. After a successful offline mission, investigate separate local saves and progression. Hub services, shops and crafting come later, when the mission path works.

FullSolo is independent of [BetterBots](https://github.com/hummat/BetterBots). Keep its development and deployment separate; BetterBots is an optional bot-behavior mod, not an offline backend.

Use a legally obtained game installation. Keep local state separate from official account data, and do not submit local rewards, currency, equipment or achievements to official services. This project does not authorize entitlement bypass, premium-content unlocking or redistribution of game files.

## Development starting point

- [Architecture and source evidence](docs/architecture.md): verified Lua boundaries, startup dependencies and unresolved questions.
- [Milestones and validation](docs/validation.md): acceptance criteria and evidence required before claiming offline support.
- [Agent instructions](AGENTS.md): scope, source discipline and safety requirements.

For the sibling checkout layout, use `~/git/FullSolo` and `~/git/Darktide-Source-Code`. The mod-tooling references live next to them: `~/git/Darktide-Mod-Loader`, `~/git/Darktide-Mod-Framework`, `~/git/darktide-mods` (SoloPlay) and `~/git/dtkit-patch`; `~/git/BetterBots` is optional. The [decompiled Lua repository](https://github.com/Aussiemon/Darktide-Source-Code) is the initial mechanics reference; record its commit for each investigation.

Read the architecture notes before installing tools or writing an adapter. Trace a specific missing dependency first. REA/Ghidra is an option for native boundaries that the Lua cannot explain, not a prerequisite for this repository.

## Policy and distribution

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) permits community modding within restrictions and provides no official technical support. Its [EULA](https://store.steampowered.com/eula/1361210_eula_0) separately restricts reverse engineering, service emulation and communication redirection, subject to applicable law. An isolated offline save does not establish permission for an offline conversion.

No project license has been selected. Do not assume that upstream tooling licenses cover FullSolo, Darktide code or game assets.

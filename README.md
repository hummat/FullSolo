# FullSolo

FullSolo investigates a fully offline, locally hosted Darktide game loop for game preservation. The first development target is a cold launch into one existing mission using local character and item data, without contacting Fatshark services.

The repository holds source research, a validation plan, a probe mod (`mods/FullSoloProbe`) that logs backend calls and captures raw responses to a local file, and an offline adapter (`mods/FullSoloOffline`) that answers captured requests from a local copy and keeps a local save. Under a network block on a Linux desktop, automated runs cold-boot the game to the main menu with any captured operative, start SoloPlay missions, credit a local mission reward, buy pre-rolled vendor offers and start the Mourningstar locally with its facilities unlocked. The save keeps the selection, purchases and rewards across cold restarts. A player's blocked session ended a mission through its own level flow; the automated runs still end each mission with a forced completion ([docs/validation.md](docs/validation.md#current-state)). Rewards follow FullSolo's own amounts; Fatshark's server formula is unknown.

## Goal and scope

While Fatshark's services run, SoloPlay and BetterBots already provide solo missions with capable bots, but without rewards. FullSolo adds two things: independence from those services, so the game keeps working through outages and after a shutdown, and persistent local progression (experience, materials and loadout changes) kept in a separate local save. Co-op with friends without Fatshark's matchmaking is a later goal; Realms Server is the first prior art to study ([architecture notes](docs/architecture.md#prior-art)).

Work starts with startup dependencies and one character imported from the player's own online data. Local saves and progression follow once an offline mission passes. Hub services, shops and crafting come after that.

Progress earned locally stays local. Moving it to the official account would mean submitting rewards that Fatshark's servers never granted, which the rules below exclude and which would put that account at risk.

FullSolo is independent of [BetterBots](https://github.com/hummat/BetterBots). Keep its development and deployment separate; BetterBots is an optional bot-behavior mod, not an offline backend.

Use a legally obtained game installation. Keep local state separate from official account data, and do not submit local rewards, currency, equipment or achievements to official services. This project does not authorize entitlement bypass, premium-content unlocking or redistribution of game files.

## Development starting point

- [Architecture and source evidence](docs/architecture.md): verified Lua boundaries, startup dependencies and unresolved questions.
- [Dependency map](docs/dependency-map.md): static backend boundaries from the title screen through a SoloPlay mission.
- [Milestones and validation](docs/validation.md): acceptance criteria and evidence required before claiming offline support.
- [Agent instructions](AGENTS.md): scope, source discipline and safety requirements.

For the sibling checkout layout, use `~/git/FullSolo` and `~/git/Darktide-Source-Code`. The mod-tooling references live next to them: `~/git/Darktide-Mod-Loader`, `~/git/Darktide-Mod-Framework`, `~/git/darktide-mods` (SoloPlay) and `~/git/dtkit-patch`; `~/git/BetterBots` is optional. The [decompiled Lua repository](https://github.com/Aussiemon/Darktide-Source-Code) is the initial mechanics reference; record its commit for each investigation.

Read the architecture notes before installing tools or writing an adapter. Trace a specific missing dependency first. REA/Ghidra is an option for native boundaries that the Lua cannot explain, not a prerequisite for this repository.

## Policy and distribution

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) permits community modding provided mods do not affect unmodded players, game-service stability or premium content, and it provides no official technical support. It says nothing about emulation. The [EULA](https://store.steampowered.com/eula/1361210_eula_0) separately prohibits programs that "intercept, emulate, or redirect" communication with Fatshark's services, server mirroring and emulation, and reverse engineering "except as otherwise permitted by applicable local law". In the EU, Articles 5(3) and 6 of [Directive 2009/24/EC](https://eur-lex.europa.eu/legal-content/EN/TXT/?uri=CELEX%3A32009L0024) (UrhG §69d and §69e in Germany) allow a licensee to study a running program and to decompile it where that is indispensable for interoperability, and Article 8 voids contract terms that contradict them. Whether replacing a backend counts as interoperability is unsettled. The US [§1201 preservation exemption](https://www.law.cornell.edu/cfr/text/37/201.40) applies only once server support has ended. An isolated offline save does not establish permission for an offline conversion.

No project license has been selected. Do not assume that upstream tooling licenses cover FullSolo, Darktide code or game assets.

# Development

- [Architecture and source evidence](architecture.md): verified Lua boundaries, startup dependencies and unresolved questions.
- [Dependency map](dependency-map.md): static backend boundaries from the title screen through a SoloPlay mission.
- [Milestones and validation](validation.md): acceptance criteria, the automated run tools and the evidence behind each claim.
- [Agent instructions](../AGENTS.md): scope, source discipline and safety requirements.

## Scope

While Fatshark's services run, SoloPlay and BetterBots already provide solo missions with capable bots, but without rewards. FullSolo adds two things: independence from those services, so the game keeps working through outages and after a shutdown, and persistent local progression kept in a separate local save. Co-op with friends without Fatshark's matchmaking is a later goal; Realms Server is the first prior art to study ([architecture notes](architecture.md#prior-art)).

Progress earned locally stays local. Moving it to the official account would mean submitting rewards that Fatshark's servers never granted, which would put that account at risk. FullSolo is independent of [BetterBots](https://github.com/hummat/BetterBots), an optional bot-behavior mod rather than an offline backend.

## Checks

`make check` parses and lints the mods, checks the shell tools, runs the Lua and Python tests and ends with `make engine-check`. It expects the BetterBots checkout next to FullSolo for luacheck (`make check LUACHECK=luacheck` uses the one on your PATH) and the decompiled source in `../Darktide-Source-Code` (`DARKTIDE_SOURCE` overrides it). The automated blocked runs (`tools/fullsolo-run.sh`) need Linux, the root-installed network block and [darktide-devkit](https://github.com/hummat/darktide-devkit) next to FullSolo.

`make engine-check` tests FullSolo against that source. `tools/engine_check.py` checks that the game members the mods replace or hook and the game modules the mods and tests load still exist, and that the backend requests the game's client code builds still match `tests/backend_requests.txt`, the inventory the router was last checked against at the source revision pinned in `darktide-source.json`. `tests/offline_clients.lua` sends requests through the game's own backend clients to the router and checks what the clients read back. After you have checked the router against a changed request, `python3 tools/engine_check.py --update` records the new inventory and moves the pin to the source revision it passed on.

GitHub Actions runs `make check` on each push and pull request against the source revision in `darktide-source.json`. Every hour it runs `make engine-check` against the newest [decompiled source](https://github.com/Aussiemon/Darktide-Source-Code). When that fails, it opens an `engine-drift` issue that mentions the repository owner, or comments on the open one, once per new source version, and the issue closes itself when the check passes again. A patch reaches this check only after the decompiled repository has published it, and GitHub disables the scheduled run after 60 days without repository activity; re-enable it on the Actions tab. The steps after a game update that apply to all of the Darktide repositories are in [darktide-devkit's game update notes](https://github.com/hummat/darktide-devkit/blob/main/docs/game-updates.md).

The sibling checkout layout is `~/git/FullSolo` next to `~/git/Darktide-Source-Code`. The mod-tooling references live next to them: `~/git/Darktide-Mod-Loader`, `~/git/Darktide-Mod-Framework`, `~/git/darktide-mods` (SoloPlay) and `~/git/dtkit-patch`; `~/git/BetterBots` only supplies the default luacheck. The [decompiled Lua repository](https://github.com/Aussiemon/Darktide-Source-Code) is the mechanics reference; record its commit for each investigation.

## Releases

`make package-windows` builds `build/FullSolo-<version>-windows.zip` from the committed files at `HEAD`, with the Windows embeddable Python from python.org (its SHA-256 is pinned in `tools/package_windows.py` and checked on every build) and the two launchers. `PACKAGE_WINDOWS_ARGS=--worktree` packages uncommitted edits of tracked files for a test build. Our own tests ran the launchers only under Wine; one player has reported that v0.3.0 works on Windows ([#28](https://github.com/hummat/FullSolo/issues/28)).

The Nexus Mods upload is manual. Upload the Windows zip from the GitHub release as the main file and add the version as `X.Y.Z` without the `v`, with one short change per changelog row. The summary (at most 350 characters) describes the mod as a whole and stays the same between releases; the file description (at most 255 characters) says how to install this version. The page description is [`nexus-description.bbcode`](nexus-description.bbcode); update it when a release changes what works or the known limits, and commit it before pasting.

## Policy and distribution

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) permits community modding provided mods do not affect unmodded players, game-service stability or premium content, and it provides no official technical support. It says nothing about emulation. The [EULA](https://store.steampowered.com/eula/1361210_eula_0) separately prohibits programs that "intercept, emulate, or redirect" communication with Fatshark's services, server mirroring and emulation, and reverse engineering "except as otherwise permitted by applicable local law". In the EU, Articles 5(3) and 6 of [Directive 2009/24/EC](https://eur-lex.europa.eu/legal-content/EN/TXT/?uri=CELEX%3A32009L0024) (UrhG §69d and §69e in Germany) allow a licensee to study a running program and to decompile it where that is indispensable for interoperability, and Article 8 voids contract terms that contradict them. Whether replacing a backend counts as interoperability is unsettled. The US [§1201 preservation exemption](https://www.law.cornell.edu/cfr/text/37/201.40) applies only once server support has ended. An isolated offline save does not establish permission for an offline conversion.

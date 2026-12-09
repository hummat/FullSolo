# FullSolo

FullSolo lets you play Warhammer 40,000: Darktide without Fatshark's servers. It copies your account once from an online start, answers the game's backend requests from that copy, and keeps your offline progress in a local save. Missions run through [SoloPlay](https://www.nexusmods.com/warhammer40kdarktide/mods/176) with bots, and the Mourningstar with its vendors and Hadron works offline.

FullSolo is early work. Every offline run so far was on Linux (Steam with Proton). Native Windows uses the same game files and mods but has not been tried yet. If you play on Windows, please report what worked and what didn't as an [issue](https://github.com/hummat/FullSolo/issues), with the log lines described under [Troubleshooting](#troubleshooting).

## What works

Automated runs under a network block and one played session have shown:

- a start to the main menu with your operatives, and new operatives of all six archetypes (the prologue is skipped);
- the Mourningstar with the facilities you had unlocked online;
- SoloPlay missions that pay experience, credits, materials and sometimes a weapon, with levels up to 30 and weapon mastery;
- the credits store, the armoury, the marks store's pre-rolled offers and crafting at Hadron;
- Melk's contract tasks for won missions and collected materials;
- penance progress and penance claims.

Only `cm_archives` has been played offline so far. Rewards follow FullSolo's own amounts, since Fatshark's formulas are not public.

Still missing: Steam has to be online ([#13](https://github.com/hummat/FullSolo/issues/13)), the mission board stays closed and missions start through SoloPlay ([#12](https://github.com/hummat/FullSolo/issues/12)), the cosmetics vendor sells nothing ([#14](https://github.com/hummat/FullSolo/issues/14)) and neither does the Commissary, and there is no co-op ([#15](https://github.com/hummat/FullSolo/issues/15)). Contracts have no tasks for kills or other statistics, and no run has completed a whole contract yet ([#9](https://github.com/hummat/FullSolo/issues/9)). The game sometimes hangs when it quits ([#10](https://github.com/hummat/FullSolo/issues/10)). It has saved by then, so end the process (in the Task Manager on Windows).

## Requirements

- Darktide on Steam, on Windows or on Linux with Proton.
- [Darktide Mod Loader](https://www.nexusmods.com/warhammer40kdarktide/mods/19) and [Darktide Mod Framework](https://www.nexusmods.com/warhammer40kdarktide/mods/8), with mods switched on.
- [SoloPlay](https://www.nexusmods.com/warhammer40kdarktide/mods/176).
- Python 3.11 or newer. On Windows, install it from [python.org](https://www.python.org/downloads/).

## Install

Download the latest release from the [releases page](https://github.com/hummat/FullSolo/releases) and unpack it somewhere permanent, such as your Documents folder. FullSolo keeps your offline data in its `local/` folder, so don't delete it after installing.

Open a terminal in the unpacked folder (on Windows, right-click the folder and choose "Open in Terminal"). The commands below use `python`; on Windows, `py` works as well. The tool finds Darktide in your Steam libraries. If it can't, add `--game "<Darktide folder>"` to each command.

## First offline start

1. Run `python tools/fullsolo.py capture`. It installs the FullSoloProbe mod. Start Darktide from Steam as usual, online, and wait a few seconds once the operative selection has loaded, so the probe can read your weapon mastery and penances. Then quit through the game's menu. The probe writes your account data to a capture file in `mods/FullSoloProbe`.
2. Run `python tools/fullsolo.py build`. It turns the newest capture into offline data and installs the FullSoloOffline mod with it.
3. Run `python tools/fullsolo.py offline`. It lists FullSoloOffline first in `mods/mod_load_order.txt`, adds SoloPlay and creates your local save in `mods/FullSoloSave`.
4. Start Darktide from Steam. Steam itself has to be online; FullSolo answers the game's requests to Fatshark's servers.

Your other mods stay in the load order. The played session ran with 29 other mods, BetterBots among them, and none of them logged an error. Any other mod is untested offline.

## Back to online play

`python tools/fullsolo.py online` removes FullSolo's mods from the load order, and the next start is a normal online start. Your local save stays, and `offline` picks it up again. Online and offline progress stay apart: offline rewards never reach your Fatshark account, and online progress you make later does not reach the save.

## After a game update or more online play

Run `capture`, start the game online once more, then run `build`. Until then an offline start after a game update ends at a sign-in error, because FullSolo answers the game's version check only for the version it captured. If you have a local save, `build` takes the game data (the item catalogue, store offers, crafting costs, settings and level curves) from the new capture and keeps your offline operatives and progress. `build --new-save` starts over from the new capture with your current online operatives instead, and moves the old save to a dated folder next to it. FullSolo has no rule yet for an item that a game update removes or renames, so offline gear holding such an item is untested after that update ([#4](https://github.com/hummat/FullSolo/issues/4)).

For a new FullSolo release, unpack it and run `build` from the new folder. It reinstalls the mods and keeps the installed data and your save.

## Your data

The capture file, FullSolo's `local/` folder and `mods/FullSoloOffline/data` hold your account data, operatives and items. The probe removes login tokens before writing anything, but keep these files to yourself and don't share a FullSoloOffline folder built from them.

To back up the save, copy `mods/FullSoloSave` while the game is closed. To uninstall, run `online`, then delete `mods/FullSoloOffline`, `mods/FullSoloProbe` and, if you no longer want the save, `mods/FullSoloSave`.

## Blocking the game's network

FullSolo never sends offline progress to Fatshark. To make sure the game process reaches no server at all, block it in the firewall. On Windows, open a terminal as administrator, change to the FullSolo folder, run `powershell -ExecutionPolicy Bypass -File tools\darktide-firewall.ps1 -Action Block`, and run the same command with `-Action Unblock` to undo it. `-ExecutionPolicy Bypass` lets this one downloaded script run without changing the system's policy. If Darktide is not in Steam's default library, add `-GameDir "<Darktide folder>"`. The script leaves Steam alone, and so far it has only run with the probe, not with FullSoloOffline. On Linux, `tools/darktide-netblock.sh` blocks the game in its own systemd slice ([Linux workstation block](docs/validation.md#linux-workstation-block)).

## Troubleshooting

The game writes its log to `%APPDATA%\Fatshark\Darktide\console_logs` on Windows. On Linux it sits inside the Proton prefix, under `steamapps/compatdata/1361210/pfx/drive_c/users/steamuser/AppData/Roaming/Fatshark/Darktide/console_logs`. Lines starting with `[FullSoloOffline]` show what the adapter answered, denied or refused. When you open an issue, include those lines, with ids and names removed.

## Goal and scope

While Fatshark's services run, SoloPlay and BetterBots already provide solo missions with capable bots, but without rewards. FullSolo adds two things: independence from those services, so the game keeps working through outages and after a shutdown, and persistent local progression kept in a separate local save. Co-op with friends without Fatshark's matchmaking is a later goal; Realms Server is the first prior art to study ([architecture notes](docs/architecture.md#prior-art)).

Progress earned locally stays local. Moving it to the official account would mean submitting rewards that Fatshark's servers never granted, which would put that account at risk.

FullSolo is independent of [BetterBots](https://github.com/hummat/BetterBots), an optional bot-behavior mod rather than an offline backend.

Use a legally obtained game installation. FullSolo does not unlock premium content or entitlements, and it ships no game files or Fatshark data.

## Development

- [Architecture and source evidence](docs/architecture.md): verified Lua boundaries, startup dependencies and unresolved questions.
- [Dependency map](docs/dependency-map.md): static backend boundaries from the title screen through a SoloPlay mission.
- [Milestones and validation](docs/validation.md): acceptance criteria, the automated run tools and the evidence behind each claim.
- [Agent instructions](AGENTS.md): scope, source discipline and safety requirements.

`make check` parses and lints the mods, checks the shell tools, runs the Lua and Python tests and ends with `make engine-check`. It expects the BetterBots checkout next to FullSolo for luacheck (`make check LUACHECK=luacheck` uses the one on your PATH) and the decompiled source in `../Darktide-Source-Code` (`DARKTIDE_SOURCE` overrides it). The automated blocked runs (`tools/fullsolo-run.sh`) need Linux, the root-installed network block and [darktide-devkit](https://github.com/hummat/darktide-devkit) next to FullSolo.

`make engine-check` tests FullSolo against that source. `tools/engine_check.py` checks that the game members the mods replace or hook and the game modules the mods and tests load still exist, and that the backend requests the game's client code builds still match `tests/backend_requests.txt`, the inventory the router was last checked against. `tests/offline_clients.lua` sends requests through the game's own backend clients to the router and checks what the clients read back. After you have checked the router against a changed request, `python3 tools/engine_check.py --update` records the new inventory and source revision.

GitHub Actions runs `make check` on each push and pull request against the source revision in `tests/backend_requests.txt`. Once a day it runs `make engine-check` against the newest [decompiled source](https://github.com/Aussiemon/Darktide-Source-Code). When that fails, it opens an `engine-drift` issue that mentions the repository owner, or comments on the open one, once per new source version, and the issue closes itself when the check passes again. A patch reaches this check only after the decompiled repository has published it, and GitHub disables the daily run after 60 days without repository activity; re-enable it on the Actions tab.

The sibling checkout layout is `~/git/FullSolo` next to `~/git/Darktide-Source-Code`. The mod-tooling references live next to them: `~/git/Darktide-Mod-Loader`, `~/git/Darktide-Mod-Framework`, `~/git/darktide-mods` (SoloPlay) and `~/git/dtkit-patch`; `~/git/BetterBots` only supplies the default luacheck. The [decompiled Lua repository](https://github.com/Aussiemon/Darktide-Source-Code) is the mechanics reference; record its commit for each investigation.

## Policy and distribution

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) permits community modding provided mods do not affect unmodded players, game-service stability or premium content, and it provides no official technical support. It says nothing about emulation. The [EULA](https://store.steampowered.com/eula/1361210_eula_0) separately prohibits programs that "intercept, emulate, or redirect" communication with Fatshark's services, server mirroring and emulation, and reverse engineering "except as otherwise permitted by applicable local law". In the EU, Articles 5(3) and 6 of [Directive 2009/24/EC](https://eur-lex.europa.eu/legal-content/EN/TXT/?uri=CELEX%3A32009L0024) (UrhG §69d and §69e in Germany) allow a licensee to study a running program and to decompile it where that is indispensable for interoperability, and Article 8 voids contract terms that contradict them. Whether replacing a backend counts as interoperability is unsettled. The US [§1201 preservation exemption](https://www.law.cornell.edu/cfr/text/37/201.40) applies only once server support has ended. An isolated offline save does not establish permission for an offline conversion. Use FullSolo at your own risk.

## License

FullSolo's own code and documentation are under the [MIT license](LICENSE). It does not cover Darktide, its code, assets or data, or the mods FullSolo builds on.

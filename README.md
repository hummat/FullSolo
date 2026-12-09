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
- On Linux, Python 3.11 or newer. The Windows download brings its own Python.

## Install

Download the latest release from the [releases page](https://github.com/hummat/FullSolo/releases) and unpack it somewhere permanent, such as your Documents folder. FullSolo keeps your offline data in its `local/` folder, so don't delete it after installing.

On Windows, take `FullSolo-<version>-windows.zip`. It contains Python from python.org and two launchers, `Play online.bat` and `Play offline.bat`, so there is nothing else to install. Double-click a launcher to run it; its window stays open until you press a key, so you can read what it did.

On Linux, open a terminal in the unpacked folder. The launchers' Linux equivalents are `python3 tools/fullsolo.py online` and `python3 tools/fullsolo.py offline`.

Both find Darktide in your Steam libraries. If they can't, the window says so: add `--game "<Darktide folder>"` to the command, or on Windows run the launcher from a terminal in the FullSolo folder with that option, such as `& ".\Play online.bat" --game "D:\Games\Warhammer 40,000 DARKTIDE"`.

## First offline start

1. Run `Play online.bat` (Linux: `online`). Since no offline data is installed yet, it installs the FullSoloProbe mod and lists it first in `mods/mod_load_order.txt`.
2. Start Darktide from Steam as usual, online, and wait a few seconds once the operative selection has loaded, so the probe can read your weapon mastery and penances. Then quit through the game's menu. The probe writes your account data to a capture file in `mods/FullSoloProbe`.
3. Run `Play offline.bat` (Linux: `offline`). It turns that capture into offline data, installs the FullSoloOffline mod with it, lists FullSoloOffline and SoloPlay first in the load order and creates your local save in `mods/FullSoloSave`.
4. Start Darktide from Steam. Steam itself has to be online; FullSolo answers the game's requests to Fatshark's servers.

If the game closed before the operative selection had loaded, the capture is incomplete and `offline` says so. Run `online` again and repeat step 2.

Your other mods stay in the load order. The played session ran with 29 other mods, BetterBots among them, and none of them logged an error. Any other mod is untested offline.

## Back to online play

`Play online.bat` (Linux: `online`) removes FullSolo's mods from the load order, and the next start is a normal online start without the probe. Your local save stays, and `offline` picks it up again. Online and offline progress stay apart: offline rewards never reach your Fatshark account, and online progress you make later does not reach the save.

## After a game update

An offline start after a game update ends at a sign-in error, because FullSolo answers the game's version check only for the version it captured. So after an update, run `online` once before you play offline. It reads the game's Steam build, and when that differs from the build your offline data came from, it loads the probe again. Start the game online as in step 2, quit through the menu, then run `offline`. If you have a local save, `offline` takes the game data (the item catalogue, store offers, crafting costs, settings and level curves) from the new capture and keeps your offline operatives and progress. FullSolo has no rule yet for an item that a game update removes or renames, so offline gear holding such an item is untested after that update ([#4](https://github.com/hummat/FullSolo/issues/4)).

To start over with your current online operatives instead, run `python3 tools/fullsolo.py build --new-save` after the capture (on Windows, `.\python\python.exe tools\fullsolo.py build --new-save` in a terminal in the FullSolo folder), then `offline`. It moves the old save to a dated folder next to it.

For a new FullSolo release, unpack it and run `offline` from the new folder. It reinstalls the mods and keeps the installed data and your save. Offline data from FullSolo 0.1.0-alpha does not record its game build, so the first `online` after that upgrade loads the probe once more.

## Your data

The capture file, FullSolo's `local/` folder and `mods/FullSoloOffline/data` hold your account data, operatives and items. The probe removes login tokens before writing anything, but keep these files to yourself and don't share a FullSoloOffline folder built from them.

To back up the save, copy `mods/FullSoloSave` while the game is closed. To uninstall, remove the FullSoloOffline and FullSoloProbe lines from `mods/mod_load_order.txt`, then delete `mods/FullSoloOffline`, `mods/FullSoloProbe` and, if you no longer want the save, `mods/FullSoloSave`.

## Blocking the game's network

FullSolo never sends offline progress to Fatshark. To make sure the game process reaches no server at all, block it in the firewall. On Windows, open a terminal as administrator, change to the FullSolo folder, run `powershell -ExecutionPolicy Bypass -File tools\darktide-firewall.ps1 -Action Block`, and run the same command with `-Action Unblock` to undo it. `-ExecutionPolicy Bypass` lets this one downloaded script run without changing the system's policy. If Darktide is not in Steam's default library, add `-GameDir "<Darktide folder>"`. The script leaves Steam alone, and so far it has only run with the probe, not with FullSoloOffline. On Linux, `tools/darktide-netblock.sh` blocks the game in its own systemd slice ([Linux workstation block](docs/validation.md#linux-workstation-block)).

## Troubleshooting

While FullSolo runs offline, it shows short notices in the game: after sign-in, when it saves a purchase, crafting, a new operative or a mission reward, and when something fails. If the title screen shows a sign-in error, the FullSolo notice beside it says what to do. The game writes its log to `%APPDATA%\Fatshark\Darktide\console_logs` on Windows. On Linux it sits inside the Proton prefix, under `steamapps/compatdata/1361210/pfx/drive_c/users/steamuser/AppData/Roaming/Fatshark/Darktide/console_logs`. Lines starting with `[FullSoloOffline]` show what the adapter answered, denied or refused. When you open an issue, include those lines, with ids and names removed.

## Goal and scope

While Fatshark's services run, SoloPlay and BetterBots already provide solo missions with capable bots, but without rewards. FullSolo adds two things: independence from those services, so the game keeps working through outages and after a shutdown, and persistent local progression kept in a separate local save. Co-op with friends without Fatshark's matchmaking is a later goal; Realms Server is the first prior art to study ([architecture notes](docs/architecture.md#prior-art)).

Progress earned locally stays local. Moving it to the official account would mean submitting rewards that Fatshark's servers never granted, which would put that account at risk.

FullSolo is independent of [BetterBots](https://github.com/hummat/BetterBots), an optional bot-behavior mod rather than an offline backend.

Use a legally obtained game installation. FullSolo does not unlock premium content or entitlements, and it ships no game files or account data. Its store prices and mission rewards follow FullSolo's own rules, fitted to the prices and rewards seen in captures.

## Development

- [Architecture and source evidence](docs/architecture.md): verified Lua boundaries, startup dependencies and unresolved questions.
- [Dependency map](docs/dependency-map.md): static backend boundaries from the title screen through a SoloPlay mission.
- [Milestones and validation](docs/validation.md): acceptance criteria, the automated run tools and the evidence behind each claim.
- [Agent instructions](AGENTS.md): scope, source discipline and safety requirements.

`make check` parses and lints the mods, checks the shell tools, runs the Lua and Python tests and ends with `make engine-check`. It expects the BetterBots checkout next to FullSolo for luacheck (`make check LUACHECK=luacheck` uses the one on your PATH) and the decompiled source in `../Darktide-Source-Code` (`DARKTIDE_SOURCE` overrides it). The automated blocked runs (`tools/fullsolo-run.sh`) need Linux, the root-installed network block and [darktide-devkit](https://github.com/hummat/darktide-devkit) next to FullSolo.

`make package-windows` builds `build/FullSolo-<version>-windows.zip` from the committed files at `HEAD`, with the Windows embeddable Python from python.org (its SHA-256 is pinned in `tools/package_windows.py` and checked on every build) and the two launchers. `PACKAGE_WINDOWS_ARGS=--worktree` packages uncommitted edits of tracked files for a test build. So far the launchers have run under Wine, not on Windows.

`make engine-check` tests FullSolo against that source. `tools/engine_check.py` checks that the game members the mods replace or hook and the game modules the mods and tests load still exist, and that the backend requests the game's client code builds still match `tests/backend_requests.txt`, the inventory the router was last checked against. `tests/offline_clients.lua` sends requests through the game's own backend clients to the router and checks what the clients read back. After you have checked the router against a changed request, `python3 tools/engine_check.py --update` records the new inventory and source revision.

GitHub Actions runs `make check` on each push and pull request against the source revision in `tests/backend_requests.txt`. Once a day it runs `make engine-check` against the newest [decompiled source](https://github.com/Aussiemon/Darktide-Source-Code). When that fails, it opens an `engine-drift` issue that mentions the repository owner, or comments on the open one, once per new source version, and the issue closes itself when the check passes again. A patch reaches this check only after the decompiled repository has published it, and GitHub disables the daily run after 60 days without repository activity; re-enable it on the Actions tab.

The Nexus Mods upload is manual. Upload the Windows zip from the GitHub release as the main file and add the version as `X.Y.Z` without the `v`, with one short change per changelog row. The summary (at most 350 characters) describes the mod as a whole and stays the same between releases; the file description (at most 255 characters) says how to install this version. The page description is [`docs/nexus-description.bbcode`](docs/nexus-description.bbcode); update it when a release changes what works or the known limits, and commit it before pasting.

The sibling checkout layout is `~/git/FullSolo` next to `~/git/Darktide-Source-Code`. The mod-tooling references live next to them: `~/git/Darktide-Mod-Loader`, `~/git/Darktide-Mod-Framework`, `~/git/darktide-mods` (SoloPlay) and `~/git/dtkit-patch`; `~/git/BetterBots` only supplies the default luacheck. The [decompiled Lua repository](https://github.com/Aussiemon/Darktide-Source-Code) is the mechanics reference; record its commit for each investigation.

## Policy and distribution

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) permits community modding provided mods do not affect unmodded players, game-service stability or premium content, and it provides no official technical support. It says nothing about emulation. The [EULA](https://store.steampowered.com/eula/1361210_eula_0) separately prohibits programs that "intercept, emulate, or redirect" communication with Fatshark's services, server mirroring and emulation, and reverse engineering "except as otherwise permitted by applicable local law". In the EU, Articles 5(3) and 6 of [Directive 2009/24/EC](https://eur-lex.europa.eu/legal-content/EN/TXT/?uri=CELEX%3A32009L0024) (UrhG §69d and §69e in Germany) allow a licensee to study a running program and to decompile it where that is indispensable for interoperability, and Article 8 voids contract terms that contradict them. Whether replacing a backend counts as interoperability is unsettled. The US [§1201 preservation exemption](https://www.law.cornell.edu/cfr/text/37/201.40) applies only once server support has ended. An isolated offline save does not establish permission for an offline conversion. Use FullSolo at your own risk.

## License

FullSolo's own code and documentation are under the [MIT license](LICENSE). It does not cover Darktide, its code, assets or data, or the mods FullSolo builds on.

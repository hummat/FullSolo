# FullSolo

FullSolo adds progression to [Darktide](https://store.steampowered.com/app/1361210/)'s solo missions. [Solo Play](https://www.nexusmods.com/warhammer40kdarktide/mods/176) already lets you play any mission alone with bots, but those missions pay nothing: your operative earns no experience, credits or loot. With FullSolo they pay experience, credits, materials and sometimes a weapon, your operatives level up to 30, and you spend what they earn at the Mourningstar's vendors and at Hadron.

FullSolo can't send that progress to your [Fatshark](https://www.fatsharkgames.com/) account: Fatshark's servers never granted those rewards, and submitting them would put the account at risk. So it keeps your progress in a local save on your PC. You start the game online once, and FullSolo records your account. From then on it answers the game's requests to Fatshark's servers itself, from that copy. Your online account keeps its own progress. FullSolo changes one thing there, and only after you confirm it: when you start the game online, it offers to give your online operatives the builds you set up offline, using gear, cosmetics and talent points they already have online (see [Take your offline builds online](#take-your-offline-builds-online)). If you played [Vermintide 2](https://store.steampowered.com/app/552500/), this will sound familiar: in November 2026 Fatshark [announced](https://www.vermintide.com/news/mod-tools-out-now) local, offline progression for Vermintide 2's Modded Realm. It [copies your official save](https://forums.fatsharkgames.com/t/mod-tools-out-now/127983/28) the first time you enter it, and the loot and experience you earn there stay apart from the Official Realm. Darktide has no such mode, so FullSolo builds one from your own account.

Since the game no longer talks to Fatshark's servers, FullSolo also keeps it playable while they are down for maintenance or an outage, and after Fatshark switches them off for good. Without FullSolo, Darktide stops at the title screen whenever it can't reach them, even if you only want to play alone.

FullSolo is early work. It is tested and works on Windows and on Linux ([Steam](https://store.steampowered.com/about/) with [Proton](https://github.com/ValveSoftware/Proton)). If something doesn't work for you, please report it as an [issue](https://github.com/hummat/FullSolo/issues), with the log lines described under [Troubleshooting](#troubleshooting).

## What works

Automated runs with the game's network blocked and one played session have shown:

- a start to the main menu with your operatives, and new operatives of all six archetypes (the prologue is skipped);
- the Mourningstar with the facilities you had unlocked online;
- Solo Play missions and missions from the Mourningstar's mission board that pay experience, credits, materials and sometimes a weapon, with levels up to 30 and weapon mastery;
- story missions from the mission board or Solo Play's menu that advance their campaign;
- Havoc orders from the Havoc terminal for operatives of level 30, with ranks that rise as you win;
- the credits store, the armoury, the marks store's pre-rolled offers and crafting at Hadron;
- the cosmetics vendor's outfits, weapon skins and trinkets for credits;
- Melk's contracts, from won missions and collected materials up to the marks for the whole contract;
- penance progress, penance rewards and the penance track.

One mission has been played by hand offline so far; the others ran under an autopilot. A won mission pays credits and experience by its difficulty, plus the plasteel and diamantine you picked up; a lost one pays nothing. A mission from the board also pays its circumstance and side-mission bonuses. These amounts and the Havoc ranks follow FullSolo's own rules, since Fatshark's aren't public.

New, and so far played only under the autopilot: wins at an operative's current threat level or above unlock the next one, the mission board lists a Maelstrom mission at Heresy and Auric, and Melk's contracts also ask for kills, boss kills, tomes and grimoires, and wins without dying, a task no run has drawn yet. Their counts and marks come from recorded online play; the threat level rule and the contract draw are FullSolo's fits to it.

New, and played once by hand: as online, a new operative starts the Battle for Tertium campaign at its first mission, and the Mourningstar's facilities open as you win its story missions. A new Skitarii won that first mission, and the armoury opened. When the Mourningstar first asks, you can skip the campaign instead. Operatives created with FullSolo 0.4 or earlier keep their skipped campaign.

Still missing: a Skitarii, whose creator offers no skip, has played the prologue offline once, and nobody has compared the result with an online prologue yet ([#32](https://github.com/hummat/FullSolo/issues/32)). Solo Play's menu offers every difficulty, whatever the operative's threat level. Havoc pays no weekly rewards ([#34](https://github.com/hummat/FullSolo/issues/34)), the Psykhanium has no Mortis Trials offline ([#35](https://github.com/hummat/FullSolo/issues/35)), Solo Play's expeditions run offline but pay nothing yet ([#36](https://github.com/hummat/FullSolo/issues/36)), the Commissary sells nothing, and there is no co-op ([#15](https://github.com/hummat/FullSolo/issues/15)). On Linux the game sometimes hangs when it quits, also without FullSolo ([#10](https://github.com/hummat/FullSolo/issues/10)). It has saved by then, so end the process.

## Requirements

- Darktide on Steam, on Windows or on Linux with Proton.
- [Darktide Mod Loader](https://www.nexusmods.com/warhammer40kdarktide/mods/19) and [Darktide Mod Framework](https://www.nexusmods.com/warhammer40kdarktide/mods/8), with mods switched on.
- [Solo Play](https://www.nexusmods.com/warhammer40kdarktide/mods/176).
- On Linux, [Python](https://www.python.org/downloads/) 3.11 or newer. The Windows download brings its own Python.

[BetterBots](https://www.nexusmods.com/warhammer40kdarktide/mods/745), which makes the bots use their abilities, works with FullSolo but isn't required.

## Install

Download the latest release from the [releases page](https://github.com/hummat/FullSolo/releases) and unpack it somewhere permanent, such as your Documents folder. FullSolo keeps your offline data in its `local/` folder, so don't delete it after installing. Unpack later releases into the same folder and let them replace the old files.

On Windows, take `FullSolo-<version>-windows.zip`. It contains Python from python.org and two launchers, `Play online.bat` and `Play offline.bat`, so there is nothing else to install. Double-click a launcher to run it; its window stays open until you press a key, so you can read what it did.

On Linux, open a terminal in the unpacked folder. The launchers' Linux equivalents are `python3 tools/fullsolo.py online` and `python3 tools/fullsolo.py offline`. Run `python3 tools/fullsolo.py` without a command to see whether the next start of Darktide is online or offline, the state of your offline data and save, and what to run next; on Windows, run `.\python\python.exe tools\fullsolo.py` in a terminal in the FullSolo folder.

Both find Darktide in your Steam libraries. If they can't, the window says so: add `--game "<Darktide folder>"` to the command, or on Windows run the launcher from a terminal in the FullSolo folder with that option, such as `& ".\Play online.bat" --game "D:\Games\Warhammer 40,000 DARKTIDE"`.

## First offline start

1. Run `Play online.bat` (Linux: `online`). Since no offline data is installed yet, it installs the FullSoloProbe mod, which records your account on the next start, and puts it first in `mods/mod_load_order.txt`.
2. Start Darktide from Steam as usual, online, and wait a few seconds once the operative selection has loaded. Besides recording what the game loads anyway, the probe asks Fatshark's servers, through the game's own code, for the data your operative views and the vendors show, such as weapon mastery and penances. It only reads. Then quit through the game's menu, and the probe writes your account data to a file in `mods/FullSoloProbe`.
3. Run `Play offline.bat` (Linux: `offline`). It turns that recording into offline data, installs the FullSoloOffline mod with it, puts FullSoloOffline and Solo Play first in the load order and creates your local save in `mods/FullSoloSave`.
4. Start Darktide from Steam. Steam can be online or in its offline mode, since FullSolo answers the game's requests to Fatshark's servers itself. With Steam offline, the game asks you once to accept its EULA, and FullSolo keeps your answer. Steam's offline mode has been tested once, on Linux.

If the game closed before the operative selection had loaded, the recording is incomplete and `offline` says so. Run `online` again and repeat step 2.

Your other mods stay in the load order. The played session ran with 29 other mods, BetterBots among them, and none of them logged an error. Any other mod is untested offline.

## Switch in the game

The launchers above are the normal way to switch. You can also choose online or offline in the game, with a Steam launch option that runs FullSolo before Darktide starts. This works on Linux. On Windows it is untested, and if FullSolo's folder moves or is deleted, Darktide won't start until you remove the launch option, so Windows players should keep using the launchers unless they want to try it. Set it up once, after the first `online` or `offline` has installed FullSolo's mods:

1. Run `python3 tools/fullsolo.py` (Windows: `.\python\python.exe tools\fullsolo.py` in a terminal in the FullSolo folder) and copy the text after "Launch option for Darktide in Steam:".
2. In Steam, open Darktide's Properties and paste that text into Launch Options on the General page.

In the game, open Options, then Mod Options, then FullSolo, and set Next start to Online, Online and record your account, or Offline. In the hub or a mission, the chat command `/fullsolo offline` does the same, and `/fullsolo` alone shows what the next start plays. Quit through the game menu and start Darktide from Steam. Before the game starts, FullSolo switches as `online` or `offline` would; Online and record your account is `online --capture`.

At the title screen, a FullSolo notice says what it did. A red notice means it could not switch and gives the reason; that start then plays as the one before. You also get a red notice if you chose a next start but Steam started the game without the launch option. The game log keeps the details in its `[FullSoloControl]` lines. If mods are switched off, the game cannot show the notice, so Windows shows a FullSolo message box instead, and Linux a desktop notification if `notify-send` is installed.

After a game update, the launch option starts the game online and records your account, since an offline start would end at a sign-in error. Wait a few seconds at the operative selection, choose Offline as the next start and quit; the start after that builds the new offline data and plays offline.

The launch option points at the FullSolo folder you ran it from, which is one more reason to unpack new releases into that folder. On Linux, Darktide still starts if the folder moves or is deleted, without FullSolo's switch. On Windows it doesn't start until you clear the launch option in Steam or paste the one the new folder prints. The launch option changes nothing while `mods/mod_load_order.txt` lacks FullSoloControl, which `online` and `offline` add, so a load order you set up yourself stays as it is. To stop using it, clear Darktide's launch options in Steam. If Darktide already has launch options, FullSolo's line goes first: on Linux it ends with `; %command%`, so put your options between the `;` and `%command%`, such as `…; gamemoderun %command%`; on Windows keep `%command%` once, at the end.

## Back to online play

`Play online.bat` (Linux: `online`) switches the offline adapter off and loads the probe. Each normal online start replaces `mods/FullSoloProbe/online.jsonl` with a recording of that session. Your local save stays where it is. The first run, a game update or `online --capture` writes a numbered capture instead, which later starts leave alone.

### Take your offline builds online

Once you have a local save, `online` also installs the FullSoloSync mod. When the online game reaches the operative selection, FullSoloSync compares each online operative with its offline version. If you equipped other gear, cosmetics, emotes or a title offline, changed talents, or put another skin or trinket on a weapon, it asks you in a popup whether to apply that build online. The popup lists, per operative, what it would change and what it keeps as it is. Press Apply to change the builds, or Not now to leave them for this start; it asks again at the next online start.

FullSoloSync only rearranges what your online account already owns, through the same calls the game's inventory, cosmetics and talent screens make. It changes weapons, curios, worn cosmetics, emotes, the end-of-round pose, portrait frame, insignia, title, talents, and the skins and trinkets on your weapons. It leaves out gear, skins and trinkets you bought or earned offline, gear that belongs to another operative, a curio slot the online operative has not unlocked yet, an item that would end up in two slots at once (two emote slots may share an emote), an item the operative's class can't use, and a skin that doesn't fit the weapon. A talent tree stays as it is online if it needs more points than the online operative has or breaks a rule the talent screen enforces. A weapon you upgraded offline goes on in its online state. FullSoloSync never buys, crafts or spends anything, and it ignores operatives you created or deleted offline. It does nothing when your save belongs to another account or looks damaged.

Your answer counts for the main menu you gave it in. If you leave the main menu, hit an error or sign in to another account before the changes go out, FullSoloSync stops and sends nothing more. When the online service refuses a change, FullSoloSync also stops there, reloads your operatives and tells you which changes already went through.

### Bring online progress offline

After playing online, quit through the game menu and run `offline` (Windows: `Play offline.bat`). If the newest recording holds something your offline data lacks, FullSolo offers to import it at the next offline operative selection: operatives with more experience, currency you earned or spent, items you got, penance progress and your Havoc rank, the last only until you play Havoc offline. The popup lists each change and shows an operative's offline level alongside its online level, so you can see if your offline operative has gone further.

Return to operative selection before quitting to bring your newest items along.

Choose **Import and quit** to replace those operatives' offline progress with their online progress and take the account changes. Your offline balance moves by what you earned or spent online, so currency you earned offline stays; aquilas stay as they were recorded. Items you got online join your inventory, and items you already had keep their offline state. Start Darktide again to load it. Your other operatives stay as they are. Choose **Keep offline progress** to continue with your save; the popup stays away until you run `offline` again.

To pick one operative yourself, including one you created online since the first recording, use the command below. A normal online start gives it a recording to use.

With the game closed, run `python3 tools/fullsolo.py sync-operative "Operative Name"` (Windows: `.\python\python.exe tools\fullsolo.py sync-operative "Operative Name"`). This takes the operative's level, talents, equipment and other progress from the newest recording. You can pick a different recording with `--capture "path/to/capture.jsonl"`. The import replaces that operative's offline progress and keeps your other operatives, offline purchases and account progress. A new online operative needs a free slot.

## After a game update

An offline start after a game update ends at a sign-in error, and a FullSolo notice beside it says what to do: run `online`, start the game online once as in step 2, quit through the menu, then run `offline`. With FullSolo's launch option, the start after an update plays online and records by itself ([Switch in the game](#switch-in-the-game)). `online` compares the game's Steam build with the one your offline data came from and asks the probe for a numbered capture when they differ. If you have a local save, `offline` takes the new game data (the item catalogue, store offers, crafting costs, settings and level curves) from that recording and keeps your offline operatives and progress. If the update removed an item that your offline gear uses, FullSolo keeps that gear in the save but leaves it out of the game, and the game log names the item.

A game update also switches mods off. `online` and `offline` switch them on again with the Mod Loader's `dtkit-patch`. On Linux, put the Linux `dtkit-patch` from its [releases](https://github.com/manshanko/dtkit-patch/releases) into the game's `tools` folder once, next to `dtkit-patch.exe`.

To start over with your current online operatives instead, run `python3 tools/fullsolo.py build --new-save` after the recording (on Windows, `.\python\python.exe tools\fullsolo.py build --new-save` in a terminal in the FullSolo folder), then `offline`. It moves the old save to a dated folder next to it.

For a new FullSolo release, unpack it into the same folder as before, replacing the old files, and run `offline`. It reinstalls the mods and keeps the installed data and your save. Offline data from FullSolo 0.1.0-alpha does not record its game version, so the first `online` after that upgrade loads the probe once more.

## Your data

The recording, FullSolo's `local/` folder and the `data` and `import` folders in `mods/FullSoloOffline` hold your account data, operatives and items. The probe removes login tokens before writing anything, but keep these files to yourself and don't share a FullSoloOffline folder built from them.

To back up the save, copy `mods/FullSoloSave` while the game is closed. To uninstall, clear FullSolo's launch option in Steam if you set it, remove the lines starting with `FullSolo` from `mods/mod_load_order.txt`, then delete `mods/FullSoloOffline`, `mods/FullSoloProbe`, `mods/FullSoloSync`, `mods/FullSoloControl` and, if you no longer want the save, `mods/FullSoloSave`.

## Blocking the game's network

FullSolo never sends offline progress to Fatshark. To make sure the game reaches no server at all, block it in the firewall. On Windows, open a terminal as administrator, change to the FullSolo folder, run `powershell -ExecutionPolicy Bypass -File tools\darktide-firewall.ps1 -Action Block`, and run the same command with `-Action Unblock` to undo it. `-ExecutionPolicy Bypass` lets this one downloaded script run without changing the system's policy. If Darktide is not in Steam's default library, add `-GameDir "<Darktide folder>"`. The script leaves Steam alone, and so far it has only run with the probe, not with FullSoloOffline. On Linux, `tools/darktide-netblock.sh` blocks the game in its own [systemd](https://systemd.io/) slice ([Linux workstation block](docs/validation.md#linux-workstation-block)).

## Troubleshooting

While FullSolo runs offline, it shows short notices in the game: after sign-in, when it saves a purchase, crafting, a new operative or a mission reward, and when something fails. If the title screen shows a sign-in error, the FullSolo notice beside it says what to do. The game writes its log to `%APPDATA%\Fatshark\Darktide\console_logs` on Windows. On Linux it sits inside the Proton prefix, under `steamapps/compatdata/1361210/pfx/drive_c/users/steamuser/AppData/Roaming/Fatshark/Darktide/console_logs`. Lines starting with `[FullSoloOffline]` show what FullSolo answered, denied or refused, and lines starting with `[FullSoloControl]` show what the launch option did before the start. When you open an issue, include those lines, with ids and names removed.

## Is this allowed?

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) allows mods that leave other players, the servers and paid content alone, and FullSolo does. Darktide's [EULA](https://store.steampowered.com/eula/1361210_eula_0) also forbids programs that "intercept, emulate, or redirect" the game's communication with Fatshark's services, which is what FullSolo does for your own game. Fatshark hasn't commented on FullSolo, so use it at your own risk.

FullSolo needs your own copy of the game and your own account, and it unlocks no premium content: the Commissary sells nothing offline, the cosmetics vendor sells only its offers for credits, and you can create an operative of a DLC class only if you own that DLC on Steam, which the game checks as it does online. The download contains no game files or account data. Store prices and mission rewards follow FullSolo's own rules, fitted to the prices and rewards seen in recordings. FullSolo is a fan project and not affiliated with Fatshark.

## Development

How FullSolo works, its checks and the evidence behind each claim are in [docs/development.md](docs/development.md).

## License

FullSolo's own code and documentation are under the [MIT license](LICENSE). It does not cover Darktide, its code, assets or data, or the mods FullSolo builds on.

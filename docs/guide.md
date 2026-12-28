# FullSolo player guide

This guide covers what you may want beyond the [README](../README.md). Commands are given for Linux, run in a terminal in the FullSolo folder. On Windows, open a terminal in the FullSolo folder and run `.\python\python.exe tools\fullsolo.py` in place of `python3 tools/fullsolo.py`; for `online` and `offline` you can also double-click `Play online.bat` and `Play offline.bat`. Their window stays open until you press a key, so you can read what they did.

`python3 tools/fullsolo.py` without a command shows whether the next start plays online or offline, the state of your offline data and save, and what to run next.

## What works

As of FullSolo 1.0, offline you get:

- missions from Solo Play and from the Mourningstar's mission board, picked or by Quick Play, including Maelstrom missions at Heresy and Auric, that pay experience, credits, materials and a weapon
- levels up to 30 and weapon mastery
- threat levels: a win at an operative's current threat level or above unlocks the next one (Solo Play's own menu offers every difficulty regardless)
- the Battle for Tertium campaign, which a new operative starts at its first mission, with the Mourningstar's facilities opening as you win its story missions; you can skip the campaign when the Mourningstar first asks
- new operatives of every archetype, including DLC classes you own on Steam
- the Armoury Exchange, Brunt's armoury, Hadron's crafting and the cosmetics vendor's outfits, weapon skins and trinkets for credits
- Melk's contracts and his marks store
- penances, their rewards and the penance track
- Havoc orders from the Havoc terminal for operatives of level 30, with ranks that rise as you win, and Havoc's weekly rewards
- Mortis Trials from the Psykhanium
- expeditions from the expedition terminal or Solo Play, with rewards

The mission board, the Psykhanium and the expedition terminal start a Private game alone offline, so you can leave Private on for online play.

Your operatives keep the facilities and campaign progress they had online when FullSolo recorded them. Operatives created with FullSolo 0.4 or earlier keep their skipped campaign.

Your other mods stay in the load order; `offline` only puts FullSoloOffline and Solo Play first. [BetterBots](https://www.nexusmods.com/warhammer40kdarktide/mods/745), which makes the bots use their abilities, works with FullSolo. Steam can be online or in its offline mode. With Steam offline, the game asks you once to accept its EULA, and FullSolo keeps your answer.

## What is missing

There is no co-op ([#15](https://github.com/hummat/FullSolo/issues/15)), no live events, and no premium store (Commodore's Vestures).

## Where rewards come from

Fatshark's reward rules aren't public. FullSolo's mission rewards, store prices, contract tasks, threat level rule and Havoc ranks are its own fits to what recorded online play paid and offered. A won mission pays credits and experience by its difficulty, plus the plasteel and diamantine you picked up, and a board mission adds its circumstance and side-mission bonuses. A lost mission pays up to half of that, depending on how far you got, plus your pickups but no weapon. Lost Mortis Trials and expeditions pay nothing, and neither does a loss in someone else's session.

## Sharing mission reports

You can help FullSolo's offline rewards match online play. At an online start, a popup asks each Darktide account once whether FullSolo may save what your online missions pay you. If you agree, it saves a short report after each online mission in `mods/FullSoloControl/reward_reports.jsonl`: the mission, difficulty, circumstance, result, team size and game version, and the experience, currency, mastery, items and Havoc rank the mission gave you. A report keeps only these fields and leaves out names, your account's ids, your teammates and your account's totals. Each report gets a random id of its own, so a report you submit twice counts once. After each mission a notice says how many reports you haven't shared.

FullSolo doesn't send the reports anywhere. Once five new reports have come in, it offers to share them at the operative selection, and the chat command `/fullsolo share` does so at any time. Sharing copies the reports and opens a web form in your browser, behind the game, so switch to it with Alt+Tab; the notice names the form's address in case the page doesn't open. You paste the reports, check them and submit the form, then answer Submitted in the popup that follows. Answer Not yet and FullSolo offers the same reports again next time. You can't take back reports you have submitted. Mod Options, FullSolo, Save mission reports turns the saving on or off.

## Starting without a recording

If the game still has a cache from an earlier online start, you can run `offline` without recording your account. You start with no operatives, no currency and no gear, and create your first operative in the prologue. A blocked Linux run reached the prologue; finishing onboarding and the first campaign mission from this setup are still untested.

To switch to your real account later, record it with `online` as in the README, then run `python3 tools/fullsolo.py build --new-save` and `offline`. The old save moves to a dated folder next to it.

## Switching in the game

Instead of running a launcher, you can choose online or offline inside the game with a Steam launch option. This works on Linux. On Windows it is untested, and if the FullSolo folder moves or is deleted, Darktide won't start until you remove the launch option. Set it up once, after the first `online` or `offline`:

1. Run `python3 tools/fullsolo.py` and copy the text after "Launch option for Darktide in Steam:".
2. In Steam, open Darktide's Properties and paste it into Launch Options on the General page. If you already use launch options, FullSolo's line goes first. On Linux it ends with `; %command%`; put your own options between the `;` and `%command%`, such as `…; gamemoderun %command%`.

In the game, open Options, Mod Options, FullSolo and set Next start to Online, Online and record your account, or Offline. In the hub or a mission, the chat command `/fullsolo offline` (or `online`, `record`) does the same, and `/fullsolo` alone shows what the next start plays. Quit through the game's menu and start Darktide from Steam.

A notice at the title screen says what FullSolo did, in red with the reason if it couldn't switch; that start then plays as the one before. After a game update, the launch option starts online and records your account by itself. Wait a few seconds at the operative selection, choose Offline and quit; the next start plays offline with new data.

To stop, clear Darktide's launch options in Steam. A new FullSolo folder prints a new launch option, which is one more reason to unpack releases into the same folder.

## Taking offline builds online

Once you have a local save, `online` also installs the FullSoloSync mod. At the online operative selection it compares each online operative with its offline version. If you changed gear, talents, cosmetics, emotes, the pose, frame, insignia or title, or a weapon's skin or trinket offline, a popup asks "FullSolo: apply your offline builds?" and lists what it would change and what it keeps. Press Apply to change the builds, or Not now to ask again at the next online start.

FullSoloSync only rearranges what your online account already owns, through the same calls the game's own screens make. It never buys, crafts or spends anything. It leaves out gear, skins and trinkets you got offline, items the operative can't use or hasn't unlocked a slot for, and a talent tree that needs more points than the online operative has. It only equips: a slot you emptied offline stays as it is online. If you leave the main menu or the online service refuses a change, it stops and tells you what already went through.

## Importing online progress

After playing online, quit through the game's menu and run `offline`. If the newest recording holds progress your offline save lacks, FullSolo offers it at the next offline main menu, one popup per operative and one for your account. Return to the operative selection before you quit online, so the recording includes your newest items.

An operative's popup shows its offline and online level. Import replaces its offline experience, talents, loadout, contracts, story, threat level and gear with the online ones; Keep offline leaves it as it is. If an operative earned no experience online but you changed its look, talents, loadout or equipped gear there, the popup offers only those changes and keeps its offline progress. The account popup lists currency you earned or spent online, new items, penance progress and your Havoc rank. Importing these moves your offline balances by the online difference, so what you earned offline stays.

FullSolo won't offer what you kept offline again for the same recording. If you import anything, Darktide quits after your last choice, and the next start brings it in. Without the launch option, run `offline` (Play offline) before that start; the game tells you if it's still waiting for that.

To import one operative yourself, including one you created online since your first recording, close the game and run `python3 tools/fullsolo.py sync-operative "Operative Name"`. It takes that operative from the newest recording, or from another one with `--capture "path/to/capture.jsonl"`, and keeps the rest of your save. A new operative needs a free slot.

## After a game update

An offline start after a game update ends at a sign-in error, with a FullSolo notice saying what to do: run `online`, start the game, wait at the operative selection and quit through the menu, then run `offline`. FullSolo takes the new game data from that recording and keeps your offline operatives and progress. If the update removed an item your offline gear uses, FullSolo keeps the gear in the save but leaves it out of the game, and the game log names the item.

A game update also switches mods off, and `online` and `offline` switch them on again with the Mod Loader's `dtkit-patch`. On Linux, put the Linux `dtkit-patch` from its [releases](https://github.com/manshanko/dtkit-patch/releases) into the game's `tools` folder once, next to `dtkit-patch.exe`.

To start over from your current online operatives instead, run `python3 tools/fullsolo.py build --new-save` after the recording, then `offline`. The old save moves to a dated folder next to it.

## New FullSolo releases

Unpack a new release into the same folder, replacing the old files, and run `offline`. It reinstalls the mods and keeps your offline data and save.

## Your data, backup and uninstall

The recordings in `mods/FullSoloProbe`, FullSolo's `local/` folder and the `data` and `import` folders in `mods/FullSoloOffline` hold your account data. FullSolo removes login tokens before it writes anything, but keep these files to yourself.

To back up your save, copy `mods/FullSoloSave` while the game is closed.

To uninstall, clear FullSolo's launch option in Steam if you set it, remove the lines starting with `FullSolo` from `mods/mod_load_order.txt`, and delete `mods/FullSoloOffline`, `mods/FullSoloProbe`, `mods/FullSoloSync`, `mods/FullSoloControl` and, if you no longer want your save, `mods/FullSoloSave`.

## Blocking the game's network

FullSolo never sends offline progress to Fatshark. To be sure the game reaches no server at all, you can block it. On Windows, open a terminal as administrator in the FullSolo folder and run `powershell -ExecutionPolicy Bypass -File tools\darktide-firewall.ps1 -Action Block`; `-Action Unblock` undoes it. If Darktide isn't in Steam's default library, add `-GameDir "<Darktide folder>"`. The script leaves Steam alone. On Linux, `tools/darktide-netblock.sh` blocks the game in its own [systemd](https://systemd.io/) slice; the [validation notes](validation.md) describe its use.

## Troubleshooting

If FullSolo can't find Darktide in your Steam libraries, it says so. Add `--game "<Darktide folder>"` to the command. On Windows, run the launcher from a terminal in the FullSolo folder with that option, such as `& ".\Play online.bat" --game "D:\Games\Warhammer 40,000 DARKTIDE"`.

If `offline` says the recording is incomplete, the game closed before the operative selection had loaded. Run `online` and record again.

While FullSolo runs offline, it shows short notices in the game: after sign-in, when it saves a purchase, crafting, a new operative or a mission reward, and when something fails. A sign-in error at the title screen comes with a FullSolo notice saying what to do.

On Linux the game sometimes hangs when it quits, also without FullSolo. It has saved by then, so you can end the process.

## Reporting a problem

Write a comment on [Nexus](https://www.nexusmods.com/warhammer40kdarktide/mods/1835) or open an [issue on GitHub](https://github.com/hummat/FullSolo/issues). Say what you did and what happened, and add the log.

In versions after 1.2.1, type `/fullsolo log` in the chat, in the hub or a mission. FullSolo copies a short report that you paste with Ctrl+V: your FullSolo and game versions, and the problems FullSolo logged and any crash, from this session and the one before it. After a crash, start the game again and use the command then. The report leaves out account ids and your Windows user name. On Windows, the command also opens the log folder, in case we ask for the whole log.

In older versions, or if the game no longer starts, get the log by hand:

1. Quit the game, since it writes the end of the log only then.
2. On Windows, press Win+R, enter `%APPDATA%\Fatshark\Darktide\console_logs` and press Enter. On Linux the folder is inside the Proton prefix, under `steamapps/compatdata/1361210/pfx/drive_c/users/steamuser/AppData/Roaming/Fatshark/Darktide/console_logs`.
3. Each start of the game has its own file, with the start time in UTC in its name. Take the one from the session with the problem. If you have started the game since, that isn't the newest.
4. Attach the file to a GitHub issue, or copy the lines that contain `[FullSoloOffline]` and `denied` or `failed` into your comment. The whole file holds your Windows user name and, after a crash, your Steam ID.

## Is this allowed?

Fatshark's [modding policy](https://forums.fatsharkgames.com/t/darktide-modding-policy/75407) allows mods that leave other players, the servers and paid content alone, and FullSolo does. Darktide's [EULA](https://store.steampowered.com/eula/1361210_eula_0) also forbids programs that "intercept, emulate, or redirect" the game's communication with Fatshark's services, which FullSolo does for your own game. If you break the EULA, its section 21 lets Fatshark suspend or end your access to Darktide and everything you bought in it.

We think it unlikely that Fatshark will do this. Offline, the game doesn't contact Fatshark's servers. Only its crash reporter still uploads crash reports, which carry your Steam ID and mark the game as modded, as they do for every player with mods; [blocking the game's network](#blocking-the-games-network) stops those too. Online, FullSolo's recording only reads what the game fetches anyway, and the build sync sends the game's own requests for items you own. The modding policy threatens bans only for mods that affect other players, the servers or paid content. Fatshark hasn't commented on FullSolo, though, so use it at your own risk.

FullSolo needs your own copy of the game and your own account. It unlocks no premium content, and the download contains no game files or account data.

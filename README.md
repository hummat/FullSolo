# FullSolo

[![CI](https://github.com/hummat/FullSolo/actions/workflows/ci.yml/badge.svg)](https://github.com/hummat/FullSolo/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Nexus Mods](https://img.shields.io/badge/Nexus-FullSolo-orange)](https://www.nexusmods.com/warhammer40kdarktide/mods/1835)

[Solo Play](https://www.nexusmods.com/warhammer40kdarktide/mods/176) lets you play any [Darktide](https://store.steampowered.com/app/1361210/) mission alone with bots, but those missions pay nothing. FullSolo makes them pay experience, credits, materials and loot. Your operatives level up to 30, and you spend what they earn at the Mourningstar's vendors, much as Vermintide 2 let you progress in solo play.

FullSolo keeps this progress in a local save on your PC and never sends it to your [Fatshark](https://www.fatsharkgames.com/) account, which keeps its own. Since FullSolo answers the game's server requests itself, Darktide also stays playable while Fatshark's servers are down, and after they shut down for good.

The only change FullSolo makes to your online account is an optional build sync: after you confirm it, your online operatives get the builds you set up offline, made from gear, cosmetics and talent points the account already has.

> [!WARNING]
> Darktide's [EULA](https://store.steampowered.com/eula/1361210_eula_0) forbids programs that intercept or redirect the game's traffic to Fatshark's servers, and FullSolo does that for your own game. If you break the EULA, Fatshark may suspend or end your access to Darktide and everything you bought in it. We think it unlikely that they will: offline, the game doesn't contact Fatshark's servers apart from crash reports, and Fatshark's modding policy threatens bans only for mods that affect other players, its servers or paid content. Fatshark hasn't commented on FullSolo, though, so use it at your own risk ([details](docs/guide.md#is-this-allowed)).

## Please share your mission reports

FullSolo should pay offline what the same mission pays online. Fatshark doesn't publish its reward rules, so we work them out from what online missions paid, and for many difficulties and modes we have seen only a few.

If you play online with FullSolo installed, you can help. Agree when the popup asks whether FullSolo may save your mission rewards, play as usual, then type `/fullsolo share` in the chat. FullSolo copies the reports and opens a web form where you paste them. Reports from Damnation and Auric missions and from operatives above level 15 help most, but any mission is welcome, and so is a single report.

The reports contain no names or account ids, and they stay on your PC until you submit them yourself ([details](docs/guide.md#sharing-mission-reports)).

**Thank you to everyone who has shared reports!** They have already improved the rules: they showed that the weapons FullSolo gave for won missions were too weak, so it now gives better ones, and they confirmed how much weapon mastery a mission earns.

## Get it running

You need:

- Darktide on Steam, on Windows or on Linux with [Proton](https://github.com/ValveSoftware/Proton)
- [Darktide Mod Loader](https://www.nexusmods.com/warhammer40kdarktide/mods/19) and [Darktide Mod Framework](https://www.nexusmods.com/warhammer40kdarktide/mods/8), with mods switched on
- [Solo Play](https://www.nexusmods.com/warhammer40kdarktide/mods/176)
- on Linux, [Python](https://www.python.org/downloads/) 3.11 or newer (the Windows download brings its own)
- [BetterBots](https://www.nexusmods.com/warhammer40kdarktide/mods/745), strongly recommended, so the bots use their abilities
- [Tertium 5](https://www.nexusmods.com/warhammer40kdarktide/mods/183) (26.10.12 or newer), recommended, for a fourth bot or your own operatives as bots

Download `FullSolo-vX.Y.Z-windows.zip` from the [latest release](https://github.com/hummat/FullSolo/releases/latest) or from [Nexus](https://www.nexusmods.com/warhammer40kdarktide/mods/1835). The zip also works on Linux, as does the release's source code archive. Unpack it somewhere permanent, such as your Documents folder, and keep that folder, since it holds your offline data. Unpack later releases into the same folder.

1. Run `Play online.bat`. On Linux, run `python3 tools/fullsolo.py online` in a terminal in the FullSolo folder.
2. Start Darktide from Steam. Once the operative selection has loaded, wait a few seconds and quit through the game's menu. FullSolo has now recorded your account.
3. Run `Play offline.bat` (Linux: `python3 tools/fullsolo.py offline`).
4. Start Darktide from Steam. You now play offline, from your local save.

To play online again, run `Play online.bat` (Linux: `python3 tools/fullsolo.py online`) before you start the game. `Play offline.bat` takes you back to your save. After a game update, an offline start stops at a sign-in error: repeat steps 1 to 3, and your save stays as it is. On Linux, that needs the Linux `dtkit-patch` in the game's `tools` folder once ([guide](docs/guide.md#after-a-game-update)).

## More

- [Player guide](docs/guide.md): what works and what is missing, switching online and offline in the game, taking offline builds online, importing online progress, game updates, troubleshooting and bug reports.
- [Development](docs/development.md): how FullSolo works and how it is tested.

FullSolo is a fan project and not affiliated with Fatshark. Its code is under the [MIT license](LICENSE), which doesn't cover Darktide or the mods FullSolo builds on.

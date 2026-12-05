#!/usr/bin/env python3
"""Install FullSolo into Darktide and switch between online and offline play.

  capture   install FullSoloProbe for one online start that records your account data
  build     turn the newest capture into offline data and install FullSoloOffline with it
  offline   load FullSoloOffline and SoloPlay from the next start; creates the local save once
  online    stop loading FullSoloOffline and FullSoloProbe; the local save stays

The game folder comes from --game, the DARKTIDE_DIR environment variable or the Steam libraries.
"""

import sys

if sys.version_info < (3, 11):
    sys.exit("FullSolo needs Python 3.11 or newer")

import argparse  # noqa: E402
from datetime import datetime  # noqa: E402
import hashlib  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
from pathlib import Path  # noqa: E402
import re  # noqa: E402
import shutil  # noqa: E402

from extract_local_data import LOCAL, REPOSITORY, extract  # noqa: E402
from resync import merge_game_data  # noqa: E402

GAME_FOLDER = "Warhammer 40,000 DARKTIDE"
LOAD_ORDER = "mod_load_order.txt"
OURS = ("FullSoloOffline", "FullSoloProbe")
# The save directory and marker the adapter requires (save.lua:8-10, tools/fullsolo-run.sh:41-42).
SAVE = "FullSoloSave"
MARKER = "FULLSOLO_SAVE"
MARKER_CONTENT = "fullsolo-local-save"
SLOTS = ("slot-a.json", "slot-b.json")
LIBRARY_PATH = re.compile(r'"path"\s+"((?:[^"\\]|\\.)*)"')


class SetupError(Exception):
    """A state of the game folder this tool refuses to change."""


def steam_roots() -> list[Path]:
    if sys.platform == "win32":
        import winreg

        roots = [Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / "Steam"]
        try:
            with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r"Software\Valve\Steam") as key:
                roots.insert(0, Path(winreg.QueryValueEx(key, "SteamPath")[0]))
        except OSError:
            pass  # No registry entry: the default folder above is the only guess.
        return roots
    home = Path.home()
    return [home / ".local/share/Steam", home / ".steam/steam",
            home / ".var/app/com.valvesoftware.Steam/.local/share/Steam"]


def find_game(roots: list[Path]) -> Path | None:
    """The Darktide folder in the first Steam library that has one."""
    for root in roots:
        libraries = [root]
        folders = root / "steamapps" / "libraryfolders.vdf"
        if folders.is_file():
            text = folders.read_text(encoding="utf-8", errors="replace")
            libraries += [Path(path.replace("\\\\", "\\")) for path in LIBRARY_PATH.findall(text)]
        for library in libraries:
            game = library / "steamapps" / "common" / GAME_FOLDER
            if (game / "binaries").is_dir():
                return game
    return None


def mods_dir(game: Path | None) -> Path:
    if game is None and os.environ.get("DARKTIDE_DIR"):
        game = Path(os.environ["DARKTIDE_DIR"])
    if game is None:
        game = find_game(steam_roots())
        if game is None:
            raise SetupError("Darktide not found in the Steam libraries: pass --game with its folder")
    mods = game / "mods"
    if not (mods / "dmf").is_dir() or not (mods / LOAD_ORDER).is_file():
        raise SetupError(f"{mods} has no dmf folder or {LOAD_ORDER}: install Darktide Mod Loader and "
                         "Darktide Mod Framework first")
    return mods


def is_mod_line(line: str) -> bool:
    stripped = line.strip()
    return bool(stripped) and not stripped.startswith("--")


def set_load_order(mods: Path, first: list[str]) -> list[str]:
    """List `first`, then the player's other mods without FullSolo's; comments and line endings stay."""
    path = mods / LOAD_ORDER
    text = path.read_bytes().decode("utf-8-sig")
    newline = "\r\n" if "\r\n" in text else "\n"
    lines = text.splitlines()
    skip = set(OURS) | set(first)
    order = first + [line.strip() for line in lines if is_mod_line(line) and line.strip() not in skip]
    out, placed = [], False
    for line in lines:
        if not is_mod_line(line):
            out.append(line)
        elif not placed:
            out += order
            placed = True
    if not placed:
        out += order
    path.write_text(newline.join(out) + newline, encoding="utf-8", newline="")
    print("Load order: " + ", ".join(order))
    return order


def install_mod(mods: Path, name: str) -> Path:
    """Replace the installed mod's descriptor and scripts; other files there (captures, data) stay."""
    source, target = REPOSITORY / "mods" / name, mods / name
    if target.exists() and not (target / f"{name}.mod").is_file():
        raise SetupError(f"{target} exists but holds no {name}.mod: move it aside")
    target.mkdir(exist_ok=True)
    if (target / "scripts").exists():
        shutil.rmtree(target / "scripts")
    shutil.copytree(source / "scripts", target / "scripts")
    shutil.copyfile(source / f"{name}.mod", target / f"{name}.mod")
    return target


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def installed_manifest(mods: Path) -> dict | None:
    path = mods / "FullSoloOffline" / "data" / "manifest.json"
    return read_json(path) if path.is_file() else None


def check_save(mods: Path, manifest: dict | None) -> bool:
    """Whether the save holds progress; refuses a save the adapter would refuse."""
    save = mods / SAVE
    if not save.exists():
        return False
    marker = save / MARKER
    if not marker.is_file() or marker.read_text(encoding="utf-8").rstrip() != MARKER_CONTENT:
        raise SetupError(f"{save} exists without the FullSolo marker: move it aside")
    bindings = {read_json(save / name)["capture_sha256"] for name in SLOTS if (save / name).is_file()}
    if bindings and (manifest is None or bindings != {manifest["capture_sha256"]}):
        raise SetupError(f"the save in {save} belongs to offline data that is not installed: restore that "
                         "data or run build --new-save, which keeps the old save in a dated folder")
    return bool(bindings)


def newest_capture(mods: Path) -> Path:
    captures = sorted((mods / "FullSoloProbe").glob("capture-*.jsonl"), key=lambda path: path.stat().st_mtime)
    if not captures:
        raise SetupError("no capture in mods/FullSoloProbe: run capture first, then start Darktide online")
    return captures[-1]


def capture(mods: Path) -> None:
    install_mod(mods, "FullSoloProbe")
    set_load_order(mods, ["FullSoloProbe"])
    print("Next: start Darktide from Steam while online, wait for the operative selection, quit through "
          "the game menu, then run: build")


def build(mods: Path, source: Path | None, new_save: bool) -> None:
    source = source or newest_capture(mods)
    with source.open("rb") as file:
        digest = hashlib.file_digest(file, "sha256").hexdigest()
    manifest = installed_manifest(mods)
    save = mods / SAVE
    if new_save and save.exists():
        aside = mods / f"{SAVE}-{datetime.now():%Y%m%d-%H%M%S}"
        save.rename(aside)
        print(f"Moved the old save to {aside}")
    progress = check_save(mods, manifest)
    data = mods / "FullSoloOffline" / "data"
    if manifest and digest in (manifest["capture_sha256"], manifest.get("game_data_capture_sha256")):
        dataset = None
        print(f"Offline data is already built from {source.name}")
    elif manifest and progress:
        # Game data from the new capture; account, operatives and the save binding stay.
        merged = LOCAL / "data" / f"{manifest['capture_sha256'][:12]}+{digest[:12]}"
        dataset = merged if (merged / "manifest.json").is_file() else merge_game_data(data, source, LOCAL / "data")
    else:
        extract(source, LOCAL / "data")
        dataset = LOCAL / "data" / digest[:12]
    install_mod(mods, "FullSoloOffline")
    if dataset is not None:
        staged = data.with_name("data.new")
        if staged.exists():
            shutil.rmtree(staged)
        staged.mkdir()
        for file in dataset.glob("*.json"):
            shutil.copyfile(file, staged / file.name)
        if data.exists():
            shutil.rmtree(data)
        staged.rename(data)
    print("Installed FullSoloOffline. Next: run offline")


def offline(mods: Path) -> None:
    manifest = installed_manifest(mods)
    if manifest is None:
        raise SetupError("FullSoloOffline has no offline data: run capture and build first")
    if not (mods / "SoloPlay").is_dir():
        raise SetupError(f"{mods / 'SoloPlay'} is missing: install SoloPlay first")
    check_save(mods, manifest)
    save = mods / SAVE
    if not save.exists():
        save.mkdir()
        (save / MARKER).write_text(MARKER_CONTENT, encoding="utf-8")
        print(f"Created the local save in {save}")
    set_load_order(mods, ["FullSoloOffline", "SoloPlay"])
    print("Next: start Darktide from Steam; Steam itself must be online. Run online before playing online again.")


def online(mods: Path) -> None:
    set_load_order(mods, [])
    print(f"Darktide starts online again; the local save stays in {mods / SAVE}")


def main() -> int:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--game", type=Path, help="Darktide folder, if not found in the Steam libraries")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("capture", parents=[common], help="install the probe for one online start")
    building = commands.add_parser("build", parents=[common], help="build and install the offline data")
    building.add_argument("--capture", type=Path, help="capture file (default: the newest in mods/FullSoloProbe)")
    building.add_argument("--new-save", action="store_true",
                          help="start a new save; the old one moves to a dated folder")
    commands.add_parser("offline", parents=[common], help="play offline from the next start")
    commands.add_parser("online", parents=[common], help="play online from the next start")
    args = parser.parse_args()
    try:
        mods = mods_dir(args.game)
        if args.command == "capture":
            capture(mods)
        elif args.command == "build":
            build(mods, args.capture, args.new_save)
        elif args.command == "offline":
            offline(mods)
        else:
            online(mods)
    except (SetupError, OSError, ValueError, KeyError) as error:
        print(f"fullsolo: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

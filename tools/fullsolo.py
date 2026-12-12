#!/usr/bin/env python3
"""Install FullSolo into Darktide and switch between online and offline play.

  status    (the default) show what the next start of Darktide does and the step to take before it
  online    play online from the next start; after a game update, or before the first offline start,
            that start also records your account data with FullSoloProbe
  offline   play offline from the next start: builds the offline data from a new recording, installs
            FullSoloOffline, loads it and SoloPlay, and creates the local save once
  build     build the offline data from a chosen capture (--capture) or start a new save (--new-save)
  sync-operative  take one operative's online progress from a capture; keep the rest of the save

online and offline first switch mods on again with Darktide Mod Loader's dtkit-patch when a game update
has switched them off. The game folder comes from --game, the DARKTIDE_DIR environment variable or the
Steam libraries.
"""

import sys

if sys.version_info < (3, 11):
    sys.exit("FullSolo needs Python 3.11 or newer")

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from collections.abc import Callable
from datetime import datetime
from pathlib import Path

from extract_local_data import LOCAL, REPOSITORY, extract
from resync import game_data_destination, merge_game_data, merge_operative, report_unavailable

GAME_FOLDER = "Warhammer 40,000 DARKTIDE"
LOAD_ORDER = "mod_load_order.txt"
OURS = ("FullSoloOffline", "FullSoloProbe")
# The save directory and marker the adapter requires (save.lua:8-10, tools/fullsolo-run.sh:41-42).
SAVE = "FullSoloSave"
MARKER = "FULLSOLO_SAVE"
MARKER_CONTENT = "fullsolo-local-save"
SLOTS = ("slot-a.json", "slot-b.json")
LIBRARY_PATH = re.compile(r'"path"\s+"((?:[^"\\]|\\.)*)"')
APP_MANIFEST = "appmanifest_1361210.acf"
BUILD_ID = re.compile(r'"buildid"\s+"(\d+)"')
# FullSoloProbe runs in capture mode while this file exists (early.lua is_record_mode); it holds the Steam
# build id the recording is for.
CAPTURE_MARKER = "FULLSOLO_CAPTURE"
# The Steam build id the installed offline data was recorded on, next to data/ so install_mod keeps it.
INSTALLED_BUILD = "STEAM_BUILDID"
# Router.required (FullSoloOffline router.lua:10-16): the adapter refuses to start without these entries.
REQUIRED = (
    "authentication",
    "selected_character",
    "account",
    "account_core",
    "account_legal",
    "account_migrations",
    "characters",
    "progression",
    "master_items_metadata",
    "master_items_download",
    "game_settings",
    "session_settings",
    "version_status",
    "crafting_costs",
    "crafting_trait_costs",
    "crafting_mastery_settings",
    "havoc_settings",
    "account_traits",
    "stats",
    "commendations",
)
RECORD_AGAIN = (
    "run online (Play online), start Darktide, wait a few seconds once the operative selection has "
    "loaded and quit through the game menu, then run offline (Play offline) again"
)
# dtkit-patch makes the bundle database load this bundle of Darktide Mod Loader, and a game update replaces the
# database without it (https://github.com/manshanko/dtkit-patch).
MOD_LOADER_BUNDLE = b"9ba626afa44a3aa3.patch_999"


class SetupError(Exception):
    """A state of the game folder this tool refuses to change."""


class CaptureError(Exception):
    """A capture that yields no offline data the adapter accepts."""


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
    return [
        home / ".local/share/Steam",
        home / ".steam/steam",
        home / ".var/app/com.valvesoftware.Steam/.local/share/Steam",
    ]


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
            raise SetupError(
                "Darktide not found in the Steam libraries: pass --game with its folder or set DARKTIDE_DIR"
            )
    mods = game / "mods"
    if not (mods / "dmf").is_dir() or not (mods / LOAD_ORDER).is_file():
        raise SetupError(
            f"{mods} has no dmf folder or {LOAD_ORDER}: install Darktide Mod Loader and Darktide Mod Framework first"
        )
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
        raise SetupError(
            f"the save in {save} belongs to offline data that is not installed: restore that "
            "data or run build --new-save, which keeps the old save in a dated folder"
        )
    return bool(bindings)


def saved_state(mods: Path) -> dict | None:
    """The state of the save slot with the newest generation (save.lua:96-108), or None without one."""
    slots = [read_json(mods / SAVE / name) for name in SLOTS if (mods / SAVE / name).is_file()]
    newest = max(slots, key=lambda slot: slot.get("generation", 0), default=None)
    return newest.get("state") if newest else None


def bound_slot(mods: Path, data: Path, manifest: dict) -> tuple[dict, Path]:
    """Return the newest save slot and the path of its alternate (save.lua:45-87,126-157)."""
    save = mods / SAVE
    marker = save / MARKER
    if not marker.is_file() or marker.read_text(encoding="utf-8").rstrip() != MARKER_CONTENT:
        raise SetupError("sync-operative needs a marked local save bound to the installed offline data")
    subject = read_json(data / "authentication.json")["sub"]
    slots = []
    for path in (save / name for name in SLOTS):
        if not path.is_file():
            continue
        try:
            slot = read_json(path)
        except ValueError as error:
            raise SetupError("the local save has an unreadable slot") from error
        if not isinstance(slot, dict):
            raise SetupError("the local save has a damaged slot")
        if slot.get("capture_sha256") != manifest["capture_sha256"]:
            raise SetupError("the local save belongs to offline data that is not installed")
        if slot.get("account_sub") != subject:
            raise SetupError("the local save belongs to another account")
        generation = slot.get("generation")
        if (
            slot.get("version") != 1
            or type(generation) is not int
            or not 1 <= generation < 2**53
            or not isinstance(slot.get("state"), dict)
        ):
            raise SetupError("the local save has an unsupported or damaged slot")
        slots.append((generation, slot, path))
    if not slots:
        raise SetupError("sync-operative needs a local save bound to the installed offline data")
    if len(slots) == 2 and slots[0][0] == slots[1][0]:
        raise SetupError("both local save slots hold the same generation")
    generation, slot, path = max(slots, key=lambda entry: entry[0])
    if generation == 2**53 - 1:
        raise SetupError("the local save cannot advance to another generation")
    target = path.with_name(SLOTS[1] if path.name == SLOTS[0] else SLOTS[0])
    return slot, target


def install_dataset(data: Path, dataset: Path, commit_save: Callable[[], None] | None = None) -> None:
    """Stage a replacement beside the installed data. Restore the old data if the install fails."""
    backup = data.with_name("data.old")
    if backup.exists():
        raise SetupError(f"{backup} remains from an earlier install: move it aside")
    with tempfile.TemporaryDirectory(dir=data.parent) as temp:
        staged = Path(temp) / "data"
        shutil.copytree(dataset, staged)
        if data.exists():
            data.rename(backup)
        try:
            staged.rename(data)
            if commit_save is not None:
                commit_save()
        except OSError:
            if data.exists():
                data.rename(staged)
            if backup.exists():
                backup.rename(data)
            raise
        if backup.exists():
            shutil.rmtree(backup)


def steam_build(mods: Path) -> str | None:
    """The game's Steam build id from its app manifest in steamapps/, or None if unreadable."""
    try:
        text = (mods.parent.parent.parent / APP_MANIFEST).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    match = BUILD_ID.search(text)
    return match.group(1) if match else None


def mods_switched_on(game: Path) -> bool:
    return MOD_LOADER_BUNDLE in (game / "bundle" / "bundle_database.data").read_bytes()


def switch_mods_on(game: Path) -> None:
    """Runs Darktide Mod Loader's patcher when a game update has switched mods off."""
    if mods_switched_on(game):
        return
    patcher = game / "tools" / ("dtkit-patch.exe" if sys.platform == "win32" else "dtkit-patch")
    if not patcher.is_file():
        fix = (
            "reinstall Darktide Mod Loader"
            if sys.platform == "win32"
            else "put the Linux dtkit-patch from https://github.com/manshanko/dtkit-patch/releases there"
        )
        raise SetupError(f"a game update switched mods off, and {patcher} is missing: {fix}")
    result = subprocess.run(
        [str(patcher), "--patch", str(game / "bundle")], check=False, capture_output=True, text=True
    )
    if result.returncode != 0 or not mods_switched_on(game):
        raise SetupError(f"{patcher.name} could not switch mods on: {(result.stdout + result.stderr).strip()}")
    print(f"A game update had switched mods off; {patcher.name} switched them on again")


def newest_capture(mods: Path, since: float = 0) -> Path | None:
    """The newest capture in mods/FullSoloProbe written at or after `since`."""
    captures = [path for path in (mods / "FullSoloProbe").glob("capture-*.jsonl") if path.stat().st_mtime >= since]
    return max(captures, key=lambda path: path.stat().st_mtime, default=None)


def prepare(source: Path, digest: str, manifest: dict | None, progress: bool, data: Path) -> Path:
    """The dataset to install from `source`: merged into the installed data when the save holds progress."""
    try:
        if manifest and progress:
            # Game data from the new capture; account, operatives and the save binding stay.
            merged = game_data_destination(manifest, digest, LOCAL / "data")
            dataset = merged if (merged / "manifest.json").is_file() else merge_game_data(data, source, LOCAL / "data")
        else:
            extract(source, LOCAL / "data")
            dataset = LOCAL / "data" / digest[:12]
    except json.JSONDecodeError:
        raise CaptureError("it ends in a cut-off record") from None
    except (ValueError, OSError, KeyError) as error:
        raise CaptureError(str(error)) from error
    missing = [name for name in REQUIRED if not (dataset / f"{name}.json").is_file()]
    if missing:
        shutil.rmtree(dataset)
        raise CaptureError("it lacks " + ", ".join(missing))
    return dataset


def build(mods: Path, source: Path | None, new_save: bool) -> None:
    source = source or newest_capture(mods)
    if source is None:
        raise SetupError(f"no capture in {mods / 'FullSoloProbe'}: " + RECORD_AGAIN)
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
    else:
        dataset = prepare(source, digest, manifest, progress, data)
    install_mod(mods, "FullSoloOffline")
    if dataset is not None:
        install_dataset(data, dataset)
        print(f"Installed offline data from {source.name}")
        state = saved_state(mods) if progress else None
        report_unavailable(data, [state] if state is not None else [])


def sync_operative(mods: Path, name: str, source: Path | None) -> None:
    source = source or newest_capture(mods)
    if source is None:
        raise SetupError(f"no capture in {mods / 'FullSoloProbe'}: run online --capture and record your account")
    manifest = installed_manifest(mods)
    if manifest is None:
        raise SetupError("sync-operative needs installed offline data")
    data = mods / "FullSoloOffline" / "data"
    slot, target = bound_slot(mods, data, manifest)
    state = slot["state"]
    try:
        dataset = merge_operative(data, source, LOCAL / "data", name, state)
    except json.JSONDecodeError:
        raise CaptureError("the capture ends in a cut-off record") from None
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        staged = Path(temp) / target.name
        with staged.open("w", encoding="utf-8") as output:
            json.dump(dict(slot, generation=slot["generation"] + 1), output, ensure_ascii=False, allow_nan=False)
            output.write("\n")
            output.flush()
            os.fsync(output.fileno())
        install_mod(mods, "FullSoloOffline")
        install_dataset(data, dataset, lambda: os.replace(staged, target))
    print(f"Synced {name!r} from {source.name}: {dataset}")
    report_unavailable(data, [state])


def needs_capture(mods: Path, build_id: str | None) -> bool:
    """No offline data, no record of its Steam build, a known build id that differs from the record, or a
    recording that offline could not use yet (its marker stays)."""
    recorded = mods / "FullSoloOffline" / INSTALLED_BUILD
    if (
        installed_manifest(mods) is None
        or not recorded.is_file()
        or (mods / "FullSoloProbe" / CAPTURE_MARKER).is_file()
    ):
        return True
    return build_id is not None and build_id != recorded.read_text(encoding="utf-8").strip()


def online(mods: Path, capture: bool = False) -> None:
    build_id = steam_build(mods)
    marker = mods / "FullSoloProbe" / CAPTURE_MARKER
    if capture or needs_capture(mods, build_id):
        install_mod(mods, "FullSoloProbe")
        marker.write_text(build_id or "", encoding="utf-8")
        set_load_order(mods, ["FullSoloProbe"])
        print(
            "The next start records your account data for offline play. Start Darktide from Steam while online, "
            "wait a few seconds once the operative selection has loaded, then quit through the game menu."
        )
        print("Next: run offline (Play offline)")
        return
    marker.unlink(missing_ok=True)
    set_load_order(mods, [])
    print(f"Darktide starts online again; the local save stays in {mods / SAVE}")


def data_source(manifest: dict) -> str:
    """The capture the installed game data comes from."""
    return manifest.get("game_data_source_capture") or manifest["source_capture"]


def offline(mods: Path) -> None:
    if not (mods / "SoloPlay").is_dir():
        raise SetupError(f"{mods / 'SoloPlay'} is missing: install SoloPlay first")
    manifest = installed_manifest(mods)
    marker = mods / "FullSoloProbe" / CAPTURE_MARKER
    if marker.is_file():
        # Only a capture written after online placed the marker belongs to the requested recording.
        source = newest_capture(mods, marker.stat().st_mtime)
        try:
            if source is None:
                raise CaptureError("no capture was recorded after online (Play online)")
            build(mods, source, False)
        except CaptureError as error:
            name = source.name if source else "The recording"
            if manifest is None:
                raise SetupError(f"{name} is unusable ({error}): " + RECORD_AGAIN) from error
            print(
                f"Warning: {name} is unusable ({error}). Keeping the offline data from {data_source(manifest)}. "
                "The next online (Play online) records again."
            )
            install_mod(mods, "FullSoloOffline")
        else:
            (mods / "FullSoloOffline" / INSTALLED_BUILD).write_text(
                marker.read_text(encoding="utf-8"), encoding="utf-8"
            )
            marker.unlink()
            manifest = installed_manifest(mods)
    elif manifest is None:
        raise SetupError("FullSoloOffline has no offline data: " + RECORD_AGAIN.replace(" again", ""))
    else:
        install_mod(mods, "FullSoloOffline")
        print(f"Offline data is already built from {data_source(manifest)}")
    check_save(mods, manifest)
    save = mods / SAVE
    if not save.exists():
        save.mkdir()
        (save / MARKER).write_text(MARKER_CONTENT, encoding="utf-8")
        print(f"Created the local save in {save}")
    set_load_order(mods, ["FullSoloOffline", "SoloPlay"])
    print(
        "Next: start Darktide from Steam; Steam itself must be online. Run online (Play online) before playing "
        "online again."
    )


def status(mods: Path) -> None:
    """Prints what the next start of Darktide does and the step to take before it."""
    game = mods.parent
    switched_on = mods_switched_on(game)
    order = [line.strip() for line in (mods / LOAD_ORDER).read_text(encoding="utf-8").splitlines() if is_mod_line(line)]
    marker = mods / "FullSoloProbe" / CAPTURE_MARKER
    manifest = installed_manifest(mods)
    recorded = mods / "FullSoloOffline" / INSTALLED_BUILD
    recorded_build = recorded.read_text(encoding="utf-8").strip() if recorded.is_file() else None
    build_id = steam_build(mods)
    slots = [mods / SAVE / name for name in SLOTS if (mods / SAVE / name).is_file()]

    if marker.is_file():
        mode = "online, recording your account for offline play"
    elif order[:1] == ["FullSoloOffline"]:
        mode = "offline"
    else:
        mode = "online"
    if not switched_on:
        step = (
            "run offline (Play offline)" if mode == "offline" else "run online (Play online)"
        ) + ", which switches mods on again"
    elif marker.is_file():
        step = (
            "run offline (Play offline)"
            if newest_capture(mods, marker.stat().st_mtime)
            else "start Darktide from Steam while online, wait a few seconds once the operative selection has "
            "loaded and quit through the game menu, then run offline (Play offline)"
        )
    elif manifest is None:
        step = "run online (Play online) to record your account for offline play"
    elif mode == "online":
        step = "start Darktide from Steam, or run offline (Play offline) to play offline"
    elif recorded_build and build_id and recorded_build != build_id:
        step = "Darktide was updated after your recording: " + RECORD_AGAIN
    else:
        step = "start Darktide from Steam"

    print(f"Darktide: {game}")
    print("Mods: " + ("on" if switched_on else "off, since a game update switched them off"))
    print(f"Next start: {mode}")
    if manifest:
        print(
            f"Offline data: from {data_source(manifest)}, recorded on game build {recorded_build or 'unknown'}; "
            f"the installed game is build {build_id or 'unknown'}"
        )
    else:
        print("Offline data: none yet")
    if slots:
        saved = datetime.fromtimestamp(max(slot.stat().st_mtime for slot in slots))
        print(f"Local save: {mods / SAVE}, last saved {saved:%Y-%m-%d %H:%M}")
    else:
        print("Local save: none yet")
    print(f"Next: {step}")


def main() -> int:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--game", type=Path, help="Darktide folder, if not found in the Steam libraries")
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command")
    commands.add_parser("status", parents=[common], help="show what the next start does (the default)")
    going_online = commands.add_parser("online", parents=[common], help="play online from the next start")
    going_online.add_argument("--capture", action="store_true", help="record the next online session")
    commands.add_parser("offline", parents=[common], help="play offline from the next start")
    building = commands.add_parser("build", parents=[common], help="build and install the offline data")
    building.add_argument("--capture", type=Path, help="capture file (default: the newest in mods/FullSoloProbe)")
    building.add_argument(
        "--new-save", action="store_true", help="start a new save; the old one moves to a dated folder"
    )
    syncing = commands.add_parser("sync-operative", parents=[common], help="import one operative's online progress")
    syncing.add_argument("name", metavar="NAME", help="the operative's exact name in the capture")
    syncing.add_argument("--capture", type=Path, help="capture file (default: the newest in mods/FullSoloProbe)")
    args = parser.parse_args()
    try:
        mods = mods_dir(getattr(args, "game", None))
        if args.command == "build":
            build(mods, args.capture, args.new_save)
            print("Next: run offline (Play offline)")
        elif args.command == "sync-operative":
            sync_operative(mods, args.name, args.capture)
        elif args.command == "offline":
            switch_mods_on(mods.parent)
            offline(mods)
        elif args.command == "online":
            switch_mods_on(mods.parent)
            online(mods, args.capture)
        else:
            status(mods)
    except (SetupError, CaptureError, OSError, ValueError, KeyError) as error:
        print(f"fullsolo: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Install FullSolo into Darktide and switch between online and offline play.

  status    (the default) show what the next start of Darktide does and the step to take before it
  online    play online from the next start; after a game update, or before the first offline start,
            that start also records your account data with FullSoloProbe
  offline   play offline from the next start: builds the offline data from a new recording, installs
            FullSoloOffline, loads it and SoloPlay, and creates the local save once
  build     build the offline data from a chosen capture (--capture) or start a new save (--new-save)
  cache     build the offline data for a new account from the game's HTTP cache, without a recording, and
            install it, or with --out only write it (for make package-offline OFFLINE_DATA=<folder>)
  sync-operative  take one operative's online progress from a capture; keep the rest of the save
  launch    Steam runs this before each start of Darktide with FullSolo's launch option, which status
            prints: it applies the next start chosen in FullSolo's mod options before the game starts

online and offline first switch mods on again with Darktide Mod Loader's dtkit-patch when a game update
has switched them off. The game folder comes from --game, the DARKTIDE_DIR environment variable or the
Steam libraries.
"""

import sys

if sys.version_info < (3, 11):
    sys.exit("FullSolo needs Python 3.11 or newer")

import argparse
import ctypes
import hashlib
import io
import json
import os
import re
import shlex
import shutil
import sqlite3
import subprocess
import tempfile
import traceback
from collections.abc import Callable
from contextlib import ExitStack, redirect_stdout
from datetime import datetime
from pathlib import Path

import cache_data
from extract_local_data import LOCAL, REPOSITORY, extract
from resync import game_data_destination, merge_game_data, merge_operative, report_unavailable, stage_import

GAME_FOLDER = "Warhammer 40,000 DARKTIDE"
LOAD_ORDER = "mod_load_order.txt"
OURS = ("FullSoloOffline", "FullSoloProbe", "FullSoloSync", "FullSoloControl")
# The save directory and marker the adapter requires (save.lua:8-10, tools/fullsolo-run.sh:41-42).
SAVE = "FullSoloSave"
MARKER = "FULLSOLO_SAVE"
MARKER_CONTENT = "fullsolo-local-save"
SLOTS = ("slot-a.json", "slot-b.json")
LIBRARY_PATH = re.compile(r'"path"\s+"((?:[^"\\]|\\.)*)"')
APP_MANIFEST = "appmanifest_1361210.acf"
BUILD_ID = re.compile(r'"buildid"\s+"(\d+)"')
# The numbered capture marker holds the Steam build id the recording is for.
CAPTURE_MARKER = "FULLSOLO_CAPTURE"
ONLINE_MARKER = "FULLSOLO_ONLINE"
ONLINE_CAPTURE = "online.jsonl"
# The Steam build id the installed offline data was recorded on, next to data/ so install_mod keeps it.
INSTALLED_BUILD = "STEAM_BUILDID"
# The import parts the player declined in game (resync.stage_import), next to data/ so it outlives import/.
DECLINED_IMPORTS = "import_declined.json"
# FullSoloControl saves the next start the player chooses in game to NEXT_START. launch, which Steam runs before
# each start (launch_option), applies it and leaves a report in LAST_START that the mod shows in game
# (FullSoloControl.lua): REPORT_HEADER and "ok" or "error", then the notice, then the tool's output for the log.
CONTROL = "FullSoloControl"
NEXT_START = "next_start"
LAST_START = "last_start"
REPORT_HEADER = "fullsolo-launch"
CHOICES = {"online": "online", "record": "online and record your account", "offline": "offline"}
RECORDING_STEP = (
    "Wait a few seconds once the operative selection has loaded, choose Offline as the next start in FullSolo's "
    "mod options, then quit through the game menu."
)
# Router.required (FullSoloOffline router.lua:26-48): the adapter refuses to start without these entries.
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


def load_order(mods: Path) -> list[str]:
    """The mods the next start loads, in order."""
    text = (mods / LOAD_ORDER).read_bytes().decode("utf-8-sig")
    return [line.strip() for line in text.splitlines() if is_mod_line(line)]


def read_choice(mods: Path) -> str:
    """The next start chosen in game and not yet applied, or ""."""
    path = mods / CONTROL / NEXT_START
    return path.read_text(encoding="utf-8").strip() if path.is_file() else ""


def clear_choice(mods: Path) -> None:
    """Drop the next start chosen in game: a switch made with this tool replaces it."""
    path = mods / CONTROL / NEXT_START
    if path.is_file():
        path.write_bytes(b"")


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
    data = mods / "FullSoloOffline" / "data"
    if manifest and (data.with_name("import") / "accept").is_file() and any((save / name).is_file() for name in SLOTS):
        bound_slot(mods, data, manifest, allow_torn=True)
        return True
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


def bound_slot(mods: Path, data: Path, manifest: dict, *, allow_torn: bool = False) -> tuple[dict, Path]:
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
            if allow_torn:
                continue
            raise SetupError("the local save has an unreadable slot") from error
        if not isinstance(slot, dict):
            if allow_torn:
                continue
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
    probe = mods / "FullSoloProbe"
    captures = list(probe.glob("capture-*.jsonl"))
    snapshot = probe / ONLINE_CAPTURE
    if not since and snapshot.is_file():
        captures.append(snapshot)
    stamped = [(path.stat().st_mtime_ns, path) for path in captures if path.is_file()]
    newest = max((entry for entry in stamped if entry[0] >= since * 1_000_000_000), default=None)
    return newest[1] if newest is not None else None


def prepare(
    source: Path, digest: str, manifest: dict | None, progress: bool, data: Path, *, out: Path | None = None
) -> Path:
    """The dataset to install from `source`: merged into the installed data when the save holds progress."""
    out = LOCAL / "data" if out is None else out
    try:
        if manifest and progress:
            # Game data from the new capture; account, operatives and the save binding stay.
            merged = game_data_destination(manifest, digest, out)
            dataset = (
                merged
                if (merged / "manifest.json").is_file()
                else merge_game_data(data, source, out, required=REQUIRED)
            )
        else:
            extract(source, out)
            dataset = out / digest[:12]
    except json.JSONDecodeError:
        raise CaptureError("it ends in a cut-off record") from None
    except (ValueError, OSError, KeyError) as error:
        raise CaptureError(str(error)) from error
    missing = [name for name in REQUIRED if not (dataset / f"{name}.json").is_file()]
    if missing:
        shutil.rmtree(dataset)
        raise CaptureError("it lacks " + ", ".join(missing))
    return dataset


def from_cache(manifest: dict) -> bool:
    """Whether the offline data is FullSolo's new account from the game's cache (cache_data.py)."""
    return manifest.get("origin") == cache_data.ORIGIN


def install_from_cache(mods: Path, cache: Path) -> None:
    """Build a new account's data from the game's cache and install it; a save bound to other data is refused."""
    check_save(mods, {"capture_sha256": cache_data.CAPTURE_SHA256})
    LOCAL.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as temp:
        dataset = cache_data.build(cache, Path(temp))
        install_mod(mods, "FullSoloOffline")
        install_dataset(mods / "FullSoloOffline" / "data", dataset)
    print(f"Installed offline data for a new account from the game's cache {cache}")


def build(mods: Path, source: Path | None, new_save: bool, *, keep_account: bool = False) -> None:
    if not keep_account:
        finalize_import(mods)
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
    if manifest and from_cache(manifest) and progress:
        # The recording names another account than the cache's new one, so its data cannot join this save.
        raise CaptureError(
            "the installed offline data is a new account from the game's cache and the local save holds progress "
            "on it; build --new-save switches to your recorded account and keeps that save in a dated folder"
        )
    data = mods / "FullSoloOffline" / "data"
    if manifest and not new_save and digest in (manifest["capture_sha256"], manifest.get("game_data_capture_sha256")):
        install_mod(mods, "FullSoloOffline")
        print(f"Offline data is already built from {source.name}")
        return
    with ExitStack() as cleanup:
        out = None
        if source.name == ONLINE_CAPTURE:
            # The rolling online file must not create one permanent cache of its dataset per session.
            LOCAL.mkdir(exist_ok=True)
            out = Path(cleanup.enter_context(tempfile.TemporaryDirectory(dir=LOCAL)))
        dataset = prepare(source, digest, manifest, progress or keep_account, data, out=out)
        install_mod(mods, "FullSoloOffline")
        install_dataset(data, dataset)
    print(f"Installed offline data from {source.name}")
    if manifest and (data.with_name("import") / "accept").is_file() and progress and not new_save:
        state = bound_slot(mods, data, manifest, allow_torn=True)[0]["state"]
    else:
        state = saved_state(mods) if progress else None
    report_unavailable(data, [state] if state is not None else [])


def sync_operative(mods: Path, name: str, source: Path | None) -> None:
    finalize_import(mods)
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


def sync_mods(mods: Path) -> list[str]:
    """Install FullSoloSync and return its load-order entry when a marked local save has a slot to apply.

    An unreadable or unexpected marker leaves FullSoloSync out, and online play goes on without it. The
    mod itself decides in game whether the save fits the signed-in account; it only reads the save.
    """
    save = mods / SAVE
    try:
        marker = (save / MARKER).read_bytes()
    except OSError:
        return []
    if marker.rstrip() != MARKER_CONTENT.encode() or not any((save / name).is_file() for name in SLOTS):
        return []
    install_mod(mods, "FullSoloSync")
    return ["FullSoloSync"]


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
    clear_choice(mods)
    build_id = steam_build(mods)
    probe = install_mod(mods, "FullSoloProbe")
    install_mod(mods, CONTROL)
    order = ["FullSoloProbe", *sync_mods(mods), CONTROL]
    marker = probe / CAPTURE_MARKER
    online_marker = probe / ONLINE_MARKER
    if capture or needs_capture(mods, build_id):
        online_marker.unlink(missing_ok=True)
        marker.write_text(build_id or "", encoding="utf-8")
        set_load_order(mods, order)
        print(
            "The next start records your account data for offline play. Start Darktide from Steam while online, "
            "wait a few seconds once the operative selection has loaded, then quit through the game menu."
        )
        print("Next: run offline (Play offline)")
        return
    online_marker.touch()
    set_load_order(mods, order)
    print(f"Darktide starts online again and replaces {ONLINE_CAPTURE}; the local save stays in {mods / SAVE}")


def data_source(manifest: dict) -> str:
    """The capture the installed game data comes from."""
    return manifest.get("game_data_source_capture") or manifest["source_capture"]


def finalize_import(mods: Path) -> None:
    """Move an already committed import into data/ without touching either save slot."""
    data = mods / "FullSoloOffline" / "data"
    pending = data.with_name("import")
    if not (pending / "pending.json").is_file() or not (pending / "accept").is_file():
        return
    metadata = read_json(pending / "pending.json")
    backup, staged = pending / "base", pending / "data"
    base = data if data.is_dir() else backup
    manifest = read_json(base / "manifest.json")
    slot, _ = bound_slot(mods, base, manifest, allow_torn=True)
    if slot.get("offline_import_id") != metadata["id"]:
        return
    if (
        (pending / "accept").read_text(encoding="utf-8") != metadata["id"]
        or slot["generation"] <= metadata["base_generation"]
        or slot["capture_sha256"] != metadata["capture_sha256"]
        or slot["account_sub"] != metadata["account_sub"]
    ):
        raise SetupError("the committed operative import does not match the local save")
    if manifest.get("offline_import_id") != metadata["id"]:
        imported = read_json(staged / "manifest.json")
        if (
            manifest["manifest_sha256"] != metadata["base_manifest_sha256"]
            or imported.get("offline_import_id") != metadata["id"]
            or imported["manifest_sha256"] != metadata["manifest_sha256"]
            or imported["capture_sha256"] != slot["capture_sha256"]
            or read_json(staged / "authentication.json")["sub"] != slot["account_sub"]
            or any(not (staged / name).is_file() for name in imported["files"])
        ):
            raise SetupError("the committed operative import is incomplete")
        if data.is_dir():
            data.rename(backup)
        try:
            staged.rename(data)
        except OSError:
            backup.rename(data)
            raise
    with tempfile.TemporaryDirectory(dir=data.parent) as temp:
        pending.rename(Path(temp) / pending.name)
    print("Kept the imported online progress in the installed offline data")


def declined_imports(mods: Path) -> dict:
    path = mods / "FullSoloOffline" / DECLINED_IMPORTS
    return read_json(path) if path.is_file() else {"operatives": {}}


def apply_import_choice(mods: Path) -> None:
    """Apply the parts of a staged import the player chose in game (early.lua show_import).

    The popup leaves this choice for a partial import, and for any import answered after something wrote the
    save (import.lua Import.answers). The declined parts go to DECLINED_IMPORTS, so the same recording doesn't
    offer them again. The chosen ones are staged again alone from the same recording onto the current save and
    accepted, and the adapter commits them at the next start.
    """
    mod = mods / "FullSoloOffline"
    data, pending = mod / "data", mod / "import"
    if not (pending / "choice.json").is_file() or (pending / "accept").is_file():
        return
    metadata, choice = read_json(pending / "pending.json"), read_json(pending / "choice.json")
    offered = {entry["id"]: entry.get("build", entry["online_xp"]) for entry in metadata["operatives"]}
    # cjson writes an empty Lua table as an object; either way no operative was offered.
    chosen = choice.get("operatives") or {}
    account = choice.get("account")
    if (
        choice.get("id") != metadata["id"]
        or not isinstance(chosen, dict)
        or chosen.keys() != offered.keys()
        or not all(isinstance(value, bool) for value in chosen.values())
        or (not isinstance(account, bool) if metadata["account"] else account is not None)
    ):
        shutil.rmtree(pending)
        print("Warning: the import choice saved in game is damaged; FullSolo offers the import again")
        return
    declined = declined_imports(mods)
    declined["operatives"].update({operative: offered[operative] for operative, keep in chosen.items() if not keep})
    if account is False:
        declined["account"] = metadata["source_sha256"]
    (mod / DECLINED_IMPORTS).write_text(json.dumps(declined, sort_keys=True) + "\n", encoding="utf-8")
    if not any(chosen.values()) and not account:
        shutil.rmtree(pending)
        print("Kept the offline progress; FullSolo offers this recording's import no more")
        return
    capture = mods / "FullSoloProbe" / Path(metadata["source_capture"]).name
    digest = None
    if capture.is_file():
        with capture.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
    manifest = installed_manifest(mods)
    if digest == metadata["source_sha256"] and manifest is not None:
        slot, _ = bound_slot(mods, data, manifest)
        if stage_import(data, capture, slot, pending, required=REQUIRED, declined=declined):
            (pending / "accept").write_text(read_json(pending / "pending.json")["id"], encoding="utf-8")
            print("FullSolo imports the online progress you chose at this start")
            return
    shutil.rmtree(pending, ignore_errors=True)
    print("Warning: the recording of the import you chose changed; FullSolo offers its import again")


def offer_import(mods: Path, manifest: dict, capture: Path) -> None:
    probe = mods / "FullSoloProbe"
    filename = manifest["source_capture"]
    origin = probe / filename
    # Older installs lack a recording timestamp; extraction cannot predate the recording it read.
    since = manifest.get("capture_mtime_ns")
    if since is None:
        since = (
            origin.stat().st_mtime_ns
            if origin.is_file()
            else int(datetime.fromisoformat(manifest["extracted_at"]).timestamp() * 1_000_000_000)
        )
    if capture.stat().st_mtime_ns <= since:
        return
    mod = mods / "FullSoloOffline"
    data, pending = mod / "data", mod / "import"
    if not any((mods / SAVE / filename).is_file() for filename in SLOTS):
        return
    slot, _ = bound_slot(mods, data, manifest, allow_torn=(pending / "accept").is_file())
    if slot.get("offline_import_id") not in (None, manifest.get("offline_import_id")):
        raise SetupError("the local save still refers to an unfinalized operative import")
    if stage_import(data, capture, slot, pending, required=REQUIRED, declined=declined_imports(mods)):
        print("FullSolo will offer to import your online progress at the main menu")
    elif pending.is_dir():
        shutil.rmtree(pending)


def offline(mods: Path) -> None:
    clear_choice(mods)
    if not (mods / "SoloPlay").is_dir():
        raise SetupError(f"{mods / 'SoloPlay'} is missing: install SoloPlay first")
    finalize_import(mods)
    apply_import_choice(mods)
    manifest = installed_manifest(mods)
    marker = mods / "FullSoloProbe" / CAPTURE_MARKER
    requested = marker.is_file()
    source = newest_capture(mods, marker.stat().st_mtime if requested else 0)
    if manifest is None and newest_capture(mods) is None:
        # No recording at all (issue #27): a new account from the game's cache. The next online start still
        # records the account, since no recorded build is installed (needs_capture).
        cache = cache_data.cache_file(mods)
        print(f"No recording of your account: building the offline data for a new account from {cache}")
        try:
            install_from_cache(mods, cache)
        except (OSError, ValueError, sqlite3.Error) as error:
            raise SetupError(f"FullSoloOffline has no offline data and {error}: " + RECORD_AGAIN) from error
        manifest = installed_manifest(mods)
        marker.unlink(missing_ok=True)
        requested = False
    if source and manifest and not requested:
        since = manifest.get("game_data_capture_mtime_ns", manifest.get("capture_mtime_ns", 0))
        if source.stat().st_mtime_ns < since:
            source = None
    try:
        if source is not None:
            # A recording replaces a cache account without progress whole (build refuses one with progress).
            build(mods, source, False, keep_account=manifest is not None and not from_cache(manifest))
            manifest = installed_manifest(mods)
        elif requested:
            raise CaptureError("no capture was recorded after online (Play online)")
    except CaptureError as error:
        name = source.name if source else "The recording"
        if manifest is None:
            raise SetupError(f"{name} is unusable ({error}): " + RECORD_AGAIN) from error
        print(f"Warning: {name} is unusable ({error}). Keeping the offline data from {data_source(manifest)}.")
        source = None
    else:
        if requested:
            (mods / "FullSoloOffline" / INSTALLED_BUILD).write_text(
                marker.read_text(encoding="utf-8"), encoding="utf-8"
            )
            marker.unlink()
    if manifest is None:
        raise SetupError("FullSoloOffline has no offline data: " + RECORD_AGAIN.replace(" again", ""))
    if source is None:
        install_mod(mods, "FullSoloOffline")
    check_save(mods, manifest)
    save = mods / SAVE
    if not save.exists():
        save.mkdir()
        (save / MARKER).write_text(MARKER_CONTENT, encoding="utf-8")
        print(f"Created the local save in {save}")
    if source is not None:
        try:
            offer_import(mods, manifest, source)
        except (SetupError, ValueError, KeyError) as error:
            print(f"Warning: could not offer an operative import ({error})")
    install_mod(mods, CONTROL)
    set_load_order(mods, ["FullSoloOffline", "SoloPlay", CONTROL])
    print(
        "Next: start Darktide from Steam, online or in its offline mode. Run online (Play online) before playing "
        "online again."
    )


def status(mods: Path) -> None:
    """Prints what the next start of Darktide does and the step to take before it."""
    game = mods.parent
    switched_on = mods_switched_on(game)
    order = load_order(mods)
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
    if manifest and from_cache(manifest):
        print(f"Offline data: a new account from the game's cache, item catalogue {manifest['catalogue_version']}")
    elif manifest:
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
    choice = read_choice(mods)
    if choice in CHOICES:
        print(f"Chosen in game for the next start: {CHOICES[choice]}, which the launch option applies")
    print(f"Launch option for Darktide in Steam: {launch_option(game)}")
    print(f"Next: {step}")


def offline_after_update(mods: Path) -> bool:
    """Whether the next start is offline, on data recorded before the installed game build."""
    recorded = mods / "FullSoloOffline" / INSTALLED_BUILD
    build_id = steam_build(mods)
    return (
        load_order(mods)[:1] == ["FullSoloOffline"]
        and recorded.is_file()
        and build_id is not None
        and recorded.read_text(encoding="utf-8").strip() != build_id
    )


def apply_choice(mods: Path, choice: str) -> str:
    """Set up this start for `choice` ("" for none) and return the notice for the game, "" for none.

    Without a choice, an offline start on data from an older game build would end at a sign-in error, so this
    start plays online and records the account instead (needs_capture).
    """
    switch_mods_on(mods.parent)
    if choice == "offline":
        offline(mods)
        return "FullSolo: this start plays offline."
    if not choice:
        if not offline_after_update(mods):
            if load_order(mods)[:1] == ["FullSoloOffline"]:
                # The import parts chosen at the main menu before the game quit (early.lua show_import).
                apply_import_choice(mods)
            return ""
        online(mods)
        return (
            "FullSolo: Darktide was updated after your offline data was recorded, so this start plays online and "
            "records your account. " + RECORDING_STEP
        )
    online(mods, capture=choice == "record")
    if (mods / "FullSoloProbe" / CAPTURE_MARKER).is_file():
        return "FullSolo: this start plays online and records your account for offline play. " + RECORDING_STEP
    return "FullSolo: this start plays online."


def alert(text: str) -> None:
    """Show text on the desktop when the game cannot: FullSoloControl shows launch's report only once loaded."""
    print(text, file=sys.stderr)
    if sys.platform == "win32":
        ctypes.windll.user32.MessageBoxW(None, text, "FullSolo", 0x30)  # MB_ICONWARNING
        return
    notifier = shutil.which("notify-send")
    if notifier:
        try:
            subprocess.run([notifier, "FullSolo", text], check=False, capture_output=True, timeout=10)
        except (OSError, subprocess.SubprocessError):
            pass  # stderr above is the only other place left; the game starts either way.


def launch(game: Path | None) -> None:
    """Set up the start Steam runs next (launch_option) and leave the report FullSoloControl shows in game.

    The game starts whatever happens here, so a failure becomes the report's notice, or a desktop alert where the
    game cannot show it.
    """
    try:
        mods = mods_dir(game)
    except (SetupError, OSError) as error:
        alert(f"FullSolo could not find Darktide's mods folder: {error}. Darktide starts without FullSolo's changes.")
        return
    try:
        managed = CONTROL in load_order(mods)
    except (OSError, ValueError) as error:
        alert(f"FullSolo could not read {mods / LOAD_ORDER}: {error}. Darktide starts without FullSolo's changes.")
        return
    if not managed:
        # Only online and offline list FullSoloControl, so another load order is the player's own or a test run's
        # (tools/fullsolo-run.sh): leave it and a pending choice alone.
        print(f"FullSolo leaves this start alone: {mods / LOAD_ORDER} does not list {CONTROL}", file=sys.stderr)
        return
    choice, kind, notice = "", "ok", ""
    output = io.StringIO()
    try:
        choice = read_choice(mods)
        if choice:
            # A choice applies once: one that fails is reported, not retried at every start.
            clear_choice(mods)
        if choice and choice not in CHOICES:
            raise SetupError(f"{mods / CONTROL / NEXT_START} holds the unknown choice {choice!r}")
        with redirect_stdout(output):
            notice = apply_choice(mods, choice)
        warnings = [line for line in output.getvalue().splitlines() if line.startswith("Warning:")]
        notice = " ".join([notice, *warnings]).strip()
    except Exception as error:  # The game starts anyway, so every failure has to reach the report.
        kind = "error"
        reason = str(error) if isinstance(error, (SetupError, CaptureError)) else f"{type(error).__name__}: {error}"
        goal = f"switch this start to {CHOICES[choice]}" if choice in CHOICES else "set up this start"
        notice = (
            f"FullSolo could not {goal}: {reason}. This start plays as the previous one did. "
            "The game log has the details in its [FullSoloControl] lines."
        )
        output.write(traceback.format_exc())
    notice = " ".join(notice.split())
    report = "\n".join([f"{REPORT_HEADER} {kind}", notice, *output.getvalue().splitlines()]) + "\n"
    control = mods / CONTROL
    try:
        # The game shows the report only if FullSoloControl loads at this start.
        shown = control.is_dir() and mods_switched_on(mods.parent) and CONTROL in load_order(mods)
        if control.is_dir():
            (control / LAST_START).write_bytes(report.encode("utf-8"))
    except OSError:
        shown = False
    if notice and not shown:
        alert(notice)


def launch_option(game: Path) -> str:
    """The launch option for Darktide in Steam that runs launch before each start.

    Steam runs a Linux launch option as one /bin/sh -c script (its process list on 2026-12-12), so after
    `; %command%` the game starts even when FullSolo's folder or Python is gone. On Windows Steam starts the
    line's first program without a shell, so launch starts the game itself, and a missing FullSolo folder or
    Python keeps Darktide from starting.
    """
    python = Path(sys.executable)
    script = Path(__file__).resolve()
    if sys.platform != "win32":
        return (
            f"{shlex.quote(str(python))} {shlex.quote(str(script))} launch --game {shlex.quote(str(game))}; %command%"
        )
    windowless = python.with_name("pythonw.exe")
    if windowless.is_file():  # No console window in front of the game.
        python = windowless
    return f'"{python}" "{script}" launch --game "{game}" %command%'


def start_game(command: list[str]) -> int:
    """Run Steam's command for the game: in place of this process, or on Windows as a child it waits for."""
    if sys.platform == "win32":
        # os.execv on Windows starts the game as a new process and ends this one, the process Steam started.
        return subprocess.run(command, check=False).returncode
    os.execvp(command[0], command)


def main() -> int:
    # launch [--game DIR] [COMMAND...]: on Linux Steam's shell starts the game after it (launch_option). On Windows,
    # and in older Linux launch options, launch starts Steam's command for the game, passed through unparsed.
    if sys.argv[1:2] == ["launch"]:
        rest = sys.argv[2:]
        game = None
        if rest[:1] == ["--game"] and len(rest) > 1:
            game, rest = Path(rest[1]), rest[2:]
        launch(game)
        return start_game(rest) if rest else 0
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
    caching = commands.add_parser("cache", parents=[common], help="build a new account's data from the game's cache")
    caching.add_argument("--cache", type=Path, help=f"the game's {cache_data.CACHE_NAME} (default: found from --game)")
    caching.add_argument("--out", type=Path, help="only write the data to this folder under local/, for packaging")
    syncing = commands.add_parser("sync-operative", parents=[common], help="import one operative's online progress")
    syncing.add_argument("name", metavar="NAME", help="the operative's exact name in the capture")
    syncing.add_argument("--capture", type=Path, help="capture file (default: the newest in mods/FullSoloProbe)")
    args = parser.parse_args()
    try:
        if args.command == "cache" and args.out:
            # Packaging needs the game folder only to find the cache.
            dataset = cache_data.build(args.cache or cache_data.cache_file(mods_dir(args.game)), args.out)
            print(f"Next: make package-offline OFFLINE_DATA={dataset}")
            return 0
        mods = mods_dir(getattr(args, "game", None))
        if args.command == "build":
            build(mods, args.capture, args.new_save)
            print("Next: run offline (Play offline)")
        elif args.command == "cache":
            finalize_import(mods)
            install_from_cache(mods, args.cache or cache_data.cache_file(mods))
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
    except (SetupError, CaptureError, OSError, ValueError, KeyError, sqlite3.Error) as error:
        print(f"fullsolo: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

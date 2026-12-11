#!/usr/bin/env python3
"""Re-sync the offline dataset from a newer online capture (issue #4).

game-data: merge the new capture's game data into a base dataset; account and operative data stay
from the base, so the local save, bound to the base's capture_sha256, keeps its progress.
hub: take only the hub circumstance from a capture or a FullSoloProbe record of an online session that
entered the Mourningstar (issue #22); everything else stays the base's.
full: extract the new capture alone; the old save stays in its run's evidence directory.
"""

import argparse
import hashlib
import json
import re
import shutil
import sys
import tempfile
from collections.abc import Iterable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from extract_local_data import LOCAL, REPOSITORY, UUID, extract, local_path

# Entries the server owns and a newer capture replaces: store rotations, the item catalogue, crafting
# costs and settings, game and session settings, game version status, currencies, campaigns, Havoc
# settings, experience tables and the hub circumstance the hub server synced. Mastery and penance tracks
# with the account's track state also come from the newer capture; the adapter serves saved weapon
# mastery over it without lowering it. Every other entry describes the account or its operatives, the
# captured Havoc state (havoc_latest, havoc_summary, havoc_status, havoc_orders) included: it seeds the
# save's first Havoc order, so it stays with the save's base.
GAME_DATA = {
    "master_items_metadata",
    "master_items_download",
    "master_items",
    "crafting_costs",
    "crafting_trait_costs",
    "crafting_mastery_settings",
    "game_settings",
    "session_settings",
    "version_status",
    "currencies",
    "campaigns",
    "havoc_settings",
    "experience_table_character",
    "experience_table_account",
    "mastery_tracks",
    "track_states",
    "hub_circumstance",
}
# Game data a newer capture replaces only when it holds it; otherwise the base's entry stays. The hub
# circumstance comes from the hub server's sync (mechanism_hub.lua:399-409), and the player tool's online
# capture quits at the operative selection, before the hub.
OPTIONAL_GAME_DATA = {"hub_circumstance"}
HUB_CIRCUMSTANCE = "hub_circumstance.json"
STOREFRONT = re.compile(r"storefront_[A-Za-z0-9_]+\.([0-9a-f-]{36})")
ACCOUNT_PATH = re.compile(rf"/data/({UUID.pattern})/account")


def entry_name(filename: str) -> str:
    return filename.removesuffix(".json")


def is_game_data(filename: str) -> bool:
    name = entry_name(filename)
    return name in GAME_DATA or name.startswith(("storefront_", "track_"))


def read_json(path: Path) -> Any:
    with path.open(encoding="utf-8") as source:
        return json.load(source)


def described(name: str) -> str:
    """An entry name with its operative id replaced, for messages."""
    return re.sub(r"\.[0-9a-f-]{36}$", ".<operative>", name)


def dataset_account(dataset: Path, manifest: dict) -> str:
    """The account an extracted capture belongs to: the signed-in subject, or for a FullSoloProbe record,
    which keeps no promise results and so no sign-in (early.lua PROMISE_SAMPLES), the id in the path of
    GET /data/<account>/account."""
    authentication = dataset / "authentication.json"
    if authentication.is_file():
        return read_json(authentication)["sub"].lower()
    entry = manifest["files"].get("account.json")
    match = entry and ACCOUNT_PATH.fullmatch(urlsplit(entry["request_path"]).path)
    if not match:
        raise ValueError("the new capture names no account")
    return match.group(1).lower()


def merge_game_data(base: Path, capture: Path, out: Path, hub_only: bool = False) -> Path:
    """Write <base hash>+<new hash>/ under `out`: the base with the new capture's game data, or with
    `hub_only` with just its hub circumstance."""
    out = local_path(out)
    manifest_path = base / "manifest.json"
    if not manifest_path.is_file():
        raise ValueError("base has no manifest.json")
    base_manifest = read_json(manifest_path)
    account = dataset_account(base, base_manifest)
    operatives = {character["id"].lower() for character in read_json(base / "characters.json")["characters"]}
    LOCAL.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as scratch:
        extract(capture, Path(scratch))
        (new,) = Path(scratch).iterdir()
        new_manifest = read_json(new / "manifest.json")
        if dataset_account(new, new_manifest) != account:
            raise ValueError("the new capture belongs to another account")
        new_files = {name: entry for name, entry in new_manifest["files"].items() if is_game_data(name)}
        base_game_data = {name for name in base_manifest["files"] if is_game_data(name)}
        if hub_only:
            if HUB_CIRCUMSTANCE not in new_files:
                raise ValueError(
                    "the new capture holds no hub sync: its session never entered the Mourningstar, "
                    "or its FullSoloProbe predates the hub record"
                )
            # The entry names its source, since the manifest's game-data source stays the base's.
            new_files = {
                HUB_CIRCUMSTANCE: dict(new_files[HUB_CIRCUMSTANCE], source_capture=new_manifest["source_capture"])
            }
            base_game_data &= {HUB_CIRCUMSTANCE}
        # Storefronts of operatives the base lacks (created online after it) have no character,
        # wallet or gear offline; Router.validate refuses entries keyed by an unknown operative.
        dropped = sorted(
            name
            for name in new_files
            if (match := STOREFRONT.fullmatch(entry_name(name))) and match.group(1) not in operatives
        )
        for name in dropped:
            del new_files[name]
        # Optional entries the new capture lacks stay the base's, like account and operative files.
        kept = {name for name in base_game_data - new_files.keys() if entry_name(name) in OPTIONAL_GAME_DATA}
        base_game_data -= kept
        missing = sorted({described(entry_name(name)) for name in base_game_data - new_files.keys()})
        if missing:
            raise ValueError("the new capture lacks game data the base has: " + ", ".join(missing))
        files = {name: entry for name, entry in base_manifest["files"].items() if name not in base_game_data}
        files.update(new_files)
        base_hash, new_hash = base_manifest["capture_sha256"], new_manifest["capture_sha256"]
        if hub_only:
            game_data = {
                key: base_manifest[key]
                for key in ("game_version", "game_data_source_capture", "game_data_capture_sha256")
                if key in base_manifest
            }
        else:
            game_data = {
                "game_version": new_manifest["game_version"],
                "game_data_source_capture": new_manifest["source_capture"],
                "game_data_capture_sha256": new_hash,
            }
        destination = local_path(out / f"{base_hash[:12]}+{new_hash[:12]}")
        if destination.exists():
            raise ValueError(f"{destination} exists; remove it to merge again")
        sources = {name: (new if name in new_files else base) / name for name in sorted(files)}
        for name in sources:
            local_path(destination / name)
        manifest = {
            "source_capture": base_manifest["source_capture"],
            # The save binding (early.lua:172, save.lua:46): progress stays the base capture's.
            "capture_sha256": base_hash,
            "base_manifest_sha256": base_manifest["manifest_sha256"],
            "extracted_at": base_manifest["extracted_at"],
            "merged_at": datetime.now(UTC).isoformat(),
            "records_read": base_manifest["records_read"],
            **game_data,
            "files": files,
        }
        # The extractor's fingerprint: canonical manifest content before adding its own digest.
        canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        manifest["manifest_sha256"] = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
        destination.mkdir(parents=True)
        for name, source in sources.items():
            shutil.copyfile(source, local_path(destination / name))
        with local_path(destination / "manifest.json").open("w", encoding="utf-8") as output:
            json.dump(manifest, output, ensure_ascii=False, indent=2)
            output.write("\n")
    if hub_only:
        print(
            f"Took the hub circumstance {read_json(destination / HUB_CIRCUMSTANCE)['circumstance_name']} "
            f"from {capture.name}; kept every other file: {destination}"
        )
        return destination
    replaced = len(base_game_data)
    print(
        f"Replaced {replaced} game-data files, added {len(new_files) - replaced}, "
        f"kept {len(files) - len(new_files)} account and operative files, "
        f"dropped {len(dropped)} storefronts of operatives the base lacks: {destination}"
    )
    return destination


def master_id(item: Any) -> str | None:
    instance = item.get("masterDataInstance") if isinstance(item, dict) else None
    master = instance.get("id") if isinstance(instance, dict) else None
    return master if isinstance(master, str) else None


def unavailable_items(dataset: Path, states: Iterable[Any] = ()) -> dict[str, int]:
    """Master ids the dataset's catalogue lacks that its captured gear or a saved state's gear uses (purchased,
    created, penance reward and bought cosmetic gear; sacrificed gear aside), with their gear counts. A game
    patch removed or renamed these items; the adapter keeps the gear in the save and does not serve it until a
    catalogue holds the item again (router.lua catalogued, issue #4). A saved weapon skin or trinket
    (weapon_skins, weapon_trinkets) names the master of gear the account holds, which is counted as that gear."""
    catalogue = read_json(dataset / "master_items_download.json")
    gear: dict[str, str | None] = {}
    for page in sorted(dataset.glob("gear_page_*.json")):
        embedded = read_json(page).get("_embedded")
        items = embedded.get("items") if isinstance(embedded, dict) else None
        for item in items if isinstance(items, list) else []:
            if isinstance(item, dict) and isinstance(item.get("uuid"), str):
                gear[item["uuid"]] = master_id(item)
    removed: set[str] = set()
    for state in states:
        if not isinstance(state, dict):
            continue
        added = state.get("gear_added")
        for uuid, item in added.items() if isinstance(added, dict) else ():
            gear[uuid] = master_id(item)
        created = state.get("created")
        for entry in created.values() if isinstance(created, dict) else ():
            owned = entry.get("gear") if isinstance(entry, dict) else None
            for uuid, item in owned.items() if isinstance(owned, dict) else ():
                gear[uuid] = master_id(item)
        penances = state.get("penances")
        for field in ("claimed", "track"):
            maps = penances.get(field) if isinstance(penances, dict) else None
            for minted in maps.values() if isinstance(maps, dict) else ():
                for uuid, master in minted.items() if isinstance(minted, dict) else ():
                    gear[uuid] = master if isinstance(master, str) else None
        cosmetics = state.get("cosmetics")
        for uuid, master in cosmetics.items() if isinstance(cosmetics, dict) else ():
            gear[uuid] = master if isinstance(master, str) else None
        sacrificed = state.get("gear_removed")
        removed.update(sacrificed if isinstance(sacrificed, dict) else ())
    counts: dict[str, int] = {}
    for uuid, master in gear.items():
        if master is not None and uuid not in removed and not isinstance(catalogue.get(master), dict):
            counts[master] = counts.get(master, 0) + 1
    return dict(sorted(counts.items()))


def report_unavailable(dataset: Path, states: Iterable[Any] = ()) -> None:
    missing = unavailable_items(dataset, states)
    if missing:
        print(
            f"The game data lacks {len(missing)} item(s) that {sum(missing.values())} owned gear item(s) use. "
            "FullSolo keeps that gear in the save and does not serve it until a later capture has the item "
            "again: " + ", ".join(f"{master} ({count})" for master, count in missing.items())
        )


def full(capture: Path, out: Path) -> None:
    extract(capture, out)
    with capture.open("rb") as source:
        destination = local_path(out) / hashlib.file_digest(source, "sha256").hexdigest()[:12]
    print(
        "The old save stays in its run's evidence directory (evidence/<date>-<label>/save/); "
        "a save bound to another capture is refused at startup, not overwritten."
    )
    print(f"Package: make package-offline OFFLINE_DATA={destination.relative_to(REPOSITORY)}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    game_data = modes.add_parser("game-data", help="replace game data, keep account and operatives")
    game_data.add_argument("--base", type=Path, required=True, help="dataset directory the save is bound to")
    game_data.add_argument("capture", type=Path)
    game_data.add_argument("--out", type=Path, default=LOCAL / "data")
    everything = modes.add_parser("full", help="extract the new capture alone")
    everything.add_argument("capture", type=Path)
    everything.add_argument("--out", type=Path, default=LOCAL / "data")
    hub = modes.add_parser("hub", help="take only the hub circumstance from a capture or a FullSoloProbe record")
    hub.add_argument("--base", type=Path, required=True, help="dataset directory the save is bound to")
    hub.add_argument("capture", type=Path)
    hub.add_argument("--out", type=Path, default=LOCAL / "data")
    args = parser.parse_args()
    try:
        if args.mode in ("game-data", "hub"):
            destination = merge_game_data(args.base, args.capture, args.out, hub_only=args.mode == "hub")
            report_unavailable(destination)
            print(f"Package: make package-offline OFFLINE_DATA='{destination.relative_to(REPOSITORY)}'")
        else:
            full(args.capture, args.out)
    except (OSError, ValueError, TypeError, KeyError) as error:
        print(f"Re-sync failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

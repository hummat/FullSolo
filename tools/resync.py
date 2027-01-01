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
from bisect import bisect_right
from collections.abc import Iterable
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

from extract_local_data import LOCAL, REPOSITORY, UUID, extract, gear_chain, local_path, redacted_paths

# Entries the server owns and a newer capture replaces: store rotations, the item catalogue, crafting
# costs and settings, game and session settings, game version status, currencies, campaigns, Havoc
# settings, experience tables and the hub circumstance the hub server synced. Track definitions and the
# aggregate track states also come from the newer capture. Individual track states already in the base
# stay there: saved claims and progress are relative to them. The blessing sticker book (account_traits)
# records mastery points spent; online ranks only ever get added, and the save keeps blessings bought
# offline as bits over it. Every other entry describes the account or its
# operatives, the captured Havoc state (havoc_latest, havoc_summary, havoc_status, havoc_orders) included:
# it seeds the save's first Havoc order, so it stays with the save's base.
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
    "account_traits",
    "track_states",
    "hub_circumstance",
    "expedition_tracks",
}
# Game data a newer capture replaces only when it holds it; otherwise the base's entry stays. The hub
# circumstance comes from the hub server's sync (mechanism_hub.lua:399-409), and the player tool's online
# capture quits at the operative selection, before the hub. FullSoloProbe's record files hold no sticker
# book.
OPTIONAL_GAME_DATA = {"hub_circumstance", "account_traits", "expedition_tracks"}
# The operative-menu capture never opens stores or the Expedition terminal that requests layouts and
# global stats. Keep those responses when a new capture did not ask for them.
OPTIONAL_GAME_DATA_PREFIXES = ("storefront_", "track_layout_", "global_stats_")
HUB_CIRCUMSTANCE = "hub_circumstance.json"
STOREFRONT = re.compile(r"storefront_[A-Za-z0-9_]+\.([0-9a-f-]{36})")
ACCOUNT_PATH = re.compile(rf"/data/({UUID.pattern})/account")
GEAR_PAGE = re.compile(r"gear_page_[0-9a-f]+\.json")
# Currencies earned in play (wallet_settings.lua:5-28,40-71 at 7c172513). Aquilas (:29-39) are bought with
# money; their recorded balance stays.
EARNED_CURRENCIES = ("credits", "marks", "plasteel", "diamantine")
# The account's penance stats and completions. The save's own penance stats replace the captured ones
# (router_reads.lua penances overlay), so a stat that also advanced offline keeps its offline count.
PENANCE_FILES = ("stats.json", "commendations.json")
# The penance track (achievements_manager.lua:679) and its state, whose xp the served penance xp starts from
# (router_penances.lua penance_xp).
PENANCE_TRACK = "track_dec942ce-b6ba-439c-95e2-022c5d71394d.json"
PENANCE_TRACK_STATE = "track_state_dec942ce-b6ba-439c-95e2-022c5d71394d.json"
# Part of a staged import's id. Raise it when the staging rules change, so that an update stages a pending
# import again; 2 since fit_penances, 3 since build-only offers.
IMPORT_RULES = 3
# An operative's look and loadout in its record. The Barber, the inventory and the talent view change these
# without earning experience.
BUILD_FIELDS = ("inventory", "vocation", "character_height", "body_build")
# The account's online Havoc state, which seeds the save's first Havoc order (havoc.lua Havoc.seed).
HAVOC_FILES = ("havoc_latest.json", "havoc_summary.json", "havoc_status.json", "havoc_orders.json")


def game_data_destination(base_manifest: dict, new_hash: str, out: Path) -> Path:
    hashes = [base_manifest["capture_sha256"][:12], new_hash[:12]]
    if "operative_sync" in base_manifest:
        # A cached pre-sync game-data merge would restore the old operative snapshots.
        hashes.append(base_manifest["manifest_sha256"][:12])
    return out / "+".join(hashes)


def entry_name(filename: str) -> str:
    return filename.removesuffix(".json")


def is_game_data(filename: str) -> bool:
    name = entry_name(filename)
    return name in GAME_DATA or name.startswith(("storefront_", "track_", "global_stats_"))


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


def merge_game_data(
    base: Path, capture: Path, out: Path, hub_only: bool = False, *, required: tuple[str, ...] = ()
) -> Path:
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
        require_entries(new, required)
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
        # A newer personal track state can invalidate claims already saved offline. Keep the base
        # state for existing tracks and take the new capture's state only for tracks without one.
        kept = {name for name in base_game_data if name.startswith("track_state_")}
        for name in kept:
            new_files.pop(name, None)
        kept.update(
            name
            for name in base_game_data - new_files.keys()
            if entry_name(name) in OPTIONAL_GAME_DATA or name.startswith(OPTIONAL_GAME_DATA_PREFIXES)
        )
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
                for key in (
                    "game_version",
                    "game_data_source_capture",
                    "game_data_capture_sha256",
                    "game_data_capture_mtime_ns",
                )
                if key in base_manifest
            }
        else:
            game_data = {
                "game_version": new_manifest["game_version"],
                "game_data_source_capture": new_manifest["source_capture"],
                "game_data_capture_sha256": new_hash,
                "game_data_capture_mtime_ns": new_manifest["capture_mtime_ns"],
            }
        destination = local_path(game_data_destination(base_manifest, new_hash, out))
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
            **({"capture_mtime_ns": base_manifest["capture_mtime_ns"]} if "capture_mtime_ns" in base_manifest else {}),
            "merged_at": datetime.now(UTC).isoformat(),
            "records_read": base_manifest["records_read"],
            **game_data,
            **({"operative_sync": base_manifest["operative_sync"]} if "operative_sync" in base_manifest else {}),
            **{
                key: base_manifest[key]
                for key in ("offline_import_id", "offline_import_capture_sha256")
                if key in base_manifest
            },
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
        f"kept {len(files) - len(new_files)} base files, "
        f"dropped {len(dropped)} storefronts of operatives the base lacks: {destination}"
    )
    return destination


def list_field(body: object, field: str) -> list[dict]:
    value = body.get(field) if isinstance(body, dict) else None
    if value == {}:  # capture.lua writes empty Lua tables as objects.
        return []
    if not isinstance(value, list) or not all(isinstance(item, dict) for item in value):
        raise ValueError(f"capture has no complete {field} list")
    return value


def own_roster(dataset: Path, manifest: dict, account: str) -> dict:
    source = manifest["files"].get("characters.json", {})
    if source.get("kind") != "http" or urlsplit(source.get("request_path", "")).path.lower() != (
        f"/data/{account}/characters"
    ):
        raise ValueError("the capture lacks the account's own operative list")
    return read_json(dataset / "characters.json")


def gear_pages(dataset: Path, files: dict) -> dict[str, dict]:
    return {name: read_json(dataset / name) for name in sorted(files) if GEAR_PAGE.fullmatch(name)}


def gear_items(page: dict) -> list[dict]:
    return list_field(page.get("_embedded", {}), "items")


def equipped(character: dict) -> set[str]:
    """The gear an inventory holds. The save keeps a slot the player emptied as false (router_writes.lua:76-90)."""
    inventory = character.get("inventory", {})
    if not isinstance(inventory, dict) or not all(
        isinstance(uuid, str) or uuid is False for uuid in inventory.values()
    ):
        raise ValueError("the capture has an invalid operative inventory")
    return {uuid for uuid in inventory.values() if uuid is not False}


def account_gear(dataset: Path, manifest: dict, account: str) -> dict[str, dict]:
    pages = gear_pages(dataset, manifest["files"])
    return {
        item["uuid"]: item for page in gear_chain(pages, manifest["files"], account) for item in gear_items(pages[page])
    }


def build_digest(character: dict, gear: dict[str, dict]) -> str:
    """A digest of an operative's look, loadout, talents and the crafting and appearance of its equipped gear."""
    build = [
        [character.get(field) for field in BUILD_FIELDS],
        [[uuid, gear.get(uuid, {}).get("masterDataInstance")] for uuid in sorted(equipped(character))],
    ]
    return hashlib.sha256(json.dumps(build, sort_keys=True).encode()).hexdigest()


def reset_operative(
    state: dict, operative: str, refreshed: dict[str, dict], dropped: set[str], *, build_only: bool = False
) -> None:
    """Clear the operative's own deltas and unhide it; keep selection, purchases and account progress.

    With `build_only`, clear only its look, loadout and talents, and keep its offline progress.

    Gear overlays stay on offline-only gear. Online gear takes the capture's crafting, appearance and
    ownership; remove overlays for that gear and gear no longer present. Keep the other operatives'
    overlays, local creations, mission counter, legal, mastery, penances, blessings and Havoc.
    """
    progress = ("progression", "wallets", "narrative", "contracts", "campaigns", "difficulty", "deleted")
    for field in ("characters",) if build_only else ("characters", *progress):
        if field in state:
            state[field].pop(operative, None)
    added = state.get("gear_added", {})
    cosmetics = state.get("cosmetics", {})
    for uuid, item in refreshed.items():
        if uuid in added and added[uuid]["characterId"] != operative:
            raise ValueError("captured gear conflicts with another operative's offline gear")
        if uuid in cosmetics and cosmetics[uuid] != master_id(item):
            raise ValueError("captured gear conflicts with an offline cosmetic")
        added.pop(uuid, None)
        cosmetics.pop(uuid, None)
    for field in ("gear_crafted", "gear_removed", "weapon_skins", "weapon_trinkets"):
        overlay = state.get(field, {})
        for uuid in refreshed.keys() | dropped:
            overlay.pop(uuid, None)


def merge_operative(
    base: Path,
    capture: Path,
    out: Path,
    name: str,
    state: dict,
    *,
    operative_id: str | None = None,
    extracted: Path | None = None,
    build_only: bool = False,
) -> Path:
    """Replace one captured operative and update its save deltas; preserve the base binding and game data.

    With `build_only`, take only its BUILD_FIELDS and gear, and keep its recorded and offline progress.
    """
    out = local_path(out)
    manifest = read_json(base / "manifest.json")
    account = dataset_account(base, manifest)
    roster = own_roster(base, manifest, account)
    characters = list_field(roster, "characters")
    base_ids = {character["id"] for character in characters}
    LOCAL.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as scratch:
        if extracted is None:
            extract(capture, Path(scratch))
            (new,) = Path(scratch).iterdir()
        else:
            new = extracted
        newer = read_json(new / "manifest.json")
        if dataset_account(new, newer) != account:
            raise ValueError("the new capture belongs to another account")
        online = own_roster(new, newer, account)
        key, value = ("name", name) if operative_id is None else ("id", operative_id)
        matching = [character for character in list_field(online, "characters") if character.get(key) == value]
        if len(matching) != 1:
            problem = "no operative has" if not matching else "more than one operative has"
            raise ValueError(f"{problem} the name {name!r} in the account's capture")
        (character,) = matching
        operative = character.get("id")
        if not isinstance(operative, str) or not UUID.fullmatch(operative) or operative == account:
            raise ValueError("the captured operative has no valid id")
        created = state.get("created", {})
        if operative in created:
            raise ValueError("the captured operative's id conflicts with an operative created offline")
        if operative not in base_ids or operative in state.get("deleted", {}):
            slots = read_json(base / "account.json").get("characterSlots")
            used = len(base_ids - state.get("deleted", {}).keys()) + len(created)
            if not isinstance(slots, int) or used >= slots:
                raise ValueError("the offline account has no free operative slot")
        if build_only:
            (recorded,) = (entry for entry in characters if entry["id"] == operative)
            character = {key: value for key, value in recorded.items() if key not in BUILD_FIELDS} | {
                key: character[key] for key in BUILD_FIELDS if key in character
            }
        roster["characters"] = [character if entry["id"] == operative else entry for entry in characters]
        if operative not in base_ids:
            roster["characters"].append(character)
        if "progression.json" not in newer["files"]:
            raise ValueError("the capture lacks the account's operative progression")
        progression = read_json(base / "progression.json")
        incoming = list_field(progression if build_only else read_json(new / "progression.json"), "progressionInfo")
        levels = [level for level in incoming if level.get("id") == operative]
        if len(levels) > 1:
            raise ValueError("the capture lists more than one progression record for the operative")
        progression["progressionInfo"] = [
            level for level in list_field(progression, "progressionInfo") if level.get("id") != operative
        ] + levels

        files = manifest["files"]
        suffix = f".{operative.lower()}.json"
        # Each account-scoped operative response is copied as recorded. Store rotations are game data, so the
        # base's stay; merge_game_data dropped those of an operative the base lacked, so they come with it here.
        per_operative = {
            entry: info
            for entry, info in newer["files"].items()
            if not build_only
            and entry.endswith(suffix)
            and (
                entry not in files
                if entry.startswith("storefront_")
                else not is_game_data(entry)
                and urlsplit(info.get("request_path", "")).path.lower().startswith(f"/data/{account}/characters/")
            )
        }
        expected = {entry for entry in files if entry.startswith("character_") and entry.endswith(suffix)}
        missing = expected.union({f"character_narrative{suffix}"}) - per_operative.keys()
        if missing and not build_only:
            raise ValueError(
                "the capture lacks operative data: " + ", ".join(sorted(described(entry_name(e)) for e in missing))
            )

        pages = gear_pages(base, files)
        base_chain = gear_chain(pages, files, account)
        new_pages = gear_pages(new, newer["files"])
        slots = equipped(character)
        refreshed = {}
        for page in gear_chain(new_pages, newer["files"], account):
            for item in gear_items(new_pages[page]):
                uuid, owner = item.get("uuid"), item.get("characterId")
                if owner != operative and uuid not in slots:
                    continue
                if not isinstance(uuid, str) or owner not in (operative, account, None) or master_id(item) is None:
                    raise ValueError("the capture has invalid or foreign operative gear")
                if uuid in refreshed:
                    raise ValueError("the capture lists the operative's gear more than once")
                refreshed[uuid] = item
        if slots - refreshed.keys():
            raise ValueError("the capture lacks the operative's equipped gear")

        # An old captured item can still be equipped by someone else or carry offline crafting.
        kept = set()
        for other in [*characters, *(entry["character"] for entry in created.values())]:
            if other.get("id") != operative:
                kept.update(equipped(other))
        for id, other in state.get("characters", {}).items():
            if id != operative:
                kept.update(equipped(other))
        kept.update(state.get("gear_crafted", {}).keys() - state.get("gear_removed", {}).keys())
        dropped = set()
        present = set()
        changed = {"characters.json": roster, "progression.json": progression}
        for page, body in pages.items():
            old_items = gear_items(body)
            items = []
            for item in old_items:
                uuid = item.get("uuid")
                if uuid in refreshed:
                    if item.get("characterId") not in (None, account, operative):
                        raise ValueError("the capture would replace another operative's gear")
                    present.add(uuid)
                    items.append(refreshed[uuid])
                elif item.get("characterId") != operative or uuid in kept:
                    items.append(item)
                else:
                    dropped.add(uuid)
            if page == base_chain[-1]:
                # Another base page can already hold the same gear. Add new gear after visiting all pages.
                body["_embedded"]["items"] = items
                changed[page] = body
            elif items != old_items:
                body["_embedded"]["items"] = items
                changed[page] = body
        pages[base_chain[-1]]["_embedded"]["items"].extend(
            item for uuid, item in refreshed.items() if uuid not in present
        )
        reset_operative(state, operative, refreshed, dropped, build_only=build_only)

        manifest["files"] = dict(
            files, **{entry: dict(info, source_capture=capture.name) for entry, info in per_operative.items()}
        )
        for entry, body in changed.items():
            manifest["files"][entry] = dict(files[entry], redacted_fields=redacted_paths(body, entry))
        base_fingerprint = manifest.pop("manifest_sha256")
        manifest["base_manifest_sha256"] = base_fingerprint
        manifest["merged_at"] = datetime.now(UTC).isoformat()
        manifest["operative_sync"] = {"source_capture": capture.name, "capture_sha256": newer["capture_sha256"]}
        canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        manifest["manifest_sha256"] = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
        branch = hashlib.sha256(f"{base_fingerprint}:{operative}".encode()).hexdigest()[:12]
        destination = local_path(out / f"{manifest['capture_sha256'][:12]}+{newer['capture_sha256'][:12]}+op-{branch}")
        if destination.exists():
            raise ValueError(f"{destination} exists; remove it to sync again")
        staged = Path(scratch) / "merged"
        staged.mkdir()
        for entry in manifest["files"]:
            target = local_path(staged / entry)
            if entry not in changed:
                shutil.copyfile((new if entry in per_operative else base) / entry, target)
        for entry, body in {**changed, "manifest.json": manifest}.items():
            (staged / entry).write_text(json.dumps(body, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        destination.parent.mkdir(parents=True, exist_ok=True)
        staged.rename(destination)
    return destination


def require_entries(dataset: Path, required: tuple[str, ...]) -> None:
    missing = [name for name in required if not (dataset / f"{name}.json").is_file()]
    if missing:
        raise ValueError("it lacks " + ", ".join(missing))


def character_progress(dataset: Path) -> dict[str, dict]:
    result = {}
    for entry in list_field(read_json(dataset / "progression.json"), "progressionInfo"):
        if entry.get("type") == "character" and isinstance(entry.get("id"), str):
            if entry["id"] in result:
                raise ValueError("the capture lists an operative's progression twice")
            result[entry["id"]] = entry
    return result


def account_changes(
    dataset: Path, new: Path, newer: dict, account: str, state: dict
) -> tuple[dict[str, Any], dict[str, Any], set[str]]:
    """What the online account gained since `dataset`'s recording, for the import popup: earned currency,
    gear new to the account, penance progress, and Havoc while the save has no Havoc of its own.

    Returns the popup summary, the changed files' bodies and the names copied whole from the new capture.
    A saved offline balance moves by the online gain or loss, never below zero; offline earnings stay.
    Gear changed online on an operative the import does not replace keeps its offline state. The offline
    penances fit the online ones (fit_penances), or the penance progress stays offline.
    """
    manifest = read_json(dataset / "manifest.json")
    files = manifest["files"]
    summary: dict[str, Any] = {}
    changed: dict[str, Any] = {}
    copied: set[str] = set()

    wallets = read_json(dataset / "account_wallets.json")
    online = {
        wallet.get("balance", {}).get("type"): wallet
        for wallet in list_field(read_json(new / "account_wallets.json"), "wallets")
    }
    gains = {}
    for wallet in list_field(wallets, "wallets"):
        kind = wallet.get("balance", {}).get("type")
        if kind not in EARNED_CURRENCIES or kind not in online:
            continue
        before, after = wallet["balance"].get("amount"), online[kind]["balance"].get("amount")
        if type(before) is not int or type(after) is not int:
            raise ValueError("the capture has an invalid wallet balance")
        if after != before:
            gains[kind] = after - before
            wallet["balance"]["amount"] = after
            if "lastTransactionId" in online[kind]:
                wallet["lastTransactionId"] = online[kind]["lastTransactionId"]
    if gains:
        changed["account_wallets.json"] = wallets
        summary["currencies"] = gains
        for owner, saved in state.get("wallets", {}).items():
            if owner.lower() != account:
                continue
            for kind, gain in gains.items():
                amount = saved.get(kind, {}).get("amount")
                if type(amount) is int:
                    saved[kind]["amount"] = max(0, amount + gain)

    pages = gear_pages(dataset, files)
    last = gear_chain(pages, files, account)[-1]
    present = {item.get("uuid") for body in pages.values() for item in gear_items(body)}
    roster = {character["id"] for character in list_field(own_roster(dataset, manifest, account), "characters")}
    owners = {None, account} | (roster - state.get("deleted", {}).keys())
    new_pages = gear_pages(new, newer["files"])
    added = []
    for page in gear_chain(new_pages, newer["files"], account):
        for item in gear_items(new_pages[page]):
            uuid = item.get("uuid")
            if uuid in present or item.get("characterId") not in owners:
                continue
            if not isinstance(uuid, str) or master_id(item) is None:
                raise ValueError("the capture has invalid account gear")
            present.add(uuid)
            added.append(item)
    if added:
        pages[last]["_embedded"]["items"].extend(added)
        changed[last] = pages[last]
        summary["items"] = len(added)

    def differing(names: tuple[str, ...]) -> set[str]:
        return {
            name
            for name in names
            if name in newer["files"] and (name not in files or read_json(dataset / name) != read_json(new / name))
        }

    penances = differing(PENANCE_FILES)
    if penances and (track := fit_penances(dataset, new, files, newer["files"], state)) is not None:
        copied |= penances
        changed.update(track)
        summary["penances"] = True
    havoc = differing(HAVOC_FILES) if "havoc" not in state else set()
    if havoc:
        copied |= havoc
        summary["havoc"] = True
    return summary, changed, copied


def fit_penances(dataset: Path, new: Path, files: dict, new_files: dict, state: dict) -> dict[str, Any] | None:
    """Fit the save's offline penances to the online penance files an import copies.

    The save may list as completed only mission penances the data holds incomplete (router_penances.lua
    penance_problem), so a penance completed both offline and online leaves the list. The online track state
    replaces the base's. A save that claimed track tiers takes only its xp, since those claims follow the base's
    last claimed tier (merge_game_data). The online xp need not hold the scores of penances the account
    completed online yet: a recording of 2026-12-20 held two such, at the xp of the base.

    Returns the changed penance track state by name, or None to keep the offline penances where the adapter
    would refuse the fitted save: a dropped penance had its reward claimed offline, a kept one is no mission
    penance online, or the served xp no longer reaches a track tier claimed offline.
    """
    saved = state.get("penances", {})
    completed = saved.get("completed", {})
    source = new if "commendations.json" in new_files else dataset
    penances = {
        entry.get("id"): entry for entry in list_field(read_json(source / "commendations.json"), "commendations")
    }
    both = {penance for penance in completed if penances.get(penance, {}).get("complete") is True}
    kept = [penances.get(penance, {}) for penance in completed if penance not in both]
    if both & saved.get("claimed", {}).keys() or any(entry.get("trigger") != "server" for entry in kept):
        return None
    changed = {}
    if PENANCE_TRACK_STATE in files:
        track = read_json(dataset / PENANCE_TRACK_STATE)
        online = read_json(new / PENANCE_TRACK_STATE) if PENANCE_TRACK_STATE in new_files else None
        base_xp, xp = track_xp(track), track_xp(online)
        if xp is None or xp < (base_xp or 0):
            # Without a usable online xp, the scores of the dropped penances would leave the served xp.
            if both:
                return None
        elif not saved.get("track"):
            if online != track:
                changed[PENANCE_TRACK_STATE] = online
        else:
            tiers = read_json(dataset / PENANCE_TRACK)["tiers"]
            if xp + sum(entry.get("score", 0) for entry in kept) < tiers[max(map(int, saved["track"]))]["xpLimit"]:
                return None
            if xp != base_xp:
                track["track"]["state"]["xpTracked"] = xp
                changed[PENANCE_TRACK_STATE] = track
    for penance in both:
        del completed[penance]
    return changed


def track_xp(body: Any) -> int | None:
    """The xp of a captured track state, 0 before the first (router_progress.lua track_progress), or None
    without a state."""
    track = body.get("track") if isinstance(body, dict) else None
    state = track.get("state") if isinstance(track, dict) else None
    return state.get("xpTracked", 0) if isinstance(state, dict) else None


def stage_import(
    base: Path,
    capture: Path,
    slot: dict,
    destination: Path,
    *,
    required: tuple[str, ...],
    declined: dict | None = None,
) -> bool:
    """Prepare a pending import without changing the installed dataset or save.

    The popup offers each operative and the account changes as separate choices (early.lua show_import).
    An operative with more online experience is offered whole. One with the same experience and another look,
    loadout or crafting online is offered as a build alone, which keeps its offline progress.
    `declined` holds what the player declined before (fullsolo.py apply_import_choice): operatives by id with
    the online experience or the build (build_digest) they had then, and the account changes by the capture's
    digest. A declined part stays out until a newer capture changes it: more online experience, another build,
    or another capture for the account.
    """
    declined = declined or {}
    declined_operatives = declined.get("operatives", {})
    manifest = read_json(base / "manifest.json")
    account = dataset_account(base, manifest)
    if account != slot["account_sub"].lower() or manifest["capture_sha256"] != slot["capture_sha256"]:
        raise ValueError("the import base does not match the local save")
    with capture.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    if digest == manifest.get("offline_import_capture_sha256"):
        return False
    parts = json.dumps(declined, sort_keys=True, separators=(",", ":"))
    source_id = f"{IMPORT_RULES}:{manifest['manifest_sha256']}:{digest}:{slot['generation']}:{parts}"
    token = hashlib.sha256(source_id.encode()).hexdigest()
    pending = destination / "pending.json"
    if pending.is_file() and not (destination / "choice.json").exists():
        try:
            if read_json(pending).get("id") == token:
                return True
        except (ValueError, AttributeError):
            pass

    LOCAL.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=LOCAL) as scratch:
        work = Path(scratch)
        extract(capture, work)
        (new,) = work.iterdir()
        require_entries(new, required)
        newer = read_json(new / "manifest.json")
        if dataset_account(new, newer) != account:
            raise ValueError("the new capture belongs to another account")
        local_roster = list_field(own_roster(base, manifest, account), "characters")
        online_roster = {entry["id"]: entry for entry in list_field(own_roster(new, newer, account), "characters")}
        offline_progress = character_progress(base)
        online_progress = character_progress(new)
        curve_file = base / "experience_table_character.json"
        curve = read_json(curve_file).get("levelCurve", []) if curve_file.is_file() else []
        state = slot["state"]
        base_gear, online_gear = account_gear(base, manifest, account), account_gear(new, newer, account)
        deleted = state.get("deleted", {}).keys()
        summary = []
        dataset = base
        for character in local_roster:
            operative = character["id"]
            online = online_roster.get(operative)
            level = online_progress.get(operative, {})
            local = offline_progress.get(operative, {})
            old_xp, new_xp = local.get("currentXp", 0), level.get("currentXp")
            if online is None or type(new_xp) is not int or type(old_xp) is not int or new_xp < old_xp:
                continue
            build = None
            if new_xp == old_xp:
                build = build_digest(online, online_gear)
                if (
                    operative in deleted
                    or build == build_digest(character, base_gear)
                    # A recording cut off between the two lists can miss new gear.
                    or not equipped(online) <= online_gear.keys()
                ):
                    continue
            if declined_operatives.get(operative) == (build or new_xp):
                continue
            offline_level = local.get("currentLevel", 1)
            # The save holds the operative's experience only once it earned some offline; an import clears it
            # (reset_operative), so this is progress since the data's recording or the last import.
            saved_xp = state.get("progression", {}).get(operative, {}).get("currentXp")
            if saved_xp is not None and curve:
                offline_level = max(offline_level, bisect_right(curve, saved_xp))
            summary.append(
                {
                    "id": operative,
                    "name": online["name"],
                    "archetype": online["archetype"],
                    "offline_level": offline_level,
                    "online_level": level["currentLevel"],
                    "online_xp": new_xp,
                    "offline_progress": type(saved_xp) is int and saved_xp > old_xp,
                    **({"build": build} if build else {}),
                }
            )
            merged = merge_operative(
                dataset,
                capture,
                work,
                online["name"],
                state,
                operative_id=operative,
                extracted=new,
                build_only=build is not None,
            )
            if dataset != base:
                shutil.rmtree(dataset)
            dataset = merged
        if declined.get("account") == digest:
            gains, changed, copied = {}, {}, set()
        else:
            gains, changed, copied = account_changes(dataset, new, newer, account, state)
        if not summary and not gains:
            return False
        if gains:
            if dataset == base:
                dataset = work / "account"
                shutil.copytree(base, dataset)
            updated = read_json(dataset / "manifest.json")
            for name in copied:
                shutil.copyfile(new / name, dataset / name)
                updated["files"][name] = dict(newer["files"][name], source_capture=capture.name)
            for name, body in changed.items():
                (dataset / name).write_text(json.dumps(body, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
                updated["files"][name] = dict(updated["files"][name], redacted_fields=redacted_paths(body, name))
            (dataset / "manifest.json").write_text(json.dumps(updated, ensure_ascii=False) + "\n", encoding="utf-8")

        updated = read_json(dataset / "manifest.json")
        updated.pop("manifest_sha256")
        updated["offline_import_id"] = token
        updated["offline_import_capture_sha256"] = digest
        canonical = json.dumps(updated, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        updated["manifest_sha256"] = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
        (dataset / "manifest.json").write_text(json.dumps(updated, ensure_ascii=False) + "\n", encoding="utf-8")
        with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
            staging = Path(temp) / destination.name
            shutil.copytree(dataset, staging / "data")
            metadata = {
                "id": token,
                "base_manifest_sha256": manifest["manifest_sha256"],
                "manifest_sha256": updated["manifest_sha256"],
                "capture_sha256": slot["capture_sha256"],
                "account_sub": slot["account_sub"],
                "base_generation": slot["generation"],
                "operatives": summary,
                "account": gains,
                # The recording a partial choice is staged again from (fullsolo.py apply_import_choice).
                "source_capture": capture.name,
                "source_sha256": digest,
            }
            (staging / "state.json").write_text(json.dumps(state, allow_nan=False) + "\n", encoding="utf-8")
            (staging / "pending.json").write_text(json.dumps(metadata, allow_nan=False) + "\n", encoding="utf-8")
            if destination.exists():
                shutil.rmtree(destination)
            staging.rename(destination)
    return True


def master_id(item: Any) -> str | None:
    instance = item.get("masterDataInstance") if isinstance(item, dict) else None
    master = instance.get("id") if isinstance(instance, dict) else None
    return master if isinstance(master, str) else None


def unavailable_items(dataset: Path, states: Iterable[Any] = ()) -> dict[str, int]:
    """Master ids the dataset's catalogue lacks that its captured gear or a saved state's gear uses (purchased,
    created, penance reward and bought cosmetic gear; sacrificed gear aside), with their gear counts. A game
    patch removed or renamed these items; the adapter keeps the gear in the save and does not serve it until a
    catalogue holds the item again (router_progress.lua catalogued, issue #4). A saved weapon skin or trinket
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

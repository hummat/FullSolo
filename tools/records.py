#!/usr/bin/env python3
"""Archive FullSoloProbe record-mode files and summarise their economy data.

archive: copy new or grown <game>/mods/FullSoloProbe/record-*.jsonl into local/records/.
summary: print one JSON document aggregating missions (end-of-round reports), the mission
board, storefronts, crafting and contracts. The summary never contains UUIDs; account
names, character names and wallet balances are not copied.
"""

import argparse
import json
import os
import re
import shutil
import statistics
import sys
import tempfile
from pathlib import Path
from typing import Any, TypeGuard
from urllib.parse import urlsplit

REPOSITORY = Path(__file__).resolve().parents[1]
LOCAL = REPOSITORY / "local"
RECORDS = LOCAL / "records"
DEFAULT_GAME = Path.home() / ".local/share/Steam/steamapps/common/Warhammer 40,000 DARKTIDE"
# capture.lua:10 writes to "./../mods/FullSoloProbe/" relative to the game's binaries directory.
PROBE_DIR = Path("mods") / "FullSoloProbe"
UUID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
ACCOUNT_SEGMENT = re.compile(r"^/data/(" + UUID.pattern + r")/")
STOREFRONT = re.compile(r"/store/storefront/([A-Za-z0-9_]+)")
# Crafting.* posts to url_builder("/crafting") under the "account" HAL link (crafting.lua:10-14,
# backend_utilities.lua:237-242, the root link "{accountSub}/account" at :263-265).
CRAFTING = re.compile(r"/data/<id>/account/crafting")
# Contracts.get_current_contract (contracts.lua:6-11): <characters link>/<character>/contracts/current.
CONTRACT = re.compile(r"/data/<id>/characters/<id>/contracts/current")
WALLETS = re.compile(r"/data/<id>/(?:account|characters/<id>)/wallets")


# --- archive ---------------------------------------------------------------------------------


def local_path(path: Path) -> Path:
    """Resolve path and refuse anything outside the repository's local/ directory."""
    resolved = path.resolve()
    if not resolved.is_relative_to(LOCAL):
        raise ValueError("output must resolve inside the repository's local/ directory")
    return resolved


def archive(game: Path, destination: Path = RECORDS) -> list[tuple[str, str]]:
    """Copy new or grown record files; return (action, file name) pairs.

    A destination that equals its source is skipped and one that is a byte prefix of its
    source (the game kept writing) is replaced. Any other difference fails the whole run
    before anything is written, so an archived record is never overwritten by another one.
    """
    probe = game / PROBE_DIR
    if not probe.is_dir():
        raise ValueError(f"no FullSoloProbe directory at {probe}")
    sources = sorted(probe.glob("record-*.jsonl"))
    plan = []
    conflicts = []
    for source in sources:
        target = local_path(destination / source.name)
        if not target.exists():
            plan.append(("copied", source, target))
            continue
        old, new = target.read_bytes(), source.read_bytes()
        if old == new:
            plan.append(("skipped", source, target))
        elif len(old) < len(new) and new.startswith(old):
            plan.append(("replaced", source, target))
        else:
            conflicts.append(source.name)
    if conflicts:
        raise ValueError("archived record differs from its source and is not a prefix of it: " + ", ".join(conflicts))
    destination.mkdir(parents=True, exist_ok=True)
    for action, source, target in plan:
        if action == "skipped":
            continue
        # Copy beside the target, then rename, so a failed copy never leaves a truncated archive.
        handle, temporary = tempfile.mkstemp(dir=destination, prefix=".partial-")
        os.close(handle)
        try:
            shutil.copyfile(source, temporary)
            os.replace(temporary, target)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
    return [(action, source.name) for action, source, _ in plan]


# --- reading records -------------------------------------------------------------------------


def read_records(path: Path) -> list[dict]:
    """Parse one JSONL record; a cut-off last line (record still being written) is dropped."""
    lines = path.read_bytes().split(b"\n")
    records = []
    for index, line in enumerate(lines):
        if not line.strip():
            continue
        try:
            records.append(json.loads(line))
        except json.JSONDecodeError:
            if index == len(lines) - 1:
                print(f"{path.name}: ignoring incomplete last line", file=sys.stderr)
                continue
            raise
    records.sort(key=lambda record: record.get("seq", 0))
    return records


def response_body(record: dict) -> object | None:
    """The body of a successful HTTP record, or None (errors, CDN downloads, non-2xx)."""
    data = record.get("data")
    if record.get("kind") != "http" or not isinstance(data, dict) or data.get("ok") is not True:
        return None
    value = data.get("value")
    if not isinstance(value, dict):
        return None
    status = value.get("status")
    if status is not None and not 200 <= int(status) < 300:
        return None
    return value.get("body")


def request_path(record: dict) -> str:
    """The request path with every UUID replaced by <id>, query dropped."""
    return UUID.sub("<id>", urlsplit(record.get("path", "")).path)


def as_list(value: object) -> list:
    """Lua encodes an empty array as {} (seen for storefront personal/public); treat it as []."""
    return value if isinstance(value, list) else []


def scrub(value: object) -> object:
    """Copy JSON data with every UUID in strings and keys replaced by <id>."""
    if isinstance(value, dict):
        return {UUID.sub("<id>", str(key)): scrub(item) for key, item in value.items()}
    if isinstance(value, list):
        return [scrub(item) for item in value]
    if isinstance(value, str):
        return UUID.sub("<id>", value)
    return value


def is_id_key(key: str) -> bool:
    return key == "id" or key.endswith("Id") or key.endswith("_id")


def scalars(table: dict) -> dict:
    """Scalar fields of a table, minus identifier keys, UUIDs scrubbed."""
    return {
        key: scrub(value) for key, value in table.items() if not isinstance(value, (dict, list)) and not is_id_key(key)
    }


def spread(values: list) -> dict:
    return {"min": min(values), "median": statistics.median(values), "max": max(values)}


def overrides_fields(overrides: object) -> dict:
    """Rarity and item level as stored in gear/offer overrides (dummy_session_report.lua:219-223)."""
    if not isinstance(overrides, dict):
        return {}
    return {key: overrides[key] for key in ("rarity", "itemLevel", "baseItemLevel") if key in overrides}


# --- end-of-round reports --------------------------------------------------------------------


def is_eor(body: object) -> TypeGuard[dict]:
    """GameplaySession polls /gameplay/sessions/<id> and then GETs that body's _links.eor.href
    (gameplay_session.lua:24-44, backend_utilities.lua:128-177); ProgressionManager reads
    body.eor with .mission and .team.participants (progression_manager.lua:95-108,735-746).
    The href is server-provided, so the report is recognised by that shape."""
    if not isinstance(body, dict) or not isinstance(body.get("eor"), dict):
        return False
    eor = body["eor"]
    return isinstance(eor.get("mission"), dict) and isinstance(eor.get("team"), dict)


def mission_won(mission: dict, participant: dict) -> bool | None:
    """mission.win (dummy_session_report.lua:19), else the "mission" session statistic's
    win:<bool> specifier (progression_manager.lua:547-581, session_stat_events.lua:30)."""
    if isinstance(mission.get("win"), bool):
        return mission["win"]
    for stat in as_list(participant.get("sessionStatistics")):
        if isinstance(stat, dict) and stat.get("typePath") == "mission":
            for specifier in stat.get("sessionValue") or {}:
                for part in specifier.split("|"):
                    if part.startswith("win:"):
                        return part == "win:true"
    return None


def participant_rewards(participant: dict) -> dict:
    """XP, currencies, items and level-ups of one participant (progression_manager.lua:789-798
    for XP deltas, :857-917 for reward cards; card shapes from dummy_session_report.lua:70-266)."""
    xp = {}
    levels = {}
    for stats in as_list(participant.get("progression")):
        if isinstance(stats, dict) and stats.get("type") in ("character", "account"):
            xp[stats["type"]] = stats.get("currentXp", 0) - stats.get("startXp", 0)
            levels[stats["type"]] = {"start": stats.get("startLevel"), "current": stats.get("currentLevel")}
    currencies: dict[str | None, int] = {}
    xp_cards = 0
    items = []
    level_ups = []
    for card in as_list(participant.get("rewardCards")):
        if not isinstance(card, dict):
            continue
        card_items = []
        for reward in as_list(card.get("rewards")):
            if not isinstance(reward, dict):
                continue
            kind = reward.get("rewardType")
            # The game shows reward.amount (amount_gained, progression_manager.lua:875), not details.total.
            if kind == "currency":
                currency = reward.get("currency")
                currencies[currency] = currencies.get(currency, 0) + reward.get("amount", 0)
            elif kind == "xp":
                xp_cards += reward.get("amount", 0)
            if "masterId" in reward:
                item = {"card": card.get("kind"), "reward_type": kind, "master_id": reward["masterId"]}
                item.update(overrides_fields(reward.get("overrides")))
                card_items.append(item)
        items.extend(card_items)
        if card.get("kind") == "levelUp":
            level_ups.append(
                {
                    "target": card.get("target"),
                    "level": card.get("level"),
                    "items": [item["master_id"] for item in card_items],
                }
            )
    return {
        "xp_gained": xp,
        "levels": levels,
        "xp_reward_cards": xp_cards,
        "currencies": currencies,
        "items": items,
        "level_ups": level_ups,
    }


def summarise_eor(record: dict, body: dict, accounts: set[str]) -> dict:
    eor = body["eor"]
    mission = eor["mission"]
    participants = [entry for entry in as_list(eor["team"].get("participants")) if isinstance(entry, dict)]
    # The game picks the participant whose accountId equals the local player's
    # (progression_manager.lua:205-208,735-746); the record names that account in /data/<id>/ paths.
    local = [entry for entry in participants if str(entry.get("accountId", "")).lower() in accounts]
    if not local and len(participants) == 1:
        local = participants
    participant = local[0] if len(local) == 1 else None
    details = scalars(mission)
    game_mode = mission.get("gameModeDetails")
    if isinstance(game_mode, dict):
        details["gameModeDetails"] = scalars(game_mode)
    details["sideMissions"] = [scalars(side) for side in as_list(mission.get("sideMissions")) if isinstance(side, dict)]
    result = {
        "seq": record.get("seq"),
        "path": request_path(record),
        "mission": details,
        "participants": len(participants),
    }
    if participant is None:
        result["local_participant"] = None
        return result
    result["win"] = mission_won(mission, participant)
    result.update(participant_rewards(participant))
    return result


# --- other sections --------------------------------------------------------------------------


def summarise_board(missions: dict[str, dict]) -> dict:
    """Credits/xp offered per challenge and circumstance over unique mission-board entries."""
    groups: dict[str, dict[str, list]] = {"by_challenge": {}, "by_circumstance": {}}
    extra: dict[str, list] = {}
    categories: dict[str, int] = {}
    flags: dict[str, int] = {}
    for mission in missions.values():
        for group, key in (
            ("by_challenge", mission.get("challenge")),
            ("by_circumstance", mission.get("circumstance")),
        ):
            groups[group].setdefault(str(key), []).append(mission)
        for kind, reward in (mission.get("extraRewards") or {}).items():
            extra.setdefault(kind, []).append(reward)
        category = str(mission.get("category"))
        categories[category] = categories.get(category, 0) + 1
        for flag in mission.get("flags") or {}:
            name = UUID.sub("<id>", flag)
            flags[name] = flags.get(name, 0) + 1

    def offered(entries: list[dict]) -> dict:
        return {
            "missions": len(entries),
            "credits": spread([entry.get("credits", 0) for entry in entries]),
            "xp": spread([entry.get("xp", 0) for entry in entries]),
        }

    result: dict[str, dict] = {
        group: {key: offered(entries) for key, entries in sorted(table.items())} for group, table in groups.items()
    }
    result["extra_rewards"] = {kind: offered(entries) for kind, entries in sorted(extra.items())}
    result["categories"] = dict(sorted(categories.items()))
    result["flags"] = dict(sorted(flags.items()))
    return result


def store_offer(section: str, offer: dict) -> dict:
    description = offer.get("description") or {}
    price = (offer.get("price") or {}).get("amount") or {}
    result = {
        "section": section,
        "price_type": price.get("type"),
        "price": price.get("amount"),
        "master_id": scrub(description.get("id")),
        "type": description.get("type"),
        "rotation": description.get("rotation"),
        "sku": scrub((offer.get("sku") or {}).get("internalName")),
    }
    result.update(overrides_fields(description.get("overrides")))
    if description.get("properties"):
        result["properties"] = scrub(description["properties"])
    return result


def wallet_amounts(body: dict) -> dict[tuple[str, str], int]:
    """(owner, currency) -> balance; kept in memory only to derive crafting costs."""
    amounts = {}
    for wallet in as_list(body.get("wallets")):
        balance = wallet.get("balance") if isinstance(wallet, dict) else None
        if isinstance(balance, dict) and "type" in balance:
            amounts[(str(wallet.get("owner")), balance["type"])] = balance.get("amount", 0)
    return amounts


def crafted_item(item: object) -> dict:
    """Gear entries as in /account/gear: masterDataInstance.{id, overrides} (crafting.lua:18-22)."""
    if not isinstance(item, dict):
        return {}
    instance = item.get("masterDataInstance") or {}
    overrides = instance.get("overrides") or {}
    result = {"master_id": scrub(instance.get("id"))}
    result.update(overrides_fields(overrides))
    for kind in ("traits", "perks"):
        if overrides.get(kind):
            result[kind] = [
                scrub({key: entry.get(key) for key in ("id", "rarity", "value") if key in entry})
                for entry in as_list(overrides[kind])
                if isinstance(entry, dict)
            ]
    return result


def summary(files: list[Path]) -> dict:
    sections: dict[str, dict[str, Any]] = {
        name: {"sources": set()} for name in ("missions", "mission_board", "stores", "crafting", "contracts")
    }
    eors = []
    board: dict[str, dict] = {}
    board_responses = 0
    stores: dict[str, dict] = {}
    crafting = []
    contracts: dict[str, tuple[int, dict]] = {}
    for path in files:
        records = read_records(path)
        accounts = set()
        for record in records:
            match = ACCOUNT_SEGMENT.match(urlsplit(record.get("path", "")).path)
            if match:
                accounts.add(match.group(1).lower())
        wallets: dict[tuple[str, str], int] = {}
        pending = None  # Crafting entry waiting for the wallet refresh that follows it.
        for record in records:
            route = request_path(record)
            method = str(record.get("method", "GET")).upper()
            body = response_body(record)
            if method == "POST" and CRAFTING.fullmatch(route):
                request = record.get("request_body")
                if not isinstance(request, dict):
                    request = {}
                entry = {
                    "source": path.name,
                    "seq": record.get("seq"),
                    "op": request.get("op"),
                    "request": scrub({key: value for key, value in request.items() if key != "op"}),
                }
                if isinstance(body, dict):
                    entry["items"] = [crafted_item(item) for item in as_list(body.get("items"))]
                    entry["traits"] = [crafted_item(item) for item in as_list(body.get("traits"))]
                    entry["response_keys"] = sorted(key for key in body if key != "_links")
                else:
                    entry["error"] = True
                entry["wallet_change"] = {}
                pending = (entry, dict(wallets), set())
                crafting.append(entry)
                sections["crafting"]["sources"].add(path.name)
                continue
            if body is None:
                continue
            if method == "GET" and WALLETS.fullmatch(route) and isinstance(body, dict):
                amounts = wallet_amounts(body)
                if pending is not None:
                    # The crafting view refreshes wallets right after an operation
                    # (crafting_view.lua:403-446); the first refresh per wallet gives the cost.
                    entry, before, seen = pending
                    for key, amount in amounts.items():
                        if key in before and key not in seen:
                            seen.add(key)
                            delta = amount - before[key]
                            if delta:
                                change = entry["wallet_change"]
                                change[key[1]] = change.get(key[1], 0) + delta
                wallets.update(amounts)
            elif method == "GET" and is_eor(body):
                eor = summarise_eor(record, body, accounts)
                eor["source"] = path.name
                eors.append(eor)
                sections["missions"]["sources"].add(path.name)
            elif method == "GET" and route == "/mission-board" and isinstance(body, dict):
                board_responses += 1
                for mission in as_list(body.get("missions")):
                    if isinstance(mission, dict):
                        board.setdefault(str(mission.get("id")), mission)
                sections["mission_board"]["sources"].add(path.name)
            elif method == "GET" and (storefront := STOREFRONT.fullmatch(route)) and isinstance(body, dict):
                name = storefront.group(1)
                store = stores.setdefault(
                    name,
                    {
                        "responses": 0,
                        "offers": {},
                        "current_rotation_end": set(),
                        "rerolls_this_rotation": set(),
                        "sources": set(),
                    },
                )
                store["responses"] += 1
                store["sources"].add(path.name)
                for field, key in (
                    ("currentRotationEnd", "current_rotation_end"),
                    ("rerollsThisRotation", "rerolls_this_rotation"),
                ):
                    if field in body:
                        store[key].add(body[field])
                for section in ("public", "personal"):
                    for offer in as_list(body.get(section)):
                        if isinstance(offer, dict):
                            store["offers"].setdefault(str(offer.get("offerId")), store_offer(section, offer))
                sections["stores"]["sources"].add(path.name)
            elif CONTRACT.fullmatch(route) and isinstance(body, dict) and isinstance(body.get("contract"), dict):
                contract = body["contract"]
                key = str(contract.get("id"))
                seq = record.get("seq", 0)
                # Keep the latest state of each contract within the files read.
                if key not in contracts or seq >= contracts[key][0]:
                    contracts[key] = (
                        seq,
                        {
                            "source": path.name,
                            **scalars(contract),
                            "reward": scrub(contract.get("reward")),
                            "reroll_cost": scrub(contract.get("rerollCost")),
                            "tasks": [
                                {
                                    "criteria": scrub(task.get("criteria")),
                                    "reward": scrub(task.get("reward")),
                                    **scalars(task),
                                }
                                for task in as_list(contract.get("tasks"))
                                if isinstance(task, dict)
                            ],
                        },
                    )
                sections["contracts"]["sources"].add(path.name)

    sections["missions"]["reports"] = eors
    sections["mission_board"].update(responses=board_responses, unique_missions=len(board), **summarise_board(board))
    sections["stores"]["storefronts"] = {
        name: {
            "responses": store["responses"],
            "sources": sorted(store["sources"]),
            "offer_count": len(store["offers"]),
            "current_rotation_end": sorted(store["current_rotation_end"]),
            "rerolls_this_rotation": sorted(store["rerolls_this_rotation"]),
            "offers": sorted(store["offers"].values(), key=lambda offer: json.dumps(offer, sort_keys=True)),
        }
        for name, store in sorted(stores.items())
    }
    sections["crafting"]["operations"] = crafting
    sections["contracts"]["contracts"] = [entry for _, entry in sorted(contracts.values(), key=lambda item: item[0])]
    for section in sections.values():
        section["sources"] = sorted(section["sources"])
    result = {"records": [path.name for path in files], **sections}
    # Fail closed: an id that slipped through any section above must not reach stdout.
    if UUID.search(json.dumps(result)):
        raise ValueError("summary would contain a UUID")
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    archive_parser = commands.add_parser("archive", help="copy new or grown records into local/records/")
    archive_parser.add_argument("--game", type=Path, default=DEFAULT_GAME, help="Darktide installation directory")
    summary_parser = commands.add_parser("summary", help="print an economy summary as JSON")
    summary_parser.add_argument("files", nargs="*", type=Path, help="record files (default: local/records/*.jsonl)")
    args = parser.parse_args()
    try:
        if args.command == "archive":
            for action, name in archive(args.game):
                print(f"{action} {name}")
        else:
            files = args.files or sorted(RECORDS.glob("*.jsonl"))
            json.dump(summary(files), sys.stdout, ensure_ascii=False, indent=2)
            sys.stdout.write("\n")
    except (OSError, ValueError, TypeError, KeyError) as error:
        print(f"records {args.command} failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Extract the captured title-to-mission data into ignored repository-local files."""

import argparse
import hashlib
import json
import re
import sys
from datetime import UTC, datetime
from pathlib import Path
from urllib.parse import SplitResult, parse_qs, parse_qsl, urlsplit

REPOSITORY = Path(__file__).resolve().parents[1]
LOCAL = REPOSITORY / "local"
UUID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
ACCOUNT_SEGMENT = re.compile(rf"/(?:v2/)?data/({UUID.pattern})(?:/|$)")
CHARACTER_SEGMENT = re.compile(r"/characters/(" + UUID.pattern + r")(?:/|$)")
STOREFRONT = re.compile(r"/store/storefront/([A-Za-z0-9_]+)")
HTTP_ENTRIES = {
    "/data/<id>/account": "account",
    "/data/<id>/account/data/core": "account_core",
    "/data/<id>/account/data/legal": "account_legal",
    "/data/<id>/account/migrations/status": "account_migrations",
    "/data/<id>/account/traits/": "account_traits",
    "/data/<id>/characters": "characters",
    "/data/<id>/progression": "progression",
    "/game-settings": "game_settings",
    "/gameplay/config/sessions": "session_settings",
    "/game-version/status": "version_status",
    "/data/account/crafting/costs": "crafting_costs",
    "/data/crafting/costs/traits/purchase": "crafting_trait_costs",
    "/data/crafting/settings/mastery": "crafting_mastery_settings",
    "/data/havoc/settings": "havoc_settings",
    "/immaterium/connectioninfo": "immaterium_connection_info",
    "/master-data/meta/items": "master_items_metadata",
    "/data/<id>/characters/<id>/data/narrative": "character_narrative",
    # The probe records the request string verbatim (FullSoloProbe capture.lua:54-66 only rewrites
    # secret query values); UrlBuilder.path concatenates "narrative|events" unescaped
    # (backend_utilities.lua:201-205, characters.lua:382), so the "|" stays raw.
    "/data/<id>/characters/<id>/data/narrative|events": "character_narrative_events",
    # Journey data (mission_board.lua:225-264,284-292, fetch_player_journey_data :336-386).
    "/data/<id>/characters/<id>/difficulty": "character_difficulty",
    "/data/<id>/characters/<id>/access": "character_access",
    "/data/<id>/characters/<id>/campaigns/player-journey/skip": "character_journey_skip",
    "/data/campaigns": "campaigns",
    "/data/<id>/characters/<id>/wallets": "character_wallets",
    "/data/<id>/account/wallets": "account_wallets",
    "/store/currencies": "currencies",
    # progression.lua:12-16; the probe reads both level curves in capture mode.
    "/data/experience-table/character": "experience_table_character",
    "/data/experience-table/account": "experience_table_account",
    # Weapon mastery and the penance track (tracks.lua:18-52,98-104, mastery_service.lua:320-431,
    # achievements_manager.lua:679-687); the probe reads them in capture mode.
    "/tracks/category/mastery": "mastery_tracks",
    "/data/<id>/trackstate": "track_states",
    "/tracks/<id>": "track",
    "/data/<id>/trackstate/<id>": "track_state",
    # The expedition terminal (issue #36; expedition_service.lua:809-982): the node-map track list and
    # each track's layout. The track's state is the track_state entry above (204 without claims).
    "/tracks/category/expedition": "expedition_tracks",
    "/tracks/<id>/graph/layout": "track_layout",
    # The account's online Havoc state (backend/havoc.lua:7-127, orders.lua:21-39); FullSoloOffline seeds
    # its first Havoc order from it (havoc.lua Havoc.seed). status/<week> is mapped below.
    "/data/<id>/havoc/latest": "havoc_latest",
    "/data/<id>/havoc/summary": "havoc_summary",
    "/data/<id>/orders/type/havoc": "havoc_orders",
}
PROMISE_ENTRIES = {
    "BackendManager.authenticate": "authentication",
    "AccountService.signin": "signin",
    "Account.get_selected_character": "selected_character",
    "ProfilesService.fetch_all_profiles": "profiles",
    "Gear.fetch": "gear",
}
DUMP_ENTRIES = {
    "master_items": "master_items",
    "local_player_profile": "local_player_profile",
}
# Values the probe reads from game state a server sent over the network, not over HTTP. The hub
# server syncs the hub circumstance (mechanism_hub.lua:43-47,399-409); FullSoloProbe records it as
# {"circumstance_name": <name>} and the adapter answers GET /hub/config with it (issue #22).
SYNC_ENTRIES = {
    "MechanismHub.rpc_sync_mechanism_data_hub": "hub_circumstance",
}
CIRCUMSTANCE = re.compile(r"[a-z0-9_]+")
# GET /data/<account>/havoc/status/<week> (backend/havoc.lua:164-184); the week id has the captured
# havocStatus.id form "<year>W<week>". One file, the newest record: the probe reads the latest week's.
HAVOC_STATUS = re.compile(r"/data/<id>/havoc/status/\d{4}W\d{2}")
# GET /data/<account>/account/statistics/expedition|campaign|<campaign>|rotation|<rotation> (account.lua:
# 204-217; expedition_service.lua:843-848 builds the path with a raw "|"), one file per rotation:
# expedition_statistics_<campaign>_<rotation>.json. Ids are alphanumeric, as recorded (CAMP004, ROT01).
EXPEDITION_STATISTICS = re.compile(
    r"/data/<id>/account/statistics/expedition\|campaign\|([A-Za-z0-9]+)\|rotation\|([A-Za-z0-9]+)"
)
# GET /globaldata/stats/<category>/all (global_stats.lua:5-9): expedition global guards name a category
# (expedition_service.lua:525-597). One file per category: global_stats_<category>.json.
GLOBAL_STATS = re.compile(r"/globaldata/stats/([a-z0-9-]+)/all")


def character_id(url: SplitResult) -> str | None:
    """The character a request names by path segment or characterId query, lowercased."""
    match = CHARACTER_SEGMENT.search(url.path)
    if match:
        return match.group(1).lower()
    query = parse_qs(url.query).get("characterId", [])
    if len(query) == 1 and UUID.fullmatch(query[0]):
        return query[0].lower()
    return None


def request_account(path: str) -> str | None:
    """The owner named in an account-scoped backend request."""
    url = urlsplit(path)
    if match := ACCOUNT_SEGMENT.match(url.path):
        return match.group(1).lower()
    if STOREFRONT.fullmatch(url.path):
        values = parse_qs(url.query).get("accountId", [])
        if len(values) == 1 and UUID.fullmatch(values[0]):
            return values[0].lower()
    return None


def select_record(record: dict) -> tuple[str, str, object] | None:
    kind = record.get("kind")
    label = record.get("label", "")
    data = record.get("data")
    if kind == "dump" and label in DUMP_ENTRIES and isinstance(data, dict):
        return DUMP_ENTRIES[label], label, data
    if kind == "sync" and label in SYNC_ENTRIES:
        # Circumstance template names are lower-case identifiers (circumstance_templates.lua).
        name = data.get("circumstance_name") if isinstance(data, dict) else None
        if isinstance(name, str) and CIRCUMSTANCE.fullmatch(name):
            return SYNC_ENTRIES[label], label, {"circumstance_name": name}
        return None
    if not isinstance(data, dict) or data.get("ok") is not True:
        return None
    value = data.get("value")
    if kind == "promise" and label in PROMISE_ENTRIES:
        return PROMISE_ENTRIES[label], label, value
    if kind != "http" or record.get("method", "GET").upper() != "GET":
        return None
    if not isinstance(value, dict):
        return None
    status = value.get("status")
    if "body" not in value:
        # tracks.lua:23-29: a track the account has no state in answers GET
        # /data/<account>/trackstate/<id>?errorOnEmpty=false with 204 and no body, which the game
        # reads as no state. An empty body reads the same; other bodiless responses are skipped.
        if (
            value.get("status") != 204
            or UUID.sub("<id>", urlsplit(record.get("path", "")).path) != "/data/<id>/trackstate/<id>"
        ):
            return None
        value = dict(value, body={})
    if status is not None and not 200 <= int(status) < 300:
        return None
    url = urlsplit(record.get("path", ""))
    path = UUID.sub("<id>", url.path)
    entry = HTTP_ENTRIES.get(path)
    if path == "/data/<id>/progression/character/<id>":
        character = url.path.rsplit("/", 1)[1].lower()
        body = value["body"]
        # progression.lua:24-56: the single GET returns the entry directly;
        # the aggregate wraps entries in progressionInfo.
        if isinstance(body, dict) and body.get("id") == character and body.get("type") == "character":
            return f"operative_progression.{character}", path, body
        return None
    if path == "/v2/data/<id>/account/gear":
        # Keep each captured pagination URL distinct, including its query.
        entry = "gear_page_" + hashlib.sha256(record["path"].encode()).hexdigest()[:12]
    if path == "/data/<id>/account/commendations":
        query = parse_qs(url.query)
        if query.get("includeStats") == ["true"]:
            entry, path = "stats", path + "?includeStats=true&includeAll=false"
        elif query.get("includeAll") == ["true"]:
            entry, path = "commendations", path + "?includeStats=false&includeAll=true"
    if label == "BackendManager.url_request" and url.path.startswith("/items/versions/"):
        entry, path = "master_items_download", "/items/versions/<version>/<catalogue>.json"
    storefront = STOREFRONT.fullmatch(url.path)
    if storefront:
        # Recorders before 1.2.2 wrote a store two requests shared a second time with "<cycle>" in its offers.
        # The adapter refuses a dataset holding one; the intact record or the adapter's own store serves instead.
        if "<cycle>" in json.dumps(value["body"]):
            return None
        entry = "storefront_" + storefront.group(1)
    if HAVOC_STATUS.fullmatch(path):
        entry = "havoc_status"
    if statistics := EXPEDITION_STATISTICS.fullmatch(path):
        entry = f"expedition_statistics_{statistics.group(1)}_{statistics.group(2)}"
    if global_stats := GLOBAL_STATS.fullmatch(path):
        entry = "global_stats_" + global_stats.group(1)
    # GET /tracks/<id> and /data/<account>/trackstate/<id> (tracks.lua:18-52) end in a track id,
    # not an operative's: one file per track, <entry>_<track uuid>.json. An underscore, because the
    # adapter reads "<entry>.<uuid>" as a per-operative entry.
    if entry in ("track", "track_state"):
        entry += "_" + url.path.rsplit("/", 1)[1].lower()
    if entry == "track_layout":
        # /tracks/<id>/graph/layout: track_layout_<track uuid>.json.
        entry += "_" + url.path.split("/")[2].lower()
    if entry:
        character = character_id(url)
        if character:
            # One file per operative: <entry>.<character uuid>.json.
            entry += "." + character
        return entry, path, value["body"]
    return None


def overlay_progression(aggregate: dict, by_owner: dict, account: str) -> None:
    body = aggregate["value"]
    entries = body.get("progressionInfo") if isinstance(body, dict) else None
    if not isinstance(entries, list):
        return
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict) or entry.get("type") != "character":
            continue
        newer = by_owner.get((f"operative_progression.{entry.get('id')}", account))
        if newer and newer["seq"] > aggregate["seq"]:
            entries[index] = newer["value"]


def gear_chain(pages: dict[str, dict], files: dict, account: str) -> list[str]:
    # Gear.fetch starts at limit=500 and follows HAL links (gear.lua:10-28,42-52).
    def key(request: str) -> tuple[str, tuple[tuple[str, str], ...]]:
        url = urlsplit(request)
        return url.path.lower(), tuple(sorted(parse_qsl(url.query, keep_blank_values=True)))

    requests = {key(files[name]["request_path"]): name for name in pages}
    route = f"/v2/data/{account}/account/gear"
    target = route, (("limit", "500"),)
    seen = set()
    chain = []
    while True:
        name = requests.get(target)
        if target[0] != route or name is None or name in seen:
            raise ValueError("the capture lacks a complete account gear listing")
        chain.append(name)
        seen.add(name)
        links = pages[name].get("_links")
        if not isinstance(links, dict):
            raise ValueError("the capture lacks gear pagination links")
        if "next" not in links:
            return chain
        following = links["next"]
        if not isinstance(following, dict) or not isinstance(following.get("href"), str):
            raise ValueError("the capture has an invalid next gear page")
        target = key(following["href"])


def redacted_paths(value: object, entry: str, path: str = "") -> list[str]:
    """Return JSON pointers while refusing credential-like string values."""
    if isinstance(value, str):
        if value.startswith(("eyJ", "Bearer ")) or re.match(r"^i:[^:]+:.+", value):
            raise ValueError(f"credential-like value in {entry}; no files written")
        return [path] if value == "<redacted>" or re.fullmatch(r"<opaque len=\d+>", value) else []
    result = []
    if isinstance(value, dict):
        children = value.items()
    elif isinstance(value, list):
        children = enumerate(value)
    else:
        return result
    for key, child in children:
        pointer = str(key).replace("~", "~0").replace("/", "~1")
        result.extend(redacted_paths(child, entry, path + "/" + pointer))
    return result


def local_path(path: Path) -> Path:
    resolved = path.resolve()
    if not resolved.is_relative_to(LOCAL):
        raise ValueError("output must resolve inside the repository's local/ directory")
    return resolved


def extract(capture: Path, out: Path) -> None:
    out = local_path(out)
    digest = hashlib.sha256()
    by_owner = {}
    signed_in = set()
    records = 0
    with capture.open("rb") as source:
        for line in source:
            digest.update(line)
            records += 1
            record = json.loads(line)
            chosen = select_record(record)
            if chosen is None:
                continue
            entry, key, value = chosen
            owner = request_account(record["path"]) if record["kind"] == "http" else None
            if entry == "authentication":
                subject = value.get("sub") if isinstance(value, dict) else None
                if not isinstance(subject, str) or not UUID.fullmatch(subject):
                    raise ValueError("the capture has no valid sign-in account")
                signed_in.add(subject.lower())
            previous = by_owner.get((entry, owner))
            if previous is None or record["seq"] > previous["seq"]:
                by_owner[entry, owner] = {
                    "seq": record["seq"],
                    "kind": record["kind"],
                    "label": record["label"],
                    "key": key,
                    "value": value,
                }
                if record["kind"] == "http":
                    # BackendManager.update resolves value directly (backend_manager.lua:110-113).
                    # Consumers read status/body; latency is exposed too. Never export headers.
                    response = record["data"]["value"]
                    by_owner[entry, owner]["envelope"] = {
                        field: response[field] for field in ("status", "response_time") if field in response
                    }
                    by_owner[entry, owner]["request_path"] = record["path"]
    if not by_owner:
        raise ValueError("capture contains no selected successful records")
    # Record mode omits promise results, so use its account GET. Backend calls can request another
    # account's operative as well (characters.lua:147-150).
    accounts = signed_in or {owner for entry, owner in by_owner if entry == "account" and owner}
    if len(accounts) != 1:
        raise ValueError("the capture does not identify a single signed-in account")
    (account,) = accounts
    selected = {entry: value for (entry, owner), value in by_owner.items() if owner is None}
    selected.update(
        (entry, value)
        for (entry, owner), value in by_owner.items()
        if owner == account and not entry.startswith("operative_progression.")
    )
    if "progression" in selected:
        overlay_progression(selected["progression"], by_owner, account)
    # A recording that listed the gear twice keeps the first listing's later pages under their own
    # cursors. Only the newest listing's chain stays, so the router finds its one last page.
    pages = {entry: source["value"] for entry, source in selected.items() if entry.startswith("gear_page_")}
    if pages:
        for entry in pages.keys() - set(gear_chain(pages, selected, account)):
            del selected[entry]
    status = selected.get("version_status")
    game_version = parse_qs(urlsplit(status["request_path"]).query).get("gameVersion", [None])[0] if status else None
    profile = selected.get("local_player_profile")
    if profile is not None and "loadout" in profile["value"]:
        selected["loadout_items"] = dict(profile, value=profile["value"]["loadout"])
    sha256 = digest.hexdigest()
    destination = local_path(out / sha256[:12])
    files = {}
    for entry, source in sorted(selected.items()):
        filename = entry + ".json"
        local_path(destination / filename)
        files[filename] = {key: source[key] for key in ("seq", "kind", "label", "key")}
        files[filename]["redacted_fields"] = redacted_paths(source["value"], entry)
        if source["kind"] == "http":
            redacted_paths(source["request_path"], entry)
            redacted_paths(source["envelope"], entry)
            files[filename]["request_path"] = source["request_path"]
            files[filename]["envelope"] = source["envelope"]
    local_path(destination / "manifest.json")
    manifest = {
        "source_capture": capture.name,
        "capture_sha256": sha256,
        "capture_mtime_ns": capture.stat().st_mtime_ns,
        "extracted_at": datetime.now(UTC).isoformat(),
        "game_version": game_version,
        "records_read": records,
        "files": files,
    }
    # Fingerprint the canonical manifest content before adding its own digest.
    canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    manifest["manifest_sha256"] = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
    destination.mkdir(parents=True, exist_ok=True)
    for entry, source in sorted(selected.items()):
        with local_path(destination / (entry + ".json")).open("w", encoding="utf-8") as output:
            json.dump(source["value"], output, ensure_ascii=False, indent=2)
            output.write("\n")
    with local_path(destination / "manifest.json").open("w", encoding="utf-8") as output:
        json.dump(manifest, output, ensure_ascii=False, indent=2)
        output.write("\n")
    print(f"Read {records} records; wrote {len(files)} data files and 1 manifest: {destination}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    parser.add_argument("--out", type=Path, default=REPOSITORY / "local" / "data")
    args = parser.parse_args()
    try:
        extract(args.capture, args.out)
    except (OSError, ValueError, TypeError, KeyError) as error:
        print(f"Extraction failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

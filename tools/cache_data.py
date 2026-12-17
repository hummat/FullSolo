#!/usr/bin/env python3
"""Build FullSoloOffline data for a new account from the game's HTTP cache, without a recording (issue #27).

The game keeps backend responses in http_cache.db (SQLite, table resources). Which responses it holds varies
by install. This reads the game data the adapter needs from it (the item catalogue, crafting costs, game and
session settings and whatever else is cached) and adds FullSolo's own account: no operatives, nothing
owned, zero wallets. The output has the format extract_local_data.py writes, <entry>.json files and
manifest.json, so the adapter, the installer and `make package-offline` take it unchanged.
"""

import argparse
import hashlib
import json
import os
import re
import sqlite3
import sys
import uuid
from datetime import UTC, datetime
from pathlib import Path
from urllib.parse import urlsplit

from extract_local_data import HTTP_ENTRIES, LOCAL, UUID, local_path

# Fatshark's folder for the cache under Windows' %APPDATA%; under Proton inside the game's prefix.
CACHE_FOLDER = Path("Fatshark") / "Darktide"
CACHE_NAME = "http_cache.db"
PROTON_APPDATA = Path("compatdata/1361210/pfx/drive_c/users/steamuser/AppData/Roaming")
CATALOGUE = re.compile(r"/items/versions/(\d+)/[^/]+\.json")
# Per-track GETs, one entry per track id as the extractor names them: /tracks/<id> (tracks.lua:18-52) and the
# expedition layout /tracks/<id>/graph/layout (tracks.lua:114-120).
TRACK_ENTRIES = {
    re.compile(rf"/tracks/({UUID.pattern})"): "track_",
    re.compile(rf"/tracks/({UUID.pattern})/graph/layout"): "track_layout_",
}
# The save binds to capture_sha256 (save.lua; tools/fullsolo.py check_save). Every cache dataset has the same
# synthetic value, and the account the same synthetic id, so a save started on one survives a rebuild from a
# newer cache after a game update. Real captures hash their file, so neither can collide with them.
MARKER = b"FullSolo offline data from the game's HTTP cache, format 1"
CAPTURE_SHA256 = hashlib.sha256(MARKER).hexdigest()
ACCOUNT = str(uuid.UUID(bytes=hashlib.sha256(MARKER + b"|account").digest()[:16], version=4))
ORIGIN = "game-cache"
# Unkeyed GETs read from the cache under the extractor's entry names. Entries the adapter cannot start
# without (router.lua Router.required) must be cached; the others are optional.
FROM_CACHE = {path: entry for path, entry in HTTP_ENTRIES.items() if "<id>" not in path}
CACHED_REQUIRED = (
    "game_settings",
    "session_settings",
    "crafting_costs",
    "crafting_trait_costs",
    "crafting_mastery_settings",
)
# Not taken from the cache: the version answer the router serves for every client version (router_claims.lua
# derived_route), and the catalogue metadata, which names the cached catalogue.
NOT_CACHED = {"version_status", "master_items_metadata", "immaterium_connection_info"}

# FullSolo's account. Operative slots: every recording held 10, a new account's count is unknown, so FullSolo
# grants 5. Wallets: the five currencies of GET /store/currencies a player earns or spends, each at zero.
CHARACTER_SLOTS = 5
CURRENCIES = ("aquilas", "credits", "diamantine", "marks", "plasteel")
# GET /data/havoc/settings as every recording of 2026-12 served it, for caches without it. Havoc.rank_system
# (havoc.lua) reads rankSystem; the server's values may change with a patch.
HAVOC_SETTINGS = {
    "rankSystem": {
        "charges": 3,
        "startingRank": 1,
        "maxRank": 40,
        "startingRankAuric": 16,
        "gapBasedPromotionRateMultiplier": [
            {"minGap": 0, "maxGap": 5, "rateMultiplier": 1},
            {"minGap": 6, "maxGap": 9, "rateMultiplier": 2},
            {"minGap": 10, "maxGap": 100, "rateMultiplier": 3},
        ],
        "baseDemotionRate": 1,
        "basePromotionRate": 1,
    },
    "minPrivateParticipants": 2,
}
# GET /data/campaigns for caches without it: the story campaigns of the online record of 2026-12-12
# (capture-120, seq 633), each mission as (mission, circumstance, mission giver, parents). A parent names a
# mission of the same campaign, or (campaign, mission) of another. The router derives story progress and the
# created operative's access list from this list (router_story.lua index_story, rule_access) and missions.lua
# the board's story entries. Later patches may add campaigns; a cache holding the list replaces this one.
CAMPAIGNS = {
    "player-journey": [
        ("km_station", "player_journey_01", "sergeant_c", []),
        ("dm_stockpile", "player_journey_02", "explicator_a", ["km_station"]),
        ("hm_cartel", "player_journey_03", "explicator_a", ["dm_stockpile"]),
        ("km_enforcer", "player_journey_04", "explicator_a", ["hm_cartel"]),
        ("cm_habs", "player_journey_05", "sergeant_a", ["km_enforcer"]),
        ("dm_propaganda", "player_journey_06_A", "explicator_a", ["cm_habs"]),
        ("hm_strain", "player_journey_07_A", "sergeant_b", ["dm_propaganda"]),
        ("fm_cargo", "player_journey_06_B", "tech_priest_b", ["cm_habs"]),
        ("core_research", "player_journey_07_B", "tech_priest_a", ["fm_cargo"]),
        ("fm_armoury", "player_journey_08", "sergeant_b", ["hm_strain", "core_research"]),
        ("cm_raid", "player_journey_09", "sergeant_a", ["fm_armoury"]),
        ("km_enforcer_twins", "player_journey_010", "explicator_a", ["cm_raid"]),
        ("fm_resurgence", "player_journey_011_A", "boon_vendor_a", ["km_enforcer_twins"]),
        ("cm_archives", "player_journey_012_A", "sergeant_a", ["fm_resurgence"]),
        ("hm_complex", "player_journey_013_A", "sergeant_a", ["cm_archives"]),
        ("dm_rise", "player_journey_011_B", "purser_a", ["km_enforcer_twins"]),
        ("km_heresy", "player_journey_014", "interrogator_a", ["hm_complex", "dm_rise"]),
    ],
    "no-mans-land": [
        ("op_train", "story_nomansland_01", "sergeant_a", [("player-journey", "cm_habs")]),
        ("lm_scavenge", "story_nomansland_02", "commissar_a", ["op_train"]),
        ("op_no_mans_land", "story_nomansland_03", "tech_priest_a", ["lm_scavenge"]),
    ],
    "spillway": [
        ("fm_cargo", "story_spillway_01", "contract_vendor_a", [("player-journey", "km_heresy")]),
        ("fm_resurgence", "story_spillway_02", "boon_vendor_s", ["fm_cargo"]),
        ("spillway", "story_spillway_03", "boon_vendor_a", ["fm_resurgence"]),
    ],
}
# The record flags the twins mission for SoloPlay's pacing override (missions.lua Missions.context).
EXTRA_FLAGS = {("player-journey", "km_enforcer_twins"): ["activate_twins-100"]}


def cache_file(mods: Path) -> Path:
    """The game's cache: in %APPDATA% on Windows, in the game's Proton prefix of its Steam library on Linux."""
    if sys.platform == "win32":
        return Path(os.environ["APPDATA"]) / CACHE_FOLDER / CACHE_NAME
    # mods is <library>/steamapps/common/<game>/mods.
    return mods.parent.parent.parent / PROTON_APPDATA / CACHE_FOLDER / CACHE_NAME


def read_cache(cache: Path) -> dict[str, tuple[str, object]]:
    """The newest cached JSON response per URL path, as {path: (url, body)}; images and other bodies are skipped."""
    if not cache.is_file():
        raise FileNotFoundError(f"the game's cache {cache} does not exist")
    connection = sqlite3.connect(f"{cache.resolve().as_uri()}?mode=ro", uri=True)
    try:
        rows = connection.execute("SELECT url, body FROM resources ORDER BY created_at, resource_id").fetchall()
    finally:
        connection.close()
    newest = {}
    for url, body in rows:
        if not isinstance(url, str) or not isinstance(body, bytes) or not body.lstrip().startswith(b"{"):
            continue
        try:
            newest[urlsplit(url).path] = (url, json.loads(body))
        except ValueError:
            continue
    return newest


def campaigns_body() -> dict:
    """GET /data/campaigns from CAMPAIGNS, in the recorded shape: each mission with its parents and children."""

    def reference(campaign: str, mission: str) -> dict:
        circumstance, giver = next((c, g) for m, c, g, _ in CAMPAIGNS[campaign] if m == mission)
        return {
            "campaign": campaign,
            "mission": mission,
            "category": "story",
            "circumstance": [circumstance],
            "missionGiver": [giver],
            "flags": [*EXTRA_FLAGS.get((campaign, mission), []), "noqp_start", f"campaign:{campaign}"],
        }

    parents = {
        (campaign, mission): [parent if isinstance(parent, tuple) else (campaign, parent) for parent in listed]
        for campaign, missions in CAMPAIGNS.items()
        for mission, _, _, listed in missions
    }
    campaigns = []
    for campaign, missions in CAMPAIGNS.items():
        entries = []
        for mission, *_ in missions:
            entry = reference(campaign, mission)
            if parents[campaign, mission]:
                entry["parents"] = [reference(*parent) for parent in parents[campaign, mission]]
            children = [child for child, listed in parents.items() if (campaign, mission) in listed]
            if children:
                entry["children"] = [reference(*child) for child in children]
            entries.append(entry)
        campaigns.append({"id": campaign, "active": True, "missions": entries})
    return {"_links": {"self": {"href": "/data/campaigns"}}, "campaigns": campaigns}


def account_entries(cached: dict[str, object]) -> dict[str, tuple[str, object]]:
    """FullSolo's new account, as {entry: (request path, body)}."""
    data = f"/data/{ACCOUNT}"
    curve = cached.get("experience_table_account")
    levels = curve.get("levelCurve") if isinstance(curve, dict) else None
    needed = levels[1] if isinstance(levels, list) and len(levels) > 1 else -1
    gear = f"/v2/data/{ACCOUNT}/account/gear?limit=500"
    return {
        "account": (
            f"{data}/account",
            {
                "sub": ACCOUNT,
                "roles": ["player"],
                "characterSlots": CHARACTER_SLOTS,
                "rename": {"optional": False, "forced": False},
                "active": True,
            },
        ),
        # A new account (state_main_menu.lua:23-43 opens the creator; the creator offers no prologue skip).
        "account_core": (
            f"{data}/account/data/core",
            {
                "data": [
                    {
                        "typePath": ["core"],
                        "value": {"has_created_first_character": False, "has_completed_onboarding": False},
                    }
                ]
            },
        ),
        # A cache exists only after an online start, where the player accepted these (state_title.lua:171-365).
        "account_legal": (
            f"{data}/account/data/legal",
            {"data": [{"typePath": ["legal"], "value": {"cross_play_support": 1, "privacy_policy": 1}}]},
        ),
        # account.lua:168-185 resolves the migration link before checking whether one is pending.
        "account_migrations": (
            f"{data}/account/migrations/status",
            {
                "_links": {"migrate": {"href": f"{data}/account/migrations"}},
                "status": {"hasPending": False, "isBlocking": False},
            },
        ),
        "account_traits": (f"{data}/account/traits/", {}),
        "account_wallets": (
            f"{data}/account/wallets",
            {
                "wallets": [
                    {"balance": {"type": currency, "amount": 0}, "lastTransactionId": 0, "owner": ACCOUNT}
                    for currency in CURRENCIES
                ]
            },
        ),
        "characters": (f"{data}/characters", {"characters": []}),
        "progression": (
            f"{data}/progression",
            {
                "progressionInfo": [
                    {
                        "id": ACCOUNT,
                        "type": "account",
                        "currentLevel": 1,
                        "currentXp": 0,
                        "currentXpInLevel": 0,
                        "neededXpForNextLevel": needed,
                        "eligibleForLevel": False,
                        "unclaimedRewards": {},
                    }
                ]
            },
        ),
        "stats": (
            f"{data}/account/commendations?includeStats=true&includeAll=false",
            {"stats": [], "commendations": []},
        ),
        "commendations": (
            f"{data}/account/commendations?includeStats=false&includeAll=true",
            {"stats": {}, "commendations": []},
        ),
        # Gear.fetch_paged reads page.size even when the inventory is empty (backend_utilities.lua:71-86).
        "gear_page_" + hashlib.sha256(gear.encode()).hexdigest()[:12]: (
            gear,
            {"_embedded": {"items": []}, "_links": {}, "page": {"size": 500}},
        ),
    }


def build(cache: Path, out: Path) -> Path:
    """Write the dataset to out/<capture hash prefix>/ and return that folder. `out` must lie in local/, which Git
    ignores, so cache data never reaches the repository."""
    out = local_path(out)
    responses = read_cache(cache)
    catalogues = [(int(match.group(1)), path) for path in responses if (match := CATALOGUE.fullmatch(path))]
    if not catalogues:
        raise ValueError(f"the game's cache {cache} holds no item catalogue")
    version, catalogue_path = max(catalogues)
    catalogue_url, catalogue = responses[catalogue_path]
    cached = {}
    sources = {}
    for path, entry in FROM_CACHE.items():
        if entry in NOT_CACHED or path not in responses:
            continue
        sources[entry] = responses[path]
        cached[entry] = responses[path][1]
    for path, (url, body) in responses.items():
        for pattern, prefix in TRACK_ENTRIES.items():
            if match := pattern.fullmatch(path):
                entry = prefix + match.group(1).lower()
                sources[entry], cached[entry] = (url, body), body
    missing = [entry for entry in CACHED_REQUIRED if entry not in cached]
    if missing:
        raise ValueError(f"the game's cache {cache} lacks " + ", ".join(missing))
    entries = {entry: (urlsplit(url).path, body) for entry, (url, body) in sources.items()}
    entries["master_items_download"] = (catalogue_url, catalogue)
    entries["master_items_metadata"] = (
        "/master-data/meta/items",
        {
            "_links": {"self": {"href": "/master-data/meta/items"}},
            "playerItems": {"version": str(version), "href": catalogue_url},
        },
    )
    entries["version_status"] = ("/game-version/status", {"allowed": True})
    entries.setdefault("havoc_settings", ("/data/havoc/settings", HAVOC_SETTINGS))
    entries.setdefault("campaigns", ("/data/campaigns", campaigns_body()))
    entries.update(account_entries(cached))
    files: dict[str, dict] = {}
    bodies: dict[str, object] = {
        "authentication": {"sub": ACCOUNT, "account_name": "FullSolo"},
        "selected_character": "",
    }
    for seq, entry in enumerate(sorted(bodies), 1):
        files[entry + ".json"] = {
            "seq": seq,
            "kind": "promise",
            "label": "FullSolo",
            "key": entry,
            "redacted_fields": [],
        }
    for seq, (entry, (path, body)) in enumerate(sorted(entries.items()), len(files) + 1):
        bodies[entry] = body
        files[entry + ".json"] = {
            "seq": seq,
            "kind": "http",
            "label": "FullSolo",
            "key": UUID.sub("<id>", urlsplit(path).path),
            "redacted_fields": [],
            "request_path": path,
            "envelope": {"status": 200},
        }
    manifest = {
        "origin": ORIGIN,
        "source_capture": CACHE_NAME,
        "capture_sha256": CAPTURE_SHA256,
        "capture_mtime_ns": 0,
        "extracted_at": datetime.now(UTC).isoformat(),
        "catalogue_version": str(version),
        "files": files,
    }
    canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    manifest["manifest_sha256"] = hashlib.sha256(canonical.encode("utf-8")).hexdigest()
    destination = local_path(out / CAPTURE_SHA256[:12])
    destination.mkdir(parents=True, exist_ok=True)
    for entry, body in bodies.items():
        with local_path(destination / (entry + ".json")).open("w", encoding="utf-8") as output:
            json.dump(body, output, ensure_ascii=False, indent=2)
            output.write("\n")
    with local_path(destination / "manifest.json").open("w", encoding="utf-8") as output:
        json.dump(manifest, output, ensure_ascii=False, indent=2)
        output.write("\n")
    print(f"Read {len(responses)} cached responses (catalogue {version}); wrote {len(files)} data files: {destination}")
    return destination


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("cache", type=Path, help=f"the game's {CACHE_NAME}")
    parser.add_argument("--out", type=Path, default=LOCAL / "data", help="folder under local/ (default local/data)")
    args = parser.parse_args()
    try:
        build(args.cache, args.out)
    except (OSError, ValueError, sqlite3.Error) as error:
        print(f"Building from the cache failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

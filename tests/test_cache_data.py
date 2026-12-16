"""cache_data builds a new account's offline data from the game's HTTP cache, in the extractor's format."""

import json
import re
import shutil
import sqlite3
import tempfile
import unittest
from pathlib import Path

import cache_data
import fullsolo
from extract_local_data import LOCAL

CATALOGUE = "https://cdn.example/items/versions/{version}/catalogue.json"
TRACK = "0b9a3f6e-1c2d-4e5f-8a9b-0c1d2e3f4a5b"


def cache_rows(version: int) -> list[tuple[str, object]]:
    """The responses one cache holds, oldest first."""
    rows = [
        (CATALOGUE.format(version=version - 1), {"weapon": {"display_name": "old"}}),
        (CATALOGUE.format(version=version), {"weapon": {"display_name": "new"}}),
        ("https://backend.example/game-settings", {"settings": 1}),
        ("https://backend.example/gameplay/config/sessions", {"session": 1}),
        ("https://backend.example/data/account/crafting/costs", {"costs": 1}),
        ("https://backend.example/data/crafting/costs/traits/purchase", {"traits": 1}),
        ("https://backend.example/data/crafting/settings/mastery", {"mastery": 1}),
        ("https://backend.example/data/experience-table/account", {"levelCurve": [0, 300, 900]}),
        (f"https://backend.example/tracks/{TRACK}", {"id": TRACK}),
        (f"https://backend.example/tracks/{TRACK}/graph/layout", {"nodes": []}),
        ("https://cdn.example/news-images/banner.png", None),
    ]
    return rows


def write_cache(path: Path, rows: list[tuple[str, object]]) -> Path:
    connection = sqlite3.connect(path)
    connection.execute(
        "CREATE TABLE resources(resource_id INT64 PRIMARY KEY, url TEXT, headers TEXT, body BLOB, "
        "created_at TIMESTAMP, max_age TIMESTAMP)"
    )
    for index, (url, body) in enumerate(rows):
        encoded = json.dumps(body).encode() if body is not None else b"\x89PNG"
        connection.execute(
            "INSERT INTO resources VALUES (?, ?, '{}', ?, ?, 0)", (index + 1, url, encoded, 1_000 + index)
        )
    connection.commit()
    connection.close()
    return path


class CacheData(unittest.TestCase):
    def setUp(self):
        LOCAL.mkdir(exist_ok=True)
        self.local = Path(tempfile.mkdtemp(dir=LOCAL))
        self.outside = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.local)
        self.addCleanup(shutil.rmtree, self.outside)

    def build(self, version: int = 7, name: str = "out", rows=None) -> Path:
        cache = write_cache(self.outside / f"{name}.db", rows if rows is not None else cache_rows(version))
        return cache_data.build(cache, self.local / name)

    def test_writes_every_required_entry_with_its_request(self):
        dataset = self.build()
        manifest = json.loads((dataset / "manifest.json").read_text())
        for entry in fullsolo.REQUIRED:
            self.assertTrue((dataset / f"{entry}.json").is_file(), entry)
            self.assertIn(f"{entry}.json", manifest["files"])
        files = manifest["files"]
        self.assertEqual(files["authentication.json"]["kind"], "promise")
        self.assertEqual(files["selected_character.json"]["kind"], "promise")
        self.assertEqual(json.loads((dataset / "selected_character.json").read_text()), "")
        for name, entry in files.items():
            if entry["kind"] == "http":
                self.assertEqual(entry["envelope"], {"status": 200}, name)
                # The catalogue is fetched from the CDN by absolute URL, every other entry by backend path.
                prefix = "https://" if name == "master_items_download.json" else "/"
                self.assertTrue(entry["request_path"].startswith(prefix), name)
        self.assertEqual(files["version_status.json"]["request_path"], "/game-version/status")
        self.assertEqual(files[f"track_{TRACK}.json"]["request_path"], f"/tracks/{TRACK}")
        self.assertEqual(files[f"track_layout_{TRACK}.json"]["request_path"], f"/tracks/{TRACK}/graph/layout")
        self.assertEqual(json.loads((dataset / "characters.json").read_text()), {"characters": []})
        core = json.loads((dataset / "account_core.json").read_text())["data"][0]["value"]
        self.assertEqual(core, {"has_created_first_character": False, "has_completed_onboarding": False})
        wallets = json.loads((dataset / "account_wallets.json").read_text())["wallets"]
        self.assertEqual({wallet["balance"]["amount"] for wallet in wallets}, {0})
        progression = json.loads((dataset / "progression.json").read_text())["progressionInfo"]
        self.assertEqual(progression[0]["neededXpForNextLevel"], 300)
        gear = [name for name in files if name.startswith("gear_page_")]
        self.assertEqual(len(gear), 1)
        self.assertIn("/account/gear?limit=500", files[gear[0]]["request_path"])

    def test_new_account_serves_migrations_and_empty_inventory_at_sign_in(self):
        dataset = self.build()
        migrations = json.loads((dataset / "account_migrations.json").read_text())
        self.assertFalse(migrations["status"]["hasPending"])
        self.assertEqual(migrations["_links"]["migrate"]["href"], f"/data/{cache_data.ACCOUNT}/account/migrations")
        (gear,) = dataset.glob("gear_page_*.json")
        inventory = json.loads(gear.read_text())
        self.assertEqual(inventory["_embedded"]["items"], [])
        self.assertEqual(inventory["page"]["size"], 500)
        self.assertNotIn("next", inventory["_links"])

    def test_the_newest_catalogue_backs_the_metadata(self):
        dataset = self.build(version=9)
        metadata = json.loads((dataset / "master_items_metadata.json").read_text())
        self.assertEqual(metadata["playerItems"], {"version": "9", "href": CATALOGUE.format(version=9)})
        self.assertNotIn("news-images", (dataset / "manifest.json").read_text())
        manifest = json.loads((dataset / "manifest.json").read_text())
        self.assertEqual(manifest["files"]["master_items_download.json"]["request_path"], CATALOGUE.format(version=9))
        catalogue = json.loads((dataset / "master_items_download.json").read_text())
        self.assertEqual(catalogue["weapon"]["display_name"], "new")

    def test_every_cache_binds_the_same_synthetic_save(self):
        first = json.loads((self.build(version=7, name="first") / "manifest.json").read_text())
        second = json.loads((self.build(version=8, name="second") / "manifest.json").read_text())
        self.assertRegex(first["capture_sha256"], r"^[0-9a-f]{64}$")
        self.assertEqual(first["capture_sha256"], cache_data.CAPTURE_SHA256)
        self.assertEqual(second["capture_sha256"], first["capture_sha256"])
        self.assertEqual(first["origin"], cache_data.ORIGIN)
        self.assertRegex(first["manifest_sha256"], r"^[0-9a-f]{64}$")

    def test_fills_what_the_cache_lacks_with_fullsolo_defaults(self):
        dataset = self.build()
        havoc = json.loads((dataset / "havoc_settings.json").read_text())
        self.assertEqual(havoc, cache_data.HAVOC_SETTINGS)
        campaigns = json.loads((dataset / "campaigns.json").read_text())["campaigns"]
        journey = next(campaign for campaign in campaigns if campaign["id"] == "player-journey")
        first = journey["missions"][0]
        self.assertEqual((first["mission"], first["circumstance"]), ("km_station", ["player_journey_01"]))
        self.assertNotIn("parents", first)
        armoury = next(mission for mission in journey["missions"] if mission["mission"] == "fm_armoury")
        self.assertEqual({parent["mission"] for parent in armoury["parents"]}, {"hm_strain", "core_research"})
        spillway = next(campaign for campaign in campaigns if campaign["id"] == "spillway")
        self.assertEqual(spillway["missions"][0]["parents"][0]["campaign"], "player-journey")

    def test_refuses_a_cache_without_the_game_data(self):
        rows = [row for row in cache_rows(7) if not row[0].endswith("/crafting/costs")]
        with self.assertRaisesRegex(ValueError, "crafting_costs"):
            self.build(rows=rows)
        with self.assertRaisesRegex(ValueError, "catalogue"):
            self.build(name="empty", rows=[])

    def test_writes_only_inside_local(self):
        cache = write_cache(self.outside / "cache.db", cache_rows(7))
        with self.assertRaises(ValueError):
            cache_data.build(cache, self.outside / "out")
        self.assertFalse((self.outside / "out").exists())

    def test_no_account_data_from_the_cache_reaches_the_dataset(self):
        rows = [*cache_rows(7), ("https://backend.example/data/someone/account", {"sub": "someone"})]
        dataset = self.build(rows=rows)
        self.assertEqual(json.loads((dataset / "account.json").read_text())["sub"], cache_data.ACCOUNT)
        self.assertIsNone(re.search("someone", (dataset / "manifest.json").read_text()))

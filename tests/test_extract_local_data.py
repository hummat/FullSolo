"""Boundary tests: the extractor writes only under local/ and refuses credential-like values."""

import hashlib
import json
import shutil
import tempfile
import unittest
from pathlib import Path

import extract_local_data as extractor

ACCOUNT = "00000000-0000-0000-0000-000000000000"
ACCOUNT_PATH = f"/data/{ACCOUNT}/account"
CHARACTERS_PATH = f"/data/{ACCOUNT}/characters/"
FIRST = "11111111-1111-1111-1111-111111111111"
SECOND = "2222aaaa-2222-2222-2222-222222222222"


def capture_line(body: object) -> str:
    return json.dumps(
        {
            "seq": 1,
            "kind": "http",
            "label": "BackendManager.title_request",
            "path": ACCOUNT_PATH,
            "method": "GET",
            "data": {"ok": True, "value": {"status": 200, "body": body}},
        }
    )


def http_record(seq: int, path: str, body: object, method: str = "GET", status: int = 200) -> str:
    return json.dumps(
        {
            "seq": seq,
            "kind": "http",
            "label": "BackendManager.title_request",
            "path": path,
            "method": method,
            "data": {"ok": True, "value": {"status": status, "body": body}},
        }
    )


class ExtractorBoundary(unittest.TestCase):
    def setUp(self):
        extractor.LOCAL.mkdir(exist_ok=True)
        self.local = Path(tempfile.mkdtemp(dir=extractor.LOCAL))
        self.outside = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.local)
        self.addCleanup(shutil.rmtree, self.outside)

    def write_capture(self, body: object) -> Path:
        capture = self.outside / "capture.jsonl"
        capture.write_text(capture_line(body) + "\n", encoding="utf-8")
        return capture

    def test_writes_clean_capture_inside_local(self):
        extractor.extract(self.write_capture({"characterSlots": 5}), self.local / "out")
        written = list((self.local / "out").glob("*/account.json"))
        self.assertEqual(len(written), 1)
        self.assertEqual(json.loads(written[0].read_text()), {"characterSlots": 5})

    def test_preserves_safe_envelope_and_exact_query_not_headers(self):
        record = json.loads(capture_line({"characterSlots": 5}))
        record["path"] += "?limit=2&page=next"
        record["data"]["value"].update(
            {
                "response_time": 0.125,
                "headers": {"Authorization": "Bearer never-export"},
            }
        )
        capture = self.outside / "capture.jsonl"
        capture.write_text(json.dumps(record) + "\n", encoding="utf-8")
        extractor.extract(capture, self.local / "out")
        manifest = json.loads(next((self.local / "out").glob("*/manifest.json")).read_text())
        entry = manifest["files"]["account.json"]
        self.assertEqual(entry["envelope"], {"status": 200, "response_time": 0.125})
        self.assertEqual(entry["request_path"], ACCOUNT_PATH + "?limit=2&page=next")
        self.assertNotIn("headers", entry["envelope"])
        fingerprint = manifest.pop("manifest_sha256")
        canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        self.assertEqual(fingerprint, hashlib.sha256(canonical.encode("utf-8")).hexdigest())

    def test_refuses_output_outside_local(self):
        target = self.outside / "out"
        with self.assertRaisesRegex(ValueError, "local/"):
            extractor.extract(self.write_capture({"characterSlots": 5}), target)
        self.assertFalse(target.exists())

    def test_refuses_symlink_escaping_local(self):
        link = self.local / "escape"
        link.symlink_to(self.outside, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "local/"):
            extractor.extract(self.write_capture({"characterSlots": 5}), link / "out")
        self.assertFalse((self.outside / "out").exists())

    def test_refuses_credential_like_values_without_writing(self):
        for value in ("eyJhbGciOi.payload.sig", "Bearer abc", "i:party:token"):
            with self.subTest(value=value):
                target = self.local / "cred"
                with self.assertRaisesRegex(ValueError, "credential-like"):
                    extractor.extract(self.write_capture({"nested": [{"x": value}]}), target)
                self.assertFalse(target.exists())

    def extract_records(self, *lines: str) -> tuple[Path, dict]:
        capture = self.outside / "capture.jsonl"
        capture.write_text("\n".join(lines) + "\n", encoding="utf-8")
        with capture.open("a", encoding="utf-8") as output:
            output.write(
                json.dumps(
                    {
                        "seq": 0,
                        "kind": "promise",
                        "label": "BackendManager.authenticate",
                        "data": {"ok": True, "value": {"sub": ACCOUNT}},
                    }
                )
                + "\n"
            )
        extractor.extract(capture, self.local / "out")
        manifest = next((self.local / "out").glob("*/manifest.json"))
        files = json.loads(manifest.read_text())["files"]
        del files["authentication.json"]
        return manifest.parent, files

    def test_extracts_only_the_signed_in_accounts_roster(self):
        roster = {"characters": [{"id": FIRST}]}
        folder, files = self.extract_records(
            http_record(1, CHARACTERS_PATH.rstrip("/"), roster),
            http_record(2, f"/data/{FIRST}/characters", {"characters": [{"id": SECOND}]}),
            http_record(3, f"/data/{FIRST}/characters/{SECOND}/wallets", {"wallets": []}),
        )
        self.assertEqual(set(files), {"characters.json"})
        self.assertEqual(json.loads((folder / "characters.json").read_text()), roster)

    def test_keeps_only_the_newest_gear_listing(self):
        first = f"/v2/data/{ACCOUNT}/account/gear?limit=500"

        def page(seq: int, cursor: str, items: list[str], following: str | None) -> str:
            links = {"next": {"href": f"{first}&last={following}"}} if following else {}
            path = f"{first}&last={cursor}" if cursor else first
            body = {"_embedded": {"items": [{"uuid": uuid} for uuid in items]}, "_links": links}
            return http_record(seq, path, body)

        def name(cursor: str) -> str:
            path = f"{first}&last={cursor}" if cursor else first
            return "gear_page_" + hashlib.sha256(path.encode()).hexdigest()[:12] + ".json"

        folder, files = self.extract_records(
            page(1, "", ["old-1"], "old"),
            page(2, "old", ["old-2"], None),
            page(3, "", ["new-1"], "new"),
            page(4, "new", ["new-2"], None),
        )
        self.assertEqual(set(files), {name(""), name("new")}, "the first listing's stale last page stayed")
        last = json.loads((folder / name("new")).read_text())
        self.assertEqual(last["_embedded"]["items"], [{"uuid": "new-2"}])

        with self.assertRaisesRegex(ValueError, "complete account gear listing"):
            self.extract_records(page(5, "", ["new-1"], "lost"))

    def test_overlays_only_progression_replies_newer_than_the_aggregate(self):
        prefix = f"/data/{ACCOUNT}/progression"
        first = {"id": FIRST, "type": "character", "currentXp": 35, "currentLevel": 3}
        second = {"id": SECOND, "type": "character", "currentXp": 23, "currentLevel": 2}
        updated = dict(first, currentXp=80, currentLevel=4)
        wallets = f"{CHARACTERS_PATH}{FIRST}/wallets"
        folder, files = self.extract_records(
            http_record(1, f"{prefix}/character/{SECOND}", dict(second, currentXp=12)),
            http_record(2, wallets, {"wallets": []}),
            http_record(3, prefix, {"progressionInfo": [first, second]}),
            http_record(7, f"{prefix}/character/{FIRST}", updated),
            http_record(6, f"{prefix}/character/{FIRST}", dict(first, currentXp=45)),
            http_record(8, wallets, {"wallets": [{"balance": {"amount": 33}}]}),
        )
        self.assertEqual(set(files), {"progression.json", f"character_wallets.{FIRST}.json"})
        self.assertEqual(json.loads((folder / "progression.json").read_text()), {"progressionInfo": [updated, second]})
        self.assertEqual(
            json.loads((folder / f"character_wallets.{FIRST}.json").read_text())["wallets"],
            [{"balance": {"amount": 33}}],
        )

    def test_does_not_overlay_a_foreign_accounts_newer_progression(self):
        first = {"id": FIRST, "type": "character", "currentXp": 35, "currentLevel": 3}
        aggregate = {"progressionInfo": [first]}
        folder, _ = self.extract_records(
            http_record(1, f"/data/{ACCOUNT}/progression", aggregate),
            http_record(2, f"/data/{SECOND}/progression/character/{FIRST}", dict(first, currentXp=100)),
        )
        self.assertEqual(json.loads((folder / "progression.json").read_text()), aggregate)

    def test_refuses_a_roster_without_account_identity(self):
        capture = self.outside / "capture.jsonl"
        capture.write_text(http_record(1, CHARACTERS_PATH.rstrip("/"), {"characters": []}) + "\n")
        destination = self.local / "out"
        with self.assertRaisesRegex(ValueError, "signed-in account"):
            extractor.extract(capture, destination)
        self.assertFalse(destination.exists())

    def test_keys_each_operative_narrative_by_character_path(self):
        first_path = CHARACTERS_PATH + FIRST + "/data/narrative"
        second_path = CHARACTERS_PATH + SECOND + "/data/narrative"
        folder, files = self.extract_records(
            http_record(1, first_path, {"data": ["first"]}),
            http_record(2, second_path, {"data": ["second"]}),
        )
        self.assertNotIn("character_narrative.json", files)
        for character, path, body in ((FIRST, first_path, ["first"]), (SECOND, second_path, ["second"])):
            name = f"character_narrative.{character}.json"
            self.assertEqual(files[name]["kind"], "http")
            self.assertEqual(files[name]["request_path"], path)
            self.assertEqual(files[name]["envelope"], {"status": 200})
            self.assertEqual(json.loads((folder / name).read_text()), {"data": body})

    def test_keys_storefront_by_character_id_query(self):
        path = f"/store/storefront/marks_store_veteran?accountId={ACCOUNT}&characterId={SECOND.upper()}&personal=true"
        folder, files = self.extract_records(http_record(1, path, {"public_filtered": []}))
        name = f"storefront_marks_store_veteran.{SECOND}.json"
        self.assertEqual(list(files), [name])
        self.assertEqual(files[name]["request_path"], path)
        self.assertEqual(json.loads((folder / name).read_text()), {"public_filtered": []})

    def test_skips_a_store_the_recorder_damaged(self):
        path = f"/store/storefront/credits_store_dauntless?accountId={ACCOUNT}&characterId={SECOND}&personal=true"
        intact = {"personal": [{"offerId": "offer"}]}
        damaged = {"personal": [{"offerId": "offer", "_store_front": {"data": "<cycle>"}}]}
        folder, files = self.extract_records(
            http_record(1, path, intact),
            http_record(2, path, damaged),
            http_record(3, path.replace(SECOND, FIRST), damaged),
        )
        name = f"storefront_credits_store_dauntless.{SECOND}.json"
        self.assertEqual(list(files), [name])
        self.assertEqual(json.loads((folder / name).read_text()), intact)

    def test_ignores_non_get_and_failed_character_requests(self):
        _, files = self.extract_records(
            http_record(1, CHARACTERS_PATH + FIRST + "/data/narrative", {"data": []}, method="PUT"),
            http_record(2, CHARACTERS_PATH + FIRST + "/wallets", {"wallets": []}, status=500),
            http_record(3, f"/store/storefront/credits_store_veteran?characterId={FIRST}", {}, status=404),
            http_record(4, ACCOUNT_PATH, {"characterSlots": 5}),
        )
        self.assertEqual(list(files), ["account.json"])

    def test_account_wide_entries_keep_their_names(self):
        _, files = self.extract_records(
            http_record(1, ACCOUNT_PATH + "/wallets", {"wallets": []}),
            http_record(2, "/store/currencies", {"currencies": []}),
            http_record(3, CHARACTERS_PATH + FIRST + "/wallets", {"wallets": []}),
        )
        self.assertEqual(sorted(files), ["account_wallets.json", f"character_wallets.{FIRST}.json", "currencies.json"])
        self.assertEqual(files["currencies.json"]["request_path"], "/store/currencies")

    def test_maps_player_journey_requests(self):
        # mission_board.lua:225-292,336-386 and characters.lua:382 build these GETs.
        suffixes = {
            "/difficulty": "character_difficulty",
            "/access": "character_access",
            "/campaigns/player-journey/skip": "character_journey_skip",
            "/data/narrative|events": "character_narrative_events",
        }
        lines, seq = [http_record(1, "/data/campaigns", {"campaigns": []})], 1
        for character in (FIRST, SECOND):
            for suffix in suffixes:
                seq += 1
                lines.append(http_record(seq, CHARACTERS_PATH + character + suffix, {"tag": character + suffix}))
        folder, files = self.extract_records(*lines)
        expected = {"campaigns.json"} | {
            f"{entry}.{character}.json" for entry in suffixes.values() for character in (FIRST, SECOND)
        }
        self.assertEqual(set(files), expected)
        self.assertEqual(files["campaigns.json"]["request_path"], "/data/campaigns")
        for character in (FIRST, SECOND):
            for suffix, entry in suffixes.items():
                name = f"{entry}.{character}.json"
                self.assertEqual(files[name]["request_path"], CHARACTERS_PATH + character + suffix)
                self.assertEqual(json.loads((folder / name).read_text()), {"tag": character + suffix})

    def test_keys_tracks_by_track_id_not_operative(self):
        # tracks.lua:18-52,98-104 build these GETs; mastery_service.lua:320-431 and
        # achievements_manager.lua:679-687 send them.
        account = "/data/00000000-0000-0000-0000-000000000000"
        track = "3333CCCC-3333-3333-3333-333333333333"
        paths = {
            "mastery_tracks.json": "/tracks/category/mastery",
            "track_states.json": account + "/trackstate",
            f"track_{track.lower()}.json": "/tracks/" + track,
            f"track_state_{track.lower()}.json": f"{account}/trackstate/{track}?errorOnEmpty=false",
        }
        empty = "4444dddd-4444-4444-4444-444444444444"
        bodiless = [
            json.dumps(
                {
                    "seq": seq,
                    "kind": "http",
                    "label": "BackendManager.title_request",
                    "path": path,
                    "method": "GET",
                    "data": {"ok": True, "value": {"status": 204}},
                }
            )
            for seq, path in ((10, f"{account}/trackstate/{empty}?errorOnEmpty=false"), (11, "/tracks/" + empty))
        ]
        folder, files = self.extract_records(
            *(http_record(seq, path, {"tag": name}) for seq, (name, path) in enumerate(paths.items(), 1)),
            http_record(9, f"{account}/tracks/{track}/tiers/1", {}, method="POST"),
            *bodiless,
        )
        # A track without state answers 204 and no body (tracks.lua:23-29); only that request keeps an
        # empty body.
        paths[f"track_state_{empty}.json"] = f"{account}/trackstate/{empty}?errorOnEmpty=false"
        self.assertEqual(set(files), set(paths))
        self.assertEqual(files[f"track_state_{empty}.json"]["envelope"]["status"], 204)
        self.assertEqual(json.loads((folder / f"track_state_{empty}.json").read_text()), {})
        del paths[f"track_state_{empty}.json"]
        for name, path in paths.items():
            self.assertEqual(files[name]["request_path"], path)
            self.assertEqual(json.loads((folder / name).read_text()), {"tag": name})

    def test_keeps_expedition_terminal_data(self):
        # expedition_service.lua:809-982 sends these GETs (tracks.lua:106-120, account.lua:204-217,
        # global_stats.lua:5-9); the newest response per path wins, and a node claim POST stays out.
        account = ACCOUNT_PATH.removesuffix("/account")
        track = "5555EEEE-5555-5555-5555-555555555555"
        rotation = account + "/account/statistics/expedition|campaign|CAMP004|rotation|ROT01"
        folder, files = self.extract_records(
            http_record(1, "/tracks/category/expedition", {"tag": "older"}),
            http_record(2, "/tracks/category/expedition", {"tracks": [{"id": track.lower()}]}),
            http_record(3, f"/tracks/{track}/graph/layout", {"layout": {"nodes": []}}),
            http_record(4, rotation, {"statistics": {}}),
            http_record(5, account + "/account/statistics/expedition|campaign|CAMP003|rotation|ROT02", {"tag": 2}),
            http_record(6, "/globaldata/stats/lw-mb/all", {"stats": {"rations_recovered": 1}}),
            http_record(7, f"{account}/tracks/{track}/nodes/node_1", {}, method="POST"),
            http_record(8, account + "/account/statistics/expedition", {"tag": "other path"}),
        )
        expected = {
            "expedition_tracks.json": "/tracks/category/expedition",
            f"track_layout_{track.lower()}.json": f"/tracks/{track}/graph/layout",
            "expedition_statistics_CAMP004_ROT01.json": rotation,
            "expedition_statistics_CAMP003_ROT02.json": (
                account + "/account/statistics/expedition|campaign|CAMP003|rotation|ROT02"
            ),
            "global_stats_lw-mb.json": "/globaldata/stats/lw-mb/all",
        }
        self.assertEqual(set(files), set(expected))
        for name, path in expected.items():
            self.assertEqual(files[name]["request_path"], path)
        self.assertEqual(files["expedition_tracks.json"]["seq"], 2)
        self.assertEqual(
            json.loads((folder / "expedition_tracks.json").read_text()), {"tracks": [{"id": track.lower()}]}
        )
        self.assertEqual(
            json.loads((folder / "expedition_statistics_CAMP004_ROT01.json").read_text()), {"statistics": {}}
        )
        self.assertEqual(
            json.loads((folder / "global_stats_lw-mb.json").read_text()), {"stats": {"rations_recovered": 1}}
        )

    def test_keeps_newest_synced_hub_circumstance(self):
        # FullSoloProbe records the circumstance the hub server syncs (mechanism_hub.lua:399-409).
        def sync(seq: int, data: object) -> str:
            return json.dumps(
                {"seq": seq, "kind": "sync", "label": "MechanismHub.rpc_sync_mechanism_data_hub", "data": data}
            )

        folder, files = self.extract_records(
            sync(1, {"circumstance_name": "default"}),
            http_record(2, ACCOUNT_PATH, {"characterSlots": 5}),
            sync(3, {"circumstance_name": "hub_skulls"}),
            sync(4, {"circumstance_name": "../Not a template"}),
            sync(5, None),
        )
        self.assertEqual(sorted(files), ["account.json", "hub_circumstance.json"])
        self.assertEqual(files["hub_circumstance.json"]["kind"], "sync")
        self.assertEqual(files["hub_circumstance.json"]["seq"], 3)
        self.assertEqual(
            json.loads((folder / "hub_circumstance.json").read_text()), {"circumstance_name": "hub_skulls"}
        )

    def test_capture_without_hub_sync_extracts_without_hub_circumstance(self):
        _, files = self.extract_records(http_record(1, ACCOUNT_PATH, {"characterSlots": 5}))
        self.assertEqual(list(files), ["account.json"])

    def test_keeps_havoc_account_state_and_newest_week_status(self):
        # backend/havoc.lua:7-184 and orders.lua:21-39 build these GETs; eligible and the sync POST stay out.
        account = ACCOUNT_PATH.removesuffix("/account")
        folder, files = self.extract_records(
            http_record(1, account + "/havoc/latest", {"tag": "latest"}),
            http_record(2, account + "/havoc/summary", {"tag": "summary"}),
            http_record(3, account + "/orders/type/havoc", {"orders": []}),
            http_record(4, account + "/havoc/status/2026W18", {"tag": "older"}),
            http_record(5, account + "/havoc/status/2026W19", {"tag": "status"}),
            http_record(6, account + "/havoc/status/2026W20", {"tag": "failed"}, status=404),
            http_record(7, account + "/havoc/eligible", {"eligible": False}),
            http_record(8, account + "/havoc/sync", {"rewards": []}, method="POST"),
        )
        self.assertEqual(
            sorted(files), ["havoc_latest.json", "havoc_orders.json", "havoc_status.json", "havoc_summary.json"]
        )
        self.assertEqual(files["havoc_status.json"]["request_path"], account + "/havoc/status/2026W19")
        self.assertEqual(json.loads((folder / "havoc_status.json").read_text()), {"tag": "status"})
        self.assertEqual(json.loads((folder / "havoc_orders.json").read_text()), {"orders": []})


if __name__ == "__main__":
    unittest.main()

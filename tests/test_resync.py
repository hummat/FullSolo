"""Re-sync boundary tests: game data comes from the new capture, progress and the save binding stay."""

import hashlib
import json
import shutil
import tempfile
import unittest
from pathlib import Path
from typing import Any

import extract_local_data as extractor
import resync

ACCOUNT = "00000000-0000-0000-0000-000000000000"
FIRST = "11111111-1111-1111-1111-111111111111"
CREATED_ONLINE = "22222222-2222-2222-2222-222222222222"
TRACK = "33333333-3333-3333-3333-333333333333"


def http(seq: int, path: str, body: object, label: str = "BackendManager.title_request") -> str:
    return json.dumps(
        {
            "seq": seq,
            "kind": "http",
            "label": label,
            "path": path,
            "method": "GET",
            "data": {"ok": True, "value": {"status": 200, "body": body}},
        }
    )


def hub_sync(seq: int, name: str) -> str:
    """The hub circumstance FullSoloProbe records from the hub server's sync (mechanism_hub.lua:399-409)."""
    return json.dumps(
        {
            "seq": seq,
            "kind": "sync",
            "label": "MechanismHub.rpc_sync_mechanism_data_hub",
            "data": {"circumstance_name": name},
        }
    )


def capture_lines(
    tag: str, account: str = ACCOUNT, operatives: tuple[str, ...] = (FIRST,), game_data: bool = True
) -> list[str]:
    """One capture: account and operative entries plus, if asked, game data; bodies carry `tag`."""
    lines = [
        json.dumps(
            {
                "seq": 1,
                "kind": "promise",
                "label": "BackendManager.authenticate",
                "data": {"ok": True, "value": {"sub": account}},
            }
        ),
        http(2, f"/data/{account}/characters", {"characters": [{"id": id} for id in operatives], "tag": tag}),
        http(3, f"/data/{account}/progression", {"tag": tag}),
        http(4, f"/data/{account}/characters/{FIRST}/data/narrative", {"tag": tag}),
    ]
    if game_data:
        lines += [
            http(5, "/game-settings", {"tag": tag}),
            http(6, "/items/versions/v/catalogue.json", {"tag": tag}, label="BackendManager.url_request"),
            http(30, f"/data/{account}/account/traits/", {"tag": tag}),
        ]
        for seq, operative in enumerate(operatives, 7):
            lines.append(
                http(seq, f"/store/storefront/marks_store_veteran?characterId={operative}&personal=true", {"tag": tag})
            )
    return lines


class ResyncGameData(unittest.TestCase):
    def setUp(self):
        extractor.LOCAL.mkdir(exist_ok=True)
        self.local = Path(tempfile.mkdtemp(dir=extractor.LOCAL))
        self.outside = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.local)
        self.addCleanup(shutil.rmtree, self.outside)
        self.out = self.local / "data"
        base_capture = self.write_capture("base.jsonl", capture_lines("old"))
        extractor.extract(base_capture, self.out)
        (self.base,) = self.out.iterdir()

    def write_capture(self, name: str, lines: list[str]) -> Path:
        capture = self.outside / name
        capture.write_text("\n".join(lines) + "\n", encoding="utf-8")
        return capture

    def read(self, folder: Path, name: str) -> Any:
        return json.loads((folder / name).read_text(encoding="utf-8"))

    def test_replaces_game_data_keeps_progress_and_binding(self):
        new_lines = capture_lines("new", operatives=(FIRST, CREATED_ONLINE))
        new_lines.append(http(20, "/store/currencies", {"tag": "new"}))
        # Mastery and penance tracks, which the base capture lacks, come from the new capture.
        new_lines += [
            http(21, "/tracks/category/mastery", {"tag": "new"}),
            http(22, f"/data/{ACCOUNT}/trackstate", {"tag": "new"}),
            http(23, f"/tracks/{TRACK}", {"tag": "new"}),
            http(24, f"/data/{ACCOUNT}/trackstate/{TRACK}?errorOnEmpty=false", {"tag": "new"}),
        ]
        new_lines.append(hub_sync(25, "hub_skulls"))
        capture = self.write_capture("new.jsonl", new_lines)
        merged = resync.merge_game_data(self.base, capture, self.out)
        base_manifest, manifest = self.read(self.base, "manifest.json"), self.read(merged, "manifest.json")
        new_hash = hashlib.sha256(capture.read_bytes()).hexdigest()
        self.assertEqual(merged.name, base_manifest["capture_sha256"][:12] + "+" + new_hash[:12])
        self.assertEqual(manifest["capture_sha256"], base_manifest["capture_sha256"])
        self.assertEqual(manifest["game_data_capture_sha256"], new_hash)
        storefront = f"storefront_marks_store_veteran.{FIRST}.json"
        tracks = ("mastery_tracks.json", "track_states.json", f"track_{TRACK}.json", f"track_state_{TRACK}.json")
        # The sticker book holds the mastery points spent on those tracks, so it comes with them.
        names = (
            "game_settings.json",
            "master_items_download.json",
            storefront,
            "currencies.json",
            "account_traits.json",
        )
        for name in (*names, *tracks):
            self.assertEqual(self.read(merged, name), {"tag": "new"}, name)
        self.assertEqual(self.read(merged, "hub_circumstance.json"), {"circumstance_name": "hub_skulls"})
        self.assertEqual(manifest["files"]["hub_circumstance.json"]["kind"], "sync")
        for name in ("characters.json", "progression.json", f"character_narrative.{FIRST}.json"):
            self.assertEqual(self.read(merged, name), self.read(self.base, name), name)
            self.assertEqual(manifest["files"][name], base_manifest["files"][name], name)
        self.assertEqual(
            manifest["files"][storefront]["request_path"],
            f"/store/storefront/marks_store_veteran?characterId={FIRST}&personal=true",
        )
        # The storefront of an operative created online has no operative offline.
        dropped = f"storefront_marks_store_veteran.{CREATED_ONLINE}.json"
        self.assertNotIn(dropped, manifest["files"])
        self.assertFalse((merged / dropped).exists())
        self.assertEqual(sorted(path.name for path in merged.iterdir()), sorted([*manifest["files"], "manifest.json"]))
        fingerprint = manifest.pop("manifest_sha256")
        canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        self.assertEqual(fingerprint, hashlib.sha256(canonical.encode("utf-8")).hexdigest())

    def assert_refused(self, base: Path, capture: Path, out: Path, message: str, hub_only: bool = False) -> None:
        before = sorted(self.local.rglob("*"))
        with self.assertRaisesRegex(ValueError, message):
            resync.merge_game_data(base, capture, out, hub_only=hub_only)
        self.assertEqual(sorted(self.local.rglob("*")), before)

    def test_refuses_another_account(self):
        other = "99999999-9999-9999-9999-999999999999"
        capture = self.write_capture("other.jsonl", capture_lines("new", account=other))
        self.assert_refused(self.base, capture, self.out, "another account")

    def test_refuses_base_without_manifest(self):
        bare = self.local / "bare"
        shutil.copytree(self.base, bare)
        (bare / "manifest.json").unlink()
        self.assert_refused(bare, self.write_capture("new.jsonl", capture_lines("new")), self.out, "no manifest")

    def test_refuses_capture_missing_base_game_data(self):
        capture = self.write_capture("partial.jsonl", capture_lines("new", game_data=False))
        self.assert_refused(self.base, capture, self.out, "lacks game data")

    def test_store_the_new_capture_did_not_open_keeps_its_rotation(self):
        # A plain online start (fullsolo.py online) quits at the operative selection and opens no store,
        # so its online.jsonl lacks the storefronts a longer session added to the base.
        lines = [line for line in capture_lines("new") if "/store/storefront/" not in line]
        merged = resync.merge_game_data(self.base, self.write_capture("menu_only.jsonl", lines), self.out)
        storefront = f"storefront_marks_store_veteran.{FIRST}.json"
        self.assertEqual(self.read(merged, storefront), {"tag": "old"}, "the unopened store lost its rotation")
        self.assertEqual(self.read(merged, "game_settings.json"), {"tag": "new"})

    def test_game_data_refresh_keeps_unvisited_expedition_responses(self):
        routes = (
            ("expedition_tracks.json", "/tracks/category/expedition"),
            (f"track_layout_{TRACK}.json", f"/tracks/{TRACK}/graph/layout"),
            ("global_stats_lw-mb.json", "/globaldata/stats/lw-mb/all"),
        )
        state_name = f"track_state_{TRACK}.json"
        state_path = f"/data/{ACCOUNT}/trackstate/{TRACK}?errorOnEmpty=false"

        def expedition(tag: str) -> list[str]:
            return [
                *capture_lines(tag),
                *(http(seq, path, {"tag": tag}) for seq, (_, path) in enumerate(routes, 40)),
                http(43, state_path, {"tag": tag}),
            ]

        expedition_base = self.local / "expedition_base"
        extractor.extract(self.write_capture("expedition_base.jsonl", expedition("old")), expedition_base)
        (base,) = expedition_base.iterdir()
        menu = self.write_capture("menu_only.jsonl", capture_lines("menu"))
        kept = resync.merge_game_data(base, menu, self.out)
        for name in [*(name for name, _ in routes), state_name]:
            self.assertEqual(self.read(kept, name), {"tag": "old"}, name)
        self.assertEqual(self.read(kept, "game_settings.json"), {"tag": "menu"})

        capture = self.write_capture("expedition_new.jsonl", expedition("new"))
        merged = resync.merge_game_data(base, capture, self.out)
        for name, _ in routes:
            self.assertEqual(self.read(merged, name), {"tag": "new"}, name)
        self.assertEqual(self.read(merged, state_name), {"tag": "old"})

    def test_game_data_refresh_keeps_the_penance_claim_baseline(self):
        track = "dec942ce-b6ba-439c-95e2-022c5d71394d"
        definition_path = f"/tracks/{track}"
        state_path = f"/data/{ACCOUNT}/trackstate/{track}?errorOnEmpty=false"
        state_name = f"track_state_{track}.json"

        def penances(tag: str, rewarded: int) -> list[str]:
            return [
                *capture_lines(tag),
                http(40, definition_path, {"tag": tag}),
                http(41, state_path, {"track": {"id": track, "state": {"rewarded": rewarded}}}),
            ]

        penance_base = self.local / "penance_base"
        extractor.extract(self.write_capture("penance_base.jsonl", penances("old", 0)), penance_base)
        (base,) = penance_base.iterdir()
        capture = self.write_capture("penance_new.jsonl", penances("new", 1))
        merged = resync.merge_game_data(base, capture, self.out)
        # A claim saved for tier 1 is only valid if tier 1 wasn't already claimed in the base.
        self.assertEqual(self.read(merged, state_name)["track"]["state"]["rewarded"], 0)
        self.assertEqual(self.read(merged, f"track_{track}.json"), {"tag": "new"})
        self.assertEqual(
            self.read(merged, "manifest.json")["files"][state_name],
            self.read(base, "manifest.json")["files"][state_name],
        )
        incomplete = self.write_capture("no_track_definition.jsonl", capture_lines("partial"))
        self.assert_refused(base, incomplete, self.out, f"lacks game data the base has: track_{track}")

    def test_hub_circumstance_kept_without_hub_sync_and_replaced_with_one(self):
        # fullsolo.py online captures quit at the operative selection, before the hub server's sync
        # (mechanism_hub.lua:399-409), so a merge without one keeps the base's hub circumstance.
        hub_base = self.local / "hub_base"
        extractor.extract(
            self.write_capture("hub_base.jsonl", [*capture_lines("old"), hub_sync(20, "hub_skulls")]), hub_base
        )
        (base,) = hub_base.iterdir()
        kept = resync.merge_game_data(base, self.write_capture("no_hub.jsonl", capture_lines("new")), self.out)
        self.assertEqual(self.read(kept, "hub_circumstance.json"), {"circumstance_name": "hub_skulls"})
        self.assertEqual(
            self.read(kept, "manifest.json")["files"]["hub_circumstance.json"],
            self.read(base, "manifest.json")["files"]["hub_circumstance.json"],
        )
        self.assertEqual(self.read(kept, "game_settings.json"), {"tag": "new"})
        replaced = resync.merge_game_data(
            base, self.write_capture("hub.jsonl", [*capture_lines("newer"), hub_sync(20, "hub_anniversary")]), self.out
        )
        self.assertEqual(self.read(replaced, "hub_circumstance.json"), {"circumstance_name": "hub_anniversary"})

    def test_hub_merge_takes_only_a_records_hub_circumstance(self):
        # FullSoloProbe's record mode keeps HTTP responses and syncs but no promise results (early.lua
        # PROMISE_SAMPLES), so a record of an online session has no sign-in, a partial set of game data and
        # its account only in request paths.
        def record(account: str, *hub: str) -> list[str]:
            return [
                http(1, f"/data/{account}/account", {"tag": "record"}),
                http(2, "/game-settings", {"tag": "record"}),
                *hub,
            ]

        capture = self.write_capture("record.jsonl", record(ACCOUNT, hub_sync(3, "hub_skulls")))
        merged = resync.merge_game_data(self.base, capture, self.out, hub_only=True)
        base_manifest, manifest = self.read(self.base, "manifest.json"), self.read(merged, "manifest.json")
        self.assertEqual(self.read(merged, "hub_circumstance.json"), {"circumstance_name": "hub_skulls"})
        self.assertEqual(manifest["files"].pop("hub_circumstance.json")["source_capture"], "record.jsonl")
        self.assertEqual(manifest["files"], base_manifest["files"], "a hub merge changed another file's entry")
        for name in base_manifest["files"]:
            self.assertEqual(self.read(merged, name), self.read(self.base, name), name)
        self.assertEqual(manifest["capture_sha256"], base_manifest["capture_sha256"], "the save binding moved")
        self.assertNotIn("game_data_capture_sha256", manifest, "the record became the game-data source")
        self.assert_refused(
            self.base, self.write_capture("no_hub.jsonl", record(ACCOUNT)), self.out, "no hub sync", hub_only=True
        )
        other = "99999999-9999-9999-9999-999999999999"
        self.assert_refused(
            self.base,
            self.write_capture("other.jsonl", record(other, hub_sync(3, "hub_skulls"))),
            self.out,
            "another account",
            hub_only=True,
        )

    def test_refuses_output_outside_local(self):
        target = self.outside / "out"
        with self.assertRaisesRegex(ValueError, "local/"):
            resync.merge_game_data(self.base, self.write_capture("new.jsonl", capture_lines("new")), target)
        self.assertFalse(target.exists())

    def test_game_data_names_extracted_entries(self):
        extracted = {
            *extractor.HTTP_ENTRIES.values(),
            *extractor.DUMP_ENTRIES.values(),
            *extractor.SYNC_ENTRIES.values(),
            "master_items_download",
        }
        self.assertLessEqual(resync.GAME_DATA, extracted)

    def test_havoc_state_stays_with_the_base(self):
        # The captured Havoc state seeds the save's first order (havoc.lua Havoc.seed): account data, so a
        # game-data merge keeps the base's and never takes the newer capture's.
        def havoc(tag: str) -> list[str]:
            return [
                http(20, f"/data/{ACCOUNT}/havoc/latest", {"tag": tag}),
                http(21, f"/data/{ACCOUNT}/havoc/status/2026W19", {"tag": tag}),
            ]

        havoc_base = self.local / "havoc_base"
        extractor.extract(self.write_capture("havoc_base.jsonl", [*capture_lines("old"), *havoc("old")]), havoc_base)
        (base,) = havoc_base.iterdir()
        merged = resync.merge_game_data(
            base, self.write_capture("havoc_new.jsonl", [*capture_lines("new"), *havoc("new")]), self.out
        )
        for name in ("havoc_latest.json", "havoc_status.json"):
            self.assertEqual(self.read(merged, name), {"tag": "old"}, name)
        self.assertEqual(self.read(merged, "game_settings.json"), {"tag": "new"})


class UnavailableItems(unittest.TestCase):
    """Issue #4: gear whose item a patched catalogue lacks is reported, its files left as they are."""

    def setUp(self):
        self.dataset = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dataset)

    def write(self, name: str, body: object) -> None:
        (self.dataset / name).write_text(json.dumps(body), encoding="utf-8")

    def test_reports_captured_and_saved_gear_whose_item_the_catalogue_lacks(self):
        def gear(uuid: str, master: str) -> dict:
            return {"uuid": uuid, "slots": ["slot_primary"], "masterDataInstance": {"id": master}}

        self.write("master_items_download.json", {"kept": {"slots": ["slot_primary"]}})
        self.write("gear_page_a.json", {"_embedded": {"items": [gear("g1", "kept"), gear("g2", "removed")]}})
        self.write("gear_page_b.json", {"_embedded": {"items": [gear("g3", "removed"), gear("g4", "sacrificed")]}})
        state = {
            "gear_added": {"g5": gear("g5", "renamed")},
            "created": {FIRST: {"gear": {"g6": gear("g6", "removed")}}},
            "penances": {"claimed": {"missions_1": {"g7": "frame"}}, "track": {"tier_1": {"g8": "kept"}}},
            # A bought cosmetic is gear of its master; the weapon skin or trinket applied from it is that same gear.
            "cosmetics": {"g9": "skin"},
            "weapon_skins": {"g1": "skin"},
            "weapon_trinkets": {"g1": {"grip.children.slot_trinket_1": "skin"}},
            "gear_removed": {"g4": True},
        }
        before = {path.name: path.read_bytes() for path in self.dataset.iterdir()}
        self.assertEqual(resync.unavailable_items(self.dataset), {"removed": 2, "sacrificed": 1})
        self.assertEqual(
            resync.unavailable_items(self.dataset, [state]), {"frame": 1, "removed": 3, "renamed": 1, "skin": 1}
        )
        self.write(
            "master_items_download.json",
            {name: {"slots": ["slot_primary"]} for name in ("kept", "removed", "renamed", "frame", "skin")},
        )
        self.assertEqual(resync.unavailable_items(self.dataset, [state]), {})
        before["master_items_download.json"] = (self.dataset / "master_items_download.json").read_bytes()
        self.assertEqual({path.name: path.read_bytes() for path in self.dataset.iterdir()}, before)


if __name__ == "__main__":
    unittest.main()

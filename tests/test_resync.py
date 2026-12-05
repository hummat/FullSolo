"""Re-sync boundary tests: game data comes from the new capture, progress and the save binding stay."""

import hashlib
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
import extract_local_data as extractor  # noqa: E402
import resync  # noqa: E402

ACCOUNT = "00000000-0000-0000-0000-000000000000"
FIRST = "11111111-1111-1111-1111-111111111111"
CREATED_ONLINE = "22222222-2222-2222-2222-222222222222"
TRACK = "33333333-3333-3333-3333-333333333333"


def http(seq: int, path: str, body: object, label: str = "BackendManager.title_request") -> str:
    return json.dumps({
        "seq": seq, "kind": "http", "label": label, "path": path, "method": "GET",
        "data": {"ok": True, "value": {"status": 200, "body": body}},
    })


def capture_lines(tag: str, account: str = ACCOUNT, operatives: tuple[str, ...] = (FIRST,),
                  game_data: bool = True) -> list[str]:
    """One capture: account and operative entries plus, if asked, game data; bodies carry `tag`."""
    lines = [
        json.dumps({"seq": 1, "kind": "promise", "label": "BackendManager.authenticate",
                    "data": {"ok": True, "value": {"sub": account}}}),
        http(2, f"/data/{account}/characters", {"characters": [{"id": id} for id in operatives], "tag": tag}),
        http(3, f"/data/{account}/progression", {"tag": tag}),
        http(4, f"/data/{account}/characters/{FIRST}/data/narrative", {"tag": tag}),
    ]
    if game_data:
        lines += [
            http(5, "/game-settings", {"tag": tag}),
            http(6, "/items/versions/v/catalogue.json", {"tag": tag}, label="BackendManager.url_request"),
        ]
        for seq, operative in enumerate(operatives, 7):
            lines.append(http(seq, f"/store/storefront/marks_store_veteran?characterId={operative}&personal=true",
                              {"tag": tag}))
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
        new_lines += [http(21, "/tracks/category/mastery", {"tag": "new"}),
                      http(22, f"/data/{ACCOUNT}/trackstate", {"tag": "new"}),
                      http(23, f"/tracks/{TRACK}", {"tag": "new"}),
                      http(24, f"/data/{ACCOUNT}/trackstate/{TRACK}?errorOnEmpty=false", {"tag": "new"})]
        capture = self.write_capture("new.jsonl", new_lines)
        merged = resync.merge_game_data(self.base, capture, self.out)
        base_manifest, manifest = self.read(self.base, "manifest.json"), self.read(merged, "manifest.json")
        new_hash = hashlib.sha256(capture.read_bytes()).hexdigest()
        self.assertEqual(merged.name, base_manifest["capture_sha256"][:12] + "+" + new_hash[:12])
        self.assertEqual(manifest["capture_sha256"], base_manifest["capture_sha256"])
        self.assertEqual(manifest["game_data_capture_sha256"], new_hash)
        storefront = f"storefront_marks_store_veteran.{FIRST}.json"
        tracks = ("mastery_tracks.json", "track_states.json", f"track_{TRACK}.json", f"track_state_{TRACK}.json")
        for name in ("game_settings.json", "master_items_download.json", storefront, "currencies.json", *tracks):
            self.assertEqual(self.read(merged, name), {"tag": "new"}, name)
        for name in ("characters.json", "progression.json", f"character_narrative.{FIRST}.json"):
            self.assertEqual(self.read(merged, name), self.read(self.base, name), name)
            self.assertEqual(manifest["files"][name], base_manifest["files"][name], name)
        self.assertEqual(manifest["files"][storefront]["request_path"],
                         f"/store/storefront/marks_store_veteran?characterId={FIRST}&personal=true")
        # The storefront of an operative created online has no operative offline.
        dropped = f"storefront_marks_store_veteran.{CREATED_ONLINE}.json"
        self.assertNotIn(dropped, manifest["files"])
        self.assertFalse((merged / dropped).exists())
        self.assertEqual(sorted(path.name for path in merged.iterdir()),
                         sorted([*manifest["files"], "manifest.json"]))
        fingerprint = manifest.pop("manifest_sha256")
        canonical = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        self.assertEqual(fingerprint, hashlib.sha256(canonical.encode("utf-8")).hexdigest())

    def assert_refused(self, base: Path, capture: Path, out: Path, message: str) -> None:
        before = sorted(self.local.rglob("*"))
        with self.assertRaisesRegex(ValueError, message):
            resync.merge_game_data(base, capture, out)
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

    def test_refuses_output_outside_local(self):
        target = self.outside / "out"
        with self.assertRaisesRegex(ValueError, "local/"):
            resync.merge_game_data(self.base, self.write_capture("new.jsonl", capture_lines("new")), target)
        self.assertFalse(target.exists())

    def test_game_data_names_extracted_entries(self):
        extracted = {*extractor.HTTP_ENTRIES.values(), *extractor.DUMP_ENTRIES.values(), "master_items_download"}
        self.assertLessEqual(resync.GAME_DATA, extracted)


if __name__ == "__main__":
    unittest.main()

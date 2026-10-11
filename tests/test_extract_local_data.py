"""Boundary tests: the extractor writes only under local/ and refuses credential-like values."""

import importlib.util
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location(
    "extract_local_data", Path(__file__).resolve().parents[1] / "tools" / "extract_local_data.py")
assert SPEC is not None and SPEC.loader is not None
extractor = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(extractor)

ACCOUNT_PATH = "/data/00000000-0000-0000-0000-000000000000/account"


def capture_line(body: object) -> str:
    return json.dumps({
        "seq": 1, "kind": "http", "label": "BackendManager.title_request",
        "path": ACCOUNT_PATH, "method": "GET",
        "data": {"ok": True, "value": {"status": 200, "body": body}},
    })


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
        record["data"]["value"].update({
            "response_time": 0.125,
            "headers": {"Authorization": "Bearer never-export"},
        })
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


if __name__ == "__main__":
    unittest.main()

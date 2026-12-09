"""engine_check.py --update moves the source pin only to a revision whose subject names a game version."""

import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location(
    "engine_check", Path(__file__).resolve().parents[1] / "tools" / "engine_check.py")
assert SPEC is not None and SPEC.loader is not None
engine_check = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(engine_check)

MOD = 'guard("Thing", "go")\n'
CLIENT = """local Thing = class("Thing")

Thing.go = function (self)
end

function Thing:fetch()
\treturn Managers.backend:title_request("/data")
end

return Thing
"""


class UpdatePinTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.repository = root / "FullSolo"
        (self.repository / "mods" / "Mod").mkdir(parents=True)
        (self.repository / "mods" / "Mod" / "mod.lua").write_text(MOD, encoding="utf-8")
        (self.repository / "tests").mkdir()
        self.source = root / "source"
        (self.source / "scripts" / "backend").mkdir(parents=True)
        (self.source / "scripts" / "backend" / "thing.lua").write_text(CLIENT, encoding="utf-8")
        self.git("init", "-q")
        self.git("add", ".")
        for name, value in (("REPOSITORY", self.repository),
                            ("INVENTORY", self.repository / "tests" / "backend_requests.txt"),
                            ("PIN", self.repository / "darktide-source.json")):
            patcher = mock.patch.object(engine_check, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def git(self, *arguments):
        return subprocess.run(["git", "-C", str(self.source), "-c", "user.name=test", "-c", "user.email=test@example.com",
                               *arguments], check=True, capture_output=True, text=True).stdout.strip()

    def update(self, subject):
        self.git("commit", "-q", "--allow-empty", "-m", subject)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = engine_check.check(self.source, update=True)
        return status, output.getvalue()

    def test_update_pins_head_with_subject_version(self):
        status, _ = self.update("Added Version 9.9.9 01-01-27")
        self.assertEqual(status, 0)
        pin = (self.repository / "darktide-source.json").read_text(encoding="utf-8")
        self.assertEqual(json.loads(pin), {"git_revision": self.git("rev-parse", "HEAD"), "game_version": "9.9.9"})
        self.assertEqual((self.repository / "tests" / "backend_requests.txt").read_text(encoding="utf-8"),
                         "scripts/backend/thing Thing:fetch: title(/data)\n")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(engine_check.check(self.source, update=False), 0)

    def test_update_refuses_subject_without_version(self):
        status, output = self.update("Update decompiled scripts")
        self.assertEqual(status, 1)
        self.assertIn("ERROR: no game version", output)
        self.assertEqual(list((self.repository / "tests").iterdir()), [])
        self.assertFalse((self.repository / "darktide-source.json").exists())


if __name__ == "__main__":
    unittest.main()

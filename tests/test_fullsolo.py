"""Player tool boundaries: the player's mods stay listed, progress survives a rebuild, foreign saves stay untouched."""

import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import extract_local_data as extractor  # noqa: E402
import fullsolo  # noqa: E402
from test_resync import capture_lines  # noqa: E402

HEADER = ["-- ####", "-- Enter user mod names below, separated by line.", "-- ####"]


def mod_lines(path: Path) -> list[str]:
    return [line for line in path.read_text(encoding="utf-8").splitlines() if fullsolo.is_mod_line(line)]


def read(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


class GameFolder(unittest.TestCase):
    def setUp(self):
        self.enterContext(contextlib.redirect_stdout(io.StringIO()))
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        extractor.LOCAL.mkdir(exist_ok=True)
        local = Path(tempfile.mkdtemp(dir=extractor.LOCAL))
        self.addCleanup(shutil.rmtree, local)
        self.enterContext(mock.patch.object(fullsolo, "LOCAL", local))
        self.mods = self.root / "mods"
        (self.mods / "dmf").mkdir(parents=True)
        (self.mods / "SoloPlay").mkdir()
        self.order = self.mods / fullsolo.LOAD_ORDER
        lines = HEADER + ["FullSoloProbe", "BetterBots", "SoloPlay", "", "NumericUI"]
        self.order.write_bytes(("\r\n".join(lines) + "\r\n").encode("utf-8"))
        self.data = self.mods / "FullSoloOffline" / "data"
        self.save = self.mods / fullsolo.SAVE
        self.captures = 0

    def write_capture(self, tag: str) -> tuple[Path, str]:
        """A capture where the installed probe writes it, newer than the ones before."""
        self.captures += 1
        path = self.mods / "FullSoloProbe" / f"capture-{self.captures:03d}.jsonl"
        path.write_text("\n".join(capture_lines(tag)) + "\n", encoding="utf-8")
        os.utime(path, (self.captures, self.captures))
        return path, hashlib.sha256(path.read_bytes()).hexdigest()

    def test_load_order_keeps_comments_line_endings_and_player_mods(self):
        fullsolo.set_load_order(self.mods, ["FullSoloOffline", "SoloPlay"])
        raw = self.order.read_bytes().decode("utf-8")
        self.assertEqual(raw.split("\r\n")[:3], HEADER, "the header comments moved")
        self.assertNotIn("\n", raw.replace("\r\n", ""), "CRLF line endings were mixed")
        self.assertEqual(mod_lines(self.order), ["FullSoloOffline", "SoloPlay", "BetterBots", "NumericUI"])
        fullsolo.set_load_order(self.mods, [])
        self.assertEqual(mod_lines(self.order), ["SoloPlay", "BetterBots", "NumericUI"],
                         "online must drop only FullSolo's mods")

    def test_rebuild_from_a_new_capture_keeps_progress_and_captures(self):
        fullsolo.capture(self.mods)
        first, base = self.write_capture("old")
        fullsolo.capture(self.mods)
        self.assertTrue(first.is_file(), "reinstalling the probe deleted a capture")
        fullsolo.build(self.mods, None, False)
        self.assertTrue((self.mods / "FullSoloOffline" / "FullSoloOffline.mod").is_file())
        self.assertEqual(read(self.data / "manifest.json")["capture_sha256"], base)
        fullsolo.offline(self.mods)
        self.assertEqual((self.save / fullsolo.MARKER).read_text(encoding="utf-8"), fullsolo.MARKER_CONTENT)
        (self.save / "slot-a.json").write_text(json.dumps({"capture_sha256": base, "generation": 1}), encoding="utf-8")

        self.write_capture("new")
        fullsolo.build(self.mods, None, False)
        manifest = read(self.data / "manifest.json")
        self.assertEqual(manifest["capture_sha256"], base, "the rebuild broke the save's binding")
        self.assertEqual(read(self.data / "game_settings.json")["tag"], "new", "game data stayed old")
        self.assertEqual(read(self.data / "characters.json")["tag"], "old", "operatives were replaced")
        fullsolo.build(self.mods, None, False)
        self.assertEqual(read(self.data / "manifest.json"), manifest, "the same capture merged again")
        fullsolo.offline(self.mods)
        self.assertTrue((self.save / "slot-a.json").is_file(), "offline touched the existing save")

    def test_refuses_saves_the_adapter_would_refuse(self):
        fullsolo.capture(self.mods)
        self.write_capture("old")
        fullsolo.build(self.mods, None, False)
        self.save.mkdir()
        with self.assertRaisesRegex(fullsolo.SetupError, "marker"):
            fullsolo.offline(self.mods)
        self.assertFalse((self.save / fullsolo.MARKER).exists(), "a foreign folder got the marker")
        (self.save / fullsolo.MARKER).write_text(fullsolo.MARKER_CONTENT, encoding="utf-8")
        (self.save / "slot-b.json").write_text(json.dumps({"capture_sha256": "0" * 64}), encoding="utf-8")
        with self.assertRaisesRegex(fullsolo.SetupError, "not installed"):
            fullsolo.offline(self.mods)
        with self.assertRaisesRegex(fullsolo.SetupError, "not installed"):
            fullsolo.build(self.mods, None, False)
        self.assertNotIn("FullSoloOffline", mod_lines(self.order))
        fullsolo.build(self.mods, None, True)
        (aside,) = self.mods.glob(fullsolo.SAVE + "-*")
        self.assertTrue((aside / "slot-b.json").is_file(), "--new-save lost the old save")
        fullsolo.offline(self.mods)
        self.assertEqual([path.name for path in self.save.iterdir()], [fullsolo.MARKER])

    @unittest.skipIf(sys.platform == "win32", "folder names with backslashes")
    def test_finds_the_game_in_another_steam_library(self):
        steam = self.root / "Steam"
        (steam / "steamapps").mkdir(parents=True)
        library = self.root / "lib\\games"
        (library / "steamapps" / "common" / fullsolo.GAME_FOLDER / "binaries").mkdir(parents=True)
        escaped = str(library).replace("\\", "\\\\")
        (steam / "steamapps" / "libraryfolders.vdf").write_text(
            f'"libraryfolders"\n{{\n\t"1"\n\t{{\n\t\t"path"\t\t"{escaped}"\n\t}}\n}}\n', encoding="utf-8")
        self.assertEqual(fullsolo.find_game([self.root / "missing", steam]),
                         library / "steamapps" / "common" / fullsolo.GAME_FOLDER)


if __name__ == "__main__":
    unittest.main()

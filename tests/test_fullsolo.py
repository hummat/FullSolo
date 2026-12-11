"""Player tool boundaries: the player's mods stay listed, progress survives a rebuild, foreign saves stay untouched."""

import contextlib
import hashlib
import io
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import extract_local_data as extractor
import fullsolo
from test_resync import ACCOUNT, capture_lines, http

HEADER = ["-- ####", "-- Enter user mod names below, separated by line.", "-- ####"]
# Responses for the adapter's other required entries (fullsolo.REQUIRED), which capture_lines leaves out.
REQUIRED_PATHS = [
    f"/data/{ACCOUNT}/account",
    f"/data/{ACCOUNT}/account/data/core",
    f"/data/{ACCOUNT}/account/data/legal",
    f"/data/{ACCOUNT}/account/migrations/status",
    "/master-data/meta/items",
    "/gameplay/config/sessions",
    "/game-version/status?gameVersion=1",
    "/data/account/crafting/costs",
    "/data/crafting/costs/traits/purchase",
    "/data/crafting/settings/mastery",
    "/data/havoc/settings",
    f"/data/{ACCOUNT}/account/traits/",
    f"/data/{ACCOUNT}/account/commendations?includeStats=true",
    f"/data/{ACCOUNT}/account/commendations?includeAll=true",
]


def mod_lines(path: Path) -> list[str]:
    return [line for line in path.read_text(encoding="utf-8").splitlines() if fullsolo.is_mod_line(line)]


def read(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


class GameFolder(unittest.TestCase):
    def setUp(self):
        self.out = self.enterContext(contextlib.redirect_stdout(io.StringIO()))
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        extractor.LOCAL.mkdir(exist_ok=True)
        local = Path(tempfile.mkdtemp(dir=extractor.LOCAL))
        self.addCleanup(shutil.rmtree, local)
        self.enterContext(mock.patch.object(fullsolo, "LOCAL", local))
        steamapps = self.root / "steamapps"
        self.mods = steamapps / "common" / fullsolo.GAME_FOLDER / "mods"
        (self.mods / "dmf").mkdir(parents=True)
        (self.mods / "SoloPlay").mkdir()
        self.app_manifest = steamapps / fullsolo.APP_MANIFEST
        self.set_build("100")
        self.order = self.mods / fullsolo.LOAD_ORDER
        lines = [*HEADER, "FullSoloOffline", "BetterBots", "SoloPlay", "", "NumericUI"]
        self.order.write_bytes(("\r\n".join(lines) + "\r\n").encode("utf-8"))
        self.data = self.mods / "FullSoloOffline" / "data"
        self.installed_build = self.mods / "FullSoloOffline" / fullsolo.INSTALLED_BUILD
        self.marker = self.mods / "FullSoloProbe" / fullsolo.CAPTURE_MARKER
        self.save = self.mods / fullsolo.SAVE
        self.start = time.time()
        self.captures = 0

    def set_build(self, build_id: str) -> None:
        self.app_manifest.write_text(
            f'"AppState"\n{{\n\t"appid"\t\t"1361210"\n\t"buildid"\t\t"{build_id}"\n}}\n', encoding="utf-8"
        )

    def online(self) -> None:
        """online, with a marker older than the captures written after it and newer than those before."""
        fullsolo.online(self.mods)
        if self.marker.is_file():
            stamp = self.start + self.captures + 0.5
            os.utime(self.marker, (stamp, stamp))

    def write_capture(self, tag: str, required: bool = True, cut: bool = False) -> tuple[Path, str]:
        """A capture where the probe writes it, newer than the ones before; `cut` ends it mid-record."""
        self.captures += 1
        lines = capture_lines(tag)
        if required:
            lines.append(
                json.dumps(
                    {
                        "seq": 50,
                        "kind": "promise",
                        "label": "Account.get_selected_character",
                        "data": {"ok": True, "value": {"tag": tag}},
                    }
                )
            )
            lines += [http(seq, path, {"tag": tag}) for seq, path in enumerate(REQUIRED_PATHS, 51)]
        text = "\n".join(lines) + "\n"
        path = self.mods / "FullSoloProbe" / f"capture-{self.captures:03d}.jsonl"
        path.write_text(text[:-20] if cut else text, encoding="utf-8")
        stamp = self.start + self.captures
        os.utime(path, (stamp, stamp))
        return path, hashlib.sha256(path.read_bytes()).hexdigest()

    def test_load_order_keeps_comments_line_endings_and_player_mods(self):
        fullsolo.set_load_order(self.mods, ["FullSoloOffline", "SoloPlay"])
        raw = self.order.read_bytes().decode("utf-8")
        self.assertEqual(raw.split("\r\n")[:3], HEADER, "the header comments moved")
        self.assertNotIn("\n", raw.replace("\r\n", ""), "CRLF line endings were mixed")
        self.assertEqual(mod_lines(self.order), ["FullSoloOffline", "SoloPlay", "BetterBots", "NumericUI"])
        fullsolo.set_load_order(self.mods, [])
        self.assertEqual(
            mod_lines(self.order), ["SoloPlay", "BetterBots", "NumericUI"], "online must drop only FullSolo's mods"
        )

    def test_online_records_only_when_the_offline_data_needs_it(self):
        self.online()
        self.assertEqual(self.marker.read_text(encoding="utf-8"), "100", "no offline data: no recording")
        self.assertEqual(
            mod_lines(self.order),
            ["FullSoloProbe", "BetterBots", "SoloPlay", "NumericUI"],
            "the probe must load first and FullSoloOffline not at all",
        )
        self.write_capture("old")
        fullsolo.offline(self.mods)
        self.assertFalse(self.marker.exists())
        self.assertEqual(self.installed_build.read_text(encoding="utf-8"), "100")

        self.online()
        self.assertFalse(self.marker.exists(), "the same game build recorded again")
        self.assertEqual(mod_lines(self.order), ["SoloPlay", "BetterBots", "NumericUI"])
        self.app_manifest.unlink()
        self.online()
        self.assertFalse(self.marker.exists(), "an unreadable build id counts as a game update")
        self.set_build("101")
        self.online()
        self.assertEqual(self.marker.read_text(encoding="utf-8"), "101", "a game update recorded nothing")
        self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")
        self.marker.unlink()
        self.installed_build.write_text("101", encoding="utf-8")
        self.online()
        self.assertFalse(self.marker.exists())
        self.installed_build.unlink()
        self.online()
        self.assertTrue(self.marker.is_file(), "data without a build record (an earlier release) recorded nothing")

    def test_rebuild_from_a_new_capture_keeps_progress_and_captures(self):
        self.online()
        first, base = self.write_capture("old")
        fullsolo.offline(self.mods)
        self.assertTrue((self.mods / "FullSoloOffline" / "FullSoloOffline.mod").is_file())
        self.assertEqual(read(self.data / "manifest.json")["capture_sha256"], base)
        self.assertEqual((self.save / fullsolo.MARKER).read_text(encoding="utf-8"), fullsolo.MARKER_CONTENT)
        self.assertEqual(mod_lines(self.order), ["FullSoloOffline", "SoloPlay", "BetterBots", "NumericUI"])
        (self.save / "slot-a.json").write_text(json.dumps({"capture_sha256": base, "generation": 1}), encoding="utf-8")

        self.set_build("101")
        self.online()
        self.assertTrue(first.is_file(), "reinstalling the probe deleted a capture")
        self.write_capture("new")
        fullsolo.offline(self.mods)
        manifest = read(self.data / "manifest.json")
        self.assertEqual(manifest["capture_sha256"], base, "the rebuild broke the save's binding")
        self.assertEqual(read(self.data / "game_settings.json")["tag"], "new", "game data stayed old")
        self.assertEqual(read(self.data / "characters.json")["tag"], "old", "operatives were replaced")
        fullsolo.build(self.mods, None, False)
        self.assertEqual(read(self.data / "manifest.json"), manifest, "the same capture merged again")
        fullsolo.offline(self.mods)
        self.assertEqual(read(self.data / "manifest.json"), manifest)
        self.assertTrue((self.save / "slot-a.json").is_file(), "offline touched the existing save")

    def test_rebuild_reports_saved_gear_whose_item_the_new_game_data_lacks(self):
        # Issue #4: a patch dropped an item saved gear uses; the build installs and names it, the save stays.
        self.online()
        _, base = self.write_capture("old")
        fullsolo.offline(self.mods)
        gear = {"characterId": ACCOUNT, "slots": ["slot_primary"], "masterDataInstance": {"id": "removed_item"}}
        slot = self.save / "slot-a.json"
        slot.write_text(
            json.dumps({"capture_sha256": base, "generation": 1, "state": {"gear_added": {"g1": gear}}}),
            encoding="utf-8",
        )
        saved = slot.read_bytes()
        self.write_capture("new")
        self.out.seek(0)
        self.out.truncate()
        fullsolo.build(self.mods, None, False)
        self.assertEqual(read(self.data / "game_settings.json")["tag"], "new", "the build did not install")
        self.assertIn("The game data lacks 1 item(s) that 1 owned gear item(s) use", self.out.getvalue())
        self.assertIn("removed_item (1)", self.out.getvalue())
        self.assertEqual(slot.read_bytes(), saved, "the build changed the save")

    def test_offline_keeps_the_installed_data_when_the_recording_is_unusable(self):
        self.online()
        _, base = self.write_capture("old")
        fullsolo.offline(self.mods)
        manifest = read(self.data / "manifest.json")
        for capture in ({"cut": True}, {"required": False}):
            with self.subTest(**capture):
                self.set_build(str(101 + self.captures))
                self.online()
                path, _ = self.write_capture("new", **capture)
                self.out.seek(0)
                self.out.truncate()
                fullsolo.offline(self.mods)
                self.assertIn(f"Warning: {path.name} is unusable", self.out.getvalue())
                self.assertEqual(read(self.data / "manifest.json"), manifest, "the installed data changed")
                self.assertTrue(self.marker.is_file(), "the next online start would not record again")
                self.assertEqual(self.installed_build.read_text(encoding="utf-8"), "100")
                self.assertEqual(mod_lines(self.order)[:2], ["FullSoloOffline", "SoloPlay"])
                self.set_build("100")
                self.online()
                self.assertTrue(self.marker.is_file(), "online dropped the pending recording")

        # A capture written before online asked for the recording is not that recording.
        self.marker.unlink()
        self.write_capture("stale")
        self.set_build("200")
        self.online()
        self.out.seek(0)
        self.out.truncate()
        fullsolo.offline(self.mods)
        self.assertIn("no capture was recorded", self.out.getvalue())
        self.assertEqual(read(self.data / "manifest.json")["capture_sha256"], base)

    def test_offline_without_data_needs_a_usable_recording(self):
        with self.assertRaisesRegex(fullsolo.SetupError, "Play online"):
            fullsolo.offline(self.mods)
        self.online()
        self.write_capture("old", required=False)
        with self.assertRaisesRegex(fullsolo.SetupError, "lacks selected_character"):
            fullsolo.offline(self.mods)
        self.assertFalse(self.data.exists())
        self.assertFalse(self.save.exists())
        self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")

    def test_refuses_saves_the_adapter_would_refuse(self):
        self.online()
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
            f'"libraryfolders"\n{{\n\t"1"\n\t{{\n\t\t"path"\t\t"{escaped}"\n\t}}\n}}\n', encoding="utf-8"
        )
        self.assertEqual(
            fullsolo.find_game([self.root / "missing", steam]), library / "steamapps" / "common" / fullsolo.GAME_FOLDER
        )

    def test_status_names_the_next_step(self):
        database = self.mods.parent / "bundle" / "bundle_database.data"
        database.parent.mkdir()
        database.write_bytes(fullsolo.MOD_LOADER_BUNDLE)

        def next_step() -> str:
            self.out.seek(0)
            self.out.truncate()
            fullsolo.status(self.mods)
            return self.out.getvalue().splitlines()[-1]

        self.assertIn("run online", next_step(), "FullSoloOffline first in the load order, but no offline data")
        self.online()
        self.assertIn("while online", next_step(), "recording asked for, nothing recorded yet")
        self.write_capture("old")
        self.assertEqual(next_step(), "Next: run offline (Play offline)")
        fullsolo.offline(self.mods)
        self.assertEqual(next_step(), "Next: start Darktide from Steam")
        self.set_build("101")
        self.assertIn("Darktide was updated", next_step())
        database.write_bytes(b"database")
        self.assertEqual(next_step(), "Next: run offline (Play offline), which switches mods on again")

    @unittest.skipIf(sys.platform == "win32", "a shell script stands in for dtkit-patch")
    def test_switches_mods_on_with_the_mod_loaders_patcher(self):
        game = self.mods.parent
        database = game / "bundle" / "bundle_database.data"
        database.parent.mkdir()
        database.write_bytes(b"database")
        with self.assertRaisesRegex(fullsolo.SetupError, "dtkit-patch/releases"):
            fullsolo.switch_mods_on(game)
        patcher = game / "tools" / "dtkit-patch"
        patcher.parent.mkdir()
        patcher.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        patcher.chmod(0o755)
        with self.assertRaisesRegex(fullsolo.SetupError, "could not switch mods on"):
            fullsolo.switch_mods_on(game)
        patcher.write_text(
            '#!/bin/sh\n[ "$1" = --patch ] && printf %s 9ba626afa44a3aa3.patch_999 >>"$2/bundle_database.data"\n',
            encoding="utf-8",
        )
        fullsolo.switch_mods_on(game)
        self.assertTrue(fullsolo.mods_switched_on(game), "the patcher ran without --patch and the bundle folder")
        patcher.unlink()
        fullsolo.switch_mods_on(game)  # Mods are on, so the missing patcher must not matter.


if __name__ == "__main__":
    unittest.main()

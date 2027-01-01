"""Player tool boundaries: the player's mods stay listed, progress survives a rebuild, foreign saves stay untouched."""

import contextlib
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import cache_data
import extract_local_data as extractor
import fullsolo
import resync
from test_cache_data import cache_rows, write_cache
from test_resync import ACCOUNT, CREATED_ONLINE, FIRST, capture_lines, http

HEADER = ["-- ####", "-- Enter user mod names below, separated by line.", "-- ####"]
FOREIGN = "99999999-9999-9999-9999-999999999999"
GEAR = f"/v2/data/{ACCOUNT}/account/gear?limit=500"
CATALOGUE = "/items/versions/v/catalogue.json"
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
        self.online_marker = self.marker.with_name(fullsolo.ONLINE_MARKER)
        self.online_capture = self.marker.with_name(fullsolo.ONLINE_CAPTURE)
        self.pending = self.data.with_name("import")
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

    def operative_capture(
        self,
        tag: str,
        *,
        id: str = FIRST,
        slots: int = 3,
        cut_gear: bool = False,
        batch: bool = False,
        progressed: bool = True,
        credits: int = 100,
        bought: bool = False,
        penance_xp: int | None = None,
        penance_track: dict | None = None,
    ) -> Path:
        def gear(uuid: str, owner: str | None, rarity: int) -> dict:
            return {
                "uuid": uuid,
                "characterId": owner,
                "slots": ["slot_primary"],
                "masterDataInstance": {"id": "weapon", "overrides": {"rarity": rarity}},
            }

        def character(id: str, name: str, weapon: str, archetype: str) -> dict:
            return {
                "id": id,
                "name": name,
                "archetype": archetype,
                "inventory": {"slot_primary": weapon},
                "gender": "male",
                "selected_voice": "voice",
                "character_height": 1,
                "lore": {},
                "vocation": {"talents": f"{tag}:{name}", "expertise": "expertise"},
            }

        base = tag == "base"
        target = character(id, "Scum", "old" if base else "online", "broker")
        other = character(CREATED_ONLINE, "Other", "other", "zealot")
        prefix = f"/data/{ACCOUNT}"
        required = {
            f"{prefix}/account": {"sub": ACCOUNT, "characterSlots": slots, "rename": {}},
            f"{prefix}/account/data/core": {
                "data": [
                    {
                        "typePath": ["core"],
                        "value": {
                            "selected_character": CREATED_ONLINE,
                            "has_created_first_character": True,
                            "has_completed_onboarding": True,
                        },
                    }
                ]
            },
            f"{prefix}/account/data/legal": {"data": [{"typePath": ["legal"], "value": {"privacy_policy": 1}}]},
            f"{prefix}/account/migrations/status": {"status": {}},
            "/master-data/meta/items": {"playerItems": {"href": CATALOGUE, "version": "v"}},
            "/game-version/status?gameVersion=1": {"allowed": True},
            "/data/account/crafting/costs": {"costs": {"weapon": {}, "gadget": {}}},
            "/data/crafting/settings/mastery": {"extractMastery": {}},
            f"{prefix}/account/commendations?includeStats=true": {"stats": {}, "commendations": {}},
            f"{prefix}/account/commendations?includeAll=true": {
                "commendations": [
                    *([{"id": "online_penance", "complete": True}] if bought else []),
                    # A mission penance, completed online after the base recording.
                    *(
                        [{"id": "mission_penance", "complete": not base, "trigger": "server", "score": 5}]
                        if penance_xp is not None
                        else []
                    ),
                ]
                or {}
            },
        }
        account_wallet = {"wallets": [{"balance": {"type": "credits", "amount": credits}, "owner": ACCOUNT}]}
        progression = {
            "id": id,
            "type": "character",
            "currentLevel": 16,
            "currentXp": 12000,
            "talentPoints": 16,
            "expertisePoints": 0,
        }
        levels = [] if base or not progressed else [progression]
        if batch:
            levels = [
                dict(
                    progression,
                    currentLevel=1,
                    currentXp=0,
                    currentXpInLevel=0,
                    neededXpForNextLevel=10,
                ),
                dict(
                    progression,
                    id=CREATED_ONLINE,
                    currentLevel=1,
                    currentXp=0,
                    currentXpInLevel=0,
                    neededXpForNextLevel=10,
                ),
            ]
        records = {
            **{path: required.get(path, {}) for path in REQUIRED_PATHS},
            f"{prefix}/characters": {"characters": [target, other]},
            f"{prefix}/progression": {"progressionInfo": levels},
            f"{prefix}/account/wallets": account_wallet,
            "/game-settings": {"properties": {"tag": tag}},
            GEAR: {
                "_embedded": {
                    "items": [
                        gear("other", CREATED_ONLINE, 2 if base else 5),
                        gear("old" if id == FIRST else "new-spare", id, 1 if base else 3),
                        *([gear("crafted", id, 1)] if base else []),
                    ]
                },
                "_links": {"next": {"href": GEAR + "&cursor=next"}},
            },
        }
        if penance_xp is not None:
            track = resync.PENANCE_TRACK_STATE.removeprefix("track_state_").removesuffix(".json")
            records[f"/tracks/{track}"] = {
                "id": track,
                "tiers": [{"xpLimit": limit, "rewards": {}} for limit in (50, 105, 1000)],
            }
            records[f"{prefix}/trackstate/{track}?errorOnEmpty=false"] = penance_track or {
                "track": {"id": track, "state": {"xpTracked": penance_xp, "rewarded": 0}}
            }
        if batch:
            records["/data/experience-table/character"] = {"levelCurve": [0, 10, 30]}
            if not base:
                # The score screen refetched only this operative after the mission.
                records[f"{prefix}/progression/character/{FIRST}"] = dict(
                    levels[0], currentLevel=2, currentXp=10, neededXpForNextLevel=20
                )
            # A foreign operative's record can occur after our own progression with the same entity id.
            records[f"/data/{FOREIGN}/progression"] = {
                "progressionInfo": [dict(progression, id=CREATED_ONLINE, currentXp=99999)]
            }
        if not cut_gear:
            records[GEAR + "&cursor=next"] = {
                "_embedded": {
                    "items": [] if base else [gear("online", id, 4), *([gear("bought", None, 1)] if bought else [])]
                },
                "_links": {},
            }
        for owner in (id, CREATED_ONLINE):
            route = f"{prefix}/characters/{owner}"
            records.update(
                {
                    f"{route}/data/narrative": {"data": [], "tag": tag},
                    f"{route}/data/narrative|events": {"data": [], "tag": tag},
                    f"{route}/access": {"access": [], "tag": tag},
                    f"{route}/campaigns/player-journey/skip": {"skippable": base},
                    f"{route}/difficulty": {"tag": tag},
                    f"{route}/wallets": {"wallets": [], "tag": tag},
                }
            )
        if not base:
            records[f"/data/{FOREIGN}/characters"] = {"characters": [character(FOREIGN, "Visitor", "x", "zealot")]}
        lines = [
            json.dumps({"seq": seq, "kind": "promise", "label": label, "data": {"ok": True, "value": value}})
            for seq, label, value in (
                (1, "BackendManager.authenticate", {"sub": ACCOUNT, "account_name": "synthetic"}),
                (2, "Account.get_selected_character", CREATED_ONLINE),
            )
        ]
        lines += [http(seq, path, body) for seq, (path, body) in enumerate(records.items(), 3)]
        lines.append(
            http(
                100,
                CATALOGUE,
                {"weapon": {"item_type": "WEAPON_MELEE", "slots": ["slot_primary"]}},
                label="BackendManager.url_request",
            )
        )
        self.captures += 1
        path = self.mods / "FullSoloProbe" / f"capture-{self.captures:03d}.jsonl"
        path.write_text("\n".join(lines) + "\n", encoding="utf-8")
        stamp = self.start + self.captures
        os.utime(path, (stamp, stamp))
        return path

    def operative_save(
        self, *, slots: int = 3, deleted: bool = False, penance_xp: int | None = None, penances: dict | None = None
    ) -> dict:
        self.online()
        self.operative_capture("base", slots=slots, penance_xp=penance_xp)
        fullsolo.offline(self.mods)
        state = {
            "characters": {FIRST: {"vocation": {"talents": "offline"}, "inventory": {"slot_primary": "offline"}}},
            "progression": {FIRST: {"currentXp": 9}, CREATED_ONLINE: {"currentXp": 42}},
            "wallets": {ACCOUNT: {"credits": {"amount": 200}}},
            "gear_added": {
                "offline": {
                    "characterId": FIRST,
                    "slots": ["slot_primary"],
                    "masterDataInstance": {"id": "weapon", "overrides": {}},
                }
            },
            "gear_crafted": {"old": {"rarity": 2}, "offline": {"rarity": 3}, "crafted": {"rarity": 4}},
            "gear_removed": {"old": True},
            "selected_character": CREATED_ONLINE,
            "mission_seq": 25,
        }
        if deleted:
            state["deleted"] = {FIRST: True}
        if penances is not None:
            state["penances"] = penances
        slot = {
            "capture_sha256": read(self.data / "manifest.json")["capture_sha256"],
            "account_sub": ACCOUNT,
            "version": 1,
            "generation": 3,
            "state": state,
        }
        (self.save / "slot-a.json").write_text(json.dumps(slot), encoding="utf-8")
        (self.save / "slot-b.json").write_text(json.dumps(dict(slot, generation=2, state={})), encoding="utf-8")
        return slot

    def assert_lua_loads_slot(self, generation: int = 4) -> None:
        def literal(value: object) -> str:
            # Fixture strings are ASCII, and JSON's escapes for them are also Lua string escapes.
            if isinstance(value, dict):
                return "{" + ",".join(f"[{literal(k)}]={literal(v)}" for k, v in value.items()) + "}"
            if isinstance(value, list):
                return "{" + ",".join(map(literal, value)) + "}"
            return json.dumps(value)

        # Decode the Python tool's actual JSON, then pass the same tables to the shipped Lua validators.
        files = {path.name: read(path) for path in self.data.glob("*.json")}
        files.update({name: read(self.save / name) for name in fullsolo.SLOTS})
        router = "mods/FullSoloOffline/scripts/mods/FullSoloOffline/"
        lua = f'''local files = {literal(files)}
dofile("tests/dml.lua")
local Router = dofile("{router}router.lua")
local Save = dofile("{router}save.lua")
local data, manifest = Router.load(function(name) return files[name] end)
local ok, errors = Router.validate(data, manifest)
assert(ok, table.concat(errors, "\\n"))
local function validate(state) return Router.validate_state(data, state) end
local opened = assert(Save.open({{open = function(path)
    if path == "FULLSOLO_SAVE" or files[path] then
        local bytes = path == "FULLSOLO_SAVE" and "{fullsolo.MARKER_CONTENT}" or path
        return {{read = function() return bytes end, close = function() end}}
    end
end}}, {{decode = function(bytes) return files[bytes] end}}, "",
{{capture_sha256 = manifest.capture_sha256, account_sub = data.authentication.sub,
  offline_import_id = manifest.offline_import_id}}, validate, function() end))
assert(opened.generation == {generation})
assert(validate(opened.state))
'''
        result = subprocess.run(["luajit", "-"], input=lua, text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)

    def snapshot(self) -> dict[Path, bytes]:
        return {
            path: path.read_bytes()
            for directory in (self.data, self.save, fullsolo.LOCAL / "data")
            for path in directory.rglob("*")
            if path.is_file()
        }

    def test_force_capture_without_a_game_update_keeps_the_rolling_snapshot(self):
        self.operative_save()
        binaries = self.mods.parent / "binaries"
        binaries.mkdir()
        script = """
Managers = { mod = { _mods = { { name = "FullSoloProbe" } } } }
Mods = { lua = { io = io }, file = { dofile = function(path) return dofile("../mods/" .. path .. ".lua") end } }
Mods.file.dofile("FullSoloProbe/scripts/mods/FullSoloProbe/early")
"""

        def launch_probe() -> None:
            result = subprocess.run(
                ["luajit", "-"], cwd=binaries, input=script, text=True, capture_output=True, timeout=5
            )
            self.assertEqual(result.returncode, 0, result.stderr)

        fullsolo.online(self.mods)
        self.online_capture.write_text("previous online session\n", encoding="utf-8")
        launch_probe()
        self.assertEqual(self.online_capture.read_bytes(), b"")
        self.assertFalse((self.marker.parent / "capture-002.jsonl").exists())
        self.online_capture.write_text("latest online session\n", encoding="utf-8")
        fullsolo.online(self.mods, capture=True)
        self.assertEqual(self.marker.read_text(), "100")
        self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")
        self.assertFalse(self.online_marker.exists())
        launch_probe()
        self.assertTrue((self.marker.parent / "capture-002.jsonl").is_file())
        self.assertEqual(self.online_capture.read_text(encoding="utf-8"), "latest online session\n")

    def test_recorder_keeps_a_store_response_two_requests_share_as_it_arrived(self):
        self.operative_save()
        binaries = self.mods.parent / "binaries"
        binaries.mkdir()
        fullsolo.online(self.mods)
        # BackendManager.title_request answers an identical request in flight with the same promise
        # (backend_manager.lua:369-390), and StoreFront.init wraps the offers in the response body, each
        # with a link back to its store (store_front.lua:8-21, offer.lua:6-10).
        script = """
local queue = {}
local shared = { next = function(_, on_ok) queue[#queue + 1] = on_ok end }
local BackendManager = { __class_name = "BackendManager", title_request = function() return shared end }
BackendManager.__index = BackendManager
Managers = {
    mod = { _mods = { { name = "FullSoloProbe" } } },
    backend = setmetatable({}, BackendManager),
}
Mods = { lua = { io = io }, file = { dofile = function(path) return dofile("../mods/" .. path .. ".lua") end } }
Mods.file.dofile("FullSoloProbe/scripts/mods/FullSoloProbe/early")
for _ = 1, 2 do
    Managers.backend:title_request("/store/storefront/credits_store_dauntless"):next(function(response)
        response.body.personal[1] = { offerId = "offer", _store_front = { data = response.body } }
    end)
end
local response = { status = 200, body = { personal = { { offerId = "offer" } } } }
for _, on_ok in ipairs(queue) do on_ok(response) end
"""
        result = subprocess.run(["luajit", "-"], cwd=binaries, input=script, text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        records = [json.loads(line) for line in self.online_capture.read_text(encoding="utf-8").splitlines()]
        bodies = [record["data"]["value"]["body"] for record in records if record["kind"] == "http"]
        self.assertEqual(bodies, [{"personal": [{"offerId": "offer"}]}])

    def test_import_stages_only_newer_own_operative_and_keeps_active_save(self):
        self.operative_save()
        # Add an offline level to an operative whose captured baseline is level 1.
        original = self.operative_capture("base", batch=True)
        fullsolo.build(self.mods, original, new_save=True)
        snapshot = read(self.data / "manifest.json")
        base = {
            "version": 1,
            "account_sub": ACCOUNT,
            "capture_sha256": snapshot["capture_sha256"],
            "generation": 5,
            "state": {"progression": {FIRST: {"currentXp": 35}}, "mission_seq": 9},
        }
        slot = self.save / "slot-a.json"
        slot.parent.mkdir()
        (self.save / fullsolo.MARKER).write_text(fullsolo.MARKER_CONTENT, encoding="utf-8")
        slot.write_text(json.dumps(base), encoding="utf-8")
        source = self.operative_capture("online", batch=True)
        source.rename(self.online_capture)
        before = (self.data / "characters.json").read_bytes()
        fullsolo.offline(self.mods)

        pending = read(self.pending / "pending.json")
        # The other operative changed online without earning experience, so only its build is offered.
        build = pending["operatives"].pop()
        self.assertEqual((build["id"], "build" in build), (CREATED_ONLINE, True))
        self.assertEqual(
            pending["operatives"],
            [
                {
                    "id": FIRST,
                    "name": "Scum",
                    "archetype": "broker",
                    "offline_level": 3,
                    "online_level": 2,
                    "online_xp": 10,
                    "offline_progress": True,
                },
            ],
        )
        self.assertEqual(read(self.pending / "state.json"), {"progression": {}, "mission_seq": 9})
        self.assertEqual(read(slot), base)
        self.assertEqual((self.data / "characters.json").read_bytes(), before)
        staged = self.pending / "data"
        target, other = read(staged / "characters.json")["characters"]
        self.assertEqual(target["inventory"], {"slot_primary": "online"})
        self.assertEqual(other["vocation"]["talents"], "online:Other")

        base["generation"] = 6
        slot.write_text(json.dumps(base), encoding="utf-8")
        fullsolo.offline(self.mods)
        refreshed = read(self.pending / "pending.json")
        self.assertEqual(refreshed["base_generation"], 6)
        self.assertNotEqual(refreshed["id"], pending["id"], "a stale import kept its earlier accept token")
        pending = refreshed
        # Simulate the save generation that Lua wrote, then interrupt the first finalization rename.
        (self.pending / "accept").write_text(pending["id"], encoding="utf-8")
        committed = dict(base, generation=7, state=read(self.pending / "state.json"), offline_import_id=pending["id"])
        committed_path = self.save / "slot-b.json"
        committed_path.write_text(json.dumps(committed), encoding="utf-8")
        self.data.rename(self.pending / "base")
        fullsolo.offline(self.mods)
        self.assertEqual(read(self.data / "characters.json")["characters"][0], target)
        self.assertEqual(read(committed_path), committed)
        self.assertFalse(self.pending.exists())
        self.assert_lua_loads_slot(generation=7)

    def test_import_offers_a_look_changed_online_and_keeps_offline_progress(self):
        # Player report of 2026-12-21: appearance changed online never reached the offline save.
        self.operative_save()
        original = self.operative_capture("base", batch=True)
        fullsolo.build(self.mods, original, new_save=True)
        self.save.mkdir()
        (self.save / fullsolo.MARKER).write_text(fullsolo.MARKER_CONTENT, encoding="utf-8")
        progress = {
            "progression": {CREATED_ONLINE: {"currentXp": 35}},
            "narrative": {CREATED_ONLINE: {"events": {"seen": True}}},
        }
        slot = {
            "version": 1,
            "account_sub": ACCOUNT,
            "capture_sha256": read(self.data / "manifest.json")["capture_sha256"],
            "generation": 5,
            "state": progress | {"characters": {CREATED_ONLINE: {"character_height": 1.1}}},
        }
        (self.save / "slot-a.json").write_text(json.dumps(slot), encoding="utf-8")
        self.operative_capture("online", batch=True).rename(self.online_capture)
        fullsolo.offline(self.mods)

        pending = self.choose({FIRST: False, CREATED_ONLINE: True}, None)
        self.assertIn("build", pending["operatives"][1])
        fullsolo.offline(self.mods)
        pending = read(self.pending / "pending.json")
        self.assertEqual([entry["id"] for entry in pending["operatives"]], [CREATED_ONLINE])
        state = read(self.pending / "state.json")
        self.assertEqual(state, progress | {"characters": {}}, "offline progress lost or the offline look kept")
        staged = self.pending / "data"
        scum, other = read(staged / "characters.json")["characters"]
        self.assertEqual((scum["vocation"]["talents"], other["vocation"]["talents"]), ("base:Scum", "online:Other"))
        gear = {
            item["uuid"]: item for page in staged.glob("gear_page_*.json") for item in read(page)["_embedded"]["items"]
        }
        self.assertEqual(gear["other"]["masterDataInstance"]["overrides"]["rarity"], 5, "the online gear stayed out")
        self.assertEqual(read(staged / f"character_difficulty.{CREATED_ONLINE}.json"), {"tag": "base"})

        committed = dict(slot, generation=6, state=state, offline_import_id=pending["id"])
        (self.save / "slot-b.json").write_text(json.dumps(committed), encoding="utf-8")
        fullsolo.offline(self.mods)
        self.assertFalse(self.pending.exists(), "the imported build was offered again")
        self.assert_lua_loads_slot(generation=6)

    def test_a_declined_look_is_not_offered_again_until_it_changes(self):
        self.operative_save()
        original = self.operative_capture("base", batch=True)
        fullsolo.build(self.mods, original, new_save=True)
        self.save.mkdir()
        (self.save / fullsolo.MARKER).write_text(fullsolo.MARKER_CONTENT, encoding="utf-8")
        slot = {
            "version": 1,
            "account_sub": ACCOUNT,
            "capture_sha256": read(self.data / "manifest.json")["capture_sha256"],
            "generation": 5,
            "state": {},
        }
        (self.save / "slot-a.json").write_text(json.dumps(slot), encoding="utf-8")
        self.operative_capture("online", batch=True).rename(self.online_capture)
        fullsolo.offline(self.mods)
        self.choose({FIRST: False, CREATED_ONLINE: False}, None)
        fullsolo.offline(self.mods)
        for tag, offered in (("online", []), ("later", [CREATED_ONLINE])):
            self.operative_capture(tag, batch=True, credits=175).rename(self.online_capture)
            fullsolo.offline(self.mods)
            operatives = read(self.pending / "pending.json")["operatives"]
            self.assertEqual([entry["id"] for entry in operatives], offered)

    def test_import_offers_online_account_gains_without_operative_progress(self):
        self.operative_save()
        self.operative_capture("online", progressed=False, credits=150, bought=True).rename(self.online_capture)
        fullsolo.offline(self.mods)

        pending = read(self.pending / "pending.json")
        self.assertEqual(pending["operatives"], [])
        self.assertEqual(pending["account"], {"currencies": {"credits": 50}, "items": 2, "penances": True})
        state = read(self.pending / "state.json")
        self.assertEqual(
            state["wallets"], {ACCOUNT: {"credits": {"amount": 250}}}, "offline earnings or the gain got lost"
        )
        staged = self.pending / "data"
        self.assertEqual(read(staged / "account_wallets.json")["wallets"][0]["balance"]["amount"], 150)
        items = {
            item["uuid"]: item for page in staged.glob("gear_page_*.json") for item in read(page)["_embedded"]["items"]
        }
        self.assertIn("bought", items, "gear bought online is missing")
        self.assertEqual(items["old"]["masterDataInstance"]["overrides"]["rarity"], 1, "online changed offline gear")
        self.assertEqual(read(staged / "commendations.json")["commendations"][0]["id"], "online_penance")

        (self.pending / "accept").write_text(pending["id"], encoding="utf-8")
        committed = dict(read(self.save / "slot-a.json"), generation=4, state=state, offline_import_id=pending["id"])
        (self.save / "slot-b.json").write_text(json.dumps(committed), encoding="utf-8")
        fullsolo.offline(self.mods)
        self.assertFalse(self.pending.exists(), "the imported capture was offered again")
        self.assert_lua_loads_slot(generation=4)

    def import_penance_completed_online(
        self, penances: dict, *, base_xp: int = 100, xp: int = 105, track: dict | None = None
    ) -> tuple[dict, dict]:
        """A save with `penances` for a base where mission_penance is incomplete, then an online session that
        completed it; returns the staged offer and save state."""
        self.operative_save(penance_xp=base_xp, penances=penances)
        self.operative_capture("online", progressed=False, credits=150, penance_xp=xp, penance_track=track).rename(
            self.online_capture
        )
        fullsolo.offline(self.mods)
        return read(self.pending / "pending.json"), read(self.pending / "state.json")

    def test_import_drops_offline_completions_of_penances_completed_online(self):
        # The adapter refuses a save listing a penance the data holds complete as completed offline
        # (router_penances.lua penance_problem), so an import keeping one was skipped whole at startup.
        pending, state = self.import_penance_completed_online({"completed": {"mission_penance": True}})
        self.assertTrue(pending["account"].get("penances"), "the online penance progress was not offered")
        self.assertEqual(state["penances"], {"completed": {}}, "the penance completed online stayed in the save")
        track = read(self.pending / "data" / resync.PENANCE_TRACK_STATE)["track"]["state"]
        self.assertEqual(track, {"xpTracked": 105, "rewarded": 0}, "the penance's score left the track xp")

        (self.pending / "accept").write_text(pending["id"], encoding="utf-8")
        committed = dict(read(self.save / "slot-a.json"), generation=4, state=state, offline_import_id=pending["id"])
        (self.save / "slot-b.json").write_text(json.dumps(committed), encoding="utf-8")
        fullsolo.offline(self.mods)
        self.assertFalse(self.pending.exists(), "the import was not committed")
        self.assert_lua_loads_slot(generation=4)

    def test_import_keeps_offline_penances_when_a_penance_completed_online_was_claimed_offline(self):
        saved = {"completed": {"mission_penance": True}, "claimed": {"mission_penance": {"reward": "frame"}}}
        pending, state = self.import_penance_completed_online(saved)
        self.assertNotIn("penances", pending["account"], "dropping the claim would lose its reward gear")
        self.assertEqual(pending["account"]["currencies"], {"credits": 50})
        self.assertEqual(state["penances"], saved)
        staged = self.pending / "data"
        self.assertFalse(read(staged / "commendations.json")["commendations"][0]["complete"])
        self.assertEqual(read(staged / resync.PENANCE_TRACK_STATE)["track"]["state"]["xpTracked"], 100)

    def test_an_update_of_the_staging_rules_stages_a_pending_import_again(self):
        saved = {"completed": {"mission_penance": True}}
        with mock.patch.object(resync, "IMPORT_RULES", 1), mock.patch.object(resync, "fit_penances", return_value={}):
            _, state = self.import_penance_completed_online(saved)
        self.assertEqual(state["penances"], saved)
        fullsolo.offline(self.mods)
        self.assertEqual(read(self.pending / "state.json")["penances"], {"completed": {}}, "the old import stayed")

    def test_import_keeps_a_penance_track_tier_claimed_offline_reachable(self):
        # Tier 1 needs 105 xp: the base's 100 and the 5 of mission_penance, completed offline.
        saved = {"completed": {"mission_penance": True}, "track": {"1": {}}}
        pending, state = self.import_penance_completed_online(saved, xp=100)
        self.assertNotIn("penances", pending["account"], "the online xp lacks the score the claimed tier needs")
        self.assertEqual(state["penances"], saved)

    def test_import_takes_the_penance_track_with_the_tier_claimed_online(self):
        track = {"track": {"state": {"xpTracked": 105, "rewarded": 1}}}
        self.import_penance_completed_online({"completed": {"mission_penance": True}}, track=track)
        staged = read(self.pending / "data" / resync.PENANCE_TRACK_STATE)["track"]["state"]
        self.assertEqual(staged, {"xpTracked": 105, "rewarded": 1}, "a tier claimed online could be claimed again")

    def test_import_takes_online_penances_without_penance_track_xp(self):
        for track, offered in (({"track": {"state": {"rewarded": -1}}}, True), ({"track": None}, False)):
            with self.subTest(track=track):
                self.setUp()
                pending, _ = self.import_penance_completed_online(
                    {"completed": {"mission_penance": True}}, base_xp=0, track=track
                )
                self.assertEqual("penances" in pending["account"], offered)
                self.assertEqual(pending["account"]["currencies"], {"credits": 50})

    def choose(self, operatives: dict[str, bool], account: bool | None) -> dict:
        """Save the choice the import popup writes (early.lua show_import); returns the offer it answers."""
        pending = read(self.pending / "pending.json")
        choice = {"id": pending["id"], "operatives": operatives}
        if account is not None:
            choice["account"] = account
        (self.pending / "choice.json").write_text(json.dumps(choice), encoding="utf-8")
        return pending

    def offer_both(self) -> dict:
        """A save whose operative progressed offline, and an online capture where it and the account progressed."""
        slot = self.operative_save()
        self.operative_capture("online", credits=150, bought=True).rename(self.online_capture)
        fullsolo.offline(self.mods)
        return slot

    def test_import_offers_each_operative_and_the_account_changes_as_separate_choices(self):
        self.offer_both()
        pending = read(self.pending / "pending.json")
        (operative,) = pending["operatives"]
        self.assertEqual(operative["id"], FIRST)
        self.assertTrue(operative["offline_progress"], "offline progress since the last import went unmentioned")
        # The operative's own new weapon comes with its replacement, so the account changes count the other item.
        self.assertEqual(pending["account"], {"currencies": {"credits": 50}, "items": 1, "penances": True})

    def test_import_of_the_account_changes_alone_keeps_the_offline_operative(self):
        slot = self.offer_both()
        saved = self.snapshot()
        self.choose({FIRST: False}, True)
        fullsolo.offline(self.mods)

        pending = read(self.pending / "pending.json")
        self.assertEqual(pending["operatives"], [])
        self.assertEqual(pending["account"]["currencies"], {"credits": 50})
        self.assertEqual((self.pending / "accept").read_text(encoding="utf-8"), pending["id"])
        state = read(self.pending / "state.json")
        self.assertEqual(state["characters"], slot["state"]["characters"], "the declined operative was replaced")
        self.assertEqual(state["progression"], slot["state"]["progression"])
        self.assertEqual(state["wallets"], {ACCOUNT: {"credits": {"amount": 250}}})
        staged = read(self.pending / "data" / "characters.json")["characters"][0]
        self.assertEqual(staged["inventory"], {"slot_primary": "old"})
        for path in (self.save / "slot-a.json", self.save / "slot-b.json"):
            self.assertEqual(path.read_bytes(), saved[path], "the launcher changed the save")

    def test_import_of_an_operative_alone_keeps_the_offline_account(self):
        slot = self.offer_both()
        self.choose({FIRST: True}, False)
        fullsolo.offline(self.mods)

        pending = read(self.pending / "pending.json")
        self.assertEqual([entry["id"] for entry in pending["operatives"]], [FIRST])
        self.assertEqual(pending["account"], {})
        self.assertEqual((self.pending / "accept").read_text(encoding="utf-8"), pending["id"])
        state = read(self.pending / "state.json")
        self.assertNotIn(FIRST, state["characters"])
        self.assertEqual(state["wallets"], slot["state"]["wallets"], "declined account gains reached the save")
        staged = self.pending / "data"
        self.assertEqual(read(staged / "characters.json")["characters"][0]["inventory"], {"slot_primary": "online"})
        self.assertEqual(read(staged / "account_wallets.json")["wallets"][0]["balance"]["amount"], 100)
        self.assertNotIn(
            "bought",
            {item["uuid"] for page in staged.glob("gear_page_*.json") for item in read(page)["_embedded"]["items"]},
        )

    def test_import_answered_after_a_save_write_is_staged_again_onto_that_save(self):
        slot = self.offer_both()
        # A mod wrote the save before the player imported everything (BetterMelk creating the week's contracts),
        # so the popup kept the answers in choice.json instead of accepting (import.lua Import.answers).
        written = dict(slot, generation=4, state=dict(slot["state"], mission_seq=26))
        (self.save / "slot-b.json").write_text(json.dumps(written), encoding="utf-8")
        self.choose({FIRST: True}, True)
        fullsolo.offline(self.mods)

        pending = read(self.pending / "pending.json")
        self.assertEqual(pending["base_generation"], 4, "the import was staged onto the older save")
        self.assertEqual(read(self.pending / "state.json")["mission_seq"], 26, "the mod's write was lost")
        self.assertEqual([entry["id"] for entry in pending["operatives"]], [FIRST])
        self.assertEqual(pending["account"]["currencies"], {"credits": 50})
        self.assertEqual((self.pending / "accept").read_text(encoding="utf-8"), pending["id"])

    def test_declining_everything_keeps_the_save_and_offers_nothing_again_until_a_newer_capture(self):
        self.offer_both()
        self.choose({FIRST: False}, False)
        saved = self.snapshot()
        fullsolo.offline(self.mods)
        self.assertFalse(self.pending.exists())
        self.assertEqual(self.snapshot(), saved, "declining changed the data or the save")
        fullsolo.offline(self.mods)
        self.assertFalse(self.pending.exists(), "a declined part was offered again for the same capture")

        # A newer capture with more online gains offers the account changes again, but not the operative,
        # whose online experience didn't change.
        self.operative_capture("online", credits=175, bought=True).rename(self.online_capture)
        fullsolo.offline(self.mods)
        pending = read(self.pending / "pending.json")
        self.assertEqual(pending["operatives"], [])
        self.assertEqual(pending["account"]["currencies"], {"credits": 75})

    def test_offline_picks_newest_capture_and_ignores_a_cut_off_snapshot(self):
        self.operative_save()
        numbered = self.operative_capture("numbered")
        snapshot = self.operative_capture("snapshot")
        snapshot.rename(self.online_capture)
        fullsolo.offline(self.mods)
        self.assertEqual(read(self.data / "manifest.json")["game_data_source_capture"], self.online_capture.name)
        new_numbered = self.operative_capture("latest-numbered")
        fullsolo.offline(self.mods)
        self.assertEqual(read(self.data / "manifest.json")["game_data_source_capture"], new_numbered.name)
        self.assertTrue(numbered.exists(), "offline removed a numbered capture")
        before = self.snapshot()
        self.operative_capture("cut").replace(self.online_capture)
        with self.online_capture.open("a", encoding="utf-8") as file:
            file.write('{"seq":')
        stamp = self.start + self.captures
        os.utime(self.online_capture, (stamp, stamp))
        self.out.seek(0)
        self.out.truncate()
        fullsolo.offline(self.mods)
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.out.getvalue().count("Warning:"), 1)
        self.assertIn("online.jsonl is unusable", self.out.getvalue())

    def test_sync_operative_imports_online_progress_and_preserves_other_save_state(self):
        before = self.operative_save(deleted=True)
        source = self.operative_capture("online")
        # A previous build can leave a cache from the old operative snapshots.
        original = read(self.data / "manifest.json")
        fullsolo.prepare(source, hashlib.sha256(source.read_bytes()).hexdigest(), original, True, self.data)
        with mock.patch.object(sys, "argv", ["fullsolo", "sync-operative", "Scum", "--game", str(self.mods.parent)]):
            self.assertEqual(fullsolo.main(), 0)
        result = read(self.save / "slot-b.json")
        self.assertEqual(read(self.save / "slot-a.json"), before)
        self.assertEqual(result["generation"], 4)
        self.assertEqual(result["capture_sha256"], before["capture_sha256"])
        self.assertEqual(result["account_sub"], ACCOUNT)
        self.assertEqual(
            result["state"],
            {
                "characters": {},
                "progression": {CREATED_ONLINE: {"currentXp": 42}},
                "wallets": before["state"]["wallets"],
                "gear_added": before["state"]["gear_added"],
                "gear_crafted": {"offline": {"rarity": 3}, "crafted": {"rarity": 4}},
                "gear_removed": {},
                "deleted": {},
                "selected_character": CREATED_ONLINE,
                "mission_seq": 25,
            },
        )
        target, other = read(self.data / "characters.json")["characters"]
        self.assertEqual(target["inventory"], {"slot_primary": "online"})
        self.assertEqual(target["vocation"], {"talents": "online:Scum", "expertise": "expertise"})
        self.assertEqual(other["vocation"]["talents"], "base:Other")
        (progress,) = read(self.data / "progression.json")["progressionInfo"]
        self.assertEqual((progress["id"], progress["currentLevel"], progress["currentXp"]), (FIRST, 16, 12000))
        items = {
            item["uuid"]: item["masterDataInstance"]["overrides"]["rarity"]
            for page in self.data.glob("gear_page_*.json")
            for item in read(page)["_embedded"]["items"]
        }
        self.assertEqual(items, {"old": 3, "online": 4, "other": 2, "crafted": 1})
        for entry in ("narrative", "narrative_events", "access", "difficulty", "wallets"):
            self.assertEqual(read(self.data / f"character_{entry}.{FIRST}.json")["tag"], "online")
            self.assertEqual(read(self.data / f"character_{entry}.{CREATED_ONLINE}.json")["tag"], "base")
        self.assertFalse(read(self.data / f"character_journey_skip.{FIRST}.json")["skippable"])
        self.assertEqual(read(self.data / "game_settings.json")["properties"]["tag"], "base")
        (dataset,) = (fullsolo.LOCAL / "data").glob("*+op-*")
        self.assertEqual(read(dataset / "manifest.json"), read(self.data / "manifest.json"))
        self.assert_lua_loads_slot()
        fullsolo.build(self.mods, source, False)
        self.assertEqual(read(self.data / "game_settings.json")["properties"]["tag"], "online")
        self.assertEqual(read(self.data / "characters.json")["characters"][0], target)
        self.assertEqual(read(self.save / "slot-b.json"), result)

    def test_sync_adds_a_new_online_operative_without_deleting_the_offline_one(self):
        slot = self.operative_save()
        # The save keeps a slot the player emptied offline as false.
        slot["state"]["characters"][FIRST]["inventory"]["slot_attachment_2"] = False
        (self.save / "slot-a.json").write_text(json.dumps(slot), encoding="utf-8")
        source = self.operative_capture("online", id=FOREIGN)
        store = "credits_store_bespoke_weapons_broker"
        armoury = {"name": store, "catalog": {"id": "catalog"}, "personal": [], "public": []}
        with source.open("a", encoding="utf-8") as file:
            path = f"/store/storefront/{store}?accountId={ACCOUNT}&characterId={FOREIGN}"
            file.write(http(101, path, armoury) + "\n")
        stamp = self.start + self.captures
        os.utime(source, (stamp, stamp))
        # Play offline before the sync takes the recording's game data without the unknown operative's stores.
        fullsolo.offline(self.mods)
        self.assertEqual(read(self.data / "manifest.json")["game_data_source_capture"], source.name)
        fullsolo.sync_operative(self.mods, "Scum", source)
        self.assertEqual(
            read(self.data / f"storefront_{store}.{FOREIGN}.json"), armoury, "the new operative has no armoury"
        )
        self.assertEqual(
            [entry["id"] for entry in read(self.data / "characters.json")["characters"]],
            [FIRST, CREATED_ONLINE, FOREIGN],
        )
        state = read(self.save / "slot-b.json")["state"]
        self.assertEqual(state["progression"][FIRST], {"currentXp": 9})
        self.assertEqual(
            state["characters"][FIRST]["inventory"],
            {"slot_primary": "offline", "slot_attachment_2": False},
            "the other operative's emptied slot was lost",
        )
        self.assert_lua_loads_slot()

    def test_sync_refuses_unusable_inputs_without_touching_data_or_save(self):
        self.operative_save(slots=2)
        source = self.operative_capture("online")
        for name in ("Visitor", "Missing"):
            with self.subTest(name=name):
                before = self.snapshot()
                with self.assertRaisesRegex(ValueError, "no operative"):
                    fullsolo.sync_operative(self.mods, name, source)
                self.assertEqual(self.snapshot(), before)
        before = self.snapshot()
        for tag, text, failure, message in (
            ("duplicate", source.read_text().replace('"name": "Other"', '"name": "Scum"'), ValueError, "more than one"),
            ("foreign", source.read_text().replace(ACCOUNT, FOREIGN), ValueError, "another account"),
            ("cut", source.read_text() + '{"seq":', fullsolo.CaptureError, "cut-off"),
            ("gear", self.operative_capture("incomplete", cut_gear=True).read_text(), ValueError, "gear listing"),
            ("slots", self.operative_capture("another-operative", id=FOREIGN).read_text(), ValueError, "no free"),
        ):
            with self.subTest(tag=tag):
                capture = source.with_name(tag + ".jsonl")
                capture.write_text(text, encoding="utf-8")
                with self.assertRaisesRegex(failure, message):
                    fullsolo.sync_operative(self.mods, "Scum", capture)
                self.assertEqual(self.snapshot(), before)
        for field in ("account_sub", "capture_sha256"):
            with self.subTest(binding=field):
                older = self.save / "slot-b.json"
                slot = read(older)
                older.write_text(json.dumps(dict(slot, **{field: FOREIGN})), encoding="utf-8")
                before = self.snapshot()
                with self.assertRaisesRegex(fullsolo.SetupError, "another account|not installed"):
                    fullsolo.sync_operative(self.mods, "Scum", source)
                self.assertEqual(self.snapshot(), before)
                older.write_text(json.dumps(slot), encoding="utf-8")
        for capture in (self.mods / "FullSoloProbe").glob("capture-*.jsonl"):
            capture.unlink()
        before = self.snapshot()
        with self.assertRaisesRegex(fullsolo.SetupError, "no capture"):
            fullsolo.sync_operative(self.mods, "Scum", None)
        self.assertEqual(self.snapshot(), before)

    def test_sync_restores_installed_data_when_alternate_slot_cannot_be_replaced(self):
        self.operative_save()
        source = self.operative_capture("online")
        before = {path: data for path, data in self.snapshot().items() if path.is_relative_to(self.mods)}
        with mock.patch.object(fullsolo.os, "replace", side_effect=PermissionError("slot is open")):
            with self.assertRaisesRegex(PermissionError, "slot is open"):
                fullsolo.sync_operative(self.mods, "Scum", source)
        self.assertEqual(
            {path: data for path, data in self.snapshot().items() if path.is_relative_to(self.mods)}, before
        )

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

    def test_online_chooses_numbered_capture_only_when_needed(self):
        self.online()
        self.assertEqual(self.marker.read_text(encoding="utf-8"), "100", "no offline data: no recording")
        self.assertEqual(
            mod_lines(self.order),
            ["FullSoloProbe", "FullSoloControl", "BetterBots", "SoloPlay", "NumericUI"],
            "the probe must load first and FullSoloOffline not at all",
        )
        self.write_capture("old")
        fullsolo.offline(self.mods)
        self.assertFalse(self.marker.exists())
        self.assertEqual(self.installed_build.read_text(encoding="utf-8"), "100")

        self.online()
        self.assertFalse(self.marker.exists(), "the same game build requested a numbered capture")
        self.assertTrue(self.online_marker.is_file(), "plain online did not request its snapshot")
        self.assertEqual(
            mod_lines(self.order), ["FullSoloProbe", "FullSoloControl", "SoloPlay", "BetterBots", "NumericUI"]
        )
        self.app_manifest.unlink()
        self.online()
        self.assertFalse(self.marker.exists(), "an unreadable build id counts as a game update")
        self.set_build("101")
        self.online()
        self.assertEqual(self.marker.read_text(encoding="utf-8"), "101", "a game update recorded nothing")
        self.assertFalse(self.online_marker.exists(), "a numbered capture also started the online snapshot")
        self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")
        self.marker.unlink()
        self.installed_build.write_text("101", encoding="utf-8")
        self.online()
        self.assertFalse(self.marker.exists())
        self.installed_build.unlink()
        self.online()
        self.assertTrue(self.marker.is_file(), "data without a build record (an earlier release) recorded nothing")

    def test_online_loads_the_build_sync_only_with_a_saved_slot(self):
        sync = self.mods / "FullSoloSync"
        self.online()
        self.write_capture("old")
        fullsolo.offline(self.mods)
        self.online()
        self.assertNotIn("FullSoloSync", mod_lines(self.order), "a save without a slot has no build to apply")
        self.assertFalse(sync.exists())

        binding = {"capture_sha256": read(self.data / "manifest.json")["capture_sha256"], "generation": 1}
        (self.save / "slot-b.json").write_text(json.dumps(binding), encoding="utf-8")
        for capture in (False, True):
            with self.subTest(capture=capture):
                fullsolo.online(self.mods, capture=capture)
                self.assertEqual(mod_lines(self.order)[:2], ["FullSoloProbe", "FullSoloSync"])
                self.assertNotIn("FullSoloOffline", mod_lines(self.order))
                self.assertTrue((sync / "FullSoloSync.mod").is_file())
                self.assertTrue((sync / "scripts" / "mods" / "FullSoloSync" / "plan.lua").is_file())
        self.marker.unlink()

        fullsolo.offline(self.mods)
        self.assertNotIn("FullSoloSync", mod_lines(self.order), "the offline game must not load the build sync")
        (self.save / fullsolo.MARKER).write_text("another tool's save", encoding="utf-8")
        fullsolo.online(self.mods)
        self.assertNotIn("FullSoloSync", mod_lines(self.order), "an unmarked save directory loaded the build sync")

    def test_online_switches_online_without_the_build_sync_when_the_save_marker_is_unreadable(self):
        self.online()
        self.write_capture("old")
        fullsolo.offline(self.mods)
        binding = {"capture_sha256": read(self.data / "manifest.json")["capture_sha256"], "generation": 1}
        (self.save / "slot-a.json").write_text(json.dumps(binding), encoding="utf-8")
        marker = self.save / fullsolo.MARKER
        for name, damage in (
            ("invalid UTF-8", lambda: marker.write_bytes(b"\xff\xfe fullsolo")),
            ("a directory", lambda: (marker.unlink(), marker.mkdir())),
        ):
            with self.subTest(marker=name):
                marker.write_text(fullsolo.MARKER_CONTENT, encoding="utf-8")
                fullsolo.offline(self.mods)
                self.assertIn("FullSoloOffline", mod_lines(self.order))
                damage()
                fullsolo.online(self.mods)
                self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")
                self.assertNotIn("FullSoloOffline", mod_lines(self.order), "the game stayed offline")
                self.assertNotIn("FullSoloSync", mod_lines(self.order))

    def test_rebuild_from_a_new_capture_keeps_progress_and_captures(self):
        self.online()
        first, base = self.write_capture("old")
        fullsolo.offline(self.mods)
        self.assertTrue((self.mods / "FullSoloOffline" / "FullSoloOffline.mod").is_file())
        self.assertEqual(read(self.data / "manifest.json")["capture_sha256"], base)
        self.assertEqual((self.save / fullsolo.MARKER).read_text(encoding="utf-8"), fullsolo.MARKER_CONTENT)
        self.assertEqual(
            mod_lines(self.order), ["FullSoloOffline", "SoloPlay", "FullSoloControl", "BetterBots", "NumericUI"]
        )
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

    def test_offline_without_any_recording_starts_a_new_account_from_the_game_cache(self):
        cache = cache_data.cache_file(self.mods)
        cache.parent.mkdir(parents=True)
        write_cache(cache, cache_rows(7))
        fullsolo.offline(self.mods)
        manifest = fullsolo.installed_manifest(self.mods)
        assert manifest is not None
        self.assertEqual(manifest["origin"], cache_data.ORIGIN)
        self.assertEqual(manifest["capture_sha256"], cache_data.CAPTURE_SHA256)
        self.assertEqual(json.loads((self.data / "characters.json").read_text()), {"characters": []})
        self.assertTrue((self.save / fullsolo.MARKER).is_file())
        self.assertEqual(mod_lines(self.order)[0], "FullSoloOffline")
        self.assertIn("new account", self.out.getvalue())
        # A recording replaces cache data that holds no progress.
        self.online()
        self.write_capture("first")
        fullsolo.offline(self.mods)
        manifest = fullsolo.installed_manifest(self.mods)
        assert manifest is not None
        self.assertNotIn("origin", manifest)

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

    def run_control(self, then: str = "") -> tuple[str, list[tuple[str, str]]]:
        """Load FullSoloControl as one game start does, run the Lua in `then`, and return the next start its
        mod options show and the notices it showed, as (type, text)."""
        script = f"""
local settings, shown, hooks, commands, popups = {{}}, {{}}, {{}}, {{}}, {{}}
local mod = {{
    set = function(_, id, value) settings[id] = value end,
    get = function(_, id) return settings[id] end,
    command = function(_, name, _, callback) commands[name] = callback end,
    hook_safe = function(_, _, method, hook) hooks[method] = hook end,
}}
get_mod = function() return mod end
APPLICATION_SETTINGS = {{ game_version = "1.14.3" }}
Mods = {{ lua = {{ io = io, os = os }},
    file = {{ dofile = function(path) return dofile("../mods/" .. path .. ".lua") end }} }}
Managers = {{ event = {{ _events = {{ event_add_notification_message = true }},
    trigger = function(_, event, kind, data)
        if event == "event_show_ui_popup" then
            popups[#popups + 1] = kind
            data(#popups)
        else
            shown[#shown + 1] = kind .. "\\t" .. (data.text or data)
        end
    end }} }}
dofile("../mods/FullSoloControl/scripts/mods/FullSoloControl/FullSoloControl.lua")
{then}
mod.update()
print("next_start\\t" .. settings.next_start)
for _, line in ipairs(shown) do print(line) end
"""
        result = subprocess.run(
            ["luajit", "-"], cwd=self.mods.parent / "binaries", input=script, text=True, capture_output=True, timeout=5
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = [line.split("\t", 1) for line in result.stdout.splitlines() if "\t" in line]
        return next(text for kind, text in lines if kind == "next_start"), [
            (kind, text) for kind, text in lines if kind in ("default", "alert")
        ]

    def test_log_command_copies_the_problems_of_every_fullsolo_mod(self):
        (self.mods.parent / "binaries").mkdir()
        fullsolo.install_mod(self.mods, fullsolo.CONTROL)
        _, shown = self.run_control("""
Clipboard = { put = function(text) copied = text; return true end }
print("[FullSoloOffline] REQUEST GET /social denied (100%% sure) state=StateTitle")
print("[FullSoloOffline] SAVE wrote generation=3")
print("[OtherMod] request denied")
commands.fullsolo("log")
shown[#shown + 1] = "default\\t" .. copied:gsub("\\n", "|")
""")
        self.assertIn(
            "FullSolo source checkout, Darktide 1.14.3, online||This session:|"
            "[FullSoloOffline] REQUEST GET /social denied (100% sure) state=StateTitle||"
            "Previous session:|no log found|",
            [text for _, text in shown],
        )

    def test_launch_applies_the_next_start_chosen_in_game_and_reports_it(self):
        alert = self.enterContext(mock.patch.object(fullsolo, "alert"))
        database = self.mods.parent / "bundle" / "bundle_database.data"
        database.parent.mkdir()
        database.write_bytes(fullsolo.MOD_LOADER_BUNDLE)
        (self.mods.parent / "binaries").mkdir()
        self.online()
        self.write_capture("old")
        fullsolo.offline(self.mods)
        choice = self.mods / fullsolo.CONTROL / fullsolo.NEXT_START
        choose_online = 'settings.next_start = "online"; mod.on_setting_changed("next_start")'

        # Without the launch option nothing applies the choice, and the game says so when chosen and next start.
        next_start, shown = self.run_control(choose_online)
        self.assertEqual((next_start, choice.read_text(encoding="utf-8")), ("online", "online"))
        self.assertEqual(shown[0][0], "alert", "choosing without the launch option looked fine")
        self.assertIn("launch option", shown[0][1])
        next_start, shown = self.run_control()
        self.assertEqual(next_start, "online", "the mod options lost the pending choice")
        self.assertEqual([kind for kind, _ in shown], ["alert"])
        self.assertIn("did not switch this start to online", shown[0][1])

        # The launch option applies it before the start, and that start reports it once. On Linux launch exits
        # and Steam's shell starts the game after it (launch_option).
        execvp = self.enterContext(mock.patch.object(fullsolo.os, "execvp"))
        with mock.patch.object(sys, "argv", ["fullsolo.py", "launch", "--game", str(self.mods.parent)]):
            self.assertEqual(fullsolo.main(), 0)
        execvp.assert_not_called()
        self.assertEqual(mod_lines(self.order)[:2], ["FullSoloProbe", "FullSoloControl"])
        self.assertEqual(choice.read_text(encoding="utf-8"), "", "an applied choice would apply again")
        self.assertEqual(self.run_control(), ("online", [("default", "FullSolo: this start plays online.")]))
        self.assertEqual(self.run_control(), ("online", []), "a start without the launch option repeated the report")

        # A choice that fails is reported in red with the reason, applied once, and leaves the start as it was.
        shutil.rmtree(self.mods / "SoloPlay")
        self.run_control('settings.next_start = "offline"; mod.on_setting_changed("next_start")')
        fullsolo.launch(self.mods.parent)
        self.assertEqual(choice.read_text(encoding="utf-8"), "")
        self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")
        next_start, shown = self.run_control()
        self.assertEqual([kind for kind, _ in shown], ["alert"])
        self.assertIn("could not switch this start to offline", shown[0][1])
        self.assertIn("SoloPlay is missing", shown[0][1])
        self.assertEqual(next_start, "online")

        # Offline data from an older game build would end the offline start at a sign-in error: record instead.
        (self.mods / "SoloPlay").mkdir()
        fullsolo.offline(self.mods)
        self.set_build("101")
        fullsolo.launch(self.mods.parent)
        self.assertEqual(self.marker.read_text(encoding="utf-8"), "101")
        self.assertEqual(mod_lines(self.order)[0], "FullSoloProbe")
        next_start, shown = self.run_control()
        self.assertEqual(next_start, "record")
        self.assertIn("Darktide was updated", shown[0][1])
        alert.assert_not_called()

        # A test run (tools/fullsolo-run.sh) loads its own mods without FullSoloControl: launch changes nothing.
        fullsolo.set_load_order(self.mods, ["FullSoloOffline", "FullSoloProbe", "autopilot", "SoloPlay"])
        run_order = self.order.read_bytes()
        choice.write_text("online", encoding="utf-8")
        fullsolo.launch(self.mods.parent)
        self.assertEqual(self.order.read_bytes(), run_order, "launch rewrote a test run's load order")
        self.assertEqual(choice.read_text(encoding="utf-8"), "online", "a test run used up the player's choice")
        fullsolo.set_load_order(self.mods, ["FullSoloProbe", fullsolo.CONTROL])

        # With mods switched off FullSoloControl cannot load, so the desktop shows the failure.
        database.write_bytes(b"database")
        choice.write_text("offline", encoding="utf-8")
        fullsolo.launch(self.mods.parent)
        alert.assert_called_once()
        self.assertIn("dtkit-patch", alert.call_args.args[0])
        self.assertEqual(choice.read_text(encoding="utf-8"), "", "a failed choice would fail again at every start")

    def test_mission_reports_are_saved_only_while_the_player_agrees(self):
        (self.mods.parent / "binaries").mkdir()
        self.online()
        reports = self.mods / fullsolo.CONTROL / "reward_reports.jsonl"
        state = self.mods / fullsolo.CONTROL / "reward_reports"
        clipboard = self.mods.parent / "binaries" / "clipboard"
        browser = self.mods.parent / "binaries" / "browser"
        # The engine members save_report and share use, with a report's mission name standing in for its JSON and
        # for its session. The clipboard and the browser write what they got to files. ACCOUNT signs in another
        # account.
        game = """
local account = rawget(_G, "ACCOUNT") or "me"
Network = { peer_id = function() return "peer" end }
Managers.player = { player = function() return { account_id = function() return account end } end }
APPLICATION_SETTINGS = { game_version = "1.14.3" }
cjson = { encode = function(report) return report.mission.missionName end }
local function keep(path, text) local file = io.open(path, "wb"); file:write(text); file:close() end
Clipboard = { put = function(text) keep("clipboard", text) return true end }
Application = { open_url_in_browser = function(url) keep("browser", url) end }
local function play(name, manager)
    local eor = { sessionId = name, mission = { missionName = name } }
    eor.team = { participants = { { accountId = account } } }
    hooks._parse_report(manager or {}, eor)
end
local function press(text)
    for _, option in ipairs(popups[#popups].options) do
        if option.text == text then option.callback() end
    end
end
"""
        agree = 'settings.reward_reports = true; mod.on_setting_changed("reward_reports")\n'

        self.run_control(game + 'play("a")')
        self.assertFalse(reports.exists(), "a report was saved before the player agreed")
        state.mkdir()
        _, shown = self.run_control(game + agree + 'play("a")')
        self.assertFalse(reports.exists(), "a report was saved although the answer could not be saved")
        self.assertEqual(shown[0][0], "alert")
        state.rmdir()

        self.run_control(
            game
            + agree
            + 'play("a"); play("b"); play("b"); play("solo", { _session_report_is_dummy = true })\n'
            + 'rawset(_G, "FULLSOLO_OFFLINE", true); play("offline")'
        )
        self.assertEqual(reports.read_text(encoding="utf-8"), "a\nb\n", "only online missions after consent, once")
        unshared = "consent=yes\naccount=me\nshared=0\noffered=0\n"

        # Copied reports count as shared only once the player says the form was submitted.
        _, shown = self.run_control(game + 'commands.fullsolo("share")')
        self.assertIn("copied 2 mission reports", shown[-1][1])
        self.assertIn(browser.read_text(encoding="utf-8"), shown[-1][1], "the notice doesn't name the form")
        self.assertEqual(clipboard.read_text(encoding="utf-8"), "a\nb")
        self.assertEqual(state.read_text(encoding="utf-8"), unshared, "sharing counted before the form was sent")
        _, shown = self.run_control(game + 'commands.fullsolo("share"); commands.fullsolo("share")')
        self.assertIn("open popup", shown[-1][1], "a second share replaced the reports the first one copied")
        self.run_control(game + 'commands.fullsolo("share"); press("Not yet")')
        self.assertEqual(state.read_text(encoding="utf-8"), unshared)
        self.run_control(game + 'commands.fullsolo("share"); press("Submitted")')
        self.assertEqual(state.read_text(encoding="utf-8"), "consent=yes\naccount=me\nshared=2\noffered=2\n")
        _, shown = self.run_control(game + 'play("c"); commands.fullsolo("share"); press("Submitted")')
        self.assertIn(
            "copied 1 mission report and", shown[-1][1], "a share repeated reports shared at an earlier start"
        )
        self.assertEqual(clipboard.read_text(encoding="utf-8"), "c")
        self.assertEqual(state.read_text(encoding="utf-8"), "consent=yes\naccount=me\nshared=3\noffered=3\n")
        self.run_control('ACCOUNT = "you"\n' + game + 'play("e")')
        self.assertEqual(reports.read_text(encoding="utf-8"), "a\nb\nc\n", "an account that never agreed saved one")

        self.run_control(game + 'settings.reward_reports = false; mod.on_setting_changed("reward_reports"); play("d")')
        self.assertEqual(
            reports.read_text(encoding="utf-8"), "a\nb\nc\n", "a report was saved after the player said no"
        )
        self.assertTrue(state.read_text(encoding="utf-8").startswith("consent=no\n"))


if __name__ == "__main__":
    unittest.main()

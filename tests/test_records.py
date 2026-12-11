"""Record archive boundaries and the economy summary over synthetic probe records."""

import json
import shutil
import tempfile
import unittest
from pathlib import Path

import records

ACCOUNT = "00000000-0000-0000-0000-000000000000"
OTHER_ACCOUNT = "99999999-9999-9999-9999-999999999999"
CHARACTER = "11111111-1111-1111-1111-111111111111"
GEAR = "22222222-2222-2222-2222-222222222222"


def http(seq: int, path: str, body: object, method: str = "GET", request_body: object = None) -> dict:
    record = {
        "seq": seq,
        "kind": "http",
        "label": "BackendManager.title_request",
        "path": path,
        "method": method,
        "data": {"ok": True, "value": {"status": 200, "body": body}},
    }
    if request_body is not None:
        record["request_body"] = request_body
    return record


def participant(account: str, credits: int) -> dict:
    # Shape from dummy_session_report.lua:29-266 and progression_manager.lua:735-917.
    return {
        "accountId": account,
        "characterId": CHARACTER,
        "progression": [
            {
                "type": "character",
                "startXp": 100,
                "currentXp": 1100,
                "startLevel": 2,
                "currentLevel": 3,
                "id": CHARACTER,
            },
            {"type": "account", "startXp": 0, "currentXp": 1000, "startLevel": 1, "currentLevel": 1, "id": account},
        ],
        "sessionStatistics": [{"typePath": "mission", "sessionValue": {"name:x|type:1|difficulty:3|win:true": 1}}],
        "rewardCards": [
            {"kind": "xp", "rewards": [{"rewardType": "xp", "amount": 1000, "source": "salary"}]},
            {
                "kind": "salary",
                "rewards": [
                    {"rewardType": "currency", "currency": "credits", "amount": credits},
                    {"rewardType": "currency", "currency": "plasteel", "amount": 10},
                ],
            },
            {
                "kind": "weaponDrop",
                "rewards": [
                    {
                        "rewardType": "gear",
                        "gearId": GEAR,
                        "masterId": "content/items/weapons/w",
                        "overrides": {"rarity": 3, "itemLevel": 250},
                    }
                ],
            },
            {
                "kind": "levelUp",
                "target": "character",
                "level": 3,
                "rewards": [{"rewardType": "item", "gearId": GEAR, "masterId": "content/items/gear/helmet"}],
            },
        ],
        "characterDetails": {"name": "Synthetic Name", "inventory": {}},
    }


def offer(offer_id: str, amount: int) -> dict:
    return {
        "offerId": offer_id,
        "price": {"amount": {"amount": amount, "type": "credits"}},
        "description": {
            "id": "content/items/weapons/w",
            "type": "weapon",
            "gearId": GEAR,
            "overrides": {"rarity": 2, "itemLevel": 90},
        },
        "sku": {"internalName": "credit_store_all_weapons", "id": GEAR},
    }


def board_mission(mission_id: str, challenge: int, credits: int) -> dict:
    return {
        "id": mission_id,
        "map": "m",
        "challenge": challenge,
        "resistance": challenge,
        "circumstance": "default",
        "credits": credits,
        "xp": credits // 2,
        "extraRewards": {},
        "category": "common",
        "flags": {},
    }


class ArchiveBoundary(unittest.TestCase):
    def setUp(self):
        records.LOCAL.mkdir(exist_ok=True)
        self.local = Path(tempfile.mkdtemp(dir=records.LOCAL))
        self.game = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.local)
        self.addCleanup(shutil.rmtree, self.game)
        self.probe = self.game / "mods" / "FullSoloProbe"
        self.probe.mkdir(parents=True)
        self.destination = self.local / "records"

    def test_copies_skips_identical_and_replaces_grown(self):
        (self.probe / "record-a-1.jsonl").write_bytes(b'{"seq":1}\n')
        (self.probe / "capture-001.jsonl").write_bytes(b"{}\n")
        self.assertEqual(records.archive(self.game, self.destination), [("copied", "record-a-1.jsonl")])
        self.assertEqual(records.archive(self.game, self.destination), [("skipped", "record-a-1.jsonl")])
        (self.probe / "record-a-1.jsonl").write_bytes(b'{"seq":1}\n{"seq":2}\n')
        self.assertEqual(records.archive(self.game, self.destination), [("replaced", "record-a-1.jsonl")])
        self.assertEqual((self.destination / "record-a-1.jsonl").read_bytes(), b'{"seq":1}\n{"seq":2}\n')
        self.assertEqual(sorted(path.name for path in self.destination.iterdir()), ["record-a-1.jsonl"])

    def test_refuses_conflicting_record_without_writing(self):
        self.destination.mkdir()
        (self.destination / "record-a-1.jsonl").write_bytes(b'{"seq":1}\n{"seq":2}\n')
        (self.probe / "record-a-1.jsonl").write_bytes(b'{"seq":9}\n{"seq":2}\n{"seq":3}\n')
        (self.probe / "record-b-1.jsonl").write_bytes(b'{"seq":1}\n')
        with self.assertRaisesRegex(ValueError, "record-a-1.jsonl"):
            records.archive(self.game, self.destination)
        self.assertEqual((self.destination / "record-a-1.jsonl").read_bytes(), b'{"seq":1}\n{"seq":2}\n')
        self.assertFalse((self.destination / "record-b-1.jsonl").exists())

    def test_refuses_destination_outside_local(self):
        (self.probe / "record-a-1.jsonl").write_bytes(b'{"seq":1}\n')
        outside = self.game / "archive"
        with self.assertRaisesRegex(ValueError, "local/"):
            records.archive(self.game, outside)
        link = self.local / "escape"
        link.symlink_to(self.game, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, "local/"):
            records.archive(self.game, link / "archive")
        self.assertFalse(outside.exists())


class Summary(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.folder)

    def test_summarises_eor_board_store_and_crafting_without_ids(self):
        wallets = f"/data/{ACCOUNT}/characters/{CHARACTER}/wallets"

        def wallet(amount: int) -> dict:
            return {"wallets": [{"owner": CHARACTER, "balance": {"type": "credits", "amount": amount}}]}

        crafting_response = {
            "items": [
                {
                    "uuid": GEAR,
                    "masterDataInstance": {
                        "id": "content/items/weapons/w",
                        "overrides": {"rarity": 3, "itemLevel": 120},
                    },
                }
            ],
            "traits": {},
        }
        board = "/mission-board"
        store = f"/store/storefront/credits_store_x?accountId={ACCOUNT}&characterId={CHARACTER}"
        lines = [
            http(1, f"/data/{ACCOUNT}/account", {}),
            http(2, board, {"missions": [board_mission("a", 2, 1000), board_mission("b", 2, 3000)]}),
            http(3, board, {"missions": [board_mission("b", 2, 3000), board_mission("c", 5, 9000)]}),
            http(
                4,
                store,
                {
                    "name": "credits_store_x",
                    "currentRotationEnd": "100",
                    "rerollsThisRotation": 0,
                    "personal": [offer("o1", 500), offer("o2", 700)],
                    "public": {},
                },
            ),
            http(5, store, {"name": "credits_store_x", "personal": [offer("o2", 700)], "public": {}}),
            http(6, wallets, wallet(5000)),
            http(
                7,
                f"/data/{ACCOUNT}/account/crafting",
                crafting_response,
                "POST",
                {"op": "upgradeWeaponRarity", "gearId": GEAR},
            ),
            http(8, wallets, wallet(4200)),
            # The eor href is server-provided (gameplay_session.lua:41); this path is synthetic.
            http(
                9,
                f"/gameplay/sessions/{GEAR}/eor",
                {
                    "eor": {
                        "sessionId": GEAR,
                        "mission": {
                            "missionName": "lm_cooling",
                            "challenge": 3,
                            "resistance": 3,
                            "circumstance": "default",
                            "playTimeSeconds": 900,
                            "sideMissions": [],
                        },
                        "team": {"participants": [participant(OTHER_ACCOUNT, 999), participant(ACCOUNT, 4000)]},
                    }
                },
            ),
        ]
        path = self.folder / "record-synthetic-1.jsonl"
        path.write_text("".join(json.dumps(line) + "\n" for line in lines) + '{"seq": 10, "kin', encoding="utf-8")

        result = records.summary([path])

        self.assertIsNone(records.UUID.search(json.dumps(result)))
        self.assertNotIn("Synthetic Name", json.dumps(result))
        (report,) = result["missions"]["reports"]
        self.assertEqual(report["mission"]["missionName"], "lm_cooling")
        self.assertEqual(report["mission"]["challenge"], 3)
        self.assertTrue(report["win"])
        self.assertEqual(report["xp_gained"], {"character": 1000, "account": 1000})
        self.assertEqual(report["currencies"], {"credits": 4000, "plasteel": 10})
        self.assertIn(
            {
                "card": "weaponDrop",
                "reward_type": "gear",
                "master_id": "content/items/weapons/w",
                "rarity": 3,
                "itemLevel": 250,
            },
            report["items"],
        )
        self.assertEqual(
            report["level_ups"], [{"target": "character", "level": 3, "items": ["content/items/gear/helmet"]}]
        )

        board_summary = result["mission_board"]
        self.assertEqual((board_summary["responses"], board_summary["unique_missions"]), (2, 3))
        self.assertEqual(board_summary["by_challenge"]["2"]["credits"], {"min": 1000, "median": 2000.0, "max": 3000})

        storefront = result["stores"]["storefronts"]["credits_store_x"]
        self.assertEqual(storefront["offer_count"], 2)
        self.assertEqual(sorted(entry["price"] for entry in storefront["offers"]), [500, 700])
        self.assertEqual(storefront["current_rotation_end"], ["100"])

        (operation,) = result["crafting"]["operations"]
        self.assertEqual(operation["op"], "upgradeWeaponRarity")
        self.assertEqual(operation["items"], [{"master_id": "content/items/weapons/w", "rarity": 3, "itemLevel": 120}])
        self.assertEqual(operation["wallet_change"], {"credits": -800})
        self.assertEqual(result["crafting"]["sources"], ["record-synthetic-1.jsonl"])


if __name__ == "__main__":
    unittest.main()

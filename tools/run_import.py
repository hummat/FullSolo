"""Stage and verify the popup choices in one disposable fullsolo-run.sh session."""

import json
import sys
from contextlib import redirect_stdout
from pathlib import Path

import resync
from fullsolo import REQUIRED, SetupError, bound_slot, read_json


class ImportRunError(Exception):
    """An import test refusal safe to print without disclosing recording data."""


def stage(mods: Path, evidence: Path, capture: Path, choices: str) -> None:
    pending = mods / "FullSoloOffline" / "import"
    base = pending.with_name("data")
    if pending.exists():
        raise ImportRunError("the offline test package already contains a staged import")
    resync.require_entries(base, REQUIRED)
    manifest = read_json(base / "manifest.json")
    slot, _ = bound_slot(mods, base, manifest)
    if slot.get("offline_import_id") != manifest.get("offline_import_id"):
        raise ImportRunError("the seeded save refers to a different import than the packaged data")
    with redirect_stdout(None):
        if not resync.stage_import(base, capture, slot, pending, required=REQUIRED):
            raise ImportRunError("the recording offers no import choices for this save")

    metadata = read_json(pending / "pending.json")
    ids = [operative["id"] for operative in metadata["operatives"]]
    account = bool(metadata["account"])
    answers = [choice == "import" for choice in choices.split(",")]
    if len(answers) != len(ids) + account:
        raise ImportRunError(f"the recording offers {len(ids) + account} import choices; got {len(answers)}")
    expected: dict = {"id": metadata["id"], "operatives": dict(zip(ids, answers[: len(ids)], strict=True))}
    if account:
        expected["account"] = answers[-1]
    # The pending IDs and the game's unredacted choice files stay in a private local evidence directory.
    evidence.mkdir(mode=0o700)
    (evidence / "expected.json").write_text(json.dumps(expected) + "\n", encoding="utf-8")


def check(mods: Path, evidence: Path) -> None:
    pending = mods / "FullSoloOffline" / "import"
    recorded = {}
    for name in ("accept", "choice.json"):
        try:
            content = (pending / name).read_bytes()
        except FileNotFoundError:
            continue
        (evidence / name).write_bytes(content)
        recorded[name] = content

    expected = read_json(evidence / "expected.json")
    all_imported = all(expected["operatives"].values()) and expected.get("account", True)
    if all_imported:
        matches = recorded == {"accept": expected["id"].encode("ascii")}
    elif recorded.keys() == {"choice.json"}:
        choice = json.loads(recorded["choice.json"])
        if isinstance(choice, dict) and choice.get("operatives") == []:
            choice["operatives"] = {}  # Lua may encode an empty table as an array.
        matches = (
            choice == expected
            and all(type(value) is bool for value in choice["operatives"].values())
            and type(choice.get("account", True)) is bool
        )
    else:
        matches = False
    if not matches:
        raise ImportRunError("the game did not save exactly the requested import choices")
    print(f"import choices verified: {evidence}")


def main() -> int:
    action, mods, evidence, *options = sys.argv[1:]
    try:
        if action == "stage":
            source, choices = options
            stage(Path(mods), Path(evidence), Path(source), choices)
        else:
            check(Path(mods), Path(evidence))
    except ImportRunError as error:
        print(f"fullsolo-run: {error}", file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError, AttributeError, SetupError):
        # Extraction errors can contain private fields from the recording.
        print(
            f"fullsolo-run: could not {action} import choices; check the recording, packaged data and seeded save",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

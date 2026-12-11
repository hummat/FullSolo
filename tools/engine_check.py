#!/usr/bin/env python3
"""Check FullSolo's engine contracts against a decompiled Darktide source checkout.

hooks:    every engine member the mods replace or hook still exists in the source.
paths:    every "scripts/..." module named in mods/ and tests/ still exists.
requests: the backend requests the game's client code builds match tests/backend_requests.txt,
          the reviewed inventory FullSolo's router was checked against at the source revision
          pinned in darktide-source.json.

Errors print as "ERROR: ..." lines (the engine-drift workflow copies them into the drift issue).
After reviewing a request change against the router, --update rewrites the inventory and moves the
pin to the source HEAD, with the game version taken from its commit subject.
"""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

REPOSITORY = Path(__file__).resolve().parents[1]
INVENTORY = REPOSITORY / "tests" / "backend_requests.txt"
PIN = REPOSITORY / "darktide-source.json"
GAME_VERSION = re.compile(r"\bVersion (\d+(?:\.\d+)+)\b")
IDENT = r"[A-Za-z_][A-Za-z0-9_]*"

# Hook sites in the mods. early.lua: guard("Class", "method") and Receiver.member = ...;
# FullSoloProbe.lua: mod:hook_safe("Class", "method", ...).
GUARD = re.compile(r'\bguard\(\s*"(' + IDENT + r')"\s*,\s*"(' + IDENT + r')"')
HOOK = re.compile(r'\bmod:hook(?:_safe|_origin)?\(\s*"(' + IDENT + r')"\s*,\s*"(' + IDENT + r')"')
REQUIRE_ASSIGN = re.compile(r'^\s*require\(\s*"(scripts/[^"]+)"\s*\)\.(' + IDENT + r")\s*=[^=]", re.M)
PATH_CONSTANT = re.compile(r"^\s*local\s+(" + IDENT + r')\s*=\s*"(scripts/[^"]+)"', re.M)
BINDING = re.compile(
    r"^\s*local\s+(" + IDENT + r')\s*=\s*(?:require\(\s*(?:"(scripts/[^"]+)"|(' + IDENT + r"))\s*\)"
    r"|CLASSES\.(" + IDENT + r')|CLASSES\["(' + IDENT + r')"\]|get_class\("(' + IDENT + r')"\))',
    re.M,
)
ASSIGN = re.compile(r"^\s*(" + IDENT + r")\.(" + IDENT + r")\s*=[^=]", re.M)
LOCAL = re.compile(r"^\s*local\s+(" + IDENT + r")\b", re.M)
MODULE_PATH = re.compile(
    r'"(scripts/[A-Za-z0-9_/]*[A-Za-z0-9_])"'
)  # A literal ending in "/" is a prefix, not a module.

# Decompiled source declarations: [local] Var = class("Name"[, "Base"]) and the module's return.
CLASS = re.compile(
    r"^(?:local\s+)?(" + IDENT + r')\s*=\s*class\(\s*"(' + IDENT + r')"(?:\s*,\s*"(' + IDENT + r')")?', re.M
)
RETURN = re.compile(r"^return\s+(" + IDENT + r")\s*$", re.M)

# Request inventory: top-level functions in the decompiled style (header at column 0, closing "end" at column 0).
FUNCTION = re.compile(
    r"^(?:local\s+function\s+(" + IDENT + r")|function\s+([A-Za-z0-9_.:]+)|([A-Za-z0-9_.:]+)\s*=\s*function)\s*\(", re.M
)
FUNCTION_END = re.compile(r"^end\b", re.M)
REQUEST = re.compile(r"(?:title_request|url_request|make_account_title_request)\(")
STRING = re.compile(r'"((?:[^"\\]|\\.)*)"|\'((?:[^\'\\]|\\.)*)\'')
CALL = re.compile(r"(url_builder|:path|:query|make_account_title_request|title_request|url_request)\(")
# Table constructor fields (request options and bodies): key = "literal" keeps the literal, other values keep the key.
FIELD = re.compile(r"[{,]\s*(" + IDENT + r')\s*=(?!=)\s*(?:"((?:[^"\\]|\\.)*)")?')


def read(path):
    return path.read_text(encoding="utf-8-sig", errors="replace")


class Source:
    def __init__(self, root):
        self.root = root
        self.texts = {}
        self.classes = {}
        for path in sorted((root / "scripts").rglob("*.lua")):
            module = path.relative_to(root).with_suffix("").as_posix()
            text = read(path)
            self.texts[module] = text
            for var, name, base in CLASS.findall(text):
                self.classes.setdefault(name, []).append((module, var, base or None))

    def _defines(self, module, var, member):
        pattern = r"^(?:" + var + r"\." + member + r"\s*=[^=]|function\s+" + var + r"[.:]" + member + r"\s*\()"
        return re.search(pattern, self.texts[module], re.M) is not None

    def class_has(self, name, member, seen=()):
        for module, var, base in self.classes.get(name, ()):
            if self._defines(module, var, member):
                return True
            if base and base not in seen and self.class_has(base, member, (*seen, name)):
                return True
        return False

    def module_has(self, module, member):
        text = self.texts.get(module, "")
        returned = RETURN.findall(text)
        if not returned:
            return False
        var = returned[-1]
        if self._defines(module, var, member):
            return True
        declared = re.search(
            r"^(?:local\s+)?" + var + r'\s*=\s*class\(\s*"(' + IDENT + r')"(?:\s*,\s*"(' + IDENT + r')")?', text, re.M
        )
        return bool(declared and declared.group(2) and self.class_has(declared.group(2), member))


def hook_targets(text):
    """(kind, class name or module path, member) for each engine member a mod file replaces or hooks."""
    constants = dict(PATH_CONSTANT.findall(text))
    bindings = {}
    for match in BINDING.finditer(text):
        name, path, constant, *classes = match.groups()
        if path or constant:
            bindings.setdefault(name, ("module", path or constants.get(constant)))
        else:
            bindings.setdefault(name, ("class", next(c for c in classes if c)))
    locals_ = set(LOCAL.findall(text))
    targets = {("class", name, member) for name, member in GUARD.findall(text) + HOOK.findall(text)}
    targets.update(("module", path, member) for path, member in REQUIRE_ASSIGN.findall(text))
    for receiver, member in ASSIGN.findall(text):
        if receiver in bindings:
            targets.add((*bindings[receiver], member))
        elif receiver not in locals_ and receiver[0].isupper():
            targets.add(("class", receiver, member))  # A global engine class such as GameStateMachine.
    return targets


def skip_string(text, index):
    """Index after the string literal starting at index; a stray quote (in a comment) is skipped alone."""
    literal = STRING.match(text, index)
    return literal.end() if literal else index + 1


def call_arguments(text, start):
    """Top-level comma-separated arguments of the call whose "(" ends at start."""
    depth, arguments, current, index = 0, [], start, start
    while index < len(text):
        char = text[index]
        if char in "\"'":
            index = skip_string(text, index)
            continue
        if char in "({[":
            depth += 1
        elif char in ")}]":
            if depth == 0:
                arguments.append(text[current:index])
                return arguments
            depth -= 1
        elif char == "," and depth == 0:
            arguments.append(text[current:index])
            current = index + 1
        index += 1
    return arguments


def expression(text):
    """A request path expression with its string literals kept and every other operand as {}."""
    text = text.strip()
    if not text:
        return ""
    pieces, depth, current, index = [], 0, 0, 0
    while index < len(text):
        char = text[index]
        if char in "\"'":
            index = skip_string(text, index)
            continue
        if char in "({[":
            depth += 1
        elif char in ")}]":
            depth -= 1
        elif text.startswith("..", index) and depth == 0:
            pieces.append(text[current:index])
            current = index = index + 2
            continue
        index += 1
    pieces.append(text[current:])
    result = []
    for piece in pieces:
        literal = STRING.fullmatch(piece.strip())
        result.append("{}" if not literal else literal.group(1) if literal.group(1) is not None else literal.group(2))
    return "".join(result)


def signature(body, helpers):
    tokens = []
    for match in CALL.finditer(body):
        kind = match.group(1).lstrip(":")
        arguments = call_arguments(body, match.end())
        first = expression(arguments[0]) if arguments else ""
        name = {
            "url_builder": "url",
            "make_account_title_request": "account",
            "title_request": "title",
            "url_request": "url_request",
        }.get(kind, kind)
        tokens.append((match.start(), f"{name}({first})"))
    for helper in helpers:
        tokens.extend((match.start(), helper + "()") for match in re.finditer(r"(?<![\w.:])" + helper + r"\(", body))
    for match in FIELD.finditer(body):
        key, literal = match.groups()
        tokens.append((match.start(), key if literal is None else f"{key}={literal}"))
    return " ".join(token for _, token in sorted(tokens))


def functions(text):
    ends = [match.start() for match in FUNCTION_END.finditer(text)]
    for match in FUNCTION.finditer(text):
        end = next((position for position in ends if position > match.start()), len(text))
        yield next(group for group in match.groups() if group), text[match.start() : end]


def request_inventory(source):
    """One line per client function that builds a backend request or calls a local function that does."""
    lines = []
    for module, text in source.texts.items():
        if not REQUEST.search(text):
            continue
        bodies = list(functions(text))
        builders = {name for name, body in bodies if REQUEST.search(body)}
        helpers = {name for name, _ in bodies if name in builders and "." not in name and ":" not in name}
        changed = True
        while changed:  # Local functions that call a request builder are builders too.
            changed = False
            for name, body in bodies:
                if name not in builders and any(re.search(r"(?<![\w.:])" + h + r"\(", body) for h in helpers):
                    builders.add(name)
                    if "." not in name and ":" not in name:
                        helpers.add(name)
                    changed = True
        for name, body in bodies:
            if name in builders:
                lines.append(f"{module} {name}: {signature(body, sorted(helpers - {name}))}")
    return lines


def git(root, *arguments):
    result = subprocess.run(["git", "-C", str(root), *arguments], capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else ""


def check(root, update):
    errors = []
    if not (root / "scripts").is_dir():
        print(f"ERROR: no decompiled source at {root} (clone https://github.com/Aussiemon/Darktide-Source-Code)")
        return 1
    source = Source(root)

    mod_files = sorted((REPOSITORY / "mods").rglob("*.lua"))
    targets = 0
    for path in mod_files:
        name = path.relative_to(REPOSITORY).as_posix()
        for kind, owner, member in sorted(hook_targets(read(path))):
            targets += 1
            if kind == "class" and not source.class_has(owner, member):
                errors.append(f"{name}: hook target {owner}.{member} not found (no class {owner} defines it)")
            elif kind == "module" and not source.module_has(owner, member):
                errors.append(f"{name}: hook target {member} not found in {owner}.lua")
    if targets == 0:
        errors.append("no hook targets found in mods/; the extraction patterns no longer match the mods")

    paths = set()
    for path in mod_files + sorted((REPOSITORY / "tests").glob("*.lua")):
        for module in MODULE_PATH.findall(read(path)):
            paths.add(module)
            if module not in source.texts:
                errors.append(f"{path.relative_to(REPOSITORY).as_posix()}: module {module} not found")

    current = request_inventory(source)
    head = git(root, "rev-parse", "HEAD") or "unknown"
    game_version = ""
    if not current:
        errors.append("no backend requests found in the source; the extraction patterns no longer match it")
    elif update:
        subject = git(root, "log", "-1", "--format=%s")
        version = GAME_VERSION.search(subject)
        game_version = version.group(1) if version else ""
        if head == "unknown":
            errors.append(f"{root} is not a git checkout; --update needs its revision")
        elif not game_version:
            errors.append(f"no game version in the source HEAD subject {subject!r}; --update needs one")
    else:
        reviewed = json.loads(read(PIN))["git_revision"][:8]
        expected = [line for line in read(INVENTORY).splitlines() if line]
        removed = [line for line in expected if line not in current]
        added = [line for line in current if line not in expected]
        errors.extend(f"request removed or changed since {reviewed}: {line}" for line in removed)
        errors.extend(f"request added or changed since {reviewed}: {line}" for line in added)
        if removed or added:
            errors.append("review the router against these requests, then run python3 tools/engine_check.py --update")

    for error in errors:
        print("ERROR: " + error)
    if errors:
        return 1
    if update:
        INVENTORY.write_text("\n".join(current) + "\n", encoding="utf-8")
        PIN.write_text(
            json.dumps({"git_revision": head, "game_version": game_version}, indent=2) + "\n", encoding="utf-8"
        )
        print(
            f"engine check: wrote {len(current)} request functions to {INVENTORY.relative_to(REPOSITORY)} and "
            f"pinned {PIN.relative_to(REPOSITORY)} to {head[:8]} ({game_version})"
        )
        return 0
    print(
        f"engine check: {targets} hook targets, {len(paths)} module paths and {len(current)} request functions "
        f"match the source at {head[:8]}"
    )
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description="Check FullSolo's engine contracts against the decompiled source.")
    parser.add_argument(
        "--source",
        type=Path,
        default=REPOSITORY.parent / "Darktide-Source-Code",
        help="decompiled source checkout (default: ../Darktide-Source-Code)",
    )
    parser.add_argument(
        "--update",
        action="store_true",
        help="rewrite tests/backend_requests.txt and darktide-source.json from the source",
    )
    args = parser.parse_args(argv)
    return check(args.source.resolve(), args.update)


if __name__ == "__main__":
    sys.exit(main())

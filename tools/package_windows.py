#!/usr/bin/env python3
"""Build build/FullSolo-<version>-windows.zip: FullSolo with python.org's embeddable Python and two launchers.

The zip holds the files Git tracks at --ref (default HEAD, through git archive), so commit first; uncommitted
changes are left out. --worktree takes the tracked files from the working tree instead, uncommitted edits
included, for a test build. Untracked and ignored files (local/, evidence/, saves/, build/, captures) never
enter the zip. The embeddable Python is downloaded once into build/cache/ and checked against its pinned
SHA-256 on every build.
"""

import argparse
import hashlib
import io
import re
import subprocess
import sys
import tarfile
import urllib.request
import zipfile
from pathlib import Path

REPOSITORY = Path(__file__).resolve().parents[1]
PYTHON_VERSION = "3.13.17"
PYTHON_URL = f"https://www.python.org/ftp/python/{PYTHON_VERSION}/python-{PYTHON_VERSION}-embed-amd64.zip"
# Computed from the download and matching the checksum in python.org's .spdx.json for this file.
PYTHON_SHA256 = "9e35319bffedab8b36ad44d8f377cb4f1733bcec257a0b6d04d94f01486ddb38"
# The ._pth file puts the embeddable Python in isolated mode: sys.path holds only the listed entries, not the
# script's folder, and fullsolo.py imports extract_local_data and resync from tools/.
PTH = re.compile(r"python3\d+\._pth")
PTH_TOOLS = "..\\tools"
LAUNCHERS = {"Play online.bat": "online", "Play offline.bat": "offline"}
# Account data and local state; .gitignore keeps them untracked, and this refuses them if that ever slips.
PRIVATE = re.compile(r"(^|/)(local|evidence|saves|build)/|(^|/)(capture|record)-[^/]*\.jsonl$|(^|/)\.env")


def git(*args: str) -> bytes:
    return subprocess.run(["git", *args], cwd=REPOSITORY, check=True, capture_output=True).stdout


def tracked_files(ref: str | None) -> dict[str, bytes]:
    """Path to content of every tracked file at `ref`, or in the working tree when `ref` is None."""
    if ref is None:
        names = [name.decode() for name in git("ls-files", "-z").split(b"\0") if name]
        return {name: (REPOSITORY / name).read_bytes() for name in names if (REPOSITORY / name).is_file()}
    with tarfile.open(fileobj=io.BytesIO(git("archive", "--format=tar", ref))) as archive:
        return {
            member.name: content.read()
            for member in archive
            if member.isfile() and (content := archive.extractfile(member))
        }


def embeddable_python(cache: Path) -> bytes:
    path = cache / PYTHON_URL.rsplit("/", 1)[1]
    if not path.is_file():
        cache.mkdir(parents=True, exist_ok=True)
        print(f"Downloading {PYTHON_URL}")
        with urllib.request.urlopen(PYTHON_URL) as response:
            path.write_bytes(response.read())
    content = path.read_bytes()
    digest = hashlib.sha256(content).hexdigest()
    if digest != PYTHON_SHA256:
        sys.exit(f"{path} has SHA-256 {digest}, expected {PYTHON_SHA256}: delete it and check the download")
    return content


def launcher(command: str) -> bytes:
    lines = ["@echo off", f'"%~dp0python\\python.exe" "%~dp0tools\\fullsolo.py" {command} %*', "pause"]
    return ("\r\n".join(lines) + "\r\n").encode("ascii")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--ref", default="HEAD", help="Git revision to package (default: HEAD)")
    source.add_argument(
        "--worktree", action="store_true", help="package the tracked files as they are in the working tree"
    )
    parser.add_argument("--version", help="version in the file name (default: git describe of the source)")
    args = parser.parse_args()
    ref = None if args.worktree else args.ref
    version = (
        args.version or git("describe", "--tags", "--always", *(["--dirty"] if ref is None else [ref])).decode().strip()
    )
    files = tracked_files(ref)
    private = sorted(name for name in files if PRIVATE.search(name))
    if private:
        sys.exit("refusing to package private files: " + ", ".join(private))
    if "tools/fullsolo.py" not in files:
        sys.exit("tools/fullsolo.py is not tracked at the source")
    build = REPOSITORY / "build"
    out = build / f"FullSolo-{version}-windows.zip"
    staged = out.with_suffix(".tmp")
    pth = []
    with (
        zipfile.ZipFile(io.BytesIO(embeddable_python(build / "cache"))) as python,
        zipfile.ZipFile(staged, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as bundle,
    ):
        for name, content in sorted(files.items()):
            bundle.writestr(name, content)
        for info in python.infolist():
            content = python.read(info)
            if PTH.fullmatch(info.filename):
                pth.append(info.filename)
                content = content.rstrip(b"\r\n") + f"\r\n{PTH_TOOLS}\r\n".encode("ascii")
            bundle.writestr("python/" + info.filename, content)
        for name, command in LAUNCHERS.items():
            bundle.writestr(name, launcher(command))
    if len(pth) != 1:
        staged.unlink()
        sys.exit(f"expected one ._pth file in the embeddable Python, found {pth}")
    staged.replace(out)
    print(
        f"Wrote {out.relative_to(REPOSITORY)} ({out.stat().st_size // 1024} KiB): {len(files)} FullSolo files, "
        f"Python {PYTHON_VERSION}, {', '.join(LAUNCHERS)}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Check that a package for players holds no private map data and no map export.

usage: check_public_package.py [--allow-hd] PATH [PATH ...]

PATH is a file or a folder: a repository folder, the finished package or an
executable. ZIP and APK files are opened. RAR and 7z are only listed, because
Python cannot open them: extract them and check the folder.
Files are recognised by their content too, so renaming a map does not hide it.
"""

from __future__ import annotations

import argparse
import io
import re
import struct
import sys
import zipfile
from pathlib import Path

HEAD = 64 * 1024
OTCM_SIGNATURE = struct.pack("<I", 0x4D43544F)
EXPORT_NAMES = (b"saveOtbm", b"saveOtcm", b"saveSpawns", b"exportSatelliteBase")
PRIVATE_SUFFIXES = {
    ".otbm": "server map",
    ".otcm": "exported client map",
    ".dmp": "crash dump",
    ".cam": "session recording",
    ".record": "session recording",
    ".log": "log",
}
PRIVATE_XML = re.compile(rb"<(?:houses|spawns)\b|<spawn\b[^>]*\bcenterx=|<house\b[^>]*\bentryx=", re.I)
UNOPENED = {".rar", ".7z"}


def is_otbm(head: bytes) -> bool:
    if head[:4] not in (b"\0\0\0\0", b"OTBM") or head[4:6] != b"\xfe\x00":
        return False
    # items.otb begins the same way; its root holds the 140-byte version block.
    return head[6:13] != b"\0\0\0\0\x01\x8c\0"


def inspect(name: str, read, allow_hd: bool, notes: list[str]) -> list[str]:
    """Return the problems of one file. read(size) returns its first bytes, or all."""
    path = Path(name)
    suffix = path.suffix.lower()
    found = []
    if suffix in PRIVATE_SUFFIXES:
        found.append(PRIVATE_SUFFIXES[suffix])
    if re.fullmatch(r"satellite-\d+-\d+-\d+-\d+\.png", path.name.lower()) and not allow_hd:
        found.append("HD map image (use --allow-hd for a pack meant for players)")
    head = read(HEAD)
    if is_otbm(head):
        found.append("server map (OTBM content)")
    if head[:4] == OTCM_SIGNATURE:
        found.append("exported client map (OTCM content)")
    if PRIVATE_XML.search(head) and suffix not in {".lua", ".py", ".cpp", ".h", ".exe"}:
        found.append("house or spawn list")
    if head[:2] == b"MZ" or head[:4] == b"\x7fELF" or suffix == ".wasm":
        body = read(-1)
        names = [export.decode() for export in EXPORT_NAMES if export in body]
        if names:
            found.append("map export functions in the program: " + ", ".join(names))
        if b"OTBM\xfe\x00" in body:
            found.append("server map inside the program")
    if head[:4] == b"PK\x03\x04":
        with zipfile.ZipFile(io.BytesIO(read(-1))) as archive:
            for member in archive.infolist():
                if member.is_dir():
                    continue
                data = archive.read(member)
                inner = inspect(member.filename, lambda size, data=data: data if size < 0 else data[:size], allow_hd, notes)
                found.extend(f"{member.filename}: {problem}" for problem in inner)
    if suffix in UNOPENED:
        notes.append(f"{name}: not opened, extract it and check the folder")
    return list(dict.fromkeys(found))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--allow-hd", action="store_true", help="accept the HD map images")
    parser.add_argument("paths", nargs="+", type=Path)
    options = parser.parse_args()
    problems: list[str] = []
    notes: list[str] = []
    checked = 0
    for root in options.paths:
        if not root.exists():
            print(f"ERROR: {root} does not exist", file=sys.stderr)
            return 2
        for path in sorted(root.rglob("*")) if root.is_dir() else [root]:
            if not path.is_file():
                continue

            def read(size: int, path=path) -> bytes:
                with path.open("rb") as stream:
                    return stream.read(size)

            checked += 1
            problems += [f"{path.as_posix()}: {problem}" for problem in inspect(path.name, read, options.allow_hd, notes)]
    for note in notes:
        print("NOTE:", note)
    for problem in problems:
        print("PRIVATE:", problem)
    print(f"{checked} files checked, {len(problems)} problem(s)")
    return 1 if problems or not checked else 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Check that a package for players holds no private map data and no map export.

usage: check_public_package.py [--allow-hd] PATH [PATH ...]

PATH is a file or a folder: a repository folder, the finished package or an
executable. ZIP and APK files are opened, also inside a self-extracting program.
RAR and 7z need the 7z command; an archive that cannot be opened is a problem.
Maps, lists and recordings are recognised by their content too, so renaming one
does not hide it. HD map images are recognised only by their name.
"""

from __future__ import annotations

import argparse
import io
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

HEAD = 64 * 1024
OTCM_SIGNATURE = struct.pack("<I", 0x4D43544F)
EXPORT_NAMES = (b"saveOtbm", b"saveOtcm", b"saveSpawns", b"saveImage", b"exportSatelliteBase")
PRIVATE_SUFFIXES = {
    ".otbm": "server map",
    ".otcm": "exported client map",
    ".dmp": "crash dump",
    ".cam": "session recording",
    ".record": "session recording",
    ".log": "log",
}
PRIVATE_XML = re.compile(rb"<(?:houses|spawns)\b|<spawn\b[^>]*\bcenterx=|<house\b[^>]*\bentryx=", re.I)
RECORDING = re.compile(rb"[<>] \d+ (?:[0-9a-f]{2})+\r?(?:\n|\Z)")
ARCHIVE_SIGNATURES = (b"Rar!\x1a\x07", b"7z\xbc\xaf\x27\x1c")
LFS_POINTER = re.compile(rb"version https://git-lfs\.github\.com/spec/v1\noid sha256:[0-9a-f]{64}\nsize \d+\n\Z")
PROGRAM_SIGNATURES = (b"MZ", b"\x7fELF", b"\0asm")


def is_otbm(head: bytes) -> bool:
    if head[4:6] != b"\xfe\x00":
        return False
    if head[:4] == b"OTBM":
        return True
    # items.otb begins the same way; its root holds the 140-byte version block.
    return head[:4] == b"\0\0\0\0" and head[6:13] != b"\0\0\0\0\x01\x8c\0"


def inspect_zip(body: bytes, allow_hd: bool) -> list[str]:
    found = []
    try:
        with zipfile.ZipFile(io.BytesIO(body)) as archive:
            for member in archive.infolist():
                if member.is_dir():
                    continue
                data = archive.read(member)
                inner = inspect(member.filename, lambda size, data=data: data if size < 0 else data[:size], allow_hd)
                found.extend(f"{member.filename}: {problem}" for problem in inner)
    except (zipfile.BadZipFile, RuntimeError, NotImplementedError, OSError) as error:
        found.append(f"archive could not be opened, so it was not checked ({error})")
    return found


def inspect_archive(name: str, body: bytes, allow_hd: bool) -> list[str]:
    program = shutil.which("7z") or shutil.which("7zz")
    if not program:
        return ["archive not checked: install 7z, or extract it and check the folder"]
    found = []
    with tempfile.TemporaryDirectory() as temporary:
        source = Path(temporary) / ("archive" + Path(name).suffix)
        source.write_bytes(body)
        target = Path(temporary) / "content"
        target.mkdir()
        # An empty password makes 7z fail instead of asking for one.
        command = [program, "x", "-y", "-p", f"-o{target}", str(source)]
        if subprocess.run(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL).returncode != 0:
            return ["archive could not be opened, so it was not checked"]
        for path in sorted(target.rglob("*")):
            if path.is_file() and not path.is_symlink():
                found += [f"{path.relative_to(target).as_posix()}: {problem}" for problem in inspect(path.name, reader(path), allow_hd)]
    return found


def reader(path: Path):
    def read(size: int) -> bytes:
        with path.open("rb") as stream:
            return stream.read(size)

    return read


def inspect(name: str, read, allow_hd: bool) -> list[str]:
    """Return the problems of one file. read(size) returns its first bytes, or all."""
    path = Path(name)
    suffix = path.suffix.lower()
    found = []
    if suffix in PRIVATE_SUFFIXES:
        found.append(PRIVATE_SUFFIXES[suffix])
    if re.fullmatch(r"satellite-\d+-\d+-\d+-\d+\.png", path.name.lower()) and not allow_hd:
        found.append("HD map image (use --allow-hd for a pack meant for players)")
    head = read(HEAD)
    if LFS_POINTER.match(head):
        print(f"NOTE: {name} is a Git LFS pointer: its content is not here and was not checked")
        return found
    if is_otbm(head):
        found.append("server map (OTBM content)")
    if head[:4] == OTCM_SIGNATURE:
        found.append("exported client map (OTCM content)")
    if PRIVATE_XML.search(head) and suffix not in {".lua", ".py", ".cpp", ".h", ".exe"}:
        found.append("house or spawn list")
    if RECORDING.match(head):
        found.append("session recording (content)")
    if head.startswith(PROGRAM_SIGNATURES):
        body = read(-1)
        names = [export.decode() for export in EXPORT_NAMES if export in body]
        if names:
            found.append("map export functions in the program: " + ", ".join(names))
        if b"OTBM\xfe\x00" in body:
            found.append("server map inside the program")
        if zipfile.is_zipfile(io.BytesIO(body)):
            found += inspect_zip(body, allow_hd)
    elif head[:4] == b"PK\x03\x04" or suffix in {".zip", ".apk"}:
        found += inspect_zip(read(-1), allow_hd)
    elif head.startswith(ARCHIVE_SIGNATURES) or suffix in {".rar", ".7z"}:
        found += inspect_archive(name, read(-1), allow_hd)
    return list(dict.fromkeys(found))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--allow-hd", action="store_true", help="accept the HD map images")
    parser.add_argument("paths", nargs="+", type=Path)
    options = parser.parse_args()
    problems: list[str] = []
    checked = 0
    for root in options.paths:
        if not root.exists():
            print(f"ERROR: {root} does not exist", file=sys.stderr)
            return 2
        for path in sorted(root.rglob("*")) if root.is_dir() else [root]:
            if not path.is_file():
                continue
            checked += 1
            problems += [f"{path.as_posix()}: {problem}" for problem in inspect(path.name, reader(path), options.allow_hd)]
    for problem in problems:
        print("PRIVATE:", problem)
    print(f"{checked} files checked, {len(problems)} problem(s)")
    return 1 if problems or not checked else 0


if __name__ == "__main__":
    sys.exit(main())

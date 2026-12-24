#!/usr/bin/env python3
"""A private map put into a clean package on purpose must make the check fail."""

import io
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

CHECK = Path(__file__).resolve().parents[2] / "tools" / "check_public_package.py"
OTBM = b"\0\0\0\0\xfe\x00" + b"\x02\0\0\0\0\x08\0\x08\x03\0\0\0\x39\0\0\0" + b"\xff"
OTB = b"\0\0\0\0\xfe\x00" + b"\0\0\0\0\x01\x8c\0" + b"\0" * 140 + b"\xff"


def run(folder: Path, *options: str) -> int:
    return subprocess.run([sys.executable, str(CHECK), *options, str(folder)], stdout=subprocess.DEVNULL).returncode


with tempfile.TemporaryDirectory() as temporary:
    package = Path(temporary) / "package"
    package.mkdir()
    (package / "init.lua").write_text("g_app.setName('AstraClient')\n-- <spawns> in a comment is fine\n")
    (package / "minimap.otmm").write_bytes(b"OTMM" + b"\0" * 32)
    (package / "items.otb").write_bytes(OTB)
    (package / "AstraClient.exe").write_bytes(b"MZ" + b"\0" * 64 + b"loadOtbm\0saveOtmm\0")
    assert run(package) == 0, "a clean package must pass"

    (package / "860.rar").write_bytes(b"version https://git-lfs.github.com/spec/v1\noid sha256:" + b"0" * 64 + b"\nsize 79366040\n")
    assert run(package) == 0, "a Git LFS pointer holds no content"
    (package / "860.rar").unlink()

    private = {
        "world.otbm": OTBM,
        "renamed.png": OTBM,
        "map.otcm": b"OTCM" + b"\0" * 16,
        "world-house.xml": b'<?xml version="1.0"?>\n<houses><house name="A" entryx="1"/></houses>',
        "world-spawn.xml": b'<spawns><spawn centerx="1" centery="1"/></spawns>',
        "satellite-1-1024-1024-7.png": b"\x89PNG",
        "session.cam": b"cam",
        "recording.txt": b"< 12 0aff10\n> 40 14\n",
        "like-items.bin": b"OTBM" + OTB[4:],
        "images.exe": b"MZ" + b"\0" * 64 + b"saveImage\0",
        "broken.zip": b"PK\x03\x04" + b"\0" * 32,
        "broken.rar": b"Rar!\x1a\x07\x01\0" + b"\0" * 32,
        "AstraClient-Tools.exe": b"MZ" + b"\0" * 64 + b"saveOtbm\0",
        "embedded.exe": b"MZ" + b"\0" * 64 + b"OTBM\xfe\x00",
    }
    for name, content in private.items():
        (package / name).write_bytes(content)
        assert run(package) == 1, f"{name} must be found"
        (package / name).unlink()
    assert run(package) == 0

    with zipfile.ZipFile(package / "update.zip", "w") as archive:
        archive.writestr("data/world.bin", OTBM)
    assert run(package) == 1, "a map inside a ZIP must be found"
    (package / "update.zip").unlink()

    packed = io.BytesIO()
    with zipfile.ZipFile(packed, "w", zipfile.ZIP_DEFLATED) as archive:
        archive.writestr("data/world.bin", OTBM * 20)
    (package / "setup.exe").write_bytes(b"MZ" + b"\0" * 64 + packed.getvalue())
    assert run(package) == 1, "a map inside a self-extracting ZIP must be found"
    (package / "setup.exe").unlink()

    program = shutil.which("7z") or shutil.which("7zz")
    if program:
        for name, content, expected in (("clean.bin", OTB, 0), ("world.bin", OTBM, 1)):
            source = Path(temporary) / name
            source.write_bytes(content)
            subprocess.run([program, "a", str(package / "assets.7z"), str(source)], check=True, stdout=subprocess.DEVNULL)
            assert run(package) == expected, f"7z with {name}"
            (package / "assets.7z").unlink()
    else:
        print("[SKIP] 7z is not installed")

    (package / "satellite-1-1024-1024-7.png").write_bytes(b"\x89PNG")
    assert run(package, "--allow-hd") == 0, "an HD pack meant for players can be allowed"

print("[ OK ] public package check")

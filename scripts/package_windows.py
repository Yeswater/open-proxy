#!/usr/bin/env python3
"""Build the Windows one-file GUI and package it with docs and an embedded engine."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
RESOURCES = BUILD / "windows-resources"
PYINSTALLER_WORK = BUILD / "pyinstaller-work"
PYINSTALLER_DIST = BUILD / "pyinstaller-dist"
STAGE_PARENT = BUILD / "windows-stage"
STAGE_NAME = "open-proxy-windows-x64"
STAGE = STAGE_PARENT / STAGE_NAME
ARCHIVE = ROOT / "dist" / "open-proxy-windows-x64.zip"


def run(command: list[str], **kwargs) -> None:
    print("+", " ".join(command))
    subprocess.run(command, check=True, **kwargs)


def make_icon(destination: Path) -> None:
    from PIL import Image

    image = Image.open(ROOT / "AppIcon-1024.png").convert("RGBA")
    image.save(
        destination,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )


def zip_stage() -> None:
    ARCHIVE.parent.mkdir(parents=True, exist_ok=True)
    ARCHIVE.unlink(missing_ok=True)
    with zipfile.ZipFile(ARCHIVE, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for path in sorted(STAGE.rglob("*")):
            arcname = Path(STAGE_NAME) / path.relative_to(STAGE)
            archive.write(path, str(arcname).replace("\\", "/"))


def main() -> int:
    if os.name != "nt":
        raise SystemExit("package_windows.py must run on Windows (PyInstaller does not cross-compile).")

    run(
        [
            sys.executable,
            str(ROOT / "scripts" / "fetch_release_assets.py"),
            "--target",
            "windows-x64",
            "--out",
            str(RESOURCES),
        ]
    )
    shutil.copyfile(ROOT / "resources" / "config.yaml", RESOURCES / "config.yaml")

    for path in (PYINSTALLER_WORK, PYINSTALLER_DIST, STAGE_PARENT):
        shutil.rmtree(path, ignore_errors=True)
    BUILD.mkdir(exist_ok=True)
    icon = BUILD / "AppIcon.ico"
    make_icon(icon)

    data_separator = os.pathsep
    command = [
        sys.executable,
        "-m",
        "PyInstaller",
        "--noconfirm",
        "--clean",
        "--onefile",
        "--windowed",
        "--name",
        "OpenProxy",
        "--icon",
        str(icon),
        "--distpath",
        str(PYINSTALLER_DIST),
        "--workpath",
        str(PYINSTALLER_WORK),
        "--specpath",
        str(PYINSTALLER_WORK),
        "--paths",
        str(ROOT / "windows"),
        "--hidden-import",
        "pystray._win32",
        "--add-data",
        f"{RESOURCES}{data_separator}resources",
        "--add-data",
        f"{ROOT / 'AppIcon-1024.png'}{data_separator}.",
        str(ROOT / "windows" / "open_proxy.pyw"),
    ]
    run(command)

    executable = PYINSTALLER_DIST / "OpenProxy.exe"
    if not executable.is_file():
        raise SystemExit(f"PyInstaller did not produce {executable}")

    STAGE.mkdir(parents=True)
    shutil.copyfile(executable, STAGE / "OpenProxy.exe")
    for name in ("LICENSE", "NOTICE.md", "README.md"):
        shutil.copyfile(ROOT / name, STAGE / name)
    shutil.copyfile(ROOT / "packaging" / "windows" / "INSTALL.txt", STAGE / "INSTALL-Windows.txt")

    report_path = BUILD / "windows-smoke-report.json"
    report_path.unlink(missing_ok=True)
    run(
        [str(STAGE / "OpenProxy.exe"), "--smoke-test", str(report_path)],
        timeout=90,
    )
    report = json.loads(report_path.read_text(encoding="utf-8"))
    if not report.get("ok"):
        raise SystemExit(f"Windows smoke test failed: {report}")
    print("smoke test:", report)

    zip_stage()
    print(f"packaged {ARCHIVE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

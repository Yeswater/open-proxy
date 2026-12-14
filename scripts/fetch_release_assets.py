#!/usr/bin/env python3
"""Download and verify the pinned third-party files needed for release packages.

The large mihomo binaries and geo databases are intentionally not committed.
Release jobs (and maintainers building locally) use this script to fetch the
exact upstream files recorded in packaging/release-assets.json and verify their
SHA-256 checksums before use.
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import os
import shutil
import ssl
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANIFEST = ROOT / "packaging" / "release-assets.json"
TARGETS = {
    "macos-arm64": ("macos-arm64", "mihomo"),
    "macos-x86_64": ("macos-x86_64", "mihomo"),
    "windows-x64": ("windows-x64", "mihomo.exe"),
}


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _ssl_context() -> ssl.SSLContext:
    # The python.org macOS build can lack a default CA path. certifi is a
    # dependency of the release tooling and is also present on CI.
    try:
        import certifi

        return ssl.create_default_context(cafile=certifi.where())
    except Exception:
        return ssl.create_default_context()


def _download(url: str, destination: Path) -> None:
    request = urllib.request.Request(url, headers={"User-Agent": "open-proxy-release-builder"})
    with urllib.request.urlopen(request, timeout=180, context=_ssl_context()) as response:
        with destination.open("wb") as handle:
            shutil.copyfileobj(response, handle, length=1024 * 1024)


def fetch_verified(asset: dict, cache_dir: Path) -> Path:
    expected = asset["sha256"].lower()
    cache_dir.mkdir(parents=True, exist_ok=True)
    cached = cache_dir / expected
    if cached.is_file() and sha256_file(cached) == expected:
        print(f"cached  {expected[:12]}  {cached.name}")
        return cached

    cached.unlink(missing_ok=True)
    partial = cached.with_name(cached.name + ".part")
    print(f"download {asset['url']}")
    try:
        _download(asset["url"], partial)
        actual = sha256_file(partial)
        if actual != expected:
            raise SystemExit(
                f"SHA-256 mismatch for {asset['url']}\n  expected {expected}\n  actual   {actual}"
            )
        os.replace(partial, cached)
    finally:
        partial.unlink(missing_ok=True)
    print(f"verified {expected[:12]}  {cached.name}")
    return cached


def _atomic_output(path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    return path.with_name(f".{path.name}.{os.getpid()}.tmp")


def _extract_gzip(source: Path, destination: Path) -> None:
    temp = _atomic_output(destination)
    try:
        with gzip.open(source, "rb") as source_handle, temp.open("wb") as output_handle:
            shutil.copyfileobj(source_handle, output_handle, length=1024 * 1024)
        os.chmod(temp, 0o755)
        os.replace(temp, destination)
    finally:
        temp.unlink(missing_ok=True)


def _extract_zip(source: Path, destination: Path, member: str) -> None:
    temp = _atomic_output(destination)
    try:
        with zipfile.ZipFile(source) as archive:
            names = archive.namelist()
            selected = member if member in names else next(
                (name for name in names if name.lower().endswith(".exe")), None
            )
            if selected is None:
                raise SystemExit(f"no executable found in {source} (entries: {names})")
            with archive.open(selected) as source_handle, temp.open("wb") as output_handle:
                shutil.copyfileobj(source_handle, output_handle, length=1024 * 1024)
        os.replace(temp, destination)
    finally:
        temp.unlink(missing_ok=True)


def _copy(source: Path, destination: Path) -> None:
    temp = _atomic_output(destination)
    try:
        shutil.copyfile(source, temp)
        os.replace(temp, destination)
    finally:
        temp.unlink(missing_ok=True)


def fetch_target(target: str, output_dir: Path, manifest_path: Path, cache_dir: Path) -> None:
    if target not in TARGETS:
        raise SystemExit(f"unknown target {target!r}; choose from {', '.join(TARGETS)}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    mihomo_key, binary_name = TARGETS[target]
    asset = manifest["mihomo"][mihomo_key]
    output_dir.mkdir(parents=True, exist_ok=True)

    mihomo_cache = fetch_verified(asset, cache_dir)
    if asset["archive"] == "gzip":
        _extract_gzip(mihomo_cache, output_dir / binary_name)
    elif asset["archive"] == "zip":
        _extract_zip(mihomo_cache, output_dir / binary_name, asset.get("member", ""))
    else:
        raise SystemExit(f"unsupported archive type: {asset['archive']}")

    for name, geo_asset in manifest["geo"].items():
        geo_cache = fetch_verified(geo_asset, cache_dir)
        _copy(geo_cache, output_dir / name)

    binary = output_dir / binary_name
    if os.name != "nt":
        os.chmod(binary, 0o755)
    print(f"{target}: prepared {binary} and {len(manifest['geo'])} geo files in {output_dir}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", required=True, choices=sorted(TARGETS))
    parser.add_argument("--out", required=True, type=Path, help="output resource directory")
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument(
        "--cache-dir",
        type=Path,
        default=Path(os.environ.get("OPEN_PROXY_RELEASE_CACHE", Path(tempfile.gettempdir()) / "open-proxy-release-assets")),
    )
    args = parser.parse_args()
    fetch_target(args.target, args.out.resolve(), args.manifest.resolve(), args.cache_dir.resolve())
    return 0


if __name__ == "__main__":
    sys.exit(main())

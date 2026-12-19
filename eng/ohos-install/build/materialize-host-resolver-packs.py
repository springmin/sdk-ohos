#!/usr/bin/env python3
"""Materialize Windows host-resolver runtime packs for a local SDK build.

An OpenHarmony-only SDK packaging run still restores the Windows SDK resolver
projects, which embed the official `Microsoft.NETCore.App.Runtime.win-*`
hostfxr.dll files. A single-OS fork runtime build does not produce Windows
runtime packs, so this helper fetches the pinned official .NET 12 Windows
runtime packs and re-versions only their package version to the runtime
version used by the local feed. The package payload is unchanged official
hostfxr content; no OpenHarmony runtime/ILCompiler/Crossgen2 pack is involved.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
import urllib.request
import zipfile

SOURCE_VERSION = "12.0.0-alpha.1.26618.118"
BASES = {
    "win-x86": (
        37962567,
        "08dfa0ee6c8ffb5266c0adfd90642c63569b1605d2333da65b0f261b17f7b3dc",
    ),
    "win-x64": (
        41179115,
        "50b6c002b70d161ccc80604c01d8f300be965fc250eaeedd39d1eabcb7e6edad",
    ),
    "win-arm64": (
        41200269,
        "804eb62059322408a5603fbfe0167814d98c16073c3ed642be48c8139d003c77",
    ),
}
URL = (
    "https://pkgs.dev.azure.com/dnceng/public/_packaging/dotnet12/nuget/v3/flat2/"
    "microsoft.netcore.app.runtime.{rid}/{version}/"
    "microsoft.netcore.app.runtime.{rid}.{version}.nupkg"
)


def sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch(rid: str, source_dir: str | None, cache_dir: str) -> str:
    name = f"microsoft.netcore.app.runtime.{rid}.{SOURCE_VERSION}.nupkg"
    candidates = []
    if source_dir:
        candidates.append(os.path.join(source_dir, name))
    candidates.append(os.path.join(cache_dir, name))
    expected_size, expected_sha = BASES[rid]
    for path in candidates:
        if os.path.exists(path) and sha256(path) == expected_sha:
            return path
    target = os.path.join(cache_dir, name)
    os.makedirs(cache_dir, exist_ok=True)
    url = URL.format(rid=rid, version=SOURCE_VERSION)
    print(f"downloading {url}", file=sys.stderr)
    tmp = target + ".download"
    with urllib.request.urlopen(url, timeout=300) as r, open(tmp, "wb") as f:
        while True:
            chunk = r.read(1024 * 1024)
            if not chunk:
                break
            f.write(chunk)
    size = os.path.getsize(tmp)
    if size != expected_size:
        raise SystemExit(f"{rid}: size mismatch {size} != {expected_size}")
    got = sha256(tmp)
    if got != expected_sha:
        raise SystemExit(f"{rid}: sha256 mismatch {got} != {expected_sha}")
    os.replace(tmp, target)
    return target


def rewrite(src: str, dst: str, target_version: str) -> None:
    tmp = dst + ".tmp"
    changed = False
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zout:
        for info in zin.infolist():
            data = zin.read(info.filename)
            if info.filename.endswith(".nuspec"):
                text = data.decode("utf-8")
                old = f"<version>{SOURCE_VERSION}</version>"
                new = f"<version>{target_version}</version>"
                if old in text:
                    text = text.replace(old, new)
                    changed = True
                data = text.encode("utf-8")
            zout.writestr(info, data)
    if not changed:
        raise SystemExit(f"{src}: nuspec version {SOURCE_VERSION} not found")
    os.replace(tmp, dst)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--target-version", required=True)
    ap.add_argument("--source-dir", default="")
    ap.add_argument("--cache-dir", default="")
    args = ap.parse_args()
    out = os.path.abspath(args.out_dir)
    os.makedirs(out, exist_ok=True)
    cache = os.path.abspath(args.cache_dir) if args.cache_dir else os.path.join(out, ".winruntime-source")
    provenance = {
        "source_version": SOURCE_VERSION,
        "target_version": args.target_version,
        "reason": "official Windows hostfxr runtime packs for SDK resolver projects in a single-OS fork build",
        "packages": {},
    }
    for rid, (size, digest) in BASES.items():
        src = fetch(rid, args.source_dir or None, cache)
        dst = os.path.join(out, f"Microsoft.NETCore.App.Runtime.{rid}.{args.target_version}.nupkg")
        rewrite(src, dst, args.target_version)
        provenance["packages"][rid] = {
            "source_url": URL.format(rid=rid, version=SOURCE_VERSION),
            "source_size": size,
            "source_sha256": digest,
            "target_file": os.path.basename(dst),
            "target_sha256": sha256(dst),
        }
        print(f"materialized {os.path.basename(dst)} ({os.path.getsize(dst)} bytes)")
    with open(os.path.join(out, "host-resolver-provenance.json"), "w", encoding="utf-8") as f:
        json.dump(provenance, f, indent=2, sort_keys=True)
        f.write("\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

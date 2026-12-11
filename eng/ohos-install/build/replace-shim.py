#!/usr/bin/env python3
"""Replace the OpenSSL crypto shim in a runtime pack, tarball or layout.

The runtime/OpenHarmony build can assemble the runtime pack from a reference
pack whose native files predate the source-built static shim. The build has the
correct shim under artifacts/bin/native; this helper installs it into every
shipping form of the runtime so the SDK redist and the runtime tarball carry the
static OpenSSL 3.5.10 shim.

Usage: replace-shim.py <target> <shim>
  target  .nupkg/.zip, .tar.gz/.tgz, or a directory
  shim    the built libSystem.Security.Cryptography.Native.OpenSsl.so
"""
import io
import os
import shutil
import sys
import tarfile
import zipfile

SHIM_NAME = "libSystem.Security.Cryptography.Native.OpenSsl.so"


def replace_zip(target: str, shim: bytes) -> list[str]:
    tmp = target + ".tmp"
    replaced = []
    with zipfile.ZipFile(target) as zin, \
            zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zout:
        for item in zin.infolist():
            data = zin.read(item.filename)
            if os.path.basename(item.filename) == SHIM_NAME:
                data = shim
                replaced.append(item.filename)
            zout.writestr(item, data)
    shutil.move(tmp, target)
    return replaced


def replace_tar(target: str, shim: bytes) -> list[str]:
    tmp = target + ".tmp"
    replaced = []
    with tarfile.open(target, "r:gz") as tin, \
            tarfile.open(tmp, "w:gz") as tout:
        for m in tin:
            if m.isfile() and os.path.basename(m.name) == SHIM_NAME:
                m2 = tarfile.TarInfo(m.name)
                m2.size = len(shim)
                m2.mode = m.mode
                m2.mtime = m.mtime
                m2.uid, m2.gid = m.uid, m.gid
                m2.uname, m2.gname = m.uname, m.gname
                m2.type = m.type
                tout.addfile(m2, io.BytesIO(shim))
                replaced.append(m.name)
            else:
                f = tin.extractfile(m) if m.isfile() else None
                tout.addfile(m, f)
    shutil.move(tmp, target)
    return replaced


def replace_dir(target: str, shim: bytes) -> list[str]:
    replaced = []
    for root, _dirs, files in os.walk(target):
        if SHIM_NAME in files:
            path = os.path.join(root, SHIM_NAME)
            with open(path, "wb") as f:
                f.write(shim)
            replaced.append(path)
    return replaced


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    target, shim_path = sys.argv[1:3]
    with open(shim_path, "rb") as f:
        shim = f.read()
    if not os.path.exists(target):
        sys.exit(f"replace-shim: target not found: {target}")
    if os.path.isdir(target):
        replaced = replace_dir(target, shim)
    elif target.endswith((".nupkg", ".zip")):
        replaced = replace_zip(target, shim)
    elif target.endswith((".tar.gz", ".tgz")):
        replaced = replace_tar(target, shim)
    else:
        sys.exit(f"replace-shim: unsupported target type: {target}")
    if not replaced:
        sys.exit(f"replace-shim: no {SHIM_NAME} entry found in {target}")
    print(f"replace-shim: replaced {len(replaced)} {SHIM_NAME} in {target}")
    for name in replaced:
        print(f"  {name}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

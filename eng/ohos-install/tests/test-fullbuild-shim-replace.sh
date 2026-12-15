#!/bin/sh
# Offline contract test for replace-shim.py.
#
# The full build must replace the reference-pack copy of
# libSystem.Security.Cryptography.Native.OpenSsl.so with the static shim built
# from libs.native in the runtime pack, the runtime layout and the runtime
# tarball. This test exercises all three target types with fixtures; it does not
# need an OpenHarmony toolchain or network.
set -eu

W="$(cd "$(dirname "$0")/../../.." && pwd)"
HELPER="$W/eng/ohos-install/build/replace-shim.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/replace-shim.XXXXXX")"
trap 'rm -rf "$TMP"' 0

SHIM=libSystem.Security.Cryptography.Native.OpenSsl.so
printf 'STATIC-OPENSSL-3.5.10-SHIM\n' > "$TMP/new-$SHIM"
printf 'OLD-GA-DLOPEN-SHIM\n' > "$TMP/old-$SHIM"

# runtime pack (.nupkg)
python3 - "$TMP/pack.nupkg" "$TMP/old-$SHIM" "$SHIM" <<'PY'
import sys, zipfile
out, old, name = sys.argv[1:4]
with zipfile.ZipFile(out, 'w') as z:
    z.writestr('runtimes/openharmony-arm64/native/' + name, open(old, 'rb').read())
    z.writestr('runtimes/openharmony-arm64/native/other.so', b'other')
PY

# runtime tarball (.tar.gz)
mkdir -p "$TMP/tar/shared/Microsoft.NETCore.App/11.0.0"
cp "$TMP/old-$SHIM" "$TMP/tar/shared/Microsoft.NETCore.App/11.0.0/$SHIM"
tar -czf "$TMP/runtime.tar.gz" -C "$TMP/tar" .

# runtime layout (directory)
mkdir -p "$TMP/layout/runtimes/openharmony-arm64/native"
cp "$TMP/old-$SHIM" "$TMP/layout/runtimes/openharmony-arm64/native/$SHIM"

[ -f "$HELPER" ] || { echo "FAIL: missing $HELPER" >&2; exit 1; }

python3 "$HELPER" "$TMP/pack.nupkg" "$TMP/new-$SHIM" >/dev/null
python3 "$HELPER" "$TMP/runtime.tar.gz" "$TMP/new-$SHIM" >/dev/null
python3 "$HELPER" "$TMP/layout" "$TMP/new-$SHIM" >/dev/null

python3 - "$TMP" "$SHIM" <<'PY'
import sys, tarfile, zipfile
from pathlib import Path
tmp, name = sys.argv[1:3]
want = (Path(tmp) / ('new-' + name)).read_bytes()
pack = zipfile.ZipFile(Path(tmp) / 'pack.nupkg')
got = pack.read('runtimes/openharmony-arm64/native/' + name)
assert got == want, 'runtime pack shim not replaced'
with tarfile.open(Path(tmp) / 'runtime.tar.gz') as t:
    members = [m for m in t.getmembers() if m.name.endswith('/' + name)]
    assert members, 'runtime tarball shim missing'
    assert t.extractfile(members[0]).read() == want, 'runtime tarball shim not replaced'
layout = (Path(tmp) / 'layout/runtimes/openharmony-arm64/native' / name).read_bytes()
assert layout == want, 'runtime layout shim not replaced'
print('replace-shim: pack + tarball + layout replaced')
PY

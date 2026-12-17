#!/bin/sh
# Verify that a freshly built OpenHarmony SDK artifact has no invariant
# globalization default and ships the validated ICU host layout.
#
# Usage:
#   sh eng/ohos-install/verify-sdk-artifact.sh <sdk-root>
#   sh eng/ohos-install/verify-sdk-artifact.sh <sdk-tarball.tar.gz>
#
# Checks:
#   - no *.runtimeconfig.json sets System.Globalization.Invariant=true
#   - sdk/*/dotnet.dll carries no DOTNET_SYSTEM_GLOBALIZATION_INVARIANT default
#   - icu/<release>/ carries the validated ICU 72.1 and 74.2 host assets
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ICU_TOOL="$SCRIPT_DIR/build/sdk-icu-layout.py"
[ -f "$ICU_TOOL" ] || { echo "ERROR: missing $ICU_TOOL" >&2; exit 1; }
[ $# -eq 1 ] || { echo "usage: sh $0 <sdk-root|sdk-tarball.tar.gz>" >&2; exit 2; }
TARGET="$1"
[ -e "$TARGET" ] || { echo "ERROR: SDK artifact not found: $TARGET" >&2; exit 1; }

TMP=""
cleanup() {
    [ -z "$TMP" ] || rm -rf "$TMP"
}
trap cleanup EXIT HUP INT TERM

ROOT="$TARGET"
TARBALL=""
if [ -f "$TARGET" ]; then
    TARBALL="$TARGET"
    TMP="$(mktemp -d "${TMPDIR:-/tmp}/sdk-artifact.XXXXXX")"
    ROOT="$TMP/sdk"
    mkdir -p "$ROOT"
    python3 - "$TARBALL" "$ROOT" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], "r:gz") as t:
    for member in t.getmembers():
        name = member.name
        while name.startswith("./"):
            name = name[2:]
        if name.startswith("/") or ".." in name.split("/"):
            raise SystemExit("unsafe tarball member: " + member.name)
    t.extractall(sys.argv[2], filter="fully_trusted")
PY
fi
[ -d "$ROOT/sdk" ] || { echo "ERROR: SDK layout has no sdk/ directory: $ROOT" >&2; exit 1; }

python3 - "$ROOT" <<'PY'
import json
import os
import re
import sys

root = sys.argv[1]
errors = []
invariant_env = "DOTNET_SYSTEM_GLOBALIZATION_INVARIANT"
needles = (invariant_env.encode("utf-8"), invariant_env.encode("utf-16le"))

runtimeconfigs = 0
for dirpath, _, files in os.walk(root):
    for name in files:
        if not name.endswith(".runtimeconfig.json"):
            continue
        runtimeconfigs += 1
        path = os.path.join(dirpath, name)
        text = open(path, encoding="utf-8-sig", errors="replace").read()
        # runtimeconfig files may contain // comments (testhost-latest.json).
        cleaned = re.sub(r"//[^\n]*", "", text)
        try:
            data = json.loads(cleaned)
        except Exception as exc:
            errors.append("%s: invalid JSON: %s" % (os.path.relpath(path, root), exc))
            continue
        props = (data.get("runtimeOptions") or {}).get("configProperties") or {}
        value = props.get("System.Globalization.Invariant")
        if value is True or str(value).lower() == "true":
            errors.append(
                "%s: System.Globalization.Invariant=true is still baked into the SDK"
                % os.path.relpath(path, root)
            )

if runtimeconfigs == 0:
    errors.append("no *.runtimeconfig.json found under module root")

sdk_root = os.path.join(root, "sdk")
dotnet_dlls = []
for version in sorted(os.listdir(sdk_root)) if os.path.isdir(sdk_root) else []:
    for name in ("dotnet.dll", "dotnet-aot.dll"):
        path = os.path.join(sdk_root, version, name)
        if os.path.isfile(path):
            dotnet_dlls.append(path)
if not dotnet_dlls:
    errors.append("no sdk/*/dotnet.dll found")
for path in dotnet_dlls:
    data = open(path, "rb").read()
    if any(needle in data for needle in needles):
        errors.append(
            "%s: still references %s (invariant default was not removed)"
            % (os.path.relpath(path, root), invariant_env)
        )

if errors:
    for error in errors:
        print("ERROR: " + error, file=sys.stderr)
    sys.exit(1)
print("sdk-artifact: %d runtimeconfig file(s) checked, invariant default absent" % runtimeconfigs)
print("sdk-artifact: %d CLI assembly file(s) checked, invariant env default absent" % len(dotnet_dlls))
PY

python3 "$ICU_TOOL" verify --layout "$ROOT"
if [ -n "$TARBALL" ]; then
    python3 "$ICU_TOOL" verify --tarball "$TARBALL"
fi
echo "sdk-artifact: PASS ($TARGET)"

#!/bin/sh
# Report whether a newer OpenSSL 3.6.x release exists than the pinned one.
#
# Usage: check-openssl-updates.sh [--fail-on-newer]
#
# The release smoke workflow runs this as a warning. A security refresh should
# bump OPENSSL_VERSION/OPENSSL_SHA256, then rerun the toolchain guard, the
# full build and the NativeAOT 3.6.x static gate.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=versions.env
. "$SCRIPT_DIR/versions.env"

FAIL=0
[ "${1:-}" = "--fail-on-newer" ] && FAIL=1

TMP="$(mktemp "${TMPDIR:-/tmp}/openssl-releases.XXXXXX")"
trap 'rm -f "$TMP"' EXIT HUP INT TERM

AUTH=""
[ -n "${GH_TOKEN:-}" ] && AUTH="Authorization: Bearer ${GH_TOKEN}"
curl -fsSL ${AUTH:+-H "$AUTH"} \
    "https://api.github.com/repos/openssl/openssl/releases?per_page=100" \
    -o "$TMP" || {
    echo "WARN: cannot query the OpenSSL releases API; skipping update check" >&2
    exit 0
}

python3 - "$TMP" "$OPENSSL_VERSION" "$FAIL" <<'PY'
import json
import re
import sys

path, current, fail = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
with open(path, encoding="utf-8") as stream:
    releases = json.load(stream)

versions = []
for release in releases:
    match = re.fullmatch(r"openssl-(3\.6\.\d+)", release.get("tag_name", ""))
    if match:
        versions.append(tuple(int(part) for part in match.group(1).split(".")))

if not versions:
    print("WARN: no OpenSSL 3.6.x releases found; skipping update check", file=sys.stderr)
    sys.exit(0)

latest = max(versions)
pinned = tuple(int(part) for part in current.split("."))
print("OpenSSL pinned=%s latest-3.6.x=%s" % (current, ".".join(map(str, latest))))
if latest > pinned:
    print("WARN: a newer OpenSSL 3.6.x is available; plan a 3.6.x refresh", file=sys.stderr)
    sys.exit(1 if fail else 0)
print("OpenSSL 3.6.x is current")
PY

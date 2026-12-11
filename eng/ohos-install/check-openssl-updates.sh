#!/bin/sh
# Report whether a newer OpenSSL patch exists on the pinned LTS series.
#
# Usage: check-openssl-updates.sh [--fail-on-newer] [--series X.Y]
#
# The series defaults to the major.minor of OPENSSL_VERSION (3.5 for the
# current LTS). The release smoke workflow runs this as a warning; run it with
# --fail-on-newer when deciding whether a security refresh is due. A refresh
# should bump OPENSSL_VERSION/OPENSSL_SHA256 and follow
# docs/ohos-openssl-cve-runbook.md.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=versions.env
. "$SCRIPT_DIR/versions.env"

FAIL=0
SERIES=""
while [ $# -gt 0 ]; do
    case "$1" in
        --fail-on-newer) FAIL=1; shift ;;
        --series) SERIES="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$SERIES" ] || SERIES="$(printf '%s' "$OPENSSL_VERSION" | awk -F. '{print $1"."$2}')"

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

python3 - "$TMP" "$OPENSSL_VERSION" "$FAIL" "$SERIES" <<'PY'
import json
import re
import sys

path, current, fail, series = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4]
with open(path, encoding="utf-8") as stream:
    releases = json.load(stream)

versions = []
for release in releases:
    match = re.fullmatch(r"openssl-(" + re.escape(series) + r"\.\d+)", release.get("tag_name", ""))
    if match:
        versions.append(tuple(int(part) for part in match.group(1).split(".")))

if not versions:
    print("WARN: no OpenSSL %s releases found; skipping update check" % series, file=sys.stderr)
    sys.exit(0)

latest = max(versions)
pinned = tuple(int(part) for part in current.split("."))
print("OpenSSL pinned=%s latest-%s=%s" % (current, series, ".".join(map(str, latest))))
if latest > pinned:
    print("WARN: a newer OpenSSL %s is available; plan a %s refresh" % (series, series), file=sys.stderr)
    sys.exit(1 if fail else 0)
print("OpenSSL %s is current" % series)
PY

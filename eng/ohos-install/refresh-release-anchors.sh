#!/bin/sh
# ============================================================================
# refresh-release-anchors.sh — print the release digests that eng/ohos-install/versions.env pins.
#
# Downloads the SHA256SUMS asset of the published -openharmony releases and prints the
# SDK / runtime / selfsign candidate lines next to the current
# SDK_TARBALL_SHA256 / RUNTIME_TARBALL_SHA256 / SELFSIGN_SHA256 pins, so an
# anchor bump is a copy/paste. Read-only; nothing is modified.
#
# Usage: sh eng/ohos-install/refresh-release-anchors.sh [<sdk-tag> [<runtime-tag>]]
# Requires: gh (authenticated) and network access to the release assets.
# ============================================================================
set -e
SDK_REPO=springmin/sdk-ohos
RUNTIME_REPO=springmin/runtime-ohos
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
# Tag defaults follow the pins in versions.env: the SDK release tag is
# explicit (rN revisions) and the runtime tag is v<RT_VERSION>-openharmony.
. "$SELF_DIR/versions.env"
SDK_TAG="${1:-${SDK_RELEASE_TAG}}"
RUNTIME_TAG="${2:-v${RT_VERSION}-openharmony}"

T="$(mktemp -d "${TMPDIR:-/tmp}/ohos-anchors.XXXXXX")"
trap 'rm -rf "$T"' 0 1 2 3 15
mkdir -p "$T/sdk" "$T/runtime"

# Some runtime releases predate the shared SHA256SUMS name and carry the
# official runtime spelling instead. Accept either so an anchor refresh does
# not depend on which publish path produced the release.
fetch_sums() { # <repo> <tag> <dir>
    if gh release download "$2" -R "$1" -p SHA256SUMS -D "$3" --clobber 2>/dev/null; then
        return 0
    fi
    if gh release download "$2" -R "$1" -p RUNTIME-SHA256SUMS -D "$3" --clobber 2>/dev/null; then
        mv "$3/RUNTIME-SHA256SUMS" "$3/SHA256SUMS"
        return 0
    fi
    echo "ERROR: no SHA256SUMS or RUNTIME-SHA256SUMS asset on $1@$2" >&2
    return 1
}

echo "== sdk release SHA256SUMS ($SDK_REPO@$SDK_TAG) =="
fetch_sums "$SDK_REPO" "$SDK_TAG" "$T/sdk"
grep -E "dotnet-sdk-|selfsign" "$T/sdk/SHA256SUMS"
echo
echo "== runtime release SHA256SUMS ($RUNTIME_REPO@$RUNTIME_TAG) =="
fetch_sums "$RUNTIME_REPO" "$RUNTIME_TAG" "$T/runtime"
grep -E "dotnet-runtime-" "$T/runtime/SHA256SUMS"
echo
echo "== current pins =="
grep -E "SDK_TARBALL_SHA256|RUNTIME_TARBALL_SHA256|SELFSIGN_SHA256" "$SELF_DIR/versions.env"

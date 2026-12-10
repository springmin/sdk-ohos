#!/bin/sh
# Cross-check the published OpenHarmony 11.0.x release assets.
#
# Usage:
#   audit-release-assets.sh [--no-pins]
#
# With the default (pins enabled) the runtime/SDK/workload tarball digests must
# match versions.env. --no-pins only checks that each SHA256SUMS verifies and
# that the NativeAOT mirror carries the same NativeAOT/ILCompiler assets as the
# runtime release; use that shape in CI before the post-release pin update.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=versions.env
. "$SCRIPT_DIR/versions.env"

CHECK_PINS=1
[ "${1:-}" = "--no-pins" ] && CHECK_PINS=0

OWNER="${GH_USER:-springmin}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ohos-audit.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

sums_for() { # <repo> <tag> <dir>
    mkdir -p "$3"
    gh release download "$2" -R "$OWNER/$1" -p SHA256SUMS -D "$3" --clobber \
        >/dev/null 2>&1 || fail "cannot download SHA256SUMS for $1 $2"
    [ -s "$3/SHA256SUMS" ] || fail "empty SHA256SUMS for $1 $2"
}

sha_of() { # <sums-file> <asset>
    awk -v f="$2" '$2 == f { print $1; exit }' "$1"
}

expect_sha() { # <label> <sums> <asset> <expected>
    got="$(sha_of "$2" "$3")"
    [ -n "$got" ] || fail "$1: $3 missing from SHA256SUMS"
    [ "$CHECK_PINS" = 0 ] || [ "$got" = "$4" ] \
        || fail "$1: $3 is $got, versions.env pins $4"
    echo "$1: $3 $got: OK"
}

sums_for runtime-ohos "$RUNTIME_RELEASE_TAG" "$TMP/runtime"
sums_for sdk-ohos "$SDK_RELEASE_TAG" "$TMP/sdk"
sums_for sdk-ohos "aot-packs-$RT_VERSION" "$TMP/aot"
sums_for ohos-workload "workload-$WORKLOAD_BUNDLE_VERSION" "$TMP/workload"

RUNTIME_ASSET="dotnet-runtime-$RT_VERSION-$RID.tar.gz"
SDK_ASSET="dotnet-sdk-$SDK_VERSION-$RID.tar.gz"
WORKLOAD_ASSET="openharmony-workload-$WORKLOAD_BUNDLE_VERSION.tar.gz"

expect_sha runtime "$TMP/runtime/SHA256SUMS" "$RUNTIME_ASSET" "$RUNTIME_TARBALL_SHA256"
expect_sha sdk "$TMP/sdk/SHA256SUMS" "$SDK_ASSET" "$SDK_TARBALL_SHA256"
expect_sha workload "$TMP/workload/SHA256SUMS" "$WORKLOAD_ASSET" "$WORKLOAD_BUNDLE_SHA256"
expect_sha sdk-selfsign "$TMP/sdk/SHA256SUMS" "selfsign-ohos-arm64" "$SELFSIGN_SHA256"

for asset in \
    "Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.$RT_VERSION.nupkg" \
    "Microsoft.DotNet.ILCompiler.$RT_VERSION.nupkg" \
    "runtime.linux-x64.Microsoft.DotNet.ILCompiler.$RT_VERSION.nupkg" \
    "runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.$RT_VERSION.nupkg"; do
    runtime_sha="$(sha_of "$TMP/runtime/SHA256SUMS" "$asset")"
    aot_sha="$(sha_of "$TMP/aot/SHA256SUMS" "$asset")"
    [ -n "$runtime_sha" ] || fail "runtime release is missing $asset"
    [ -n "$aot_sha" ] || fail "AOT mirror is missing $asset"
    [ "$runtime_sha" = "$aot_sha" ] \
        || fail "AOT mirror drift for $asset: runtime=$runtime_sha aot=$aot_sha"
    echo "aot/runtime match: $asset: OK"
done

echo "release asset audit: PASS"

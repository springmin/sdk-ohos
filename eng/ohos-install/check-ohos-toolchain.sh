#!/bin/sh
# Preflight/post-build guard for the OpenHarmony toolchain pins.
#
# Usage:
#   check-ohos-toolchain.sh [--min-openssl 3.5.10]
#                           [--runtime-tarball PATH] [--sdk-tarball PATH]
#
# The 11.0.1 release initially shipped the release-branch default OpenSSL
# 3.3.1 because the 3.5.10 pin had not been backported. This guard fails fast
# when the source pin is too old, when the release tags do not use the
# -openharmony convention, or when a built SDK/runtime tarball still embeds a
# different OpenSSL version.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
# shellcheck source=versions.env
. "$SCRIPT_DIR/versions.env"

MIN_OPENSSL="3.5.10"
RUNTIME_TARBALL=""
SDK_TARBALL=""

usage() {
    sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --min-openssl) MIN_OPENSSL="$2"; shift 2 ;;
        --runtime-tarball) RUNTIME_TARBALL="$2"; shift 2 ;;
        --sdk-tarball) SDK_TARBALL="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
    esac
done

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

version_ge() { # <have> <want>
    awk -v a="$1" -v b="$2" 'BEGIN {
        split(a, x, "."); split(b, y, ".")
        for (i = 1; i <= 3; i++) {
            if ((x[i] + 0) > (y[i] + 0)) exit 0
            if ((x[i] + 0) < (y[i] + 0)) exit 1
        }
        exit 0
    }'
}

version_ge "${OPENSSL_VERSION:-0}" "$MIN_OPENSSL" \
    || fail "OPENSSL_VERSION=${OPENSSL_VERSION:-unset} is older than $MIN_OPENSSL"
echo "OPENSSL_VERSION=$OPENSSL_VERSION (>= $MIN_OPENSSL): OK"

case "${SDK_RELEASE_TAG:-}" in
    *-openharmony|*-openharmony-r[0-9]*) ;;
    *) fail "SDK_RELEASE_TAG='${SDK_RELEASE_TAG:-}' does not use the -openharmony convention" ;;
esac
case "${RUNTIME_RELEASE_TAG:-}" in
    *-openharmony|*-openharmony-r[0-9]*) ;;
    *) fail "RUNTIME_RELEASE_TAG='${RUNTIME_RELEASE_TAG:-}' does not use the -openharmony convention" ;;
esac
echo "release tags: $SDK_RELEASE_TAG / $RUNTIME_RELEASE_TAG: OK"

check_tarball() { # <label> <tarball>
    label="$1"
    tb="$2"
    [ -f "$tb" ] || fail "$label tarball not found: $tb"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/ohos-toolchain.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT HUP INT TERM
    python3 - "$tb" "$RT_VERSION" "$tmp/openssl.so" <<'PY'
import sys
import tarfile

tarball, version, out = sys.argv[1:]
member = ("shared/Microsoft.NETCore.App/%s/"
          "libSystem.Security.Cryptography.Native.OpenSsl.so" % version)
with tarfile.open(tarball) as tar:
    entry = tar.getmember(member)
    with open(out, "wb") as stream:
        stream.write(tar.extractfile(entry).read())
PY
    strings "$tmp/openssl.so" | grep -q "OpenSSL $MIN_OPENSSL" \
        || fail "$label embeds an OpenSSL older than $MIN_OPENSSL"
    compiler_line="$(strings "$tmp/openssl.so" | grep -m1 '^\$compiler:' || true)"
    [ -n "$compiler_line" ] \
        || fail "$label: cannot find the OpenSSL compiler line; cannot verify OPENSSL_PIC"
    case "$compiler_line" in
        *-DOPENSSL_PIC*) ;;
        *) fail "$label: OpenSSL was built without OPENSSL_PIC (no-shared); parallel RSA keygen/export corrupts the heap. Rebuild OpenSSL with 'shared no-tests -fPIC'." ;;
    esac
    echo "$label embeds PIC-safe OpenSSL $MIN_OPENSSL: OK"
    rm -rf "$tmp"
    trap - EXIT HUP INT TERM
}

[ -z "$RUNTIME_TARBALL" ] || check_tarball "runtime" "$RUNTIME_TARBALL"
[ -z "$SDK_TARBALL" ] || check_tarball "SDK" "$SDK_TARBALL"

echo "toolchain guard: PASS"

#!/bin/sh
# Offline contract test for check-sdk-release-version.sh.
set -eu
W="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$W/eng/ohos-install/check-sdk-release-version.sh"
fail=0

check() { # <want-rc> <runtime> <sdk>
    want="$1"; shift
    set +e
    out="$("$SCRIPT" "$@" 2>&1)"
    rc=$?
    set -e
    if [ "$rc" != "$want" ]; then
        echo "FAIL: $* -> rc $rc (want $want): $out" >&2
        fail=1
    fi
}

check 0 11.0.0 11.0.100
check 0 11.0.1 11.0.101
check 0 11.0.2 11.0.102
check 1 11.0.2 11.0.101
check 1 11.0.2 12.0.100
check 1 11.0.1 11.0.102
check 0 12.0.0 12.0.100
check 2 11.0.2

[ "$fail" = 0 ] || exit 1
echo "check-sdk-release-version: OK"

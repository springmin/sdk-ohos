#!/bin/sh
# check-sdk-release-version.sh - assert the upstream SDK/runtime version pairing.
#
# Upstream ships a runtime patch together with an SDK patch on the feature-band
# branch (release/11.0.1xx): 11.0.2 -> SDK 11.0.102, 11.0.1 -> 11.0.101,
# 11.0.0 -> 11.0.100. The publish step uses this to fail closed when sdk_ref
# points at the wrong branch (for example the 12.0 tooling checkout).
#
# Usage: check-sdk-release-version.sh <runtime-version> <sdk-version>
# Exit: 0 = matches (or no pairing pinned), 1 = mismatch, 2 = usage.
set -u

if [ "$#" -ne 2 ]; then
    echo "usage: $0 <runtime-version> <sdk-version>" >&2
    exit 2
fi

runtime="$1"
sdk="$2"

case "$runtime" in
    11.0.0) expected="11.0.100" ;;
    11.0.1) expected="11.0.101" ;;
    11.0.2) expected="11.0.102" ;;
    *)
        echo "no pinned SDK pairing for runtime $runtime; accepting SDK $sdk"
        exit 0
        ;;
esac

if [ "$sdk" != "$expected" ]; then
    echo "SDK $sdk does not match runtime $runtime (expected $expected)" >&2
    exit 1
fi

echo "SDK $sdk matches runtime $runtime"
exit 0

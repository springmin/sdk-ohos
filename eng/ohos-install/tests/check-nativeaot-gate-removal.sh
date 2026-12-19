#!/bin/sh
# Guard against reintroducing OpenHarmony-specific NativeAotSupported negative
# gates. The Arcade property is true for OpenHarmony; platform limitations (for
# example the separate dotnet-aot SDK layout whitelist) must be expressed as
# their own explicit contracts, never by disabling NativeAotSupported.
set -eu

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [ -z "$ROOT" ]; then
  d="$(cd "$(dirname "$0")" && pwd)"
  while [ "$d" != "/" ] && [ ! -e "$d/.git" ]; do d="$(dirname "$d")"; done
  ROOT="$d"
fi
[ -e "$ROOT/.git" ] || { echo "not inside a git checkout: $ROOT" >&2; exit 2; }
cd "$ROOT"

fail=0
props="eng/common/native/NativeAotSupported.props"
[ -f "$props" ] || { echo "missing $props" >&2; exit 2; }

if grep -nE "'\\\$\(TargetOS\)' != 'openharmony'|'\\\$\(TargetsOpenHarmony\)' != 'true'|TargetRid\.StartsWith\('openharmony'\)|PortableTargetRid\.StartsWith\('openharmony'\)|RuntimeIdentifier\.StartsWith\('openharmony'\)" "$props"; then
  echo "ERROR: $props still rejects OpenHarmony" >&2
  fail=1
fi

patterns='NativeAotSupported[[:space:]]*=[[:space:]]*false|-p:NativeAotSupported=false|<NativeAotSupported>[[:space:]]*false[[:space:]]*</NativeAotSupported>|NativeAotSupported[[:space:]]*==[[:space:]]*"false"'
if git grep -nE "$patterns" -- \
    ':!docs/**' ':!documentation/**' ':!**/*.md' ':!AGENTS.md' ':!**/*.txt' 2>/dev/null \
    | grep -vE '(^|/)(check-nativeaot-gate-removal\.sh|ohos-nativeaot-gate-guard\.yml):'; then
  echo "ERROR: OpenHarmony-specific NativeAotSupported=false remains in source/build files" >&2
  fail=1
fi

if [ -f eng/Subsets.props ] && grep -nE "TargetsOpenHarmony.*!=.*true" eng/Subsets.props; then
  echo "ERROR: eng/Subsets.props still excludes OpenHarmony from a NativeAOT build path" >&2
  fail=1
fi

if [ "$fail" -eq 0 ]; then
  echo "OpenHarmony NativeAOT gate policy OK: $props allows OpenHarmony and no NativeAotSupported=false overrides remain"
fi
exit "$fail"

#!/bin/sh
# Watch for the official .NET 11.0.2 release.
#
# Exit codes (same contract as ohos-workload/scripts/rc2-official-watch.sh):
#   0  -> 11.0.2 is not released yet: nothing to do
#   10 -> 11.0.2 is released (metadata latest-release >= 11.0.2 or v11.0.2 tag)
#   1  -> every poll source failed; the result is unknown
#
# The scheduled workflow deliberately fails on exit 10 so the GitHub
# notification is the prompt to run the post-release batch.
set -u

TARGET="11.0.2"
META="https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/11.0/releases.json"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

latest=""
meta_ok=0
if curl -fsSL --retry 2 --connect-timeout 20 --max-time 60 "$META" -o "$TMP"; then
    latest="$(python3 - "$TMP" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1])).get("latest-release", ""))
except Exception:
    print("")
PY
)"
    [ -n "$latest" ] && meta_ok=1
fi

tag_ok=0
tag_hit=0
for repo in dotnet/runtime dotnet/aspnetcore; do
    if out="$(timeout 30 git ls-remote --tags "https://github.com/$repo.git" "refs/tags/v$TARGET" 2>/dev/null)"; then
        tag_ok=1
        [ -n "$out" ] && tag_hit=1
    fi
done

if [ "$meta_ok" = 0 ] && [ "$tag_ok" = 0 ]; then
    echo "11.0.2 watch: every poll source failed (metadata and tags)"
    exit 1
fi

hit=0
[ "$tag_hit" = 1 ] && hit=1
if [ "$meta_ok" = 1 ] && python3 - "$latest" "$TARGET" <<'PY'
import sys
def key(v):
    try:
        return tuple(int(x) for x in v.split(".")[:3])
    except Exception:
        return (0, 0, 0)
sys.exit(0 if key(sys.argv[1]) >= key(sys.argv[2]) else 1)
PY
then
    hit=1
fi

echo "11.0.2 watch: latest-release='${latest:-unknown}' tag=$([ "$tag_hit" = 1 ] && echo present || echo absent)"
if [ "$hit" = 1 ]; then
    cat <<'EOF'

11.0.2 is released. Run the post-release batch:

1. Update sdk/eng/ohos-install/versions.env:
   - BOOTSTRAP_SDK_VERSION=<official 11.0.2 SDK>
   - BOOTSTRAP_RUNTIME_VERSION=<official 11.0.2 runtime>
   - RT_VERSION=11.0.2, WORKLOAD_RUNTIME_VERSION=11.0.2
   - refresh the host/ref pack SHA pins if the release changed them
2. Dispatch sdk-ohos ohos-full-build:
   runtime_ref=release/ohos-11.0.2, aspnetcore_ref=release/ohos-11.0.2,
   sdk_ref=prep/11.0.2, skip_sdk=false, upload_release=true
3. Verify runtime-ohos/aspnetcore-ohos releases v11.0.2-openharmony contain the
   Microsoft.NETCore.App.Runtime/Microsoft.AspNetCore.App.Runtime
   openharmony-arm64 11.0.2 nupkgs.
4. Dispatch ohos-workload-bundle (1.0.7 / Sdk 1.0.4 / runtime 11.0.2) and
   mirror the bundle to sdk-ohos release workload-1.0.7.
5. Update WORKLOAD_BUNDLE_VERSION/SHA256 and run the hello-web JIT/AOT matrix.
EOF
    exit 10
fi

exit 0

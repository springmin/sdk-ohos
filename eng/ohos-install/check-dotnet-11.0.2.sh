#!/bin/sh
# Watch for the official .NET 11.0.2 release.
#
# Exit codes (same contract as ohos-workload/scripts/rc2-official-watch.sh):
#   0  -> 11.0.2 is not released yet: nothing to do
#   10 -> 11.0.2 is released AND Microsoft.NETCore.App.Ref 11.0.2 is published
#           (nuget.org stable feed or the dnceng build feed): ready to build
#   11 -> 11.0.2 is released, but Microsoft.NETCore.App.Ref 11.0.2 is not
#           published yet; a full build would fail in the ILLink/ref stage
#   1  -> every poll source failed; the result is unknown
#
# The scheduled workflow deliberately fails on exit 10 so the GitHub
# notification is the prompt to run the post-release batch.
set -u

TARGET="11.0.2"
META="https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/11.0/releases.json"
TMP="$(mktemp)"
REFTMP="$(mktemp)"
SDKTMP="$(mktemp)"
trap 'rm -f "$TMP" "$REFTMP" "$SDKTMP"' EXIT
SDK_PROPS="https://raw.githubusercontent.com/dotnet/sdk/release/11.0.1xx/eng/Versions.props"
# Stable packs land on nuget.org; the dnceng dotnet11 feed carries
# build-specific versions and may also carry the stable one after release.
REF_INDEXES="https://api.nuget.org/v3-flatcontainer/microsoft.netcore.app.ref/index.json
https://pkgs.dev.azure.com/dnceng/public/_packaging/dotnet11/nuget/v3/flat2/microsoft.netcore.app.ref/index.json"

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

ref_ok=0
ref_hit=0
for ref_index in $REF_INDEXES; do
    if curl -fsSL -L --retry 2 --connect-timeout 20 --max-time 60 "$ref_index" -o "$REFTMP"; then
        ref_ok=1
        if python3 - "$REFTMP" "$TARGET" <<'REFCHECK'
import json, sys
try:
    versions = json.load(open(sys.argv[1])).get("versions", [])
except Exception:
    sys.exit(1)
sys.exit(0 if sys.argv[2] in versions else 1)
REFCHECK
        then
            ref_hit=1
            break
        fi
    fi
done

# Upstream ships 11.0.2 as SDK 11.0.102: release/11.0.1xx bumps
# VersionSDKMinorPatch to 2. A patch < 2 means the SDK sources are not ready.
sdk_patch=""
if curl -fsSL --retry 2 --connect-timeout 20 --max-time 60 "$SDK_PROPS" -o "$SDKTMP"; then
    sdk_patch="$(sed -n 's/.*<VersionSDKMinorPatch>\([^<]*\)<\/VersionSDKMinorPatch>.*/\1/p' "$SDKTMP" | head -1)"
fi
sdk_ready=0
case "$sdk_patch" in
    2|3|4|5|6|7|8|9|1[0-9]) sdk_ready=1 ;;
    *) sdk_ready=0 ;;
esac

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

ref_state=unknown
if [ "$ref_ok" = 1 ]; then
    if [ "$ref_hit" = 1 ]; then ref_state=present; else ref_state=absent; fi
fi

echo "11.0.2 watch: latest-release='${latest:-unknown}' tag=$([ "$tag_hit" = 1 ] && echo present || echo absent) ref-pack=$ref_state sdk-source=11.0.1xx(patch=${sdk_patch:-unknown})"
if [ "$hit" = 1 ] && [ "$ref_hit" != 1 ]; then
    cat <<'EOF'

11.0.2 metadata is out, but Microsoft.NETCore.App.Ref 11.0.2 is not on
nuget.org or the dnceng dotnet11 feed yet. The full build seeds the Ref pack
and runs the in-tree ILLink tool against the 11.0.2 runtime, so it would fail
with "shared framework/tooling runtime missing" (MSB6006/exit 150) or NU1100.
Keep waiting; the next scheduled poll re-checks both feeds.
EOF
    exit 11
fi

if [ "$hit" = 1 ] && [ "$sdk_ready" != 1 ]; then
    cat <<'EOF'

11.0.2 metadata and the Ref pack are out, but dotnet/sdk release/11.0.1xx is
still at VersionSDKMinorPatch < 2. Upstream ships 11.0.2 as SDK 11.0.102, so
the 11.0.102 SDK sources are not ready yet; keep waiting for the patch bump
(and the 11.0.2 servicing commits on that branch).
EOF
    exit 11
fi

if [ "$hit" = 1 ]; then
    cat <<'EOF'

11.0.2 is released. Run the post-release batch:

1. Update sdk/eng/ohos-install/versions.env:
   - BOOTSTRAP_SDK_VERSION=<official 11.0.2 SDK>
   - BOOTSTRAP_RUNTIME_VERSION=<official 11.0.2 runtime>
   - RT_VERSION=11.0.2, WORKLOAD_RUNTIME_VERSION=11.0.2
   - refresh the host/ref pack SHA pins if the release changed them
2. Dispatch sdk-ohos ohos-full-build (validation first):
   runtime_ref=release/ohos-11.0.2, aspnetcore_ref=release/ohos-11.0.2,
   sdk_ref=prep/11.0.2, skip_sdk=true, upload_release=false
   For the release shape use sdk_ref=release/ohos-11.0.102 (the 11.0.1xx
   branch with the ported tooling), skip_sdk=false, upload_release=true and
   sdk_release_tag=v11.0.102-openharmony. prep/11.0.2 is the 12.0 tooling
   checkout and must not build the redist.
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

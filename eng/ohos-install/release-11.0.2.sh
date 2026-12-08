#!/bin/sh
# release-11.0.2.sh - post-release pin update + build dispatch helper.
#
# Default is a dry run: check the official 11.0.2 metadata and print the exact
# pin updates and workflow dispatches.
#
#   GH_TOKEN=... sh eng/ohos-install/release-11.0.2.sh [options]
#
#   --apply       rewrite BOOTSTRAP_SDK_VERSION/BOOTSTRAP_RUNTIME_VERSION in
#                 versions.env (backup first); review, commit and push prep/11.0.2
#   --dispatch    trigger ohos-full-build on prep/11.0.2 (requires GH_TOKEN)
#   --verify      check the v11.0.2-openharmony release assets in runtime/aspnetcore
#   --full        --apply + --dispatch
#   --validation  dispatch with skip_sdk=true and upload_release=false
#
# The script does not commit/push. The workflow checks out the pushed branch,
# so push the versions.env change before --dispatch.
set -eu

OWNER="${GH_OWNER:-springmin}"
TARGET="11.0.2"
META="https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/11.0/releases.json"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VERSIONS="$ROOT/eng/ohos-install/versions.env"
TOKEN="${GH_TOKEN:-}"
APPLY=0
DISPATCH=0
VERIFY=0
VALIDATION=0

for arg in "$@"; do
    case "$arg" in
        --apply) APPLY=1 ;;
        --dispatch) DISPATCH=1 ;;
        --verify) VERIFY=1 ;;
        --full) APPLY=1; DISPATCH=1 ;;
        --validation) VALIDATION=1; DISPATCH=1 ;;
        -h|--help)
            sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

api() { # <method> <path> [body]
    method="$1"; path="$2"; body="${3:-}"
    if [ -n "$TOKEN" ]; then
        if [ -n "$body" ]; then
            curl -sS -X "$method" -H "Authorization: Bearer $TOKEN" \
                -H 'Accept: application/vnd.github+json' \
                -H 'X-GitHub-Api-Version: 2022-11-28' \
                -d "$body" "https://api.github.com$path"
        else
            curl -sS -X "$method" -H "Authorization: Bearer $TOKEN" \
                -H 'Accept: application/vnd.github+json' \
                -H 'X-GitHub-Api-Version: 2022-11-28' "https://api.github.com$path"
        fi
    else
        if [ -n "$body" ]; then
            curl -sS -X "$method" -H 'Accept: application/vnd.github+json' \
                -d "$body" "https://api.github.com$path"
        else
            curl -sS -X "$method" -H 'Accept: application/vnd.github+json' "https://api.github.com$path"
        fi
    fi
}

TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
curl -fsSL --retry 2 --connect-timeout 20 --max-time 60 "$META" -o "$TMP" \
    || { echo "ERROR: cannot fetch $META" >&2; exit 1; }
read -r LATEST LATEST_SDK LATEST_RUNTIME <<EOF
$(python3 - "$TMP" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
print(d.get("latest-release", ""), d.get("latest-sdk", ""), d.get("latest-runtime", ""))
PY
)
EOF

echo "official latest-release: ${LATEST:-unknown} (sdk ${LATEST_SDK:-unknown}, runtime ${LATEST_RUNTIME:-unknown})"
if ! python3 - "$LATEST" "$TARGET" <<'PY'
import sys
def key(v):
    try:
        return tuple(int(x) for x in v.split(".")[:3])
    except Exception:
        return (0, 0, 0)
sys.exit(0 if key(sys.argv[1]) >= key(sys.argv[2]) else 1)
PY
then
    echo "11.0.2 is not released yet; nothing to update."
    exit 0
fi

if [ -z "$LATEST_SDK" ] || [ -z "$LATEST_RUNTIME" ]; then
    echo "ERROR: metadata has no latest-sdk/latest-runtime" >&2
    exit 1
fi

echo
echo "current versions.env pins:"
grep -E '^: "\$\{(RT_VERSION|WORKLOAD_RUNTIME_VERSION|BOOTSTRAP_SDK_VERSION|BOOTSTRAP_RUNTIME_VERSION|HOST_PACK_DNCENG_DOTNET11_VERSION|REFERENCE_RUNTIME_PACK_VERSION):=' "$VERSIONS" || true
echo
echo "proposed bootstrap pins:"
echo "  BOOTSTRAP_SDK_VERSION=$LATEST_SDK"
echo "  BOOTSTRAP_RUNTIME_VERSION=$LATEST_RUNTIME"
echo "  RT_VERSION=$TARGET (already expected)"
echo "  WORKLOAD_RUNTIME_VERSION=$TARGET (already expected)"
echo

if [ "$APPLY" = 1 ]; then
    cp -f "$VERSIONS" "$VERSIONS.bak.11.0.2"
    python3 - "$VERSIONS" "$LATEST_SDK" "$LATEST_RUNTIME" "$TARGET" <<'PY'
import re, sys
path, sdk, runtime, target = sys.argv[1:5]
text = open(path).read()
def set_default(name, value):
    global text
    text, n = re.subn(rf'(: "\$\{{{name}:=[^}}]*\}}")', rf': "${{{name}:={value}}}"', text, count=1)
    if n != 1:
        raise SystemExit(f"pin not found: {name}")
set_default("RT_VERSION", target)
set_default("WORKLOAD_RUNTIME_VERSION", target)
set_default("BOOTSTRAP_SDK_VERSION", sdk)
set_default("BOOTSTRAP_RUNTIME_VERSION", runtime)
open(path, "w").write(text)
print(f"updated {path}")
PY
    echo "backup: $VERSIONS.bak.11.0.2"
    echo
    echo "Review and push before dispatching:"
    echo "  git -C $ROOT add eng/ohos-install/versions.env"
    echo "  git -C $ROOT commit -m 'versions: refresh the 11.0.2 bootstrap pins'"
    echo "  git -C $ROOT push origin prep/11.0.2"
    echo
    echo "Still manual: refresh the host/ref pack versions and SHA pins"
    echo "(HOST_PACK_DNCENG_DOTNET11_VERSION, HOST_PACK_BRANCH_VERSION,"
    echo " REFERENCE_RUNTIME_PACK_VERSION, dnceng_pkg_sha256/dnceng_ref_pack_sha256"
    echo " and HOST_PACK_*_SHA256 from the official SHA256SUMS."
    echo
fi

if [ "$DISPATCH" = 1 ]; then
    [ -n "$TOKEN" ] || { echo "ERROR: --dispatch requires GH_TOKEN" >&2; exit 1; }
    BUILDID="${BUILDID:-$(date -u +%Y%m%d).1}"
    if [ "$VALIDATION" = 1 ]; then
        SKIP_SDK=true
        UPLOAD_RELEASE=false
    else
        SKIP_SDK=false
        UPLOAD_RELEASE=true
        echo "NOTE: upload_release=true uses the OHOS_RELEASE_TOKEN repository secret."
    fi
    BODY="$(python3 - "$BUILDID" "$SKIP_SDK" "$UPLOAD_RELEASE" <<'PY'
import json, sys
buildid, skip_sdk, upload = sys.argv[1:4]
print(json.dumps({
    "ref": "prep/11.0.2",
    "inputs": {
        "runtime_ref": "release/ohos-11.0.2",
        "aspnetcore_ref": "release/ohos-11.0.2",
        "sdk_ref": "prep/11.0.2",
        "buildid": buildid,
        "rid": "openharmony-arm64",
        "skip_sdk": skip_sdk,
        "upload_release": upload,
    },
}))
PY
)"
    echo "dispatching ohos-full-build (buildid=$BUILDID skip_sdk=$SKIP_SDK upload_release=$UPLOAD_RELEASE)"
    code="$(curl -sS -o /tmp/release-11.0.2-dispatch.out -w '%{http_code}' -X POST \
        -H "Authorization: Bearer $TOKEN" \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        -d "$BODY" \
        "https://api.github.com/repos/$OWNER/sdk-ohos/actions/workflows/ohos-full-build.yml/dispatches")"
    echo "dispatch http=$code"
    [ "$code" = 204 ] || { cat /tmp/release-11.0.2-dispatch.out; exit 1; }
    sleep 3
    api GET "/repos/$OWNER/sdk-ohos/actions/workflows/ohos-full-build.yml/runs?event=workflow_dispatch&per_page=1" \
        | python3 -c "import json,sys; d=json.load(sys.stdin); r=(d.get('workflow_runs') or [{}])[0]; print('run:', r.get('id'), r.get('html_url'))"
    echo
fi

if [ "$VERIFY" = 1 ]; then
    echo "checking v$TARGET-openharmony release assets"
    for repo in runtime-ohos aspnetcore-ohos; do
        echo "== $repo =="
        api GET "/repos/$OWNER/$repo/releases/tags/v$TARGET-openharmony" \
            | python3 - "$repo" "$TARGET" <<'PY'
import json, sys
repo, target = sys.argv[1:3]
try:
    d = json.load(sys.stdin)
except Exception:
    print("  no v%s-openharmony release" % target)
    raise SystemExit(0)
names = [a.get("name", "") for a in d.get("assets", [])]
need = ("Microsoft.NETCore.App.Runtime.openharmony-arm64" if repo == "runtime-ohos"
        else "Microsoft.AspNetCore.App.Runtime.openharmony-arm64")
match = [n for n in names if n.startswith(need) and target in n and "symbols" not in n]
print("  tag:", d.get("tag_name"), "assets:", len(names))
print("  expected nupkg:", match[0] if match else "MISSING")
PY
    done
fi

cat <<EOF

Post-build next steps:
1. Verify the v$TARGET-openharmony releases (--verify) contain the two runtime packs.
2. Dispatch ohos-workload-bundle on ohos-workload prep/11.0.2:
   workload_version=1.0.7, sdk_pack_version=1.0.4, old_sdk_pack=1.0.3,
   internal_pack_version=1.0.0, runtime_version=$TARGET, release_tag=''
3. Mirror the bundle to the sdk-ohos release workload-1.0.7 and update
   WORKLOAD_BUNDLE_VERSION/WORKLOAD_BUNDLE_SHA256.
4. Run the hello-web JIT/AOT device gate (includes /exec for pal_process).
EOF

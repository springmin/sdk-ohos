#!/bin/sh
# release-11.0.1.sh - post-release pin update + build dispatch helper.
#
# Default is a dry run: check the official 11.0.1 metadata and print the exact
# pin updates and workflow dispatches.
#
#   GH_TOKEN=... sh eng/ohos-install/release-11.0.1.sh [options]
#
#   --apply       rewrite BOOTSTRAP_SDK_VERSION/BOOTSTRAP_RUNTIME_VERSION in
#                 versions.env (backup first); review, commit and push release/ohos-11.0.101
#   --dispatch    trigger ohos-full-build (release shape uses SDK 11.0.101;
#                 requires GH_TOKEN)
#   --verify      check the runtime/aspnetcore and SDK 11.0.101 release assets
#   --full        --apply + --dispatch
#   --validation  dispatch with sdk_ref=release/ohos-11.0.101, skip_sdk=true and
#                 upload_release=false (pack validation only)
#   --print-dispatch  print the dispatch payload and exit (no token needed)
#   --finalize-sdk    after the SDK release: bump SDK_RELEASE_TAG/SDK_VERSION
#   --preflight   read-only readiness check (pins, tags, reference pack,
#                 release secret); runnable before the official release
#
# The script does not commit/push. The workflow checks out the pushed branch,
# so push the versions.env change before --dispatch.
set -eu

OWNER="${GH_OWNER:-springmin}"
TARGET="11.0.1"
META="https://dotnetcli.blob.core.windows.net/dotnet/release-metadata/11.0/releases.json"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
VERSIONS="$ROOT/eng/ohos-install/versions.env"
TOKEN="${GH_TOKEN:-}"
APPLY=0
DISPATCH=0
VERIFY=0
VALIDATION=0
PREFLIGHT=0
FINALIZE_SDK=0
PRINT_DISPATCH=0
SDK_TAG="${SDK_RELEASE_TAG_11_0_1:-v11.0.101-openharmony}"
# The upstream SDK patch digit is encoded in the tag: v11.0.101-openharmony
# (optionally -rN) is SDK 11.0.101. Derive it instead of hardcoding so an
# upstream bump to 11.0.103 fails the preflight instead of publishing 102.
SDK_TAG_VERSION="$(printf '%s' "${SDK_TAG#v}" | sed 's/-openharmony.*//')"
[ -n "$SDK_TAG_VERSION" ] || { echo "ERROR: cannot derive the SDK version from SDK_TAG=$SDK_TAG" >&2; exit 2; }
SDK_REF="${SDK_REF:-}"
AOT_MIRROR="${AOT_MIRROR:-}"

for arg in "$@"; do
    case "$arg" in
        --apply) APPLY=1 ;;
        --dispatch) DISPATCH=1 ;;
        --verify) VERIFY=1 ;;
        --full) APPLY=1; DISPATCH=1 ;;
        --validation) VALIDATION=1; DISPATCH=1 ;;
        --print-dispatch) PRINT_DISPATCH=1; DISPATCH=1 ;;
        --finalize-sdk) FINALIZE_SDK=1 ;;
        --preflight) PREFLIGHT=1 ;;
        -h|--help)
            sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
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


make_payload() { # JSON on stdout; sets PAYLOAD_* for the caller
    BUILDID="${BUILDID:-$(date -u +%Y%m%d).1}"
    if [ "$VALIDATION" = 1 ]; then
        PAYLOAD_SKIP=true
        PAYLOAD_UPLOAD=false
        PAYLOAD_SDK_REF="${SDK_REF:-release/ohos-11.0.101}"
        PAYLOAD_AOT="${AOT_MIRROR:-false}"
    else
        PAYLOAD_SKIP=false
        PAYLOAD_UPLOAD=true
        PAYLOAD_SDK_REF="${SDK_REF:-release/ohos-11.0.101}"
        PAYLOAD_AOT="${AOT_MIRROR:-true}"
    fi
    python3 - "$BUILDID" "$PAYLOAD_SKIP" "$PAYLOAD_UPLOAD" "$PAYLOAD_SDK_REF" "$SDK_TAG" "$PAYLOAD_AOT" "$VALIDATION" <<'PY'
import json, sys
buildid, skip_sdk, upload, sdk_ref, sdk_tag, aot, validation = sys.argv[1:8]
inputs = {
    "runtime_ref": "release/ohos-11.0.1",
    "aspnetcore_ref": "release/ohos-11.0.1",
    "sdk_ref": sdk_ref,
    "buildid": buildid,
    "rid": "openharmony-arm64",
    "skip_sdk": skip_sdk == "true",
    "upload_release": upload == "true",
    "publish_aot_mirror": aot == "true",
}
if validation != "1":
    inputs["sdk_release_tag"] = sdk_tag
print(json.dumps({"ref": "prep/11.0.2", "inputs": inputs}))
PY
}

preflight() {
    fails=0
    pass() { echo "PASS: $*"; }
    warn() { echo "WARN: $*"; }
    fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

    echo "== versions.env pins =="
    rt="$(sed -n 's/.*RT_VERSION:=\([^}"]*\).*/\1/p' "$VERSIONS" | head -1)"
    wr="$(sed -n 's/.*WORKLOAD_RUNTIME_VERSION:=\([^}"]*\).*/\1/p' "$VERSIONS" | head -1)"
    sdk_tag="$(sed -n 's/.*SDK_RELEASE_TAG:=\([^}"]*\).*/\1/p' "$VERSIONS" | head -1)"
    refver="$(sed -n 's/.*REFERENCE_RUNTIME_PACK_VERSION:=\([^}"]*\).*/\1/p' "$VERSIONS" | head -1)"
    [ "$rt" = "$TARGET" ] && pass "RT_VERSION=$rt" || fail "RT_VERSION=$rt (want $TARGET)"
    [ "$wr" = "$TARGET" ] && pass "WORKLOAD_RUNTIME_VERSION=$wr" || fail "WORKLOAD_RUNTIME_VERSION=$wr (want $TARGET)"
    [ -n "$sdk_tag" ] && pass "SDK_RELEASE_TAG=$sdk_tag" || fail "SDK_RELEASE_TAG is empty"
    [ -n "$refver" ] && pass "REFERENCE_RUNTIME_PACK_VERSION=$refver" || fail "REFERENCE_RUNTIME_PACK_VERSION is empty"

    echo "== release tags (expected absent before the release) =="
    for repo in runtime-ohos aspnetcore-ohos; do
        out="$(timeout 30 git ls-remote --tags "https://github.com/$OWNER/$repo.git" \
            "refs/tags/v$TARGET-openharmony" 2>/dev/null || true)"
        if [ -n "$out" ]; then
            warn "$repo v$TARGET-openharmony already exists (a re-release will clobber it)"
        else
            pass "$repo v$TARGET-openharmony absent"
        fi
    done

    echo "== reference runtime pack (R2R-PGO) =="
    refasset="Microsoft.NETCore.App.Runtime.ohos-arm64.$refver-R2R-PGO.nupkg"
    for tag in "v$refver-openharmony" "v$refver-ohos"; do
        # Range GET: HEAD on release assets is unreliable through the CDN.
        code="$(curl -sSL -r 0-0 -o /dev/null -w '%{http_code}' --max-time 60 \
            "https://github.com/$OWNER/runtime-ohos/releases/download/$tag/$refasset" || true)"
        case "$code" in
            200|206) pass "$tag has $refasset" ;;
            404) warn "$tag does not have the R2R-PGO asset (fallback expected)" ;;
            *)   warn "$tag check returned http $code" ;;
        esac
    done

    echo "== upstream SDK patch (release/11.0.1xx) =="
    up_patch="$(curl -fsSL --retry 2 --connect-timeout 20 --max-time 60 \
        "https://raw.githubusercontent.com/dotnet/sdk/release/11.0.1xx/eng/Versions.props" 2>/dev/null \
        | sed -n 's/.*<VersionSDKMinorPatch>\([^<]*\)<\/VersionSDKMinorPatch>.*/\1/p' | head -1)"
    target_patch="${TARGET##*.}"
    if [ -n "$up_patch" ] && [ "$up_patch" -ge "$target_patch" ] 2>/dev/null; then
        expected_sdk="11.0.1$(printf '%02d' "$up_patch")"
        if [ "$SDK_TAG_VERSION" = "$expected_sdk" ]; then
            pass "upstream VersionSDKMinorPatch=$up_patch matches SDK $SDK_TAG_VERSION"
        else
            fail "upstream VersionSDKMinorPatch=$up_patch implies SDK $expected_sdk, but SDK_TAG=$SDK_TAG (SDK $SDK_TAG_VERSION); create release/ohos-$expected_sdk and pass sdk_release_tag=v$expected_sdk-openharmony"
        fi
        if [ "$VALIDATION" != 1 ] && [ "${SDK_REF:-release/ohos-$SDK_TAG_VERSION}" != "release/ohos-$expected_sdk" ]; then
            fail "SDK_REF=${SDK_REF:-release/ohos-$SDK_TAG_VERSION} does not match the upstream-paired branch release/ohos-$expected_sdk"
        fi
    else
        warn "upstream SDK patch is ${up_patch:-unknown}; the 11.0.1 pairing is not final yet"
    fi

    echo "== release permissions =="
    if [ -n "$TOKEN" ]; then
        if api GET "/repos/$OWNER/sdk-ohos/actions/secrets" \
            | python3 -c 'import json,sys; sys.exit(0 if "OHOS_RELEASE_TOKEN" in [s["name"] for s in json.load(sys.stdin).get("secrets",[])] else 1)'
        then
            pass "OHOS_RELEASE_TOKEN secret present on sdk-ohos"
        else
            fail "OHOS_RELEASE_TOKEN secret missing on sdk-ohos"
        fi
        if api GET "/repos/$OWNER/sdk-ohos/releases/tags/$sdk_tag" \
            | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if any(a.get("name","").startswith("dotnet-sdk-") for a in d.get("assets",[])) else 1)'
        then
            pass "$sdk_tag has a dotnet-sdk-* asset"
        else
            fail "$sdk_tag has no dotnet-sdk-* asset"
        fi
    else
        warn "GH_TOKEN not set; skipping the secret and SDK-release checks"
    fi

    echo
    if [ "$fails" -gt 0 ]; then
        echo "preflight: $fails failure(s)"
        return 1
    fi
    echo "preflight: OK"
    return 0
}

if [ "$PREFLIGHT" = 1 ]; then
    preflight
    exit $?
fi

if [ "$PRINT_DISPATCH" = 1 ]; then
    make_payload
    exit 0
fi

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
    if [ "$FINALIZE_SDK" = 1 ] || [ "$VERIFY" = 1 ]; then
        echo "official 11.0.1 metadata is not out yet; checking the requested releases only."
    else
        echo "11.0.1 is not released yet; nothing to update."
        exit 0
    fi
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
    cp -f "$VERSIONS" "$VERSIONS.bak.11.0.1"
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
    echo "backup: $VERSIONS.bak.11.0.1"
    echo
    echo "Review and push before dispatching:"
    echo "  git -C $ROOT add eng/ohos-install/versions.env"
    echo "  git -C $ROOT commit -m 'versions: refresh the 11.0.1 bootstrap pins'"
    echo "  git -C $ROOT push origin release/ohos-11.0.101"
    echo
    echo "Still manual: refresh the host/ref pack versions and SHA pins"
    echo "(HOST_PACK_DNCENG_DOTNET11_VERSION, HOST_PACK_BRANCH_VERSION,"
    echo " REFERENCE_RUNTIME_PACK_VERSION, dnceng_pkg_sha256/dnceng_ref_pack_sha256"
    echo " and HOST_PACK_*_SHA256 from the official SHA256SUMS."
    echo
fi

if [ "$DISPATCH" = 1 ]; then
    # make_payload sets PAYLOAD_* for the caller; a command substitution would
    # run it in a subshell and lose them. Capture the JSON via a file instead.
    PAYLOAD_FILE="$(mktemp)"
    make_payload > "$PAYLOAD_FILE"
    BODY="$(cat "$PAYLOAD_FILE")"
    rm -f "$PAYLOAD_FILE"
    SKIP_SDK="$PAYLOAD_SKIP"
    UPLOAD_RELEASE="$PAYLOAD_UPLOAD"
    if [ "$VALIDATION" != 1 ]; then
        echo "NOTE: upload_release=true uses the OHOS_RELEASE_TOKEN repository secret."
    fi
    [ -n "$TOKEN" ] || { echo "ERROR: --dispatch requires GH_TOKEN" >&2; exit 1; }
    echo "dispatching ohos-full-build (buildid=$BUILDID sdk_ref=$PAYLOAD_SDK_REF skip_sdk=$SKIP_SDK upload_release=$UPLOAD_RELEASE aot_mirror=$PAYLOAD_AOT)"
    code="$(curl -sS -o /tmp/release-11.0.1-dispatch.out -w '%{http_code}' -X POST \
        -H "Authorization: Bearer $TOKEN" \
        -H 'Accept: application/vnd.github+json' \
        -H 'X-GitHub-Api-Version: 2022-11-28' \
        -d "$BODY" \
        "https://api.github.com/repos/$OWNER/sdk-ohos/actions/workflows/ohos-full-build.yml/dispatches")"
    echo "dispatch http=$code"
    [ "$code" = 204 ] || { cat /tmp/release-11.0.1-dispatch.out; exit 1; }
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
            | python3 -c '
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
' "$repo" "$TARGET"
    done
    echo "== sdk-ohos ($SDK_TAG) =="
    api GET "/repos/$OWNER/sdk-ohos/releases/tags/$SDK_TAG" \
        | python3 -c '
import json, sys
tag = sys.argv[1]
try:
    d = json.load(sys.stdin)
except Exception:
    print("  no %s release" % tag)
    raise SystemExit(0)
names = [a.get("name", "") for a in d.get("assets", [])]
want = f"dotnet-sdk-{sys.argv[2]}-openharmony-arm64.tar.gz"
print("  tag:", d.get("tag_name"), "assets:", len(names))
print("  expected sdk tarball:", want if want in names else "MISSING")
' "$SDK_TAG" "$SDK_TAG_VERSION"
fi

if [ "$FINALIZE_SDK" = 1 ]; then
    echo "checking sdk-ohos release $SDK_TAG"
    if ! api GET "/repos/$OWNER/sdk-ohos/releases/tags/$SDK_TAG" \
        | python3 -c '
import json, sys
tag, sdk_version = sys.argv[1:3]
try:
    d = json.load(sys.stdin)
except Exception:
    print("  no %s release" % tag)
    raise SystemExit(1)
names = [a.get("name", "") for a in d.get("assets", [])]
want = f"dotnet-sdk-{sdk_version}-openharmony-arm64.tar.gz"
if want not in names:
    print("  %s is missing %s" % (tag, want))
    raise SystemExit(1)
print("  %s has %s" % (tag, want))
' "$SDK_TAG" "$SDK_TAG_VERSION"
    then
        echo "SDK release not ready; nothing to finalize." >&2
        exit 1
    fi
    python3 - "$VERSIONS" "$SDK_TAG" "$SDK_TAG_VERSION" <<'PY'
import re, sys
path, tag, sdk_version = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
def set_default(name, value):
    global text
    text, n = re.subn(rf'(: "\$\{{{name}:=[^}}]*\}}")', rf': "${{{name}:={value}}}"', text, count=1)
    if n != 1:
        raise SystemExit(f"pin not found: {name}")
set_default("SDK_RELEASE_TAG", tag)
set_default("SDK_VERSION", sdk_version)
open(path, "w", encoding="utf-8").write(text)
print("updated", path)
PY
    echo "next: run eng/ohos-install/refresh-release-anchors.sh on this branch,"
    echo "      update SDK_TARBALL_SHA256, then commit and push."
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
5. After the SDK release: --finalize-sdk, then refresh-release-anchors.sh and
   commit SDK_TARBALL_SHA256.
6. After aot-packs-11.0.1 is published: update-aot-pins-11.0.1.sh.
EOF

#!/bin/sh
# update-aot-pins-11.0.2.sh - refresh the 11.0.2 AOT mirror pins in versions.env.
#
# Usage:
#   sh eng/ohos-install/update-aot-pins-11.0.2.sh [<release-tag>]
#
#   <release-tag>  default: aot-packs-11.0.2
#
# Env:
#   VERSIONS_ENV=<path>     versions.env to edit (default: repo file; tests only)
#   AOT_SHA256SUMS=<path>   local SHA256SUMS instead of downloading (tests/offline)
#   GH_USER                 fork owner (default: versions.env)
#
# Discovers the exact Microsoft.NET.ILLink.Tasks.11.0.2* asset from the
# release, adds it to the 11.0.2 asset list, writes/updates the four
# aot_pack_sha256 pins, and sets AOT_PACKS_VERSION=11.0.2. Run it after the
# aot-packs-11.0.2 mirror is published, then review and commit versions.env.
set -eu

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

W="$(cd "$(dirname "$0")/../.." && pwd)"
. "$W/eng/ohos-install/versions.env"

TAG="${1:-aot-packs-11.0.2}"
VERSIONS_ENV="${VERSIONS_ENV:-$W/eng/ohos-install/versions.env}"
[ -f "$VERSIONS_ENV" ] || die "versions.env not found: $VERSIONS_ENV"

if [ -n "${AOT_SHA256SUMS:-}" ]; then
    SUMS="$AOT_SHA256SUMS"
else
    TMP="$(mktemp -d "${TMPDIR:-/tmp}/aot-pins-11.0.2.XXXXXX")"
    trap 'rm -rf "$TMP"' 0
    gh release download "$TAG" --repo "${GH_USER}/sdk-ohos" \
        --pattern SHA256SUMS --dir "$TMP" --clobber >/dev/null 2>&1 \
        || die "cannot download SHA256SUMS for $TAG"
    SUMS="$TMP/SHA256SUMS"
fi
[ -f "$SUMS" ] || die "SHA256SUMS not found: $SUMS"

ILLINK="$(awk '$2 ~ /^Microsoft\.NET\.ILLink\.Tasks\.11\.0\.2(\.|-)/ {print $2}' "$SUMS" | head -1)"
[ -n "$ILLINK" ] || die "no Microsoft.NET.ILLink.Tasks.11.0.2* asset in $SUMS"

ASSETS="Microsoft.DotNet.ILCompiler.11.0.2.nupkg
Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.11.0.2.nupkg
runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.11.0.2.nupkg
$ILLINK"

UPDATES=""
for asset in $ASSETS; do
    sha="$(awk -v n="$asset" '$2 == n {print $1; exit}' "$SUMS")"
    [ -n "$sha" ] || die "missing $asset in $SUMS"
    [ "${#sha}" = 64 ] || die "bad sha256 for $asset: $sha"
    UPDATES="$UPDATES$asset $sha
"
done

python3 - "$VERSIONS_ENV" "$ILLINK" "$UPDATES" <<'PY'
import re
import sys

path, illink, updates = sys.argv[1:4]
text = open(path, encoding="utf-8").read()
changed = []

# 1) Add the discovered ILLink asset to the 11.0.2 aot_packs_assets block.
last_line = '                "runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.$1.nupkg" ;;'
block_re = re.compile(r'        11\.0\.2\)\n(?:.*\n)*?' + re.escape(last_line))
block = block_re.search(text)
if not block:
    raise SystemExit("11.0.2 aot_packs_assets block not found")
if illink not in block.group(0):
    new_block = block.group(0).replace(
        last_line,
        '                "runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.$1.nupkg" \\\n'
        f'                "{illink}" ;;')
    text = text[:block.start()] + new_block + text[block.end():]
    changed.append(("aot_packs_assets", "", illink))

# 2) Add or update the aot_pack_sha256 entries for the four assets.
func = text.index("aot_pack_sha256() {")
fallback = text.index('        *) printf \'%s\' "" ;;', func)
for line in updates.splitlines():
    if not line.strip():
        continue
    asset, sha = line.split()
    pattern = re.compile(r'^(\s*"' + re.escape(asset) +
                         r'"\)\s+printf \'%s\' ")([0-9a-f]{64})(" ;;)$', re.M)
    match = pattern.search(text, func, fallback)
    if match:
        old = match.group(2)
        text = text[:match.start(2)] + sha + text[match.end(2):]
        changed.append((asset, old, sha))
    else:
        entry = f'        "{asset}") printf \'%s\' "{sha}" ;;\n'
        text = text[:fallback] + entry + text[fallback:]
        fallback += len(entry)
        changed.append((asset, "", sha))

# 3) Default the AOT line to 11.0.2.
text, n = re.subn(r'(: "\$\{AOT_PACKS_VERSION:=)11\.0\.0(\}")',
                  r'\g<1>11.0.2\g<2>', text, count=1)
if n != 1:
    raise SystemExit("AOT_PACKS_VERSION default line not found")
changed.append(("AOT_PACKS_VERSION", "11.0.0", "11.0.2"))

with open(path, "w", encoding="utf-8") as stream:
    stream.write(text)
for asset, old, new in changed:
    if old:
        print(f"  * {asset}: {old[:12]}... -> {new[:12]}...")
    else:
        print(f"  + {asset} -> {new[:12]}...")
PY

echo "updated $VERSIONS_ENV from $TAG (11.0.2)"

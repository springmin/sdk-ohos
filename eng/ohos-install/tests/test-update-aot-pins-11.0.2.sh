#!/bin/sh
# Offline contract test for update-aot-pins-11.0.2.sh.
set -eu

W="$(cd "$(dirname "$0")/../../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/aot-pins-11.0.2-test.XXXXXX")"
trap 'rm -rf "$TMP"' 0

cp "$W/eng/ohos-install/versions.env" "$TMP/versions.env"

SHA_A="1111111111111111111111111111111111111111111111111111111111111111"
SHA_B="2222222222222222222222222222222222222222222222222222222222222222"
SHA_C="3333333333333333333333333333333333333333333333333333333333333333"
SHA_D="4444444444444444444444444444444444444444444444444444444444444444"
ILLINK="Microsoft.NET.ILLink.Tasks.11.0.2-rtm.12345.1.nupkg"

cat > "$TMP/SHA256SUMS" <<EOF
$SHA_A  Microsoft.DotNet.ILCompiler.11.0.2.nupkg
$SHA_B  Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.11.0.2.nupkg
$SHA_C  runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler.11.0.2.nupkg
$SHA_D  $ILLINK
EOF

VERSIONS_ENV="$TMP/versions.env" AOT_SHA256SUMS="$TMP/SHA256SUMS" \
    sh "$W/eng/ohos-install/update-aot-pins-11.0.2.sh" > "$TMP/out.log"

grep -q ': "${AOT_PACKS_VERSION:=11.0.2}"' "$TMP/versions.env" \
    || { echo "FAIL: AOT_PACKS_VERSION not bumped" >&2; cat "$TMP/out.log" >&2; exit 1; }

. "$TMP/versions.env"
case " $(aot_packs_assets 11.0.2) " in
    *" $ILLINK "*) ;;
    *) echo "FAIL: ILLink asset not added to aot_packs_assets" >&2; exit 1 ;;
esac

[ "$(aot_pack_sha256 "$ILLINK")" = "$SHA_D" ] \
    || { echo "FAIL: ILLink SHA pin not written" >&2; exit 1; }
[ "$(aot_pack_sha256 Microsoft.DotNet.ILCompiler.11.0.2.nupkg)" = "$SHA_A" ] \
    || { echo "FAIL: ILCompiler SHA pin not written" >&2; exit 1; }

echo "update-aot-pins-11.0.2: OK"

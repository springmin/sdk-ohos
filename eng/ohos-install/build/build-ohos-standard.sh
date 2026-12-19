#!/usr/bin/env bash
# ============================================================================
# build-ohos-standard.sh — standard OpenHarmony product build for .NET 12+.
#
# Consumes the standard runtime build outputs produced by the runtime
# repository's documented `--bootstrap` flow and hands them to the standard
# aspnetcore shared-framework build and SDK redist packaging. This replaces the
# historical build-ohos-all.sh stages 1-3 for future version lines: no
# ILCompiler/crossgen2/runtime pack is manually re-assembled here.
#
# Pipeline:
#   runtime standard feed ──▶ aspnetcore App.Runtime ──▶ SDK redist (pack-sdk.sh)
#       (standard nupkgs + dotnet-runtime tarball; no fork repack scripts)
#
# Usage:
#   sh build-ohos-standard.sh --runtime-feed <dir> [options]
#
# Options:
#   --runtime-feed=<dir>       directory containing standard runtime packages and
#                              dotnet-runtime-<version>-<rid>.tar.gz (required)
#   --runtime-version=<ver>    runtime package version (default: derived from feed)
#   --aspnetcore-feed=<dir>    prebuilt standard aspnetcore pack directory; when
#                              omitted, aspnetcore is built from source
#   --aspnetcore-repo=<dir>    aspnetcore checkout (default: sibling request)
#   --sdk-repo=<dir>           sdk checkout (default: this sdk repo)
#   --work=<dir>               scratch/output root (default: ../.work-standard)
#   --log=<file>               build log (default: <work>/build.log)
#   --arch=<arm64>             target architecture (default: arm64)
#   --config=<Release>         configuration (default: Release)
#   --buildid=<YYYYMMDD.N>     OfficialBuildId (default: versions.env)
#   --workload-bundle=<file>   pinned workload bundle for ICU/asset staging
#   --asset-port=<port>        localhost asset server port (default: 8000)
#   --host-resolver-source-dir=<dir> cached official Windows runtime packs
#   --skip-sdk                 build runtime+aspnetcore outputs only
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_ENV="$SCRIPT_DIR/../versions.env"
if [ ! -f "$VERSIONS_ENV" ]; then
  echo "ERROR: missing $VERSIONS_ENV" >&2
  exit 1
fi
# shellcheck source=../versions.env
. "$VERSIONS_ENV"

ARCH="${ARCH:-arm64}"
RID="${RID:-openharmony-${ARCH}}"
CONFIG="${CONFIG:-Release}"
BUILDID="${BUILDID:-$DEFAULT_BUILDID}"
SDK_REPO="${SDK_REPO:-$(cd "$SCRIPT_DIR/../../.." && pwd)}"
SIBLING="$(dirname "$SDK_REPO")"
ASCORE_REPO="${ASCORE_REPO:-$SIBLING/aspnetcore-ohos}"
# Pack-sdk only needs RUNTIME_REPO for its .dotnet fallback; this standard
# pipeline does not consume a runtime source checkout, so default it to the SDK
# checkout and rely on the explicit DOTNET below.
RUNTIME_REPO="${RUNTIME_REPO:-$SDK_REPO}"
WORK="${WORK:-$SCRIPT_DIR/../.work-standard}"
LOG="${LOG:-$WORK/build.log}"
RUNTIME_FEED="${RUNTIME_FEED:-}"
RUNTIME_VERSION="${RUNTIME_VERSION:-}"
ASPNETCORE_FEED="${ASPNETCORE_FEED:-}"
WORKLOAD_BUNDLE="${WORKLOAD_BUNDLE:-}"
HOST_RESOLVER_SOURCE_DIR="${HOST_RESOLVER_SOURCE_DIR:-}"
ASSET_PORT="${ASSET_PORT:-8000}"
RUN_SDK=1

while [ $# -gt 0 ]; do
  case "$1" in
    --runtime-feed=*) RUNTIME_FEED="${1#*=}"; shift ;;
    --runtime-feed) RUNTIME_FEED="${2:-}"; shift 2 ;;
    --runtime-version=*) RUNTIME_VERSION="${1#*=}"; shift ;;
    --runtime-version) RUNTIME_VERSION="${2:-}"; shift 2 ;;
    --aspnetcore-feed=*) ASPNETCORE_FEED="${1#*=}"; shift ;;
    --aspnetcore-feed) ASPNETCORE_FEED="${2:-}"; shift 2 ;;
    --aspnetcore-repo=*) ASCORE_REPO="${1#*=}"; shift ;;
    --sdk-repo=*) SDK_REPO="${1#*=}"; shift ;;
    --work=*) WORK="${1#*=}"; shift ;;
    --log=*) LOG="${1#*=}"; shift ;;
    --arch=*) ARCH="${1#*=}"; RID="openharmony-$ARCH"; shift ;;
    --config=*) CONFIG="${1#*=}"; shift ;;
    --buildid=*) BUILDID="${1#*=}"; shift ;;
    --workload-bundle=*) WORKLOAD_BUNDLE="${1#*=}"; shift ;;
    --host-resolver-source-dir=*) HOST_RESOLVER_SOURCE_DIR="${1#*=}"; shift ;;
    --asset-port=*) ASSET_PORT="${1#*=}"; shift ;;
    --skip-sdk) RUN_SDK=0; shift ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

FEED="$WORK/feed"
ASSETS="$WORK/assets"
OUT="$WORK/output"
mkdir -p "$WORK" "$FEED" "$ASSETS" "$OUT"
: > "$LOG"

info() { printf '\n==> %s\n' "$*" | tee -a "$LOG"; }
die()  { printf 'ERROR: %s\n' "$*" | tee -a "$LOG" >&2; exit 1; }

[ -n "$RUNTIME_FEED" ] || die "--runtime-feed is required (standard runtime build outputs)"
[ -d "$RUNTIME_FEED" ] || die "runtime feed not found: $RUNTIME_FEED"
RUNTIME_FEED="$(cd "$RUNTIME_FEED" && pwd)"
SDK_REPO="$(cd "$SDK_REPO" && pwd)"
WORK="$(cd "$WORK" && pwd)"

if [ -z "$RUNTIME_VERSION" ]; then
  RUNTIME_VERSION="$(ls "$RUNTIME_FEED"/Microsoft.NETCore.App.Runtime."$RID".*.nupkg 2>/dev/null \
    | grep -v '\.symbols\.nupkg$' | head -1 \
    | sed "s|.*/Microsoft.NETCore.App.Runtime.$RID\.||; s|\.nupkg$||")"
fi
[ -n "$RUNTIME_VERSION" ] || die "cannot derive runtime version from $RUNTIME_FEED (pass --runtime-version)"
info "Standard build: arch=$ARCH rid=$RID config=$CONFIG runtime=$RUNTIME_VERSION"

# The standard runtime feed must contain the complete, properly named pack set.
required=(
  "Microsoft.NETCore.App.Runtime.$RID.$RUNTIME_VERSION.nupkg"
  "Microsoft.NETCore.App.Ref.$RUNTIME_VERSION.nupkg"
  "Microsoft.NETCore.App.Host.$RID.$RUNTIME_VERSION.nupkg"
  "Microsoft.DotNet.ILCompiler.$RUNTIME_VERSION.nupkg"
  "runtime.$RID.Microsoft.DotNet.ILCompiler.$RUNTIME_VERSION.nupkg"
  "runtime.linux-x64.Microsoft.DotNet.ILCompiler.$RUNTIME_VERSION.nupkg"
  "Microsoft.NETCore.App.Runtime.NativeAOT.$RID.$RUNTIME_VERSION.nupkg"
  "dotnet-runtime-$RUNTIME_VERSION-$RID.tar.gz"
)
for f in "${required[@]}"; do
  [ -f "$RUNTIME_FEED/$f" ] || die "standard runtime feed missing required artifact: $f"
done
info "validated standard runtime artifact set (${#required[@]} required files)"

# Stage feed + runtime tarball layout for the downstream standard builds.
find "$RUNTIME_FEED" -maxdepth 1 -name '*.nupkg' ! -name '*.symbols.nupkg' -exec cp -f {} "$FEED/" \;
cp -f "$RUNTIME_FEED/dotnet-runtime-$RUNTIME_VERSION-$RID.tar.gz" "$ASSETS/"
# The aspnetcore build script takes the runtime tarball from its --runtime-feed
# directory as well as the runtime pack; keep the standard layout in one feed.
cp -f "$RUNTIME_FEED/dotnet-runtime-$RUNTIME_VERSION-$RID.tar.gz" "$FEED/"
echo "$RUNTIME_VERSION" > "$WORK/rt-version.txt"

# pack-sdk's SDK restore fetches the runtime tarball through PublicBaseURL under
# the Microsoft.NETCore.Platforms dependency version, as well as the runtime
# version directory. Mirror both.
plat_ver="$(python3 - "$SDK_REPO/eng/Version.Details.xml" <<'PY'
import re, sys
try:
    s = open(sys.argv[1], encoding='utf-8').read()
except OSError:
    print(''); raise SystemExit
m = re.search(r'Name="Microsoft.NETCore.Platforms" Version="([^"]+)"', s)
print(m.group(1) if m else '')
PY
)"
for d in "$RUNTIME_VERSION" ${plat_ver:+"$plat_ver"}; do
  mkdir -p "$ASSETS/Runtime/$d"
  cp -f "$RUNTIME_FEED/dotnet-runtime-$RUNTIME_VERSION-$RID.tar.gz" "$ASSETS/Runtime/$d/"
done
(
  cd "$WORK"
  find "$FEED" -maxdepth 1 -type f -name '*.nupkg' -printf '%f\n' | sort
  find "$ASSETS" -type f -name '*.tar.gz' -printf '%P\n' | sort
) > "$WORK/standard-input-files.txt"
( cd "$FEED" && sha256sum *.nupkg ) > "$WORK/runtime-feed.SHA256SUMS"
( cd "$ASSETS" && find . -name '*.tar.gz' -type f -exec sha256sum {} + ) >> "$WORK/runtime-feed.SHA256SUMS"

if [ ! -d "$SDK_REPO/eng" ]; then die "not an sdk-ohos checkout: $SDK_REPO"; fi

if [ -n "$ASPNETCORE_FEED" ]; then
  [ -d "$ASPNETCORE_FEED" ] || die "aspnetcore feed not found: $ASPNETCORE_FEED"
  ASPNETCORE_FEED="$(cd "$ASPNETCORE_FEED" && pwd)"
  info "Stage prebuilt standard aspnetcore artifacts from $ASPNETCORE_FEED"
  for pattern in "Microsoft.AspNetCore.App.Runtime.openharmony-$ARCH.*.nupkg" "aspnetcore-runtime-*.tar.gz"; do
    # shellcheck disable=SC2086
    matches=( "$ASPNETCORE_FEED"/$pattern )
    [ -e "${matches[0]}" ] || die "aspnetcore feed missing $pattern"
    for f in "${matches[@]}"; do
      case "$f" in
        *.symbols.nupkg) continue ;;
        *.tar.gz) cp -f "$f" "$OUT/" ;;
        *) cp -f "$f" "$FEED/" ;;
      esac
    done
  done
else
  [ -d "$ASCORE_REPO/eng" ] || die "not an aspnetcore checkout: $ASCORE_REPO"
  dotnet_asp="${DOTNET:-$ASCORE_REPO/.dotnet/dotnet}"
  [ -x "$dotnet_asp" ] || die "aspnetcore pinned SDK not installed: $dotnet_asp (run eng/common/dotnet.sh first)"
  # Use the fork's canonical OpenHarmony portable RID graph in the pinned SDK
  # (the stock preview SDK graph does not resolve the fork runtime packs).
  eng_pgraph="$SDK_REPO/eng/PortableRuntimeIdentifierGraph.openharmony.json"
  [ -f "$eng_pgraph" ] || die "missing canonical OpenHarmony RID graph: $eng_pgraph"
  for sd in "$ASCORE_REPO"/.dotnet/sdk/*/; do
    cp -f "$eng_pgraph" "$sd/PortableRuntimeIdentifierGraph.json"
    if [ -f "$sd/RuntimeIdentifierGraph.json" ]; then
      cp -f "$eng_pgraph" "$sd/RuntimeIdentifierGraph.json"
    fi
  done
  info "Stage 2: aspnetcore shared framework build (standard runtime feed)"
  # Arcade derives RepoRoot from the current directory; invoke from the
  # aspnetcore checkout so all repo-relative properties resolve correctly.
  (
    cd "$ASCORE_REPO"
    "$ASCORE_REPO/eng/ohos/build-openharmony.sh" \
      --arch "$ARCH" \
      --configuration "$CONFIG" \
      --runtime-version "$RUNTIME_VERSION" \
      --runtime-feed "$FEED" \
      --no-download \
      --dotnet "$dotnet_asp"
  ) 2>&1 | tee -a "$LOG" || die "aspnetcore build failed"
  aship="$ASCORE_REPO/artifacts/packages/$CONFIG/Shipping"
  for f in "$aship"/Microsoft.AspNetCore.App.Runtime.openharmony-"$ARCH"*.nupkg "$aship"/aspnetcore-runtime-*.tar.gz; do
    [ -f "$f" ] || continue
    case "$f" in
      *.symbols.nupkg) continue ;;
      *.tar.gz) cp -f "$f" "$OUT/" ;;
      *) cp -f "$f" "$FEED/" ;;
    esac
  done
  ls "$FEED"/Microsoft.AspNetCore.App.Runtime.openharmony-"$ARCH"*.nupkg >/dev/null 2>&1 \
    || die "aspnetcore build produced no App.Runtime pack"
fi

ASSET_SERVER_PID=""
cleanup_asset_server() {
  if [ -n "$ASSET_SERVER_PID" ]; then
    kill "$ASSET_SERVER_PID" 2>/dev/null || true
    wait "$ASSET_SERVER_PID" 2>/dev/null || true
  fi
}
trap cleanup_asset_server EXIT

if [ "$RUN_SDK" = 1 ]; then
  info "Stage 3: SDK redist build/packaging (pack-sdk.sh, standard feed)"
  dotnet_sdk="${DOTNET:-$SDK_REPO/.dotnet/dotnet}"
  [ -x "$dotnet_sdk" ] || die "sdk pinned SDK not installed: $dotnet_sdk"
  # The SDK resolver projects embed hostfxr.dll from Microsoft.NETCore.App.Runtime.win-*.
  # A single-OS fork runtime build does not produce Windows packs, so materialize
  # the pinned official Windows runtime packs with this build's package version.
  resolver_args=(--out-dir "$FEED" --target-version "$RUNTIME_VERSION" --cache-dir "$WORK/winruntime-source")
  if [ -n "$HOST_RESOLVER_SOURCE_DIR" ]; then
    resolver_args+=(--source-dir "$HOST_RESOLVER_SOURCE_DIR")
  fi
  python3 "$SCRIPT_DIR/materialize-host-resolver-packs.py" "${resolver_args[@]}" \
    2>&1 | tee -a "$LOG" || die "materializing Windows host resolver packs failed"
  for rid in win-x86 win-x64 win-arm64; do
    [ -f "$FEED/Microsoft.NETCore.App.Runtime.$rid.$RUNTIME_VERSION.nupkg" ] \
      || die "missing host resolver pack: Microsoft.NETCore.App.Runtime.$rid.$RUNTIME_VERSION.nupkg"
  done
  # Start the localhost asset server used by the SDK restore.
  if ! curl -sf --max-time 2 "http://localhost:$ASSET_PORT/" >/dev/null 2>&1; then
    (cd "$ASSETS" && exec python3 -m http.server "$ASSET_PORT" </dev/null >"$WORK/http-server.log" 2>&1) &
    ASSET_SERVER_PID=$!
    sleep 1
    curl -sf --max-time 2 "http://localhost:$ASSET_PORT/" >/dev/null 2>&1 \
      || die "asset HTTP server failed to start on :$ASSET_PORT"
  fi
  curl -sfI "http://localhost:$ASSET_PORT/Runtime/$RUNTIME_VERSION/dotnet-runtime-$RUNTIME_VERSION-$RID.tar.gz" >/dev/null \
    || die "asset HTTP server does not serve the runtime tarball"
  export DOTNET="$dotnet_sdk" OPENSSL_VERSION="${OPENSSL_VERSION:-3.5.10}" ASSET_PORT
  pack_args=(
    --sdk-repo="$SDK_REPO"
    --runtime-repo="$RUNTIME_REPO"
    --work="$WORK"
    --log="$LOG"
    --arch="$ARCH"
    --rid="$RID"
    --config="$CONFIG"
    --buildid="$BUILDID"
  )
  if [ -n "$WORKLOAD_BUNDLE" ]; then
    [ -f "$WORKLOAD_BUNDLE" ] || die "workload bundle not found: $WORKLOAD_BUNDLE"
    pack_args+=(--workload-bundle="$WORKLOAD_BUNDLE")
  fi
  bash "$SCRIPT_DIR/pack-sdk.sh" "${pack_args[@]}" 2>&1 | tee -a "$LOG" \
    || die "SDK packaging failed"
  sdk_tb="$(find "$SDK_REPO/artifacts" -maxdepth 5 -name "dotnet-sdk-*-$RID.tar.gz" | sort | tail -1)"
  [ -n "$sdk_tb" ] || die "SDK build produced no tarball"
  cp -f "$sdk_tb" "$OUT/"
  ( cd "$OUT" && sha256sum "$(basename "$sdk_tb")" > "$(basename "$sdk_tb").sha256" )
  info "SDK tarball: $sdk_tb"
fi

info "Standard product build complete; outputs in $OUT"
ls -lh "$OUT" | tee -a "$LOG"

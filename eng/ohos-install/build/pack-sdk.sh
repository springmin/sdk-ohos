#!/usr/bin/env bash
# ============================================================================
# pack-sdk.sh — Stage 4 of build-ohos-all.sh: build the OpenHarmony SDK
# redist from the runtime+aspnetcore feed, patch the shipped MSBuild/Roslyn
# named pipes, verify the tarball architecture and pre-sign it.
#
# Split out of build-ohos-all.sh (which still owns stages 1-3 and remains the
# only external entry point) so an SDK-packaging-only edit does not flip the
# runtime/aspnetcore stage cache keys in .github/workflows/ohos-full-build.yml
# ("Resolve stage SHAs + cache keys"). build-ohos-all.sh passes the resolved
# stage parameters; direct invocation is for debugging only:
#
#   sh pack-sdk.sh --sdk-repo <dir> --work <dir> [--runtime-repo <dir>] \
#                  [--feed <dir>] [--log <file>] [--arch arm64] \
#                  [--rid openharmony-arm64] [--config Release] [--buildid <id>]
#
# The parameters mirror what build-ohos-all.sh parsed/resolved; version pins
# (RT_VERSION fallback, ASSET_PORT, ...) come from ../versions.env like in the
# monolith, with exported environment values winning over the defaults.
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSIONS_ENV="$SCRIPT_DIR/../versions.env"
if [ ! -f "$VERSIONS_ENV" ]; then
  echo "ERROR: missing $VERSIONS_ENV (run this script from the sdk-ohos repository)" >&2
  exit 1
fi
# shellcheck source=../versions.env
. "$VERSIONS_ENV"

ARCH="${ARCH:-arm64}"
RID="${RID:-openharmony-${ARCH}}"
CONFIG="${CONFIG:-Release}"
LABEL="${LABEL:-rtm}"
PRE="${PRE-}"
BUILDID="${BUILDID:-$DEFAULT_BUILDID}"
SDK_REPO="${SDK_REPO:-$(cd "$SCRIPT_DIR/../../.." && pwd)}"
RUNTIME_REPO="${RUNTIME_REPO:-}"
WORK="${WORK:-}"
FEED="${FEED:-}"
LOG="${LOG:-}"
WORKLOAD_BUNDLE="${WORKLOAD_BUNDLE:-${OHOS_WORKLOAD_BUNDLE:-}}"
ICU_ASSET_DIR="${ICU_ASSET_DIR:-${OHOS_WORKLOAD_ICU_DIR:-}}"
while [ $# -gt 0 ]; do
  case "$1" in
    --sdk-repo=*)     SDK_REPO="${1#*=}"; shift ;;
    --runtime-repo=*) RUNTIME_REPO="${1#*=}"; shift ;;
    --work=*)         WORK="${1#*=}"; shift ;;
    --feed=*)         FEED="${1#*=}"; shift ;;
    --log=*)          LOG="${1#*=}"; shift ;;
    --arch=*)         ARCH="${1#*=}"; RID="openharmony-$ARCH"; shift ;;
    --rid=*)          RID="${1#*=}"; shift ;;
    --config=*)       CONFIG="${1#*=}"; shift ;;
    --buildid=*)      BUILDID="${1#*=}"; shift ;;
    --workload-bundle=*) WORKLOAD_BUNDLE="${1#*=}"; shift ;;
    --icu-asset-dir=*) ICU_ASSET_DIR="${1#*=}"; shift ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
done
# Defaults mirror build-ohos-all.sh: the sibling runtime checkout and the
# .work scratch next to build/; the feed/log paths hang off WORK.
RUNTIME_REPO="${RUNTIME_REPO:-$(dirname "$SDK_REPO")/runtime-ohos}"
WORK="${WORK:-$(dirname "$SCRIPT_DIR")/.work}"
FEED="${FEED:-$WORK/feed}"
LOG="${LOG:-$WORK/build.log}"
mkdir -p "$WORK"

info() { printf '\n==> %s\n' "$*" | tee -a "$LOG"; }
die()  { printf 'ERROR: %s\n' "$*" | tee -a "$LOG" >&2; exit 1; }

# ---- pre-package signing (helpers shared with build-ohos-all.sh stages 1+3) --
# ensure_selfsign/sign_all live in ohos-sign-common.sh so the signing
# implementation exists once; stage 4 signs the SDK tarball below.
# shellcheck source=ohos-sign-common.sh
. "$SCRIPT_DIR/ohos-sign-common.sh"

# ---- stage-4 helpers (moved from build-ohos-all.sh) -------------------------
# openharmony has no NativeAOT toolchain, so PublishDotnetAot is gated off and the
# build does not produce libdotnet-aot. The redist layout under artifacts/bin/redist
# is reused between builds and is never cleaned, so a stale copy (for example an
# x86-64 library from a host-RID build or a dotnet-aot test run on the build machine)
# would be copied into the SDK tarball and `dotnet` would try to dlopen it on every
# startup. Prune it before the build and verify the packaged archive afterwards.
SDK_ARCH_CHECK="$SCRIPT_DIR/check-sdk-arch.py"
prune_stale_sdk_aot_libs() {
  local redist="$SDK_REPO/artifacts/bin/redist/$CONFIG"
  [ -d "$redist" ] || return 0
  python3 "$SDK_ARCH_CHECK" prune "$redist" \
    || die "failed to prune stale dotnet-aot libraries from $redist"
}

verify_sdk_tarball_arch() {
  local tarball="$1"
  python3 "$SDK_ARCH_CHECK" verify "$tarball" \
    || die "SDK tarball $tarball contains a foreign-architecture dotnet-aot library"
}

# The SDK host runs full globalization without an invariant default. Ship both
# OpenHarmony API-band ICU asset sets (72.1 for API 11-22, 74.2 for API 23+) from
# the pinned workload bundle in icu/<release>/; the installer profile selects
# the matching band and adds the staged libraries to LD_LIBRARY_PATH.
SDK_ICU_LAYOUT="$SCRIPT_DIR/sdk-icu-layout.py"
resolve_workload_bundle() {
  if [ -n "$WORKLOAD_BUNDLE" ]; then
    printf '%s\n' "$WORKLOAD_BUNDLE"
    return 0
  fi
  local candidate=""
  candidate="$(ls -t "$WORK"/openharmony-workload-*.tar.gz 2>/dev/null | head -1 || true)"
  if [ -z "$candidate" ]; then
    candidate="$(ls -t "$(dirname "$SDK_REPO")"/ohos-workload/dist/openharmony-workload-*.tar.gz 2>/dev/null | head -1 || true)"
  fi
  [ -n "$candidate" ] && printf '%s\n' "$candidate"
}

stage_sdk_icu_assets() {
  local tarball="$1" source
  if [ -n "$ICU_ASSET_DIR" ]; then
    [ -d "$ICU_ASSET_DIR" ] || die "ICU asset directory not found: $ICU_ASSET_DIR"
    info "staging OpenHarmony ICU host assets from $ICU_ASSET_DIR"
    python3 "$SDK_ICU_LAYOUT" stage \
      --asset-dir "$ICU_ASSET_DIR" \
      --layout "$SDK_REPO/artifacts/bin/redist/$CONFIG/dotnet" \
      --tarball "$tarball" \
      || die "failed to stage OpenHarmony ICU host assets from $ICU_ASSET_DIR"
    return 0
  fi
  source="$(resolve_workload_bundle)"
  [ -n "$source" ] || die "no pinned workload bundle for ICU host assets (pass --workload-bundle=<file> or --icu-asset-dir=<dir>, or set OHOS_WORKLOAD_BUNDLE)"
  [ -e "$source" ] || die "workload bundle not found: $source"
  info "staging OpenHarmony ICU host assets from $(basename "$source")"
  python3 "$SDK_ICU_LAYOUT" stage \
    --bundle "$source" \
    --layout "$SDK_REPO/artifacts/bin/redist/$CONFIG/dotnet" \
    --tarball "$tarball" \
    || die "failed to stage OpenHarmony ICU host assets from $source"
}

verify_sdk_tarball_icu() {
  local tarball="$1"
  python3 "$SDK_ICU_LAYOUT" verify --tarball "$tarball" \
    || die "SDK tarball $tarball does not carry validated OpenHarmony ICU host assets"
}

# The SDK's shared framework must carry the source-built static OpenSSL 3.5.10
# shim, not the reference runtime pack's old dlopen shim. build-ohos-all.sh
# installs it into the runtime pack before stage 4; this assertion keeps a
# future regression from shipping.
verify_sdk_crypto_shim() {
  local tarball="$1" tmp shim
  tmp="$(mktemp -d)"
  shim="$tmp/libSystem.Security.Cryptography.Native.OpenSsl.so"
  if ! python3 - "$tarball" "$shim" <<'PY'
import sys, tarfile
tarball, out = sys.argv[1:3]
with tarfile.open(tarball, "r:gz") as t:
    m = next((m for m in t.getmembers()
              if m.isfile() and m.name.endswith("/libSystem.Security.Cryptography.Native.OpenSsl.so")), None)
    if m is None:
        sys.exit(f"missing libSystem.Security.Cryptography.Native.OpenSsl.so in {tarball}")
    with open(out, "wb") as f:
        f.write(t.extractfile(m).read())
PY
  then
    rm -rf "$tmp"
    die "SDK tarball $tarball does not contain the crypto shim"
  fi
  verify_static_crypto_shim "$shim" "SDK shared framework"
  rm -rf "$tmp"
}

# MSBuild named pipes are hardcoded to /tmp on Unix; OpenHarmony denies AF_UNIX
# bind() there (EACCES) so task hosts / the MSBuild server / worker nodes crash
# (exit 134) and the parent fails with MSB4216 after 30 s x 5 retries. The Roslyn
# compiler server has the same bug (csc/vbc fall back to in-process compilation
# after a ~20 s connect timeout). This tool flips the one IL instruction that
# builds each pipe path to Path.GetTempPath() (TMPDIR-aware); verified on device:
# Blazor WASM build 5:06 failure -> 15.4 s success, shared-compile build 30 s -> 11 s.
ensure_msbuild_pipe_patcher() {
  local dir="$WORK/msbuild-pipe-patch"
  local src="$SCRIPT_DIR/msbuild-pipe-patch"
  # Rebuild when the tool's sources changed (e.g. Roslyn targets were added); a
  # stale cached patcher would silently skip the new files.
  if [ ! -f "$dir/msbuild-pipe-patch.dll" ] \
     || [ "$src/Program.cs" -nt "$dir/msbuild-pipe-patch.dll" ] \
     || [ "$src/msbuild-pipe-patch.csproj" -nt "$dir/msbuild-pipe-patch.dll" ]; then
    info "building msbuild-pipe-patch (Mono.Cecil)..."
    local dotnet_bin="${DOTNET:-$RUNTIME_REPO/.dotnet/dotnet}"
    "$dotnet_bin" publish "$src/msbuild-pipe-patch.csproj" \
      -c Release -o "$dir" --nologo \
      -p:ImportDirectoryBuildProps=false -p:ImportDirectoryBuildTargets=false \
      2>&1 | tail -1 || die "msbuild-pipe-patch build failed"
    [ -f "$dir/msbuild-pipe-patch.dll" ] || die "msbuild-pipe-patch publish produced no dll"
  fi
  MSBUILD_PIPE_PATCHER="$dir/msbuild-pipe-patch.dll"
  MSBUILD_PIPE_PATCHER_DOTNET="${DOTNET:-$RUNTIME_REPO/.dotnet/dotnet}"
}

# ---- 4. sdk build (moved from build-ohos-all.sh stage4) ---------------------
info "Stage 4: sdk redist build (consumes runtime+aspnetcore feed)"
[ -f "$WORK/rt-version.txt" ] && RT_VERSION=$(cat "$WORK/rt-version.txt")
RT_VERSION="${RT_VERSION:-$VERSION_BAND-$LABEL.$PRE.$BUILDID}"
cd "$SDK_REPO"
rtver="$RT_VERSION"
# A stale dotnet-aot library in the reused redist layout would be archived into
# the SDK tarball even though this build does not produce one (see the helper).
prune_stale_sdk_aot_libs
# The bootstrap SDK installed under .dotnet/sdk/* can predate the fork RID
# graph and reject openharmony-arm64 with NETSDK1083/NETSDK1203 when building
# the SDK's own dotnet-aot project. Inject the repo's portable graph (and the
# legacy RuntimeIdentifierGraph.json when present) into every installed SDK
# under $SDK_REPO/.dotnet before build.sh; PublishAot stays off below because
# the SDK redist has no OpenHarmony host ILCompiler.
eng_pgraph="$SDK_REPO/eng/PortableRuntimeIdentifierGraph.openharmony.json"
[ -f "$eng_pgraph" ] || die "no eng portable graph at $eng_pgraph"
for sd in "$SDK_REPO"/.dotnet/sdk/*/; do
  [ -d "$sd" ] || continue
  cp -f "$eng_pgraph" "$sd/PortableRuntimeIdentifierGraph.json"
  if [ -f "$sd/RuntimeIdentifierGraph.json" ]; then
    cp -f "$eng_pgraph" "$sd/RuntimeIdentifierGraph.json"
  fi
done
# override ONLY Host/Runtime package versions (Ref/ILLink/Crossgen2 keep the
# darc-flowed official versions — see Directory.Build.props =='' guards)
./build.sh -os openharmony -arch "$ARCH" -c "$CONFIG" \
  /p:MicrosoftNETCoreAppHostPackageVersion="$rtver" \
  /p:MicrosoftNETCoreAppRuntimePackageVersion="$rtver" \
  /p:MicrosoftAspNetCoreAppRuntimePackageVersion="$rtver" \
  /p:RestoreAdditionalProjectSources="$FEED" \
  /p:PublicBaseURL=http://localhost:$ASSET_PORT/ \
  /p:RidGraphOverridePortableJson="$PWD/eng/PortableRuntimeIdentifierGraph.openharmony.json" \
  /p:IncludeAspNetCoreRuntime=false \
  /p:SkipBundledWorkloadManifests=true \
  /p:PublishAot=false \
  /p:PreReleaseVersionLabel="$LABEL" /p:PreReleaseVersion="$PRE" /p:StabilizePackageVersion=true /p:DotNetFinalVersionKind=release /p:OfficialBuildId="$BUILDID" \
  2>&1 | tee -a "$LOG" || die "sdk build failed"
info "sdk redist produced under $SDK_REPO/artifacts/bin/redist/$CONFIG/dotnet"
# Patch the shipped MSBuild + Roslyn compiler-server named pipes before
# signing: every pipe-bearing DLL (layout + tarball, excluding ref assemblies)
# must resolve pipes via TMPDIR because OpenHarmony denies AF_UNIX bind() in
# /tmp. Otherwise task hosts fail with MSB4216 and csc/vbc silently fall back
# to in-process compilation after a ~20 s compiler-server connect timeout.
ensure_msbuild_pipe_patcher
info "patching MSBuild/Roslyn named-pipe paths in the SDK layout + tarball"
python3 "$SCRIPT_DIR/patch-msbuild-pipe.py" \
  --sdk-root "$SDK_REPO" --config "$CONFIG" --rid "$RID" \
  --dotnet "$MSBUILD_PIPE_PATCHER_DOTNET" --patcher "$MSBUILD_PIPE_PATCHER" \
  || die "MSBuild named-pipe patch failed"
# The shipping tarball is the only SDK artifact stage 5 collects and CI
# publishes, so a successful sdk build that produced none is a failed stage:
# fail closed before staging host ICU assets or signing.
sdk_tb=$(find "$SDK_REPO/artifacts" -maxdepth 5 -name "dotnet-sdk-*-$RID.tar.gz" | head -1)
[ -n "$sdk_tb" ] || die "SDK build produced no dotnet-sdk-*-$RID.tar.gz shipping tarball under $SDK_REPO/artifacts"
stage_sdk_icu_assets "$sdk_tb"
# pre-sign the SDK tarball (every ELF in the redist: dotnet host + all so,
# including the staged ICU libraries). Signing appends .codesign to those
# libraries, so refresh the tarball's ICU manifest hashes/sizes before the
# post-sign validation (the unsigned manifest was verified above).
verify_sdk_tarball_arch "$sdk_tb"
verify_sdk_crypto_shim "$sdk_tb"
verify_sdk_tarball_icu "$sdk_tb"
sign_all "$sdk_tb"
python3 "$SDK_ICU_LAYOUT" refresh-signed --tarball "$sdk_tb" \
  || die "failed to refresh the signed ICU manifest in $sdk_tb"
verify_sdk_tarball_icu "$sdk_tb"

# ---- 5. selfsign release assets (prebuilt signing tools) --------------------
# The sdk release ships the prebuilt signing tools the installer consumes:
# selfsign-linux-x64 (host pre-signing) and selfsign-ohos-arm64 (device;
# SELFSIGN_ASSET in versions.env). The linux-x64 binary comes from
# ensure_selfsign. The openharmony-arm64 one is a NativeAOT cross publish
# against the feed's OpenHarmony packs: the host x64 ilc compiles, the OHOS
# NDK clang links, and eng/ohos-install/Directory.Build.targets adds the RID
# to the bootstrap SDK's known-pack lists. The asset name carries no version,
# so SELFSIGN_SHA256 in versions.env must be re-anchored to the produced
# binary after every release that rebuilds it.
stage_selfsign_release_assets() {
  local ship="$SDK_REPO/artifacts/packages/$CONFIG/Shipping"
  mkdir -p "$ship"
  ensure_selfsign
  cp -f "$SELFSIGN_BIN" "$ship/selfsign-linux-x64" || die "selfsign-linux-x64 staging failed"
  info "staged selfsign-linux-x64"
  # The cross-built openharmony-arm64 signer SIGSEGVs on device (2026-09-29,
  # rc=139; libs/LD_LIBRARY_PATH ruled out) - and a broken signer is worse than
  # none, because install-dotnet-ohos.sh prefers it and then fails every file.
  # Keep the publish opt-in until the build is fixed (the device-built asset is
  # the documented working path); installs fall back to binary-sign-tool.
  if [ "${OHOS_SELFSIGN_PUBLISH:-0}" != 1 ]; then
    info "selfsign-ohos-arm64 publish disabled (OHOS_SELFSIGN_PUBLISH=1 enables it)"
    return 0
  fi
  local proj="$SDK_REPO/eng/ohos-install/selfsign.csproj"
  if [ ! -f "$proj" ]; then
    die "selfsign project missing at $proj (cannot stage selfsign-ohos-arm64)"
  fi
  local out="$WORK/selfsign-ohos-out"
  local dotnet_bin="${DOTNET:-$RUNTIME_REPO/.dotnet/dotnet}"
  [ -x "$dotnet_bin" ] || dotnet_bin="$(command -v dotnet)"
  local llvm="${OHOS_NDK_HOME:-}/native/llvm/bin"
  local sysroot="${OHOS_NDK_HOME:-}/native/sysroot"
  local -a extra=()
  if [ -x "$llvm/aarch64-unknown-linux-ohos-clang" ]; then
    extra+=("-p:CppCompiler=$llvm/aarch64-unknown-linux-ohos-clang")
  fi
  if [ -x "$llvm/aarch64-unknown-linux-ohos-clang++" ]; then
    extra+=("-p:CppLinker=$llvm/aarch64-unknown-linux-ohos-clang++")
  fi
  if [ -d "$sysroot" ]; then
    extra+=("-p:SysRoot=$sysroot")
  fi
  # The OpenHarmony NativeAOT pack's crypto shim leaves the OpenSSL symbols for
  # the app link to resolve (the runtime links OpenSSL statically on OHOS), so
  # pass the CI's cross-built static libssl/libcrypto via the extension targets.
  local ssl_dir="${OPENSSL_DIR:-/tmp/openssl-ohos/install}"
  if [ -f "$ssl_dir/lib/libcrypto.a" ] && [ -f "$ssl_dir/lib/libssl.a" ]; then
    extra+=("-p:CustomAfterMicrosoftCommonTargets=$SCRIPT_DIR/selfsign-ohos-link.targets")
    extra+=("-p:OhosStaticOpenSslDir=$ssl_dir/lib")
  else
    echo "WARN: static OpenSSL not found under $ssl_dir/lib; the selfsign link may fail on OpenSSL symbols" | tee -a "$LOG"
  fi
  rm -rf "$out"
  info "publishing selfsign for openharmony-arm64 (NativeAOT cross, feed packs)"
  # The SDK derives RuntimeIdentifierGraphPath as
  # <dir of BundledRuntimeIdentifierGraphFile>/PortableRuntimeIdentifierGraph.json
  # (Microsoft.NET.Sdk.targets), so point it at a directory holding the fork's
  # portable graph under that standard name (the repo only carries the
  # .openharmony.json variant).
  local graphdir="$WORK/selfsign-ridgraph"
  mkdir -p "$graphdir"
  cp -f "$SDK_REPO/eng/PortableRuntimeIdentifierGraph.openharmony.json" \
        "$graphdir/PortableRuntimeIdentifierGraph.json" || die "selfsign RID graph staging failed"
  local graph="$graphdir/PortableRuntimeIdentifierGraph.json"
  # build-ohos-all.sh re-publishes the host ilc for the build machine and
  # verifies tools/ilc before the pack enters the feed, so restore can use the
  # feed directly. The old filtered feed + official dnceng fallback existed
  # only because the cross component was the target (aarch64) ilc under the
  # linux-x64 name.
  local publog="$WORK/selfsign-ohos-publish.log"
  if ! (cd "$SDK_REPO/eng/ohos-install" && "$dotnet_bin" publish selfsign.csproj \
      -c "$CONFIG" -r openharmony-arm64 -p:PublishAot=true -p:CompressSymbols=false \
      -p:RuntimeFrameworkVersion="$RT_VERSION" \
      "-p:BundledRuntimeIdentifierGraphFile=$graph" \
      "/p:RestoreAdditionalProjectSources=$FEED" \
      -o "$out" ${extra[@]+"${extra[@]}"}) > "$publog" 2>&1; then
    echo "ERROR: selfsign-ohos-arm64 publish failed; last 80 log lines:" | tee -a "$LOG"
    tail -80 "$publog" | tee -a "$LOG"
    cat "$publog" >> "$LOG"
    die "selfsign-ohos-arm64 publish failed"
  fi
  cat "$publog" >> "$LOG"
  if [ ! -f "$out/selfsign" ]; then
    die "selfsign-ohos-arm64 publish produced no binary"
  fi
  # The SDK auto-codesigns build outputs (OpenHarmonyCodesign), so the publish
  # output carries a .codesign block produced by the CI selfsign - which the
  # device rejects (EPERM), and the installer only bootstraps *unsigned*
  # signers (it skips files that already have .codesign). Ship the asset
  # without the block: install-dotnet-ohos.sh bootstraps it with the device's
  # binary-sign-tool on first use.
  local llvm="${OHOS_NDK_HOME:-}/native/llvm/bin"
  if [ -x "$llvm/llvm-objcopy" ]; then
    if ! "$llvm/llvm-objcopy" --remove-section .codesign "$out/selfsign" >> "$LOG" 2>&1; then
      warn_echo "WARN: llvm-objcopy could not strip .codesign from the selfsign"
    fi
  else
    warn_echo "WARN: no llvm-objcopy under $llvm; the selfsign keeps its CI signature (device may reject it)"
  fi
  if "$llvm/llvm-readelf" -S "$out/selfsign" 2>/dev/null | grep -q "\.codesign"; then
    warn_echo "WARN: selfsign-ohos-arm64 still carries a .codesign section"
  else
    info "  stripped the CI .codesign from selfsign-ohos-arm64 (installer bootstraps it)"
  fi
  cp -f "$out/selfsign" "$ship/selfsign-ohos-arm64" || die "selfsign-ohos-arm64 staging failed"
  info "staged selfsign-ohos-arm64 ($(stat -c%s "$ship/selfsign-ohos-arm64") bytes, sha256 $(sha256sum "$ship/selfsign-ohos-arm64" | cut -d' ' -f1))"
}
stage_selfsign_release_assets

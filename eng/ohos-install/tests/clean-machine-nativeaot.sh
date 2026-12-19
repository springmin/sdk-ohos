#!/usr/bin/env bash
# Clean-machine NativeAOT matrix for the OpenHarmony .NET 12+ standard line.
#
# Runs on an OpenHarmony arm64 host with no pre-existing SDK/NuGet cache:
#   * verifies fixed digests (SDK tarball, workload bundle, runtime feed);
#   * installs the SDK + workload into an isolated root/HOME/NuGet cache;
#   * verifies the installed shared crypto shim and restored NativeAOT direct archive;
#   * restores and publishes a standard PublishAot=true project offline with static
#     OpenSSL 3.5.10 from the runtime-pack direct archive;
#   * exercises dotnet clean, incremental no-op, changed-source publish and the
#     optional matched-archive override.
#
# Usage:
#   sh eng/ohos-install/tests/clean-machine-nativeaot.sh \
#     --sdk-tarball <file> --sdk-sha256 <hex> \
#     --workload-bundle <file> --workload-sha256 <hex> \
#     --runtime-feed <dir> --runtime-feed-sums <SHA256SUMS> \
#     --static-openssl-dir <dir> [--work-dir <dir>] [--keep]
set -euo pipefail

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { log "ERROR: $*" >&2; exit 1; }

SDK_TARBALL=""; SDK_SHA=""
WORKLOAD_BUNDLE=""; WORKLOAD_SHA=""
RUNTIME_FEED=""; FEED_SUMS=""
STATIC_SSL_DIR=""
WORK_DIR="${WORK_DIR:-/tmp/opencode/clean-nativeaot-12}"
KEEP=1

while [ $# -gt 0 ]; do
  case "$1" in
    --sdk-tarball=*) SDK_TARBALL="${1#*=}"; shift ;;
    --sdk-tarball) SDK_TARBALL="$2"; shift 2 ;;
    --sdk-sha256=*) SDK_SHA="${1#*=}"; shift ;;
    --sdk-sha256) SDK_SHA="$2"; shift 2 ;;
    --workload-bundle=*) WORKLOAD_BUNDLE="${1#*=}"; shift ;;
    --workload-bundle) WORKLOAD_BUNDLE="$2"; shift 2 ;;
    --workload-sha256=*) WORKLOAD_SHA="${1#*=}"; shift ;;
    --workload-sha256) WORKLOAD_SHA="$2"; shift 2 ;;
    --runtime-feed=*) RUNTIME_FEED="${1#*=}"; shift ;;
    --runtime-feed) RUNTIME_FEED="$2"; shift 2 ;;
    --runtime-feed-sums=*) FEED_SUMS="${1#*=}"; shift ;;
    --runtime-feed-sums) FEED_SUMS="$2"; shift 2 ;;
    --static-openssl-dir=*) STATIC_SSL_DIR="${1#*=}"; shift ;;
    --static-openssl-dir) STATIC_SSL_DIR="$2"; shift 2 ;;
    --work-dir=*) WORK_DIR="${1#*=}"; shift ;;
    --work-dir) WORK_DIR="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[ -n "$SDK_TARBALL" ] && [ -f "$SDK_TARBALL" ] || die "--sdk-tarball file required"
[ -n "$SDK_SHA" ] || die "--sdk-sha256 required"
[ -n "$WORKLOAD_BUNDLE" ] && [ -f "$WORKLOAD_BUNDLE" ] || die "--workload-bundle file required"
[ -n "$WORKLOAD_SHA" ] || die "--workload-sha256 required"
[ -n "$RUNTIME_FEED" ] && [ -d "$RUNTIME_FEED" ] || die "--runtime-feed directory required"
[ -n "$FEED_SUMS" ] && [ -f "$FEED_SUMS" ] || die "--runtime-feed-sums file required"
[ -n "$STATIC_SSL_DIR" ] && [ -d "$STATIC_SSL_DIR" ] || die "--static-openssl-dir directory required"
[ -f "$STATIC_SSL_DIR/libssl.a" ] && [ -f "$STATIC_SSL_DIR/libcrypto.a" ] \
  || die "static OpenSSL directory must contain libssl.a and libcrypto.a (the runtime pack provides the direct crypto archive)"

SDK_TARBALL="$(cd "$(dirname "$SDK_TARBALL")" && pwd)/$(basename "$SDK_TARBALL")"
WORKLOAD_BUNDLE="$(cd "$(dirname "$WORKLOAD_BUNDLE")" && pwd)/$(basename "$WORKLOAD_BUNDLE")"
RUNTIME_FEED="$(cd "$RUNTIME_FEED" && pwd)"
FEED_SUMS="$(cd "$(dirname "$FEED_SUMS")" && pwd)/$(basename "$FEED_SUMS")"
STATIC_SSL_DIR="$(cd "$STATIC_SSL_DIR" && pwd)"
STATIC_OPENSSL_ARGS=(
  -p:OpenHarmonyStaticOpenSsl=true
  -p:OpenHarmonyStaticOpenSslDir="$STATIC_SSL_DIR"
)
mkdir -p "$WORK_DIR"
WORK_DIR="$(cd "$WORK_DIR" && pwd)"
ROOT="$WORK_DIR/run"
if [ -e "$ROOT" ]; then
  [ "$KEEP" = 1 ] && die "work root exists: $ROOT (remove it or choose a new --work-dir)" || rm -rf "$ROOT"
fi
mkdir -p "$ROOT/logs" "$ROOT/home" "$ROOT/tmp" "$ROOT/nuget" "$ROOT/sdkroot" "$ROOT/project"

LOG="$ROOT/logs/matrix.log"
exec > >(tee -a "$LOG") 2>&1

log "== clean-machine NativeAOT matrix =="
log "work root: $ROOT"

# Fixed digests: SDK tarball, workload bundle, and runtime feed manifest.
verify_sha() {
  got="$(sha256sum "$1" | awk '{print $1}')"
  [ "$got" = "$2" ] || die "$3 sha256 mismatch: got $got want $2"
  log "$3 sha256 OK: $got"
}
verify_sha "$SDK_TARBALL" "$SDK_SHA" "SDK tarball"
verify_sha "$WORKLOAD_BUNDLE" "$WORKLOAD_SHA" "workload bundle"
log "verifying runtime feed digests from $FEED_SUMS"
count=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  want="$(printf '%s' "$line" | awk '{print $1}')"
  path="$(printf '%s' "$line" | awk '{print $NF}')"
  path="${path#\*}"
  file="$RUNTIME_FEED/$path"
  if [ ! -f "$file" ]; then
    alt="$RUNTIME_FEED/$(basename "$path")"
    [ -f "$alt" ] || die "feed manifest entry missing: $path"
    file="$alt"
  fi
  got="$(sha256sum "$file" | awk '{print $1}')"
  [ "$got" = "$want" ] || die "runtime feed digest mismatch for $path"
  count=$((count + 1))
done < "$FEED_SUMS"
[ "$count" -ge 8 ] || die "runtime feed manifest has too few entries: $count"
log "runtime feed manifest OK ($count entries)"

# Isolated install: SDK tarball + workload bundle, empty HOME/NuGet cache.
tar -xzf "$SDK_TARBALL" -C "$ROOT/sdkroot"
SDK_ROOT="$ROOT/sdkroot"
[ -x "$SDK_ROOT/dotnet" ] || die "SDK tarball has no dotnet muxer"
SDK_VERSION="$(basename "$(ls -d "$SDK_ROOT"/sdk/*/ | sort -V | tail -1)")"
BAND="$(printf '%s' "$SDK_VERSION" | sed -E 's/^([0-9]+\.[0-9]+)\.[0-9]+.*/\1.100/')"
log "installed SDK version $SDK_VERSION band $BAND"

WL_DIR="$ROOT/workload"
mkdir -p "$WL_DIR"
tar -xzf "$WORKLOAD_BUNDLE" -C "$WL_DIR"
WL_SRC="$(find "$WL_DIR" -mindepth 1 -maxdepth 1 -type d | head -1)"
[ -d "$WL_SRC/manifests/microsoft.net.sdk.openharmony" ] || die "workload bundle lacks OpenHarmony manifest"
[ -d "$WL_SRC/feed" ] || die "workload bundle lacks feed"

mkdir -p "$SDK_ROOT/sdk-manifests/$BAND"
cp -r "$WL_SRC/manifests/microsoft.net.sdk.openharmony" "$SDK_ROOT/sdk-manifests/$BAND/"

# OpenHarmony host ICU band selection (API 11-22 -> 72.1, API 23+ -> 74.2).
API="$(param get const.ohos.apiversion 2>/dev/null | tr -dc '0-9' || true)"
[ -n "$API" ] || API=26
if [ "$API" -ge 23 ]; then ICU_BAND="OpenHarmony-v6.1-Release"; else ICU_BAND="OpenHarmony-v6.0.0.1-Release"; fi
[ -d "$SDK_ROOT/icu/$ICU_BAND" ] || die "SDK lacks ICU band $ICU_BAND"

export HOME="$ROOT/home"
export DOTNET_ROOT="$SDK_ROOT"
export DOTNET_CLI_HOME="$ROOT/home"
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_MULTILEVEL_LOOKUP=0
export DOTNET_NUGET_SIGNATURE_VERIFICATION=false
export NUGET_PACKAGES="$ROOT/nuget"
export TMPDIR="$ROOT/tmp"
export DOTNET_PROCESSOR_COUNT=1
export LD_LIBRARY_PATH="$SDK_ROOT/icu/$ICU_BAND${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export ICU_DATA="$SDK_ROOT/icu/$ICU_BAND"
unset DOTNET_SYSTEM_GLOBALIZATION_INVARIANT 2>/dev/null || true
export PATH="$SDK_ROOT:$PATH"

DOTNET="$SDK_ROOT/dotnet"
"$DOTNET" --info > "$ROOT/logs/dotnet-info.log" 2>&1 || die "dotnet --info failed"
grep -q "OS Platform: Linux" "$ROOT/logs/dotnet-info.log" || log "WARN: unexpected OS platform line"
"$DOTNET" exec "$SDK_ROOT/sdk/$SDK_VERSION/dotnet.dll" workload --help > "$ROOT/logs/workload-help.log" 2>&1 || true
"$DOTNET" exec "$SDK_ROOT/sdk/$SDK_VERSION/dotnet.dll" workload install openharmony \
  --skip-manifest-update --source "$WL_SRC/feed" > "$ROOT/logs/workload-install.log" 2>&1 \
  || { tail -60 "$ROOT/logs/workload-install.log"; die "workload install failed"; }
"$DOTNET" exec "$SDK_ROOT/sdk/$SDK_VERSION/dotnet.dll" workload list > "$ROOT/logs/workload-list.log" 2>&1 \
  || die "workload list failed"
grep -q 'openharmony' "$ROOT/logs/workload-list.log" || die "workload not listed after install"
RUNTIME_SHIM="$(find "$SDK_ROOT/packs/Microsoft.NETCore.App.Runtime.openharmony-arm64" \
  -path '*/runtimes/openharmony-arm64/native/libSystem.Security.Cryptography.Native.OpenSsl.so' | head -1)"
[ -n "$RUNTIME_SHIM" ] || die "installed workload runtime pack is missing the shared crypto shim"
python3 - "$RUNTIME_SHIM" <<'PY' || die "installed runtime pack crypto shim is not OpenSSL 3.5.10 LTS"
import sys
from pathlib import Path
data = Path(sys.argv[1]).read_bytes()
assert b'OpenSSL 3.5.10' in data, 'installed runtime pack crypto shim is not OpenSSL 3.5.10 LTS'
print('installed runtime pack crypto shim: OpenSSL 3.5.10 LTS')
PY
log "installed runtime pack crypto shim OpenSSL 3.5.10 LTS verified"
log "SDK + workload installed into isolated root"

# Empty the NuGet cache after workload installation, then verify offline restore
# uses only the local runtime feed + workload feed.
rm -rf "$ROOT/nuget"
mkdir -p "$ROOT/nuget"
cat > "$ROOT/project/NuGet.config" <<NUGETCFG
<?xml version="1.0" encoding="utf-8"?>
<configuration>
  <packageSources>
    <clear />
    <add key="runtime-feed" value="$RUNTIME_FEED" />
    <add key="workload-feed" value="$WL_SRC/feed" />
  </packageSources>
</configuration>
NUGETCFG
cat > "$ROOT/project/cleanprobe.csproj" <<CSPROJ
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net12.0-openharmony</TargetFramework>
    <RuntimeIdentifier>openharmony-arm64</RuntimeIdentifier>
    <PublishAot>true</PublishAot>
    <AssemblyName>cleanprobe</AssemblyName>
    <Nullable>enable</Nullable>
    <ImplicitUsings>enable</ImplicitUsings>
  </PropertyGroup>
</Project>
CSPROJ
cat > "$ROOT/project/Program.cs" <<PROGRAM
using System;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

internal static class Program
{
    [UnmanagedCallersOnly(EntryPoint = "cleanprobe_entry")]
    public static int Entry()
    {
        var hash = SHA256.HashData(new byte[] { 1, 2, 3, 4 });
        Console.WriteLine(\$"cleanprobe:{Convert.ToHexString(hash)}:nativeaot={System.Runtime.CompilerServices.RuntimeFeature.IsDynamicCodeSupported == false}");
        return 0;
    }
}
PROGRAM

COMMON_ARGS=(
  -c Release
  --nologo
  -m:1
  -p:UseSharedCompilation=false
  -p:NuGetAudit=false
  -p:RestoreUseStaticGraphEvaluation=false
  -p:RestoreDisableParallel=true
)
cd "$ROOT/project"

run_publish() { # <logfile> <extra args...>
  local logfile="$1"; shift
  "$DOTNET" publish cleanprobe.csproj "${COMMON_ARGS[@]}" "$@" > "$logfile" 2>&1
}

check_output() { # <label>
  local label="$1" pub="$ROOT/project/bin/Release/net12.0-openharmony/openharmony-arm64/publish"
  local app
  app="$(find "$pub" -maxdepth 1 -type f \( -name 'libcleanprobe*.so' -o -name 'cleanprobe' \) | head -1)"
  [ -n "$app" ] || { find "$pub" -maxdepth 2 -type f -printf '%f %s\n' | head -40; die "$label: publish output binary missing"; }
  python3 - "$app" <<'PY'
import struct, sys, subprocess
p = sys.argv[1]
raw = open(p, 'rb').read()
data = raw[:20]
assert data.startswith(b'\x7fELF'), data[:4]
machine = struct.unpack_from('<H', data, 18)[0]
assert machine == 183, f'expected aarch64 (183), got {machine}'
assert b'OpenSSL 3.5.10' in raw, 'static OpenSSL 3.5.10 strings missing from binary'
out = subprocess.run(['readelf', '-d', p], capture_output=True, text=True).stdout
needed = [l.strip() for l in out.splitlines() if 'NEEDED' in l]
bad = [l for l in needed if any(x in l for x in ('libssl', 'libcrypto', 'libc++'))]
assert not bad, bad
print('ELF machine', machine, 'size', __import__('os').path.getsize(p))
print('NEEDED', '; '.join(needed))
print('OpenSSL 3.5.10 statically linked')
PY
  echo "$app" > "$ROOT/logs/$label-app-path.txt"
  cp -f "$app" "$ROOT/logs/$label-app.so"
  sha256sum "$app" > "$ROOT/logs/$label-app.sha256"
  log "$label: $(cat "$ROOT/logs/$label-app.sha256")"
}

log "== fresh offline restore + publish (runtime-pack direct archive + static OpenSSL) =="
[ ! -e "$ROOT/nuget/microsoft.dotnet.ilcompiler" ] || die "NuGet cache is not empty before restore"
restore_rc=0
"$DOTNET" restore cleanprobe.csproj --configfile "$ROOT/project/NuGet.config" \
  -p:UseSharedCompilation=false -p:NuGetAudit=false -p:RestoreUseStaticGraphEvaluation=false \
  -p:RestoreDisableParallel=true > "$ROOT/logs/restore-fresh.log" 2>&1 || restore_rc=$?
[ "$restore_rc" -eq 0 ] || { tail -120 "$ROOT/logs/restore-fresh.log"; die "fresh offline restore failed"; }
find "$ROOT/nuget" -maxdepth 2 -mindepth 2 -type d -printf '%P\n' | sort > "$ROOT/logs/nuget-fresh-packages.txt"
grep -q 'runtime.openharmony-arm64.microsoft.dotnet.ilcompiler' "$ROOT/logs/nuget-fresh-packages.txt" \
  || die "fresh restore did not resolve the OpenHarmony ILCompiler pack from the local feed"
NUGET_NAOT_ARCHIVE="$(find "$ROOT/nuget" -path '*microsoft.netcore.app.runtime.nativeaot.openharmony-arm64*' \
  -name 'libSystem.Security.Cryptography.Native.OpenSsl.a' | head -1)"
[ -n "$NUGET_NAOT_ARCHIVE" ] || die "fresh restore did not resolve the NativeAOT runtime-pack crypto archive"
python3 - "$NUGET_NAOT_ARCHIVE" <<'PY' || die "restored NativeAOT runtime-pack crypto archive is not the direct archive"
import sys
data = open(sys.argv[1], 'rb').read()
assert b'opensslshim.c.o' not in data, 'restored NativeAOT crypto archive still contains opensslshim.c.o'
assert b'CryptoNative_' in data, 'restored NativeAOT crypto archive has no CryptoNative symbols'
print('restored NativeAOT runtime-pack crypto archive: direct (no opensslshim.c.o)')
PY
log "restored NativeAOT runtime-pack direct crypto archive verified: $NUGET_NAOT_ARCHIVE"
publish_rc=0
run_publish "$ROOT/logs/publish-fresh.log" --no-restore "${STATIC_OPENSSL_ARGS[@]}" || publish_rc=$?
[ "$publish_rc" -eq 0 ] || { tail -160 "$ROOT/logs/publish-fresh.log"; die "fresh publish failed"; }
grep -q 'NativeAOT static OpenSSL: using runtime-pack direct crypto archive' "$ROOT/logs/publish-fresh.log" \
  || die "fresh publish did not use the runtime-pack direct crypto archive"
check_output fresh
fresh_sha="$(cut -d' ' -f1 "$ROOT/logs/fresh-app.sha256")"

log "== dotnet clean -> rebuild =="
"$DOTNET" clean cleanprobe.csproj -c Release --nologo > "$ROOT/logs/clean.log" 2>&1 || { tail -80 "$ROOT/logs/clean.log"; die "dotnet clean failed"; }
# SDK Clean removes build/intermediate outputs but intentionally leaves the
# publish directory; clear the published payload so the next publish proves a
# clean rebuild rather than reusing the prior binary.
if [ -d bin/Release/net12.0-openharmony/openharmony-arm64/publish ]; then
  log "dotnet clean left publish outputs; clearing them for the clean-rebuild check"
  rm -rf bin/Release/net12.0-openharmony/openharmony-arm64/publish
fi
if ! "$DOTNET" restore cleanprobe.csproj --configfile "$ROOT/project/NuGet.config" \
    -p:UseSharedCompilation=false -p:NuGetAudit=false -p:RestoreUseStaticGraphEvaluation=false \
    -p:RestoreDisableParallel=true > "$ROOT/logs/restore-after-clean.log" 2>&1; then
  tail -120 "$ROOT/logs/restore-after-clean.log"
  die "restore after clean failed"
fi
rebuild_rc=0
run_publish "$ROOT/logs/publish-after-clean.log" --no-restore "${STATIC_OPENSSL_ARGS[@]}" || rebuild_rc=$?
[ "$rebuild_rc" -eq 0 ] || { tail -160 "$ROOT/logs/publish-after-clean.log"; die "publish after clean failed"; }
check_output clean
clean_sha="$(cut -d' ' -f1 "$ROOT/logs/clean-app.sha256")"
log "clean rebuild sha matches fresh: $([ "$clean_sha" = "$fresh_sha" ] && echo yes || echo no)"

log "== incremental no-op publish =="
noop_rc=0
run_publish "$ROOT/logs/publish-incremental-noop.log" --no-restore "${STATIC_OPENSSL_ARGS[@]}" || noop_rc=$?
[ "$noop_rc" -eq 0 ] || { tail -120 "$ROOT/logs/publish-incremental-noop.log"; die "incremental no-op publish failed"; }
check_output incremental-noop
noop_sha="$(cut -d' ' -f1 "$ROOT/logs/incremental-noop-app.sha256")"
log "incremental no-op sha matches clean: $([ "$noop_sha" = "$clean_sha" ] && echo yes || echo no)"

log "== incremental changed-source publish =="
python3 - "$ROOT/project/Program.cs" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read().replace('cleanprobe:', 'cleanprobe-changed:')
open(p, 'w').write(s)
PY
changed_rc=0
run_publish "$ROOT/logs/publish-incremental-changed.log" --no-restore "${STATIC_OPENSSL_ARGS[@]}" || changed_rc=$?
[ "$changed_rc" -eq 0 ] || { tail -160 "$ROOT/logs/publish-incremental-changed.log"; die "changed-source incremental publish failed"; }
check_output incremental-changed
grep -q 'Generating native code' "$ROOT/logs/publish-incremental-changed.log" \
  || die "changed-source publish did not rerun native compilation"
changed_sha="$(cut -d' ' -f1 "$ROOT/logs/incremental-changed-app.sha256")"
[ "$changed_sha" != "$noop_sha" ] || die "changed-source publish did not update the binary"
find "$ROOT/project/obj" -name 'static-openssl.marker' | tee "$ROOT/logs/static-marker.txt"

override_sha="not-run"
if [ -f "$STATIC_SSL_DIR/libSystem.Security.Cryptography.Native.OpenSsl.a" ]; then
  log "== optional matched-archive override (fork compatibility) =="
  override_rc=0
  run_publish "$ROOT/logs/publish-archive-override.log" --no-restore "${STATIC_OPENSSL_ARGS[@]}" \
    -p:OpenHarmonyStaticCryptoArchive="$STATIC_SSL_DIR/libSystem.Security.Cryptography.Native.OpenSsl.a" \
    || override_rc=$?
  [ "$override_rc" -eq 0 ] || { tail -180 "$ROOT/logs/publish-archive-override.log"; die "matched-archive override publish failed"; }
  grep -q 'NativeAOT static OpenSSL: using overridden crypto archive' "$ROOT/logs/publish-archive-override.log" \
    || die "matched-archive override was not used"
  check_output archive-override
  override_sha="$(cut -d' ' -f1 "$ROOT/logs/archive-override-app.sha256")"
else
  log "== optional matched-archive override skipped (no staged archive in $STATIC_SSL_DIR) =="
fi

{
  echo "clean-machine-nativeaot: PASS"
  echo "api=$API"
  echo "sdk=$SDK_TARBALL sha256=$SDK_SHA"
  echo "workload=$WORKLOAD_BUNDLE sha256=$WORKLOAD_SHA"
  echo "feed_entries=$count"
  echo "nativeaot_crypto_archive=direct"
  echo "fresh_sha=$fresh_sha"
  echo "clean_sha=$clean_sha"
  echo "incremental_noop_sha=$noop_sha"
  echo "incremental_changed_sha=$changed_sha"
  echo "archive_override_sha=$override_sha"
  echo "outputs=$ROOT/logs"
} | tee "$ROOT/logs/summary.txt"

if [ "$KEEP" = 0 ]; then
  rm -rf "$ROOT"
fi
log "matrix complete"

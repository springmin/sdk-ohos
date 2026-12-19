#!/bin/sh
# fetch-nativeaot-packs.sh — fetch the NativeAOT host/runtime packs for
# OpenHarmony into a local folder feed, verifying the sha256 pins from
# eng/ohos-install/versions.env.
#
# The packs are needed by `dotnet publish -r openharmony-arm64 -p:PublishAot=true`
# when nuget.org is unreachable (air-gapped machines / restricted networks).
#
# The build line is resolved from AOT_PACKS_VERSION (default: RT_VERSION from
# versions.env), so when the product moves to a new line the matching mirror
# release is selected automatically. An unmapped line fails closed and lists
# the known lines instead of silently asking for another line's assets — the
# kit #57 NU1100 incident: the .105 packs were only on runtime-ohos and the
# script still requested the .112 names.
#
# Besides the digest, the OpenHarmony NativeAOT runtime pack's static crypto
# archive is checked (see verify_nativeaot_crypto_archive): 12+ packs ship the
# direct OpenSSL archive (FEATURE_DISTRO_AGNOSTIC_SSL=0, no opensslshim.c.o);
# older 11.x packs carry the legacy dlopen shim. Either valid shape is accepted,
# but a malformed archive or a future mixed mode fails closed. The build guards
# the archive too (build-ohos-all.sh verify_aot_crypto_shim) and this
# release-side check stays as defense in depth.
#
# Usage:
#   sh eng/ohos-install/fetch-nativeaot-packs.sh [--crossgen2] [dest-dir]
#   sh eng/ohos-install/fetch-nativeaot-packs.sh --local <dir-with-nupkgs> [--crossgen2] [dest-dir]
#   AOT_PACKS_VERSION=<version> sh ...  # select the build line explicitly
#   AOT_PACKS_TAG=<tag> sh ...          # override the release tag (when the tag
#                                       # names a known mirror line, that line's
#                                       # assets and pins win; rc.1 fallback:
#                                       # AOT_PACKS_TAG=aot-packs-11.0.0-rc.1)
#   AOT_PACKS_PROXY=<prefix> sh ...     # mirror tried after the direct URL
#                                       # (default https://gh-proxy.com; set empty to disable)
#   --crossgen2                         # also fetch the Crossgen2 pack of the
#                                       # same line (JIT ReadyToRun for app
#                                       # publishes; PublishAot does not need it);
#                                       # fails closed when the line has no mirror
#
# Exit codes: 0 ok, 1 usage/download/verification error.

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
. "$SCRIPT_DIR/versions.env"

LOCAL_DIR=""
WANT_CROSSGEN2=0
WANT_LIST=0
DEST=""
usage() {
    cat <<'EOF'
usage: fetch-nativeaot-packs.sh [--list] [--crossgen2] [--local <dir-with-nupkgs>] [dest-dir]

Fetches the NativeAOT packs of the resolved build line (AOT_PACKS_VERSION,
default: RT_VERSION) from the sdk-ohos mirror release, verifying the sha256
pins in eng/ohos-install/versions.env. --crossgen2 also fetches the Crossgen2
pack of the same line (JIT ReadyToRun; not needed for PublishAot).
--list prints the host-selected assets without downloading.
Env overrides: AOT_PACKS_VERSION, AOT_PACKS_TAG, AOT_PACKS_PROXY,
AOT_PACKS_BASE_URL, CROSSGEN2_BASE_URL, HOST_RID (default: uname; selects
the host ilc that this machine can execute).
exit: 0 ok, 1 usage/download/verification error.
EOF
}
while [ $# -gt 0 ]; do
    case "$1" in
        --local)
            shift
            [ $# -ge 1 ] || { usage >&2; exit 1; }
            LOCAL_DIR="$1"
            ;;
        --crossgen2) WANT_CROSSGEN2=1 ;;
        --list) WANT_LIST=1 ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "unknown argument: $1 (try --help)" >&2; exit 1 ;;
        *)
            [ -z "$DEST" ] || { echo "unexpected extra argument: $1" >&2; exit 1; }
            DEST="$1"
            ;;
    esac
    shift
done
DEST="${DEST:-$PWD/aot-packs}"

# Resolve the line, the mirror tag and the asset set. AOT_PACKS_VERSION picks
# the line; an AOT_PACKS_TAG that names a known mirror line overrides it (this
# keeps the documented `AOT_PACKS_TAG=aot-packs-11.0.0-rc.1` fallback working
# with the rc.1 assets). A custom (unknown) tag keeps the version's assets.
: "${AOT_PACKS_VERSION:=${RT_VERSION:-}}"
if [ -n "${AOT_PACKS_TAG:-}" ]; then
    _tag_line="$(aot_packs_tag_version "$AOT_PACKS_TAG")"
    [ -n "$_tag_line" ] && AOT_PACKS_VERSION="$_tag_line"
fi
AOT_PACKS_TAG="${AOT_PACKS_TAG:-$(aot_packs_tag "$AOT_PACKS_VERSION")}"
assets="$(aot_packs_assets "$AOT_PACKS_VERSION")"

# Host RID of the machine that will execute ilc. A mirror may carry host ilcs
# for several RIDs (openharmony-arm64 for the device, linux-x64 for the
# desktop build host). NuGet picks the exact RID, but fetching the others is
# pure bandwidth (a device should not download a 36 MB x64 compiler, and a
# linux-x64 host does not need the 43 MB OHOS compiler).
if [ -z "${HOST_RID:-}" ]; then
    _host_os="$(uname -s 2>/dev/null || true)"
    case "$_host_os" in
        HarmonyOS|OpenHarmony) _host_os=openharmony ;;
        Linux)                 _host_os=linux ;;
        Darwin)                _host_os=osx ;;
        FreeBSD)               _host_os=freebsd ;;
        *)                     _host_os="" ;;
    esac
    _host_arch="$(uname -m 2>/dev/null || true)"
    case "$_host_arch" in
        x86_64|amd64)  _host_arch=x64 ;;
        aarch64|arm64) _host_arch=arm64 ;;
        armv7l|armv7)  _host_arch=arm ;;
        *)             _host_arch="" ;;
    esac
    if [ -n "$_host_os" ] && [ -n "$_host_arch" ]; then
        HOST_RID="$_host_os-$_host_arch"
    else
        HOST_RID=""
    fi
fi

# asset_host_rid <asset> -> RID encoded in runtime.<rid>.Microsoft.DotNet.ILCompiler.*
# (empty for every other asset: build integration, target runtime pack, ILLink).
asset_host_rid() {
    case "$1" in
        runtime.*.Microsoft.DotNet.ILCompiler.*)
            _asset_rest="${1#runtime.}"
            printf '%s' "${_asset_rest%%.Microsoft.DotNet.ILCompiler.*}" ;;
        *) printf '%s' "" ;;
    esac
}

# asset_selected <asset>: non-host assets always; host ilcs only for HOST_RID.
asset_selected() {
    _asset_rid="$(asset_host_rid "$1")"
    if [ -z "$_asset_rid" ]; then
        return 0
    fi
    [ -n "$HOST_RID" ] && [ "$_asset_rid" = "$HOST_RID" ]
}

if [ -z "$HOST_RID" ] && [ -n "$assets" ]; then
    echo "WARN: could not derive HOST_RID; host ilc packs are skipped (the SDK's stock host ilc is used)" >&2
fi
if [ "$WANT_LIST" = 1 ]; then
    echo "line: $AOT_PACKS_VERSION"
    echo "mirror: $AOT_PACKS_TAG"
    echo "host_rid: ${HOST_RID:-unknown}"
fi

if [ -z "$AOT_PACKS_TAG" ] || [ -z "$assets" ]; then
    echo "ERROR: no NativeAOT mirror release for version '${AOT_PACKS_VERSION:-<unset>}'" >&2
    echo "  known mirrored lines:" >&2
    aot_packs_known_lines | sed 's/^/    /' >&2
    echo "  add the line to aot_packs_tag()/aot_packs_assets()/aot_pack_sha256() in" >&2
    echo "  eng/ohos-install/versions.env and publish its mirror release (or fetch the" >&2
    echo "  nupkgs from the runtime-ohos release page and re-run with --local <dir>)." >&2
    echo "  A custom mirror with the same asset names can be selected with" >&2
    echo "  AOT_PACKS_TAG=<tag> AOT_PACKS_VERSION=${AOT_PACKS_VERSION:-<version>} ..." >&2
    exit 1
fi

# Direct github.com release downloads are flaky on some networks (TLS resets,
# truncated bodies); retry through the gh-proxy mirror as a fallback. The
# sha256 pin below rejects any truncated or substituted body.
: "${AOT_PACKS_PROXY:=https://gh-proxy.com}"
: "${AOT_PACKS_BASE_URL:=https://github.com/${AOT_PACKS_REPO}/releases/download/${AOT_PACKS_TAG}}"

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    else
        echo "ERROR: no sha256sum/shasum available" >&2
        return 1
    fi
}

# fetch_asset <asset> <want-sha> <base-url> <line-label>:
# 0 = present/verified, 1 = missing or refused. The caller adds the fail-closed
# guidance; this function keeps the transport + digest logic in one place.
fetch_asset() {
    _asset="$1"; _want="$2"; _base="$3"; _label="$4"
    if [ -n "$LOCAL_DIR" ] && [ -f "$LOCAL_DIR/$_asset" ]; then
        echo "copying  $_asset"
        cp -f "$LOCAL_DIR/$_asset" "$DEST/$_asset" || return 1
    elif [ -f "$DEST/$_asset" ]; then
        echo "reusing  $_asset"
    else
        url="$_base/$_asset"
        echo "fetching $_asset"
        ok=0
        for base in "$_base" "$AOT_PACKS_PROXY/$_base"; do
            [ -n "$base" ] || continue
            if curl -fsSL --proto '=https' --proto-redir '=https' \
                    --retry 3 --retry-delay 2 --connect-timeout 30 \
                    -o "$DEST/$_asset.part" "$base/$_asset"; then
                ok=1
                break
            fi
            rm -f "$DEST/$_asset.part"
        done
        if [ "$ok" != "1" ]; then
            echo "ERROR: download failed: $url" >&2
            echo "  the mirror release '$_label' may not carry $_asset yet;" >&2
            echo "  fallback: download the asset from the release page (or the fork" >&2
            echo "  release) and re-run with --local <dir>" >&2
            return 1
        fi
        mv -f "$DEST/$_asset.part" "$DEST/$_asset" || return 1
    fi

    got="$(sha256_of "$DEST/$_asset")"
    if [ "$got" != "$_want" ]; then
        echo "ERROR: sha256 mismatch for $_asset" >&2
        echo "  expected $_want" >&2
        echo "  actual   $got" >&2
        rm -f "$DEST/$_asset"
        return 1
    fi
    echo "  sha256 OK"
    if ! verify_nativeaot_crypto_archive "$_asset"; then
        rm -f "$DEST/$_asset"
        return 1
    fi
    return 0
}

# verify_nativeaot_crypto_archive <asset>: check the OpenHarmony NativeAOT
# runtime pack's static crypto archive shape. The 12+ build ships the direct
# archive (FEATURE_DISTRO_AGNOSTIC_SSL=0: zero local_* shim wrappers and
# undefined OpenSSL symbols resolved by the app's static libssl/libcrypto).
# Legacy 11.x packs carry the dlopen shim (>=5 local_* wrappers). Reject
# malformed archives where neither shape is present. Skips with a warning when
# unzip/nm are unavailable.
verify_nativeaot_crypto_archive() {
    case "$1" in
        Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64.*) ;;
        *) return 0 ;;
    esac

    if ! command -v unzip >/dev/null 2>&1; then
        echo "  WARN: unzip not found; skipping the OpenSSL crypto archive check" >&2
        return 0
    fi
    nm_tool=""
    for candidate in llvm-nm nm; do
        if command -v "$candidate" >/dev/null 2>&1; then
            nm_tool="$candidate"
            break
        fi
    done
    if [ -z "$nm_tool" ]; then
        echo "  WARN: neither llvm-nm nor nm found; skipping the OpenSSL crypto archive check" >&2
        return 0
    fi

    tmpdir="$(mktemp -d 2>/dev/null || true)"
    if [ -z "$tmpdir" ]; then
        echo "  WARN: mktemp -d failed; skipping the OpenSSL crypto archive check" >&2
        return 0
    fi
    lib="$tmpdir/libSystem.Security.Cryptography.Native.OpenSsl.a"
    if ! unzip -p "$DEST/$1" \
            'runtimes/openharmony-arm64/native/libSystem.Security.Cryptography.Native.OpenSsl.a' \
            > "$lib" 2>/dev/null || [ ! -s "$lib" ]; then
        rm -rf "$tmpdir"
        echo "ERROR: cannot read libSystem.Security.Cryptography.Native.OpenSsl.a from $1" >&2
        return 1
    fi
    shim_count="$("$nm_tool" --defined-only "$lib" 2>/dev/null | grep -cE 'local_(EVP|SSL|X509)' || true)"
    undef_count="$("$nm_tool" -u "$lib" 2>/dev/null | grep -cE ' (SSL|X509|EVP|OPENSSL|ERR|BIO|CRYPTO|OSSL)_' || true)"
    rm -rf "$tmpdir"
    if [ "${shim_count:-0}" -ge 5 ]; then
        echo "  legacy OpenSSL dlopen shim OK ($shim_count/5 local_*(EVP|SSL|X509) symbols)"
        return 0
    fi
    if [ "${shim_count:-0}" -eq 0 ] && [ "${undef_count:-0}" -ge 1 ]; then
        echo "  direct OpenSSL crypto archive OK ($undef_count undefined OpenSSL symbols)"
        return 0
    fi
    echo "ERROR: $1 has neither a valid direct OpenSSL archive nor the legacy dlopen shim (local_*=$shim_count, undefined OpenSSL=$undef_count)" >&2
    echo "  expected FEATURE_DISTRO_AGNOSTIC_SSL=0 direct archive for OpenHarmony 12+" >&2
    return 1
}

if [ "$WANT_LIST" != 1 ]; then
    mkdir -p "$DEST"
fi

failed=0
for asset in $assets; do
    if ! asset_selected "$asset"; then
        _asset_rid="$(asset_host_rid "$asset")"
        if [ "$WANT_LIST" = 1 ]; then
            printf 'skip  %s (host %s)\n' "$asset" "$_asset_rid"
        else
            echo "skipping $asset (host pack for $_asset_rid, this host is ${HOST_RID:-unknown})"
        fi
        continue
    fi
    want="$(aot_pack_sha256 "$asset")"
    if [ -z "$want" ]; then
        echo "ERROR: no pinned sha256 for $asset (update aot_pack_sha256 in versions.env)" >&2
        failed=1
        continue
    fi
    if [ "$WANT_LIST" = 1 ]; then
        printf 'fetch %s\n' "$asset"
        continue
    fi
    fetch_asset "$asset" "$want" "$AOT_PACKS_BASE_URL" "$AOT_PACKS_TAG" || failed=1
done

if [ "$WANT_LIST" = 1 ]; then
    [ "$failed" = 0 ] || exit 1
    exit 0
fi

# A line does not have to mirror a host ilc for every RID (11.0.0 has only the
# OHOS device compiler). Say so instead of leaving the user wondering why the
# folder feed has no compiler for this machine.
if [ -n "$HOST_RID" ]; then
    case "$assets" in
        *"runtime.$HOST_RID.Microsoft.DotNet.ILCompiler."*) ;;
        *) echo "NOTE: $AOT_PACKS_VERSION has no host ilc for $HOST_RID; the SDK's stock host ilc is used" ;;
    esac
fi

if [ "$WANT_CROSSGEN2" = 1 ]; then
    cg_tag="$(crossgen2_packs_tag "$AOT_PACKS_VERSION")"
    cg_asset="$(crossgen2_pack_asset "$AOT_PACKS_VERSION")"
    cg_want="$(crossgen2_pack_sha256 "$cg_asset")"
    if [ -z "$cg_tag" ] || [ -z "$cg_asset" ] || [ -z "$cg_want" ]; then
        echo "ERROR: no Crossgen2 mirror for line '${AOT_PACKS_VERSION:-<unset>}'" >&2
        echo "  publish the pack (see crossgen2_packs_tag() in versions.env) or drop" >&2
        echo "  --crossgen2; PublishAot does not need it." >&2
        failed=1
    else
        : "${CROSSGEN2_BASE_URL:=https://github.com/${AOT_PACKS_REPO}/releases/download/${cg_tag}}"
        fetch_asset "$cg_asset" "$cg_want" "$CROSSGEN2_BASE_URL" "$cg_tag" || failed=1
    fi
fi

if [ "$failed" != "0" ]; then
    echo "one or more packs could not be fetched/verified" >&2
    exit 1
fi

# The stock SDK caches Microsoft.DotNet.ILCompiler/<version> (build integration) from
# nuget.org. NuGet resolves that cache entry before a package source, so a stale stock copy
# would silently bypass the mirror's OpenHarmony build integration (openharmony -> linux
# target OS, lld linker flavor, and the System.Net.Security.Native skip). Drop only that host
# package cache entry when it is the stock one; the next restore extracts the verified mirror
# asset from $DEST. A package that already carries the OpenHarmony patch is left untouched.
_host_asset="Microsoft.DotNet.ILCompiler.${AOT_PACKS_VERSION}.nupkg"
if [ -f "$DEST/$_host_asset" ]; then
    _host_cache="${NUGET_PACKAGES:-$HOME/.nuget/packages}/microsoft.dotnet.ilcompiler/${AOT_PACKS_VERSION}"
    if [ -d "$_host_cache" ] && ! grep -q openharmony "$_host_cache/build/Microsoft.NETCore.Native.Unix.targets" 2>/dev/null; then
        echo "removing stale stock host ILCompiler cache: $_host_cache"
        rm -rf "$_host_cache"
    fi
fi

cat <<EOF

NativeAOT packs for ${AOT_PACKS_VERSION} are in: $DEST
Add the folder as a NuGet source, for example a NuGet.config next to the project:

  <configuration>
    <packageSources>
      <clear />
      <add key="aot-packs" value="$DEST" />
      <add key="ohos-workload" value="<path to ohos-workload/.feed>" />
    </packageSources>
  </configuration>

or pass it per command: dotnet restore --source "$DEST"
EOF

#!/bin/sh
# ============================================================================
# install-dotnet-ohos.sh
# Install .NET (SDK or Runtime) on OpenHarmony from GitHub release artifacts
#
# Downloads from the ${GH_USER}/{sdk,runtime,aspnetcore}-ohos GitHub releases
# (version pins in versions.env; a local tar.gz or URL also works), extracts
# into $HOME/.dotnet, code-signs every ELF with a .codesign section, and
# persists DOTNET_ROOT/PATH.
#
# OpenHarmony only executes ELF binaries carrying a .codesign section
# (unsigned -> EACCES). The runtime/SDK tarballs are NOT pre-signed, so this
# script signs them with, in order of preference:
#   1) selfsign (deployed next to dotnet/dnx by this script, or on PATH; the C#
#      AOT self-sign tool in this directory)
#   2) binary-sign-tool from the OpenHarmony SDK / harmonybrew (fallback)
#
# binary-sign-tool ships inside the user's own OHOS SDK/harmonybrew install, so
# there is no single upstream artifact this repository can anchor a digest for.
# Set BINARY_SIGN_TOOL_SHA256=<hex> to pin the exact file that may be executed:
# it is verified before first use and a mismatch is fatal. Without the pin the
# fallback runs with a warning (selfsign remains the preferred path).
#
# Since 2026-08-26 the SDK embeds all OpenHarmony fixes (W^X, NUMA
# probe skip, TMPDIR shared memory, auto-codesign of build outputs), and the
# SDK tarball includes the ASP.NET Core runtime. Installing the SDK alone is
# sufficient for both building and running (including ASP.NET Core apps).
#
# Usage:
#   sh install-dotnet-ohos.sh                    # interactive: pick artifact
#   sh install-dotnet-ohos.sh sdk                # install latest SDK
#   sh install-dotnet-ohos.sh runtime            # install latest Runtime
#   sh install-dotnet-ohos.sh <local.tar.gz>     # install from local file
#   sh install-dotnet-ohos.sh <url>              # install from URL
#
# Options:
#   INSTALL_DIR=<dir>  override install dir (default $HOME/.dotnet)
#
# Verification (C2): every downloaded artifact (selfsign binary, SDK/runtime
# tarball, workload bundle) is sha256-verified before it is extracted or
# executed; downloads land in a mktemp file and only move into place after the
# digest matches. The expected digest comes from, in order:
#   1) an anchored pin (versions.env: SDK_TARBALL_SHA256 / RUNTIME_TARBALL_SHA256
#      / SELFSIGN_SHA256 / WORKLOAD_BUNDLE_SHA256 for the workload bundle asset
#      names pinned there), or an explicit env pin:
#        TARBALL_SHA256    the sdk/runtime tarball (also local-file installs)
#        WORKLOAD_SHA256   the workload bundle (explicit override of the
#                          WORKLOAD_BUNDLE_SHA256 anchor, e.g. for a newer
#                          bundle; a differing pin is reported as a warning)
#   2) for the pinned GitHub release URLs only, a same-release SHA256SUMS /
#      <asset>.sha256 / GitHub release digest (with a warning when no pin is set)
# An anchored workload-bundle digest is checked first and instead of the
# same-release evidence: a mismatching bundle is refused. WORKLOAD_BUNDLE_VERSION
# and WORKLOAD_BUNDLE_SHA256 in versions.env are refreshed with every bundle
# repackage (the rolling openharmony-workload-latest.tar.gz and the versioned
# openharmony-workload-<version>.tar.gz asset carry the same bytes at release time).
# A user-supplied URL is NEVER verified against same-origin evidence: it is
# refused unless an anchored digest is available, because an attacker who
# controls that host can replace the artifact and its checksum together.
# Plaintext http:// is refused outright, curl is restricted to https (including
# redirects) and wget is used only when it supports --https-only.
# ALLOW_UNVERIFIED=1 bypasses digest enforcement entirely (insecure; offline/
# legacy installs only) and prints a warning.
# Local tarballs are verified against TARBALL_SHA256 or a <file>.sha256 sidecar
# and are refused without one unless ALLOW_UNVERIFIED=1. A cached rolling
# workload bundle is re-verified before reuse and discarded when it cannot be.
# Release publishers should upload SHA256SUMS next to the artifacts (the
# ohos-full-build workflow does this for new releases) and update the anchored
# digests in versions.env — WORKLOAD_BUNDLE_VERSION/WORKLOAD_BUNDLE_SHA256 after
# every workload bundle repackage.
#
# Idempotent: safe to re-run (re-extract, re-sign, profile entries deduped).
# ============================================================================

set -u

# ------------------------------------------------------------------ config
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Version pins (release tags, asset names, GH account) live in versions.env.
# shellcheck source=versions.env
if [ ! -f "$SCRIPT_DIR/versions.env" ]; then
    printf 'ERROR: missing %s (run this script from the sdk-ohos repository)\n' \
        "$SCRIPT_DIR/versions.env" >&2
    exit 1
fi
. "$SCRIPT_DIR/versions.env"

# Release assets: <short-name>|<repo>|<release-tag>|<asset-file>. Short names
# "sdk"/"runtime" resolve through this table; asset names derive from the
# version pins in versions.env.
RELEASES="
  sdk|sdk-ohos|${SDK_RELEASE_TAG:-v${SDK_VERSION}-openharmony}|dotnet-sdk-${SDK_VERSION}-${RID}.tar.gz
  runtime|runtime-ohos|${RUNTIME_RELEASE_TAG:-v${RT_VERSION}-openharmony}|dotnet-runtime-${RT_VERSION}-${RID}.tar.gz
"
# aspnetcore runtime is embedded in the SDK since 2026-08-26; kept here for
# standalone runtime installs that also want ASP.NET Core.
ASPNETCORE_REPO="aspnetcore-ohos"
ASPNETCORE_TAG="${RUNTIME_RELEASE_TAG:-v${RT_VERSION}-openharmony}"
ASPNETCORE_FILE="aspnetcore-runtime-${RT_VERSION}-${RID}.tar.gz"

INSTALL_DIR="${INSTALL_DIR:-${HOME}/.dotnet}"
# Explicit opt-out from download verification (insecure; offline/legacy only).
ALLOW_UNVERIFIED="${ALLOW_UNVERIFIED:-0}"
# Explicit opt-out from a refused/absent workload failing the whole install:
# 1 = warn and continue without the OpenHarmony workload.
ALLOW_MISSING_WORKLOAD="${ALLOW_MISSING_WORKLOAD:-0}"

# OpenHarmony platform workload (${TFM}-openharmony<api>). Ships as a bundle
# (ohos-workload-<version>.tar.gz: manifests/ + feed/ + install-ohos-workload.sh)
# next to the SDK tarball. INSTALL_WORKLOAD=0 disables the step; WORKLOAD_BUNDLE
# points at a local bundle (directory or tarball); WORKLOAD_RELEASE_TAG selects the
# release whose assets are searched for the bundle; WORKLOAD_SHA256 pins a bundle
# digest explicitly (overrides the WORKLOAD_BUNDLE_SHA256 anchor). A refused/absent
# bundle (and a failed workload install) fails the installer;
# ALLOW_MISSING_WORKLOAD=1 downgrades that to a warning and continues without the
# workload.

info() { printf '==> %s\n' "$*"; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# ------------------------------------------------------------- temp cleanup
# Temp dirs (the downloaded SDK/runtime tarball, the extracted workload bundle)
# are removed on every exit path: normal completion (explicit cleanup in main),
# die/exit and signals (EXIT/HUP/INT/TERM trap). The downloaded tarball is kept
# until its tar extraction has completed.
MAIN_TMP=""
WL_TMP=""
cleanup_tmp() {
    [ -z "$MAIN_TMP" ] || rm -rf "$MAIN_TMP"
    [ -z "$WL_TMP" ] || rm -rf "$WL_TMP"
    return 0
}
trap cleanup_tmp EXIT
trap 'cleanup_tmp; exit 1' HUP INT TERM

# ------------------------------------------------------------- find tools
# Signing preference (since 2026-09-06): selfsign FIRST (deployed next to
# dotnet/dnx at $INSTALL_DIR/selfsign, or found on PATH); binary-sign-tool is
# the fallback when selfsign is unavailable.
SELFSIGN=""
SIGN_TOOL=""

find_selfsign() {
    # 1) selfsign deployed parallel to dotnet/dnx in the install root
    if [ -x "${INSTALL_DIR}/selfsign" ]; then
        printf '%s\n' "${INSTALL_DIR}/selfsign"; return 0
    fi
    # 2) selfsign on PATH
    if command -v selfsign >/dev/null 2>&1; then
        command -v selfsign; return 0
    fi
    return 1
}

find_binary_sign_tool() {
    if command -v binary-sign-tool >/dev/null 2>&1; then
        command -v binary-sign-tool; return 0
    fi
    for p in \
        "${HOME}/.harmonybrew/bin/binary-sign-tool" \
        "${HOME}/.harmonybrew/opt/ohos-sdk/bin/binary-sign-tool" \
        "${HOME}/.harmonybrew/opt/ohos-sdk/toolchains/lib/binary-sign-tool" \
        "${HOME}/.harmonybrew/Cellar/ohos-sdk/"*/toolchains/lib/binary-sign-tool \
        "${HOME}/.harmonybrew/Cellar/ohos-sdk/"*/bin/binary-sign-tool
    do
        [ -x "$p" ] && { printf '%s\n' "$p"; return 0; }
    done
    return 1
}

has_codesign() { readelf -S "$1" 2>/dev/null | grep -q ".codesign"; }

sign_elf() { # f -> signs one ELF in place (selfsign preferred, then binary-sign-tool)
    f="$1"
    if [ -n "$SELFSIGN" ]; then
        # --force re-signs even when a .codesign section already exists:
        # shipped signatures may come from older tooling and are rejected by
        # the device (EPERM), so every ELF is rewritten with the current
        # device-verified algorithm.
        "$SELFSIGN" "$f" --force >/dev/null 2>&1
    else
        "$SIGN_TOOL" sign -inFile "$f" -outFile "$f" -selfSign 1 >/dev/null 2>&1
    fi
}

# ------------------------------------------------------------- download
# wget is only usable when it can refuse a https -> http downgrade; curl gets
# the equivalent --proto/--proto-redir flags below.
WGET_TLS_OPTS=""
if command -v wget >/dev/null 2>&1 && wget --help 2>&1 | grep -q -- '--https-only'; then
    WGET_TLS_OPTS="--https-only"
fi

download() { # url -> file
    url="$1"; out="$2"
    case "$url" in
        http://*)
            printf 'ERROR: refusing plaintext http:// URL: %s\n  use https:// or install from a local file\n' "$url" >&2
            return 1
            ;;
    esac
    info "downloading ${url}"
    if command -v curl >/dev/null 2>&1; then
        # https only, and a redirect may not downgrade the connection to http.
        # github.com release assets stall without a total timeout on some
        # networks (observed on device), so bound each attempt and retry
        # through the gh-proxy mirror before giving up.
        : "${OHOS_INSTALL_PROXY:=https://gh-proxy.com}"
        DL_URLS="$url"; DL_OK=0; DL_U=""
        case "$url" in
            https://github.com/*)
                if [ -n "$OHOS_INSTALL_PROXY" ]; then
                    if [ "${OHOS_INSTALL_PREFER_PROXY:-0}" = 1 ]; then
                        DL_URLS="$OHOS_INSTALL_PROXY/$url $url"
                    else
                        DL_URLS="$url $OHOS_INSTALL_PROXY/$url"
                    fi
                fi
                ;;
        esac
        for DL_U in $DL_URLS; do
            if curl -fsSL --proto '=https' --proto-redir '=https' \
                --retry 3 --retry-delay 2 --connect-timeout 30 --max-time 1800 \
                -o "$out" "$DL_U"; then
                DL_OK=1
                break
            fi
            rm -f "$out"
        done
        [ "$DL_OK" = 1 ] || return 1
    elif command -v wget >/dev/null 2>&1; then
        [ -n "$WGET_TLS_OPTS" ] || {
            printf 'ERROR: wget does not support --https-only; install curl or a wget that can refuse http redirects\n' >&2
            return 1
        }
        wget $WGET_TLS_OPTS --tries=3 --timeout=30 -O "$out" "$url" || return 1
    else
        printf 'ERROR: need curl (or wget with --https-only) to download\n' >&2; return 1
    fi
    [ -s "$out" ] || { printf 'ERROR: download produced empty file: %s\n' "$out" >&2; return 1; }
}

# ---------------------------------------------------------- verification (C2)
# sha256 + expected-digest helpers; see the Verification section in the header.
sha256_of() { # <file> -> hex on stdout
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | cut -d' ' -f1
    elif command -v openssl >/dev/null 2>&1; then
        openssl dgst -sha256 "$1" | sed 's/.*[ =]//'
    else
        return 1
    fi
}

verify_sha256() { # <file> <expected-hex> <what>
    VF_FILE="$1"; VF_WANT="$2"; VF_WHAT="$3"
    if [ -z "$VF_WANT" ]; then
        printf 'ERROR: no sha256 to verify %s against\n' "$VF_WHAT" >&2
        return 1
    fi
    VF_GOT="$(sha256_of "$VF_FILE")" || {
        printf 'ERROR: no sha256 tool (sha256sum/shasum/openssl) to verify %s\n' "$VF_WHAT" >&2
        return 1
    }
    VF_WANT="$(printf '%s' "$VF_WANT" | tr 'A-F' 'a-f')"
    if [ "$VF_GOT" != "$VF_WANT" ]; then
        printf 'ERROR: sha256 mismatch for %s\n  expected: %s\n  actual:   %s\n' \
            "$VF_WHAT" "$VF_WANT" "$VF_GOT" >&2
        return 1
    fi
    info "sha256 OK: ${VF_WHAT}"
    return 0
}

# ------------------------------------------------- binary-sign-tool (VBT)
# binary-sign-tool is the fallback signer (used for the selfsign bootstrap and
# when $INSTALL_DIR/selfsign could not be deployed). It ships inside the user's
# OpenHarmony SDK / harmonybrew installation, so there is no single upstream
# artifact this repository could pin a digest for; the tool is only as trusted
# as the SDK install it came from. When BINARY_SIGN_TOOL_SHA256 is set (the
# caller decided which SDK build to trust), the exact file is verified before it
# is executed and a mismatch is fatal; without it the fallback is used with a
# warning so the installer stays usable with arbitrary SDK builds.
verify_binary_sign_tool() { # <path> -> 0 verified-or-unpinned, 1 refused
    VBT_PATH="$1"
    if [ -z "$VBT_PATH" ] || [ ! -f "$VBT_PATH" ]; then
        printf 'ERROR: binary-sign-tool not found: %s\n' "$VBT_PATH" >&2
        return 1
    fi
    if [ ! -x "$VBT_PATH" ]; then
        printf 'ERROR: binary-sign-tool is not executable: %s\n' "$VBT_PATH" >&2
        return 1
    fi
    if [ -n "${BINARY_SIGN_TOOL_SHA256:-}" ]; then
        VBT_GOT="$(sha256_of "$VBT_PATH")" || {
            printf 'ERROR: no sha256 tool (sha256sum/shasum/openssl) to verify binary-sign-tool\n' >&2
            return 1
        }
        VBT_WANT="$(printf '%s' "$BINARY_SIGN_TOOL_SHA256" | tr 'A-F' 'a-f')"
        if [ "$VBT_GOT" != "$VBT_WANT" ]; then
            printf 'ERROR: binary-sign-tool sha256 mismatch: %s\n  expected: %s\n  actual:   %s\n' \
                "$VBT_PATH" "$VBT_WANT" "$VBT_GOT" >&2
            return 1
        fi
        info "binary-sign-tool verified against BINARY_SIGN_TOOL_SHA256"
    else
        warn_echo "WARN: binary-sign-tool is not pinned (set BINARY_SIGN_TOOL_SHA256=${VBT_PATH} hash to verify it before use)"
    fi
    return 0
}

fetch_text() { # <url> -> stdout; nonzero when unreachable
    FETCH_TMP="$(mktemp "${TMPDIR:-/tmp}/dotnet-sha.XXXXXX")" || return 1
    if download "$1" "$FETCH_TMP" >/dev/null 2>&1; then
        cat "$FETCH_TMP"; rm -f "$FETCH_TMP"; return 0
    fi
    rm -f "$FETCH_TMP"; return 1
}

# True when <url> is one of the release URLs derived from the version pins in
# versions.env (the GitHub account the fork releases live under). Same-release
# checksum evidence is only ever accepted from these; any other host needs an
# external anchor.
is_pinned_release_url() {
    case "$1" in
        "https://github.com/${GH_USER}/sdk-ohos/releases/download/"*)        return 0 ;;
        "https://github.com/${GH_USER}/runtime-ohos/releases/download/"*)    return 0 ;;
        "https://github.com/${GH_USER}/aspnetcore-ohos/releases/download/"*) return 0 ;;
    esac
    return 1
}

resolve_expected_sha256() { # <url> <asset-name> -> hex or empty
    RE_URL="$1"; RE_NAME="$2"
    is_pinned_release_url "$RE_URL" || {
        printf 'ERROR: refusing same-origin checksum evidence for a non-pinned URL: %s\n' "$RE_URL" >&2
        return 1
    }
    # 1) SHA256SUMS sibling in the same release
    if RE_TXT="$(fetch_text "${RE_URL%/*}/SHA256SUMS")"; then
        RE_SHA="$(printf '%s\n' "$RE_TXT" | awk -v a="$RE_NAME" '$NF == a || $NF == "*" a { print $1; exit }')"
        RE_SHA="$(printf '%s' "$RE_SHA" | grep -oE '^[0-9a-fA-F]{64}$' || true)"
        if [ -n "$RE_SHA" ]; then printf '%s' "$RE_SHA" | tr 'A-F' 'a-f'; return 0; fi
    fi
    # 2) <url>.sha256 sibling
    if RE_TXT="$(fetch_text "${RE_URL}.sha256")"; then
        RE_SHA="$(printf '%s\n' "$RE_TXT" | grep -oE '[0-9a-fA-F]{64}' | head -1 || true)"
        if [ -n "$RE_SHA" ]; then printf '%s' "$RE_SHA" | tr 'A-F' 'a-f'; return 0; fi
    fi
    # 3) GitHub API release-asset digest (same-release trust, like SHA256SUMS)
    case "$RE_URL" in
        https://github.com/*/releases/download/*)
            RE_REST="${RE_URL#https://github.com/}"
            RE_OWNER="${RE_REST%%/*}"; RE_REST="${RE_REST#*/}"
            RE_REPO="${RE_REST%%/*}"; RE_REST="${RE_REST#*/}"
            RE_REST="${RE_REST#releases/download/}"; RE_TAG="${RE_REST%%/*}"
            RE_TXT="$(fetch_text "https://api.github.com/repos/${RE_OWNER}/${RE_REPO}/releases/tags/${RE_TAG}")" || return 1
            # The API returns minified JSON: split the asset array on "},{" first.
            RE_LINE="$(printf '%s' "$RE_TXT" | tr -d ' \n' | sed 's/},{/}\n{/g' \
                | grep -F "\"name\":\"${RE_NAME}\"" | head -n 1 || true)"
            [ -n "$RE_LINE" ] || return 1
            RE_SHA="$(printf '%s' "$RE_LINE" | sed -n 's/.*"digest":"sha256:\([0-9a-f]\{64\}\).*/\1/p')"
            [ -n "$RE_SHA" ] || return 1
            printf '%s' "$RE_SHA"
            return 0
            ;;
    esac
    return 1
}

download_verified() { # <url> <out> <what> [expected-sha256] [anchored-sha256]
    DV_URL="$1"; DV_OUT="$2"; DV_WHAT="$3"; DV_SHA="${4:-}"; DV_ANCHOR="${5:-}"
    DV_TMP="$(mktemp "${TMPDIR:-/tmp}/dotnet-dl.XXXXXX")" || {
        printf 'ERROR: mktemp failed for %s\n' "$DV_WHAT" >&2; return 1
    }
    if ! download "$DV_URL" "$DV_TMP"; then
        rm -f "$DV_TMP"
        printf 'ERROR: download failed: %s\n' "$DV_URL" >&2
        return 1
    fi
    if [ -n "$DV_ANCHOR" ]; then
        # An anchored digest always wins: same-release checksums are not consulted.
        DV_SHA="$DV_ANCHOR"
    elif [ -z "$DV_SHA" ]; then
        if is_pinned_release_url "$DV_URL"; then
            DV_SHA="$(resolve_expected_sha256 "$DV_URL" "$(basename "$DV_URL")")" || DV_SHA=""
            if [ -n "$DV_SHA" ]; then
                warn_echo "WARN: no anchored sha256 pinned for $(basename "$DV_URL"); using the release's own checksum evidence"
            fi
        else
            printf 'ERROR: no anchored sha256 for %s\n  %s is not a pinned release URL, so a checksum from the same host is not trusted; set the matching *_SHA256 pin (see script header)\n' \
                "$DV_WHAT" "$DV_URL" >&2
        fi
    fi
    if [ -z "$DV_SHA" ]; then
        if [ "$ALLOW_UNVERIFIED" = "1" ]; then
            warn_echo "WARN: ALLOW_UNVERIFIED=1 — accepting unverified ${DV_WHAT}"
        else
            rm -f "$DV_TMP"
            printf 'ERROR: no sha256 available for %s\n  refusing unverified download: %s\n  Set the matching *_SHA256 pin (see script header) or ALLOW_UNVERIFIED=1 (insecure).\n' \
                "$DV_WHAT" "$DV_URL" >&2
            return 1
        fi
    else
        verify_sha256 "$DV_TMP" "$DV_SHA" "$DV_WHAT" || { rm -f "$DV_TMP"; return 1; }
    fi
    mv -f "$DV_TMP" "$DV_OUT" || { rm -f "$DV_TMP"; return 1; }
    return 0
}

verify_local_file() { # <file> <pin> <what-prefix> -> 0 verified/opted-out, 1 unavailable
    LF_FILE="$1"; LF_PIN="${2:-}"; LF_WHAT="$3"
    if [ -z "$LF_PIN" ] && [ -f "${LF_FILE}.sha256" ]; then
        LF_PIN="$(grep -oE '[0-9a-fA-F]{64}' "${LF_FILE}.sha256" | head -1 || true)"
        [ -z "$LF_PIN" ] || warn_echo "WARN: ${LF_FILE}.sha256 is same-source evidence; pin TARBALL_SHA256/WORKLOAD_SHA256 for an external anchor"
    fi
    if [ -z "$LF_PIN" ]; then
        if [ "$ALLOW_UNVERIFIED" = "1" ]; then
            warn_echo "WARN: ALLOW_UNVERIFIED=1 — accepting unverified ${LF_WHAT}"
            return 0
        fi
        printf 'ERROR: no sha256 for %s\n  add %s.sha256, or set the matching *_SHA256 pin, or ALLOW_UNVERIFIED=1 (insecure)\n' \
            "$LF_WHAT" "$LF_FILE" >&2
        return 1
    fi
    verify_sha256 "$LF_FILE" "$LF_PIN" "$LF_WHAT"
}

# ------------------------------------------------------- resolve artifact
RESOLVED_FILE=""
RESOLVED_URL=""
RESOLVED_ANCHOR=""
resolve_choice() { # "sdk"|"runtime"|local path|url
    arg="$1"
    case "$arg" in
        sdk)
            repo="sdk-ohos"; tag="${SDK_RELEASE_TAG:-v${SDK_VERSION}-openharmony}"; file="dotnet-sdk-${SDK_VERSION}-${RID}.tar.gz"
            RESOLVED_FILE="$file"
            RESOLVED_URL="https://github.com/${GH_USER}/${repo}/releases/download/${tag}/${file}"
            RESOLVED_ANCHOR="$(anchored_asset_sha256 "$file")"
            ;;
        runtime)
            repo="runtime-ohos"; tag="${RUNTIME_RELEASE_TAG:-v${RT_VERSION}-openharmony}"; file="dotnet-runtime-${RT_VERSION}-${RID}.tar.gz"
            RESOLVED_FILE="$file"
            RESOLVED_URL="https://github.com/${GH_USER}/${repo}/releases/download/${tag}/${file}"
            RESOLVED_ANCHOR="$(anchored_asset_sha256 "$file")"
            ;;
        http://*)
            die "insecure http:// URL refused: ${arg}
  use an https:// URL, or a local file (the installer verifies local tarballs against
  TARBALL_SHA256 or a <file>.sha256 sidecar)"
            ;;
        https://*)
            RESOLVED_FILE="$(basename "$arg")"
            RESOLVED_URL="$arg"
            # A URL the caller supplied is not a pinned release URL: its checksum
            # evidence must come from an anchor (versions.env or *_SHA256).
            RESOLVED_ANCHOR="$(anchored_asset_sha256 "$RESOLVED_FILE")"
            ;;
        *)
            [ -r "$arg" ] || die "tarball not readable: ${arg}
  (on OpenHarmony, files inside another app's sandbox — e.g. WeChat appdata — cannot
   be read; move the file to a readable location such as the Download folder first)"
            RESOLVED_FILE="$arg"
            RESOLVED_URL=""
            ;;
    esac
}

# ------------------------------------------------------------- extraction
# OpenHarmony's default tar (toybox) silently skips members it fails to write
# (it reports "bad symlink" for some PAX entries and leaves them out, e.g. the
# ref pack's analyzers/ subtree). Prefer Python's tarfile, which extracts
# exactly; fall back to tar with an explicit warning on toybox builds.
extract_tar_python() { # <archive> <dest> -> 0 on success
    python3 - "$1" "$2" <<'PY'
import sys, tarfile
t = tarfile.open(sys.argv[1], 'r:*')
try:
    t.extractall(sys.argv[2], filter='fully_trusted')
except TypeError:  # Python < 3.12 has no filter= parameter
    t.extractall(sys.argv[2])
PY
}

extract_tar() { # <archive> <dest> -> 0 on success
    ET_ARC="$1"; ET_DEST="$2"
    mkdir -p "$ET_DEST" || return 1
    if command -v python3 >/dev/null 2>&1; then
        if extract_tar_python "$ET_ARC" "$ET_DEST"; then
            return 0
        fi
        warn_echo "python3 extraction failed for $(basename "$ET_ARC"); falling back to tar"
    fi
    tar zxf "$ET_ARC" -C "$ET_DEST" || return 1
    case "$(tar --version 2>&1 | head -1)" in
        *toybox*)
            warn_echo "WARNING: $(tar --version 2>&1 | head -1) can silently skip members while extracting; install python3 (or use GNU tar) and re-run if files are missing: $(basename "$ET_ARC")"
            ;;
    esac
    return 0
}

# --------------------------------------------------------------- install
install_tarball() {
    tb="$1"
    info "extracting $(basename "$tb") -> ${INSTALL_DIR}"
    mkdir -p "$INSTALL_DIR" || die "cannot create ${INSTALL_DIR}"
    extract_tar "$tb" "$INSTALL_DIR" || die "tar extraction failed: ${tb}"
}

# ------------------------------------------------------------------ selfsign
# Deploy the device-side selfsign (NativeAOT single-file, C# AOT) next to
# dotnet/dnx in the install root so it is the preferred signer:
#   - $INSTALL_DIR is on PATH (setup_profile) -> `selfsign` resolves directly
#   - sign_all() picks it up automatically (it is an ELF under $INSTALL_DIR)
# Falls back gracefully: offline installs or missing release assets simply
# leave selfsign absent and binary-sign-tool is used instead.
# The selfsign asset lives in the sdk-ohos release, same tag as the SDK.
SDK_TAG="$(printf '%s\n' "$RELEASES" | sed -n 's/^ *sdk|sdk-ohos|\([^|]*\)|.*/\1/p' | head -n 1)"
SELFSIGN_URL="https://github.com/${GH_USER}/sdk-ohos/releases/download/${SDK_TAG}/${SELFSIGN_ASSET}"

# verify_selfsign_asset <file> -> 0 verified, 1 mismatch, 2 no anchored digest
# The signer is executed with the caller's privileges, so it must match the
# pinned digest before it is trusted.
verify_selfsign_asset() {
    VSA_PIN="$(anchored_asset_sha256 "$SELFSIGN_ASSET")"
    [ -n "$VSA_PIN" ] || return 2
    VSA_GOT="$(sha256_of "$1")" || return 2
    VSA_PIN="$(printf '%s' "$VSA_PIN" | tr 'A-F' 'a-f')"
    [ "$VSA_GOT" = "$VSA_PIN" ] || return 1
    return 0
}

# The deployed signer must itself carry .codesign before it can exec (unsigned
# ELF -> EACCES). Preference: a pre-signed release asset; otherwise bootstrap it
# with binary-sign-tool. If neither holds, remove it so sign_all() does not try
# to sign the whole tree with an un-runnable selfsign (which would fail every
# file and abort the install). Applies to pre-existing and just-deployed
# signers alike (a pre-existing unsigned selfsign used to be used as-is).
bootstrap_selfsign() {
    has_codesign "${INSTALL_DIR}/selfsign" && return 0
    if [ -n "$SIGN_TOOL" ]; then
        "$SIGN_TOOL" sign -inFile "${INSTALL_DIR}/selfsign" -outFile "${INSTALL_DIR}/selfsign" -selfSign 1 >/dev/null 2>&1 \
            && info "  bootstrapped .codesign on selfsign via binary-sign-tool" \
            || warn_echo "  WARN: could not bootstrap selfsign signature with binary-sign-tool"
    fi
    if ! has_codesign "${INSTALL_DIR}/selfsign"; then
        warn_echo "  WARN: deployed selfsign is unsigned and cannot be bootstrapped; removing it and falling back to binary-sign-tool"
        rm -f "${INSTALL_DIR}/selfsign"
    fi
}
deploy_selfsign() {
    if [ -x "${INSTALL_DIR}/selfsign" ]; then
        # Never execute a pre-existing signer without checking it against the pin.
        verify_selfsign_asset "${INSTALL_DIR}/selfsign"; VSA_RC=$?
        case "$VSA_RC" in
            0)
                info "selfsign already at ${INSTALL_DIR}/selfsign (sha256 verified)"
                bootstrap_selfsign
                return 0
                ;;
            1)
                warn_echo "  WARN: ${INSTALL_DIR}/selfsign does not match the pinned sha256; replacing it"
                rm -f "${INSTALL_DIR}/selfsign"
                ;;
            *)
                warn_echo "  WARN: no anchored sha256 for ${SELFSIGN_ASSET}; keeping the existing ${INSTALL_DIR}/selfsign"
                bootstrap_selfsign
                return 0
                ;;
        esac
    fi
    SELFSIGN_TMP="$(mktemp "${TMPDIR:-/tmp}/selfsign-ohos.XXXXXX")" || {
        warn_echo "  WARN: mktemp failed; cannot download selfsign"
        return 1
    }
    if ! download_verified "$SELFSIGN_URL" "$SELFSIGN_TMP" "selfsign (${SELFSIGN_ASSET})" "${SELFSIGN_SHA256:-}" "$(anchored_asset_sha256 "$SELFSIGN_ASSET")"; then
        rm -f "$SELFSIGN_TMP"
        warn_echo "  WARN: selfsign download/verification failed (offline or no sha256?); will use binary-sign-tool if present"
        return 1
    fi
    if ! file "$SELFSIGN_TMP" 2>/dev/null | grep -q "ELF"; then
        rm -f "$SELFSIGN_TMP"
        warn_echo "  WARN: downloaded selfsign is not an ELF (release asset missing?); using binary-sign-tool if present"
        return 1
    fi
    mv -f "$SELFSIGN_TMP" "${INSTALL_DIR}/selfsign" || { rm -f "$SELFSIGN_TMP"; return 1; }
    chmod +x "${INSTALL_DIR}/selfsign"
    info "deployed selfsign -> ${INSTALL_DIR}/selfsign (preferred signer, parallel to dotnet/dnx)"
    bootstrap_selfsign
}

# -------------------------------------------------------------- workload
# Installs the OpenHarmony platform workload so that ${TFM}-openharmony<api>
# projects build without DOTNETSDK_WORKLOAD_* environment variables.
# A refused/absent bundle (and a failed workload install) is a hard error:
# exiting 0 with no workload installed hides the failure from callers and CI.
# ALLOW_MISSING_WORKLOAD=1 downgrades that to a warning and continues.
workload_error() { # <message> -> 0 when opted out, 1 otherwise
    if [ "$ALLOW_MISSING_WORKLOAD" = "1" ]; then
        info "WARNING: $* (ALLOW_MISSING_WORKLOAD=1: continuing without the workload)"
        return 0
    fi
    printf 'ERROR: %s\n  set ALLOW_MISSING_WORKLOAD=1 to install without the OpenHarmony workload\n' "$*" >&2
    return 1
}

# ------------------------------------------------- workload bundle digest
# Effective digest resolution for the workload bundle (see the header):
#   1) WORKLOAD_SHA256          explicit caller pin; overrides the anchor below
#                               (a differing value is reported as a warning)
#   2) WORKLOAD_BUNDLE_SHA256   external anchor from versions.env, keyed by the
#                               exact bundle asset name (versioned + latest)
#   3) pinned release URLs only same-release SHA256SUMS / <asset>.sha256 / API
#                               digest, with the usual warning
# An anchored name whose bytes do not match is refused: the anchor is checked
# first and instead of the same-release evidence. Refresh
# WORKLOAD_BUNDLE_VERSION/WORKLOAD_BUNDLE_SHA256 with every bundle repackage.
# workload_anchor_sha256 <asset-file-name> -> anchor to enforce, or empty
# (empty when WORKLOAD_SHA256 is set: the caller pin replaces the anchor).
workload_anchor_sha256() {
    WAS_ANCHOR="$(anchored_asset_sha256 "$1" | tr 'A-F' 'a-f')"
    [ -z "$WAS_ANCHOR" ] && return 0
    if [ -n "${WORKLOAD_SHA256:-}" ]; then
        if [ "$(printf '%s' "$WORKLOAD_SHA256" | tr 'A-F' 'a-f')" != "$WAS_ANCHOR" ]; then
            warn_echo "WARN: WORKLOAD_SHA256 overrides WORKLOAD_BUNDLE_SHA256 for $1 (pinned: ${WAS_ANCHOR})"
        fi
        return 0
    fi
    printf '%s' "$WAS_ANCHOR"
}

# workload_expected_sha256 <asset-file-name> <url> -> effective digest, or empty.
# Used to re-verify a cached bundle without a download (anchor first, then the
# caller pin, then same-release evidence for pinned release URLs).
workload_expected_sha256() {
    WES_ANCHOR="$(workload_anchor_sha256 "$1")"
    if [ -n "$WES_ANCHOR" ]; then printf '%s' "$WES_ANCHOR"; return 0; fi
    if [ -n "${WORKLOAD_SHA256:-}" ]; then printf '%s' "$WORKLOAD_SHA256"; return 0; fi
    resolve_expected_sha256 "$2" "$1" || true
}

# download_workload_bundle <url> <out> <asset-file-name> <what>
# The anchored digest (when the asset name is pinned) is passed as the anchor so
# download_verified checks it instead of, and before, same-release evidence.
download_workload_bundle() {
    DWB_ANCHOR="$(workload_anchor_sha256 "$3")"
    DWB_WHAT="$4"
    if [ -n "$DWB_ANCHOR" ]; then
        DWB_WHAT="$4 (WORKLOAD_BUNDLE_SHA256 anchor)"
        info "verifying ${3} against the pinned WORKLOAD_BUNDLE_SHA256 anchor"
    fi
    download_verified "$1" "$2" "$DWB_WHAT" "${WORKLOAD_SHA256:-}" "$DWB_ANCHOR"
}

install_workload() {
    [ "${INSTALL_WORKLOAD:-1}" = "1" ] || { info "workload install skipped (INSTALL_WORKLOAD=0)"; return 0; }
    [ -x "${INSTALL_DIR}/dotnet" ] || { info "no dotnet in ${INSTALL_DIR}; skipping the workload"; return 0; }

    bundle="${WORKLOAD_BUNDLE:-}"
    WL_TMP=""
    tb=""
    asset=""
    rel_tag=""
    if [ -z "$bundle" ]; then
        # a bundle installed next to the SDK (or shipped with it); a local bundle
        # is only used after verification via <file>.sha256 / WORKLOAD_SHA256
        for pat in openharmony-workload ohos-workload; do
            [ -n "$tb" ] && break
            tb="$(ls "${INSTALL_DIR}"/workload/"$pat"-*.tar.gz 2>/dev/null | tail -1 || true)"
            if [ -z "$tb" ]; then
                tb="$(ls "${SCRIPT_DIR}"/"$pat"-*.tar.gz 2>/dev/null | tail -1 || true)"
            fi
            if [ -n "$tb" ]; then
                # the versions.env bundle anchor applies to a local copy of a pinned
                # bundle too; WORKLOAD_SHA256 still overrides it (workload_anchor_sha256)
                bpin="$(workload_anchor_sha256 "$(basename "$tb")")"
                [ -n "$bpin" ] || bpin="${WORKLOAD_SHA256:-}"
                if [ -f "${tb}.sha256" ] || [ -n "$bpin" ] || [ "$ALLOW_UNVERIFIED" = "1" ]; then
                    verify_local_file "$tb" "$bpin" "workload bundle $(basename "$tb")" || tb=""
                else
                    info "ignoring local workload bundle without checksum: $tb"
                    tb=""
                fi
            fi
        done
        if [ -z "$tb" ] && [ -z "${WORKLOAD_BUNDLE_VERSION:-}" ]; then
            # Rolling release with a stable asset name: no GitHub API needed (works without
            # gh and avoids anonymous rate limits). Cached for 7 days and re-verified
            # against its published digest before reuse. Skipped when versions.env
            # pins a versioned bundle: that asset is immutable and digest-anchored.
            latest_url="https://github.com/${GH_USER}/sdk-ohos/releases/download/workload-latest/openharmony-workload-latest.tar.gz"
            latest_tb="${INSTALL_DIR}/workload/openharmony-workload-latest.tar.gz"
            if [ -f "$latest_tb" ]; then
                latest_sha="$(workload_expected_sha256 "openharmony-workload-latest.tar.gz" "$latest_url")"
                if [ -z "$latest_sha" ] || ! verify_sha256 "$latest_tb" "$latest_sha" "cached workload bundle"; then
                    info "dropping cached workload bundle (no verifiable checksum)"
                    rm -f "$latest_tb"
                fi
            fi
            if [ ! -f "$latest_tb" ] || [ -n "$(find "$latest_tb" -mtime +7 2>/dev/null)" ]; then
                mkdir -p "${INSTALL_DIR}/workload"
                if curl -fsIL --connect-timeout 20 "$latest_url" >/dev/null 2>&1; then
                    download_workload_bundle "$latest_url" "$latest_tb" "openharmony-workload-latest.tar.gz" \
                        "workload bundle (workload-latest)" \
                        || rm -f "$latest_tb"
                fi
            fi
            [ -f "$latest_tb" ] && tb="$latest_tb"
        fi
        if [ -z "$tb" ]; then
            # Look for a published bundle: an explicit workload release first, then the
            # newest workload-* release (the workload has its own version line), then the
            # release the SDK came from. A versioned workload release is a plain GitHub
            # release hosting openharmony-workload-<version>.tar.gz.
            wtags=""
            [ -n "${WORKLOAD_RELEASE_TAG:-}" ] && wtags="$WORKLOAD_RELEASE_TAG"
            if [ -z "$wtags" ] && [ -n "${WORKLOAD_BUNDLE_VERSION:-}" ]; then
                wtags="workload-${WORKLOAD_BUNDLE_VERSION}"
            fi
            if [ -z "$wtags" ]; then
                wtags="$(curl -fsSL "https://api.github.com/repos/${GH_USER}/sdk-ohos/releases?per_page=50" 2>/dev/null \
                         | grep -o '"tag_name": *"workload-[^"]*"' | head -1 \
                         | sed -E 's/.*"(workload-[^"]*)".*/\1/' || true)"
            fi
            sdk_tag="$(printf '%s' "${RESOLVED_URL:-}" | sed -nE 's|.*/releases/download/([^/]+)/.*|\1|p')"
            sdk_tag="${sdk_tag:-v${SDK_VERSION}-ohos}"
            wtags="$wtags $sdk_tag"
            for tag in $wtags; do
                [ -n "$asset" ] && break
                assets="$(curl -fsSL "https://api.github.com/repos/${GH_USER}/sdk-ohos/releases/tags/${tag}" 2>/dev/null || true)"
                for pat in openharmony-workload ohos-workload; do
                    [ -n "$asset" ] && break
                    asset="$(printf '%s' "$assets" | grep -o '"name": *"'"$pat"'-[^"]*\.tar\.gz"' | head -1 \
                             | sed -E 's/.*"('"$pat"'-[^"]*\.tar\.gz)".*/\1/')"
                    [ -n "$asset" ] && rel_tag="$tag"
                done
            done
            if [ -n "$asset" ]; then
                mkdir -p "${INSTALL_DIR}/workload"
                tb="${INSTALL_DIR}/workload/${asset}"
                wurl="https://github.com/${GH_USER}/sdk-ohos/releases/download/${rel_tag}/${asset}"
                if [ -f "$tb" ]; then
                    wsha="$(workload_expected_sha256 "$asset" "$wurl")"
                    if [ -z "$wsha" ] || ! verify_sha256 "$tb" "$wsha" "cached workload bundle $asset"; then
                        info "dropping cached workload bundle $asset (no verifiable checksum)"
                        rm -f "$tb"
                    fi
                fi
                if [ ! -f "$tb" ]; then
                    download_workload_bundle "$wurl" "$tb" "$asset" "workload bundle $asset" || tb=""
                fi
            fi
        fi
        if [ -n "$tb" ]; then
            WL_TMP="$(mktemp -d)"
            if ! extract_tar "$tb" "$WL_TMP"; then
                rm -rf "$WL_TMP"; WL_TMP=""
                workload_error "could not extract workload bundle $tb"
                return $?
            fi
            bundle="$(find "$WL_TMP" -mindepth 1 -maxdepth 1 -type d | head -1)"
        fi
    fi

    if [ -z "$bundle" ]; then
        workload_error "no workload bundle found (set WORKLOAD_BUNDLE=<dir|tar.gz> to install the OpenHarmony workload)"
        return $?
    fi
    if [ -f "$bundle" ]; then
        # local bundle handed to the installer: anchor by name first, then WORKLOAD_SHA256
        fpin="$(workload_anchor_sha256 "$(basename "$bundle")")"
        [ -n "$fpin" ] || fpin="${WORKLOAD_SHA256:-}"
        if ! verify_local_file "$bundle" "$fpin" "workload bundle $(basename "$bundle")"; then
            workload_error "refusing unverified workload bundle $bundle"
            return $?
        fi
        WL_TMP="$(mktemp -d)"
        if ! extract_tar "$bundle" "$WL_TMP"; then
            rm -rf "$WL_TMP"; WL_TMP=""
            workload_error "could not extract workload bundle $bundle"
            return $?
        fi
        bundle="$(find "$WL_TMP" -mindepth 1 -maxdepth 1 -type d | head -1)"
    fi

    info "installing the OpenHarmony platform workload from ${bundle}"
    dry=""
    [ "${WORKLOAD_DRY_RUN:-0}" = "1" ] && dry="--dry-run"
    if sh "${bundle}/install-ohos-workload.sh" $dry --dotnet "${INSTALL_DIR}/dotnet" "$bundle"; then
        info "workload installed (dotnet workload list)"
        [ -n "$WL_TMP" ] && { rm -rf "$WL_TMP"; WL_TMP=""; }
        return 0
    fi
    [ -n "$WL_TMP" ] && { rm -rf "$WL_TMP"; WL_TMP=""; }
    workload_error "OpenHarmony workload installation failed"
    return $?
}

# ------------------------------------------------------------------ cxx runtime
# The NativeAOT toolchain (ilc) links GNU libstdc++.so.6 + libgcc_s.so.1 which the
# device (HarmonyOS) does not ship (it only has LLVM libc++). The ILCompiler pack
# carries both under its tools/ dir; deploy them to a location the dynamic loader
# finds (system /lib when writable, else $INSTALL_DIR/lib + LD_LIBRARY_PATH).
deploy_cxx_runtime() {
    # find libstdc++/libgcc shipped anywhere in the install (ILCompiler pack tools/)
    STDCPP=""
    LIBGCC=""
    while IFS= read -r f; do
        case "$f" in
            *libstdc++.so.6) STDCPP="$f" ;;
            *libgcc_s.so.1)  LIBGCC="$f" ;;
        esac
    done <<EOF
$(find "$INSTALL_DIR" -name 'libstdc++.so.6' -o -name 'libgcc_s.so.1' 2>/dev/null)
EOF
    [ -n "$STDCPP" ] || { info "no libstdc++/libgcc found in install (ILCompiler pack not present)"; return 0; }

    info "deploying C++ runtime for device-side NativeAOT (ilc)"
    if [ -w /lib ]; then
        cp -f "$STDCPP" /lib/libstdc++.so.6 && cp -f "$LIBGCC" /lib/libgcc_s.so.1 \
            && info "  installed libstdc++.so.6 + libgcc_s.so.1 -> /lib" \
            || warn_echo "  WARN: could not write /lib; falling back to \$INSTALL_DIR/lib"
    fi
    if [ ! -f /lib/libstdc++.so.6 ]; then
        mkdir -p "$INSTALL_DIR/lib"
        cp -f "$STDCPP" "$INSTALL_DIR/lib/libstdc++.so.6"
        cp -f "$LIBGCC" "$INSTALL_DIR/lib/libgcc_s.so.1"
         info "  installed to \$INSTALL_DIR/lib (add to LD_LIBRARY_PATH if ilc still can't load)"
    fi
}
warn_echo() { printf '%s\n' "$*" >&2; }

# ------------------------------------------------------------------ hostpolicy
# CoreCLR-based tools without a runtimeconfig (e.g. the single-file ilc) resolve
# as self-contained and look for libhostpolicy.so at the DOTNET_ROOT root; the
# shared-framework layout keeps it under shared/Microsoft.NETCore.App/<ver>/,
# which the root lookup misses (device FAIL exit 131, round-15). Mirror the
# Linux SDK behavior by making it reachable from the install root.
deploy_hostpolicy() {
    HP=""
    while IFS= read -r f; do
        case "$f" in
            *shared/Microsoft.NETCore.App/*/libhostpolicy.so) HP="$f"; break ;;
        esac
    done <<EOF
$(find "$INSTALL_DIR" -name 'libhostpolicy.so' 2>/dev/null)
EOF
    [ -n "$HP" ] || { info "no libhostpolicy.so found (runtime/SDK shared framework absent)"; return 0; }
    if [ ! -f "$INSTALL_DIR/libhostpolicy.so" ]; then
        cp -f "$HP" "$INSTALL_DIR/libhostpolicy.so" \
            && info "deployed libhostpolicy.so -> $INSTALL_DIR/ (DOTNET_ROOT hostpolicy resolution)" \
            || warn_echo "  WARN: could not deploy libhostpolicy.so"
    else
        info "libhostpolicy.so already at $INSTALL_DIR/"
    fi
}

sign_all() {
    info "signing ELF binaries (.codesign) ..."
    CNTFILE="${TMPDIR:-/tmp}/dotnet-sign-cnt.$$"
    printf '0 0 0\n' > "$CNTFILE"
    # Read the 4-byte ELF magic directly. The host `file` utility can hang on
    # OpenHarmony filesystems (and is not guaranteed to exist on device).
    ELF_MAGIC="$(printf '\177ELF')"
    find "$INSTALL_DIR" -type f 2>/dev/null | while IFS= read -r f; do
        [ "$(head -c 4 "$f" 2>/dev/null)" = "$ELF_MAGIC" ] || continue
        # Never re-sign the preferred signer itself: when selfsign is used it
        # lives in $INSTALL_DIR, and this loop would invoke it on its own file -
        # the in-place rewrite of a running executable fails (ETXTBSY), which
        # makes sign_all die on the shipped selfsign asset.
        if [ -n "$SELFSIGN" ] && [ "$f" = "$SELFSIGN" ]; then
            read -r s k d < "$CNTFILE"
            printf '%d %d %d\n' "$s" "$((k + 1))" "$d" > "$CNTFILE"
            continue
        fi
        read -r s k d < "$CNTFILE"
        # Re-sign unconditionally: shipped signatures may be from older
        # tooling and rejected by the device (EPERM). selfsign --force
        # rewrites them with the current algorithm.
        if sign_elf "$f" >/dev/null 2>&1; then
            printf '%d %d %d\n' "$((s + 1))" "$k" "$d" > "$CNTFILE"
        else
            printf 'WARN: signing failed: %s\n' "$f" >&2
            printf '%d %d %d\n' "$s" "$k" "$((d + 1))" > "$CNTFILE"
        fi
    done
    read -r SIGNED SKIPPED FAILED < "$CNTFILE"
    rm -f "$CNTFILE"
    info "signing done: signed=${SIGNED} already_signed=${SKIPPED} failed=${FAILED}"
    [ "$FAILED" -eq 0 ] || die "some binaries could not be signed"
}

setup_profile() {
    pf="$1"
    [ -f "$pf" ] || return 0
    if grep -q 'export DOTNET_ROOT=' "$pf" 2>/dev/null; then
        grep -q 'export TMPDIR=' "$pf" 2>/dev/null || cat >> "$pf" <<EOF

# OpenHarmony sandbox: /tmp is read-only; the runtime reads TMPDIR via Path.GetTempPath().
export TMPDIR="\${TMPDIR:-\$HOME/.tmp}"
mkdir -p "\$TMPDIR" 2>/dev/null || true
EOF
        grep -q 'ICU_DATA' "$pf" 2>/dev/null || cat >> "$pf" <<EOF
# Full globalization: point ICU at the installed or system ICU data directory when present.
if [ -z "\${ICU_DATA:-}" ]; then
    _icu_release=""
    if command -v param >/dev/null 2>&1; then
        _icu_api="\$(param get const.ohos.apiversion 2>/dev/null || true)"
        _icu_api="\${_icu_api%%.*}"
        case "\$_icu_api" in
            ""|*[!0-9]*) ;;
            *)
                if [ "\$_icu_api" -ge 11 ] && [ "\$_icu_api" -lt 23 ]; then
                    _icu_release="OpenHarmony-v6.0.0.1-Release"
                elif [ "\$_icu_api" -ge 23 ]; then
                    _icu_release="OpenHarmony-v6.1-Release"
                fi
                ;;
        esac
    fi
    for _icu_dir in \${_icu_release:+"\$DOTNET_ROOT/icu/\$_icu_release"} "\$DOTNET_ROOT/icu" "\$DOTNET_ROOT/icu/OpenHarmony-v6.1-Release" "\$DOTNET_ROOT/icu/OpenHarmony-v6.0.0.1-Release" /system/usr/icu; do
        if [ -f "\$_icu_dir/icudt72l.dat" ] || [ -f "\$_icu_dir/icudt74l.dat" ]; then
            export ICU_DATA="\$_icu_dir/"
            break
        fi
    done
    unset _icu_release _icu_api _icu_dir
fi
EOF
        grep -q 'OpenHarmony ICU library path' "$pf" 2>/dev/null || cat >> "$pf" <<EOF
# OpenHarmony ICU library path: prefer libraries staged next to ICU_DATA.
if [ -n "\${ICU_DATA:-}" ]; then
    _icu_dir="\${ICU_DATA%/}"
    if [ -n "\$_icu_dir" ]; then
        if [ -f "\$_icu_dir/libhmicuuc.z.so" ] || [ -f "\$_icu_dir/libhmicui18n.z.so" ]; then
            case ":\${LD_LIBRARY_PATH:-}:" in
                *":\$_icu_dir:"*) ;;
                *) export LD_LIBRARY_PATH="\$_icu_dir\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" ;;
            esac
        fi
    fi
    unset _icu_dir
fi
EOF
        return 0
    fi
    cat >> "$pf" <<EOF

# .NET (OpenHarmony install)
export DOTNET_ROOT=\$HOME/.dotnet
export PATH=\$PATH:\$DOTNET_ROOT:\$DOTNET_ROOT/tools
# OpenHarmony sandbox: /tmp is read-only; the runtime reads TMPDIR via Path.GetTempPath().
export TMPDIR="\${TMPDIR:-\$HOME/.tmp}"
mkdir -p "\$TMPDIR" 2>/dev/null || true
# Full globalization: point ICU at the installed or system ICU data directory when present.
if [ -z "\${ICU_DATA:-}" ]; then
    _icu_release=""
    if command -v param >/dev/null 2>&1; then
        _icu_api="\$(param get const.ohos.apiversion 2>/dev/null || true)"
        _icu_api="\${_icu_api%%.*}"
        case "\$_icu_api" in
            ""|*[!0-9]*) ;;
            *)
                if [ "\$_icu_api" -ge 11 ] && [ "\$_icu_api" -lt 23 ]; then
                    _icu_release="OpenHarmony-v6.0.0.1-Release"
                elif [ "\$_icu_api" -ge 23 ]; then
                    _icu_release="OpenHarmony-v6.1-Release"
                fi
                ;;
        esac
    fi
    for _icu_dir in \${_icu_release:+"\$DOTNET_ROOT/icu/\$_icu_release"} "\$DOTNET_ROOT/icu" "\$DOTNET_ROOT/icu/OpenHarmony-v6.1-Release" "\$DOTNET_ROOT/icu/OpenHarmony-v6.0.0.1-Release" /system/usr/icu; do
        if [ -f "\$_icu_dir/icudt72l.dat" ] || [ -f "\$_icu_dir/icudt74l.dat" ]; then
            export ICU_DATA="\$_icu_dir/"
            break
        fi
    done
    unset _icu_release _icu_api _icu_dir
fi
# OpenHarmony ICU library path: prefer libraries staged next to ICU_DATA.
if [ -n "\${ICU_DATA:-}" ]; then
    _icu_dir="\${ICU_DATA%/}"
    if [ -n "\$_icu_dir" ]; then
        if [ -f "\$_icu_dir/libhmicuuc.z.so" ] || [ -f "\$_icu_dir/libhmicui18n.z.so" ]; then
            case ":\${LD_LIBRARY_PATH:-}:" in
                *":\$_icu_dir:"*) ;;
                *) export LD_LIBRARY_PATH="\$_icu_dir\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" ;;
            esac
        fi
    fi
    unset _icu_dir
fi
EOF
    info "env vars added to ${pf}"
}

# ------------------------------------------------------------------- main
# prerequisite tools
for tool in tar file readelf mktemp; do
    command -v "$tool" >/dev/null 2>&1 || die "required tool not found: $tool"
done
command -v python3 >/dev/null 2>&1 || \
    warn_echo "note: python3 not found; tar extraction on toybox systems can silently skip members"

# resolve artifact (default: sdk)
ARG="${1:-sdk}"
case "$ARG" in
    workload)
        install_workload
        exit $?
        ;;

    sdk|runtime|https://*)
        resolve_choice "$ARG"
        ;;
    *)
        resolve_choice "$ARG"
        ;;
esac

TARBALL=""
if [ -n "${RESOLVED_URL:-}" ]; then
    MAIN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/dotnet-ohos.XXXXXX")" || die "mktemp -d failed"
    TARBALL="$MAIN_TMP/$RESOLVED_FILE"
    download_verified "$RESOLVED_URL" "$TARBALL" "tarball $RESOLVED_FILE" "${TARBALL_SHA256:-}" "${RESOLVED_ANCHOR:-}" \
        || die "download failed or unverified: ${RESOLVED_URL}
  (set TARBALL_SHA256=<sha256>, or ALLOW_UNVERIFIED=1 to accept unverified — insecure)"
else
    TARBALL="$RESOLVED_FILE"
    verify_local_file "$TARBALL" "${TARBALL_SHA256:-}" "local tarball $(basename "$TARBALL")" \
        || die "refusing unverified local tarball: ${TARBALL}"
fi

install_tarball "$TARBALL"
# The downloaded tarball is only needed until extraction completes; remove it
# now (failures above/below are covered by the EXIT trap).
if [ -n "$MAIN_TMP" ]; then
    rm -rf "$MAIN_TMP"
    MAIN_TMP=""
fi
deploy_cxx_runtime
deploy_hostpolicy

# NativeAOT tools (selfsign) link GNU libstdc++/libgcc which, when /lib is not
# writable, live in $INSTALL_DIR/lib (see deploy_cxx_runtime). Make them
# findable for the signing pass below.
if [ -d "${INSTALL_DIR}/lib" ]; then
    export LD_LIBRARY_PATH="${INSTALL_DIR}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
fi

# sign tools: selfsign preferred, binary-sign-tool fallback.
# Probe binary-sign-tool first so deploy_selfsign can bootstrap with it;
# SELFSIGN is resolved after deployment (deployed copy wins over PATH).
SIGN_TOOL="$(find_binary_sign_tool || true)"
if [ -n "$SIGN_TOOL" ]; then
    verify_binary_sign_tool "$SIGN_TOOL" || die "refusing to use an unverified binary-sign-tool: ${SIGN_TOOL}"
    info "found binary-sign-tool: ${SIGN_TOOL} (fallback signer)"
fi
deploy_selfsign
SELFSIGN="$(find_selfsign || true)"
if [ -n "$SELFSIGN" ]; then
    info "using selfsign: ${SELFSIGN} (preferred signer)"
elif [ -n "$SIGN_TOOL" ]; then
    info "using binary-sign-tool: ${SIGN_TOOL}"
else
    die "no signing tool available: selfsign download failed and binary-sign-tool not found. Install harmonybrew/OHOS SDK or place selfsign on PATH (see selfsign.cs in this directory)"
fi

sign_all
setup_profile "${HOME}/.bashrc"
setup_profile "${HOME}/.zshrc"
setup_profile "${HOME}/.profile"

# ----------------------------------------------------------------- workload
install_workload || exit $?

# ----------------------------------------------------------------- verify
info "verifying ..."
export DOTNET_ROOT="$INSTALL_DIR"
export PATH="$PATH:$INSTALL_DIR:$INSTALL_DIR/tools"
if [ -x "$INSTALL_DIR/dotnet" ]; then
    "$INSTALL_DIR/dotnet" --list-runtimes || die "dotnet did not start"
    case "$ARG" in
        runtime) ;;
        *) "$INSTALL_DIR/dotnet" --list-sdks 2>/dev/null || true ;;
    esac
else
    die "dotnet binary not found after install (wrong tarball?)"
fi

info "DONE. .NET installed at ${INSTALL_DIR}"
info "  runtimes: dotnet --list-runtimes"
info "  sdks:     dotnet --list-sdks"
info "  env:      DOTNET_ROOT + PATH persisted in ~/.bashrc ~/.zshrc ~/.profile"
info "  NOTE: SDK installs include ASP.NET Core runtime (embedded since 2026-08-26)"

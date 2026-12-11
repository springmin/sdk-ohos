#!/bin/sh
# Run the parallel OpenSSL probes against an installed OpenHarmony .NET root.
#
# Usage:
#   sh run-crypto-probes.sh [--dotnet-root DIR] [--workers N] [--iterations N] [--no-tls]
#
# The 3.6.5 shim crashed with a jemalloc double free under concurrent RSA
# public-key export; this is the r4 regression gate for 3.5.10.
set -eu

ROOT="${DOTNET_ROOT:-$HOME/.dotnet}"
WORKERS=8
ITERATIONS=8
TLS=1
TLS_URL="https://api.github.com/"
RT_VERSION="${RT_VERSION:-}"

while [ $# -gt 0 ]; do
    case "$1" in
        --dotnet-root) ROOT="$2"; shift 2 ;;
        --workers) WORKERS="$2"; shift 2 ;;
        --iterations) ITERATIONS="$2"; shift 2 ;;
        --no-tls) TLS=0; shift ;;
        --tls-url) TLS_URL="$2"; shift 2 ;;
        --runtime-version) RT_VERSION="$2"; shift 2 ;;
        *) echo "unknown argument: $1" >&2; exit 2 ;;
    esac
done

[ -x "$ROOT/dotnet" ] || { echo "dotnet not found in $ROOT" >&2; exit 1; }
if [ -z "$RT_VERSION" ]; then
    RT_VERSION="$(ls -1 "$ROOT/shared/Microsoft.NETCore.App" 2>/dev/null | sort -V | tail -1)"
fi
[ -n "$RT_VERSION" ] || { echo "cannot determine the runtime version under $ROOT" >&2; exit 1; }
SHIM="$ROOT/shared/Microsoft.NETCore.App/$RT_VERSION/libSystem.Security.Cryptography.Native.OpenSsl.so"
[ -f "$SHIM" ] || { echo "crypto shim not found: $SHIM" >&2; exit 1; }

echo "== toolchain"
echo "root=$ROOT"
echo "shim=$SHIM"
strings "$SHIM" | grep -m1 "OpenSSL " || true
compiler_line="$(strings "$SHIM" | grep -m1 '^\$compiler:' || true)"
echo "$compiler_line"
case "$compiler_line" in
    *-DOPENSSL_PIC*) ;;
    *) echo "ERROR: the shim was built without OPENSSL_PIC (no-shared);" >&2
       echo "       parallel RSA keygen/export corrupts the heap." >&2
       exit 1 ;;
esac
# The lock is internal (the version script exports only the public
# CryptoNative_* ABI, so nm -D may not show CryptoNative_Lock). The
# exportpar probes below are the behavioral gate.
if nm -D --defined-only "$SHIM" 2>/dev/null | grep -q "CryptoNative_Lock"; then
    echo "crypto lock: CryptoNative_Lock exported"
else
    echo "crypto lock: internal (behavioral probe decides)"
fi

export DOTNET_ROOT="$ROOT"
export PATH="$ROOT:$PATH"
export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1

here="$(cd "$(dirname "$0")" && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ohos-crypto-probes.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
# Build from a scratch copy outside the repository: the test may run with a
# release SDK root whose version does not satisfy the repository's global.json.
out="$tmp/out"
src="$tmp/src"
mkdir -p "$src" "$out"
cp "$here/CryptoProbes.csproj" "$here/Program.cs" "$src/"
( cd "$src" && dotnet build CryptoProbes.csproj -c Release -o "$out" -v q --nologo )

run() {
    echo "== $*"
    dotnet "$out/CryptoProbes.dll" "$@"
}

run_repeated() { # <count> <args...>
    count="$1"; shift
    i=1
    while [ "$i" -le "$count" ]; do
        run "$@"
        i=$((i + 1))
    done
}

run info
run hashpar "$WORKERS"
# The published lock-free 3.5.10 shim hung or crashed in 6/6 exportpar 2 8
# runs; the locked shim passes 9/9 across this matrix.
run_repeated 3 exportpar 2 8
run_repeated 2 exportpar 8 8
run_repeated 2 keygenpar 2 4
run_repeated 2 x509par 8
if [ "$TLS" = 1 ]; then
    run tls "$TLS_URL"
fi

echo "crypto probes: PASS"

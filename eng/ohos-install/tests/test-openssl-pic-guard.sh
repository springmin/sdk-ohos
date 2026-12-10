#!/bin/sh
# Regression test for the OPENSSL_PIC guard in check-ohos-toolchain.sh.
#
# The 11.0.1 r4-r7 candidates were built from a `no-shared` OpenSSL that did
# not define OPENSSL_PIC; the static shim double-freed under parallel RSA
# keygen/export. The guard must reject a runtime tarball whose shim carries an
# OpenSSL compiler line without -DOPENSSL_PIC.
set -eu

here="$(cd "$(dirname "$0")" && pwd -P)"
guard="$here/../check-ohos-toolchain.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ohos-pic-guard.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

make_tarball() { # <out.tar.gz> <compiler-line>
    out="$1"
    compiler="$2"
    root="$tmp/tree.$$"
    rm -rf "$root"
    mkdir -p "$root/shared/Microsoft.NETCore.App/11.0.1"
    shim="$root/shared/Microsoft.NETCore.App/11.0.1/libSystem.Security.Cryptography.Native.OpenSsl.so"
    {
        printf 'OpenSSL 3.5.10 1 Dec 2026\n'
        printf '%s\n' "$compiler"
    } > "$shim"
    tar czf "$out" -C "$root" shared
    rm -rf "$root"
}

run_guard() { # <tarball>
    env \
        RT_VERSION=11.0.1 \
        OPENSSL_VERSION=3.5.10 \
        SDK_RELEASE_TAG=v11.0.101-openharmony-r8 \
        RUNTIME_RELEASE_TAG=v11.0.1-openharmony-r8 \
        sh "$guard" --runtime-tarball "$1"
}

pass_tar="$tmp/pass.tar.gz"
fail_tar="$tmp/fail.tar.gz"
make_tarball "$pass_tar" '$compiler: clang -fPIC -pthread -O3 -DOPENSSL_USE_NODELETE -DOPENSSL_PIC -DNDEBUG'
make_tarball "$fail_tar" '$compiler: clang -fPIC -pthread -O3 -DOPENSSL_USE_NODELETE -DNDEBUG'

run_guard "$pass_tar" >/dev/null
echo "PIC shim: accepted"

if run_guard "$fail_tar" >"$tmp/fail.log" 2>&1; then
    echo "ERROR: the guard accepted a shim without OPENSSL_PIC" >&2
    cat "$tmp/fail.log" >&2
    exit 1
fi
grep -q "without OPENSSL_PIC" "$tmp/fail.log" \
    || { echo "ERROR: failure did not name OPENSSL_PIC" >&2; cat "$tmp/fail.log" >&2; exit 1; }
echo "non-PIC shim: rejected"

echo "openssl-pic guard: PASS"

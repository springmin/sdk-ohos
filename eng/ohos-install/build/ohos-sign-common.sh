# ============================================================================
# ohos-sign-common.sh — pre-package ELF signing helpers (sourced fragment).
#
# Shared by build-ohos-all.sh (stages 1+3 sign the runtime/aspnetcore packs)
# and pack-sdk.sh (stage 4 signs the SDK shipping tarball), so the signing
# implementation exists exactly once. Sourced with `set -euo pipefail` active;
# no side effects at source time. The caller must define info()/die() and
# provide SCRIPT_DIR (the build/ directory holding sign-ohos-pre.py), WORK,
# SDK_REPO and RUNTIME_REPO (DOTNET is an optional override).
# ============================================================================

# Pinned at the versions.env 3.5 LTS line; the shim strings come from the
# source-built static OpenSSL and must match this value.
OPENSSL_VERSION="${OPENSSL_VERSION:-3.5.10}"

# sign every ELF inside a .nupkg (OpenHarmony .codesign) — idempotent (skips signed)
ensure_selfsign() {
  local selfsign="$WORK/selfsign"
  if [ ! -x "$selfsign" ]; then
    info "building selfsign (sdk eng/ohos-install)..."
    local dotnet_bin="${DOTNET:-$RUNTIME_REPO/.dotnet/dotnet}"
    (cd "$SDK_REPO/eng/ohos-install" && \
      "$dotnet_bin" publish selfsign.csproj -c Release -r linux-x64 -p:PublishAot=true \
        -o "$WORK/selfsign-out") 2>&1 | tail -1 || die "selfsign build failed"
    cp -f "$WORK/selfsign-out/selfsign" "$selfsign" && chmod +x "$selfsign"
  fi
  SELFSIGN_BIN="$selfsign"
}

# sign every ELF in the given nupkg/tar.gz/dir (device needs .codesign on all
# loaded ELF). Moved from install-dotnet-ohos.sh sign_all() to pre-package time.
sign_all() {
  ensure_selfsign
  python3 "$SCRIPT_DIR/sign-ohos-pre.py" "$SELFSIGN_BIN" "$@" || die "signing failed"
}

# verify_static_crypto_shim <shim> <label>
#
# The OpenHarmony shared crypto shim must be the source-built static OpenSSL
# 3.5.10 library, not the reference pack's old dlopen shim. The full build used
# to package the reference copy in the runtime pack/SDK; this check is the
# guard for the replacement step and the stage-4 SDK assertion.
verify_static_crypto_shim() {
  local shim="$1" label="$2" size="" strings_file="" symbols_file="" nm_tool=""
  [ -f "$shim" ] || die "$label: crypto shim missing: $shim"
  size="$(stat -c%s "$shim" 2>/dev/null || echo 0)"
  [ "${size:-0}" -gt 1000000 ] \
    || die "$label: crypto shim is only $size B; expected the static OpenSSL build (>1 MB), not the dlopen shim"
  strings_file="$WORK/.crypto-shim-strings.$$"
  symbols_file="$WORK/.crypto-shim-symbols.$$"
  strings "$shim" > "$strings_file" 2>/dev/null || true
  if ! grep -q "OpenSSL $OPENSSL_VERSION" "$strings_file"; then
    rm -f "$strings_file" "$symbols_file"
    die "$label: crypto shim does not carry OpenSSL $OPENSSL_VERSION"
  fi
  if readelf -d "$shim" 2>/dev/null | grep -E 'NEEDED.*(libssl|libcrypto)'; then
    rm -f "$strings_file" "$symbols_file"
    die "$label: crypto shim links OpenSSL dynamically instead of statically"
  fi
  for candidate in llvm-nm nm; do
    if command -v "$candidate" >/dev/null 2>&1; then nm_tool="$candidate"; break; fi
  done
  if [ -z "$nm_tool" ] && [ -n "${OHOS_NDK_HOME:-}" ] && [ -x "$OHOS_NDK_HOME/native/llvm/bin/llvm-nm" ]; then
    nm_tool="$OHOS_NDK_HOME/native/llvm/bin/llvm-nm"
  fi
  if [ -n "$nm_tool" ]; then
    "$nm_tool" -D --defined-only "$shim" > "$symbols_file" 2>/dev/null || true
    if ! grep -q 'CryptoNative_' "$symbols_file"; then
      rm -f "$strings_file" "$symbols_file"
      die "$label: crypto shim has no CryptoNative_ entry points"
    fi
    if grep -q 'CryptoNative_Lock' "$symbols_file"; then
      rm -f "$strings_file" "$symbols_file"
      die "$label: crypto shim exports CryptoNative_Lock (the global crypto lock must be gone)"
    fi
  else
    info "WARN: $label: no nm/llvm-nm available; skipped the lock export check"
  fi
  rm -f "$strings_file" "$symbols_file"
  info "static crypto shim OK ($label, $size B, OpenSSL $OPENSSL_VERSION, no global lock)"
}

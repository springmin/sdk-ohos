#!/usr/bin/env bash
# ============================================================================
# test-packsplit-equivalence.sh — stage-4 split equivalence harness.
#
# Runs the ORIGINAL monolith (a pre-split revision of eng/ohos-install/build/
# build-ohos-all.sh) and the SPLIT pipeline (build-ohos-all.sh + pack-sdk.sh +
# ohos-sign-common.sh) with --stage-only=4 against a stubbed SDK/runtime/
# aspnetcore checkout, and compares exit codes, stdout/stderr, the appended
# build log and the exact tool-invocation trace written by the stubs.
#
# Usage: bash eng/ohos-install/tests/test-packsplit-equivalence.sh
# Env:
#   OHOS_PACKSPLIT_WT    worktree with the split scripts (default: this repo)
#   OHOS_PACKSPLIT_BASE  scratch dir, RECREATED at startup
#                        (default: ${TMPDIR:-/tmp}/ohos-packsplit-sim)
#   OHOS_PACKSPLIT_OLD   pre-split revision (default: b2b79e27d9)
#
# NOTE: the harness must not live inside $BASE - it recreates $BASE at startup.
#
# Re-baselined (2026-10-03): `no-tarball` (STUB_SDK_NO_TARBALL=1: the stub SDK
# build succeeds without a shipping tarball) is fail-closed in both pipelines.
# The monolith exited 1 only because the false `[ -n "$sdk_tb" ]` guard was the
# tail of stage4 under set -e; when the selfsign stage was appended after that
# guard the abort silently became exit 0. pack-sdk.sh now fails explicitly
# ("no ... shipping tarball"), so the case is part of the suite and norm()
# drops only that diagnostic line (exit code and stub trace still compared).
# ============================================================================
set -uo pipefail

SELF_DIR="$(cd "$(dirname "$0")" && pwd)"
WT="${OHOS_PACKSPLIT_WT:-$(git -C "$SELF_DIR" rev-parse --show-toplevel)}"
BASE="${OHOS_PACKSPLIT_BASE:-${TMPDIR:-/tmp}/ohos-packsplit-sim}"
OLD_REF="${OHOS_PACKSPLIT_OLD:-b2b79e27d9}"   # feature/openharmony tip before the stage-4 split

[ -n "$BASE" ] && [ "$BASE" != "/" ] || { echo "FATAL: refusing BASE='$BASE'" >&2; exit 2; }
git -C "$WT" cat-file -e "$OLD_REF:eng/ohos-install/build/build-ohos-all.sh" 2>/dev/null || {
    echo "FATAL: $WT has no eng/ohos-install/build/build-ohos-all.sh at $OLD_REF" >&2
    echo "       enter a clone that contains that revision, or set OHOS_PACKSPLIT_OLD." >&2
    exit 2
}

cd "$(dirname "$BASE")" || exit 2
rm -rf "$BASE"
mkdir -p "$BASE"

# ---- shared fake checkouts (stage0 requirements) -----------------------------
for repo in sdk-repo runtime-repo ascore-repo; do
  mkdir -p "$BASE/$repo"
  git -C "$BASE/$repo" init -q
done
mkdir -p "$BASE/ndk" "$BASE/openssl/lib" "$BASE/icu/lib"
: > "$BASE/openssl/lib/libcrypto.a"

# Stage-4 injects the fork RID graph into the bootstrap SDK(s) installed under
# .dotnet/sdk before build.sh. Seed the fake SDK repo with the eng graph and
# stale portable/legacy graphs, including one SDK that only has the portable
# file, so the split pipeline's injection can be asserted below.
mkdir -p "$BASE/sdk-repo/eng" \
         "$BASE/sdk-repo/.dotnet/sdk/11.0.100" \
         "$BASE/sdk-repo/.dotnet/sdk/11.0.100-rc.1"
cp "$WT/eng/PortableRuntimeIdentifierGraph.openharmony.json" \
   "$BASE/sdk-repo/eng/PortableRuntimeIdentifierGraph.openharmony.json"
printf '{"runtimes":{}}\n' > "$BASE/sdk-repo/.dotnet/sdk/11.0.100/PortableRuntimeIdentifierGraph.json"
printf '{"runtimes":{}}\n' > "$BASE/sdk-repo/.dotnet/sdk/11.0.100/RuntimeIdentifierGraph.json"
printf '{"runtimes":{}}\n' > "$BASE/sdk-repo/.dotnet/sdk/11.0.100-rc.1/PortableRuntimeIdentifierGraph.json"

# Stage-4 now embeds both API-band ICU asset sets from the pinned workload
# bundle into the SDK tarball; give the stubbed build a valid fixture bundle so
# the real helper runs and the differential remains about packaging flow.
python3 - "$BASE/icu-bundle" "$BASE/openharmony-workload-test.tar.gz" <<'PY'
import hashlib, os, struct, sys, tarfile
root, out = sys.argv[1:3]
releases = {
    "OpenHarmony-v6.0.0.1-Release": ("72.1", "icudt72l.dat", b"icu72"),
    "OpenHarmony-v6.1-Release": ("74.2", "icudt74l.dat", b"icu74"),
}
elf = bytearray(64)
elf[0:4] = b"\x7fELF"
elf[4], elf[5], elf[6] = 2, 1, 1
struct.pack_into("<H", elf, 18, 183)
for release, (version, data_name, data) in releases.items():
    d = os.path.join(root, "icu", release)
    os.makedirs(d, exist_ok=True)
    # sdk-icu-layout refresh-signed requires the signed ELF marker after the
    # stage-4 signing hook; carry it in the synthetic fixture so the real
    # refresh-signed step succeeds in both pipelines.
    signed_elf = bytes(elf) + b".codesign\x00"
    files = {"libhmicuuc.z.so": signed_elf, "libhmicui18n.z.so": signed_elf, data_name: data}
    lines = ["info|%s|%s|%s" % (version, release, data_name)]
    for kind, name, cls, machine in (
        ("lib", "libhmicuuc.z.so", 2, 183),
        ("lib", "libhmicui18n.z.so", 2, 183),
        ("data", data_name, 0, 0),
    ):
        value = files[name]
        lines.append("%s|%s|%s|%d|%d|%d" % (
            kind, name, hashlib.sha256(value).hexdigest(), len(value), cls, machine))
    for name, value in files.items():
        open(os.path.join(d, name), "wb").write(value)
    open(os.path.join(d, "manifest.txt"), "w").write("\n".join(lines) + "\n")
with tarfile.open(out, "w:gz") as t:
    t.add(os.path.join(root, "icu"), arcname="icu")
PY

# fake SDK checkout: build.sh stub creates the shipping tarball; redist dir so
# the prune path is exercised
cat > "$BASE/sdk-repo/build.sh" <<'EOF'
#!/usr/bin/env bash
printf 'build.sh %s\n' "$*" >> "$TRACE_FILE"
if [ "${STUB_SDK_BUILD_RC:-0}" != 0 ]; then
  echo "stub sdk build failed (rc=$STUB_SDK_BUILD_RC)" >&2
  exit "$STUB_SDK_BUILD_RC"
fi
[ "${STUB_SDK_NO_TARBALL:-0}" = 1 ] && exit 0
mkdir -p artifacts/packages/Release/Shipping
# The split pipeline verifies the SDK crypto shim in stage 4; synthesize a
# >1 MB file carrying the OpenSSL version string and a CryptoNative_ symbol so
# the post-split assertion is exercised without a real NDK build.
_shimroot="$(mktemp -d)"
mkdir -p "$_shimroot/shared/Microsoft.NETCore.App/11.0.0"
_shim="$_shimroot/shared/Microsoft.NETCore.App/11.0.0/libSystem.Security.Cryptography.Native.OpenSsl.so"
{ printf 'OpenSSL %s\n' "${OPENSSL_VERSION:-3.5.10}"; dd if=/dev/zero bs=1024 count=1100 2>/dev/null | tr '\0' 'x'; } > "$_shim"
tar -czf "artifacts/packages/Release/Shipping/dotnet-sdk-11.0.100-rc.2.26451.109-openharmony-arm64.tar.gz" -C "$_shimroot" shared
rm -rf "$_shimroot"
EOF
chmod +x "$BASE/sdk-repo/build.sh"
mkdir -p "$BASE/sdk-repo/artifacts/bin/redist/Release"
# Stub the symbol tools used by verify_static_crypto_shim; the synthetic shim
# is not an ELF, so the real nm would return no CryptoNative_ symbols.
mkdir -p "$BASE/bin"
for _nm in nm llvm-nm; do
  cat > "$BASE/bin/$_nm" <<'EOF'
#!/bin/sh
echo "0000000000000000 T CryptoNative_Test"
EOF
  chmod +x "$BASE/bin/$_nm"
done

# ---- script trees: old (monolith) and new (worktree) -------------------------
for variant in old new; do
  cp -a "$WT/eng/ohos-install" "$BASE/scripts-$variant"
  # stub the stage-4-only python tools (trace their argv)
  for name in check-sdk-arch.py patch-msbuild-pipe.py sign-ohos-pre.py; do
    cat > "$BASE/scripts-$variant/build/$name" <<EOF
import os, sys
with open(os.environ["TRACE_FILE"], "a") as f:
    f.write("$name " + " ".join(sys.argv[1:]) + "\n")
sys.exit(0)
EOF
  done
  if [ "$variant" = old ]; then
    git -C "$WT" show "$OLD_REF:eng/ohos-install/build/build-ohos-all.sh" > "$BASE/scripts-old/build/build-ohos-all.sh"
    rm -f "$BASE/scripts-old/build/pack-sdk.sh" "$BASE/scripts-old/build/ohos-sign-common.sh"
  fi
done

# pre-seed the selfsign binary + msbuild patcher dll in each WORK dir so the
# dotnet publishes are skipped (the dll must be newer than the patcher sources)
for variant in old new; do
  w="$BASE/work-$variant"
  mkdir -p "$w/msbuild-pipe-patch"
  printf '#!/bin/sh\nexit 0\n' > "$w/selfsign"
  chmod +x "$w/selfsign"
  : > "$w/msbuild-pipe-patch/msbuild-pipe-patch.dll"
  touch "$w/msbuild-pipe-patch/msbuild-pipe-patch.dll"
done

run_case() { # <case-name> <variant> <with-rtver 0|1> [extra args...]
  local case="$1" variant="$2" with_rtver="$3"; shift 3
  local root="$BASE/$case-$variant"
  local w="$BASE/work-$variant"
  rm -rf "$root" "$w/feed" "$w/assets" "$w/output" "$BASE/sdk-repo/artifacts/packages"
  mkdir -p "$root" "$BASE/sdk-repo/artifacts/bin/redist/Release"
  if [ "$with_rtver" = 1 ]; then
    printf '%s\n' "11.0.0-rc.1.20260928.7" > "$w/rt-version.txt"
  else
    rm -f "$w/rt-version.txt"
  fi
  : > "$root/trace"

  env \
    PATH="$BASE/bin:$PATH" \
    TRACE_FILE="$root/trace" \
    ARCH=arm64 RID=openharmony-arm64 CONFIG=Release LABEL=rc PRE=1 \
    SDK_REPO="$BASE/sdk-repo" RUNTIME_REPO="$BASE/runtime-repo" ASCORE_REPO="$BASE/ascore-repo" \
    WORK="$w" LOG="$w/build.log" \
    OHOS_NDK_HOME="$BASE/ndk" OPENSSL_DIR="$BASE/openssl" ICU_DIR="$BASE/icu" \
    OHOS_WORKLOAD_BUNDLE="$BASE/openharmony-workload-test.tar.gz" \
    DOTNET=/bin/true \
    bash "$BASE/scripts-$variant/build/build-ohos-all.sh" \
      --stage-only=4 --buildid=20260928.1 "$@" > "$root/stdout" 2> "$root/stderr"
  echo "$?" > "$root/rc"
  printf '%s\n' "$root"
}

norm() { # <case-name> <file> -> stdout
  # Normalize paths, then drop the selfsign-staging block added to the split
  # pipeline after the split (c022976d72 / 59984c29ba): it is outside stage-4
  # packaging and covered by the release-verification tests, not by this harness.
  # The trailing "==> done" line and repeated blank lines are collapsed so the
  # abort path (--no-tarball) stays comparable across the two pipelines.
  # no-tarball also drops pack-sdk.sh's fail-closed diagnostic: the monolith
  # surfaced the missing tarball as a bare set -e exit 1, the split names the
  # cause (the exit code and the stub trace are still compared).
  local -a abort_filter=(cat)
  if [ "$1" = no-tarball ]; then
    abort_filter=(grep -v -e '^ERROR: SDK build produced no dotnet-sdk-')
  fi
  sed "s|$BASE/$1-old|@V@|g; s|$BASE/$1-new|@V@|g; \
       s|$BASE/scripts-old|@SCRIPTS@|g; s|$BASE/scripts-new|@SCRIPTS@|g; \
       s|$BASE/work-old|@WORK@|g; s|$BASE/work-new|@WORK@|g; \
       s|$BASE|@BASE@|g; \
       s| /p:SkipBundledWorkloadManifests=true||g; \
       s| /p:PublishAot=false||g; \
       s| /p:StabilizePackageVersion=true||g; \
       s| /p:DotNetFinalVersionKind=release||g" "$2" \
    | sed -e '/^==> staged selfsign-linux-x64$/d' \
          -e '/^==> static crypto shim OK /d' \
          -e '/^==> staging OpenHarmony ICU host assets/d' \
          -e '/^sdk-icu-layout: /d' \
          -e '/^==> selfsign-ohos-arm64 publish disabled/d' \
          -e '/^==> done (log: /d' \
    | "${abort_filter[@]}" \
    | awk 'BEGIN{b=0} /^$/{b++; if (b>1) next} !/^$/{b=0} {print}'
}

compare_case() { # <case-name> <with-rtver> [extra args...]
  local case="$1" with_rtver="$2"; shift 2
  local old_root new_root fail=0
  old_root="$(run_case "$case" old "$with_rtver" "$@")"
  new_root="$(run_case "$case" new "$with_rtver" "$@")"

  if ! diff -q "$old_root/rc" "$new_root/rc" >/dev/null; then
    echo "CASE $case: exit code differs: old=$(cat "$old_root/rc") new=$(cat "$new_root/rc")"; fail=1
  fi
  if [ "$case" = no-tarball ]; then
    # The split must keep the monolith's fail-closed exit and name the cause;
    # norm() drops exactly this line from the differential comparison.
    grep -q '^ERROR: SDK build produced no dotnet-sdk-' "$new_root/stderr" \
      || { echo "CASE $case: split did not report the missing shipping tarball"; fail=1; }
  fi
  for f in stdout stderr trace; do
    norm "$case" "$old_root/$f" > "$old_root/$f.norm"
    norm "$case" "$new_root/$f" > "$new_root/$f.norm"
    if ! diff -q "$old_root/$f.norm" "$new_root/$f.norm" >/dev/null; then
      echo "CASE $case: $f differs:"; diff -u "$old_root/$f.norm" "$new_root/$f.norm" | head -40; fail=1
    fi
  done
  local oldlog="$BASE/work-old/build.log" newlog="$BASE/work-new/build.log"
  [ -f "$oldlog" ] || : > "$oldlog"
  [ -f "$newlog" ] || : > "$newlog"
  norm "$case" "$oldlog" > "$old_root/log.norm"
  norm "$case" "$newlog" > "$new_root/log.norm"
  if ! diff -q "$old_root/log.norm" "$new_root/log.norm" >/dev/null; then
    echo "CASE $case: build.log differs:"; diff -u "$old_root/log.norm" "$new_root/log.norm" | head -60; fail=1
  fi
  if [ "$fail" = 0 ]; then
    echo "CASE $case: OK (exit $(cat "$old_root/rc"), $(wc -l < "$old_root/trace") stub calls)"
  fi
  return "$fail"
}

rc=0
compare_case with-rtver 1 || rc=1
_eng_graph="$BASE/sdk-repo/eng/PortableRuntimeIdentifierGraph.openharmony.json"
for _f in \
    .dotnet/sdk/11.0.100/PortableRuntimeIdentifierGraph.json \
    .dotnet/sdk/11.0.100/RuntimeIdentifierGraph.json \
    .dotnet/sdk/11.0.100-rc.1/PortableRuntimeIdentifierGraph.json; do
  if cmp -s "$_eng_graph" "$BASE/sdk-repo/$_f"; then
    echo "RID graph injection: updated $_f"
  else
    echo "CASE with-rtver: RID graph injection missed $_f"; rc=1
  fi
done
if [ -e "$BASE/sdk-repo/.dotnet/sdk/11.0.100-rc.1/RuntimeIdentifierGraph.json" ]; then
  echo "CASE with-rtver: injection created a legacy graph file where none existed"; rc=1
fi
compare_case fallback-version 0 || rc=1
compare_case skip-sdk 1 --skip-sdk || rc=1
compare_case unknown-arg 1 --help || rc=1
export STUB_SDK_BUILD_RC=7
compare_case build-fail 1 || rc=1
unset STUB_SDK_BUILD_RC
export STUB_SDK_NO_TARBALL=1
compare_case no-tarball 1 || rc=1
unset STUB_SDK_NO_TARBALL

echo "=== old trace (with-rtver) ==="
cat "$BASE/with-rtver-old/trace.norm"
echo "=== end ==="
exit "$rc"

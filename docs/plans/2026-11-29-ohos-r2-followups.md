# OpenHarmony .NET 11 r2 follow-ups (2026-11-29)

This note closes the r2 follow-up pass: source-build reproducibility, kit
install, release-line branches, AOT download proof, the dynamic OpenSSL spike,
CI anti-regression and cleanup.

## Branches

| Repo | Branch | Head | Purpose |
|---|---|---|---|
| `sdk-ohos` | `feature/openharmony` | `69f567f292` | development line; r2 pins, install/codesign fixes, AOT cache input, 3.6.5 full-build shim fix |
| `sdk-ohos` | `release/ohos-11.0.100-r2` | `9653913996` | r2 SDK/workload line; full 4-asset AOT list; 3.6.5 full-build shim fix |
| `runtime-ohos` | `feature/openharmony` | `89d2daf44f7` | static OpenSSL 3.6.5 default; keeps `-aotstaticopenssl`; CI shim checks |
| `runtime-ohos` | `release/ohos-11.0.0` | `51d780a07de` | GA release line, net static-crypto fix |
| `runtime-ohos` | `release/ohos-11.0.1-r2` | `d8fd68fa402` | source branch for a future 11.0.1 servicing refresh |
| `runtime-ohos` | `spike/ohos-dynamic-openssl` | `68bbaa2a095` | console + HAP app-local OpenSSL probe |

## Validation

| Check | Run / result |
|---|---|
| r2 SDK + workload clean gate | `46166435898` success: 826, JIT, real AOT, device, `CLEAN-MACHINE GA PASS` |
| AOT release-download gate (`aot_cache=false`) | `46182927533` success: downloaded `aot-packs-11.0.0`, 826/JIT/AOT/device, `CLEAN-MACHINE GA PASS` |
| OHOS static shim cross-build | `46166348689` success: 5,236,536 B, OpenSSL 3.6.5, only `libc.so`, 0 `CryptoNative_Lock` |
| Linux no-regression shim check | `46185275703` success: 213,352 B dlopen shim, only `libc.so.6`, 0 lock |
| OHOS static shim check | `46185582039` success: 5,236,536 B, 409 entry points, OpenSSL 3.6.5, only `libc.so`, 0 `CryptoNative_Lock` |
| Kit r2 clean install | local clean root: SDK r2 + workload 1.0.2, JIT HAP signed/installed/started (pid 12526); r2 branch dry-run resolves the r2 URLs |
| Dev full source build | `46182205237` success: `dotnet-sdk-12.0.100-openharmony-arm64.tar.gz` (the dev branch is the .NET 12 line) |
| r2 full source build (before fix) | `46187451990` success: `dotnet-sdk-11.0.100-openharmony-arm64.tar.gz` (191,443,443 B; 27 ELF signed). The shared-framework shim was 4,564,984 B (the old GA dlopen shim). |
| r2 full source build (fixed) | `46202710018` success: SDK 11.0.100 (191,827,782 B); SDK shared-framework shim **5,285,880 B, OpenSSL 3.6.5, only libc NEEDED, 0 CryptoNative_Lock**. |
| Installer/codesign offline tests | `46188830288` success; the AOT pin-update fixture now runs against the `-rtm` line |
| Dynamic console probe | `hashpar`, `x509par`, `https` pass with app-local OpenSSL 3.5.9 |
| Dynamic HAP probe | HAP contains the dynamic shim + app-local libs in `libs/arm64-v8a/`; signed HAP installs and the managed app starts |

## Release-line decisions

- `sdk-ohos release/ohos-11.0.100-r2` is the r2 distribution line; the frozen
  `release/ohos-11.0.100` branch is untouched.
- `runtime-ohos release/ohos-11.0.0` now carries the net 15-line static-crypto
  change (`51d780a07de`) and matches `fix/crypto-static-365`.
- `runtime-ohos release/ohos-11.0.1-r2` (`d8fd68fa402`) is a source branch for
  a future 11.0.1 servicing refresh. The published 11.0.1 assets are unchanged;
  a future build from this branch will include the static 3.6.5 shim.

## Open items

### Full-build shim fix (landed)

- `eng/ohos-install/versions.env` pins OpenSSL **3.6.5**
  (`a2157c2830ef...`), the same source as the fork prereqs image and the r2
  SDK release.
- `eng/ohos-install/build/replace-shim.py` replaces the shim in the runtime
  pack nupkg, the runtime layout and the runtime tarball.
- `build-ohos-all.sh` stage 1 verifies the source-built shim (size, OpenSSL
  3.6.5, only `libc` NEEDED, no `CryptoNative_Lock`) and installs it before the
  feed/signing.
- `pack-sdk.sh` stage 4 asserts the SDK tarball's shared-framework shim is the
  static 3.6.5/no-lock build.
- `test-fullbuild-shim-replace.sh` is the offline fixture test; the install
  tests run green on both dev and r2.
- The dev full build also succeeded, but the dev line now produces SDK 12.0.100;
  the .NET 11 source proof is `release/ohos-11.0.100-r2`.
- In-HAP probe result: `dotnet-status.txt` is inside the app sandbox and
  `hdc shell` cannot read `/data/app` on this image. The console probe remains
  the functional evidence; surface the result in the canvas or add a status
  reader for a self-verifying HAP run.

## Reproduce

```sh
# r2 clean gate (self-hosted runner)
gh workflow run ohos-clean-machine.yml -R springmin/sdk-ohos \
  --ref feature/openharmony -f aot_cache=false

# AOT release-download only
gh workflow run ohos-clean-machine.yml -R springmin/sdk-ohos \
  --ref feature/openharmony -f aot_cache=false -f skip_826=true -f skip_jit=true \
  -f skip_aot=false -f skip_device=true

# dynamic HAP probe (device)
DOTNET=<r2-sdk>/dotnet OHOS_WORKLOAD_DIR=<ohos-workload> \
  DYNAMIC_SHIM=<dynamic-shim.so> OPENSSL_LIB_DIR=<app-local-openssl> \
  HDC=<hdc-wrapper> UDID=<device-udid> \
  sh spike/ohos-dynamic-openssl/build-hap.sh
```

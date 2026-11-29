# Source-built r3 (2026-11-29)

The r3 refresh replaces the r2 repack with a full source build and the
source-built static OpenSSL 3.6.5 shim.

## Assets

| Asset | Release | Size / sha256 |
|---|---|---|
| SDK `dotnet-sdk-11.0.100-openharmony-arm64.tar.gz` | `v11.0.100-openharmony-r3` | 191,827,782 B / `f203089f234d7d62…` |
| Runtime `dotnet-runtime-11.0.0-openharmony-arm64.tar.gz` | `v11.0.100-openharmony-r3` | 34 MB / `c632a82d4541622f…` |
| Workload `openharmony-workload-1.0.4.tar.gz` | `workload-1.0.4` | 52,968,410 B / `98aa7f453213252b…` |
| Kit `kit-manifest.json` | `kit-11.0.100-maui-11.0.10-r3` | `f5ceaa33cf7f1dc6…` |

The SDK shared-framework shim is the source-built static OpenSSL 3.6.5 build:
5,285,880 B before the install signing pass, 5,289,976 B after the gate's
`.codesign` pass, only `libc.so` NEEDED, 0 `CryptoNative_Lock`. The workload
1.0.4 runtime pack carries the same 5,285,880 B shim.

## Evidence

| Check | Result |
|---|---|
| Source full build `46202710018` | success; stage-4 assertion: `static crypto shim OK (SDK shared framework, 5285880 B, OpenSSL 3.6.5, no global lock)` |
| r3 clean gate (local `gate-r3j.log`) | 826, JIT publish/device, plain-HAP managed start, AOT publish/device, `CLEAN-MACHINE GA PASS` |
| r3 SDK shim assertion in the gate | `SDK crypto shim OK (5289976 B, OpenSSL 3.6.5, no global lock)` |
| Plain-HAP default shell | `test/plain-hap-probe` (no `OpenHarmonyUIPage`, no ets shell) reaches managed `Main`: `plain HAP managed start OK` |
| r2 clean gate `46166435898` | previous line, 826/JIT/real AOT/device |
| AOT no-cache gate `46182927533` | release download `aot-packs-11.0.0`, 826/JIT/AOT/device |
| Linux/OHOS shim checks `46185275703` / `46185582039` | static/no-lock contract green |

## Branch

`release/ohos-11.0.100-r3` carries the r3 pins and the full-build shim fix:

- `SDK_RELEASE_TAG=v11.0.100-openharmony-r3`
- `SDK_TARBALL_SHA256=f203089f…`
- `RUNTIME_TARBALL_SHA256=c632a82d…`
- `WORKLOAD_BUNDLE_VERSION=1.0.4`
- `WORKLOAD_BUNDLE_SHA256=98aa7f45…`
- `OPENSSL_VERSION=3.6.5`

The clean-machine gate defaults to the r3 release URLs and the r3 branch.

## Plain-HAP default UI shell (1.0.4)

`Microsoft.OpenHarmony.Sdk 1.0.2` fixes the r3 plain-HAP blank-window
regression: a HAP with no `OpenHarmonyUIPage` and no explicit ets shell now
defaults to `pages/Index` + `templates/ets/modules.ui.abc`, which starts the
managed host. `OpenHarmonyHeadless=true` (or an explicit
`OpenHarmonyArktsModulesAbc`) keeps the headless route, and
`_OpenHarmonyValidatePlainUIShell` fails closed when a page is paired with the
headless shell. `scripts/selftest-hap-targets.sh` T15 covers the three
accepted shapes and the rejection; `test/plain-hap-probe` is the device
regression.

The clean-machine gate resolves the installed Sdk pack version dynamically,
so the shell digest and `sign-hap.sh` isolation checks follow the manifest
instead of a hardcoded `1.0.0`.

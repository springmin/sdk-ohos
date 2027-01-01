# sdk-ohos fork-only ledger (2026-12-17)

See runtime-ohos `docs/plans/2026-12-17-ohos-fork-only-ledger.md` for the consolidated table.

- `eng/PortableRuntimeIdentifierGraph.openharmony.json`: byte-identical mirror of runtime
  `PortableRuntimeIdentifierGraph.json`; exit condition: remove once upstream SDK bundles the
  OpenHarmony RIDs.
- `src/Cli/dotnet/OpenHarmonyEnvironmentDefaults.cs`, `src/Layout/redist/redist.csproj`: only
  generic W^X child-process/runtimeconfig bootstrapping remains on the SDK fork; the ICU
  invariant default was removed (full globalization comes from the runtime ICU backend and
  `eng/ohos-install` ICU setup). Exit condition: upstream SDK build enablement when OpenHarmony
  is a supported platform.
- `eng/ohos-install/` distribution/profiles (`dotnet-ohos`, `install-dotnet-ohos.sh`,
  `install-dotnet-runtime.sh`, and `postinstall.sh` where present): device
  distribution/self-sign/TMPDIR and ICU API-band profile selection (`icu/<release>/`,
  `ICU_DATA`, staged-library `LD_LIBRARY_PATH`); stays fork-only by SDK review (#56732/#56733).
  Exit condition: replace with the OpenHarmony distribution installer.
- `eng/ohos-install/build/sdk-icu-layout.py`, `build/pack-sdk.sh`,
  `verify-sdk-artifact.sh`: validate both API-band ICU assets from the pinned workload bundle
  (manifest SHA-256/size/ELF64 AArch64), stage them under `icu/<release>/` in the SDK layout and
  shipping tarball, and fail closed if the artifact still bakes
  `System.Globalization.Invariant=true` or `DOTNET_SYSTEM_GLOBALIZATION_INVARIANT` into the CLI.
  Asset transport/policy remains workload/SDK distribution, not upstream runtime core. Exit
  condition: replace with the official ICU transport/feed contract when available.
- `eng/ohos-install/tests/test-sdk-icu-assets.sh`,
  `.github/workflows/ohos-install-tests.yml`, and the artifact step in
  `.github/workflows/ohos-full-build.yml`: offline/CI regression gates for the above (57 checks
  in the offline suite). Exit condition: remove only when an upstream/transport gate covers the
  same contract.
- Static OpenSSL 3.5.10 LTS + `OPENSSL_PIC` baseline: `test-openssl-pic-guard.sh` and
  `check-ohos-toolchain.sh` remain release blockers; `verify_static_crypto_shim` is carried on
  all SDK lines. No default switch to dynamic OpenSSL; boundary recorded in runtime
  `docs/plans/2026-12-17-ohos-openssl-boundary-decision.md`.
- GSSAPI/SignalR: no local duplicates; upstream #136194 and #70737 remain the source of truth.
- Upstream PRs: dotnet/sdk#57618 (ReadyToRun target OS list), dotnet/sdk#56732/#56733 (generic
  RID graph/crossgen2/build enablement); no new upstream PR opened for this batch.

## Local validation (2026-12-17)

- `eng/ohos-install/tests/test-sdk-icu-assets.sh`: 32 passed, 0 failed (all three lines).
- `eng/ohos-install/tests/test-packsplit-equivalence.sh`: 6/6 cases OK (all three lines;
  11.0.102 and 11.0.101-r8 harnesses refreshed to match their stage-4 option set).
- `dotnet --info`, `dotnet build`, child env (`DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=unset`)
  and wrapper/`ICU_DATA` checks passed locally against the rebuilt host coreclr and clean
  app-local ICU assets; full SDK CLI redist rebuild remains for Linux CI.
- Workload bundle pins refreshed with ICU assets: dev `workload-1.0.14`
  (`f6fd9c982c44a2f9984a236ae0c59b4bd699cd080a240c842c83d6c98a5eadd4`) and r8
  `workload-1.0.15` (`598727fa095e526582ea10ba0efd4ab48d888cdba3603bbb4e22a10a870758ce`)
  are published on `sdk-ohos` (and mirrored to `ohos-workload`), and `versions.env` pins are
  updated. Both bundles carry the 6 staged ICU assets, the prebuilt host, the updated device/MTP
  test host and the static-OpenSSL/servicing fixes; `workload-latest` points at 1.0.15. The
  11.0.2 line still pins `1.0.8`, which is not published on `sdk-ohos` and predates ICU staging;
  its refreshed bundle remains blocked on the official 11.0.2 runtime/aspnetcore packs
  (`resource packs` are not released yet). `pack-sdk.sh` fails closed on bundles without ICU
  assets; the workload bundle workflow now downloads and SHA-256-checks the pinned ICU asset
  tarball (`workload-icu-assets-1`) before packing and can mirror the release to `sdk-ohos`.

## Closeout local validation (2026-12-18)

- `test-sdk-icu-assets.sh`: 38 passed, 0 failed on dev, 11.0.102 and
  11.0.101-r8 (including the refresh-signed contract). `test-clean-machine-plan.sh`:
  dev OK (workload 1.0.14), r8 OK (workload 1.0.15), 11.0.102 OK with the
  still-pending 1.0.8 pin.
- First `ohos-full-build.yml` validation run `50193829502` on
  `release/ohos-11.0.101-r8` reached the SDK stage (ICU staging, static crypto
  shim and tarball build all passed) then failed the post-sign ICU manifest
  check: ELF signing appends `.codesign` to the ICU libraries (for example
  `.z.so` 1944536 -> 1951760 bytes), so their hashes/sizes no longer match the
  unsigned workload manifest. Fixed across all SDK lines by adding
  `sdk-icu-layout.py refresh-signed` (requires `.codesign` and re-seals only
  the lib rows of `icu/<release>/manifest.txt` after `sign_all`) and calling it
  in `pack-sdk.sh` before the post-sign verification. Commits:
  r8 `4bd54a7390`, dev `50683e9ab1`, 11.0.102 `532ec88db5`.
- Re-dispatched validation run `50200969199` on `release/ohos-11.0.101-r8`
  (`runtime_ref=release/ohos-11.0.1`, `aspnetcore_ref=release/ohos-11.0.1`,
  `skip_sdk=false`, `upload_release=false`): completed **success**; steps
  `Verify the built runtime embeds the pinned OpenSSL` (OpenSSL 3.5.10 + PIC)
  and `Verify the SDK artifact removes global invariant and ships ICU assets`
  both passed (`sdk-artifact: PASS`), and artifact
  `ohos-build-openharmony-arm64-50200969199` (528,248,894 bytes, SHA-256
  `6b95db8dd1ae605c994d0bdf9ba81d6747b39d820d822843f23d4bdbc9ad1d31`) was
  uploaded. Release upload remained disabled; this was validation only.

## API 23 ICU band boundary update (2026-12-18)

- ICU asset selection now uses the API 23 boundary instead of `API == 20`: API 11-22
  (supported API 20-22) selects `OpenHarmony-v6.0.0.1-Release` (`icudt72l.dat`, ICU 72.1);
  API 23+ selects `OpenHarmony-v6.1-Release` (`icudt74l.dat`, ICU 74.2). Updated the
  `dotnet-ohos` wrapper, `postinstall.sh` / `install-dotnet-ohos.sh` embedded profiles,
  `install-dotnet-runtime.sh`, and the layout/pack comments; the workload model adds
  `TargetPlatformVersion` 21.0-25.0 (supported range 20.0-26.0), mapping API 20-22 to the
  20.0 platform pack band and API 23-26 to the 26.0 band.
- `test-sdk-icu-assets.sh`: 57 passed, 0 failed on dev, 11.0.102 and 11.0.101-r8, including
  profile/wrapper checks for API 20, 21, 22, 22.0, 23, 23.0, 24, 25 and 26.
- Extensibility cleanup (2026-12-18): SDK shell profiles/wrappers now discover release directories via `$DOTNET_ROOT/icu/*` and any `icudt*.dat` data file instead of hard-coding the 72/74 release/data names; the API 23 selector remains the single threshold to extend for a new ICU band. See `ohos-workload/docs/openharmony-api-icu-extension.md`.

- Repacked workload bundles (2026-12-18): `workload-1.0.14` now SHA-256
  `f6fd9c982c44a2f9984a236ae0c59b4bd699cd080a240c842c83d6c98a5eadd4` and `workload-1.0.15` now SHA-256 `598727fa095e526582ea10ba0efd4ab48d888cdba3603bbb4e22a10a870758ce`, mirrored to
  `ohos-workload`, with `workload-latest` refreshed to the rebuilt 1.0.15. Both
  bundles now carry the `openharmonysdk` dependency key, API 20-26 support and
  the API 23 ICU/platform band boundary, shared API band props, and the generic
  ICU profile lookup; `versions.env` dev/r8 pins were updated. The earlier
  full-build run 50200969199 used the pre-repack 1.0.15 artifact.

- Repacked workload bundles (2026-12-18, second refresh): `workload-1.0.14` SHA-256
  `7ab6509383d7a674136fb34907c776a0c1113fca13a63deae6e83a62a56a613b` and
  `workload-1.0.15` SHA-256 `dffe64364074f5c8e65226e7052b8d634bbd995e698e4be87f4a782c61ecb113`
  (`workload-latest` refreshed to 1.0.15), mirrored to `ohos-workload`. The bundles carry the
  xUnit v3 4.0.4 / Microsoft.Testing.Platform 2.5.3 (MTP v2) test host, adapter and `ohostest`
  template, the glibc-safe `_GNU_SOURCE` host ICU helper, synced preview.28 shell/abc templates,
  the A7 launch-guard expectation update, and the refreshed sdk-ohos RID-graph sync pin.
  Validation on dev/r8: `test-sdk-icu-assets.sh` 57/57 and `test-clean-machine-plan.sh` OK
  (dev workload 1.0.14, r8 workload 1.0.15).

- CI fix (2026-12-18): `ohos-release-mirror.yml` now keeps local `SRC`/`DST` variables in
  the tag-resolution step while still exporting them to `GITHUB_ENV`; the previous
  `set -u` reference failed on every release-event run triggered by workload release
  edits (workload mirroring and nightly runs). The newest-workload selector now matches
  both stable and preview versioned releases (choosing `workload-1.0.15` over the stale
  `preview.34`). Verified via workflow_dispatch with a non-matching asset prefix (all
  three matrix jobs passed); the legacy `v11.0.100-openharmony` release was restored to
  its pre-smoke assets and `-ohos` sums after the smoke run mirrored `preview.34`.

- Release asset audit / AOT mirror (2026-12-18): refreshed `aot-packs-11.0.0` from
  `v11.0.0-openharmony` via `ohos-refresh-aot-mirror.yml` run `50230970295` (backup tag
  `aot-packs-11.0.0-backup-20261218`), adding the missing linux-x64 ILCompiler pack and
  matching the current runtime `Microsoft.DotNet.ILCompiler.11.0.0.nupkg`;
  `eng/ohos-install/audit-release-assets.sh` now passes on both dev (workload 1.0.14) and
  r8 (workload 1.0.15) with all release/workload/AOT digests pinned in `versions.env`.

- Full-build validation (2026-12-18): run `50229413714` on `release/ohos-11.0.101-r8`
  (`runtime_ref=release/ohos-11.0.1`, `aspnetcore_ref=release/ohos-11.0.1`, `skip_sdk=false`,
  `upload_release=false`) completed **success** using the repacked `workload-1.0.15` pin
  (`dffe64364074f5c8e65226e7052b8d634bbd995e698e4be87f4a782c61ecb113`). The runtime OpenSSL
  check and `verify-sdk-artifact.sh` gate passed (`sdk-artifact: PASS`); artifact
  `ohos-build-openharmony-arm64-50229413714` (528,358,256 bytes, SHA-256
  `841f64e6393e7282f58154b974b7e1494a2284cac6449f05ceea4d3f788faf54`) was uploaded.

- 11.0.2 API 22 host dlsym backport (2026-12-31): `ohos-workload`
  `prep/11.0.102` now carries the cherry-picked host fix `de51784` plus the
  fail-closed bundle guard `c41784d`: `host_napi.cpp` resolves
  `OH_ArkUI_NativeModule_GetNativeAccessibilityProvider` with dlsym, the host
  policy denies direct imports, and the bundle workflow seeds the rebuilt host
  from pinned `sdk-ohos` release `workload-host-11.0.2`
  (`openharmony-host-11.0.2-arm64.tar.gz` sha256
  `55f525cf86a41cfcc68aa362526004376f90942ed6c1fc7c58ed5960cd07e751`;
  host binary sha256
  `9680fd0d0e6d3da143e325b36d36bc2164a3134ddff39acf63a9cb71cfc54ffe`).
  Rebuilt host + 11.0.2 shell abc verified on API 22 (`DEL-AL20`, `canvas
  presented`, PID alive). Bundle 1.0.8 has not been rebuilt; `prep/11.0.102`
  still pins the existing 1.0.8 digest and must refresh it from the rebuilt
  bundle after official 11.0.2 runtime/aspnetcore packs publish. Frozen
  `release/ohos-11.0.102` untouched by this backport.

## 2026-12-31 cloud API 20/23 physical-device validation

- The release gate accepts a cloud physical device with AGC Cloud Debug logs/screenshots and
  signed HAP SHA-256 hashes as physical-device validation. The 2026-12-31 cloud run on API 20/23
  physical devices with registered `mauidemo.dotnet.springmin.com` debug-signed HAPs passed
  HostApp AOT product smoke+benchmark, ICU 72.1/74.2 (`cultures=819`/`860`), TZDIR
  (`Europe/Berlin`, 419 zones), trust/TLS `app`/`both` (API 23 `both` uses the system CA dir and
  public HTTPS returned 200; API 20 has no app-visible system CA dir and degrades to app CA), and
  L7 baseline vs in-tree R2R (181/246 vs 101/246; startup medians 451.0→459.5 ms +1.9% API 20
  and 501.0→506.5 ms +1.1% API 23, within the 5% bound). See runtime-ohos
  `docs/plans/2026-12-31-ohos-api20-api23-device-results.md`; archive
  `runtime-ohos/artifacts/evidence/cloud-api20-api23-20261231/cloud-api20-api23-evidence-20261231.tar.gz`
  (SHA-256 `c87414bab10c5175b350e8faaddea6c526ba2e1ef7048d1dee49d8fcbf55591d`).
- This closes the core physical API 20/23 gate for the current lines; official 11.0.2
  runtime/aspnetcore packs remain awaited (official tags `v11.0.2`/`v11.0.102` returned 404 on
  2026-12-31; expected 2027-01-12). `prep/11.0.102` still pins workload 1.0.8 digest
  `cdc3a7f5...` and must refresh from the rebuilt bundle after official packs publish. No source
  changes, frozen release branch changes or new tags were made in this pass.


## 2027-01-01 staged L7 cleanup (independent branch only)

- Branch `prep/l7-cleanup-11.0.102` removes the fork RID graph mirror and all
  injections/overrides: deletes `eng/PortableRuntimeIdentifierGraph.openharmony.json`,
  drops `RIDGRAPH_SDK_VERSION` and `RidGraphOverridePortableJson`, points
  `RuntimeIdentifierGraphPath` at the installed bootstrap SDK's upstream
  `PortableRuntimeIdentifierGraph.json`, and fails closed when that graph lacks the
  target openharmony RID. The redist SDK is also checked for the upstream RID graph.
- The same branch removes the stock-crossgen2 download/overlay/switch: deletes
  `ensure_stock_crossgen2`, `STOCK_CROSSGEN2_*` pins, `crossgen-framework.py`,
  `overlay-pack.py`, `overlay-tarball.py`, the `in_tree_r2r`/`crossgen2_version`
  workflow inputs, stock-crossgen2 cache paths, and runtime/aspnetcore overlay stages.
  Runtime/aspnetcore R2R is in-tree by default (paired runtime branch
  `prep/l7-cleanup-11.0.2` removes the `OpenHarmonyInTreeR2R` gate and enables in-tree
  CoreLib R2R with a host-runnable in-build crossgen2).
- **Staged only** — do not merge/apply until official 11.0.2 packs publish and the formal
  11.0.2 in-tree R2R full build plus API 20/22/23/26/container validation passes. Active
  `prep/11.0.102`, `release/ohos-11.0.102` and `feature/openharmony` branches remain untouched.

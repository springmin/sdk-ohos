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
  `.github/workflows/ohos-full-build.yml`: offline/CI regression gates for the above (31 checks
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

- `eng/ohos-install/tests/test-sdk-icu-assets.sh`: 31 passed, 0 failed (all three lines).
- `eng/ohos-install/tests/test-packsplit-equivalence.sh`: 6/6 cases OK (all three lines;
  11.0.102 and 11.0.101-r8 harnesses refreshed to match their stage-4 option set).
- `dotnet --info`, `dotnet build`, child env (`DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=unset`)
  and wrapper/`ICU_DATA` checks passed locally against the rebuilt host coreclr and clean
  app-local ICU assets; full SDK CLI redist rebuild remains for Linux CI.
- Workload bundle pins: published `workload-1.0.3` (dev) and `workload-1.0.12` (r8) bundles
  predate the ICU asset staging commit and carry no `icu/` assets; `workload-1.0.8` (11.0.2)
  is not published (404). `pack-sdk.sh` now fails closed on such bundles; publish refreshed
  bundles (and re-anchor `WORKLOAD_BUNDLE_SHA256`) or pass `--icu-asset-dir`/`OHOS_WORKLOAD_BUNDLE`
  for a local build before dispatching `ohos-full-build.yml`.

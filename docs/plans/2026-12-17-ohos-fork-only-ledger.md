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

## 12.0 standard build and gate-removal closeout (2026-12-19/20)

- 12.0 standard runtime -> aspnetcore -> SDK product chain completed:
  - runtime `allpacks` + consumer E2E run `50489877861` **SUCCESS** (direct-archive runtime feed
    artifact `17311880564`, 215,615,666 B; direct archive member SHA-256 `8dad27d357...`, no
    `opensslshim.c.o`, 569 undefined OpenSSL symbols).
  - fork prerelease workload bundle `ci-openharmony-workload-12-r5`:
    `openharmony-workload-1.0.19.tar.gz` (54,814,500 B, SHA-256
    `8bc7a23b63487ae11db649dbbbf0837253f15e111aa00352d31afe2e20ce9a2f`).
  - 2026-12-21 repack: `ci-openharmony-workload-12-r7` carries
    `openharmony-workload-1.0.21.tar.gz` (54,831,738 B, SHA-256
    `ebe45649905ff23240d157f0c763c5ab6ae483233523bd849eec4d6ed7334e06`), manifest 1.0.21 with
    repacked Sdk 1.0.8 (TZDIR staging, rebuilt ArkTS shells, TZDIR host); API 20/23/26 container
    and API 26 device TZDIR tests passed; clean minimal-SDK install verified upgrading from Sdk
    1.0.7 to 1.0.8 and building a HAP with tzdata.zip; `ohos-standard-full-build` r7 dispatch run
    `50778582382` completed success. The earlier r6/1.0.20 kept Sdk 1.0.7 content in place;
    install skipped replacing the existing pack, so r7 supersedes it.
  - SDK standard full product run `50494228448` **SUCCESS** (job `155803374078`, 2026-12-19):
    final SDK tarball `dotnet-sdk-12.0.100-openharmony-arm64.tar.gz` 196,410,592 B, SHA-256
    `a3c25061558d325aaafb9b270a69e32e9c222de4b493ed72969f2503e7a0f0af`, 4858 entries, shared
    crypto shim OpenSSL 3.5.10 LTS; artifact `ohos-standard-full-build` id `17312975765`,
    195,565,824 B.
  - fresh-artifact clean-machine NativeAOT matrix in
    `/tmp/opencode/clean-nativeaot-ci-final`: **PASS** (fresh/clean/no-op
    `67e802bd79d386313847ab5eef3e5e07b452b6c7b35ae1a6586111ffad7b8f61`, changed-source
    `4c447b505ae2733b8d708af3d30cbc9554ff8d3af23c7fabbcd79b38ccf58311`, matched-archive override
    `3f1e89c0579a96f0c339138d80a8ca131b11843890ea573439b32d2c89726c4a`; AArch64,
    `NEEDED` only `libc.so`, OpenSSL 3.5.10 statically linked).
- NativeAOT gate removal: active `feature/openharmony` vendored
  `eng/common/native/NativeAotSupported.props` has no OpenHarmony deny entry; gate-guard
  `ohos-nativeaot-gate-guard.yml` + `check-nativeaot-gate-removal.sh` added and passing;
  `ohos-install-tests` feature-branch runs passing (latest recorded `50503977748` SUCCESS at
  head `8b2c411eca`).
- Standard workflow defaults pinned in `.github/workflows/ohos-standard-full-build.yml`:
  `workload_version=1.0.21`, `workload_tag=ci-openharmony-workload-12-r7`,
  `workload_sha256=ebe45649...`, `buildid=20261219.3` (previously r5/1.0.19).
  `versions.env` product pins remain
  `SDK_BAND=11.0.100` / `WORKLOAD_BUNDLE_VERSION=1.0.14` intentionally until official 12.0
  release assets exist.
- Upstream/runtime status:
  - `dotnet/runtime#139493` (ICU loader) **MERGED** `926e92a13d`;
  - `dotnet/runtime#139498` (ILCompiler native sources) **MERGED** `8208034bef8b`;
  - `dotnet/runtime#139497` **closed** 2026-12-20 as downstream-only (first close
    `02:02:15Z`, accidental reopen `02:10:46Z`, re-closed `07:30:06Z`);
  - `dotnet/arcade#17948` (one-line `NativeAotSupported.props` removal) **open**, CI 10/10
    success, `mergeable_state=blocked` awaiting review; prepared branch head
    `42f4020043f5443d80d60d657cce4fd19629ef0e`, base `5d88130fdd1a`;
  - tracked `scheduled` `ohos-clean-machine-nativeaot` run `50542508474` (head
    `8b2c411eca`, 2026-12-19T21:33:55Z) remains **queued** waiting for self-hosted runner;
    local matrix already PASS;
  - 11.0.2 frozen branches remain blocked on official runtime/aspnetcore 11.0.2 packs
    (expected 2027-01-12); `release/ohos-11.0.102` `ohos-install-tests` remains red on
    `Codesign FileWrites clean contract` and `NativeAOT/Crossgen2 mirror resolution` while
    pinned to unpublished workload 1.0.8.
- Prepared follow-up docs/runtime artifacts: `runtime-ohos`
  `docs/plans/2026-12-20-ohos-post-arcade-sync-and-upstream-prep.md`,
  `docs/plans/2026-12-20-ohos-11.0.2-backport-prep.md`, and
  `scripts/check-arcade-removal-rollout.sh` (11 PASS baseline); still open:
  official 12.0 release assets/pin flip, physical API 20 HAP/ArkUI/Ability and API 21-25
  coverage, MAUI product finish, tzdata/sandbox follow-up, and upstream review.

## 2026-12-22 status update (supersedes the stale parts above)

- r8/1.0.22 (Sdk 1.0.9, API 22 host dlsym compatibility fix) is now published as
  `springmin/ohos-workload@ci-openharmony-workload-12-r8`:
  `openharmony-workload-1.0.22.tar.gz` (54,831,369 B, SHA-256
  `0aa27cf2b483ecc8ec508c5c1448ae809031046745ee0652b32fc4a5a7dd7221`) + `SHA256SUMS`;
  validated on API22/API26 (`hostapp product smoke`, ICU 72.1, trust `app`/`both`).
  `.github/workflows/ohos-standard-full-build.yml` defaults were switched to r8/1.0.22 (commit
  `1b0678d9e1`) and the standard full-build rerun `50960686167` completed **success** on
  2026-12-22: SDK tarball SHA-256
  `ce5187c5a856c575c7cba46e80596113b33d584c6d38057a3001f3ba03e370b6` (4,650 entries,
  shared crypto shim 5,098,584 B OpenSSL 3.5.10, ICU assets staged from workload 1.0.22);
  artifact `ohos-standard-full-build` id `17506727307` (175,131,860 B, digest
  `455621f8589d92cb0cb7a6bf1812d9e52acc76c6426fbb5ace4fd5d4c094fcfa`); r7/1.0.21 remains an
  immutable historical prerelease.
- **2026-12-26:** r9/1.0.23 (Sdk 1.0.10, x64 resolvePayloadDir fix + rebuilt UI shell +
  offline Internal.Assets package) published as
  `springmin/ohos-workload@ci-openharmony-workload-12-r9` (bundle sha256
  `3c29d3d0e7586805687e6d2e59c0ac00b54547261b2954ec431fc18e5a43052b`); workflow defaults
  updated to 1.0.23/r9; r8/1.0.22 remains historical. Standard full build rerun
  `51898741668` completed **success** (12m42s, buildid `20261226.1`; SDK tarball SHA-256
  `44effc452598e375f478d3ddcf7d70220b044b7c1c15445b16ae3c4a8478d07f`, 4,650 entries,
  shared crypto shim 5,105,656 B OpenSSL 3.5.10; artifact `ohos-standard-full-build` id
  `17893520637`, 175,125,923 B, digest
  `6466d32541dbb48ee6fe7110c536e948dd3eb47220b6dabbe93d9e85ada5831d`).
- Completed since 2026-12-20: tzdata/TZDIR bundle (API26 device + API20/23/26 containers),
  CA/trust bundle (API26/API22 devices + containers), API26 sorted-chain X.509 opt-in
  (`shim-ohos-check` run `50787662331`), PlatformImage P1 + host tests CI run
  `50934402137`, API22 physical-device API20-22 band HostApp/ICU/trust validation.
- Still open: official 12.0 runtime/aspnet/SDK/workload assets and product `versions.env`
  pin flip; AOT/static-OpenSSL feed publication/pin; physical API20/API23 full HAP matrices
  and API21/24/25 run coverage; `ohos-install-tests` on frozen `release/ohos-11.0.102`
  (two known failures) wait official 11.0.2 packs (expected 2027-01-12) and backport;
  `#17948` review/merge and `#139424`/`sdk#57618`/`#1863`; OpenSSL CVE dry-run/rN rehearsal
  evidence; post-#1863 cleanup of historical 3.6.5 image/assertion references.

## 2026-12-23 11.0.2 candidate and runner recovery

- New non-frozen candidate branch `sdk-ohos:prep/11.0.102` created from frozen
  `release/ohos-11.0.102` @ `4f2c0928fe` and pushed (current head `e60834878e`). It carries
  the two CVE-rehearsal findings: pinned/exported `REF_PACK_SHA256` (`a4e8ea8637`,
  equivalent to `d9d6235259`) and fork RID graph injection into bootstrap SDKs before the
  SDK redist build (`497f5ddf41`, equivalent to rehearsal `c79263cfa5`); `PublishAot=false`
  and `SkipBundledWorkloadManifests=true` were already present. `e60834878e` also defaults
  `release-11.0.2.sh` validation dispatch to workflow ref/sdk_ref `prep/11.0.102` (release
  shape keeps `sdk_ref=release/ohos-11.0.102`) and adds the offline
  `test-release-11.0.2-dispatch.sh` to `ohos-install-tests`. Frozen branches untouched.
- Offline validation on the candidate: `test-openssl-pic-guard.sh` PASS,
  `test-sdk-icu-assets.sh` 57/57 PASS, `test-clean-machine-plan.sh` OK
  (`11.0.102 / workload 1.0.8`); full build still blocked on official 11.0.2 packs
  (expected 2027-01-12).
- Restored self-hosted runners `ohos-arm64-02` (sdk-ohos) and `ohos-arm64-aspnet-01`
  (aspnetcore-ohos) via their `supervise.sh` scripts; both online/idle at
  2026-12-23T09:16Z. Cancelled the three stale queued scheduled runs (`51197353432`,
  `51189707052`, `50931201639`); queue empty, their `probe-real-build` jobs drained.
  Removed the invalid `schedule` trigger from `ohos-clean-machine-nativeaot.yml`
  (`097e3f27a5`) because all dispatch inputs are required and scheduled runs had none.

## 2026-12-29 am11 replacement integration and 11.0.2 branch sync

- Replaced the superseded target-OS-list direction with am11's replacement PRs:
  `dotnet/arcade#17963` (`Crossgen2TargetOS` for source-only builds),
  `dotnet/sdk#57753` (derive target OS from RID, drop the OS list and duplicate target),
  and `dotnet/runtime#139965` (delete the runtime resolver copy). All three were adapted,
  tested locally, and pushed. Old PR branches remain archived under `archive/...` names.
- Pushed branch heads:
  - `sdk-ohos feature/openharmony`: `a8b0a27ab8`, `777668ef53`, `7124dec36e`
  - `sdk-ohos prep/11.0.102`: `e6bb7fba7f`, `90b8bb0e64`, `f628ef60b0`
  - `sdk-ohos release/ohos-11.0.102`: `83f0f1c142`, `5011d36ff8`, plus cherry-picked
    C-rehearsal fixes `3078fa18c2`, `fc98ba497f`, `d5ff29c272`, `6632793ddf`, and
    `6ef19a9a83`
  - `runtime-ohos feature/openharmony`: `06f4bdaa290`;
    `feasibility/openharmony-x64-20261224`: `ca17d272ec6`;
    `prep/11.0.2` = `release/ohos-11.0.2`: `6c0f48c5b1b`
  - `arcade fix/nativeaot-openharmony-cross`: `1128eeb61`;
    `prep/11.0` = `release/11.0`: `1d2636d5f`
- Follow-up `dotnet/sdk#57753` head `4146a70f03` (2026-12-29) makes `linux-*` override
  normalization apply to `Crossgen2TargetOS` as well; ported to main/prep/release as
  `7124dec36e` / `f628ef60b0` / `6ef19a9a83`. `GivenAResolveReadyToRunCompilers` passes
  **30/30** cases; real MSBuild target-chain checks cover `linux-musl -> linux` and other
  derivations/overrides.
- `sdk-ohos prep/11.0.102` and `release/ohos-11.0.102` now have identical file trees
  (`git diff` empty); commit histories differ because release commits were cherry-picked.
  Preserve history; do not force-push or rewrite either branch. No new `-ohos` tags or
  release artifacts were created.
- Upstream comments posted after user confirmation:
  - `https://github.com/dotnet/arcade/pull/17963#issuecomment-8173135331`
  - `https://github.com/dotnet/sdk/pull/57753#issuecomment-8173136094`
  - `https://github.com/dotnet/runtime/pull/139965#issuecomment-8173136795`
- PR cleanup per review (2026-12-29): `dotnet/sdk#57618` closed as superseded by
  `dotnet/sdk#57753` (`#issuecomment-8173849505`); `dotnet/runtime#139424` trimmed to only
  the `ValidOS` update (head `186acef41a8`, retitled "Add openharmony to Crossgen2Tasks
  ValidOS") and left open for review (`#issuecomment-8173848829`).
- Official .NET 11.0.2 runtime/aspnetcore packs remain expected 2027-01-12; physical
  API20/23 device gate remains open (2026-12-29 `hdc` inventory has only API22/API26).
- 2026-12-29 later upstream follow-up: `dotnet/arcade#17963` merged (`4196914442d7` by
  `jkotas`); local arcade branches already equivalent. `dotnet/sdk#57753` head
  `142aace30430` uses exact `targetOS == "win"` normalization; ported to sdk feature
  `18efeb2517`, prep `4352e9d95d`, release `32491c991a` (30/30 tests on feature/release;
  prep/release trees identical). Recent ohos-workload/runtime/sdk CI runs for
  OCSP/public-network/docs commits are green.

## 2026-12-30 upstream merge confirmation and L7 gate

- `dotnet/sdk#57753` **MERGED** 2026-12-30T01:13:18Z at
  `233f8204131275d789a424784d967962baaf1fea` (derive crossgen2 target OS from RID without
  an OS-list; test coverage 30/30 recorded). Fork `feature/openharmony`
  (`a8b0a27ab8`/`7124dec36e`/`18efeb2517`), `prep/11.0.102`
  (`e6bb7fba7f`/`f628ef60b0`/`4352e9d95d`), and `release/ohos-11.0.102`
  (`83f0f1c142`/`5011d36ff8`/`32491c991a`) already carry equivalent adapted changes.
  `dotnet/sdk#57618` is closed as superseded; no port needed.
- `dotnet/arcade#17963` **MERGED** 2026-12-29T03:50:12Z at
  `4196914442d7e31825ac24408f100a0af201b2a5`; local arcade branches are equivalent.
  `dotnet/arcade#17948` is merged and `scripts/check-arcade-removal-rollout.sh` remains
  11 PASS / 0 FAIL.
- `dotnet/runtime#139424` (`473acbb20b52`) and `#139965` merged; runtime fork branches now
  carry both the `ValidOS` OpenHarmony entry and the `ResolveReadyToRunCompilers` removal.
- L7 cleanup remains gated: keep `eng/PortableRuntimeIdentifierGraph.openharmony.json`, the
  workload pack `ridgraph/` mirrors, and the `stock-crossgen2` overlay/switch until in-tree
  R2R/Crossgen2 defaulting is validated on API 26 / API 22 / containers (R2R header,
  startup/perf, regression). No force-push/rebase/rewrite was performed.
- L7 validation run `52768555845` (`ohos-full-build`, ref `release/ohos-11.0.102`,
  `runtime_ref=release/ohos-11.0.2`, `aspnetcore_ref=release/ohos-11.0.2`, `in_tree_r2r=true`,
  `upload_release=false`) failed at preflight: `Microsoft.NETCore.App 11.0.2 is not installed;
  ... expected before the official 11.0.2 .NET release`. Wait for official 11.0.2 packs
  (expected 2027-01-12), update bootstrap/host-pack pins, then re-dispatch. No overlay/RID
  graph deletion was performed.
- L7 reference validation run `52852790072` on temporary `test/l7-intree-r2r-20261230`
  branches (`runtime_ref` = release/ohos-11.0.1 + `#139424`/`#139965`; `sdk_ref` =
  release/ohos-11.0.101-r8 + `#57753`; `aspnetcore_ref=release/ohos-11.0.1`;
  `buildid=20261113.1`; `in_tree_r2r=true`) completed **success** with `sdk-artifact: PASS`
  and artifact id `18286014131` (466,835,068 B), but the runtime framework stayed PureIL:
  `framework R2R: total=312 compiled=132 failed=180` (all 180 runtime refs non-R2R) and the
  runtime pack nupkg is 31,119,553 B vs 39,940,025 B overlay baseline (tarball 17,503,042 B
  vs 35,244,169 B). In-tree R2R defaulting is **not validated**; keep RID graph mirrors and
  stock-crossgen2 overlay/switch, and investigate runtime sfxproj in-tree R2R packaging plus
  the `crossgen-framework.py` refs-vs-libdir loop before cleanup.
- L7 fixes (2026-12-31): `88c5e3bb51` on `feature/openharmony` (and `3cec361c99` on the
  temporary validation branch) pass `IN_TREE_R2R_PACK_ARGS` to the second `clr.aot+packs`
  build and make `crossgen-framework.py` iterate `--libdir` for compile targets. Revalidation
  run `52863614749` completed **success** (artifact id `18290096302`, 567,139,639 B;
  `sdk-artifact: PASS`, `framework R2R: compiled=132 failed=0 total=132`). Runtime pack
  nupkg is now `43,823,508 B` (vs `31,119,553 B` PureIL / `39,940,025 B` overlay baseline)
  and runtime tarball `35,181,486 B` (vs `17,503,042 B` / `35,244,169 B`), confirming
  in-tree framework R2R without the out-of-tree overlay. API26/API22/container R2R header,
  startup/perf/regression validation remains the cleanup gate; keep RID graph mirrors and
  stock-crossgen2 until then.
- L7 validation evidence (2026-12-31, artifact `18290096302` / run `52863614749`):
  static header check found **101/181** runtime R2R images (CoreLib + 100 implementation
  assemblies; 80 non-R2R entries are 706,048 B type-forwarding facades; R2R payload
  71,543,296 B vs 72,284,672 B in installed GA 181/181 overlay pack), SDK/runtime tarballs
  matching pack, ASP.NET Core **132/132** in pack and tarball. API26 HAD-W32 (`StartupProbe`
  JIT `hello-maui-app`, stock 11.0 workload Sdk 1.0.4): baseline overlay vs in-tree managed
  Main→present median 443 vs 447 ms (+0.9%), AMS→present 1424 vs 1441 ms (+1.2%); `canvas
  presented`, no crash. API22 DEL-AL20 (Sdk 1.0.9 API22-compatible host/UI shell +
  `InvariantGlobalization=true` harness on both sides because 11.0 Sdk 1.0.4 host has direct
  `OH_ArkUI_NativeModule_GetNativeAccessibilityProvider` import and lacks app-local ICU
  staging): median Main→present 393.5 vs 394.5 ms (+0.25%), AMS→present 1856 vs 1831 ms
  (-1.3%); `canvas presented`, no crash (API22 band compat only; physical API20/23 still
  the release gate). QEMU TCG + Podman DockerHarmony API20/23/26 containers: in-tree full
  globalization/TZ smoke passed (`cultures=819` ICU72 API20, `860` ICU74 API23/26; TZ Europe/Berlin
  rc=0); controlled startup (same new muxer/hostfxr, 12 alternating runs, ASLR off) baseline
  vs in-tree medians 1310/1230 ms (-6.1%), 1050/1090 ms (+3.8%), 1020/1035 ms (+1.5%) —
  all within 5% regression bound. Keep RID graph mirrors/stock-crossgen2 until formal 11.0.2
  revalidation after official packs (expected 2027-01-12); cleanup not yet performed.

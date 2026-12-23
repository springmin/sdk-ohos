# eng/ohos-install tests

Offline regression tests for the installer, the codesign contract and the shipped SDK layout.
Each `.sh` test is self-contained (no network; transports and package sources are mocked where
needed) and prints a PASS/FAIL summary:

- `test-codesign-filewrites.sh` — codesign clean contract (incremental Inputs/Outputs stamp and
  `FileWrites` registration) in `Microsoft.NET.Sdk.OpenHarmony.targets`, plus its import from
  `Microsoft.NET.Sdk.targets`.
- `test-hostfeed-verification.sh` — build-time hostfeed digest enforcement (H-C1), mocked transport.
- `test-installer-verification.sh` — installer download-verification hardening (D-4), mocked transport.
- `test-install-from-pins.sh` — offline contract for `install-dotnet-from-pins.sh`: the versions.env
  thin wrapper installs the pinned layout through the vendored `dotnet-install.sh`, runs the shared
  post-install steps (DOTNET_ROOT/TMPDIR profile entries) and refuses an unpinned tarball.
- `test-sdk-arch-check.sh` — SDK architecture guard around `build/check-sdk-arch.py` (prune + tarball verify).
- `test-sdk-icu-assets.sh` — SDK host ICU layout/profile contracts: validates both API-band
  assets from a pinned workload bundle (`build/sdk-icu-layout.py`), stages `icu/<release>/` into
  the redist layout and shipping tarball, verifies invariant-removal in SDK artifacts
  (`verify-sdk-artifact.sh`), and checks API 20-22/23+ `ICU_DATA`/`LD_LIBRARY_PATH` profile
  and `dotnet-ohos` wrapper selection.
- `test-packsplit-equivalence.sh` — stage-4 monolith vs split pipeline equivalence against stubbed
  checkouts (6 cases; recreates its scratch dir at startup, see the header for `OHOS_PACKSPLIT_*`
  env vars; the `no-tarball` case pins the fail-closed abort when the sdk build produces no
  shipping tarball).
- `test-aot-host-provenance.sh` — **network-backed** provenance check for the GA host
  `Microsoft.DotNet.ILCompiler.11.0.0.nupkg` (SHA pin + the two OpenHarmony BuildIntegration
  targets). It is run by `.github/workflows/ohos-aot-host-provenance.yml`, not by the offline
  `ohos-install-tests` suite.
- `test-clean-machine-plan.sh` — offline dry-run contract for `clean-machine-ga.sh` (published
  SHAs, isolated install, 826/JIT/AOT phases). The full clean-machine gate is the self-hosted
  `.github/workflows/ohos-clean-machine.yml` job; see `clean-machine-ga.sh` for its env surface.
- `test-release-11.0.2-dispatch.sh` — offline contract for `release-11.0.2.sh --print-dispatch`:
  validation defaults to workflow ref and `sdk_ref` `prep/11.0.102`, release keeps
  `sdk_ref=release/ohos-11.0.102`, and `WORKFLOW_REF`/`SDK_REF` overrides are honored.

`check-elf-codesign.py` is a standalone, offline checker for the OpenHarmony `.codesign` ELF
section (port of the runtime half of `ElfSigner.IsValidlySigned`):
`python3 eng/ohos-install/tests/check-elf-codesign.py <elf>` exits 0 only for valid files.

The two tools above were rescued from the working scratch on 2026-10-03; the inventory and the
still-unmigrated scratch scripts are recorded in
`runtime-ohos/docs/plans/2026-10-03-ohos-scratch-script-rescue.md`.

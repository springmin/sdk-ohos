# P0 release guards (2026-12-10)

Follow-up to the 11.0.1 r8 release. The r4-r7 candidates failed because the
`no-shared` OpenSSL build omitted `OPENSSL_PIC`; these guards make that class
of failure fail fast and add a repeatable parallel-crypto gate.

## What landed

| Guard | File | Behavior |
| --- | --- | --- |
| PIC build check | `eng/ohos-install/check-ohos-toolchain.sh` | extracts the shim from the runtime/SDK tarball, requires the embedded compiler line to contain `-DOPENSSL_PIC`; fails with a rebuild recipe otherwise |
| PIC build check test | `eng/ohos-install/tests/test-openssl-pic-guard.sh` | fake tarballs with/without `-DOPENSSL_PIC`; asserts accept/reject |
| Parallel crypto gate | `.github/workflows/ohos-crypto-gate.yml` | self-hosted workflow runs `exportpar` 3/3 + 2/2, `keygenpar` 2/2, `x509par` 2/2 and TLS; PIC check is part of the probe script |
| Probe build fix | `eng/ohos-install/tests/crypto-probes/run-crypto-probes.sh` | builds from a temp copy outside the repo `global.json`, so a release SDK root works |
| Installer mirror preference | `eng/ohos-install/install-dotnet-ohos.sh` | `OHOS_INSTALL_PREFER_PROXY=1` tries `OHOS_INSTALL_PROXY` before GitHub (clean-machine tests on slow links) |
| Runner | `ohos-arm64-02` | listener restarted; the runner is online |

The OpenSSL build fix itself (`shared no-tests -fPIC`) is in
`eng/ohos-install/build/ohos-ci-env.sh` on `feature/openharmony` and on the r8
release branch.

## Evidence

- Guard on the real r8 runtime tarball: `PIC-safe OpenSSL 3.5.10: OK`.
- Guard on the withdrawn r4 runtime tarball: rejected with
  `without OPENSSL_PIC (no-shared)`.
- `test-openssl-pic-guard.sh`: PASS.
- `ohos-crypto-gate` run `48662510227`: PASS on the clean installer root
  (22 s).
- `ohos-install-tests` run `48662510331`: PASS (includes the new guard test).
- Clean install from the **official release URLs** (via the mirror) using the
  r8 pins:
  - `INSTALL_DIR=/storage/Users/currentUser/dotnet-11.0.101-r8-clean`
  - SDK `11.0.101`, runtime `11.0.1`, workload `1.0.12`
  - signed and verified; `dotnet --list-sdks` and `dotnet workload list` OK
  - crypto gate on that root: 18/18 + TLS PASS.

## Notes / remaining runner limitations

- `actions/checkout` still uses the runner's glibc `node24`, which cannot
  execute on OpenHarmony. Self-hosted OHOS gates must run from a local
  checkout (the crypto gate takes an `sdk_source` input; the MTP/JIT/AOT gates
  already clone local sources).
- The runner can still drop offline after long idle periods; restarting the
  `actions-runner-fd` listener reconnects it.
- The release tag for r8 points at the release-record commit `f2e74e3e53`;
  the P0 guard commit is post-release tooling on the same branch.

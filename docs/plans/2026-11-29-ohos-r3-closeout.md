# OpenHarmony .NET 11 r3 closeout (2026-11-29)

This closes the r3 line: the source-built SDK/runtime/workload plus the
plain-HAP startup fix and the fork-only dynamic OpenSSL spike.

## Shipped

| Component | Release | sha256 |
|---|---|---|
| SDK 11.0.100 | `v11.0.100-openharmony-r3` | `f203089f…` |
| Runtime 11.0.0 | `v11.0.100-openharmony-r3` | `c632a82d…` |
| Workload 1.0.4 | `workload-1.0.4` | `98aa7f45…` |
| Kit r3 | `kit-11.0.100-maui-11.0.10-r3` | see `kit-manifest.json` |

Workload 1.0.4 carries `Microsoft.OpenHarmony.Sdk 1.0.2`: a plain HAP with no
`OpenHarmonyUIPage` and no explicit ets shell now defaults to
`pages/Index` + the UI ArkTS shell and starts the managed `Main`.
`OpenHarmonyHeadless=true` keeps the headless route; a page paired with the
headless shell fails closed.

## Gate

- Local clean-machine gate `gate-r3j.log`: 826, JIT device (`pid=37980`),
  plain-HAP managed start (`pid=48003`), AOT device (`pid=52013`),
  `CLEAN-MACHINE GA PASS`.
- CI gate run `46261423250`: the gate step printed `CLEAN-MACHINE GA PASS`
  (826, JIT `pid=41784`, plain-HAP `pid=51348`, AOT `pid=58848`). The workflow
  conclusion was failure only because the runner's `upload-artifact` v4 input
  parser rejected `include-hidden-files`; that step was removed. Later reruns
  (local-source mode) still failed in the runner's JIT publish with the
  intermittent `csc` exit 139/hang; the local `gate-r3j` remains the full
  release evidence. The CI job uses the runner-local SDK/workload/AOT assets
  and local checkouts (all SHA-anchored); direct GitHub downloads fail with
  SSL EOF on this host.

## Fork-only dynamic OpenSSL spike

Branch `spike/ohos-dynamic-openssl` (not upstream):

- JIT and MAUI-host HAPs self-verify with canvas + hilog.
- NativeAOT HAP links the dlopen shim archive and ships app-local
  `libssl.so.3`/`libcrypto.so.3`.
- `RUNPATH=$ORIGIN` on the JIT shim and the AOT app ELF removes the need for a
  launcher/`LD_LIBRARY_PATH`.
- `MEASUREMENTS.md` records HAP size and cold start for static/dynamic JIT/AOT.

Dynamic app-local remains a servicing/portability option, not the GA default.

## Follow-ups

- `dotnet/runtime#136206` remains the CI-only upstream PR (`REVIEW_REQUIRED`).
- The r3 HAP target now has a device regression (`test/plain-hap-probe`) and
  off-device T15 coverage; keep both when changing the default page.
- An 11.0.1 servicing refresh still needs the same full build/gate sequence on
  `release/ohos-11.0.101-r2`; published 11.0.1 assets predate the fix.

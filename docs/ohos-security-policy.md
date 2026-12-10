# OpenHarmony .NET security support policy

**Status:** adopted 2026-12-11; applies to the 11.0.x line and later.
**Related:** `ohos-openssl-cve-runbook.md`,
`runtime-ohos/docs/plans/2026-12-10-ohos-openssl-security-decision.md`,
`runtime-ohos/docs/plans/2026-12-11-ohos-openssl-longterm-roadmap.md`.

## Supported lines

| Line | Runtime / SDK | OpenSSL | ICU | Workload | Status |
| --- | --- | --- | --- | --- | --- |
| 11.0.1 r8 | 11.0.1 / 11.0.101 | **3.5.10 LTS** | 75.1 | 1.0.12 | supported |
| 11.0.2 | 11.0.2 / 11.0.102 | 3.5.x LTS | 75.1 | 1.0.13+ | planned |

- OpenSSL **3.5 LTS** is supported upstream until 2030-04-08. New builds must
  not use 3.3 (EOL 2026-04-09) or 3.6 (EOL 2026-11-01).
- ICU has no upstream LTS program. 75.1 is the validated 11.0.x pin; 78.3/79.1
  are evaluated only for 12.0 with a separate validation.
- Each line pairs a runtime, SDK and workload version; workload versions do
  not repeat (`1.0.12` belongs to 11.0.1 r8, 11.0.2 uses `1.0.13+`).

## Vulnerability response

| Step | Target |
| --- | --- |
| Detect | OpenSSL security advisories + `check-openssl-updates.sh --fail-on-newer` (weekly release smoke) |
| Triage | 2 business days: affected code paths, exploitability, whether the static shim uses them |
| Critical / high refresh | 10 business days, as a new `-rN` release |
| Medium / low | next scheduled servicing cycle |
| Emergency exception | written decision in `docs/plans/`, linked from the release record |

Every OpenSSL CVE requires rebuilding the runtime/SDK/workload because the
crypto shim links OpenSSL statically. The step-by-step is in
[`ohos-openssl-cve-runbook.md`](ohos-openssl-cve-runbook.md).

## Static-linking caveat

The 11.0.x shim links OpenSSL statically (`libSystem.Security.Cryptography.Native.OpenSsl.so`
has only `libc.so` in `NEEDED`). This means:

- A CVE fix requires a full rebuild and a new `-rN` distribution, not a library
  swap.
- Static linking is redistribution; LICENSE/NOTICE obligations apply and are
  shipped in the SDK/runtime assets.
- Upstream review (`dotnet/runtime#136194`) treats static OpenSSL in an
  official SDK as a security problem. The long-term path is dynamic app-local
  OpenSSL or an OH_Crypto-backed `System.Security.Cryptography` provider.

The static model is accepted for the best-effort 11.0.x fork line only with
this policy and the runbook in place.

## Platform crypto kits (evaluated 2026-12-11)

- **X.509 chain validation:** the NetworkKit NDK `libnet_ssl.so` is app-facing
  and callable from .NET. The sorted-chain API validates a real public chain
  and hostname; a probe returned `rc=0 sorted=3` for `api.github.com`.
- **Raw TLS:** no raw TLS NDK. The only raw TLS socket is the ArkTS
  `TLSSocket` (HAP-only); `SslStream` therefore remains OpenSSL-backed.
- **Primitives:** `libohcrypto.so` and HUKS are available natively; a
  primitive provider is feasible but does not remove OpenSSL TLS/ASN.1.
- Details: https://github.com/springmin/runtime-ohos/blob/feature/openharmony/docs/plans/2026-12-11-ohos-x509-tls-kit-feasibility.md

## Release integrity

- **SDK releases are immutable.** A refresh uses `v<SDK>-openharmony-rN`; an
  existing `dotnet-sdk-*` asset is never overwritten.
- Runtime, ASP.NET Core, workload and the AOT mirror may be replaced only
  during the same coordinated refresh, before the release is announced.
- Every asset carries `SHA256SUMS`; `audit-release-assets.sh` must pass before
  the release is announced.
- Release tags point at the final source commit (pins and release record).
- Withdrawn candidates are marked `prerelease` with a withdrawn note; their
  assets stay for audit history.

## Verification gates

A release is not announced until all of these pass on the published shim:

1. `check-ohos-toolchain.sh` (OpenSSL version **and** `-DOPENSSL_PIC`).
2. `ohos-crypto-gate` / `run-crypto-probes.sh`: `exportpar` 3/3 + 2/2,
   `keygenpar` 2/2, `x509par` 8 2/2, TLS 1.3 + system CA.
3. MTP, Kestrel JIT, Kestrel NativeAOT + HTTP/3.
4. `audit-release-assets.sh` with the final pins.
5. Clean install from the official installer URLs.

## Disclosure

- Security fixes ship as normal releases; the project does not run a separate
  embargo beyond the upstream OpenSSL disclosure.
- Report suspected issues privately to the maintainers. Do not open a public
  issue for an unfixed vulnerability.
- Release notes name the OpenSSL version and link the upstream advisory.

## Exceptions

Any exception (for example shipping on an EOL OpenSSL line) requires:

- a written decision in `docs/plans/` with the risk and the review date;
- a linked release-record entry;
- a follow-up issue to remove the exception at the next cycle.

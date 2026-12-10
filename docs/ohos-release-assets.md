# OpenHarmony release asset freeze

This is the policy for .NET 11.0.x OpenHarmony releases. It exists because a
rebuild changes tarball/nupkg SHAs even when the source is identical (build IDs,
timestamps), and because the 11.0.1 release initially shipped OpenSSL 3.3.1
after the release branch missed the 3.6.5 pin.

## Rules

1. **One build, one gate, then freeze.** Build runtime/ASP.NET Core, the SDK,
   the workload bundle and the AOT mirror once; run MTP + JIT + NativeAOT on
   the resulting install root; then publish and do not rebuild.
2. **Pins follow the bytes.** Update `eng/ohos-install/versions.env` with the
   exact digests of the assets that were just published. `RUNTIME_TARBALL_SHA256`,
   `SDK_TARBALL_SHA256`, `WORKLOAD_BUNDLE_SHA256`, `SELFSIGN_SHA256` and the
   `aot_pack_sha256` entries are release data, not build inputs.
3. **SDK releases are immutable.** Once a `dotnet-sdk-*` asset exists, a refresh
   uses a `-rN` tag (`v11.0.101-openharmony-r3`), never an overwrite. Runtime,
   ASP.NET Core, workload and AOT mirrors may be replaced only during the same
   coordinated refresh, before the release is announced.
4. **Tags point at the final source.** After the refresh, force the release tag
   to the release-branch commit that carries the final pins. Historical `-ohos`
   tags remain download-only.
5. **Workload versions do not repeat.** `1.0.7` belongs to .NET 11.0.1; the
   next 11.0.x cycle uses `1.0.8` or later, even when the SDK band is unchanged.
6. **Toolchain minimum.** `OPENSSL_VERSION` must be a supported LTS line on
   an 11.0.x release branch. Since 2026-12-10 the 11.0.x line uses `3.5.10`
   (LTS, supported to 2030-04-08). The short-lived 3.6 line reached EOL on
   2026-11-01 and must not be used for new builds. The runtime, SDK tarball and
   NativeAOT pack must all embed the pinned version.
7. **PIC-safe OpenSSL.** Build OpenSSL with `shared` (which defines
   `OPENSSL_PIC`) and link the **static** `libssl.a`/`libcrypto.a`. A
   `no-shared` build corrupts the static shim under parallel RSA keygen /
   `ExportSubjectPublicKeyInfo` (jemalloc double free). The release gate must
   run the parallel crypto probes against the published shim.

## Release checklist

```sh
# 1. source pin guard (before the build)
sh eng/ohos-install/check-ohos-toolchain.sh

# 2. build / publish runtime + aspnetcore + SDK + AOT + workload
#    (ohos-full-build / ohos-workload-bundle)

# 3. built-artifact guard (runtime tarball embeds the pinned OpenSSL)
sh eng/ohos-install/check-ohos-toolchain.sh \
    --runtime-tarball runtime/artifacts/packages/Release/Shipping/dotnet-runtime-*.tar.gz

# 4. publish, then update versions.env with the new digests

# 5. release audit (pins + AOT/runtime cross-check)
sh eng/ohos-install/audit-release-assets.sh

# 6. device matrix on the final install root
#    MTP gate + hello-web JIT + hello-web NativeAOT (static OpenSSL)
```

The audit must pass before the release is announced. `--no-pins` is only for
the CI step that runs before the manual pin update; it still checks that the
AOT mirror and runtime release carry the same NativeAOT/ILCompiler assets.

## NativeAOT static OpenSSL

Build the OpenSSL archives first, then the direct crypto archive:

```sh
runtime-ohos/scripts/build-ohos-openssl-static.sh \
    --version 3.5.10 \
    --ndk /path/to/ohos-sdk \
    --out-dir /path/to/openssl-static

runtime-ohos/scripts/build-ohos-aot-static-openssl.sh \
    --openssl-dir /path/to/openssl-static \
    --icu-dir /path/to/ohos-icu \
    --out-dir /path/to/ohos-aot-static-openssl
```

Then publish the app with `OpenHarmonyStaticOpenSsl=true` and
`OpenHarmonyStaticOpenSslDir=/path/to/ohos-aot-static-openssl`. The helper
accepts `--source-tarball` for offline builds and pins the OpenSSL 3.5.10
tarball digest.

## Archive and retention

- Keep the initial plain release and every `-rN` release. Do not delete or
  overwrite published tags/assets; mark superseded releases in their notes.
- Never reuse a version (SDK `-rN` or workload manifest) for a different set of
  bytes.
- Keep the current and previous install roots/feeds for comparison; remove older
  temporary roots after the new release passes the full matrix.
- Keep one release record per version under `docs/plans/` and link it from the
  release notes.

## 11.0.1 evidence

- Final install root: `/storage/Users/currentUser/dotnet-11.0.101-final`
- Final AOT feed: `/storage/Users/currentUser/ohos-aot-feed-11.0.1-final-r3`
- Final static OpenSSL layout: `/storage/Users/currentUser/ohos-aot-static-openssl-11.0.1-3.6.5`
- MTP `48344827047`, JIT `48441311714`, NativeAOT `48441809049`,
  installer clean install `48440276613`, official installer URL install + JIT
  `48463697049`, AOT with OpenSSL 3.6.5 static libs `48443097169`,
  MTP on the installer root `48466138056`, guarded validation build
  `48466137691`, weekly release smoke `48468043076`.

## 11.0.1 r8 evidence (2026-12-10)

- OpenSSL 3.5.10 LTS, built `shared no-tests -fPIC` (compiler line carries
  `-DOPENSSL_PIC`); the shim links the static archives and is lock-free.
- Runtime `v11.0.1-openharmony-r8`, ASP.NET Core `v11.0.1-openharmony-r8`,
  SDK `v11.0.101-openharmony-r8`, workload `1.0.12`.
- Published shim: `exportpar 2 8` 3/3, `exportpar 8 8` 2/2, `keygenpar 2 4`
  2/2, `x509par 8` 2/2 — twice (16/16); TLS 1.3 + system CA pass.
- MTP (local, 2/2), Kestrel JIT (host), release audit PASS.
- NativeAOT + HTTP/3 device round on the unlocked device: HAP linked against
  the PIC static archive, signed, installed; `hello-web aot device round PASS`
  (health, `/`, h2c, TLS+HTTP/2, HTTP/3, `/sha1`, `/exec`, diagnostics,
  WebSocket echo).
- Build `sdk-ohos` run `48635032453`; workload `ohos-workload` run
  `48645214508`; AOT mirror `sdk-ohos` run `48645224997`.

## Security follow-ups

- [Security support policy](ohos-security-policy.md)
- [OpenSSL CVE runbook](ohos-openssl-cve-runbook.md)
- Long-term OpenSSL roadmap: https://github.com/springmin/runtime-ohos/blob/feature/openharmony/docs/plans/2026-12-11-ohos-openssl-longterm-roadmap.md

# P1 follow-ups after the 11.0.1 r8 release (2026-12-10)

## Upstream

| Item | State |
| --- | --- |
| `dotnet/runtime#136206` (OpenHarmony CI leg) | **merged** (2026-12-10); the upstream leg uses the MCR `azurelinux-4.0-net12.0-cross-openharmony-6.0-amd64` image, not the fork image |
| `dotnet/sdk#56733` (OpenHarmony SDK build) | **merged** (2026-12-10) |
| `dotnet/dotnet-buildtools-prereqs-docker#1863` | updated to **OpenSSL 3.5.10 LTS + `shared` (`OPENSSL_PIC`)**; public OpenSSL URL until the mirror carries 3.5.10; image rebuild/digest pending |

The 3.5.10 mirror upload is still open:
`.../external/OpenHarmony/openssl-3.5.10.tar.gz` (SHA
`809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03`) returns 404.
Until it exists, #1863 uses the SHA-pinned public release URL.

## MAUI kit

- The kit build with the r8 SDK + workload 1.0.12 succeeds:
  `make-device-test-kit.sh` built 5/5 AOT HAPs (26.0/20.0, with and without
  extra permissions), each with an 18.6 MB `libhello-maui-app.so` and
  `runtime-mode.txt=aot`.
- `test/p0-gate/rtm-pins.json` now pins workload **1.0.12** and the
  `sdk-ohos` branch **release/ohos-11.0.101-r8** (MAUI 11.0.10 unchanged).
- External signing for the real device needs a profile whose bundle matches
  the kit: the available debug profile is bound to `com.flectar.mail`, while
  the kit defaults to `mauidemo.dotnet.springmin.com`. For a device run either
  rebuild the kit with `OpenHarmonyBundleName=com.flectar.mail` and the
  matching ArkTS shell, or use the MAUI release profile.
- The full #59 acceptance suite is a MAUI kit cutover task on top of r8; the
  runtime release itself is not blocked by it.

## Release state

- `v11.0.1-openharmony-r8`, `v11.0.101-openharmony-r8`,
  `workload-1.0.12`; all gates passed.
- P0 guards: PIC check, crypto gate, clean installer install.
- 11.0.2 must use workload **1.0.13+** and keep the PIC-safe OpenSSL build.

## 2026-12-22 status note

- External signing material is now available and validated for the `mauidemo.dotnet.springmin.com`
  bundle: `~/Documents/develop-cert/maui demo profDebug.p7b` + `maui demo.cer` +
  `flectar-debug.p12` (`releasekey`); API26 and API22 HostApp product smoke passed with it.
  The earlier note that the only profile was bound to `com.flectar.mail` is historical.
- The device probes now support external signing, compileSdk override, API/TFM override and
  automatic screen-timeout restore; physical API20/API23 full HAP matrices remain the release gate.
- The full #59 acceptance suite / MAUI kit cutover is still tracked separately; see workload and
  runtime long-term schedules for remaining work. Workload r8/1.0.22 is local-only pending GitHub
  credentials; SDK workflow remains pinned to r7/1.0.21 until upload.

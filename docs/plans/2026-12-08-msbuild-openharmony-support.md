# MSBuild on OpenHarmony — support analysis

**Date:** 2026-12-08
**Scope:** does MSBuild support OpenHarmony, and what would upstream porting require?

## Verdict

MSBuild is split into two layers:

1. **The engine** (evaluation, scheduling, tasks) needs no OpenHarmony-specific
   code. The runtime fork makes `OperatingSystem.IsOSPlatform("Linux")` return
   true on OpenHarmony, and MSBuild's Unix detection then selects the Unix code
   paths. `dotnet msbuild` / `dotnet build` are the supported entry points; the
   native `MSBuild.exe` apphost is Windows-only.
2. **Building for OpenHarmony** (TFM/RID/pack resolution) is *not* an MSBuild
   core feature. It lives in the SDK fork and the `Microsoft.OpenHarmony.Sdk`
   workload: `TargetPlatformIdentifier=openharmony`, `TargetPlatformSupported`,
   the portable RID graph, and the apphost-less publish model.

Upstream has no explicit OpenHarmony support in either layer. The fork carries
the minimum changes needed, and they are concentrated outside MSBuild.

## Evidence

### Runtime: the Linux alias is the MSBuild enabler

`runtime-ohos/src/libraries/System.Private.CoreLib/src/System/OperatingSystem.cs`
(`TARGET_OPENHARMONY`):

```csharp
return platform.Equals(OSPlatformName, StringComparison.OrdinalIgnoreCase)
#if TARGET_OPENHARMONY
    // OpenHarmony is Linux-ABI ... callers that probe for Linux -
    // for example MSBuild's IsOSPlatform(OSPlatform.Linux), which selects sh
    // vs Windows-style Exec scripts - behave as on Linux on device, while
    // OPENHARMONY stays the canonical name.
    || platform.Equals("LINUX", StringComparison.OrdinalIgnoreCase)
#endif
```

The OS name stays `OPENHARMONY`; only the Linux probe is aliased.

### MSBuild: Unix detection and Exec

- `src/Framework/NativeMethods.cs`: `s_isUnixLike = IsLinux || IsOSX || IsBSD || IsHaiku`;
  `IsLinux => RuntimeInformation.IsOSPlatform(OSPlatform.Linux)`.
- `src/Tasks/Exec.cs`: `if (NativeMethodsShared.IsUnixLike)` writes `#!/bin/sh`
  scripts; the `cmd.exe` path is Windows-only.
- `src/MSBuild/MSBuild.csproj`: `RuntimeIdentifiers` are `win7-x86;win7-x64`;
  Unix runs `dotnet MSBuild.dll` (the CLI forwards to it).
- `FileUtilities` uses `Path.DirectorySeparatorChar` / `IsUnixLike` for path
  fixing and trailing slashes.

### SDK/workload: the actual OpenHarmony platform support

`ohos-workload/packs/Microsoft.OpenHarmony.Sdk/<ver>/Sdk/Sdk.targets`:

```xml
<PropertyGroup Condition=" '$(TargetPlatformIdentifier)' == 'openharmony' ">
  <TargetPlatformSupported>true</TargetPlatformSupported>
  <TargetPlatformDisplayName>OpenHarmony</TargetPlatformDisplayName>
  <RuntimeIdentifier Condition=" ... ">openharmony-arm64</RuntimeIdentifier>
  <_RuntimeIdentifierUsesAppHost Condition=" ... ">false</_RuntimeIdentifierUsesAppHost>
  <RuntimeIdentifierGraphPath Condition=" ... ">.../PortableRuntimeIdentifierGraph.openharmony.json</RuntimeIdentifierGraphPath>
</PropertyGroup>
```

`eng/PortableRuntimeIdentifierGraph.openharmony.json` adds `openharmony`,
`openharmony-arm`, `openharmony-arm64`, `openharmony-x64` (importing the Linux
arms). The SDK layout has OpenHarmony conditions for the redist, bundled
manifests, crossgen, and the CLI bakes sandbox defaults
(`DOTNET_EnableWriteXorExecute=0`, invariant globalization, no logo) for MSBuild,
csc and apphosts.

### Build infrastructure

The `msbuild` fork's `eng/common` already recognizes an OpenHarmony host:
`init-os-and-arch.sh` (`os=openharmony`),
`init-distro-rid.sh` (`openharmony.<api>-<arch>`), and
`cross/toolchain.cmake` (`OPENHARMONY`). That is for building MSBuild itself on
the device, not for the engine's runtime behavior.

## What works today

- `dotnet msbuild` / `dotnet build` select Unix paths (`/bin/sh`, `/`
  separators, no registry) because `IsUnixLike` is true.
- The SDK/workload resolves `net11.0-openharmony<api>` and
  `openharmony-arm64`, with the portable RID graph and apphost-less output.
- The device matrix exercises the published runtime, Kestrel/ASP.NET Core,
  HTTP/3 and `/exec`.
- The generated Sdk pack 1.0.4 (from the patched 1.0.3 source) auto-signs a
  plain `net11.0` test apphost on the device; `dotnet test` (MTP) passed 2/2
  without manual `dotnet selfsign`.
- The MAUI OpenHarmony slice builds with SDK 11.0.102 + the workload packs
  (`verify-slice.sh --slice-tfm`: OK).
- `dotnet watch build` works on device: the initial build succeeds, a file
  change triggers a rebuild (`Build succeeded` twice) with no file-watcher
  errors (inotify/FileSystemWatcher path).
- A device-side `dotnet build` now passes: SDK 11.0.100 + workload 1.0.6,
  `net11.0-openharmony26.0`/`openharmony-arm64`, 0 warnings, 5.4 s, produced a
  runnable `ohos-hello.dll`; `OperatingSystem.IsOSPlatform("openharmony")` and
  `("Linux")` are both true on device.
- `dotnet test` works through Microsoft.Testing.Platform: xUnit v3 + MTP
  (`global.json` `"test": { "runner": "Microsoft.Testing.Platform" }`),
  `DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1`, and a signed apphost. The
  workload's `AutoImport.props` now signs plain-TFM apphosts on an
  `openharmony-arm64` host (`OpenHarmonySignAppHost`), and
  `ohos-workload/scripts/run-ohos-tests.sh` wraps build/sign/test for CI; a
  `net11.0` test project passed 1/1 on device in 851 ms.

## Gaps and porting work

### If the runtime alias is not accepted upstream

MSBuild's Unix branches would be false on device. The minimal fixes:

- `NativeMethodsShared`: add `IsOpenHarmony` (or make `IsLinux` consider
  `OSPlatform.Create("OPENHARMONY")`), include it in `IsUnixLike`.
- Any other `OSPlatform` checks in `Microsoft.Build.Tasks` / `Utilities`
  (path, process, console) — audit with `grep -rn "OSPlatform"`.

### SDK/platform (the bulk of the work, already in the fork)

- `TargetPlatformIdentifier`/`TargetPlatformSupported` registration and the
  `Microsoft.OpenHarmony.Sdk` workload targets.
- `KnownFrameworkReference` / `KnownRuntimePack` for
  `Microsoft.OpenHarmony.App.Ref/Runtime/Host`.
- Portable and full RID graphs (`openharmony-*`).
- `NETCoreSdkRuntimeIdentifier` / `NETCoreSdkPortableRuntimeIdentifier` for an
  OpenHarmony-hosted SDK.
- Apphost-less publishing (`_RuntimeIdentifierUsesAppHost=false`; the HAP host
  loads hostfxr) and ELF signing (`OpenHarmonyCodesign`).
- NativeAOT (`Microsoft.DotNet.ILCompiler` for `openharmony-arm64`) and R2R
  crossgen2 host tools.
- NuGet RID fallback/restore for `openharmony-*`.
- Test platform (`Microsoft.NET.Test.Sdk`/testhost) on device — not validated.

### Not needed

- A native `MSBuild` apphost: use `dotnet msbuild`.
- MSBuild core target-platform logic: it is target-agnostic; the workload owns
  the TFM/RID mapping.
- `cmd.exe`/registry paths: already guarded by `IsWindows`/`IsUnixLike`.

## Validation gaps

1. ~~Device-side `dotnet build`~~ — confirmed working (see above).
2. MSBuild server/node reuse: the default build succeeded without `MSB4216`
   or pipe errors; an explicit two-build server-reuse check is still worth
   adding. Fallback remains `--disable-build-servers` / `-nodeReuse:false`.
3. `dotnet test`: the VSTest testhost still fails — `DotnetTestHostManager`
   resolves `dotnet` as `SpecialFolder.UserProfile/.dotnet/dotnet`
   (`/data/service/el2/.../Docs/.dotnet/dotnet`), which is inaccessible;
   `DOTNET_ROOT`/`DOTNET_HOST_PATH` are ignored. Use MTP instead (verified):
   xUnit v3 + `Microsoft.Testing.Platform`, set the `global.json` test runner,
   and set `DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1`. Apphost signing is
   handled by the workload's `OpenHarmonySignAppHost` target for plain-TFM
   projects on the OHOS host (next Sdk pack; `dotnet selfsign` remains the
   manual fallback) and by `scripts/run-ohos-tests.sh` in CI. A follow-up
   could make the VSTest testhost honor `DOTNET_ROOT` for VSTest projects.
4. `dotnet watch` (FileSystemWatcher/inotify) on device.

## Recommendation

Do not fork MSBuild core. Keep the runtime's Linux alias and the
SDK/workload platform registration, then add a device-side `dotnet build`
smoke test and a testhost check. If upstreaming, start with the runtime alias
and the portable RID graph/platform registration; the MSBuild engine changes
are small and only needed if the alias is rejected.

## 2026-12-22 status note

- MTP device test path is now validated on API 26 (xUnit v3 4.0.4 + MTP 2.5.3 proxy: 2/2 tests
  passed) and the workload selftests cover the host/device contract; the VSTest testhost
  limitation (ignores `DOTNET_ROOT`) remains a documented limitation unless fixed upstream.
- MSBuild server/node reuse and `dotnet watch` on device are still unverified follow-ups.
- Device-side `dotnet build` and SDK/workload flows have been validated repeatedly since; current
  release status is in `2026-12-11-ohos-12.0-readiness.md` and
  `runtime-ohos/docs/plans/2026-12-22-ohos-longterm-platform-schedule.md`.

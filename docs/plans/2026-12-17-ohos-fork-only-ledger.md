# sdk-ohos fork-only ledger (2026-12-17)

See runtime-ohos `docs/plans/2026-12-17-ohos-fork-only-ledger.md` for the consolidated table.

- `eng/PortableRuntimeIdentifierGraph.openharmony.json`: byte-identical mirror of runtime
  `PortableRuntimeIdentifierGraph.json`; exit condition: remove once upstream SDK bundles the
  OpenHarmony RIDs.
- `src/Cli/dotnet/OpenHarmonyEnvironmentDefaults.cs`, `src/Layout/redist/redist.csproj`: only
  generic W^X child-process/runtimeconfig bootstrapping remains on the SDK fork; the ICU
  invariant default was removed (full globalization comes from runtime ICU backend and
  `eng/ohos-install` `ICU_DATA` setup). Exit condition: upstream SDK build enablement when
  OpenHarmony is a supported platform.
- `eng/ohos-install/dotnet-ohos`, `postinstall.sh`, `install-dotnet-runtime.sh`: device
  distribution/self-sign/TMPDIR/`ICU_DATA` profile logic; stays fork-only by SDK review
  (#56732/#56733). Exit condition: replace with the OpenHarmony distribution installer.
- GSSAPI/SignalR: no local duplicates; upstream #136194 and #70737 remain the source of truth.
- Upstream PRs: dotnet/sdk#57618 (ReadyToRun target OS list), dotnet/sdk#56732/#56733 (generic
  RID graph/crossgen2/build enablement); no new upstream PR opened for this batch.

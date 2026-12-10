# OpenHarmony codesign task — API and security memo

**Status:** downstream-only. The task is not proposed for `dotnet/sdk` main;
this memo records the API surface and the invariants an upstream API review
would require.

## Public surface

`Microsoft.NET.Build.Tasks.OpenHarmonyCodesign`

| Member | Type | Notes |
| --- | --- | --- |
| `Directories` | `string[]` (required) | Directories to walk; symbolic links are never followed. |

The task is public because MSBuild instantiates it from
`Microsoft.NET.Sdk.OpenHarmony.targets`. The standalone `selfsign` tool shares
`ElfSigner` but is not part of the SDK public API.

## Behavior

- Walks each directory without following file or directory links.
- Signs ELF64 files only; non-ELF files are skipped after the 64-byte header
  probe, and known container/metadata extensions are logged at low importance.
- Already-valid self-signatures are skipped.
- A stale foreign signature on a rewritten apphost is replaced (the device
  rejects a signed file whose content changed with `EPERM`).
- A foreign signature that is still valid is retained and reported as
  `NETSDK1250`; `dotnet selfsign --force` is the explicit override.
- Failures are reported as `NETSDK1248`/`NETSDK1249`; the target fails the build
  rather than leaving an unsigned executable.
- The build and publish targets use incremental stamps and register them in
  `FileWrites` so `dotnet clean` removes them.

## Security invariants

- Signing writes in place only after refusing symlinks; no path outside the
  output tree is touched.
- Data appended after the original ELF (SingleFile trailer) is preserved.
- Malformed `.codesign` layouts are refused, not repaired.
- A foreign signature is never silently replaced.

## Tests

- `test/Microsoft.NET.Build.Tasks.Tests/GivenAElfSigner.cs` covers descriptor
  layout, digest, trailer preservation, idempotence, strip/resign, big-endian
  rejection, symlinks and foreign signatures.
- `eng/ohos-install/tests/test-codesign-filewrites.sh` covers the MSBuild
  target/stamp/clean contract.
- `eng/ohos-install/tests/check-elf-codesign.py` validates a signed ELF.

## Upstream path

If this is ever proposed upstream, the API needs a `dotnet/designs` review and
the diagnostic docs (NETSDK1247-1251) must land in `dotnet/docs`; until then the
implementation and docs stay in this fork. The distribution HAP signature is
owned by the workload, not this task.

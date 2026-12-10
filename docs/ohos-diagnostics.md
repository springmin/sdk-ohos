# OpenHarmony SDK diagnostics

These codes are emitted by the downstream OpenHarmony SDK task and signing
pipeline. They are documented here because the signing/sandbox behavior is
intentionally kept downstream (see dotnet/sdk#56733 and the workload).

| Code | Meaning | Action |
| --- | --- | --- |
| `NETSDK1247` | A file required for publishing was not found. | Publish without `--no-build`, or build with the same `Configuration`, `TargetFramework`, `RuntimeIdentifier` and `SelfContained` values. |
| `NETSDK1248` | Failed to enumerate a directory while signing OpenHarmony outputs. | Check that the output directory exists and is readable; do not sign through a symlinked directory. |
| `NETSDK1249` | Failed to sign an ELF file. | Check that the file is an ELF64, writable and not a symbolic link; re-run with a clean output tree if the file is corrupt. |
| `NETSDK1250` | The file already carries a `.codesign` section this signer did not create. | The signature was retained. Run `dotnet selfsign --force <file>` only when you intend to replace a foreign signature. |
| `NETSDK1251` | A symbolic link was skipped while signing. | Sign the real file instead, or remove the link from the output tree; the signer never follows links. |

The build/publish signing pass is idempotent: already-valid self-signatures are
skipped, stale signatures on rewritten apphosts are replaced, and SingleFile
trailers are preserved. The distribution signature (HAP payload/package) is
owned by `Microsoft.OpenHarmony.Sdk`/`OpenHarmony.Hap.targets`, not by the SDK
build pass.

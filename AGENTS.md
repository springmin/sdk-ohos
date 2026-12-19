# Agent Instructions

Instructions for GitHub Copilot and other AI coding agents working with the .NET SDK
repository and its OpenHarmony fork.

## Overview

This is `dotnet/sdk`, the repository for the core of the .NET SDK. It produces the
`dotnet` CLI driver and the MSBuild tasks, targets, templates, and resolvers that are
shared between the .NET CLI and Visual Studio. The build output is a complete, runnable
`dotnet` installation laid down at `artifacts/bin/redist/<configuration>/dotnet`
(`Debug` by default).

> **This checkout is the OpenHarmony fork**, not upstream `dotnet/sdk`: it is
> `springmin/sdk-ohos` (default branch `feature/openharmony`) with the sibling
> `runtime-ohos`, `aspnetcore-ohos`, `ohos-workload`, and `maui-ohos` checkouts.
> Microsoft does not build or publish OpenHarmony runtime/SDK packs. Read the
> [OpenHarmony fork](#openharmony-fork) and
> [upstream PR review rules](#upstream-pr-review-rules-must-follow) sections before
> changing `eng/ohos-install`, `docs/ohos-*`, or any `openharmony` condition.

For a high-level project description, build status, and contribution flow, see the
[README](README.md). For the canonical build/test/debug walkthrough, see the
[Developer Guide](documentation/project-docs/developer-guide.md).

### Agent orientation and memory

1. Read the [memory index](.github/memory/INDEX.md) first and load other memory files on demand.
2. For non-trivial work, also read [ARCHITECTURE.md](.github/memory/ARCHITECTURE.md) and
   [CONVENTIONS.md](.github/memory/CONVENTIONS.md).
3. For OpenHarmony work, read the fork docs (`docs/ohos-*.md`) and the sibling repository
   guidance first; the generic upstream guidance does not cover OpenHarmony packaging,
   signing, device gates, or release feeds.
4. Treat memory as orientation; cross-check important claims against linked primary sources.
5. Correct stale memory in the same change and keep the index synchronized.

### Grounding architecture and product claims

Treat this overview as an index, not as independent evidence. In plans, reviews,
root-cause analyses, and AI-facing documentation:

- Verify important architecture, product behavior, and ownership claims against primary
  sources and link the nearest evidence: code or project files for current behavior, and an
  ADR, design document, issue, or PR for decisions and history.
- Prefer repository-relative links for in-repo evidence and link the narrowest durable
  source. Do not cite this overview to support itself.
- When a cited in-repo source is relevant to the task, inspect it before relying on the
  claim; do not assume the link target's contents are already in context.
- Identify inference explicitly and cite its inputs. If sources disagree or evidence is
  incomplete, state the uncertainty instead of turning synthesis into fact; update stale
  context in the same change.

### What the SDK does

See [ARCHITECTURE.md](.github/memory/ARCHITECTURE.md) for product components and data flow,
[FILE_MAP.md](.github/memory/FILE_MAP.md) for repository locations, and
[API_MAP.md](.github/memory/API_MAP.md) for user-facing and extension surfaces.

### Repository boundaries and the VMR

An SDK command or build can expose behavior implemented by another .NET repository. Find
the component that defines the behavior before making a change; do not add an SDK
workaround merely because the symptom appears through `dotnet`, and do not infer ownership
from a diagnostic ID. See the canonical
[ownership map](.github/memory/ARCHITECTURE.md#ownership-boundaries).

### Before writing code

Before writing code, tests, or build logic, examine the closest implementation and its
tests. Follow the relevant conventions and explain any deliberate divergence. Check
whether sibling implementations, parallel templates, or shared test assets also need
the change.

When prior decisions or related changes are relevant to the task, consider a focused
history search and, where useful, available remote refs for `main` or active `release/*`
branches. If needed history or refs are unavailable, note the limitation and continue
with source discovery. Use a bounded remote lookup only when permitted.

### Build and test

- Build the redist SDK with `build.cmd` on Windows or `./build.sh` on Linux/macOS.
- Add `-test` / `--test` for the full suite and `-pack` / `--pack` for packages/installers;
  avoid these large operations in the routine inner loop.
- Use [`run-tests` skill](.agents/skills/run-tests/SKILL.md) for focused validation and
  [`incremental-test` skill](.agents/skills/incremental-test/SKILL.md) for supported
  `dotnet.Tests` changes.
- Product tests exercise `artifacts/bin/redist/<configuration>/dotnet`; ensure it contains
  the production change before trusting results.

| Switch | Effect |
| --- | --- |
| `-c` / `-configuration <Debug\|Release>` | Build configuration (default `Debug`). |
| `-test` (`-t`) | Run tests after building. |
| `-pack` | Build installers/packages (otherwise skipped for speed). |

Arguments not directly supported by the script are passed through to MSBuild (e.g.
`/t:UpdateXlf`, `/bl` for a binlog, `/p:Property=Value`).

Canonical scenarios:

- Build the full redist SDK: `build.cmd` (Windows) or `./build.sh` (Linux/macOS).
  - The script first restores a repo-local .NET SDK to `.dotnet/dotnet`, then builds the SDK.
    Invoke that bootstrap SDK directly as `./.dotnet/dotnet <args>` when you need a `dotnet`
    that resolves against this repo.
  - The built SDK is output to `artifacts/bin/redist/<configuration>/dotnet` (`Debug` by default).
  - The first build is slow; subsequent builds are incremental.
- Run tests through the `run-tests` skill. It selects the appropriate focused, scoped, or
  full-suite workflow and retains actionable diagnostics for focused runs (see
  [Testing](#testing)).
- Release build: `build.cmd -c Release`.
- Validate changes locally using the SDK you built at
  `artifacts/bin/redist/<configuration>/dotnet` (`Debug` by default).

See [TESTING_STRATEGY.md](.github/memory/TESTING_STRATEGY.md) and the
[Developer Guide](documentation/project-docs/developer-guide.md).

## Guardrails

These are hard boundaries for agents working in this repo. Treat them as "must not" rules.

### Keep isolated SDK runs out of the user PATH

When invoking an isolated SDK with a temporary `DOTNET_CLI_HOME`, set
`DOTNET_ADD_GLOBAL_TOOLS_TO_PATH=0` before the first `dotnet` invocation to prevent
first-run setup from modifying the Windows user PATH.

### Flag user-visible behavior

Call out intentional user-visible behavior or contract changes in the final handoff.
User-facing documentation lives in [dotnet/docs](https://github.com/dotnet/docs), so also
state whether the change needs a dotnet/docs update. Use the
[`update-docs` skill](.agents/skills/update-docs/SKILL.md#check-user-facing-documentation-dotnetdocs)
to route it. Recommend labels and dotnet/docs issues in the handoff; do not apply labels or
file issues unless asked.

### Do not hand-edit generated files

Some files are produced by tooling and are overwritten the next time the build or a
generation step runs. Editing them by hand causes drift and merge conflicts. Never
manually edit:

- **`.xlf` localization files.** Change the source `.resx` strings instead, then
  regenerate the `.xlf` with the `/t:UpdateXlf` MSBuild target. Correctly regenerated
  entries have a state of `needs-review-translation` or `new`. See
  [Localization](documentation/project-docs/Localization.md) for the full workflow.
- **Generated man pages** under `documentation/manpages/sdk`. These are generated from
  documentation; change the upstream documentation in https://github.com/dotnet/docs instead.
- **Generated workflow lock files** (`.github/workflows/*.lock.yml`).
- More broadly, any file marked `linguist-generated=true` in `.gitattributes`.

### Preserve CI telemetry correlation

Set `DOTNET_CLI_TELEMETRY_SESSIONID` in every CI workflow and pipeline entry point. Set
the variable at the workflow or pipeline scope. Job scope is valid for a single-job
workflow. Use the applicable value without changes:

- GitHub Actions:
  `gha-${{ github.repository_id }}-${{ github.run_id }}-${{ github.run_attempt }}`
- Azure DevOps:
  `azdo-$(System.CollectionId)-$(System.TeamProjectId)-$(Build.BuildId)`

When you change shared CI environment variables, preserve this variable. See
the [developer guide](documentation/project-docs/developer-guide.md#ci-workflow-telemetry-correlation)
for the required YAML and the reason for this variable.

## OpenHarmony fork

This checkout is `springmin/sdk-ohos`, a fork of `dotnet/sdk` whose default branch is
`feature/openharmony`. It produces the OpenHarmony SDK/runtime distribution together
with the sibling `runtime-ohos`, `aspnetcore-ohos`, `ohos-workload`, and `maui-ohos`
checkouts. Microsoft does not publish OpenHarmony packs; keep OpenHarmony-only build
gates, feeds, signing steps, and install workarounds in these forks.

### Build, install, and validation

- Full product from source (runtime -> aspnetcore -> SDK redist):
  `bash eng/ohos-install/build/build-ohos-all.sh`.
  It uses `RUNTIME_REPO`, `SDK_REPO`, `ASCORE_REPO`, `OHOS_NDK_HOME`, `OPENSSL_DIR`, and
  `ICU_DIR`; sibling checkouts are the defaults. Prepare the cross toolchain, OpenSSL,
  and ICU with `bash eng/ohos-install/build/ohos-ci-env.sh --prefix <dir>`, then export
  the three paths it prints.
- SDK leg: `./build.sh -os openharmony -arch arm64`. Always pass `-os openharmony`;
  without it `build.sh` configures the host OS. A full product build needs the local
  runtime feed, version overrides, and RID-graph override, so use `build-ohos-all.sh`
  rather than reproducing those by hand.
- Install a release: `sh eng/ohos-install/install-dotnet-ohos.sh sdk` (or `runtime`);
  `INSTALL_DIR` overrides `$HOME/.dotnet`. OpenHarmony executes only ELF files that
  carry a `.codesign` section, so never strip signatures or run an unsigned tarball.
- NativeAOT is enabled for `openharmony` through the synced Arcade
  `NativeAotSupported.props` (the fork no longer ships a local `NativeAotSupported=false`
  override). `src/Layout/Directory.Build.props` still keeps the SDK's own `dotnet-aot`
  layout publish behind the `_DotnetAotTargetOSSupported` whitelist; that is an explicit
  SDK platform limitation, not a `NativeAotSupported` gate. Do not re-enable the
  `dotnet-aot` layout publish without a real OpenHarmony toolchain and end-to-end AOT
  validation.
- The SDK tarball is post-processed by `eng/ohos-install/build/patch-msbuild-pipe.py` so
  MSBuild/Roslyn pipes use `TMPDIR`; OpenHarmony denies AF_UNIX `bind()` in `/tmp`. Do
  not drop this step, or task hosts fail with MSB4216 and compilers silently fall back
  to in-process compilation after a long timeout.
- Focused installer/script tests: run the relevant
  `sh eng/ohos-install/tests/test-<name>.sh`; the `ohos-install-tests` workflow lists the
  current set. The clean-machine gate is
  `sh eng/ohos-install/tests/clean-machine-ga.sh` on a
  `[self-hosted, openharmony, ohos-arm64]` runner; container jobs use the prereqs image
  documented in [ohos-ci-container-builds.md](docs/ohos-ci-container-builds.md).

### Device and runner quirks

- Use the authorized `hdcp4` server and loopback
  `127.0.0.1:$(param get persist.hdc.port)`; never pre-create `hdckey*` with OpenSSL.
  See [ohos-device-runner.md](docs/ohos-device-runner.md).
- Keep `TMPDIR` short: MSBuild's AF_UNIX sockets are limited to 108 bytes. Keep the
  MSBuild server/node reuse enabled (`MSBUILDDISABLENODEREUSE=1` and `-nodeReuse:false`
  wedge), and use `-noconlog` plus a file logger. Never let another process append to
  that same log file.
- Judge success by artifacts (`verify.dll`, the `[suite]` line, `.hap`), not process
  exit: `dotnet` can complete the work and then hang during shutdown. Run bounded steps
  in their own process group and SIGKILL on timeout. Full list:
  [ohos-runner-platform-notes.md](docs/ohos-runner-platform-notes.md).

### Versioning and naming

- Use `openharmony` for RIDs, MSBuild properties, and preprocessor symbols
  (`openharmony-arm64`, `TargetsOpenHarmony`, `TARGET_OPENHARMONY`) and `OpenHarmony`
  in prose. Do not use `ohos`, `linux-ohos`, or `HarmonyOS` as the platform name; the
  NDK toolchain's CMake contract name `ohos` is the only exception. Existing release
  asset names and frozen pins keep their historical `ohos` spelling; do not rename them.
- Keep product/tool versions and digests in `eng/ohos-install/versions.env` (single
  source). Release tags are `<version>-ohos` for frozen build lines and
  `<version>-openharmony` for distribution; keep runtime, aspnetcore, and SDK on one
  version line. Read [ohos-maui-ga-freeze.md](docs/ohos-maui-ga-freeze.md) before
  changing pins or publishing a kit.
- The fork's RID graph is `eng/PortableRuntimeIdentifierGraph.openharmony.json`;
  `build-ohos-all.sh` injects it into the bootstrap SDK. Do not edit generated copies
  under `.dotnet/` or an installed SDK. The fork currently maps arch RIDs to
  `linux-musl-<arch>` for bootstrap pack compatibility; that is a fork deviation, not
  the upstream RID model, so do not "fix" it without a full `build-ohos-all.sh`
  validation.
- Workload and SDK-pack changes belong in `ohos-workload`, not this repository.

## Upstream PR review rules (must follow)

These are recurring maintainer review blocks on `springmin`'s upstream `dotnet/*` PRs.
Treat them as merge requirements, not suggestions.

### Platform identity and naming

- Use the full `openharmony` identity: `openharmony-arm64`, `TARGET_OPENHARMONY`,
  `TargetsOpenHarmony`, `IsOpenHarmony`, and
  `OperatingSystem.IsOSPlatform("openharmony")`. Do not introduce `ohos`, `linux-ohos`,
  `TARGET_OHOS`, `TargetsOhos`, `HarmonyOS`, or `HarmonyOS (OpenHarmony)`; CMake's
  toolchain contract name `ohos` is the only exception.
- OpenHarmony is not Linux. Do not make `OperatingSystem.IsLinux` return true, do not
  import `linux-musl` into the base `openharmony` RID, and do not hardcode Linux syscall
  numbers behind Linux guards. Top-level OS RIDs import `any`; use explicit capability
  checks instead (dotnet/runtime#136211, #132953).
- Do not conflate OpenHarmony and HarmonyOS in comments or code
  (dotnet/runtime#132827).

### Scope and shared-code fit

- Generalize instead of special-casing OpenHarmony: reuse the Android/FreeBSD pattern,
  `_targetOS`, `_LocalAppHostRuntimeIdentifiers`, and existing lists/properties; put new
  entries next to their analogs and delete duplicated switches (dotnet/runtime#136185,
  dotnet/sdk#56732). Use the OpenBSD port series as the reference for ordering and scope.
- Do not add platform TFM/shim special cases that FreeBSD and other unsupported OSes do
  not need (dotnet/runtime#136186, #136185).
- When upstreaming a new RID, add it only to the current TFM's list. Do not backfill older
  `net10`/`net11` lists in the same upstream PR unless it is an intentional backport; keep
  runtime, aspnetcore, and SDK target branches aligned (dotnet/sdk#56733). In this fork,
  do not remove existing OpenHarmony entries from older lists without proving the
  11.0.100 layout still builds.
- For upstream `dotnet/runtime`, update `PortableRuntimeIdentifierGraph.json`; never edit
  the frozen `src/libraries/Microsoft.NETCore.Platforms/src/runtime.json`
  (dotnet/runtime#132953). In this fork, edit the OpenHarmony graph named above.
- For OpenHarmony assume CoreCLR. Do not add Mono dependencies or Mono special cases
  (dotnet/runtime#132953).

### PR scope and evidence

- Keep one area/owner per PR. Include the reproduced failure, the verification, and the
  regression test in the same PR; do not split a fix and its test
  (dotnet/runtime#136354, #136194).
- Avoid isolated one-line/static-analysis PRs with no reproduced failure. Batch early
  port work into substantial PRs, then switch to per-area PRs; stacked PRs are preferred
  for a series (dotnet/runtime#136132, #132827).
- A consolidated multi-area PR needs sign-off from every area owner and is slower than
  per-area PRs after the initial port (dotnet/runtime#136194, #135839).
- If an owner says a redesign will fix the problem, wait for it and split unrelated
  changes out; do not force a workaround into the shared code (dotnet/runtime#132827).

### Code hygiene

- Comments must explain a non-obvious "why". Delete comments that restate code, are
  verbose, mention unrelated platforms, contradict the condition, or point to closed
  issues; update them when conditions change. This was a recurring review comment
  (dotnet/runtime#135808, #135863, #136185, dotnet/sdk#56733).
- Do not delete existing code or conditions without explaining why.
- Remove dead code and redundant workarounds: unused macros/probes/conditions, redundant
  `DlOpenCandidate`, stale `#if` blocks. Check the platform libc first; do not shim an
  API it already exports. Match `#cmakedefine01` semantics: use `#if HAVE_X`, not
  `!defined(HAVE_X)` (dotnet/runtime#136194).
- If a limitation looks like a CMake/NDK bug, investigate and file it upstream; if a
  workaround stays, state the exact removal condition (for example a minimum CMake
  version) (dotnet/runtime#135863).
- Match fallback behavior to surrounding code. Do not add disruptive logging, and do not
  add a fallback for an unrecoverable failure such as executable allocation; fix the
  root cause (dotnet/runtime#136198, #136212).

### Crypto and platform APIs

- Do not propose static linking or redistributing OpenSSL for upstream builds (security
  updates and legal/export concerns). Apps bring their own OpenSSL; preserve Linux probe
  order and keep sibling lookup as a last-resort fallback. The fork's static shim is
  fork-only (dotnet/runtime#136194).
- Do not expose platform-internal libraries as public API (for example OHOS's
  `libssl_openssl`); document the app-facing API instead (dotnet/runtime#136194).
- Do not bypass seccomp with SIGSYS handlers or rely on holes in sandbox policy. Ask the
  platform to allowlist the syscall (for example `close_range`) and track removal of the
  fallback (dotnet/runtime#132953, #136194).

### Tests and CI

- A regression test belongs in the same PR as the fix, must exercise the failing path,
  and must not skip the value it is trying to assert (read the sysfs speed before
  treating `Speed == 0` as "skip") (dotnet/runtime#136354, #136194).
- Put OpenHarmony CI legs in the `runtime-community` pipeline, not the main `runtime`
  pipeline. External contributors cannot queue it; ask a maintainer for
  `/azp run runtime-community` (dotnet/runtime#136206).

### Upstream versus fork

- Microsoft feeds are not an acceptance criterion: the .NET team will not build or
  publish OpenHarmony packs. Follow the FreeBSD/RISC-V bootstrapped model and keep
  OpenHarmony feeds, gates, and install workarounds in this fork; do not add them to
  `dotnet/sdk` main (dotnet/sdk#56733).
- Do not extend Microsoft's `dotnet-install` script with internal switches such as
  `--azurefeed`; write an OpenHarmony-specific setup script for OpenHarmony endpoints
  (dotnet/install-scripts#752).
- Use shared Arcade properties (`NativeAotSupported`, `ExcludeFromBuild`) instead of
  hardcoding NativeAOT conditions per repo; fix the shared property in arcade
  (dotnet/aspnetcore#69952).
- Changes under `eng/common` belong in `dotnet/arcade` first; they sync back to product
  repos. Do not hand-edit the synced copies in a product repo (dotnet/runtime#132953).
- New prereqs/container inputs must survive network isolation: pin the exact artifact
  version and SHA-256, and prefer `netcorenativeassets` or an already-allowed mirror over
  unversioned vendor URLs (dotnet/dotnet-buildtools-prereqs-docker#1786).

## External Dependencies

Adding or updating a dependency is a repo-wide compatibility and supply-chain change.
Follow [CONVENTIONS.md](.github/memory/CONVENTIONS.md#dependency-management).

## Coding Style

Follow [CONVENTIONS.md](.github/memory/CONVENTIONS.md) and the nearest area `AGENTS.md`.

### Target framework properties

Never hardcode the current TFM in a project. See
[CONVENTIONS.md](.github/memory/CONVENTIONS.md#framework-and-build-constraints).

## Testing

- Large changes should always include test changes.
- The Skip parameter of the Fact attribute to point to the specific issue link.
- Use the `run-tests` skill for every local test execution. Choose projects from
  `test/ConditionalTests.props`
  when the changed paths match a configured scope, or use its fallback mappings for
  unscoped common areas. Run one project, class, or method with detailed live output and
  retained TRX/binlog diagnostics.
- For incremental test runs of `dotnet.Tests` (avoids slow full `build.cmd`), use the `incremental-test` skill.
- Follow [`test/AGENTS.md`](test/AGENTS.md) and
  [TESTING_STRATEGY.md](.github/memory/TESTING_STRATEGY.md) for test framework, assets,
  parallelism, conditional scopes, snapshots, and Helix guidance.
- This repo uses conditional test filtering to skip expensive test suites on PRs when
  relevant source files have not changed. When adding new test projects, consider
  registering them as a scope in [`test/ConditionalTests.props`](test/ConditionalTests.props).
  See [`documentation/project-docs/pr-test-filtering.md`](documentation/project-docs/pr-test-filtering.md) for details.

## Reviewing code

To review a pull request or local changes, use the [`code-review` skill](.agents/skills/code-review/SKILL.md).

## Investigating PR validation failures

1. Read the PR and its comments/reviews. Check for references to other PRs or issues where the problem might have already been solved.
2. Use the `ci-analysis` skill (if available) to diagnose build failures.

## Reporting AI-enablement gaps

Missing test or diagnostic support that blocks verification or failure investigation is
an AI-enablement gap. When you encounter one, use the
[`report-ai-enablement-gap` skill](.agents/skills/report-ai-enablement-gap/SKILL.md).

## Keeping AI context and docs in sync

Before completion, run the [`update-docs` skill](.agents/skills/update-docs/SKILL.md). It owns the
required checklist for memory, instructions, `AGENTS.md`, skills, agents, contributor
documentation, help, snapshots, and localized resources.

If the change is genuinely internal and unobservable to users, contributors, or agents, no artifact update is needed — but make that a deliberate call, not an oversight.

Correct once: when a task fixes a recurring agent failure, also fix its cause in the harness
(the owning `AGENTS.md`, skill, memory file, test, or analyzer) so the same correction is not
needed again; `update-docs` lists where each kind of fix belongs.

For AI artifact ownership, change requests, review, and retirement, see [AI artifacts](documentation/project-docs/ai-artifacts.md).

# OpenHarmony device runner: network and local-asset workarounds

The `ohos-clean-machine-ga` workflow runs on the self-hosted OpenHarmony
device runner (`ohos-arm64-01`). Two runner properties shape the workflow:

1. **Direct github.com egress is unreliable.** A fresh `git clone` or a large
   release-asset download from `github.com` fails with
   `OpenSSL SSL_read: unexpected eof while reading`. `gh` API calls and small
   requests may still work.
2. **The runner already has the release toolchain and device.** The SDK,
   workload bundle, AOT pack feed, and the `maui-ohos` slice used by the local
   release gate are present under `/data/storage/el2/base/tmp/opencode` and
   `/storage/Users/currentUser/springsources`.

## Workflow rules

- `ohos-clean-machine-ga` has `use_local_sources` (default `true`): it runs
  from `/data/storage/el2/base/tmp/opencode/sdk-r3-release` and
  `/storage/Users/currentUser/springsources/ohos-workload`, so no GitHub clone
  is needed. Set `false` to exercise the gh-proxy clone path.
- The workflow sets `KEEP=1` so a failed gate leaves `CLEAN_ROOT/logs` on the
  runner for triage. `skip_aot=true` is the escape hatch for the known
  intermittent `csc` hang/crash in the AOT publish; the local full gate remains
  the AOT evidence.

- Clone repositories through the mirror, not `actions/checkout`:

  ```sh
  git clone --depth 1 \
    https://gh-proxy.com/https://github.com/springmin/sdk-ohos.git "$GITHUB_WORKSPACE"
  git clone --depth 1 \
    https://gh-proxy.com/https://github.com/springmin/ohos-workload.git \
    "$RUNNER_TEMP/ohos-src/ohos-workload"
  ```

- Keep `ohos-workload` and `maui-ohos` **siblings** of the SDK checkout, not
  children. A child inherits `sdk-ohos/global.json` and `NuGet.config`
  (dnceng feeds), and the 826 restore may hang on the blocked feed.
- Use the verified local `maui-ohos` slice:

  ```sh
  MAUI_SLICE_DIR=/storage/Users/currentUser/springsources/maui-ohos/src/Core/src/Platform/OpenHarmony
  ```

- When dispatching the gate, pass the local SHA-pinned assets (all values are
  also in `eng/ohos-install/versions.env`):

  ```sh
  gh workflow run ohos-clean-machine-ga -R springmin/sdk-ohos \
    --ref release/ohos-11.0.100-r3 \
    -f skip_device=false -f cold_nuget=false \
    -f sdk_tarball=/data/storage/el2/base/tmp/opencode/r2-source-artifact/sdk/artifacts/packages/Release/Shipping/dotnet-sdk-11.0.100-openharmony-arm64.tar.gz \
    -f workload_bundle=/storage/Users/currentUser/springsources/ohos-workload/dist/openharmony-workload-1.0.4.tar.gz \
    -f sdk_sha256=f203089f234d7d623d097c863b0867f5e8f771b6e53cff1829249eb9d9a238e9 \
    -f workload_sha256=98aa7f453213252bdc4edf8ce36d7be0ad48f4e3b62d789c03c62ad2e1ed2e00 \
    -f workload_version=1.0.4
  ```

- The gate uses the local NativeAOT feed to avoid release-asset downloads:

  ```sh
  AOT_ASSETS=/data/storage/el2/base/tmp/opencode/aot-assets-11
  ```

- Do not upload artifacts with `actions/upload-artifact@v4` on this runner:
  the installed v4 action rejects `include-hidden-files` even at its default.
  The workflow keeps the gate logs in the job stdout; local runs keep them via
  `KEEP=1` under `CLEAN_ROOT/logs`.

## Device notes

- `HDC`/`UDID` come from the `OHOS_HDC` / `OHOS_UDID` repository secrets. The
  local device helper is `/data/storage/el2/base/tmp/opencode/hdc-wireless`.
- The gate installs the `mauidemo.dotnet.springmin.com` bundle for the JIT,
  plain-HAP, and AOT device checks; run them serially.
- Heavy builds on the same host may be present (for example an unrelated HAP
  build). The AOT memory guard ignores `hvigor`/ArkTS daemons; it waits only
  for `ninja`, `cmake`, `clang++`, `dotnet build/publish/restore`, and `ilc`.

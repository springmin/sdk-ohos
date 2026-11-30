# OpenHarmony device runner: network, local assets, and hdc recovery

This is the 11.0.1 line copy of the runner notes. The r3 equivalent lives on
`release/ohos-11.0.100-r3`.

The `ohos-clean-machine-ga` workflow runs on the self-hosted OpenHarmony device
runner (`ohos-arm64-01`). Two runner properties shape the workflow:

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
  from `/data/storage/el2/base/tmp/opencode/sdk-11.0.101-r2` and
  `/storage/Users/currentUser/springsources/ohos-workload`, so no GitHub clone
  is needed. Set `false` to exercise the gh-proxy clone path.
- The workflow sets `KEEP=1` so a failed gate leaves `CLEAN_ROOT/logs` on the
  runner for triage. `skip_aot=true` remains the escape hatch for the known
  intermittent `csc` hang/crash in AOT publish; the AOT publish also has a
  time bound and retries.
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
    --ref release/ohos-11.0.101-r2 \
    -f skip_device=false -f cold_nuget=false -f skip_aot=false \
    -f sdk_tarball=/path/to/dotnet-sdk-11.0.101-openharmony-arm64.tar.gz \
    -f workload_bundle=/storage/Users/currentUser/springsources/ohos-workload/dist/openharmony-workload-1.0.6.tar.gz \
    -f sdk_sha256=6a09613fa13f18531d00438e9b81b9c407fdc5ed17bbf2f9770666f531a3c0b5 \
    -f workload_sha256=da143c97600701864ce835b39a5a6dabc79b56a5c38c59b8d107872416977398 \
    -f workload_version=1.0.6
  ```

  Download the SDK asset from `v11.0.101-openharmony-r2` first (sha256
  `6a09613fa13f18531d00438e9b81b9c407fdc5ed17bbf2f9770666f531a3c0b5`), or
  point `sdk_tarball` at a local mirror. The old local `fullbuild-11.0.1`
  extraction was removed during cleanup.

- The gate uses the local NativeAOT feed to avoid release-asset downloads:

  ```sh
  AOT_ASSETS=/data/storage/el2/base/tmp/opencode/aot-assets-11.0.1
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

## hdc authorization recovery

The hdc server authenticates to the local daemon with a **HUKS-wrapped key**.
Do **not** pre-create `hdckey`, `hdckey.key`, or `hdckey.pub` with OpenSSL: the
hdc server cannot load an OpenSSL key and the daemon rejects the signature
(`load prikey ... failed`, `Auth failed`, `DAEMON_UNAUTH`). The server must
generate its own key pair.

Symptom of a mismatched key:

```text
RsaSignAndBase64: load prikey from file(.../hdckey) failed
ServerSessionHandshake: Auth failed
target 127.0.0.1:<port>  TCP  Unauthorized
```

Recovery:

```sh
HDC=/storage/Users/currentUser/.ohos-tools/hdcp4
HOME=/data/storage/el2/base/tmp/opencode/hdc-home

# Stop the old server and remove the stale sandbox socket.
for p in $(ps -eo pid=,comm= | awk '$2=="hdcp4"{print $1}'); do kill -9 "$p"; done
rm -f /data/storage/el2/base/tmp/h

# Remove old keys; the server generates a fresh HUKS key pair on startup.
rm -f "$HOME/.harmony/hdckey" "$HOME/.harmony/hdckey.key" "$HOME/.harmony/hdckey.pub"
mkdir -p "$HOME/.harmony"

HOME="$HOME" nohup "$HDC" -m -s >/tmp/hdc-server.log 2>&1 &
sleep 2

PORT="$(param get persist.hdc.port | tr -d ' \r\n')"
HOME="$HOME" "$HDC" tconn "127.0.0.1:$PORT"
HOME="$HOME" "$HDC" list targets -v     # expect TCP Connected
HOME="$HOME" "$HDC" -t "127.0.0.1:$PORT" shell 'bm get --udid'
```

Notes:

- Use **loopback** `127.0.0.1:$(param get persist.hdc.port)`. The LAN address
  (for example `7.247.187.221:...`) may be unreachable from the sandbox shell
  even when the daemon is up.
- The hdc daemon shows a `USBDebugDialog` for a new key; it can close after a
  few seconds. Approve **Allow / 始终允许** immediately, or repeat
  `tconn` until the target is authorized.
- The self-generated key is accepted without an OpenSSL key exchange. Once
  `list targets -v` shows `TCP Connected`, the gate can install and start HAPs.
- After a reboot the wireless-debugging port changes; always reread
  `param get persist.hdc.port`.
- A minimal wrapper for the measurement/gate scripts:

  ```sh
  #!/bin/sh
  export HOME=/data/storage/el2/base/tmp/opencode/hdc-home
  HDC=/storage/Users/currentUser/.ohos-tools/hdcp4
  PORT=$(param get persist.hdc.port | tr -d ' \r\n')
  exec timeout 900 "$HDC" -t "127.0.0.1:$PORT" "$@"
  ```

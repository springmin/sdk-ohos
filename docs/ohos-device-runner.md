# OpenHarmony device runner setup

The clean-machine gate needs an authorized hdc connection on the self-hosted
runner. On the MateBook the local wireless debugging port changes when the
toggle is restarted, and a fresh `hdc` server key is not trusted; use the
already-authorized `hdcp4` server instead.

## Prerequisites

- Developer options: **USB debugging** on (`persist.sys.usb.config=hdc_debug`).
- **Wireless debugging** on; get the current port with:
  ```sh
  param get persist.hdc.port
  ```
- `hdcp4` at `/storage/Users/currentUser/.ohos-tools/hdcp4` (or set
  `OHOS_HDCP4`).

## Setup

```sh
cd <sdk-ohos checkout>
sh eng/ohos-install/setup-device-runner.sh
```

The script connects to `127.0.0.1:<port>`, runs `shell echo hdc-ok`, reads the
UDID, and prints the `gh secret set OHOS_UDID` command.

The workflow uses `eng/ohos-install/hdc-wireless.sh` as `HDC`; the helper
reads the port dynamically. If the target becomes `Unauthorized`, follow
"hdc authorization recovery" below instead of reusing the old key.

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

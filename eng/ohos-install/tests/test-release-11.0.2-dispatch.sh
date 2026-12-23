#!/bin/sh
# Offline contract test for release-11.0.2.sh dispatch payload defaults.
set -eu

W="$(cd "$(dirname "$0")/../../.." && pwd)"
SCRIPT="$W/eng/ohos-install/release-11.0.2.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/release-11.0.2-dispatch.XXXXXX")"
trap 'rm -rf "$TMP"' 0

sh "$SCRIPT" --validation --print-dispatch > "$TMP/validation.json"
sh "$SCRIPT" --print-dispatch > "$TMP/release.json"
WORKFLOW_REF=release/ohos-11.0.102 SDK_REF=prep/11.0.102 \
    sh "$SCRIPT" --validation --print-dispatch > "$TMP/override.json"

python3 - "$TMP/validation.json" "$TMP/release.json" "$TMP/override.json" <<'PY'
import json, sys

validation = json.load(open(sys.argv[1]))
release = json.load(open(sys.argv[2]))
override = json.load(open(sys.argv[3]))

def check(cond, msg):
    if not cond:
        raise SystemExit(f"FAIL: {msg}")

def common(payload, label):
    inputs = payload.get("inputs", {})
    check(inputs.get("runtime_ref") == "release/ohos-11.0.2",
          f"{label}: runtime_ref={inputs.get('runtime_ref')!r}")
    check(inputs.get("aspnetcore_ref") == "release/ohos-11.0.2",
          f"{label}: aspnetcore_ref={inputs.get('aspnetcore_ref')!r}")
    check(inputs.get("rid") == "openharmony-arm64",
          f"{label}: rid={inputs.get('rid')!r}")

common(validation, "validation")
check(validation.get("ref") == "prep/11.0.102",
      f"validation ref={validation.get('ref')!r}")
vi = validation["inputs"]
check(vi.get("sdk_ref") == "prep/11.0.102",
      f"validation sdk_ref={vi.get('sdk_ref')!r}")
check(vi.get("skip_sdk") is True, "validation skip_sdk is not true")
check(vi.get("upload_release") is False, "validation upload_release is not false")
check(vi.get("publish_aot_mirror") is False, "validation publish_aot_mirror is not false")
check("sdk_release_tag" not in vi, "validation unexpectedly carries sdk_release_tag")

common(release, "release")
check(release.get("ref") == "prep/11.0.102",
      f"release ref={release.get('ref')!r}")
ri = release["inputs"]
check(ri.get("sdk_ref") == "release/ohos-11.0.102",
      f"release sdk_ref={ri.get('sdk_ref')!r}")
check(ri.get("skip_sdk") is False, "release skip_sdk is not false")
check(ri.get("upload_release") is True, "release upload_release is not true")
check(ri.get("publish_aot_mirror") is True, "release publish_aot_mirror is not true")
check(ri.get("sdk_release_tag") == "v11.0.102-openharmony",
      f"release sdk_release_tag={ri.get('sdk_release_tag')!r}")

common(override, "override")
check(override.get("ref") == "release/ohos-11.0.102",
      f"override ref={override.get('ref')!r}")
oi = override["inputs"]
check(oi.get("sdk_ref") == "prep/11.0.102",
      f"override sdk_ref={oi.get('sdk_ref')!r}")
check(oi.get("skip_sdk") is True, "override skip_sdk is not true")
PY
echo "release-11.0.2 dispatch: OK"

#!/usr/bin/env python3
"""Stage and verify the OpenHarmony ICU host layout in an SDK redist.

The workload bundle carries the validated device ICU assets for each supported
OpenHarmony API band (the same assets the HAP targets stage into applications).
The SDK host also runs full globalization without an invariant default, so the
SDK tarball must carry both bands under <root>/icu/<release>/:

  OpenHarmony-v6.0.0.1-Release  ICU 72.1 (icudt72l.dat, API 11-22; supported 20-22)
  OpenHarmony-v6.1-Release      ICU 74.2 (icudt74l.dat, API 23+)

The assets are not duplicated in git. stage takes a pinned workload bundle
(tar.gz or directory) or an explicit asset directory, validates every manifest
entry (size, SHA-256, ELF class/machine for the shared libraries), writes the
layout directory and overlays the same files into the SDK shipping tarball.
verify checks the tarball or layout again after signing.

After the SDK tarball is code-signed, the ICU shared libraries gain a
.codesign section and no longer match the unsigned manifest history. The
refresh-signed command re-seals only the hashes/sizes of those signed ELF libs
in the tarball's icu/<release>/manifest.txt (the data file and version metadata
stay unchanged) after checking that the libs carry .codesign. Add a new release
to REQUIRED_RELEASES when extending the ICU bands; see
ohos-workload/docs/openharmony-api-icu-extension.md.

Usage:
  sdk-icu-layout.py stage  --bundle <bundle.tar.gz|dir> --layout <redist/dotnet> --tarball <sdk.tar.gz>
  sdk-icu-layout.py stage  --asset-dir <dir> --layout <redist/dotnet> --tarball <sdk.tar.gz>
  sdk-icu-layout.py verify --tarball <sdk.tar.gz> [--layout <redist/dotnet>]
  sdk-icu-layout.py refresh-signed --tarball <sdk.tar.gz>
"""
import argparse
import copy
import hashlib
import io
import os
import shutil
import stat
import struct
import sys
import tarfile
import tempfile
import zipfile

REQUIRED_RELEASES = {
    "OpenHarmony-v6.0.0.1-Release": ("72.1", "icudt72l.dat"),
    "OpenHarmony-v6.1-Release": ("74.2", "icudt74l.dat"),
}
EXPECTED_LIBS = ("libhmicuuc.z.so", "libhmicui18n.z.so")
ELF_CLASS_64 = 2
EM_AARCH64 = 183


class ValidationError(Exception):
    pass


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def normalize_member(name):
    while name.startswith("./"):
        name = name[2:]
    return name.replace("\\", "/")


def safe_rel_name(name):
    parts = name.split("/")
    return (
        len(parts) == 1
        and name not in ("", ".", "..")
        and "\\" not in name
        and not name.startswith("/")
    )


def validate_elf(name, data):
    if len(data) < 20 or data[:4] != b"\x7fELF":
        raise ValidationError("%s: not an ELF file" % name)
    if data[4] != ELF_CLASS_64 or data[5] != 1:
        raise ValidationError(
            "%s: expected little-endian ELF64, got class=%d data=%d"
            % (name, data[4], data[5])
        )
    machine = struct.unpack_from("<H", data, 18)[0]
    if machine != EM_AARCH64:
        raise ValidationError(
            "%s: ELF machine %d != AArch64 (%d)" % (name, machine, EM_AARCH64)
        )


def parse_manifest(text, release, relative_prefix=""):
    """Validate a workload ICU manifest and return {name: bytes} requirements."""
    version = None
    release_row = None
    data_name = None
    entries = {}
    for line_number, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("|")
        if parts[0] == "info":
            if len(parts) != 4 or not all(parts[1:]):
                raise ValidationError(
                    "%smanifest line %d: invalid info row" % (relative_prefix, line_number)
                )
            version, release_row, data_name = parts[1:]
            continue
        if parts[0] not in ("lib", "data"):
            raise ValidationError(
                "%smanifest line %d: unknown row kind %r"
                % (relative_prefix, line_number, parts[0])
            )
        if len(parts) != 6 or not safe_rel_name(parts[1]):
            raise ValidationError(
                "%smanifest line %d: invalid asset row %r"
                % (relative_prefix, line_number, line)
            )
        name = parts[1]
        digest, size_text, class_text, machine_text = parts[2:]
        if len(digest) != 64 or any(c not in "0123456789abcdefABCDEF" for c in digest):
            raise ValidationError(
                "%smanifest line %d: invalid sha256 for %s"
                % (relative_prefix, line_number, name)
            )
        try:
            size = int(size_text)
            elf_class = int(class_text)
            machine = int(machine_text)
        except ValueError:
            raise ValidationError(
                "%smanifest line %d: invalid size/ELF metadata for %s"
                % (relative_prefix, line_number, name)
            )
        if size < 0:
            raise ValidationError(
                "%smanifest line %d: negative size for %s"
                % (relative_prefix, line_number, name)
            )
        if name in entries:
            raise ValidationError(
                "%smanifest line %d: duplicate asset %s"
                % (relative_prefix, line_number, name)
            )
        entries[name] = {
            "kind": parts[0],
            "sha256": digest.lower(),
            "size": size,
            "class": elf_class,
            "machine": machine,
        }

    if not version or not release_row or not data_name:
        raise ValidationError("%smanifest is missing its info row" % relative_prefix)
    if release_row != release:
        raise ValidationError(
            "%smanifest release %r does not match directory %r"
            % (relative_prefix, release_row, release)
        )
    if release not in REQUIRED_RELEASES:
        raise ValidationError("%sunsupported ICU release %r" % (relative_prefix, release))
    want_version, want_data = REQUIRED_RELEASES[release]
    if version != want_version or data_name != want_data:
        raise ValidationError(
            "%smanifest expects version/data %s/%s for %s, got %s/%s"
            % (relative_prefix, want_version, want_data, release, version, data_name)
        )
    if data_name not in entries or entries[data_name]["kind"] != "data":
        raise ValidationError(
            "%smanifest has no data row for %s" % (relative_prefix, data_name)
        )
    for lib in EXPECTED_LIBS:
        entry = entries.get(lib)
        if not entry or entry["kind"] != "lib":
            raise ValidationError("%smanifest has no lib row for %s" % (relative_prefix, lib))
        if entry["class"] != ELF_CLASS_64 or entry["machine"] != EM_AARCH64:
            raise ValidationError(
                "%smanifest %s expects class=%d machine=%d; OpenHarmony ARM64 requires %d/%d"
                % (relative_prefix, lib, entry["class"], entry["machine"],
                   ELF_CLASS_64, EM_AARCH64)
            )
    if set(entries) != set(EXPECTED_LIBS) | {data_name}:
        raise ValidationError(
            "%smanifest lists unexpected asset set: %s"
            % (relative_prefix, ", ".join(sorted(entries)))
        )
    return entries


def validate_release_dir(files, release):
    """files maps file name -> bytes for one release directory."""
    manifest_name = "manifest.txt"
    if manifest_name not in files:
        raise ValidationError("missing %s/manifest.txt" % release)
    try:
        manifest_text = files[manifest_name].decode("utf-8")
    except UnicodeDecodeError:
        raise ValidationError("%s/manifest.txt is not UTF-8" % release)
    entries = parse_manifest(manifest_text, release, "%s/" % release)
    for name, entry in entries.items():
        if name not in files:
            raise ValidationError("%s: missing asset %s" % (release, name))
        data = files[name]
        if len(data) != entry["size"]:
            raise ValidationError(
                "%s/%s: size mismatch (expected %d, got %d)"
                % (release, name, entry["size"], len(data))
            )
        digest = sha256_bytes(data)
        if digest != entry["sha256"]:
            raise ValidationError(
                "%s/%s: sha256 mismatch (expected %s, got %s)"
                % (release, name, entry["sha256"], digest)
            )
        if entry["kind"] == "lib":
            validate_elf("%s/%s" % (release, name), data)
    extra = set(files) - set(entries) - {manifest_name}
    if extra:
        raise ValidationError(
            "%s: unexpected files in ICU release: %s" % (release, ", ".join(sorted(extra)))
        )


def load_assets_from_dir(asset_dir):
    assets = {}
    for release in REQUIRED_RELEASES:
        release_dir = os.path.join(asset_dir, release)
        if not os.path.isdir(release_dir):
            raise ValidationError("missing ICU release directory: %s" % release_dir)
        files = {}
        for name in os.listdir(release_dir):
            path = os.path.join(release_dir, name)
            if os.path.isfile(path):
                with open(path, "rb") as f:
                    files[name] = f.read()
        validate_release_dir(files, release)
        assets[release] = files
    return assets


def extract_bundle_to_dir(bundle, temp_root):
    low = bundle.lower()
    if os.path.isdir(bundle):
        return bundle
    if not os.path.isfile(bundle):
        raise ValidationError("workload bundle not found: %s" % bundle)
    try:
        with tarfile.open(bundle, "r:*") as tin:
            for member in tin.getmembers():
                name = normalize_member(member.name)
                if name.startswith("/") or ".." in name.split("/"):
                    raise ValidationError("unsafe member in workload bundle: %s" % member.name)
            tin.extractall(temp_root, filter="fully_trusted")
    except (tarfile.TarError, OSError) as exc:
        raise ValidationError("cannot extract workload bundle %s: %s" % (bundle, exc))
    return temp_root


def find_icu_source(bundle_dir, sdk_pack_version):
    direct = os.path.join(bundle_dir, "icu")
    if os.path.isdir(direct):
        return direct

    feed = os.path.join(bundle_dir, "feed")
    if not os.path.isdir(feed):
        for root, dirs, _ in os.walk(bundle_dir):
            if "feed" in dirs:
                feed = os.path.join(root, "feed")
                break
    if not os.path.isdir(feed):
        raise ValidationError(
            "workload bundle has neither icu/ nor feed/Microsoft.OpenHarmony.Sdk.*.nupkg"
        )

    candidates = []
    for name in sorted(os.listdir(feed)):
        if not (name.startswith("Microsoft.OpenHarmony.Sdk.") and name.endswith(".nupkg")):
            continue
        if sdk_pack_version:
            expected = "Microsoft.OpenHarmony.Sdk.%s.nupkg" % sdk_pack_version
            if name != expected:
                continue
        candidates.append(os.path.join(feed, name))
    if not candidates:
        raise ValidationError(
            "no Microsoft.OpenHarmony.Sdk%s nupkg in %s"
            % ((" " + sdk_pack_version) if sdk_pack_version else "", feed)
        )
    if len(candidates) > 1:
        raise ValidationError(
            "multiple Microsoft.OpenHarmony.Sdk nupkgs in bundle; pass --sdk-pack-version"
        )

    out_dir = os.path.join(os.path.dirname(candidates[0]), ".sdk-icu-extract")
    if os.path.isdir(out_dir):
        shutil.rmtree(out_dir)
    os.makedirs(out_dir)
    with zipfile.ZipFile(candidates[0]) as z:
        names = z.namelist()
        if not any(n.startswith("icu/") for n in names):
            raise ValidationError("%s carries no icu/ assets" % candidates[0])
        for info in z.infolist():
            name = normalize_member(info.filename)
            if not name.startswith("icu/"):
                continue
            parts = name.split("/")
            if name.startswith("/") or ".." in parts:
                raise ValidationError("unsafe path in %s: %s" % (candidates[0], info.filename))
            if info.is_dir():
                os.makedirs(os.path.join(out_dir, *parts), exist_ok=True)
                continue
            target = os.path.join(out_dir, *parts)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with z.open(info) as src, open(target, "wb") as dst:
                shutil.copyfileobj(src, dst)
    return os.path.join(out_dir, "icu")


def load_assets_from_bundle(bundle, sdk_pack_version):
    temp_root = tempfile.mkdtemp(prefix="sdk-icu-bundle-")
    try:
        bundle_dir = extract_bundle_to_dir(bundle, temp_root)
        icu_dir = find_icu_source(bundle_dir, sdk_pack_version)
        return load_assets_from_dir(icu_dir)
    finally:
        shutil.rmtree(temp_root, ignore_errors=True)


def write_assets_to_layout(assets, layout):
    icu_root = os.path.join(layout, "icu")
    if os.path.isdir(icu_root):
        shutil.rmtree(icu_root)
    for release, files in assets.items():
        dest = os.path.join(icu_root, release)
        os.makedirs(dest, exist_ok=True)
        for name, data in files.items():
            path = os.path.join(dest, name)
            with open(path, "wb") as f:
                f.write(data)
            os.chmod(path, 0o644)
    return icu_root


def overlay_assets_into_tarball(assets, tarball):
    tarball_dir = os.path.dirname(os.path.abspath(tarball))
    fd, new_tar = tempfile.mkstemp(prefix=".sdk-icu-", suffix=".tar.gz", dir=tarball_dir)
    os.close(fd)
    try:
        with tarfile.open(tarball, "r:gz") as src, tarfile.open(new_tar, "w:gz") as dst:
            for member in src:
                name = normalize_member(member.name)
                if name == "icu" or name.startswith("icu/"):
                    continue
                if member.isfile():
                    data = src.extractfile(member).read()
                    dst.addfile(member, io.BytesIO(data))
                else:
                    dst.addfile(member)
            for release in sorted(assets):
                for name in sorted(assets[release]):
                    data = assets[release][name]
                    info = tarfile.TarInfo("icu/%s/%s" % (release, name))
                    info.size = len(data)
                    info.mode = 0o644
                    info.mtime = 0
                    info.uid = 0
                    info.gid = 0
                    info.uname = "root"
                    info.gname = "root"
                    dst.addfile(info, io.BytesIO(data))
        st = os.stat(tarball)
        shutil.move(new_tar, tarball)
        os.chmod(tarball, stat.S_IMODE(st.st_mode))
    finally:
        if os.path.exists(new_tar):
            os.unlink(new_tar)


def load_assets_from_tarball(tarball):
    assets = {}
    with tarfile.open(tarball, "r:gz") as tar:
        for member in tar.getmembers():
            name = normalize_member(member.name)
            parts = name.split("/")
            if len(parts) == 3 and parts[0] == "icu" and member.isfile():
                release, asset = parts[1], parts[2]
                assets.setdefault(release, {})[asset] = tar.extractfile(member).read()
            elif len(parts) >= 3 and parts[0] == "icu" and member.isfile():
                raise ValidationError("unexpected nested ICU member: %s" % member.name)
    for release in REQUIRED_RELEASES:
        if release not in assets:
            raise ValidationError("SDK tarball is missing icu/%s" % release)
        validate_release_dir(assets[release], release)
    extra = set(assets) - set(REQUIRED_RELEASES)
    if extra:
        raise ValidationError(
            "SDK tarball carries unexpected ICU releases: %s" % ", ".join(sorted(extra))
        )
    return assets


def cmd_stage(args):
    if args.bundle and args.asset_dir:
        raise ValidationError("use either --bundle or --asset-dir, not both")
    if args.asset_dir:
        assets = load_assets_from_dir(args.asset_dir)
        source = args.asset_dir
    elif args.bundle:
        assets = load_assets_from_bundle(args.bundle, args.sdk_pack_version)
        source = args.bundle
    else:
        raise ValidationError("stage requires --bundle or --asset-dir")
    if args.layout:
        write_assets_to_layout(assets, args.layout)
    if args.tarball:
        overlay_assets_into_tarball(assets, args.tarball)
    total = sum(len(data) for files in assets.values() for data in files.values())
    print(
        "sdk-icu-layout: staged %d release(s), %d files, %d bytes from %s"
        % (len(assets), sum(len(f) for f in assets.values()), total, source)
    )
    return 0


def tarinfo_for_data(member, data):
    info = copy.copy(member)
    info.size = len(data)
    return info


def refresh_signed_manifest(tarball):
    """Update lib hashes/sizes in icu/<release>/manifest.txt after ELF signing."""
    with tarfile.open(tarball, "r:gz") as tar:
        members = tar.getmembers()
        icu = {}
        manifests = {}
        for member in members:
            name = normalize_member(member.name)
            parts = name.split("/")
            if len(parts) == 3 and parts[0] == "icu" and member.isfile():
                data = tar.extractfile(member).read()
                if parts[2] == "manifest.txt":
                    manifests[parts[1]] = data
                else:
                    icu.setdefault(parts[1], {})[parts[2]] = data
    updated = {}
    for release in REQUIRED_RELEASES:
        if release not in icu or release not in manifests:
            raise ValidationError("SDK tarball is missing icu/%s files" % release)
        files = icu[release]
        try:
            manifest_text = manifests[release].decode("utf-8")
        except UnicodeDecodeError:
            raise ValidationError("%s/manifest.txt is not UTF-8" % release)
        entries = parse_manifest(manifest_text, release, "%s/" % release)
        if set(files) != set(entries):
            raise ValidationError("%s: ICU file set does not match manifest" % release)
        for lib in EXPECTED_LIBS:
            data = files[lib]
            if b".codesign\x00" not in data:
                raise ValidationError(
                    "%s/%s: signed ELF asset lacks a .codesign section" % (release, lib)
                )
        lines = []
        for raw in manifest_text.splitlines():
            line = raw.strip()
            if not line or line.startswith("#"):
                lines.append(raw)
                continue
            parts = line.split("|")
            if parts[0] == "lib":
                name = parts[1]
                data = files[name]
                parts[2] = sha256_bytes(data)
                parts[3] = str(len(data))
                lines.append("|".join(parts))
            else:
                lines.append(raw)
        refreshed = ("\n".join(lines) + "\n").encode("utf-8")
        new_files = dict(files)
        new_files["manifest.txt"] = refreshed
        validate_release_dir(new_files, release)
        updated[release] = refreshed
    tmp_fd, new_tar = tempfile.mkstemp(
        prefix=".sdk-icu-resign-", suffix=".tar.gz", dir=os.path.dirname(os.path.abspath(tarball))
    )
    os.close(tmp_fd)
    try:
        with tarfile.open(tarball, "r:gz") as src, tarfile.open(new_tar, "w:gz") as dst:
            for member in src:
                name = normalize_member(member.name)
                parts = name.split("/")
                if len(parts) == 3 and parts[0] == "icu" and parts[2] == "manifest.txt" and member.isfile():
                    data = updated[parts[1]]
                    dst.addfile(tarinfo_for_data(member, data), io.BytesIO(data))
                elif member.isfile():
                    dst.addfile(member, io.BytesIO(src.extractfile(member).read()))
                else:
                    dst.addfile(member)
        st = os.stat(tarball)
        shutil.move(new_tar, tarball)
        os.chmod(tarball, stat.S_IMODE(st.st_mode))
    finally:
        if os.path.exists(new_tar):
            os.unlink(new_tar)


def cmd_refresh_signed(args):
    refresh_signed_manifest(args.tarball)
    print("sdk-icu-layout: refreshed signed ICU manifest in %s" % args.tarball)
    return 0


def cmd_verify(args):
    if args.tarball:
        load_assets_from_tarball(args.tarball)
        print("sdk-icu-layout: ICU assets OK in %s" % args.tarball)
    if args.layout:
        load_assets_from_dir(os.path.join(args.layout, "icu"))
        print("sdk-icu-layout: ICU assets OK in %s/icu" % args.layout)
    if not args.tarball and not args.layout:
        raise ValidationError("verify requires --tarball or --layout")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    stage = sub.add_parser("stage", help="validate and stage ICU assets")
    stage.add_argument("--bundle", help="pinned workload bundle (.tar.gz or directory)")
    stage.add_argument("--asset-dir", help="directory containing <release>/{manifest.txt,...}")
    stage.add_argument("--sdk-pack-version", default="",
                       help="select Microsoft.OpenHarmony.Sdk.<version>.nupkg from the bundle feed")
    stage.add_argument("--layout", help="SDK redist layout root (artifacts/bin/redist/<cfg>/dotnet)")
    stage.add_argument("--tarball", help="SDK shipping tarball (.tar.gz)")
    stage.set_defaults(func=cmd_stage)

    verify = sub.add_parser("verify", help="verify ICU assets in an SDK tarball/layout")
    verify.add_argument("--tarball", help="SDK shipping tarball (.tar.gz)")
    verify.add_argument("--layout", help="SDK redist layout root")
    verify.set_defaults(func=cmd_verify)

    refresh = sub.add_parser("refresh-signed",
                             help="refresh ICU manifest hashes after signing ICU libs in a tarball")
    refresh.add_argument("--tarball", help="SDK shipping tarball (.tar.gz)")
    refresh.set_defaults(func=cmd_refresh_signed)

    args = parser.parse_args()
    try:
        return args.func(args)
    except ValidationError as exc:
        print("ERROR: %s" % exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())

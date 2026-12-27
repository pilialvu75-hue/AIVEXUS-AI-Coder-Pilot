#!/usr/bin/env python3
"""Unsigned Android release qualification only. No signing or installation."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import zipfile

APPLICATION_ID = "dev.aivexus.aivexus_ai_coder"
LABEL = "AIVEXUS AI Coder"
ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")
MAX_APK_BYTES = 256 * 1024 * 1024
# Keep the independent ZIP expansion budget unchanged.
MAX_EXPANDED_APK_BYTES = 1024 * 1024 * 1024
MAX_BUILD = 2_100_000_000
SHA = re.compile(r"[a-f0-9]{64}")
COMMIT = re.compile(r"[a-f0-9]{40}")
VERSION = re.compile(r"(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,3})\.(0|[1-9][0-9]{0,3})(?:-beta\.([1-9][0-9]{0,3}))?\+([1-9][0-9]{0,9})")


def require(ok: bool, message: str) -> None:
    if not ok:
        raise ValueError(message)


def parse_version(value: str) -> tuple[tuple[int, int, int, int, int], int]:
    m = VERSION.fullmatch(value)
    require(m is not None, "Expected MAJOR.MINOR.PATCH[-beta.N]+BUILD")
    assert m is not None
    major, minor, patch = map(int, m.groups()[:3])
    beta = m.group(4)
    build = int(m.group(5))
    require(build <= MAX_BUILD, "Android versionCode too large")
    return (major, minor, patch, int(beta is None), int(beta or "0")), build


def version_from_pubspec(root: Path) -> str:
    lines = re.findall(r"^version:\s+([^\s#]+)\s*$",
                       (root / "pubspec.yaml").read_text(encoding="utf-8"), re.M)
    require(len(lines) == 1, "Expected one app version in pubspec")
    parse_version(lines[0])
    return lines[0]


def version_gate(candidate: str, prior: str | None) -> str:
    semantic, build = parse_version(candidate)
    if prior is None:
        # There is no verified prior signed release in this qualification.
        # This is NOT approval to perform initial signing.
        return "initial_owner_signing_approval_required"
    prior_semantic, prior_build = parse_version(prior)
    require(semantic >= prior_semantic, "Semantic downgrade rejected")
    require(build > prior_build, "Build must strictly advance")
    return "monotonic_metadata_verified"


def prepare_unsigned_release(root: Path) -> str:
    version = version_from_pubspec(root)
    gradle = root / "android/app/build.gradle.kts"
    source = gradle.read_text(encoding="utf-8")
    for field in ("namespace", "applicationId"):
        require(len(re.findall(rf'^\s*{field}\s*=\s*"{re.escape(APPLICATION_ID)}"\s*$', source, re.M)) == 1,
                f"Unexpected Android {field}")
    require(not re.search(r"\b(applicationIdSuffix|productFlavors)\b", source),
            "Unexpected Android identity/flavor override")
    require("versionCode = flutter.versionCode" in source and
            "versionName = flutter.versionName" in source, "Version mapping changed")
    # The pinned Flutter template defaults release to a DEBUG key. We must
    # never let that template default masquerade as an unsigned release.
    debug = re.compile(r'^(?P<indent>[ \t]*)signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)[ \t]*$', re.M)
    found = list(debug.finditer(source))
    require(len(found) == 1 and len(re.findall(r"\bsigningConfig\s*=", source)) == 1,
            "Unexpected signing configuration; refusing automatic edit")
    require(re.search(r"\bbuildTypes\s*\{\s*release\s*\{", source[:found[0].start()]) is not None,
            "Debug signing default is not in expected release template")
    replacement = found[0]["indent"] + "signingConfig = null\n" + found[0]["indent"] + "isDebuggable = false"
    updated = debug.sub(lambda _: replacement, source)
    require(debug.search(updated) is None and
            len(re.findall(r"\bsigningConfig\s*=\s*null\b", updated)) == 1,
            "Unable to isolate unsigned release")
    gradle.write_text(updated, encoding="utf-8")
    return version


def apk_bytes(path: Path) -> tuple[int, str]:
    require(path.is_file() and not path.is_symlink(), "APK must be a regular file")
    size = path.stat().st_size
    require(0 < size <= MAX_APK_BYTES, "APK size outside qualification budget")
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    require(path.stat().st_size == size, "APK size changed during hashing")
    return size, digest.hexdigest()


def check_no_apk_signing_block(path: Path, size: int) -> None:
    """Inspect ZIP central-directory boundary for Android v2/v3 signing block."""
    with path.open("rb") as stream:
        tail_size = min(size, 65_557)
        stream.seek(size - tail_size)
        tail = stream.read()
        position = tail.rfind(b"PK\x05\x06")
        require(position >= 0 and len(tail) - position >= 22, "ZIP EOCD missing")
        _, disk, cd_disk, count_disk, count, cd_size, cd_offset, comment_len = struct.unpack_from(
            "<4s4H2LH", tail, position)
        require(position + 22 + comment_len == len(tail)
                and disk == cd_disk == 0 and count == count_disk
                and count != 0xffff and cd_offset != 0xffffffff,
                "Unexpected split/ZIP64 or malformed ZIP")
        require(cd_offset + cd_size == size - tail_size + position,
                "Unexpected central directory layout")
        if cd_offset >= 16:
            stream.seek(cd_offset - 16)
            require(stream.read(16) != b"APK Sig Block 42",
                    "APK v2/v3 signing block present")


def verify_unsigned_archive(path: Path) -> tuple[int, str]:
    size, digest = apk_bytes(path)
    require(not Path(str(path) + ".idsig").exists(), "APK v4 signature sidecar present")
    check_no_apk_signing_block(path, size)
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        names = {e.filename for e in entries}
        require(len(names) == len(entries), "Duplicate APK archive entry")
        require(sum(e.file_size for e in entries) <= MAX_EXPANDED_APK_BYTES,
                "APK expanded size outside qualification budget")
        for entry in entries:
            name = entry.filename
            require(not (name.startswith(("/", "\\")) or ".." in name.split("/") or "\\" in name),
                    "Unexpected APK archive member path")
            if name.upper().startswith("META-INF/"):
                leaf = name.upper().split("/")[-1]
                require(not leaf.endswith((".SF", ".RSA", ".DSA", ".EC"))
                        and not leaf.startswith("SIG-")
                        and leaf != "MANIFEST.MF",
                        "APK v1 signature metadata present")
        require("AndroidManifest.xml" in names and "classes.dex" in names,
                "Not a complete Android application archive")
        observed = {name.split("/")[1] for name in names
                    if re.fullmatch(r"lib/[^/]+/[^/]+\.so", name)}
        require(observed == set(ABIS), "Unexpected native APK ABI set")
        for abi in ABIS:
            require({f"lib/{abi}/libapp.so", f"lib/{abi}/libflutter.so"} <= names,
                    "Missing release native library")
        require(archive.testzip() is None, "APK ZIP CRC failure")
    return size, digest


def verify_badging(badging: str, version: str) -> dict[str, int | str]:
    _, build = parse_version(version)
    expected_name = version.split("+", 1)[0]
    package = re.search(r"^package: name='([^']+)' versionCode='([^']+)' versionName='([^']+)'", badging, re.M)
    require(package is not None, "Android package metadata unavailable")
    assert package is not None
    require(package.groups() == (APPLICATION_ID, str(build), expected_name),
            "Android package identity or version mismatch")
    require(re.search(r"^application-debuggable(?:\s|$)", badging, re.M) is None,
            "Debuggable Android package rejected")
    label = re.search(r"^application-label:'([^']+)'", badging, re.M)
    require(label is not None and label[1] == LABEL, "Android application label mismatch")
    native = re.search(r"^native-code:\s*(.*)$", badging, re.M)
    require(native is not None and set(re.findall(r"'([^']+)'", native[1])) == set(ABIS),
            "Android badging ABI mismatch")
    sdk = re.search(r"^sdkVersion:'(\d+)'$", badging, re.M)
    target = re.search(r"^targetSdkVersion:'(\d+)'$", badging, re.M)
    require(sdk is not None and target is not None, "Android SDK levels unavailable")
    assert sdk is not None and target is not None
    require(0 < int(sdk[1]) <= int(target[1]), "Android SDK levels invalid")
    return {"version_name": expected_name, "version_code": build,
            "min_sdk": int(sdk[1]), "target_sdk": int(target[1])}


def verify_apksigner_negative(returncode: int, output: str) -> None:
    text = output.lower()
    require(returncode != 0 and "does not verify" in text
            and any(marker in text for marker in (
                "missing meta-inf/manifest.mf", "no signatures",
                "no apk signature scheme", "not signed")),
            "Unsigned status not independently demonstrated")


def sdk_tool_commands(sdk: Path, *, windows: bool, java: str | None = None) -> tuple[list[str], list[str]]:
    """Construct argv for the official Android SDK tools, never a command shell."""
    def version_num(path: Path) -> tuple[int, ...]:
        return tuple(map(int, path.name.split(".")))
    directories = [p for p in (sdk / "build-tools").glob("*")
                   if re.fullmatch(r"\d+(?:\.\d+)+", p.name)]
    for p in sorted(directories, key=version_num, reverse=True):
        if windows:
            aapt, jar = p / "aapt.exe", p / "lib" / "apksigner.jar"
            # apksigner.bat is an SDK wrapper for java -jar. Use the same jar
            # directly so Windows cmd.exe cannot interpret APK path characters.
            if aapt.is_file() and jar.is_file() and java:
                return [str(aapt)], [java, "-jar", str(jar)]
        else:
            aapt, apksigner = p / "aapt", p / "apksigner"
            if aapt.is_file() and apksigner.is_file():
                return [str(aapt)], [str(apksigner)]
    raise ValueError("Android SDK build tools unavailable")


def tool_commands() -> tuple[list[str], list[str]]:
    sdk_string = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    require(bool(sdk_string), "Android SDK is not configured")
    assert sdk_string is not None
    windows = os.name == "nt"
    java = shutil.which("java") if windows else None
    if windows:
        require(java is not None and Path(java).is_absolute()
                and Path(java).suffix.lower() == ".exe", "Java executable unavailable")
    return sdk_tool_commands(Path(sdk_string).resolve(), windows=windows, java=java)

def qualify(root: Path, apk: Path, source_commit: str, prior: str | None) -> dict:
    version = version_from_pubspec(root)
    require(COMMIT.fullmatch(source_commit) is not None, "Invalid source commit")
    gate = version_gate(version, prior)
    size, digest = verify_unsigned_archive(apk)
    aapt, apksigner = tool_commands()
    badge = subprocess.run(aapt + ["dump", "badging", str(apk)],
                           capture_output=True, text=True, timeout=60, check=True)
    metadata = verify_badging(badge.stdout, version)
    signer = subprocess.run(apksigner + ["verify", "--verbose", "--print-certs", str(apk)],
                            capture_output=True, text=True, timeout=60, check=False)
    verify_apksigner_negative(signer.returncode, signer.stdout + "\n" + signer.stderr)
    require(apk_bytes(apk) == (size, digest), "APK changed after tool verification")
    return {
        "schema": "aivexus-ai-coder.android-unsigned.v1",
        "source_commit": source_commit, "application_id": APPLICATION_ID,
        "version": version, **metadata, "abis": list(ABIS),
        "size_bytes": size, "sha256": digest,
        "signing": "unsigned_verified", "debuggable": False,
        "signed_release": False, "installable": False,
        "version_gate": gate, "prior_version": prior,
        "signer_authorization": "not_configured",
    }


def verify_signer_input(apk: Path, receipt: dict, *, expected_commit: str,
                        expected_version: str, verified_prior: str | None) -> None:
    """Match byte-identical unsigned input to an independently trusted receipt.

    This never approves signing, verifies owner identity, or accesses a key.
    A future approved signer must additionally re-run tool identity checks,
    independently authorize the permanent certificate, and verify signed output.
    """
    require(COMMIT.fullmatch(expected_commit) is not None, "Invalid expected commit")
    _, build = parse_version(expected_version)
    expected_name = expected_version.split("+", 1)[0]
    expected_gate = version_gate(expected_version, verified_prior)
    require(set(receipt) == {'schema', 'source_commit', 'application_id', 'version',
            'version_name', 'version_code', 'min_sdk', 'target_sdk', 'abis', 'size_bytes',
            'sha256', 'signing', 'debuggable', 'signed_release', 'installable',
            'version_gate', 'prior_version', 'signer_authorization'}
            and receipt.get("schema") == "aivexus-ai-coder.android-unsigned.v1"
            and receipt.get("source_commit") == expected_commit
            and receipt.get("application_id") == APPLICATION_ID
            and receipt.get("version") == expected_version
            and receipt.get("version_name") == expected_name
            and receipt.get("version_code") == build
            and type(receipt.get("min_sdk")) is int
            and type(receipt.get("target_sdk")) is int
            and 0 < receipt["min_sdk"] <= receipt["target_sdk"]
            and receipt.get("abis") == list(ABIS)
            and receipt.get("signing") == "unsigned_verified"
            and receipt.get("debuggable") is False
            and receipt.get("signed_release") is False
            and receipt.get("installable") is False
            and receipt.get("prior_version") == verified_prior
            and receipt.get("version_gate") == expected_gate
            and receipt.get("signer_authorization") == "not_configured",
            "Unsigned qualification receipt does not match expected input")
    digest = receipt.get("sha256")
    require(isinstance(digest, str) and SHA.fullmatch(digest) is not None
            and verify_unsigned_archive(apk) == (receipt.get("size_bytes"), digest),
            "Unsigned input bytes differ from qualification receipt")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    prepare = sub.add_parser("prepare")
    prepare.add_argument("root", type=Path)
    verify = sub.add_parser("qualify")
    verify.add_argument("root", type=Path)
    verify.add_argument("apk", type=Path)
    verify.add_argument("--source-commit", required=True)
    verify.add_argument("--prior-version")
    verify.add_argument("--receipt", required=True, type=Path)
    args = parser.parse_args()
    if args.command == "prepare":
        print("Unsigned release template prepared:", prepare_unsigned_release(args.root))
    else:
        receipt = qualify(args.root, args.apk, args.source_commit, args.prior_version)
        # Match the exact input again before creating the non-signing receipt.
        verify_signer_input(args.apk, receipt, expected_commit=args.source_commit,
                            expected_version=receipt["version"], verified_prior=args.prior_version)
        args.receipt.write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n",
                                encoding="utf-8")
        print(json.dumps(receipt, sort_keys=True))


if __name__ == "__main__":
    main()

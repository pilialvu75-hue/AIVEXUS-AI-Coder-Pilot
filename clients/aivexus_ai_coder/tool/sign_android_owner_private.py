#!/usr/bin/env python3
"""Interactive owner-private Android signing. Never execute in CI."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

from qualify_android_unsigned import (
    ABIS, APPLICATION_ID, COMMIT, SHA, MAX_APK_BYTES, MAX_EXPANDED_APK_BYTES, apk_bytes, parse_version,
    require, verify_badging, verify_signer_input, verify_apksigner_negative,
    version_from_pubspec, version_gate,
)

SIGNED_SCHEMA = "aivexus-ai-coder.android-signed-local.v1"
ALIAS = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}")
# Build Tools 37 emits "V3.0 Signer:"; older SDKs enumerate "Signer #1".
# Do not match public-key fingerprints or SDK-range/rotation signers.
SIGNER = re.compile(r"^(?:Signer #1|V3\.0 Signer:) certificate SHA-256 digest:\s*([a-f0-9]{64})$", re.I)


def unique_pairs(items):
    result = {}
    for key, value in items:
        require(key not in result, "Duplicate receipt key")
        result[key] = value
    return result


def read_receipt(path: Path, expected_digest: str) -> dict:
    require(SHA.fullmatch(expected_digest) is not None, "Invalid expected receipt hash")
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 16_384,
            "Receipt must be a bounded regular file")
    raw = path.read_bytes()
    require(hashlib.sha256(raw).hexdigest() == expected_digest,
            "Receipt bytes do not match independently approved hash")
    value = json.loads(raw, object_pairs_hook=unique_pairs)
    require(isinstance(value, dict), "Receipt must be a JSON object")
    return value


def prior_version(prior: dict, expected_certificate: str, candidate: str) -> str:
    require(prior.get("schema") == SIGNED_SCHEMA
            and prior.get("application_id") == APPLICATION_ID
            and prior.get("certificate_sha256") == expected_certificate
            and prior.get("signing") == "signed_verified_local"
            and prior.get("distribution_authorized") is False
            and prior.get("version") is not None
            and isinstance(prior.get("sha256"), str)
            and SHA.fullmatch(prior["sha256"]) is not None,
            "Prior receipt identity or permanent certificate differs")
    v = prior["version"]
    require(isinstance(v, str), "Prior version invalid")
    _, build = parse_version(v)
    require(prior.get("version_name") == v.split("+", 1)[0]
            and prior.get("version_code") == build, "Prior version metadata inconsistent")
    version_gate(candidate, v)
    return v


def signer_fingerprint(text: str) -> str:
    lines = text.splitlines()
    counts = [line for line in lines if line.lower().startswith("number of signers:")]
    cert_lines = [line for line in lines if "signer" in line.lower()
                  and "certificate sha-256 digest:" in line.lower()]
    require(len(counts) == 1 and re.fullmatch(r"Number of signers:\s*1", counts[0]) is not None
            and len(cert_lines) == 1, "Expected exactly one verified APK signer")
    match = SIGNER.fullmatch(cert_lines[0])
    require(match is not None, "Unsupported SDK signer label")
    assert match is not None
    return match[1].lower()


def verify_signed_signer(returncode: int, output: str, expected_certificate: str) -> None:
    require(SHA.fullmatch(expected_certificate) is not None, "Invalid pinned certificate")
    require(returncode == 0, "Signed APK failed Android SDK signature verification")
    for scheme in ("v2", "v3"):
        require(re.search(rf"^Verified using {scheme} scheme .*:\s*true\s*$",
                          output, re.M | re.I) is not None,
                f"Signed APK missing verified {scheme} signature")
    # This first permanent-key path does not authorize rotation or a second
    # platform-specific signer, even when the SDK otherwise verifies the APK.
    require(re.search(r"^Verified using v3\.[12] scheme .*:\s*true\s*$",
                      output, re.M | re.I) is None,
            "Unexpected certificate rotation signature scheme")
    require(signer_fingerprint(output) == expected_certificate, "APK signer certificate changed")


def is_v1_signature(name: str) -> bool:
    upper = name.upper()
    if not upper.startswith("META-INF/"):
        return False
    parts = upper.split("/")
    if len(parts) != 2:
        return False
    leaf = parts[-1]
    return (leaf == "MANIFEST.MF" or leaf.startswith("SIG-")
            or leaf.endswith((".SF", ".RSA", ".DSA", ".EC")))


def payload_hashes(path: Path) -> dict[str, str]:
    require(path.is_file() and path.stat().st_size <= MAX_APK_BYTES, "Invalid APK size")
    result = {}
    with zipfile.ZipFile(path) as archive:
        items = archive.infolist()
        require(len({x.filename for x in items}) == len(items), "Duplicate APK archive entry")
        require(sum(x.file_size for x in items) <= MAX_EXPANDED_APK_BYTES,
                "APK expanded size outside validation budget")
        for item in items:
            if is_v1_signature(item.filename):
                continue
            digest = hashlib.sha256()
            with archive.open(item) as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            result[item.filename] = digest.hexdigest()
    return result


def verify_payload_equivalence(unsigned: Path, signed: Path) -> None:
    require(payload_hashes(unsigned) == payload_hashes(signed),
            "Signed APK changed non-signature payload bytes")


def sdk_commands() -> tuple[list[str], list[str], list[str]]:
    sdk_string = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    require(bool(sdk_string), "Owner Android SDK is not configured")
    sdk = Path(sdk_string).resolve()
    java = shutil.which("java")
    require(java is not None, "Java is not configured")
    suffix = ".exe" if os.name == "nt" else ""
    choices = [p for p in (sdk / "build-tools").glob("*")
               if re.fullmatch(r"\d+(?:\.\d+)+", p.name)]
    for p in sorted(choices, key=lambda x: tuple(map(int, x.name.split("."))), reverse=True):
        aapt, align, jar = p / ("aapt" + suffix), p / ("zipalign" + suffix), p / "lib/apksigner.jar"
        if all(x.is_file() for x in (aapt, align, jar)):
            return [str(aapt)], [str(align)], [java, "-jar", str(jar)]
    raise ValueError("Owner Android build tools unavailable")


def capture(command: list[str], timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)


def check_badging(aapt: list[str], apk: Path, receipt: dict) -> None:
    result = capture(aapt + ["dump", "badging", str(apk)])
    require(result.returncode == 0, "Android package metadata unavailable")
    metadata = verify_badging(result.stdout, receipt["version"])
    require(all(receipt[key] == value for key, value in metadata.items()),
            "Android metadata differs from approved input")


def check_alignment(align: list[str], apk: Path) -> None:
    result = capture(align + ["-c", "-P", "16", "4", str(apk)])
    require(result.returncode == 0,
            "APK alignment not verified; re-qualify aligned bytes before signing")


def certificate_digest(keystore: Path, alias: str) -> str:
    keytool = shutil.which("keytool")
    require(keytool is not None, "Owner keytool is not configured")
    # Default keytool password prompt stays on the owner's interactive
    # terminal; only the PUBLIC DER certificate bytes go into this process.
    result = subprocess.run([keytool, "-exportcert", "-keystore", str(keystore),
                             "-alias", alias], stdout=subprocess.PIPE,
                            timeout=300, check=False)
    require(result.returncode == 0 and 100 <= len(result.stdout) <= 65_536
            and result.stdout[:1] == b"\x30", "Public certificate unavailable")
    return hashlib.sha256(result.stdout).hexdigest()


def require_private_path(path: Path, source: Path, native: Path) -> None:
    require(not path.is_symlink(), "Symbolic-link signing paths rejected")
    resolved = path.resolve()
    require(not resolved.is_relative_to(source) and not resolved.is_relative_to(native),
            "Key, receipts and outputs must remain outside source/build trees")


def file_equal(first: Path, second: Path) -> bool:
    return (first.is_file() and second.is_file() and not first.is_symlink()
            and not second.is_symlink() and first.read_bytes() == second.read_bytes())


def source_tree_match(first: Path, second: Path) -> None:
    def listing(root: Path) -> dict[str, Path]:
        require(root.is_dir(), "Trusted Dart source directory unavailable")
        result = {}
        for file in root.rglob("*"):
            require(not file.is_symlink(), "Linked Dart source rejected")
            if file.is_file():
                result[file.relative_to(root).as_posix()] = file
        return result
    expected, observed = listing(first), listing(second)
    require(expected.keys() == observed.keys()
            and all(file_equal(file, observed[name]) for name, file in expected.items()),
            "Materialized Dart source differs from approved checkout")


def verify_materialization(source: Path, native: Path, expected_commit: str,
                           expected_version: str) -> None:
    git = shutil.which("git")
    require(git is not None, "Git is not configured")
    head = capture([git, "-C", str(source), "rev-parse", "HEAD"])
    status = capture([git, "-C", str(source), "status", "--porcelain", "--untracked-files=normal"])
    require(head.returncode == status.returncode == 0
            and head.stdout.strip() == expected_commit and not status.stdout.strip(),
            "Use the exact clean approved source checkout")
    app = source / "clients/aivexus_ai_coder"
    require(version_from_pubspec(app) == expected_version, "Approved source version mismatch")
    for path in ("pubspec.yaml", "pubspec.lock", "maintenance/pubspec.yaml"):
        require(file_equal(app / path, native / path), "Materialized dependency metadata differs")
    source_tree_match(app / "lib", native / "lib")
    source_tree_match(app / "maintenance/lib", native / "maintenance/lib")


def deliver_exclusive(source: Path, destination: Path) -> None:
    # Never overwrite existing owner files or copy before full verification.
    created = False
    try:
        with destination.open("xb") as out:
            created = True
            with source.open("rb") as stream:
                shutil.copyfileobj(stream, out)
            out.flush()
            os.fsync(out.fileno())
    except Exception:
        if created:
            destination.unlink()
        raise


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source", type=Path, required=True, help="exact clean approved checkout")
    p.add_argument("--native", type=Path, required=True, help="privately materialized native project")
    p.add_argument("--apk", type=Path, required=True, help="exact privately qualified unsigned APK")
    p.add_argument("--unsigned-receipt", type=Path, required=True)
    p.add_argument("--unsigned-receipt-sha256", required=True)
    p.add_argument("--expected-commit", required=True)
    p.add_argument("--expected-version", required=True)
    p.add_argument("--keystore", type=Path, required=True)
    p.add_argument("--alias", required=True)
    p.add_argument("--certificate-sha256", required=True)
    p.add_argument("--output-dir", type=Path, required=True)
    group = p.add_mutually_exclusive_group(required=True)
    group.add_argument("--first-sign", action="store_true")
    group.add_argument("--prior-signed-receipt", type=Path)
    p.add_argument("--prior-receipt-sha256")
    args = p.parse_args()
    require(not any(os.environ.get(key, "").lower() == "true" for key in ("CI", "GITHUB_ACTIONS"))
            and sys.stdin.isatty() and sys.stderr.isatty(),
            "Signing is restricted to the owner's approved interactive private machine")
    require(COMMIT.fullmatch(args.expected_commit) is not None
            and SHA.fullmatch(args.certificate_sha256) is not None
            and ALIAS.fullmatch(args.alias) is not None, "Invalid trusted commit/certificate/alias")
    source, native = args.source.resolve(), args.native.resolve()
    require(source != native and not native.is_relative_to(source),
            "Use separate source and private build directory")
    require(not args.apk.is_symlink() and args.apk.resolve() ==
            (native / 'build/app/outputs/flutter-apk/app-release.apk').resolve(),
            'Use the exact privately built unsigned release APK')
    for path in (args.keystore, args.unsigned_receipt, args.output_dir):
        require_private_path(path, source, native)
    require(args.keystore.is_file() and args.output_dir.is_dir(), "Owner key/output storage unavailable")
    if os.name != "nt":
        require(not stat.S_IMODE(args.keystore.stat().st_mode) & 0o077,
                "Owner key file access must be private")
    verify_materialization(source, native, args.expected_commit, args.expected_version)
    receipt = read_receipt(args.unsigned_receipt, args.unsigned_receipt_sha256)
    if args.first_sign:
        require(args.prior_receipt_sha256 is None, "Initial sign cannot specify a prior receipt")
        prior = None
    else:
        require(args.prior_receipt_sha256 is not None, "Trusted prior receipt hash required")
        require_private_path(args.prior_signed_receipt, source, native)
        prior = prior_version(read_receipt(args.prior_signed_receipt, args.prior_receipt_sha256),
                              args.certificate_sha256, args.expected_version)
    verify_signer_input(args.apk, receipt, expected_commit=args.expected_commit,
                        expected_version=args.expected_version, verified_prior=prior)
    aapt, align, signer = sdk_commands()
    check_badging(aapt, args.apk, receipt)
    check_alignment(align, args.apk)
    negative = capture(signer + ["verify", "--verbose", "--print-certs", str(args.apk)])
    verify_apksigner_negative(negative.returncode, negative.stdout + "\n" + negative.stderr)
    require(certificate_digest(args.keystore.resolve(), args.alias) == args.certificate_sha256,
            "Selected permanent key certificate does not match pinned fingerprint")
    # This local confirmation is an additional guard, not a substitute for
    # the owner's explicit approval of permanent key custody and this task.
    require(input("Only continue with approved owner-private signing. Type SIGN AIVEXUS AI CODER: ")
            == "SIGN AIVEXUS AI CODER", "Owner local confirmation missing")
    verify_signer_input(args.apk, receipt, expected_commit=args.expected_commit,
                        expected_version=args.expected_version, verified_prior=prior)
    _, build = parse_version(args.expected_version)
    prefix = "AIVEXUS-AI-Coder-" + args.expected_version.split("+", 1)[0] + f"-build{build}-owner"
    output = args.output_dir.resolve() / (prefix + ".apk")
    output_receipt = args.output_dir.resolve() / (prefix + ".receipt.json")
    require(not output.exists() and not output_receipt.exists(), "Owner output already exists")
    with tempfile.TemporaryDirectory(dir=args.output_dir.resolve(), prefix=".private-sign-") as directory:
        staged = Path(directory) / "candidate.apk"
        signed = subprocess.run(signer + [
            "sign", "--ks", str(args.keystore.resolve()), "--ks-key-alias", args.alias,
            "--min-sdk-version", str(receipt["min_sdk"]), "--debuggable-apk-permitted", "false",
            "--v1-signing-enabled", "true", "--v2-signing-enabled", "true",
            "--v3-signing-enabled", "true", "--v4-signing-enabled", "false",
            "--out", str(staged), str(args.apk),
        ], timeout=300, check=False)
        require(signed.returncode == 0, "Owner signing operation failed")
        result = capture(signer + ["verify", "--verbose", "--print-certs", str(staged)])
        verify_signed_signer(result.returncode, result.stdout + "\n" + result.stderr,
                             args.certificate_sha256)
        check_badging(aapt, staged, receipt)
        check_alignment(align, staged)
        verify_payload_equivalence(args.apk, staged)
        verify_signer_input(args.apk, receipt, expected_commit=args.expected_commit,
                            expected_version=args.expected_version, verified_prior=prior)
        size, digest = apk_bytes(staged)
        final_receipt = {
            "schema": SIGNED_SCHEMA, "source_commit": args.expected_commit,
            "application_id": APPLICATION_ID, "version": args.expected_version,
            "version_name": receipt["version_name"], "version_code": build,
            "abis": list(ABIS), "min_sdk": receipt["min_sdk"], "target_sdk": receipt["target_sdk"],
            "sha256": digest, "size_bytes": size, "certificate_sha256": args.certificate_sha256,
            "unsigned_sha256": receipt["sha256"],
            "unsigned_receipt_sha256": args.unsigned_receipt_sha256,
            "prior_signed_receipt_sha256": args.prior_receipt_sha256,
            "signing": "signed_verified_local", "distribution_authorized": False,
        }
        staged_receipt = Path(directory) / "candidate.receipt.json"
        staged_receipt.write_text(json.dumps(final_receipt, sort_keys=True, indent=2) + "\n",
                                  encoding="utf-8")
        # No overwrite; a failed second copy leaves no claimed completed receipt.
        deliver_exclusive(staged, output)
        delivered_receipt = False
        try:
            require(apk_bytes(output) == (size, digest), "Owner output bytes differ after copy")
            deliver_exclusive(staged_receipt, output_receipt)
            delivered_receipt = True
            require(output_receipt.read_bytes() == staged_receipt.read_bytes(),
                    "Owner receipt bytes differ after copy")
        except Exception:
            if delivered_receipt:
                output_receipt.unlink()
            output.unlink()
            raise
    print("Owner-local signed package and receipt verified. No upload or release performed.")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Never dump raw tool stderr, key path, passphrase or provider output.
        raise SystemExit(f"Private signing stopped: {error if isinstance(error, ValueError) else 'operation unavailable'}") from None

from pathlib import Path
import hashlib
import json
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import sign_android_owner_private as signer

CERT = "a" * 64
OTHER = "b" * 64

VERIFY = f"""Verifies
Verified using v2 scheme (APK Signature Scheme v2): true
Verified using v3 scheme (APK Signature Scheme v3): true
Number of signers: 1
Signer #1 certificate SHA-256 digest: {CERT}
"""


def zip_fixture(path: Path, data: dict):
    with zipfile.ZipFile(path, "w") as archive:
        for name, value in data.items():
            archive.writestr(name, value)


class PrivateSignerGuards(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_receipt_requires_independent_hash_and_no_duplicate_keys(self):
        path = self.root / "receipt.json"
        path.write_text('{"schema":"fixture"}')
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        self.assertEqual(signer.read_receipt(path, digest), {"schema": "fixture"})
        with self.assertRaises(ValueError):
            signer.read_receipt(path, "0" * 64)
        path.write_text('{"schema":"fixture","schema":"other"}')
        with self.assertRaises(ValueError):
            signer.read_receipt(path, hashlib.sha256(path.read_bytes()).hexdigest())

    def test_prior_cert_and_version_exact(self):
        prior = {
            "schema": signer.SIGNED_SCHEMA, "application_id": signer.APPLICATION_ID,
            "certificate_sha256": CERT, "signing": "signed_verified_local",
            "distribution_authorized": False, "version": "0.1.0+1",
            "version_name": "0.1.0", "version_code": 1, "sha256": "c" * 64,
        }
        self.assertEqual(signer.prior_version(prior, CERT, "0.1.1+2"), "0.1.0+1")
        self.assertEqual(signer.prior_version(prior, CERT, "0.1.1-beta.1+2"), "0.1.0+1")
        beta = dict(prior, version="0.1.1-beta.1+2", version_name="0.1.1-beta.1", version_code=2)
        self.assertEqual(signer.prior_version(beta, CERT, "0.1.1-beta.2+3"), "0.1.1-beta.1+2")
        with self.assertRaises(ValueError):
            signer.prior_version(dict(beta, version_name="0.1.1"), CERT, "0.1.1+3")
        for cert, version in ((OTHER, "0.1.1+2"), (CERT, "0.1.0+1"), (CERT, "0.0.9+2")):
            with self.assertRaises(ValueError):
                signer.prior_version(prior, cert, version)
        with self.assertRaises(ValueError):
            signer.prior_version(dict(prior, application_id="wrong"), CERT, "0.1.1+2")

    def test_require_exact_single_verified_signer_and_schemes(self):
        signer.verify_signed_signer(0, VERIFY, CERT)
        modern = VERIFY.replace('Signer #1 certificate', 'V3.0 Signer: certificate')
        signer.verify_signed_signer(0, modern, CERT)
        for code, output, fingerprint in (
            (1, VERIFY, CERT), (0, VERIFY, OTHER),
            (0, VERIFY.replace("Number of signers: 1", "Number of signers: 2"), CERT),
            (0, VERIFY + f"Signer #2 certificate SHA-256 digest: {OTHER}\n", CERT),
            (0, VERIFY.replace("APK Signature Scheme v2): true", "APK Signature Scheme v2): false"), CERT),
            (0, VERIFY.replace("APK Signature Scheme v3): true", "APK Signature Scheme v3): false"), CERT),
            (0, modern + f'V3.1 Signer: certificate SHA-256 digest: {CERT}\n', CERT),
            (0, modern + 'Number of signers: 1\n', CERT),
            (0, modern + 'Verified using v3.1 scheme (APK Signature Scheme v3.1): true\n', CERT),
            (0, modern.replace('V3.0 Signer:', 'V3.1 Signer:'), CERT),
        ):
            with self.assertRaises(ValueError):
                signer.verify_signed_signer(code, output, fingerprint)

    def test_signed_payload_cannot_change(self):
        first, second = self.root / "first.apk", self.root / "second.apk"
        data = {"AndroidManifest.xml": b"fixture", "classes.dex": b"fixture payload",
                "META-INF/app-metadata.properties": b"keep"}
        zip_fixture(first, data)
        zip_fixture(second, {**data, "META-INF/SIGNER.RSA": b"fixture signature",
                             "META-INF/SIGNER.SF": b"fixture signature"})
        signer.verify_payload_equivalence(first, second)
        for extra in (
            {"classes.dex": b"different"}, {"assets/new": b"extra"},
            {"META-INF/nested/fixture.RSA": b"not a ROOT signature"},
            {"META-INF/app-metadata.properties": b"changed"},
        ):
            zip_fixture(second, {**data, **extra})
            with self.assertRaises(ValueError):
                signer.verify_payload_equivalence(first, second)

    def test_exclusive_output_never_overwrites(self):
        first, second = self.root / "first", self.root / "second"
        first.write_bytes(b"fixture")
        signer.deliver_exclusive(first, second)
        self.assertEqual(second.read_bytes(), b"fixture")
        first.write_bytes(b"replacement")
        with self.assertRaises(FileExistsError):
            signer.deliver_exclusive(first, second)
        self.assertEqual(second.read_bytes(), b"fixture")

    def test_public_ci_real_sign_rejected_before_key_or_source_access(self):
        # Even complete argument syntax must not allow the interactive entry
        # point to execute in CI. Paths and credentials here are dummy only.
        args = ["sign_android_owner_private.py", "--source", "not-a-source",
                "--native", "not-a-build", "--apk", "not-an-apk",
                "--unsigned-receipt", "not-a-receipt",
                "--unsigned-receipt-sha256", "0"*64,
                "--expected-commit", "a"*40, "--expected-version", "0.1.0+1",
                "--keystore", "not-a-key", "--alias", "fixture",
                "--certificate-sha256", CERT, "--output-dir", "not-an-output",
                "--first-sign"]
        with patch.object(signer.sys, "argv", args), patch.dict(signer.os.environ, {"GITHUB_ACTIONS": "true"}):
            with self.assertRaisesRegex(ValueError, "interactive private machine"):
                signer.main()


if __name__ == "__main__":
    unittest.main()

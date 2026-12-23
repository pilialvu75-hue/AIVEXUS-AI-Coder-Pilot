#!/usr/bin/env python3
"""CI-only disposable key test on a synthetic, unrelated no-code APK."""
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

import sign_android_owner_private as signer

# This fixed value protects only a temporary synthetic key in the test
# runner. It is not a real credential or a model for permanent key custody.
FIXTURE_PASSWORD = "disposable-fixture-only"
FIXTURE_PACKAGE = "dev.aivexus.signer.fixture"


def run(args, *, binary=False):
    return subprocess.run(args, check=True, capture_output=True,
                          text=not binary, timeout=120).stdout


def main():
    signer.require(os.environ.get("GITHUB_ACTIONS") == "true",
                   "Disposable fixture key test runs only on CI")
    aapt, align, apksigner = signer.sdk_commands()
    sdk = Path(os.environ.get("ANDROID_HOME") or os.environ["ANDROID_SDK_ROOT"])
    platforms = [p for p in (sdk / "platforms").glob("android-*")
                 if re.fullmatch(r"android-\d+", p.name) and (p / "android.jar").is_file()]
    signer.require(bool(platforms), "Fixture Android platform unavailable")
    platform = max(platforms, key=lambda p: int(p.name.split("-")[-1]))
    target = int(platform.name.split("-")[-1])
    keytool = shutil.which("keytool")
    signer.require(keytool is not None, "Fixture Java keytool unavailable")

    with tempfile.TemporaryDirectory(prefix="disposable-signer-fixture-") as directory:
        root = Path(directory)
        manifest = root / "AndroidManifest.xml"
        manifest.write_text(f'<manifest xmlns:android="http://schemas.android.com/apk/res/android" '
                            f'package="{FIXTURE_PACKAGE}" android:versionCode="1" android:versionName="0.0.0">'
                            f'<uses-sdk android:minSdkVersion="24" android:targetSdkVersion="{target}"/>'
                            '<application android:hasCode="false" android:debuggable="false" '
                            'android:label="Disposable no-code fixture"/></manifest>', encoding="utf-8")
        raw, unsigned, signed = root / "fixture-unaligned.apk", root / "fixture-unsigned.apk", root / "fixture-signed.apk"
        run(aapt + ["package", "-f", "-M", str(manifest), "-I", str(platform / "android.jar"),
                    "-F", str(raw)])
        run(align + ["-P", "16", "-f", "4", str(raw), str(unsigned)])
        badging = run(aapt + ["dump", "badging", str(unsigned)])
        signer.require(f"package: name='{FIXTURE_PACKAGE}'" in badging
                       and signer.APPLICATION_ID not in badging,
                       "Synthetic fixture identity not isolated")
        signer.check_alignment(align, unsigned)
        negative = subprocess.run(apksigner + ["verify", "--verbose", "--print-certs", str(unsigned)],
                                  capture_output=True, text=True, timeout=60, check=False)
        signer.verify_apksigner_negative(negative.returncode, negative.stdout + "\n" + negative.stderr)

        keystore = root / "DISPOSABLE-FIXTURE-ONLY.p12"
        alias = "fixture-only"
        run([keytool, "-genkeypair", "-noprompt", "-keystore", str(keystore),
             "-storetype", "PKCS12", "-storepass", FIXTURE_PASSWORD, "-keypass", FIXTURE_PASSWORD,
             "-alias", alias, "-keyalg", "RSA", "-keysize", "2048", "-validity", "1",
             "-dname", "CN=Disposable CI fixture"])
        cert = run([keytool, "-exportcert", "-keystore", str(keystore), "-alias", alias,
                    "-storepass", FIXTURE_PASSWORD], binary=True)
        fingerprint = hashlib.sha256(cert).hexdigest()
        run(apksigner + ["sign", "--ks", str(keystore), "--ks-key-alias", alias,
             "--ks-pass", "pass:" + FIXTURE_PASSWORD, "--key-pass", "pass:" + FIXTURE_PASSWORD,
             "--min-sdk-version", "24", "--debuggable-apk-permitted", "false",
             "--v1-signing-enabled", "true", "--v2-signing-enabled", "true",
             "--v3-signing-enabled", "true", "--v4-signing-enabled", "false",
             "--out", str(signed), str(unsigned)])
        result = subprocess.run(apksigner + ["verify", "--verbose", "--print-certs", str(signed)],
                                capture_output=True, text=True, timeout=60, check=False)
        output = result.stdout + "\n" + result.stderr
        # This is ONLY the disposable no-code fixture's public certificate output.
        # Preserve its bounded format for verifier compatibility diagnosis.
        print('Disposable SDK verification format:', repr(output[:8192]))
        signer.verify_signed_signer(result.returncode, output, fingerprint)
        signer.verify_payload_equivalence(unsigned, signed)
        signer.check_alignment(align, signed)
        try:
            signer.verify_signed_signer(result.returncode, output, "0" * 64)
        except ValueError:
            pass
        else:
            raise AssertionError("Mismatching certificate accepted")
        print("PASS: synthetic no-code APK only, exact disposable certificate, v2/v3 and payload continuity")
    print("Disposable fixture directory removed; no signer key or package persisted/uploaded")


if __name__ == "__main__":
    main()

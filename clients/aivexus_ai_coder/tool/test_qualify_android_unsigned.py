from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import tempfile
import unittest
import zipfile

HERE = Path(__file__).resolve().parent
spec = spec_from_file_location("qualify_android", HERE / "qualify_android_unsigned.py")
tool = module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(tool)

GOOD_GRADLE = '''android {
    namespace = "dev.aivexus.aivexus_ai_coder"
    defaultConfig {
        applicationId = "dev.aivexus.aivexus_ai_coder"
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
'''
BADGING = """package: name='dev.aivexus.aivexus_ai_coder' versionCode='1' versionName='0.1.0'
sdkVersion:'24'
targetSdkVersion:'36'
application-label:'AIVEXUS AI Coder'
native-code: 'arm64-v8a' 'armeabi-v7a' 'x86_64'
"""


def make_apk(path, extra=None, omit=None):
    entries = {"AndroidManifest.xml": b"synthetic manifest", "classes.dex": b"synthetic dex"}
    for abi in tool.ABIS:
        entries[f"lib/{abi}/libapp.so"] = b"synthetic release"
        entries[f"lib/{abi}/libflutter.so"] = b"synthetic flutter"
    entries.update(extra or {})
    if omit:
        entries.pop(omit)
    with zipfile.ZipFile(path, "w") as archive:
        for name, value in entries.items():
            archive.writestr(name, value)


def receipt(path):
    size, digest = tool.verify_unsigned_archive(path)
    return {
        "schema": "aivexus-ai-coder.android-unsigned.v1",
        "source_commit": "a" * 40, "application_id": tool.APPLICATION_ID,
        "version": "0.1.0+1", "version_name": "0.1.0", "version_code": 1,
        "min_sdk": 24, "target_sdk": 36, "abis": list(tool.ABIS),
        "size_bytes": size, "sha256": digest, "signing": "unsigned_verified",
        "debuggable": False, "signed_release": False, "installable": False,
        "version_gate": "initial_owner_signing_approval_required",
        "prior_version": None, "signer_authorization": "not_configured",
    }


class AndroidUnsignedQualificationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.gradle = self.root / "android/app/build.gradle.kts"
        self.gradle.parent.mkdir(parents=True)
        self.gradle.write_text(GOOD_GRADLE)
        (self.root / "pubspec.yaml").write_text("name: aivexus_ai_coder\nversion: 0.1.0+1\n")

    def test_prepare_removes_debug_key_without_identity_change(self):
        self.assertEqual(tool.prepare_unsigned_release(self.root), "0.1.0+1")
        text = self.gradle.read_text()
        self.assertIn("signingConfig = null", text)
        self.assertIn("isDebuggable = false", text)
        self.assertNotIn('signingConfigs.getByName("debug")', text)
        self.assertIn('applicationId = "dev.aivexus.aivexus_ai_coder"', text)

    def test_template_drift_fails_without_modifying_file(self):
        for changed in (
            GOOD_GRADLE.replace('signingConfigs.getByName("debug")', "signingConfigs.release"),
            GOOD_GRADLE.replace('applicationId = "dev.aivexus.aivexus_ai_coder"', 'applicationId = "wrong"'),
            GOOD_GRADLE.replace("release {", "debug {"),
            GOOD_GRADLE.replace("versionCode = flutter.versionCode", "versionCode = 999"),
            GOOD_GRADLE.replace("release {", 'release {\n            applicationIdSuffix = ".debug"'),
        ):
            self.gradle.write_text(changed)
            with self.assertRaises(ValueError):
                tool.prepare_unsigned_release(self.root)
            self.assertEqual(self.gradle.read_text(), changed)

    def test_monotonic_version_contract(self):
        self.assertEqual(tool.version_gate("0.1.0+1", None),
                         "initial_owner_signing_approval_required")
        self.assertEqual(tool.version_gate("0.1.0+2", "0.1.0+1"),
                         "monotonic_metadata_verified")
        self.assertEqual(tool.version_gate("0.2.0+3", "0.1.0+2"),
                         "monotonic_metadata_verified")
        for candidate, prior in (
            ("0.1.0+1", "0.1.0+1"), ("0.2.0+1", "0.1.0+2"),
            ("0.0.9+3", "0.1.0+2"), ("0.1.0-beta.1+2", "0.1.0+1"),
            ("0.1.0+2100000001", None),
        ):
            with self.assertRaises(ValueError):
                tool.version_gate(candidate, prior)

    def test_public_beta_version_and_receipt(self):
        candidate = "0.1.1-beta.1+2"
        self.assertEqual(tool.version_gate(candidate, "0.1.0+1"), "monotonic_metadata_verified")
        self.assertEqual(tool.version_gate("0.1.1-beta.2+3", candidate), "monotonic_metadata_verified")
        self.assertEqual(tool.version_gate("0.1.1+3", candidate), "monotonic_metadata_verified")
        for value, prior in (
            ("0.1.1-beta.0+2", None), ("0.1.1-beta.01+2", None),
            ("0.1.1-rc.1+2", None), ("0.1.1+02", None),
            ("0.1.1-beta.1+3", "0.1.1-beta.2+2"),
            ("0.1.1-beta.1+3", "0.1.1+2"),
            ("0.1.1-beta.2+2", candidate),
        ):
            with self.assertRaises(ValueError):
                tool.version_gate(value, prior)
        badge = BADGING.replace("versionCode='1'", "versionCode='2'").replace(
            "versionName='0.1.0'", "versionName='0.1.1-beta.1'")
        self.assertEqual(tool.verify_badging(badge, candidate)["version_name"], "0.1.1-beta.1")
        with self.assertRaises(ValueError):
            tool.verify_badging(badge.replace("-beta.1", ""), candidate)
        apk = self.root / "app-release.apk"
        make_apk(apk)
        data = dict(receipt(apk), version=candidate, version_name="0.1.1-beta.1", version_code=2)
        tool.verify_signer_input(apk, data, expected_commit="a"*40,
                                 expected_version=candidate, verified_prior=None)
        with self.assertRaises(ValueError):
            tool.verify_signer_input(apk, dict(data, version_name="0.1.1"), expected_commit="a"*40,
                                     expected_version=candidate, verified_prior=None)

    def test_apk_size_matches_native_admission(self):
        import io
        from unittest.mock import Mock
        limit = 256 * 1024 * 1024
        self.assertEqual(tool.MAX_APK_BYTES, limit)
        self.assertEqual(tool.MAX_EXPANDED_APK_BYTES, 1024 * 1024 * 1024)
        for size in (0, limit - 1, limit, limit + 1, 2 * limit, 2 * limit + 1):
            with self.subTest(size=size):
                apk = Mock()
                apk.is_file.return_value = True
                apk.is_symlink.return_value = False
                apk.stat.return_value.st_size = size
                apk.open.return_value = io.BytesIO(b"synthetic APK")
                if 0 < size <= limit:
                    self.assertEqual(tool.apk_bytes(apk)[0], size)
                else:
                    with self.assertRaisesRegex(ValueError, "size outside qualification budget"):
                        tool.apk_bytes(apk)
                    apk.open.assert_not_called()

    def test_exact_badging_and_debug_rejection(self):
        self.assertEqual(tool.verify_badging(BADGING, "0.1.0+1")["version_code"], 1)
        for text in (
            BADGING.replace("name='dev.aivexus.aivexus_ai_coder'", "name='wrong'"),
            BADGING.replace("versionCode='1'", "versionCode='2'"),
            BADGING.replace("versionName='0.1.0'", "versionName='0.1.1'"),
            BADGING + "application-debuggable\n",
            BADGING.replace("'x86_64'", ""),
        ):
            with self.assertRaises(ValueError):
                tool.verify_badging(text, "0.1.0+1")

    def test_unsigned_archive_and_signer_input_identity(self):
        apk = self.root / "app-release.apk"
        make_apk(apk)
        data = receipt(apk)
        tool.verify_signer_input(apk, data, expected_commit="a"*40,
                                 expected_version="0.1.0+1", verified_prior=None)
        for key, wrong in (
            ("application_id", "wrong"), ("source_commit", "b"*40),
            ("signed_release", True), ("installable", True), ("sha256", "0"*64),
            ("version_name", "wrong"), ("signer_authorization", "approved"),
        ):
            with self.assertRaises(ValueError):
                tool.verify_signer_input(apk, dict(data, **{key: wrong}),
                                         expected_commit="a"*40,
                                         expected_version="0.1.0+1", verified_prior=None)
        with self.assertRaises(ValueError):
            tool.verify_signer_input(apk, data, expected_commit="a"*40,
                                     expected_version="0.1.0+1", verified_prior="0.1.0+1")
        make_apk(apk, extra={"assets/changed": b"x"})
        with self.assertRaises(ValueError):
            tool.verify_signer_input(apk, data, expected_commit="a"*40,
                                     expected_version="0.1.0+1", verified_prior=None)

    def test_v1_v4_and_missing_abi_rejected(self):
        apk = self.root / "app-release.apk"
        for extra in (
            {"META-INF/DEBUG.RSA": b"signature"}, {"META-INF/DEBUG.SF": b"sig"},
            {"META-INF/MANIFEST.MF": b"manifest"}, {"lib/x86/libother.so": b"wrong"},
        ):
            make_apk(apk, extra=extra)
            with self.assertRaises(ValueError):
                tool.verify_unsigned_archive(apk)
        make_apk(apk, omit="lib/x86_64/libapp.so")
        with self.assertRaises(ValueError):
            tool.verify_unsigned_archive(apk)
        make_apk(apk)
        Path(str(apk) + ".idsig").write_bytes(b"v4 marker")
        with self.assertRaises(ValueError):
            tool.verify_unsigned_archive(apk)

    def test_v2_block_and_trailing_zip_rejected(self):
        import struct
        apk = self.root / "app-release.apk"
        make_apk(apk)
        raw = apk.read_bytes()
        eocd = raw.rfind(b"PK\x05\x06")
        old_offset = struct.unpack_from("<L", raw, eocd + 16)[0]
        block = b"0123456789ABCDEF" + b"APK Sig Block 42"
        changed = bytearray(raw[:old_offset] + block + raw[old_offset:])
        struct.pack_into("<L", changed, eocd + len(block) + 16, old_offset + len(block))
        apk.write_bytes(changed)
        with self.assertRaisesRegex(ValueError, "signing block"):
            tool.verify_unsigned_archive(apk)
        apk.write_bytes(raw + b"trailing")
        with self.assertRaises(ValueError):
            tool.verify_unsigned_archive(apk)

    def test_apksigner_requires_specific_unsigned_reason(self):
        tool.verify_apksigner_negative(1, "DOES NOT VERIFY\nERROR: Missing META-INF/MANIFEST.MF")
        for code, text in ((0, "Verifies"), (1, "File unreadable"), (1, "DOES NOT VERIFY: malformed")):
            with self.assertRaises(ValueError):
                tool.verify_apksigner_negative(code, text)


    def test_windows_sdk_commands_use_java_jar_without_shell(self):
        sdk = self.root / "SDK path & literal"
        for version in ("9.0.0", "36.0.0"):
            build = sdk / "build-tools" / version
            (build / "lib").mkdir(parents=True)
            (build / "aapt.exe").touch()
            (build / "apksigner.bat").touch()
            (build / "lib" / "apksigner.jar").touch()
        jar = sdk / "build-tools" / "36.0.0" / "lib" / "apksigner.jar"
        java = str(self.root / "Java path" / "java.exe")
        self.assertEqual(tool.sdk_tool_commands(sdk, windows=True, java=java), (
            [str(jar.parent.parent / "aapt.exe")], [java, "-jar", str(jar)]))
        with self.assertRaises(ValueError):
            tool.sdk_tool_commands(sdk, windows=True, java=None)
        jar.unlink()
        (sdk / "build-tools" / "9.0.0" / "lib" / "apksigner.jar").unlink()
        # Never fall back to executing a batch wrapper through CMD.
        with self.assertRaises(ValueError):
            tool.sdk_tool_commands(sdk, windows=True, java=java)

    def test_linux_sdk_commands_preserve_native_executable(self):
        sdk = self.root / "sdk"
        build = sdk / "build-tools" / "36.0.0"
        build.mkdir(parents=True)
        for name in ("aapt", "apksigner"):
            (build / name).touch()
        self.assertEqual(tool.sdk_tool_commands(sdk, windows=False), (
            [str(build / "aapt")], [str(build / "apksigner")]))

    def test_qualify_passes_literal_windows_paths_to_subprocess(self):
        from unittest.mock import patch
        from subprocess import CompletedProcess
        apk = self.root / "release & test.apk"
        make_apk(apk)
        prefix = ([str(self.root / "aapt.exe")],
                  [str(self.root / "java.exe"), "-jar", str(self.root / "apksigner.jar")])
        with patch.object(tool, "tool_commands", return_value=prefix), patch.object(
            tool.subprocess, "run", side_effect=[
                CompletedProcess([], 0, stdout=BADGING, stderr=""),
                CompletedProcess([], 1, stdout="DOES NOT VERIFY", stderr="ERROR: Missing META-INF/MANIFEST.MF"),
            ]) as run:
            result = tool.qualify(self.root, apk, "a" * 40, None)
        self.assertEqual(result["signing"], "unsigned_verified")
        self.assertEqual(run.call_args_list[0].args[0], prefix[0] + ["dump", "badging", str(apk)])
        self.assertEqual(run.call_args_list[1].args[0], prefix[1] + ["verify", "--verbose", "--print-certs", str(apk)])
        for call in run.call_args_list:
            self.assertFalse(call.kwargs.get("shell", False))


if __name__ == "__main__":
    unittest.main()

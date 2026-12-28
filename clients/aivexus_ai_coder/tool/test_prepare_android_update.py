import subprocess
import tempfile
import unittest
from pathlib import Path
from xml.etree import ElementTree as ET
from prepare_android_update import prepare_android_update

ANDROID = "{http://schemas.android.com/apk/res/android}"


class PrepareAndroidUpdateTest(unittest.TestCase):
    def fixture(self, root, existing_internet=False):
        main = root / 'android/app/src/main'
        manifest = main / 'AndroidManifest.xml'
        activity = main / 'kotlin/dev/aivexus/aivexus_ai_coder/MainActivity.kt'
        activity.parent.mkdir(parents=True)
        (main / 'res').mkdir()
        manifest.write_text('''<manifest xmlns:android="http://schemas.android.com/apk/res/android">
''' + ('    <uses-permission android:name="android.permission.INTERNET" />\n' if existing_internet else '') + '''    <application android:label="aivexus_ai_coder">
        <activity android:name=".MainActivity" android:exported="true" />
    </application>
</manifest>''')
        activity.write_text('''package dev.aivexus.aivexus_ai_coder

import io.flutter.embedding.android.FlutterActivity

class MainActivity: FlutterActivity()
''')
        return manifest, activity, main

    def test_exact_scope_preserves_identity_and_existing_internet(self):
        for existing in (False, True):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                manifest, activity, main = self.fixture(root, existing)
                prepare_android_update(root)
                parsed = ET.parse(manifest).getroot()
                self.assertCountEqual([x.attrib[ANDROID+'name'] for x in parsed.findall('uses-permission')],
                                      ['android.permission.INTERNET'])
                app = parsed.find('application')
                self.assertEqual(app.attrib[ANDROID+'allowBackup'], 'false')
                self.assertEqual(app.find('activity').attrib[ANDROID+'name'], '.MainActivity')
                self.assertEqual(app.findall('provider'), [])
                self.assertFalse((main / 'res/xml/coder_ota_paths.xml').exists())
                code = activity.read_text()
                self.assertIn('package dev.aivexus.aivexus_ai_coder', code)
                self.assertIn('pendingProof = null', code)
                self.assertIn('val request = admission.begin()', code)
                self.assertIn('!admission.finish(request)', code)
                self.assertIn('admission.invalidate()', code)
                self.assertIn('admission.close()', code)
                self.assertLess(code.index('if (request == null)'), code.index('worker.execute'))
                helper = main / 'java/dev/aivexus/aivexus_ai_coder/VerificationAdmission.java'
                bridge = Path(__file__).parent / 'android_update'
                self.assertEqual(helper.read_bytes(), (bridge / helper.name).read_bytes())
                self.assertIn('result.success(false)', code)
                self.assertNotIn('FLAG_GRANT_READ_URI_PERMISSION', code)
                self.assertNotIn('startActivity', code)
                self.assertNotIn('ACTION_MANAGE_UNKNOWN_APP_SOURCES', code)
                self.assertNotIn('FLAG_GRANT_WRITE_URI_PERMISSION', code)
                self.assertNotIn('DownloadManager', code)

    def test_admission_exact_java_state_machine(self):
        bridge = Path(__file__).parent / 'android_update'
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(['java', '-m', 'jdk.compiler/com.sun.tools.javac.Main', '-d', tmp, str(bridge / 'VerificationAdmission.java'),
                            str(bridge / 'VerificationAdmissionTest.java')], check=True)
            result = subprocess.run(['java', '-cp', tmp,
                'dev.aivexus.aivexus_ai_coder.VerificationAdmissionTest'],
                check=True, capture_output=True, text=True)
            self.assertIn('PASS (10000 rejected busy requests)', result.stdout)

    def test_staging_and_result_gate_exact_java_state_machines(self):
        bridge = Path(__file__).parent / 'android_update'
        # Source-only future installer contracts; no Android session, receiver,
        # signer, actual package install, or production update is enabled.
        with tempfile.TemporaryDirectory() as tmp:
            names = ('VerifiedApkSessionStager.java', 'VerifiedApkSessionStagerTest.java',
                     'VerifiedInstallResultGate.java', 'VerifiedInstallResultGateTest.java')
            subprocess.run(['java', '-m', 'jdk.compiler/com.sun.tools.javac.Main',
                            '--release', '17', '-d', tmp, *(str(bridge / n) for n in names)], check=True)
            for test, marker in (
                ('VerifiedApkSessionStagerTest', 'VerifiedApkSessionStager PASS (22 cases)'),
                ('VerifiedInstallResultGateTest', 'VerifiedInstallResultGate PASS ('),
            ):
                result = subprocess.run(['java', '-cp', tmp,
                    'dev.aivexus.aivexus_ai_coder.' + test],
                    check=True, capture_output=True, text=True)
                self.assertIn(marker, result.stdout)

    def test_non_pristine_native_template_fails_before_mutating(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest, activity, main = self.fixture(root)
            activity.write_text('unexpected existing code')
            old = manifest.read_bytes()
            with self.assertRaises(AssertionError):
                prepare_android_update(root)
            self.assertEqual(manifest.read_bytes(), old)
            self.assertFalse((main / 'res/xml/coder_ota_paths.xml').exists())

    def test_second_materialization_fails_closed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            manifest, activity, _ = self.fixture(root)
            prepare_android_update(root)
            old = manifest.read_bytes(), activity.read_bytes()
            with self.assertRaises(AssertionError):
                prepare_android_update(root)
            self.assertEqual((manifest.read_bytes(), activity.read_bytes()), old)


if __name__ == '__main__':
    unittest.main()

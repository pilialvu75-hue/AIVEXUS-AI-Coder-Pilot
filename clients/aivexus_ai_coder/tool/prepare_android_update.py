"""Materialize restricted Android inspection only, keeping install held."""
from pathlib import Path
import re
from shutil import copyfile


def prepare_android_update(root: Path) -> None:
    manifest = root / 'android/app/src/main/AndroidManifest.xml'
    activity = root / 'android/app/src/main/kotlin/dev/aivexus/aivexus_ai_coder/MainActivity.kt'
    helper = root / 'android/app/src/main/java/dev/aivexus/aivexus_ai_coder/VerificationAdmission.java'
    bridge = Path(__file__).parent / 'android_update'
    s = manifest.read_text(encoding="utf-8")
    old = 'android:label="aivexus_ai_coder"'
    app_marker = "    <application"
    assert s.count(old) == s.count(app_marker) == 1
    assert "android.permission.REQUEST_INSTALL_PACKAGES" not in s
    assert "androidx.core.content.FileProvider" not in s
    assert re.fullmatch(r'package dev\.aivexus\.aivexus_ai_coder\s+import io\.flutter\.embedding\.android\.FlutterActivity\s+class MainActivity\s*:\s*FlutterActivity\(\)\s*', activity.read_text(encoding="utf-8"))
    assert (bridge / "MainActivity.kt").is_file()
    assert (bridge / "VerificationAdmission.java").is_file() and not helper.exists()
    s = s.replace(old, 'android:label="AIVEXUS AI Coder" android:allowBackup="false" android:fullBackupContent="false"')
    # No installer permission, provider or grant until OS staging is qualified.
    if 'android.permission.INTERNET' not in s:
        s = s.replace(app_marker, '    <uses-permission android:name="android.permission.INTERNET" />\n' + app_marker)
    manifest.write_text(s, encoding="utf-8")
    copyfile(bridge / "MainActivity.kt", activity)
    helper.parent.mkdir(parents=True, exist_ok=True)
    copyfile(bridge / "VerificationAdmission.java", helper)

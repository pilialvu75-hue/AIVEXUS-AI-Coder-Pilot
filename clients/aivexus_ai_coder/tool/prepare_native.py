from pathlib import Path
import sys
root = Path(sys.argv[1])
manifest = root / 'android/app/src/main/AndroidManifest.xml'
s = manifest.read_text(encoding="utf-8")
old = 'android:label="aivexus_ai_coder"'
assert s.count(old) == 1
manifest.write_text(s.replace(old, 'android:label="AIVEXUS AI Coder" android:allowBackup="false" android:fullBackupContent="false"'), encoding="utf-8")
main = root / 'windows/runner/main.cpp'
s = main.read_text(encoding="utf-8")
old = 'L"aivexus_ai_coder"'
assert s.count(old) == 1
main.write_text(s.replace(old, 'L"AIVEXUS AI Coder"'), encoding="utf-8")

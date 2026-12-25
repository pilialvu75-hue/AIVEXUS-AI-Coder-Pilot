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

# Generate the same original geometric A mark on both targets, with no external
# downloads or platform-dependent image libraries.
import math
import struct
import zlib

def segment_distance(x, y, ax, ay, bx, by):
    dx, dy = bx - ax, by - ay
    t = max(0.0, min(1.0, ((x - ax)*dx + (y - ay)*dy)/(dx*dx + dy*dy)))
    return math.hypot(x - ax - t*dx, y - ay - t*dy)

def pixel(x, y):
    if (x-.5)**2 + (y-.5)**2 > .48**2:
        return (0, 0, 0, 0)
    d = min(segment_distance(x, y, .25, .75, .50, .23),
            segment_distance(x, y, .50, .23, .75, .75),
            segment_distance(x, y, .35, .57, .65, .57))
    return (78, 223, 200, 255) if d <= .038 else (15, 28, 54, 255)

def png(size):
    raw = bytearray()
    for y in range(size):
        raw.append(0)
        for x in range(size):
            raw.extend(pixel((x+.5)/size, (y+.5)/size))
    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack('>I', zlib.crc32(tag+data))
    return (b'\x89PNG\r\n\x1a\n' +
            chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 6, 0, 0, 0)) +
            chunk(b'IDAT', zlib.compress(bytes(raw), 9)) + chunk(b'IEND', b''))

for density, size in [('mdpi',48),('hdpi',72),('xhdpi',96),('xxhdpi',144),('xxxhdpi',192)]:
    path = root / 'android/app/src/main/res' / f'mipmap-{density}' / 'ic_launcher.png'
    assert path.is_file()
    path.write_bytes(png(size))
sizes = [16, 32, 48, 64, 256]
images = [png(size) for size in sizes]
offset = 6 + 16 * len(sizes)
index = bytearray(struct.pack('<HHH', 0, 1, len(sizes)))
for size, image in zip(sizes, images):
    dim = size % 256
    index.extend(struct.pack('<BBBBHHII', dim, dim, 0, 0, 1, 32, len(image), offset))
    offset += len(image)
ico = root / 'windows/runner/resources/app_icon.ico'
assert ico.is_file()
ico.write_bytes(bytes(index) + b''.join(images))

# Bind signed application PE metadata to the same fixed installer identity.
# Only replace exact pinned Flutter template resource entries.
runner = root / 'windows/runner/Runner.rc'
resource = runner.read_text(encoding="utf-8")
app_id = "196F552C-AD0D-42C5-9D10-3464E08E9C0B"
description = f"AIVEXUS AI Coder [AppId={app_id}]"
for key, value in (("ProductName", "AIVEXUS AI Coder"), ("FileDescription", description)):
    old = f'VALUE "{key}", "aivexus_ai_coder" "\\0"'
    new = f'VALUE "{key}", "{value}" "\\0"'
    assert resource.count(old) == 1, f"Unexpected Flutter PE resource {key}"
    resource = resource.replace(old, new)
runner.write_text(resource, encoding="utf-8")

# Validate exact installer contract against the reviewed app version before build.
from qualify_android_unsigned import version_from_pubspec, parse_version, version_gate
version = version_from_pubspec(root)
# The last reviewed pilot source, not a verified signed release.
version_gate(version, '0.1.0+1')
semantic, build = parse_version(version)
name = version.split("+", 1)[0]
assert build <= 65535, "Windows version resource component exceeded"
setup = (root / 'installer/setup.iss').read_text(encoding="utf-8")
expected = {
    "AppVersion": name,
    "VersionInfoVersion": ".".join(map(str, (*semantic[:3], build))),
    "VersionInfoProductTextVersion": version,
    "VersionInfoDescription": f"AIVEXUS AI Coder Setup [AppId={app_id}]",
    "VersionInfoProductName": "AIVEXUS AI Coder",
    "OutputBaseFilename": f"AIVEXUS-AI-Coder-{name}-x64-Setup",
}
lines = setup.splitlines()
for key, value in expected.items():
    fields = [line for line in lines if line.lower().startswith(key.lower() + "=")]
    assert fields == [f"{key}={value}"], f"Installer {key} mismatch"

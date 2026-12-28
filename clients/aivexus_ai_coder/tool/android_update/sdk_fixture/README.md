# Test-only SDK staging qualification

This fixture is not materialized into the app and is not an alternate AI Coder
product. The ordinary unsigned qualification workflow compiles the existing
stager and the SDK adapter against Android API 36 (the exact Flutter 3.47.5
template compile SDK), without packaging, signing, or running the fixture.
This only qualifies SDK API compatibility.

A future disposable emulator test harness may package these two Java source
files and the test-only manifest, with ordinary Android test tooling and its
existing debug test identity. It must not include any production signing
identity or app data. This fixture targets itself, not AI Coder or another app.
Run only in the isolated emulator under normal application permissions, with
no adb shell identity delegation, installation permission, permission grant,
system setting change, or privileged execution. If the OS denies session
creation, record the denial as failure and stop rather than work around it.

The fixture uses 32,785 synthetic bytes (not a valid APK) for the staging
protocol: SDK Session.openWrite, fsync, openRead, and exact digest comparison.
The second case deliberately uses a mismatched digest and expects rejection.
Both destroy the newly created session and check its disappearance. Neither
requests installation or advances a version. The JVM state-machine tests
continue separately; this fixture does not test the installed predecessor,
signer, package validity, production handoff, user approval, or a real OTA.

No native SDK or emulator was available in the source preparation environment.
The first actual SDK compile must pass the workflow before this can be called
SDK-qualified; a real emulator session remains separate and unverified.

# Android unsigned release qualification (owner-private signing prerequisite)

This source-only candidate qualifies a **real Android release-mode build with no signing key**, not an installable beta.

The existing pinned Flutter 3.47.5 template generates a release config that defaults to its debug signing key. The isolated qualification workflow materializes the existing native app and reviewed dependency lock, then removes only that exact template signing assignment, setting release signing to null and debuggable false. Template drift fails closed. It does not modify the existing debug-app CI, app identity, version, secure storage, OTA feed, Windows installer or permissions.

The qualification:
- verifies exact application ID `dev.aivexus.aivexus_ai_coder`, label, version name/build from the existing pubspec and non-debuggable package metadata using Android SDK aapt;
- verifies universal Android ARM64, ARMv7 and x86_64 native release libraries and ABI metadata; rejects corrupt/malformed archives, v1 signature metadata, v2/v3 signing block and v4 sidecar;
- requires Android SDK apksigner to independently report a recognized **unsigned** verification failure, not arbitrary failure;
- computes SHA-256/size of the exact artifact and verifies the match again after SDK checks;
- generates a closed receipt with exact source SHA, versions, min/target SDK, ABIs, size/hash and `signing=unsigned_verified`, `signed_release=false`, `installable=false`, `signer_authorization=not_configured`. Only the receipt is retained as a CI artifact. No APK bytes, signing inputs or signed package are published.

## Version and future signer input contract

The app version must be stable numeric MAJOR.MINOR.PATCH+BUILD with Android versionCode in range. For a future independently verified prior signed release, the build must strictly increase and semantic version must not go backwards. Qualification without a verified prior records only `initial_owner_signing_approval_required`; this never grants permission to sign.

`verify_signer_input` compares the exact unsigned file bytes, metadata and source against an independently trusted expected receipt and expected version/commit. It is not owner authentication or key custody; a future approved signer must independently authenticate the owner, re-run the SDK identity checks, validate the permanent signing certificate identity, sign only the approved bytes, and then verify exact signed APK package/version/ABI, SHA-256/size/certificate. It must not treat a public CI receipt as authority to sign. No signer, key, credential, secret or delivery endpoint is configured here.

A prior debug APK with the same application ID cannot be updated in place using a different permanent certificate. If a debug installation ever exists on the physical test device, migration of drafts/data needs a separate owner-approved handoff; do not silently uninstall or bypass Android's signature protection. An unsigned qualification artifact is never installable and is not an Aggiorna release.

The owner-private signer and feed plan is separate (PR #13). The first permanent signing setup requires the owner's explicit approval of app-specific key custody/storage; no reuse of other app keys, no public signed artifact, no Windows signature bypass. OTA manifest-last publication follows separate verified signed artifact and owner-private route qualification; online updater remains disabled in this candidate.

Local tool tests use synthetic ZIPs, non-secret versions/identity and signer-result fixtures:
`python3 clients/aivexus_ai_coder/tool/test_qualify_android_unsigned.py`.
The actual CI build uses Android SDK tools and the pinned Flutter release; no physical device test, private signing, publication or running installer.

# Public beta staging (not an updater commissioning or release)

The approved public distribution direction uses the public Pilot repository. The
first candidate is `0.1.1-beta.1+2` after the reviewed pilot `0.1.0+1`. The latter
is a source/QA baseline, **not** a signed-release receipt. The source-stage gate
rejects semantic downgrade and requires build advancement; a later release
promotion must independently check the actual trusted predecessor and current
public release/tag identities. Do not treat missing or unverified remote data as
absence.

Both existing native workflows qualify reviewed PR head or manual default-main
source on standard hosted runners, with read-only repository permission and no
persisted checkout credentials. No private local configuration, model/provider
key, signing key, deployment, release creation, release URL or OTA manifest is
included. No paid provider request is made. The Windows artifact remains clearly
UNSIGNED QA ONLY. Android retains metadata and dependency notices only because
unsigned APKs cannot be installed. The actual APK badging, signature absence,
ABI set, hash and size are independently checked in the runner. Windows checks
Setup's numeric version and runs clean install/launch/reinstall/uninstall in CI,
including exact installed PE ProductVersion consumed by pinned package_info_plus
10.2.2 (version/build are split on '+');
neither check is a two-version physical OTA test.

Expected eventual normal signed release contract (not yet commissioned):
* tag `v0.1.1-beta.1+2`, candidate name `0.1.1-beta.1`, build 2
* signed Android `app-release.apk`, package `dev.aivexus.aivexus_ai_coder`
* trusted Authenticode Windows `AIVEXUS-AI-Coder-0.1.1-beta.1-x64-Setup.exe`,
  same Inno AppId and stable install directory as pilot
* `ai-coder-android-beta.json` and `ai-coder-windows-beta.json` strictly matching
  both verified platform assets and release identity, source commit, signer,
  hash and size. Numeric release/asset identities come from the actual release,
  never a fabricated staging receipt. Both must be coordinated under the same tag.

No established permanent Android certificate or trusted Windows publisher is
proven by this staging. The owner-private signing tool remains interactive and
must not be called in CI. An unsigned Windows TEST distribution would require a
separate reviewed policy/feed; never relabel QA as trusted or bypass OS security.
The native signed OTA policy remains unchanged. No promotion until independently
verified signatures, provenance, immutable release metadata, exact previous
version continuity, real installation/OTA and actual public readback.

## Redistribution checks

The pinned Flutter build produces dependency notices in NOTICES.Z. Both platform
stages require that file and record its SHA256 with the dependency lock digest
and reviewed source commit; the Windows installer includes the entire compiled
Flutter bundle, and Android checks the actual APK's embedded notices. This is
an inventory, not a legal or license clearance. The source repository currently
has no top-level general license; public visibility does not grant a general
license. This change does not assign any license for the owner. Review actual
Flutter SDK/engine and native bundled dependency license obligations, pinned
Library source attribution/terms, and exact Inno Setup version's license before
public promotion. Do not add a license without the owner's decision. See
https://github.com/jrsoftware/issrc/blob/is-7_1_1/license.txt and
https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository.

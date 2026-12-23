# AIVEXUS AI Coder — native client prototype

Independent Flutter application for Android and Windows, with desktop navigation rail and mobile navigation bar. It shares the intended conversation/jobs service with the AIVEXUS Web client, not the existing demo engine. Source only, no release, no signed APK or installer. Local drafts are stored in platform-protected secure storage; no credentials or private repo data are committed or sent anywhere. Up to ten drafts, with explicit deletion, no silent eviction.

The interface displays three separate participant roles: owner, supervisor (Dudù), executor. The actual owner authentication, identity/account binding, shared transcript, job dispatch, and authentic two-way Dudù transport are **not implemented**. Live submit and bridge are disabled. The official ChatGPT link is only an explicit browser fallback, and does not transmit a prompt. The pilot public links and exact commands are historical references only, not a live feed. Never submit private information in the public pilot.

Future contract: owner identity must be verified server-side for each request and repository allowlist; GitHub installation scoped to that repository, no client secrets. Backend persists idempotency key and authenticated participant event ID, thread/repository scope, actor, state, provider/model, job run, PR number, checks/review status, error, and audit provenance. Return owner-scoped events; check identity before display. No user/agent text may override authority. Distinguish draft, queued, sent, verified response and provider run. Local draft is not a remote request. Deduplicate across native/Web sessions. Apply mode authorization and cost cap on server; local mode is only preference. Start exact pilot scope; arbitrary repository task unavailable until separately gated. Never expose the user's ChatGPT cookies or create an invasive device tunnel. No supported native Dudù API transport has been established; future opt-in owner-private service/authorized inbox must verify authentic participant identity and consent.

Build from a fresh directory using pinned Flutter 3.47.5:
- flutter create --platforms android,windows --org dev.aivexus --project-name aivexus_ai_coder --no-pub --empty native
- Overlay this directory's pubspec, lib and test into native; flutter pub get; flutter analyze; flutter test.
- Android CI: flutter build apk --debug. Windows CI: flutter build windows --release.
- Windows release packaging future step: per-user x64 Inno installer tested on a clean Windows runner and signed before release; preserve protected draft storage and update channel. Android release APK must be signed with approved stable key.
- Review/commit dependency lock before release. CI does not publish binaries or invoke provider secrets.

The proposed unsigned Inno Setup recipe is included at installer/setup.iss. Compilation and real installation are still unverified; do not distribute it as a tested installer.

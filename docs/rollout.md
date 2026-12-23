# AIVEXUS shared coder rollout

The owner requests a common coder for all AIVEXUS projects, reachable from GitHub and from a chat-style interface (desktop and mobile). This document is a rollout contract, not an enabled service.

## Routing and cost

- **Risparmio (default)**: entitlement-verified Gemini free, independently verified free NVIDIA Kimi/Nemotron, OpenRouter zero-price Nemotron, Particle-1 and Flint; eligible Copilot is the last fallback.
- **Potenza**: eligible Copilot first, then the same free-provider order.
- Copilot is ineligible until included credits and an independently verified hard spending stop are available, a dedicated fine-grained Copilot Requests token is configured, and the narrowly scoped proposal adapter itself is separately verified. A successful synthetic SDK probe is not proposal verification. No automatic purchase, increase to the owner-approved spending cap, or paid model substitution.
- Save a resumable checkpoint when no authorized provider is available. Do not retry a refusal or permission denial through another provider. A provider with missing gates is reported skipped, not invoked.

## Per-repository commissioning

- Start with a public, narrowly scoped task (Android startup regression) and pin the source snapshot. Only public, non-sensitive source excerpts may be sent to a verified free provider. Do not upload logs, personal data, tokens, private source, or arbitrary issue text. Add private repositories only after provider data policy, exact permissions and access boundaries are verified.
- Register each repository's owner ID, visibility, default branch, allowed path prefixes, protected paths, deterministic test entry points, and required CI gates. Do not copy secrets into source or a public manifest. Deny missing/changed visibility and unknown repositories.
- Proposal: model receives only approved bounded context; no tools, shell, writes, or arbitrary URLs. The provider key is restricted to that job. Validate structured patch against expected base and allowed paths, reject symlinks, workflow and secret/config changes, path traversal, oversized or noncanonical patches.
- Verify on a separate read-only runner with no provider key, using trusted test commands fixed by the repository profile. Publish on a distinct minimal write job only after validation; draft PR on unique branch, no direct default-branch writes, no automatic approval, no release.
- Keep CodeRabbit as separate reviewer. Independent CI and relevant real-device tests remain required. Do not treat AI review as approval.
- Roll out one repository at a time; don't broaden credentials or write defaults in bulk. Existing routines remain untouched until end-to-end commissioning succeeds.

## Chat UI integration contract

Reuse AIVEXUS Web Cantiere and eventually its native AI Orchestrator counterpart. The authenticated owner selects a repository, chooses Risparmio or Potenza, and enters an Italian request (optional dictation). Show persistent job status, selected provider, unavailability/fallback reason, tests, draft PR and CodeRabbit results. Keep a job ID and checkpoint; retry only legitimate transient failures. The browser never receives repository/provider tokens or model-generated executable commands. Server-side owner checks and task-specific permissions are mandatory; tester access is unchanged. The UI initially observes the pilot and must not imply arbitrary tasks are already supported.

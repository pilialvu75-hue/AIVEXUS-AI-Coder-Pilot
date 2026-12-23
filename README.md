# AIVEXUS AI Coder — isolated public pilot

Synthetic example only, deliberately containing a one-line arithmetic bug.
This repository is NOT a production repository or a general-purpose autonomous coder.
It never receives source code, issue descriptions, credentials or logs from other repositories.

Only the repository owner can initiate the exact test command in an issue they own:
```
/ai correggi la somma in demo/calculator.py
```

OpenRouter is restricted to fixed free models (Nemotron, Particle-1, Flint).
NVIDIA Kimi K3.1 Pro/Nemotron and Gemini Helium are optional development-only fallbacks, disabled until their
free-only access has been verified and the owner has stored their keys as Actions
secrets and explicitly set the respective verification variables. Mistral direct
API access is disabled: its Free plan currently does not include API calls.
The configured order is Gemini (only when verified), verified NVIDIA Kimi/Nemotron, then OpenRouter Nemotron, Particle-1 and Flint. Copilot is planned ahead of these routes but stays disabled until included-credit billing and dedicated credentials are verified. No paid overage.
An unavailable/unauthorized provider is skipped as appropriate. Policy refusal,
invalid request, invalid model proposal or unsafe path stops the job. No paid fallback.
The exact command and synthetic fixture only are sent to the provider.
The proposal is validated with a closed Python AST grammar and rebuilt canonically.
The verification job has read-only access and no provider secret. The publisher
revalidates and writes only the fixture into an isolated branch; it opens a draft
PR, never merges, edits workflows, triggers a release, or changes any real project.
Do not enable repository-wide write defaults; the publisher has job-local permissions.
GitHub's setting to allow Actions to open PRs is needed in this sandbox only.
The PR is expected to receive CodeRabbit review, which must be verified separately.

Local tests: `python3 -m unittest discover -s tools -v`.

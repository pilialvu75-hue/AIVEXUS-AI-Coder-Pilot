# AIVEXUS AI Coder — isolated public pilot

Synthetic example only, deliberately containing a one-line arithmetic bug.
This repository is NOT a production repository or a general-purpose autonomous coder.
It never receives source code, issue descriptions, credentials or logs from other repositories.

Only the repository owner can initiate one of these two exact test commands in an issue they own:
```
/ai correggi la somma in demo/calculator.py
/ai-potenza correggi la somma in demo/calculator.py
```

OpenRouter is restricted to fixed free models (Nemotron, Particle-1, Flint).
NVIDIA Kimi K3.1 Pro/Nemotron and Gemini Helium are optional development-only fallbacks, disabled until their
free-only access has been verified and the owner has stored their keys as Actions
secrets and explicitly set the respective verification variables. Mistral direct
API access is disabled: its Free plan currently does not include API calls.
**Risparmio (default, `/ai`)**: Gemini (only when verified), verified NVIDIA Kimi/Nemotron, then OpenRouter Nemotron, Particle-1 and Flint, followed by Groq GPT-OSS 120B, Qwen3.8 27B and GPT-OSS 20B when independently verified, with eligible Copilot last.
**Potenza (`/ai-potenza`)**: eligible Copilot first, then the same deterministic free-provider order.
Copilot remains disabled in both modes because a proposal adapter is not yet installed. A dedicated Copilot Requests token plus independent included-credit, hard-stop and proposal verification gates are required. The manual SDK probe requires both included-credit and hard-stop verification; it does not itself verify the proposal adapter. No new purchases or spending-limit changes.
An unavailable or unconfigured provider is skipped as appropriate. A gated Copilot plan entry is explicitly logged `PROVIDER_SKIPPED`, never as a provider response. Policy refusal,
invalid request, invalid model proposal or unsafe path stops the job. No paid fallback.
The exact command and synthetic fixture only are sent to the provider.
The proposal is validated with a closed Python AST grammar and rebuilt canonically.
The verification job has read-only access and no provider secret. The publisher
revalidates and writes only the fixture into an isolated branch; it opens a draft
PR, never merges, edits workflows, triggers a release, or changes any real project.
The workflow title includes the public source comment ID. Generation appends
GitHub-observed issue/comment/run/attempt IDs and routing mode to the verified
artifact; verification and publishing reject a stale/cross-comment artifact or
mode mismatch, including a re-run attempt. The draft PR contains only the
fixed public comment/run links, base SHA and mode in addition to the existing
safe description. These receipts are inputs for a future owner-only read-only
status reconciler, not proof by themselves of a successful workflow or a
live backend. No new provider, credentials, permissions or transport enabled.
Do not enable repository-wide write defaults; the publisher has job-local permissions.
GitHub's setting to allow Actions to open PRs is needed in this sandbox only.
The PR is expected to receive CodeRabbit review, which must be verified separately.

Local tests: `python3 -m unittest discover -s tools -v`.


### Groq reserve (disabled by default)
The [Free Plan rate limits](https://console.groq.com/docs/rate-limits) list these exact
three model IDs at 100 requests/day, 8K tokens/minute and 200K tokens/day each;
actual account limits and policy may differ. The [billing FAQ](https://console.groq.com/docs/billing-faqs)
requires a payment method for Developer tier, which is not authorized here.
Verify the organization is on Free Plan with no billing enabled, keep it that way,
store the dedicated key only as `GROQ_API_KEY` and set `GROQ_FREE_VERIFIED=true`
only after owner confirmation of that account state. The API key alone is not
evidence of free status. Reset gates if account/key/tier changes. No upgrading,
multiple accounts to evade limits, paid tier or extra purchases.
The owner-only manual workflow **Groq public synthetic qualification** runs one
selected model on a fixed public synthetic arithmetic request through the
[documented chat endpoint](https://console.groq.com/docs/api-reference), with a
20-second network timeout and 1024 completion-token cap. It never writes a proposal,
publishes a PR or passes raw output to logs. After an actual PASS, the owner can
set the corresponding `GROQ_GPT_OSS_120B_VERIFIED`, `GROQ_QWEN_27B_VERIFIED` or
`GROQ_GPT_OSS_20B_VERIFIED` to `true`. No model is assumed qualified. These gates
are independent of any previous provider or old probe. They are manual evidence,
not a real-time billing API; remove them before any paid account change.
Only the exact public fixture is permitted, even in normal pilot routing. No
private source or diagnostics; [Groq data controls](https://console.groq.com/docs/your-data)
describe exceptional inference retention and optional zero-data-retention.
No model-generated command/tool execution. A refusal, invalid schema or unexpected
response stops; only the existing typed availability errors permit a fallback.
The smaller models are reserves, not claims of comparative benchmark superiority.

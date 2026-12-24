# AI Orchestrator owner-bound preparation: offline boundary fixture

Exact GitHub repository verified: `pilialvu75-hue/Ai-orchestrator-riserva`, numeric repository ID 1235011890, owner account ID 277179741, default branch `main`, public repository. This contract does not inherit pilot authority.

`tools/aio_owner_preparation.py` is a standalone deterministic preparation fixture.
It accepts only a UUIDv4 request ID, exact repository name **and numeric ID**,
`refs/heads/main`, exact lowercase full head SHA, a bounded local description,
a mode preference, and the sole `prepare-local-proposal` action. A request digest
binds every field. Trusted server context must independently supply authenticated
owner ID, explicit matching confirmation, scope, timestamp and fresh GitHub
repository/head metadata. The fixture rejects mismatches, stale bases, expired
or implicit confirmation, extra fields, and changed-payload replay. Only a
process-local idempotent receipt is produced. It records no raw prompt and
explicitly says `dispatched=false`, `external_provider_allowed=false`,
`paid_execution_allowed=false`, `remote_write_allowed=false`. Potenza is just
a preference. No provider, GitHub, HTTP, clipboard, disk or credentials are
accessed by the fixture. The tests construct synthetic trusted inputs; they do
not demonstrate real owner identity verification.

## Durable preparation store (offline qualification only)

`tools/aio_durable_preparation.py` implements the preparation-only `prepare()`
entry point with a SQLite receipt and confirmation transaction. The first
successful binding survives broker restart; same-ID changed-payload requests
are rejected even with a freshly valid confirmation. Every replay still needs
fresh trusted owner context and current repository head. The store records only
owner/repo/request IDs, SHA, digest, mode and confirmation/acceptance times; no
raw prompt or credentials. Receipt flags remain false. A configured trusted
POSIX broker must explicitly provision a stable private 0700 directory under
an owner-controlled hierarchy (database 0600, no symlink/hardlink). Missing,
unreadable, malformed selected receipt/schema or rollback state blocks the
request rather than silently reinitializing. Capacity 10,000 is fail-closed;
no automatic eviction or reset, so broker operators need a reviewed retention
policy before production. It is not a distributed journal and cannot guarantee
exactly-once execution of a remote action. No service is commissioned and no
external job is dispatched. Offline tests exercise `prepare()` across restart,
separate process, competing requests and failure cases.

## HTTP boundary qualification (no commissioned listener)

`tools/aio_preparation_http.py` composes the durable preparation journal with
an injected owner confirmation verifier, independent fixed-repository resolver,
and trusted clock. Its only accepted request is a bounded JSON POST to
`/v1/owner-preparation` on an exact loopback Host. The handler rejects
cross-origin/forwarded requests, client-supplied authority fields, duplicate
JSON keys and unsupported framing; no CORS, cookies or prompt/credential
logging. The verifier receives authorization plus the exact digest, never the
raw prompt. The resolver receives no caller-selected repository URL or ref.
Without matching trusted owner confirmation, it is not called. The journal
rechecks the exact repository/current head and atomic binding before a receipt.
Every response remains preparation-only, not a queued/sent/provider-run status.
Unavailable dependencies fail closed with sanitized errors.

Only the offline tests instantiate an ephemeral `HTTPServer` on 127.0.0.1
using synthetic verifier/repository data and a temporary real SQLite store.
They exercise actual HTTP request/response and restarting the server. No
listener constructor, native endpoint, authentication implementation,
production key, GitHub API calls, dispatch or installation is provided.
The authenticated existing Web jobs route is restricted to the synthetic
pilot and its dispatch credential remains uncommissioned; native only opens
its browser link. Neither is authority for this new scope. The native/client
submit action remains disabled until an approved owner-verified service and
repository-specific permissions are genuinely commissioned.

## Activation prerequisites (not implemented)

1. Establish a commissioned owner-authenticated server route scoped to this
   repository ID and principal, without trusting user-supplied identity,
   role, repo, confirmation or timestamps. Existing Web owner access does
   not by itself prove a GitHub account binding. Verify the actual owner ID
   server-side. The existing pilot-only route and synthetic workflows remain
   unchanged.
2. On explicit user confirmation, verify the exact request digest with an
   authentic owner session and CSRF protections; generate the confirmation
   timestamp at the server. Fetch current repository metadata and exact
   `refs/heads/main` independently via a scoped, approved GitHub connection.
   An expected head from the client is never proof.
3. Commission and integrate the qualified durable receipt store into the
   owner-authenticated server boundary with a private, persistent directory,
   trusted clock, recovery/retention policy and explicit deployment checks.
   No remote dispatch reservation or reconciliation is implemented; any job
   transition must be separately reviewed and tested for retries and uncertain
   outcomes. Redact raw prompt and credentials from logs.
4. Any actual job, PR, model call, helper installation or token permissions
   requires separate reviewed implementation and commissioning. Distinguish
   local preparation from queued/sent/provider-run status. Never use the
   synthetic calculator workflow for this repository. Require reviewed
   allowlisted input, explicit external-content authorization, a proven
   zero-cost/zero-overage provider route and constrained GitHub permissions
   before enabling any remote path. Do not enable automatic merge or broaden
   repo access as a side effect. A public Issues page is manual navigation,
   not authorization to disclose local text.
5. Participant chat with a locally paired AI Orchestrator instance is a
   separate protocol and consent, not a credential or permission for GitHub
   repository execution.

Run offline: `python3 -m unittest discover -s tools -p test_aio_owner_preparation.py -v`.
The existing Pilot offline CI discovers this fixture and tests without live
credentials or network dispatch. No deployment, new service, wrapper workflow,
provider invocation, new permission or release is included.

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
3. Replace the test journal with a private authenticated durable transaction
   keyed by owner/repository/request ID. Persist the confirmation receipt in
   the same transaction, bound to the digest, and ensure replay never causes
   another job. This fixture is not durable and cannot be deployed as a
   production dispatcher. Redact raw prompt and credentials from logs.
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

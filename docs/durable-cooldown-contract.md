# Persistent cooldown storage contract (offline candidate)

Canonical code lives in the central **AIVEXUS-AI-Coder-Pilot** repository.
This candidate does not change the live router, issue workflows, credentials or
the existing shared offline proposal/repair core.

## What is actually implemented

`tools/durable_cooldown.py` is an owner-private, single-host SQLite reference
store. An administrator explicitly provisions a new database in a dedicated
0700 directory; the database is 0600. Ordinary reads/updates never implicitly
create or reset it. State is exactly a fixed schema/version, UTC high-water mark
and per-allowlisted provider route typed status, observation and expiry seconds.
No API keys, repository contents, issue prompts, account IDs, response bodies,
error strings or logs are stored. No model is called.

Every eligibility or update operation acquires a bounded serialized SQLite
transaction (`BEGIN IMMEDIATE`, 5s lock timeout) and validates all records.
Rate-limit = 300s default, temporary availability = 60s default; a typed bounded
retry-after can extend them up to 3600s. Racing updates preserve the longer
deadline; a racing READY cannot clear a cooldown. Expired records are pruned.
A corrupted/missing/unavailable database or backwards UTC clock is a terminal
error, not an empty state that would enable fallbacks. Each operation also tracks
its local monotonic clock and rejects abrupt forward UTC jumps during that
operation. Monotonic time is not comparable across separate hosts/processes:
cross-restart expiry depends on the trusted broker's synchronized UTC clock.
Unexpected clock changes or state recovery require administrator intervention.
A policy refusal is terminal for the current routing operation and is **never**
recorded as provider outage; it does not permit a fallback.

The client receives only the closed eligible provider IDs from an already
authorized route plan. The class's allowlist is not a remote access control
mechanism. The caller must enforce existing verification/free-only/model gates
before constructing it, and must classify errors from trusted structured
transport status, never from a model's prose. Positive results are per-provider
readiness, not account credit verification.

## GitHub Actions / reusable workflow integration (not enabled)

Hosted Actions runners are disposable: SQLite on a hosted runner cannot be
shared by later jobs. GitHub cache entries are immutable by key; restore prefixes,
branch scope, races and eviction make them unsuitable as authoritative mutable
cooldown state. Artifacts expire and are snapshots, and a public repository
branch would require broad contents-write and expose provider usage metadata.
Do not use these as a live distributed state store.

The future central broker can host this SQLite store on its **own persistent,
owner-private trusted disk**, with serialized server-side operations, and only
the existing closed pilot repo/profile allowed initially. No external service,
runner or persistent storage is provisioned in this PR. No new access,
GitHub write token or cost is authorized by this design.

A production reusable workflow would, after explicit broker setup/review:
1. Invoke an immutable reviewed central workflow with a fixed repo/task/mode
   contract; caller repository ID, owner, event/ref and workflow identity
   validated against an explicit server-side allowlist. No arbitrary prompts,
   caller-supplied state paths, API URLs or repository IDs as authority.
2. Use a short-lived identity (e.g. GitHub Actions OIDC with narrowly scoped
   `id-token: write` only for an isolated broker request job), verified by the
   broker for issuer, audience, expiry, subject, repository ID, allowed workflow
   and immutable reference. Require authenticated owner-authorized dispatch;
   do not inherit secrets or grant repo-write for state updates. OIDC setup and
   actual authorization checks are **not implemented** here.
3. Broker computes eligible routes from its authorized free/model gates,
   reads/updates only this central namespace and exposes typed availability
   outcomes. Authentication/storage unavailable -> stop, never bypass. Limit
   calls, do not trust unverified caller-provided error categories, retry logs,
   or model output to modify cooldowns. No provider secret in caller UI or state.
4. Only typed temporary/rate-limit outcomes may update persistent state.
   Policy refusal, invalid content, invalid request and unclassified errors
   terminate a request. Concurrent requests already admitted may still be
   in flight; this store is cooldown state, **not** a distributed API quota or
   concurrency reservation system. For strict admission use broker-side
   serialization/reservations in a separate reviewed change.
5. Qualification must prove real cross-run persistence and authenticated
   least-privilege denial with two independent workflow executions against
   the actual configured broker before calling the feature live. Until then,
   the existing per-run cooldown behavior and routing modes remain unchanged.

## Offline verification

`python3 -B -m unittest discover -s tools -p test_durable_cooldown.py -v`

The PR's dedicated read-only Actions job exercises actual disposable temporary
files, independent process reads, concurrent SQLite transactions, expiry, clock
rollback, refusal, malformed/unknown state and symlink protection. This validates
storage semantics on a single trusted host, not remote OIDC or cross-repository
deployment. Existing `bounded_repair` already emits only a fixed feedback code
and integer attempt; no raw logs enter its retry loop, so no additional free-text
sanitizer is needed in this candidate. No causal claim is made about prior
provider refusals.

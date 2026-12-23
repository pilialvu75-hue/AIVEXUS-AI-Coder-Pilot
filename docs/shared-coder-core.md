# Shared AI Coder foundations (offline pilot)

This is the reusable-workflow and safety primitive candidate, not an enabled
multi-repository service. It intentionally does not modify the existing arithmetic
pilot, provider router, Copilot SDK integration or the real Android startup proposal.

## What is testable now

- `shared-pilot-dispatch.yml` is a tiny owner-only manual entry calling
  `shared-synthetic-coder.yml` in the same repository/commit. Scope is the exact
  public pilot repository/name/ID, owner ID, main ref and one of two fixed synthetic
  task IDs. Both the workflow condition and Python entrypoint verify this. No
  API keys, inherited secrets, arbitrary prompts, provider SDK or write-capable
  GitHub token. The mode value is validated but **does not select a live model**.
- A proposal is strict JSON with exactly `base_commit` (40-char SHA),
  `base_sha256` (UTF-8 source digest), `path`, `search`, and `replace`.
  Only `demo/calculator.py` is allowlisted. UTF-8 LF, size caps, duplicate key
  rejection, unique match including overlapping matches, stale base/source
  rejection, descriptor-relative no-follow workspace reads. Only a proposed
  string is returned; the workspace is not written or candidate code executed.
- Separate generation and verification runners carry no provider secrets.
  The latter rechecks the owner, commit, file, patch grammar, independent
  arithmetic result, and deterministic fixture metadata. The only persisted
  output is an ephemeral bounded synthetic JSON artifact (one day retention).
  No PR creation, direct commits, releases, merge or deployment.
- Bounded self-repair has one initial proposal and at most **two** repairs.
  The trusted verifier returns typed PASS/FAIL, and the callback receives only
  fixed `TEST_FAILED` and an integer attempt index, never raw logs, exception
  messages or tool commands. Invalid proposal/refusal/unknown result stops;
  it is not retried. Exhaustion stays failed and no publish occurs.
- The second explicitly selected task `synthetic-review-addition` exercises
  independent review and a tested repair using a deterministic mock finding,
  not a live CodeRabbit comment. A review is not an approval or instruction
  to execute arbitrary code.
- Per-run in-memory cooldown records only stable typed rate-limit or temporary
  availability statuses. Default cooldowns: 300 s and 60 s respectively,
  bounded at 3600 s. A provider in cooldown cannot be cleared early. Refusal
  ends routing rather than trying another provider. No shared cache, state
  branch or persistent provider quota claim.

## Follow-on integration (not enabled here)

1. After this candidate and the separate priority-router changes are reviewed,
   the central workflow can be reused with an immutable full commit SHA (rather
   than a moving branch) and a small caller. A future caller MUST have its own
   exact owner/repo/visibility/allowed-task profile; it cannot use this pilot
   profile to target another repository; adding names to an input field cannot
   authorize them. No bulk scope expansion or `secrets: inherit`.
2. Connect bounded proposal and cooldown to qualified free provider routes with
   explicit no-spend/privacy gates. `risparmio` (default): free routes first;
   `potenza`: authorized/available Copilot first, free fallbacks. Code here does
   not activate Copilot or infer budget availability. A persisted cooldown
   requires separate authenticated state, validated TTL and safe retry semantics.
3. For each allowed real task, add exact immutable base + allowed source/target
   path and trusted test profile. Run proposed code only in a dedicated isolated
   test runner without credentials or repository write permissions. After an
   independently validated proposal, a different narrowly scoped publisher may
   open a draft PR. Never execute arbitrary model-generated commands,
   modify workflows/secrets through a generated patch, directly push to main,
   approve or merge blindly. Failed validation/refusal cannot publish.
4. Any future CodeRabbit repair must be owner-triggered, scoped to an existing
   allowlisted PR/head, treat review text as untrusted data and independently
   verify its claim before proposing another bounded patch. A new review and
   independent CI are needed; never mark a review resolved based on a model
   claim. No automatic application of review comments.
5. The private Web/Cantiere interface can request a scoped task and mode via an
   owner-authenticated backend; keep repository/provider tokens off the browser,
   give the backend idempotency and job checkpoints, and show unavailable
   providers honestly. This candidate has no backend or UI dispatch.

## Verification

`python3 -B -m unittest discover -s tools -p test_reusable_core.py -v`

The PR workflow additionally tests real checkout reads, file/directory symlink
rejection and both synthetic CLI entrypoints with a controlled simulated owner
dispatch, no keys. The manual workflow is for the known uncorrected fixture on
main only; if that fixture changes, it stops until explicitly revised. Nothing
is sent to an AI provider by these workflows.

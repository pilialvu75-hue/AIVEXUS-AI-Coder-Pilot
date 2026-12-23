# First real task: Android startup review (proposal only)

Status: **disabled / draft**. No live provider request made. This extends the synthetic pilot
to one manually reviewed public-source-only task; it is not a general autonomous coder.

The source is `pilialvu75-hue/Ai-orchestrator-riserva` at commit
`5c0d6a9d5a286b700bbb8bfb146688841f8b03ed` (merge of #1502).
That PR retained the important readiness barrier, avoids duplicate successful Android local-runtime
startup validation, measures fixed boot phases and projects only closed numeric receipts.
The remaining startup regression cannot be diagnosed confidently without timing evidence.

There are eleven exact line excerpts from six public Dart files. The manifest in
`tools/startup_proposal.py` pins the revision, checks full Git blob digests, verifies SHA-256
of every excerpt, and rejects unexpected paths, revisions, context schema or size. Only the
warmup and diagnostic-service excerpts are eligible for suggested text edits. Main boot,
legal gate, service order and other-platform splash behavior are read-only context; no
device diagnostics, user text, model config, credential values, or private repository are input.
A fresh check also stops inference if the source is no longer public.
No clone, no checkout of Orchestrator, no input fields, no arbitrary prompts or repository URLs.

The workflow is called Android startup public-source proposal. It is manual-only on the
pilot main branch, owner-authorized and additionally gated by `STARTUP_PROPOSAL_VERIFIED=true`.
Do NOT set the flag until the PR is independently reviewed and the provider routes are verified
for this explicitly public-development input. Prefer merging priority-router PR #3 before
activating this workflow. The router used is the exact pilot main version at dispatch; the current
Copilot connection is not yet a routed provider. Neither the workflow nor the code changes
the existing provider flags or secrets.

Two read-only jobs separate collection from inference; provider credentials appear only in the
proposal step. Transport/quota availability uses the existing bounded free fallback; policy
refusal stays terminal. The structured proposal is checked against the pinned source ranges,
including exact before lines, bounded replacements, no overlapping edits, and evidence references.
An empty edit list is a valid result when measurement is still needed. The result is a short-lived
artifact `startup-proposal-UNTESTED`, not a patch applied to a repository. There is deliberately
no write permission, merge, CI execution of model-generated code, shell execution from the model
or direct request to a target repository. Any result must be reviewed and reproduced before
a separate ordinary code PR with trusted tests, CI and S24 collaudo; source base must be current.

Offline unit tests: `python3 -m unittest discover -s tools -v`.
For a live collaudo, after approval of the source/provider boundary and verifying current
free entitlements, the owner can explicitly enable the flag and manually dispatch once.
Review the artifact without treating model text as instructions. A failed provider request
must not trigger automatic workflow retries.

"""Offline owner-bound AI Orchestrator proposal preparation.

This module deliberately has NO authentication, HTTP, GitHub client, provider,
credentials, persistence or dispatch implementation. VerifiedOwnerAction and
TrustedRepository MUST come from a separately commissioned server boundary
that verifies the authenticated owner, explicit confirmation and GitHub
metadata. They MUST NOT be deserialized from a client request. The in-memory
journal is a fixture, not a production idempotency store.
"""
from dataclasses import dataclass
import hashlib
import json
import re
from threading import Lock
from uuid import UUID

REPOSITORY = "pilialvu75-hue/Ai-orchestrator-riserva"
REPOSITORY_ID = 1235011890
OWNER_ID = 277179741
REF = "refs/heads/main"
SCOPE = "prepare-local-proposal"
MAX_CONFIRMATION_AGE = 300
_FIELDS = {"request_id", "repository", "repository_id", "ref", "base_sha",
           "prompt", "mode", "action"}


class GateError(ValueError):
    """Reject without returning caller-controlled prompt or credentials."""


def _check_request(body):
    if type(body) is not dict or set(body) != _FIELDS:
        raise GateError("request schema mismatch")
    if body["repository"] != REPOSITORY or type(body["repository_id"]) is not int or body["repository_id"] != REPOSITORY_ID:
        raise GateError("repository not allowlisted")
    if body["ref"] != REF or body["action"] != SCOPE:
        raise GateError("ref or action not allowlisted")
    if not isinstance(body["base_sha"], str) or not re.fullmatch(r"[a-f0-9]{40}", body["base_sha"]):
        raise GateError("invalid base")
    if not isinstance(body["request_id"], str):
        raise GateError("invalid request ID")
    try:
        request_uuid = UUID(body["request_id"])
    except (ValueError, AttributeError):
        raise GateError("invalid request ID") from None
    if request_uuid.version != 4 or str(request_uuid) != body["request_id"]:
        raise GateError("invalid request ID")
    prompt = body["prompt"]
    if not isinstance(prompt, str) or not prompt.strip() or len(prompt) > 2000 or "\x00" in prompt:
        raise GateError("invalid local prompt")
    try:
        prompt.encode("utf-8")
    except UnicodeEncodeError:
        raise GateError("invalid local prompt") from None
    if body["mode"] not in ("risparmio", "potenza"):
        raise GateError("invalid mode preference")


def request_digest(body):
    """Canonical digest to present to the separate explicit confirmation flow."""
    _check_request(body)
    canonical = json.dumps(body, sort_keys=True, ensure_ascii=False,
                           separators=(",", ":"), allow_nan=False).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


@dataclass(frozen=True)
class VerifiedOwnerAction:
    # Construct only from trusted authenticated server context.
    principal_id: int
    repository_id: int
    scope: str
    confirmed_digest: str
    confirmed_at: int
    explicit_confirmation: bool


@dataclass(frozen=True)
class TrustedRepository:
    # Construct only from fresh authenticated GitHub response in the backend.
    repository: str
    repository_id: int
    owner_id: int
    ref: str
    head_sha: str
    archived: bool


@dataclass(frozen=True)
class PreparationReceipt:
    request_id: str
    repository_id: int
    base_sha: str
    digest: str
    mode_preference: str
    state: str = "local-proposal-prepared"
    dispatched: bool = False
    external_provider_allowed: bool = False
    paid_execution_allowed: bool = False
    remote_write_allowed: bool = False


def validate_preparation(body, *, owner_action, repo, trusted_now):
    """Validate trusted boundary arguments and return immutable candidate receipt."""
    # Copy the strict scalar request to avoid mutable-caller TOCTOU.
    if type(body) is not dict:
        raise GateError("request schema mismatch")
    body = body.copy()
    digest = request_digest(body)
    if not isinstance(owner_action, VerifiedOwnerAction):
        raise GateError("verified owner action required")
    if type(owner_action.principal_id) is not int or owner_action.principal_id != OWNER_ID:
        raise GateError("owner required")
    if type(owner_action.repository_id) is not int or owner_action.repository_id != REPOSITORY_ID or owner_action.scope != SCOPE:
        raise GateError("owner scope mismatch")
    if owner_action.explicit_confirmation is not True or owner_action.confirmed_digest != digest:
        raise GateError("explicit matching confirmation required")
    if type(trusted_now) is not int or type(owner_action.confirmed_at) is not int or not 0 <= trusted_now - owner_action.confirmed_at <= MAX_CONFIRMATION_AGE:
        raise GateError("confirmation expired or invalid")
    if not isinstance(repo, TrustedRepository) or repo.repository != REPOSITORY or type(repo.repository_id) is not int or repo.repository_id != REPOSITORY_ID or type(repo.owner_id) is not int or repo.owner_id != OWNER_ID or repo.ref != REF or repo.archived is not False:
        raise GateError("trusted repository mismatch")
    if repo.head_sha != body["base_sha"]:
        raise GateError("stale or mismatched base")
    return PreparationReceipt(
        request_id=body["request_id"],
        repository_id=REPOSITORY_ID,
        base_sha=body["base_sha"],
        digest=digest,
        mode_preference=body["mode"],
    )


class PreparationJournal:
    """Process-local test journal. Does not persist prompts or run any action."""
    def __init__(self):
        self._receipts = {}
        self._lock = Lock()

    def prepare(self, body, *, owner_action, repo, trusted_now):
        receipt = validate_preparation(body, owner_action=owner_action,
                                       repo=repo, trusted_now=trusted_now)
        key = (OWNER_ID, REPOSITORY_ID, receipt.request_id)
        with self._lock:
            previous = self._receipts.get(key)
            if previous is not None:
                if previous.digest != receipt.digest:
                    raise GateError("request ID already bound")
                return previous
            self._receipts[key] = receipt
            return receipt

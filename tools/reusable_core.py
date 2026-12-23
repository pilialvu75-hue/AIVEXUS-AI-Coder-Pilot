"""Offline-only reusable AI Coder primitives for the public calculator pilot.

No API client, arbitrary shell, repository write, or access to provider secrets.
All proposals and reviewer inputs are data, and no proposed code is executed.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import time
from enum import Enum
from pathlib import Path, PurePosixPath

REPO = "pilialvu75-hue/AIVEXUS-AI-Coder-Pilot"
REPO_ID = 1508533537
OWNER = 277179741
TASKS = frozenset({"synthetic-addition", "synthetic-review-addition"})
MODES = frozenset({"risparmio", "potenza"})
TARGET = "demo/calculator.py"
ALLOWED_PATHS = frozenset({TARGET})
MAX_SOURCE = 16384
MAX_BLOCK = 4096
MAX_JSON = 16384
MAX_REPAIRS = 2
PROVIDERS = frozenset({
    "copilot", "gemini", "nvidia-nemotron", "openrouter-nemotron",
    "openrouter-particle", "openrouter-flint",
})


class Rejected(ValueError):
    """Invalid or unsafe input; stop rather than fallback."""


def require(condition):
    if not condition:
        raise Rejected("proposal rejected")


def hash_text(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def valid_commit(commit):
    return isinstance(commit, str) and re.fullmatch(r"[a-f0-9]{40}", commit) is not None


def canonical_path(path):
    require(type(path) is str and path in ALLOWED_PATHS)
    require(not path.startswith("/") and "\\" not in path and
            PurePosixPath(path).as_posix() == path)
    require(all(part not in ("", ".", "..") for part in path.split("/")))
    return path


def checked_text(text, limit, *, nonempty=False):
    require(type(text) is str)
    try:
        # CR and surrogate codepoints are deliberately rejected; input is exact UTF-8 LF.
        size = len(text.encode("utf-8"))
    except UnicodeError:
        raise Rejected("invalid text") from None
    require(size <= limit and (not nonempty or size > 0) and
            all(ord(c) >= 32 or c in "\n\t" for c in text) and "\x7f" not in text)
    return text


def unique_object(items):
    result = {}
    for key, value in items:
        require(key not in result)
        result[key] = value
    return result


def decode(raw):
    checked_text(raw, MAX_JSON, nonempty=True)
    try:
        return json.loads(raw, object_pairs_hook=unique_object,
                          parse_constant=lambda _: require(False))
    except (ValueError, RecursionError):
        raise Rejected("invalid JSON") from None


def authorize(event, *, repo, repo_id, actor_id, ref, event_name, commit, task, mode):
    """Use authoritative Actions context and matching dispatch payload, never a prompt."""
    require(repo == REPO and repo_id == str(REPO_ID) and actor_id == str(OWNER)
            and ref == "refs/heads/main" and event_name == "workflow_dispatch"
            and valid_commit(commit) and type(task) is str and task in TASKS
            and type(mode) is str and mode in MODES)
    require(type(event) is dict)
    repository, sender, inputs = event.get("repository"), event.get("sender"), event.get("inputs")
    require(type(repository) is dict and type(sender) is dict and type(inputs) is dict)
    owner = repository.get("owner")
    require(type(owner) is dict and type(owner.get("id")) is int and owner["id"] == OWNER)
    require(repository.get("full_name") == REPO and type(repository.get("id")) is int
            and repository["id"] == REPO_ID and repository.get("private") is False
            and type(sender.get("id")) is int and sender["id"] == OWNER
            and inputs.get("task") == task and inputs.get("mode") == mode)


def read_source(root, path):
    """Read the fixed allowlisted file only; reject symlinks at every path segment."""
    path = canonical_path(path)
    dir_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    # Open a fixed, trusted workspace and then traverse actual directory descriptors.
    try:
        fd = os.open(root, dir_flags)
    except OSError:
        raise Rejected("workspace rejected") from None
    try:
        for folder in path.split("/")[:-1]:
            child = os.open(folder, dir_flags, dir_fd=fd)
            os.close(fd)
            fd = child
        file_fd = os.open(path.split("/")[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK,
                          dir_fd=fd)
        try:
            require(stat.S_ISREG(os.fstat(file_fd).st_mode))
            with os.fdopen(file_fd, "rb", closefd=False) as handle:
                data = handle.read(MAX_SOURCE + 1)
            require(len(data) <= MAX_SOURCE)
            return checked_text(data.decode("utf-8"), MAX_SOURCE, nonempty=True)
        finally:
            os.close(file_fd)
    except (OSError, UnicodeError):
        raise Rejected("workspace rejected") from None
    finally:
        os.close(fd)


def apply_patch(proposal, *, base_commit, source):
    """Exactly one SEARCH/REPLACE against the expected immutable base; no file writes."""
    require(type(proposal) is dict and set(proposal) == {
        "base_commit", "path", "base_sha256", "search", "replace",
    })
    require(valid_commit(base_commit) and proposal["base_commit"] == base_commit)
    canonical_path(proposal["path"])
    checked_text(source, MAX_SOURCE, nonempty=True)
    require(proposal["base_sha256"] == hash_text(source))
    search = checked_text(proposal["search"], MAX_BLOCK, nonempty=True)
    replace = checked_text(proposal["replace"], MAX_BLOCK)
    require(search != replace)
    first = source.find(search)
    # Search again starting at the next character, including overlapping matches.
    require(first >= 0 and source.find(search, first + 1) == -1)
    result = source[:first] + replace + source[first + len(search):]
    return checked_text(result, MAX_SOURCE, nonempty=True)


class TestResult(Enum):
    PASS = "PASSED"
    FAIL = "FAILED_TESTS"


def synthetic_test(candidate):
    """Trusted arithmetic verifier. Never imports, evals, or executes candidate code."""
    known = {
        "def add(a, b):\n    return a + b\n": lambda a, b: a + b,
        "def add(a, b):\n    return a - b\n": lambda a, b: a - b,
        "def add(a, b):\n    return a * b\n": lambda a, b: a * b,
    }
    require(candidate in known)
    op = known[candidate]
    got = all(op(a, b) == expected
              for a, b, expected in ((2, 3, 5), (-4, 8, 4), (0, 0, 0), (-5, -1, -6)))
    return TestResult.PASS if got else TestResult.FAIL


def bounded_repair(propose, test, *, base_commit, source, review=False):
    """At most one initial attempt and two test-failure repairs.

    Invalid proposals, unexpected test results, exceptions and refusals terminate.
    The proposer sees only fixed feedback codes and the attempt index, no raw logs.
    """
    require(type(review) is bool)
    feedback = {"code": "INDEPENDENT_REVIEW_WRONG_OPERATOR" if review else "INITIAL",
                "attempt": 0}
    for attempt in range(MAX_REPAIRS + 1):
        proposal = propose(dict(feedback))
        candidate = apply_patch(proposal, base_commit=base_commit, source=source)
        verdict = test(candidate)
        require(type(verdict) is TestResult)
        if verdict is TestResult.PASS or attempt == MAX_REPAIRS:
            return {"proposal": proposal, "result": verdict.value, "repair_attempts": attempt}
        feedback = {"code": "TEST_FAILED", "attempt": attempt + 1}
    raise AssertionError("bounded loop")


class ProviderStatus(Enum):
    READY = "ready"
    RATE_LIMITED = "rate_limited"
    TEMPORARY = "temporary"
    REFUSED = "refused"


class CircuitBreaker:
    """Only per-run in-memory cooldown; provider-specific, no shared cache or state writes."""
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.until = {}
        self.terminal = False

    def eligible(self, provider):
        require(type(provider) is str and provider in PROVIDERS and not self.terminal)
        return self.clock() >= self.until.get(provider, 0)

    def record(self, provider, status, retry_after=None):
        require(type(provider) is str and provider in PROVIDERS and
                type(status) is ProviderStatus and not self.terminal)
        require(self.eligible(provider))
        if status is ProviderStatus.REFUSED:
            # Do not retry policy/refusal by moving to another provider.
            self.terminal = True
            raise Rejected("provider refused")
        if status is ProviderStatus.READY:
            self.until.pop(provider, None)
            return
        require(retry_after is None or type(retry_after) is int)
        # Stable rate/temporary statuses only, no heuristics on response/error text.
        default = 300 if status is ProviderStatus.RATE_LIMITED else 60
        duration = default if retry_after is None else min(3600, max(default, retry_after))
        deadline = self.clock() + duration
        self.until[provider] = max(deadline, self.until.get(provider, 0))


def fixture_propose(base_commit, source, feedback):
    """Deterministic mock only. No model, review bot, credentials, or network."""
    require(source == "def add(a, b):\n    return a - b\n")
    require(set(feedback) == {"code", "attempt"} and feedback["code"] in
            {"INITIAL", "TEST_FAILED", "INDEPENDENT_REVIEW_WRONG_OPERATOR"})
    # Initial arithmetic proposal intentionally fails, then fixed deterministic retry.
    operator = "*" if feedback["code"] == "INITIAL" else "+"
    return {"base_commit": base_commit, "path": TARGET, "base_sha256": hash_text(source),
            "search": "return a - b", "replace": "return a " + operator + " b"}


def generate_artifact(task, mode, base_commit, source):
    require(task in TASKS and mode in MODES)
    review = task == "synthetic-review-addition"
    # The mock reviewer must independently establish that the known fixture fails.
    if review:
        require(synthetic_test(source) is TestResult.FAIL)
    result = bounded_repair(
        lambda feedback: fixture_propose(base_commit, source, feedback),
        synthetic_test, base_commit=base_commit, source=source, review=review)
    return {"version": 1, "task": task, "mode": mode, "base_commit": base_commit,
            "review": "mock-independent-check" if review else "not-requested", **result}


def verify_artifact(artifact, task, mode, base_commit, source):
    """Revalidate independently in a separate read-only/no-secret job."""
    require(type(artifact) is dict and set(artifact) == {
        "version", "task", "mode", "base_commit", "review",
        "proposal", "result", "repair_attempts",
    })
    require(type(artifact["version"]) is int and artifact["version"] == 1
            and artifact["task"] == task and artifact["mode"] == mode
            and artifact["base_commit"] == base_commit
            and artifact["review"] == ("mock-independent-check" if task == "synthetic-review-addition"
                                      else "not-requested")
            and type(artifact["repair_attempts"]) is int
            and 0 <= artifact["repair_attempts"] <= MAX_REPAIRS)
    candidate = apply_patch(artifact["proposal"], base_commit=base_commit, source=source)
    verdict = synthetic_test(candidate)
    require(artifact["result"] == verdict.value)
    # For the current deterministic mock, all metadata and patch must match
    # the independently regenerated result, not a producer-supplied claim.
    require(artifact == generate_artifact(task, mode, base_commit, source))
    return verdict


def main():
    command, artifact_name = sys.argv[1:]
    env = os.environ
    task, mode, base_commit = env["SHARED_TASK"], env["SHARED_MODE"], env["GITHUB_SHA"]
    event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
    authorize(event, repo=env["GITHUB_REPOSITORY"], repo_id=env["GITHUB_REPOSITORY_ID"],
              actor_id=env["GITHUB_ACTOR_ID"], ref=env["GITHUB_REF"],
              event_name=env["GITHUB_EVENT_NAME"], commit=base_commit, task=task, mode=mode)
    actual = subprocess.check_output(["git", "rev-parse", "--verify", "HEAD"], text=True).strip()
    require(actual == base_commit)
    source = read_source(Path.cwd(), TARGET)
    artifact = Path(artifact_name)
    if command == "generate":
        # Exclusive creation; artifact path comes from fixed workflow runner temp only.
        with artifact.open("x", encoding="utf-8") as handle:
            json.dump(generate_artifact(task, mode, base_commit, source), handle)
    elif command == "verify":
        # Bounded read; do not follow a symlink, even for the downloaded artifact.
        fd = os.open(artifact, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        try:
            require(stat.S_ISREG(os.fstat(fd).st_mode))
            with os.fdopen(fd, "rb", closefd=False) as handle:
                raw = handle.read(MAX_JSON + 1)
        finally:
            os.close(fd)
        require(len(raw) <= MAX_JSON)
        result = verify_artifact(decode(raw.decode("utf-8")), task, mode, base_commit, source)
        print("SHARED_OFFLINE_VERDICT", result.value)
        require(result is TestResult.PASS)
    else:
        raise Rejected("unknown command")


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print("Shared pilot stopped safely:", type(error).__name__, file=sys.stderr)
        sys.exit(1)

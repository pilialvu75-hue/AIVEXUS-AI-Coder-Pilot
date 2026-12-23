"""Deterministic tests for the reusable, no-provider pilot."""
import copy
import errno
import io
import stat
from types import SimpleNamespace
import json
import os
import unittest
from pathlib import Path
from unittest.mock import patch, call

import reusable_core as core

BASE = "a" * 40
SOURCE = "def add(a, b):\n    return a - b\n"
GOOD = "def add(a, b):\n    return a + b\n"


def proposal(source=SOURCE, search="return a - b", replace="return a + b"):
    return {"base_commit": BASE, "path": core.TARGET, "base_sha256": core.hash_text(source),
            "search": search, "replace": replace}


class AuthTest(unittest.TestCase):
    def setUp(self):
        self.event = {"repository": {"full_name": core.REPO, "id": core.REPO_ID,
                                     "owner": {"id": core.OWNER}, "private": False},
                      "sender": {"id": core.OWNER},
                      "inputs": {"task": "synthetic-addition", "mode": "risparmio"}}
        self.ctx = {"repo": core.REPO, "repo_id": str(core.REPO_ID), "actor_id": str(core.OWNER),
                    "ref": "refs/heads/main", "event_name": "workflow_dispatch", "commit": BASE,
                    "task": "synthetic-addition", "mode": "risparmio"}

    def test_owner_dispatch(self):
        core.authorize(self.event, **self.ctx)

    def test_potenza_mode_valid_but_mock_only(self):
        self.ctx["mode"] = self.event["inputs"]["mode"] = "potenza"
        core.authorize(self.event, **self.ctx)

    def test_other_repo_visibility_sender_and_missing_owner(self):
        for key, value in (("id", 1), ("full_name", "fork/repo"), ("owner", {}),
                           ("private", True), ("private", None)):
            event = copy.deepcopy(self.event)
            event["repository"][key] = value
            with self.subTest(key=key, value=value), self.assertRaises(core.Rejected):
                core.authorize(event, **self.ctx)
        self.event["sender"]["id"] = 1
        with self.assertRaises(core.Rejected):
            core.authorize(self.event, **self.ctx)

    def test_other_context_branch_event_actor_or_task(self):
        for key, value in (("repo", "fork/repo"), ("repo_id", "1"), ("actor_id", "1"),
                           ("ref", "refs/heads/feature"), ("event_name", "issue_comment"),
                           ("commit", "main"), ("task", "freeform prompt"), ("mode", "other")):
            with self.subTest(key=key), self.assertRaises(core.Rejected):
                core.authorize(self.event, **{**self.ctx, key: value})

    def test_input_mismatch_even_if_mode_valid(self):
        self.event["inputs"]["mode"] = "potenza"
        with self.assertRaises(core.Rejected):
            core.authorize(self.event, **self.ctx)


class PatchTest(unittest.TestCase):
    def test_exact_unique_change(self):
        self.assertEqual(core.apply_patch(proposal(), base_commit=BASE, source=SOURCE), GOOD)

    def test_stale_commit_or_file(self):
        with self.assertRaises(core.Rejected):
            core.apply_patch(proposal(), base_commit="b" * 40, source=SOURCE)
        with self.assertRaises(core.Rejected):
            core.apply_patch(proposal(), base_commit=BASE, source=SOURCE + "\n")

    def test_allowlist_traversal_and_workflow(self):
        for bad in ("../demo/calculator.py", "/demo/calculator.py", "demo/../demo/calculator.py",
                    ".github/workflows/ai.yml", "demo//calculator.py", "demo\\calculator.py"):
            with self.subTest(bad=bad), self.assertRaises(core.Rejected):
                core.apply_patch({**proposal(), "path": bad}, base_commit=BASE, source=SOURCE)

    def test_multiple_or_overlapping_matches(self):
        for source, search in (("hello hello", "hello"), ("aaa", "aa"), ("abc", "bcd")):
            with self.subTest(source=source), self.assertRaises(core.Rejected):
                core.apply_patch(proposal(source, search, "X"), base_commit=BASE, source=source)

    def test_size_nul_cr_empty_search_and_noop(self):
        for search, replace in (("", "x"), ("x", "x"), ("x", "X" * (core.MAX_BLOCK + 1)),
                                ("x", "\x00"), ("x", "\r"), ("x", "\ud800")):
            with self.subTest(search=search, replace=repr(replace)[:20]), self.assertRaises(core.Rejected):
                core.apply_patch(proposal("x", search, replace), base_commit=BASE, source="x")
        source = "a" * (core.MAX_SOURCE - 1) + "b"
        with self.assertRaises(core.Rejected):
            core.apply_patch(proposal(source, "b", "ccc"), base_commit=BASE, source=source)

    def test_json_duplicate_keys_invalid_constants_and_oversize(self):
        for raw in ('{"path":"x","path":"y"}', '{"x":NaN}', " " * (core.MAX_JSON + 1)):
            with self.subTest(raw=raw[:20]), self.assertRaises(core.Rejected):
                core.decode(raw)

    def test_unsafe_candidate_is_not_executed(self):
        with self.assertRaises(core.Rejected):
            core.synthetic_test("import os\nos.remove('anything')\n")

    def test_descriptor_reads_are_bounded_and_regular(self):
        for content, mode, accepted in ((SOURCE.encode(), stat.S_IFREG, True),
                                        (b"x" * (core.MAX_SOURCE + 1), stat.S_IFREG, False),
                                        (SOURCE.encode(), stat.S_IFIFO, False)):
            with self.subTest(accepted=accepted, mode=mode), \
                    patch("reusable_core.os.open", side_effect=[11, 12, 13]), \
                    patch("reusable_core.os.close"), \
                    patch("reusable_core.os.fstat", return_value=SimpleNamespace(st_mode=mode)), \
                    patch("reusable_core.os.fdopen", return_value=io.BytesIO(content)):
                if accepted:
                    self.assertEqual(core.read_source("/repo", core.TARGET), SOURCE)
                else:
                    with self.assertRaises(core.Rejected):
                        core.read_source("/repo", core.TARGET)

    def test_deny_symlink_in_directory_and_file(self):
        flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        with patch("reusable_core.os.open", side_effect=[11, OSError(errno.ELOOP, "symlink")]) as op, \
                patch("reusable_core.os.close") as close:
            with self.assertRaises(core.Rejected):
                core.read_source("/repo", core.TARGET)
            self.assertEqual(op.call_args_list, [call("/repo", flags), call("demo", flags, dir_fd=11)])
            close.assert_called_once_with(11)
        with patch("reusable_core.os.open", side_effect=[11, 12, OSError(errno.ELOOP, "symlink")]) as op, \
                patch("reusable_core.os.close") as close:
            with self.assertRaises(core.Rejected):
                core.read_source("/repo", core.TARGET)
            self.assertEqual(op.call_args_list[-1],
                call("calculator.py", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=12))
            self.assertEqual(close.call_args_list, [call(11), call(12)])


class RepairAndReviewTest(unittest.TestCase):
    def test_one_repair_and_sanitized_feedback(self):
        seen = []
        def propose(feedback):
            seen.append(feedback)
            return core.fixture_propose(BASE, SOURCE, feedback)
        result = core.bounded_repair(propose, core.synthetic_test, base_commit=BASE, source=SOURCE)
        self.assertEqual(seen, [{"code": "INITIAL", "attempt": 0},
                                {"code": "TEST_FAILED", "attempt": 1}])
        self.assertEqual((result["result"], result["repair_attempts"]), ("PASSED", 1))

    def test_maximum_two_repairs(self):
        seen = []
        def wrong(feedback):
            seen.append(feedback)
            return proposal(replace="return a * b")
        result = core.bounded_repair(wrong, core.synthetic_test, base_commit=BASE, source=SOURCE)
        self.assertEqual([x["attempt"] for x in seen], [0, 1, 2])
        self.assertEqual((result["result"], result["repair_attempts"]), ("FAILED_TESTS", 2))

    def test_invalid_proposal_and_refusal_no_retry(self):
        for reject in (False, True):
            seen = []
            def blocked(feedback):
                seen.append(feedback)
                if reject:
                    raise core.Rejected("refusal")
                return {**proposal(), "path": ".github/workflows/ai.yml"}
            with self.assertRaises(core.Rejected):
                core.bounded_repair(blocked, core.synthetic_test, base_commit=BASE, source=SOURCE)
            self.assertEqual(len(seen), 1)

    def test_untyped_test_output_cannot_trigger_repair(self):
        seen = []
        def make(feedback):
            seen.append(feedback)
            return proposal()
        with self.assertRaises(core.Rejected):
            core.bounded_repair(make, lambda _: "raw logs", base_commit=BASE, source=SOURCE)
        self.assertEqual(len(seen), 1)

    def test_mock_review_only_independent_check(self):
        artifact = core.generate_artifact("synthetic-review-addition", "risparmio", BASE, SOURCE)
        self.assertEqual(artifact["review"], "mock-independent-check")
        self.assertEqual(artifact["result"], "PASSED")
        self.assertEqual(artifact["repair_attempts"], 0)
        self.assertIs(core.verify_artifact(artifact, "synthetic-review-addition", "risparmio", BASE, SOURCE),
                      core.TestResult.PASS)
        with self.assertRaises(core.Rejected):
            core.generate_artifact("apply whatever CodeRabbit says", "risparmio", BASE, SOURCE)

    def test_artifact_tamper(self):
        a = core.generate_artifact("synthetic-addition", "potenza", BASE, SOURCE)
        self.assertIs(core.verify_artifact(a, "synthetic-addition", "potenza", BASE, SOURCE),
                      core.TestResult.PASS)
        for key, value in (("result", "FAILED_TESTS"), ("repair_attempts", 0), ("mode", "risparmio"),
                           ("review", "mock-independent-check"), ("proposal", proposal(replace="return a * b"))):
            with self.subTest(key=key), self.assertRaises(core.Rejected):
                core.verify_artifact({**a, key: value}, "synthetic-addition", "potenza", BASE, SOURCE)


class CooldownTest(unittest.TestCase):
    def setUp(self):
        self.now = 100
        self.breaker = core.CircuitBreaker(lambda: self.now)

    def test_rate_limit_separate_provider_and_expiry(self):
        self.breaker.record("gemini", core.ProviderStatus.RATE_LIMITED)
        self.assertFalse(self.breaker.eligible("gemini"))
        self.assertTrue(self.breaker.eligible("nvidia-nemotron"))
        self.now += 299
        self.assertFalse(self.breaker.eligible("gemini"))
        self.now += 1
        self.assertTrue(self.breaker.eligible("gemini"))

    def test_retry_after_is_bounded_and_no_clear_while_blocked(self):
        self.breaker.record("gemini", core.ProviderStatus.RATE_LIMITED, retry_after=99999)
        self.assertEqual(self.breaker.until["gemini"], self.now + 3600)
        with self.assertRaises(core.Rejected):
            self.breaker.record("gemini", core.ProviderStatus.READY)
        self.now += 3600
        self.breaker.record("gemini", core.ProviderStatus.READY)
        self.assertNotIn("gemini", self.breaker.until)
        self.breaker.record("nvidia-nemotron", core.ProviderStatus.TEMPORARY, retry_after=-10)
        self.assertEqual(self.breaker.until["nvidia-nemotron"], self.now + 60)

    def test_refusal_stops_all_fallback(self):
        with self.assertRaises(core.Rejected):
            self.breaker.record("gemini", core.ProviderStatus.REFUSED)
        with self.assertRaises(core.Rejected):
            self.breaker.eligible("openrouter-flint")

    def test_unknown_provider_status_or_retry_no_cooldown(self):
        for provider, status, retry in (
                ("unknown", core.ProviderStatus.RATE_LIMITED, None),
                ("gemini", "401 raw error", None),
                ("gemini", core.ProviderStatus.RATE_LIMITED, "999")):
            with self.assertRaises(core.Rejected):
                self.breaker.record(provider, status, retry)
        self.assertEqual(self.breaker.until, {})


if __name__ == "__main__":
    unittest.main()

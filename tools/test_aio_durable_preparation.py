import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict, replace
from pathlib import Path
from unittest.mock import patch

from aio_owner_preparation import (
    GateError, OWNER_ID, REPOSITORY, REPOSITORY_ID, REF, SCOPE,
    TrustedRepository, VerifiedOwnerAction, request_digest,
)
import aio_durable_preparation as d


@unittest.skipUnless(os.name == "posix", "requires POSIX owner-only store")
class DurablePreparationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name).resolve()
        self.path = self.directory / d.DB_NAME
        d.provision(self.directory, 1000)
        self.body = {
            "request_id": "d85c4234-9e29-45ba-a315-63aadd8c1f63",
            "repository": REPOSITORY, "repository_id": REPOSITORY_ID,
            "ref": REF, "base_sha": "a" * 40,
            "prompt": "Synthetic fixture only", "mode": "risparmio", "action": SCOPE,
        }
        self.repo = TrustedRepository(
            REPOSITORY, REPOSITORY_ID, OWNER_ID, REF, self.body["base_sha"], False)

    def proof(self, body, now=1000):
        return VerifiedOwnerAction(
            OWNER_ID, REPOSITORY_ID, SCOPE, request_digest(body), now, True)

    def prepare(self, body=None, proof=None, repo=None, now=1000):
        body = self.body if body is None else body
        return d.DurablePreparationJournal(self.directory).prepare(
            body, owner_action=self.proof(body) if proof is None else proof,
            repo=self.repo if repo is None else repo, trusted_now=now)

    def rows(self):
        with sqlite3.connect(self.path) as db:
            return db.execute("SELECT * FROM receipts").fetchall()

    def test_restart_reuses_exact_receipt_without_storing_text(self):
        first = self.prepare()
        self.assertEqual(first, self.prepare(now=1010))
        self.assertEqual(len(self.rows()), 1)
        self.assertEqual(self.rows()[0][-2:], (1000, 1000))
        self.assertNotIn(self.body["prompt"].encode(), self.path.read_bytes())
        for key in ("dispatched", "external_provider_allowed",
                    "paid_execution_allowed", "remote_write_allowed"):
            self.assertFalse(asdict(first)[key])

    def test_new_process_changed_request_id_replay_denied(self):
        self.prepare()
        code = """import sys
from aio_owner_preparation import *
from aio_durable_preparation import DurablePreparationJournal
body = {
    'request_id': 'd85c4234-9e29-45ba-a315-63aadd8c1f63',
    'repository': REPOSITORY, 'repository_id': REPOSITORY_ID,
    'ref': REF, 'base_sha': 'a' * 40, 'prompt': 'Another synthetic prompt',
    'mode': 'risparmio', 'action': SCOPE,
}
proof = VerifiedOwnerAction(OWNER_ID, REPOSITORY_ID, SCOPE,
                            request_digest(body), 1005, True)
repo = TrustedRepository(REPOSITORY, REPOSITORY_ID, OWNER_ID, REF, 'a'*40, False)
try:
    DurablePreparationJournal(sys.argv[1]).prepare(
        body, owner_action=proof, repo=repo, trusted_now=1005)
except GateError as exc:
    assert str(exc) == 'request ID already bound'
else:
    raise AssertionError('changed replay admitted')
"""
        subprocess.run([sys.executable, "-B", "-c", code, str(self.directory)],
                       cwd=Path(d.__file__).parent, check=True)
        self.assertEqual(len(self.rows()), 1)

    def test_concurrent_same_and_changed_replays_commit_one_binding(self):
        changed = dict(self.body, prompt="Other fixture")
        def attempt(body):
            try:
                return self.prepare(body).digest
            except GateError as exc:
                self.assertEqual(str(exc), "request ID already bound")
                return None
        with ThreadPoolExecutor(max_workers=8) as pool:
            outcomes = list(pool.map(attempt, [self.body, changed] * 8))
        self.assertEqual(len(self.rows()), 1)
        self.assertEqual(sum(value is not None for value in outcomes), 8)
        self.assertEqual(set(outcomes) - {None}, {self.rows()[0][4]})

    def test_fresh_trusted_identity_confirmation_and_head_required_on_replay(self):
        self.prepare()
        for proof in (replace(self.proof(self.body), principal_id=1),
                      replace(self.proof(self.body), explicit_confirmation=False),
                      asdict(self.proof(self.body))):
            with self.assertRaises(GateError):
                self.prepare(proof=proof)
        with self.assertRaises(GateError):
            self.prepare(now=1301)
        with self.assertRaises(GateError):
            self.prepare(repo=replace(self.repo, head_sha="b"*40))
        self.assertEqual(len(self.rows()), 1)

    def test_clock_rollback_and_capacity_fail_closed_without_eviction(self):
        self.prepare(now=1010)
        with self.assertRaises(GateError):
            self.prepare(now=1009)
        with patch.object(d, "MAX_RECEIPTS", 1):
            self.assertEqual(self.prepare(now=1010).request_id, self.body["request_id"])
            with self.assertRaises(GateError):
                self.prepare(dict(self.body, request_id="d85c4234-9e29-45ba-a315-63aadd8c1f64"), now=1010)
        self.assertEqual(len(self.rows()), 1)

    def test_missing_corrupt_or_broadly_readable_store_never_reinitialized(self):
        self.prepare()
        with self.assertRaises(GateError):
            d.provision(self.directory, 1001)
        self.path.chmod(0o644)
        with self.assertRaises(GateError):
            self.prepare()
        self.path.chmod(0o600)
        with sqlite3.connect(self.path) as db:
            db.execute("UPDATE receipts SET mode='invalid'")
        with self.assertRaises(GateError):
            self.prepare()
        self.path.unlink()
        with self.assertRaises(GateError):
            self.prepare()
        self.assertFalse(self.path.exists())


if __name__ == "__main__":
    unittest.main()

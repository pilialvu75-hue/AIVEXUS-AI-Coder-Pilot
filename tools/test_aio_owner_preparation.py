from dataclasses import asdict, replace
from concurrent.futures import ThreadPoolExecutor
import json
import unittest

from aio_owner_preparation import (
    GateError, PreparationJournal, TrustedRepository, VerifiedOwnerAction,
    OWNER_ID, REPOSITORY, REPOSITORY_ID, REF, SCOPE, request_digest,
)

BASE = "a" * 40
NOW = 1000


class OwnerPreparationTests(unittest.TestCase):
    def setUp(self):
        self.body = {
            "request_id": "d85c4234-9e29-45ba-a315-63aadd8c1f63",
            "repository": REPOSITORY,
            "repository_id": REPOSITORY_ID,
            "ref": REF,
            "base_sha": BASE,
            "prompt": "Synthetic public test: check one fixture",
            "mode": "risparmio",
            "action": SCOPE,
        }
        self.repo = TrustedRepository(
            REPOSITORY, REPOSITORY_ID, OWNER_ID, REF, BASE, False)
        self.journal = PreparationJournal()
        self.owner = self.confirm(self.body)

    def confirm(self, body):
        # Synthetic proof fixture; NOT an authentication implementation.
        return VerifiedOwnerAction(
            OWNER_ID, REPOSITORY_ID, SCOPE, request_digest(body), NOW, True)

    def prepare(self, body=None, owner=None, repo=None, now=NOW):
        return self.journal.prepare(
            self.body if body is None else body,
            owner_action=self.owner if owner is None else owner,
            repo=self.repo if repo is None else repo,
            trusted_now=now,
        )

    def assert_non_dispatched(self, receipt):
        self.assertEqual(receipt.state, "local-proposal-prepared")
        self.assertFalse(receipt.dispatched)
        self.assertFalse(receipt.external_provider_allowed)
        self.assertFalse(receipt.paid_execution_allowed)
        self.assertFalse(receipt.remote_write_allowed)

    def test_exact_owner_repository_ref_and_base_prepare_local_only(self):
        receipt = self.prepare()
        self.assert_non_dispatched(receipt)
        self.assertEqual(receipt.repository_id, REPOSITORY_ID)
        self.assertEqual(receipt.base_sha, BASE)
        self.assertEqual(receipt.request_id, self.body["request_id"])
        self.assertNotIn(self.body["prompt"], json.dumps(asdict(receipt)))
        self.assertEqual(receipt.digest, request_digest(self.body))

    def test_potenza_is_preference_not_paid_or_external_authorization(self):
        body = dict(self.body, mode="potenza")
        receipt = self.prepare(body, self.confirm(body))
        self.assertEqual(receipt.mode_preference, "potenza")
        self.assert_non_dispatched(receipt)

    def test_canonical_digest_stable_across_key_order(self):
        self.assertEqual(request_digest(self.body),
                         request_digest(dict(reversed(list(self.body.items())))))

    def test_unknown_payload_fields_rejected(self):
        for extra in ("owner", "credential", "provider", "paid_execution_allowed", "dispatch", "permissions"):
            with self.subTest(extra=extra), self.assertRaises(GateError):
                self.prepare(dict(self.body, **{extra: True}))

    def test_other_repository_or_same_name_wrong_id_rejected(self):
        for body in (dict(self.body, repository="owner/other"),
                     dict(self.body, repository_id=1),
                     dict(self.body, repository_id=str(REPOSITORY_ID))):
            with self.subTest(body=body), self.assertRaises(GateError):
                self.prepare(body)

    def test_other_ref_or_action_rejected(self):
        for body in (dict(self.body, ref="refs/heads/feature"),
                     dict(self.body, action="dispatch"),
                     dict(self.body, action="merge")):
            with self.assertRaises(GateError):
                self.prepare(body)

    def test_invalid_request_id_rejected(self):
        for bad in ("not-a-uuid", "d85c4234-9e29-15ba-a315-63aadd8c1f63",
                    "D85C4234-9E29-45BA-A315-63AADD8C1F63", 7):
            with self.subTest(bad=bad), self.assertRaises(GateError):
                self.prepare(dict(self.body, request_id=bad))

    def test_bad_prompt_or_mode_rejected(self):
        for body in (dict(self.body, prompt=" "), dict(self.body, prompt="x"*2001),
                     dict(self.body, prompt="\x00"), dict(self.body, mode="unknown")):
            with self.assertRaises(GateError):
                self.prepare(body)

    def test_client_supplied_owner_dict_does_not_authorize(self):
        with self.assertRaises(GateError):
            self.prepare(owner=asdict(self.owner))

    def test_non_owner_and_wrong_scope_rejected(self):
        for proof in (replace(self.owner, principal_id=1),
                      replace(self.owner, repository_id=1),
                      replace(self.owner, scope="write"),
                      replace(self.owner, principal_id=str(OWNER_ID))):
            with self.assertRaises(GateError):
                self.prepare(owner=proof)

    def test_no_confirmation_or_mutated_prompt_rejected(self):
        with self.assertRaises(GateError):
            self.prepare(owner=replace(self.owner, explicit_confirmation=False))
        with self.assertRaises(GateError):
            self.prepare(dict(self.body, prompt="Different synthetic request"))

    def test_confirmation_expired_or_future_rejected(self):
        for now in (NOW-1, NOW+301, float(NOW)):
            with self.assertRaises(GateError):
                self.prepare(now=now)

    def test_fresh_trusted_github_metadata_required(self):
        for repo in (replace(self.repo, repository="owner/other"),
                     replace(self.repo, repository_id=1), replace(self.repo, owner_id=1),
                     replace(self.repo, ref="refs/heads/feature"), replace(self.repo, archived=True),
                     asdict(self.repo)):
            with self.assertRaises(GateError):
                self.prepare(repo=repo)

    def test_exact_current_head_required_even_with_new_confirmation(self):
        with self.assertRaises(GateError):
            self.prepare(repo=replace(self.repo, head_sha="b"*40))
        body = dict(self.body, base_sha="b"*40)
        with self.assertRaises(GateError):
            self.prepare(body, self.confirm(body))

    def test_same_id_same_request_idempotent(self):
        first = self.prepare()
        self.assertIs(self.prepare(), first)
        self.assert_non_dispatched(first)

    def test_same_id_modified_request_rejected_even_with_new_confirmation(self):
        self.prepare()
        body = dict(self.body, prompt="Another synthetic request")
        with self.assertRaises(GateError):
            self.prepare(body, self.confirm(body))

    def test_concurrent_replays_return_one_receipt(self):
        with ThreadPoolExecutor(max_workers=8) as pool:
            receipts = list(pool.map(lambda _: self.prepare(), range(16)))
        self.assertTrue(all(r is receipts[0] for r in receipts))
        self.assert_non_dispatched(receipts[0])


if __name__ == "__main__":
    unittest.main()

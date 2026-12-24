"""Real HTTP round-trips over isolated loopback, using synthetic trust only."""
from dataclasses import replace
from http.client import HTTPConnection
from http.server import HTTPServer
import json
import os
from pathlib import Path
import tempfile
from threading import Thread
import unittest

from aio_owner_preparation import (
    OWNER_ID, REPOSITORY, REPOSITORY_ID, REF, SCOPE,
    TrustedRepository, VerifiedOwnerAction, request_digest,
)
from aio_durable_preparation import DurablePreparationJournal, provision, DB_NAME
from aio_preparation_http import PATH, MAX_BODY_BYTES, make_handler


@unittest.skipUnless(os.name == "posix", "requires POSIX owner-only store")
class PreparationHttpTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name).resolve()
        provision(self.directory, 1000)
        self.body = {
            "request_id": "d85c4234-9e29-45ba-a315-63aadd8c1f63",
            "repository": REPOSITORY, "repository_id": REPOSITORY_ID,
            "ref": REF, "base_sha": "a" * 40,
            "prompt": "Synthetic fixture only", "mode": "risparmio", "action": SCOPE,
        }
        self.proof = self.confirm(self.body)
        self.repo = TrustedRepository(
            REPOSITORY, REPOSITORY_ID, OWNER_ID, REF, self.body["base_sha"], False)
        self.repo_reads = 0
        self.auth_calls = []
        self.now = 1000
        self.server = None
        self.addCleanup(self.stop)
        self.start()

    def confirm(self, body):
        return VerifiedOwnerAction(
            OWNER_ID, REPOSITORY_ID, SCOPE, request_digest(body), 1000, True)

    def verify_confirmation(self, authorization, digest):
        self.auth_calls.append(digest)
        # Test fixture only. No account, secret or session is commissioned.
        return self.proof if authorization == "Bearer synthetic-fixture" else None

    def resolve(self):
        self.repo_reads += 1
        return self.repo

    def start(self):
        handler = make_handler(journal=DurablePreparationJournal(self.directory),
                               verify_confirmation=self.verify_confirmation,
                               resolve_repository=self.resolve,
                               trusted_now=lambda: self.now)
        self.server = HTTPServer(("127.0.0.1", 0), handler)
        self.thread = Thread(target=self.server.serve_forever,
                             kwargs={"poll_interval": 0.01}, daemon=True)
        self.thread.start()

    def stop(self):
        if self.server is not None:
            self.server.shutdown()
            self.server.server_close()
            self.thread.join(timeout=3)
            self.server = None

    def call(self, body=None, raw=None, auth="Bearer synthetic-fixture",
             headers=None, path=PATH, method="POST"):
        data = (json.dumps(self.body if body is None else body).encode("utf-8")
                if raw is None else raw)
        conn = HTTPConnection("127.0.0.1", self.server.server_address[1], timeout=3)
        request_headers = {"Content-Type": "application/json"}
        if auth is not None:
            request_headers["Authorization"] = auth
        request_headers.update(headers or {})
        try:
            conn.request(method, path, body=data, headers=request_headers)
            response = conn.getresponse()
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            self.assertIsNone(response.getheader("Access-Control-Allow-Origin"))
            return response.status, json.loads(response.read())
        finally:
            conn.close()

    def test_exact_owner_entry_point_durable_restart_no_dispatch(self):
        status, receipt = self.call()
        self.assertEqual(status, 200)
        self.assertEqual(receipt["digest"], request_digest(self.body))
        self.assertEqual(receipt["state"], "local-proposal-prepared")
        self.assertEqual(receipt["request_id"], self.body["request_id"])
        for key in ("dispatched", "external_provider_allowed",
                    "paid_execution_allowed", "remote_write_allowed"):
            self.assertIs(receipt[key], False)
        self.assertNotIn(self.body["prompt"], json.dumps(receipt))
        self.stop()
        self.start()
        self.now = 1005
        self.assertEqual(self.call(), (200, receipt))
        self.body = dict(self.body, prompt="Changed synthetic fixture")
        self.proof = self.confirm(self.body)
        self.assertEqual(self.call(), (409, {"error": "preparation_rejected"}))

    def test_no_owner_or_wrong_scope_or_confirmation_no_repo_reads(self):
        for auth, expected in ((None, 401), ("Bearer fake", 403)):
            self.assertEqual(self.call(auth=auth)[0], expected)
        original = self.proof
        for proof in (replace(original, principal_id=2),
                      replace(original, repository_id=2),
                      replace(original, scope="dispatch"),
                      replace(original, explicit_confirmation=False),
                      replace(original, confirmed_digest="b"*64),
                      replace(original, confirmed_at=1001)):
            self.proof = proof
            self.assertEqual(self.call()[0], 403)
        self.proof = original
        self.now = 1301
        self.assertEqual(self.call()[0], 403)
        self.assertEqual(self.repo_reads, 0)
        self.assertFalse(any(self.body["prompt"] == value for value in self.auth_calls))

    def test_client_cannot_assert_identity_confirmation_or_remote_scope(self):
        for extra in ("confirmed_at", "owner_id", "authorization", "owner_action",
                      "external_provider_allowed", "dispatch"):
            self.assertEqual(self.call(dict(self.body, **{extra: True}))[0], 400)
        for body in (dict(self.body, repository="owner/other"),
                     dict(self.body, action="dispatch"),
                     dict(self.body, ref="refs/heads/another")):
            self.assertEqual(self.call(body)[0], 400)
        self.assertEqual(self.auth_calls, [])
        self.assertEqual(self.repo_reads, 0)

    def test_stale_independently_resolved_head_and_unavailable_store(self):
        self.repo = replace(self.repo, head_sha="b"*40)
        self.assertEqual(self.call()[0], 409)
        self.assertEqual(self.repo_reads, 1)
        self.repo = replace(self.repo, head_sha="a"*40)
        (self.directory / DB_NAME).unlink()
        status, result = self.call()
        self.assertEqual(status, 409)
        self.assertEqual(result, {"error": "preparation_rejected"})
        self.assertFalse((self.directory / DB_NAME).exists())

    def test_wrong_transport_and_body_framing_never_reach_authorities(self):
        for header in ({"Origin": "https://example.invalid"},
                       {"Host": "example.invalid"},
                       {"Forwarded": "for=127.0.0.1"},
                       {"Cookie": "untrusted"},
                       {"Transfer-Encoding": "chunked"},
                       {"Expect": "100-continue"}):
            self.assertEqual(self.call(headers=header)[0], 403)
        self.assertEqual(self.call(path=PATH+"?token=fake")[0], 404)
        self.assertEqual(self.call(method="GET")[0], 501)
        self.assertEqual(self.call(headers={"Content-Type": "text/plain"})[0], 415)
        self.assertEqual(self.call(raw=b"x"*(MAX_BODY_BYTES+1))[0], 413)
        self.assertEqual(self.call(raw=b'{"mode":"risparmio","mode":"potenza"}')[0], 400)
        self.assertEqual(self.call(raw=b"\xff")[0], 400)
        self.assertEqual(self.auth_calls, [])
        self.assertEqual(self.repo_reads, 0)

    def test_dependency_exception_sanitized_and_no_receipt(self):
        self.stop()
        def bad_resolver():
            raise RuntimeError("Private fixture secret")
        handler = make_handler(journal=DurablePreparationJournal(self.directory),
                               verify_confirmation=self.verify_confirmation,
                               resolve_repository=bad_resolver,
                               trusted_now=lambda: self.now)
        self.server = HTTPServer(("127.0.0.1", 0), handler)
        self.thread = Thread(target=self.server.serve_forever,
                             kwargs={"poll_interval": 0.01}, daemon=True)
        self.thread.start()
        self.assertEqual(self.call(), (503, {"error": "preparation_unavailable"}))


if __name__ == "__main__":
    unittest.main()

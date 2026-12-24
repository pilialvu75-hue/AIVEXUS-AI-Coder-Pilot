"""Preparation-only HTTP boundary, NOT an activated service or authenticator.

No listener constructor, credential provider, fallback authentication, outbound
network, or dispatcher. A future commissioned owner-only host must inject its
verified confirmation resolver and fresh GitHub repository resolver. The test
suite alone binds this handler to an ephemeral loopback socket.
"""
from dataclasses import asdict
from http.server import BaseHTTPRequestHandler
import json

from aio_owner_preparation import (
    GateError, VerifiedOwnerAction, OWNER_ID, REPOSITORY_ID, SCOPE,
    MAX_CONFIRMATION_AGE, request_digest,
)
from aio_durable_preparation import DurablePreparationJournal

PATH = "/v1/owner-preparation"
MAX_BODY_BYTES = 16_384


def strict_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate key")
        result[key] = value
    return result


def make_handler(*, journal, verify_confirmation, resolve_repository, trusted_now):
    """Dependency injection only; no default authentication or repository lookup.

    verify_confirmation(authorization, digest) must return VerifiedOwnerAction
    verified by the server, or None. It receives no raw prompt.
    resolve_repository() must independently read the fixed repo and current
    head; it receives no client URL, identity, repo, ref or SHA.
    trusted_now() is controlled by the server. No user-controlled time.
    """
    if not isinstance(journal, DurablePreparationJournal):
        raise TypeError("durable journal required")
    if not all(callable(value) for value in (verify_confirmation, resolve_repository, trusted_now)):
        raise TypeError("trusted dependencies required")

    class PreparationHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"
        server_version = "AIVEXUSPreparationFixture"
        sys_version = ""

        def setup(self):
            super().setup()
            self.connection.settimeout(3)

        def log_message(self, *args):
            # Never log Authorization, URI, headers, raw exception or prompt.
            pass

        def respond(self, status, item):
            self.close_connection = True
            content = json.dumps(item, separators=(",", ":"), ensure_ascii=True).encode("ascii")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(content)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(content)

        def send_error(self, code, message=None, explain=None):
            # Handler's parser can otherwise interpolate request text into HTML.
            self.respond(code, {"error": "request_rejected"})

        def do_POST(self):
            # Fixture only, no CORS, external hosts, forwarding or session cookies.
            if (self.client_address[0] != "127.0.0.1"
                    or self.server.server_address[0] != "127.0.0.1"
                    or self.headers.get_all("Host") !=
                        [f"127.0.0.1:{self.server.server_address[1]}"]
                    or any(name in self.headers for name in (
                        "Origin", "Forwarded", "X-Forwarded-For", "X-Forwarded-Host",
                        "Cookie", "Transfer-Encoding", "Expect"))):
                return self.respond(403, {"error": "transport_rejected"})
            if self.path != PATH:
                return self.respond(404, {"error": "request_rejected"})
            authorization = self.headers.get_all("Authorization")
            if (not authorization or len(authorization) != 1
                    or not 1 <= len(authorization[0]) <= 4096):
                return self.respond(401, {"error": "authorization_required"})
            # Closed content framing before parsing; no chunked or duplicate length.
            if self.headers.get_all("Content-Type") != ["application/json"]:
                return self.respond(415, {"error": "request_rejected"})
            lengths = self.headers.get_all("Content-Length")
            if not lengths or len(lengths) != 1 or not lengths[0].isascii() or not lengths[0].isdigit():
                return self.respond(400, {"error": "request_rejected"})
            if len(lengths[0]) > 5 or not 1 <= int(lengths[0]) <= MAX_BODY_BYTES:
                return self.respond(413, {"error": "request_rejected"})
            length = int(lengths[0])
            try:
                raw = self.rfile.read(length)
                if len(raw) != length:
                    raise ValueError("incomplete body")
                body = json.loads(raw.decode("utf-8"), object_pairs_hook=strict_object)
                digest = request_digest(body)
            except (ValueError, UnicodeError, RecursionError, OSError):
                return self.respond(400, {"error": "request_rejected"})
            try:
                owner_action = verify_confirmation(authorization[0], digest)
                now = trusted_now()
                # Reject unauthenticated and cross-owner requests before repo I/O.
                if (not isinstance(owner_action, VerifiedOwnerAction)
                        or type(owner_action.principal_id) is not int
                        or owner_action.principal_id != OWNER_ID
                        or type(owner_action.repository_id) is not int
                        or owner_action.repository_id != REPOSITORY_ID
                        or owner_action.scope != SCOPE
                        or type(now) is not int
                        or type(owner_action.confirmed_at) is not int
                        or not 0 <= now - owner_action.confirmed_at <= MAX_CONFIRMATION_AGE
                        or owner_action.explicit_confirmation is not True
                        or owner_action.confirmed_digest != digest):
                    return self.respond(403, {"error": "owner_confirmation_required"})
                repo = resolve_repository()
                receipt = journal.prepare(body, owner_action=owner_action, repo=repo,
                                          trusted_now=now)
            except GateError:
                return self.respond(409, {"error": "preparation_rejected"})
            except Exception:
                # A failed trusted dependency or I/O is not an empty/available store.
                return self.respond(503, {"error": "preparation_unavailable"})
            return self.respond(200, asdict(receipt))

    return PreparationHandler

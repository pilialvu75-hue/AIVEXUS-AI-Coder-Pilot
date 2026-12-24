"""Durable preparation-only receipt store for a commissioned POSIX owner broker.

No authentication, HTTP, provider or dispatch behavior. The caller must supply
trusted context to prepare(), exactly as for the original offline fixture.
Never provision in a repository, artifact, cache, or caller-selected directory.
"""
from contextlib import contextmanager
import os
from pathlib import Path
import re
import sqlite3
import stat

from aio_owner_preparation import (
    GateError, OWNER_ID, REPOSITORY_ID, MAX_CONFIRMATION_AGE, validate_preparation,
)

DB_NAME = "aio-preparation.sqlite3"
SCHEMA_VERSION = 1
MAX_RECEIPTS = 10_000
MAX_TIME = 253402300799


def require(condition):
    if not condition:
        raise GateError("preparation storage rejected")


def trusted_path(directory):
    require(os.name == "posix")
    path = Path(directory)
    try:
        require(path.is_absolute() and path.resolve(strict=True) == path)
        info = path.stat()
        require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
                and stat.S_IMODE(info.st_mode) == 0o700)
    except OSError:
        raise GateError("preparation storage unavailable") from None
    # Commissioning must control the parent hierarchy, not just this leaf.
    return path / DB_NAME


def timestamp(value):
    require(type(value) is int and 0 <= value <= MAX_TIME)
    return value


@contextmanager
def transaction(directory):
    db = None
    try:
        path = trusted_path(directory)
        info = path.lstat()
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
                and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1)
        db = sqlite3.connect(path.as_uri() + "?mode=rw", uri=True,
                             timeout=5, isolation_level=None)
        db.execute("PRAGMA busy_timeout=5000")
        db.execute("PRAGMA synchronous=FULL")
        db.execute("BEGIN IMMEDIATE")
        yield db
        db.execute("COMMIT")
    except (OSError, sqlite3.Error):
        if db is not None and db.in_transaction:
            db.rollback()
        raise GateError("preparation storage unavailable") from None
    except BaseException:
        if db is not None and db.in_transaction:
            db.rollback()
        raise
    finally:
        if db is not None:
            db.close()


def provision(directory, trusted_now):
    """Explicit admin init only. Refuses replacement, even after corruption."""
    instant = timestamp(trusted_now)
    path = trusted_path(directory)
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        os.close(fd)
    except OSError:
        raise GateError("preparation storage initialization refused") from None
    with transaction(directory) as db:
        db.execute("CREATE TABLE metadata (id INTEGER PRIMARY KEY CHECK(id=1), "
                   "version INTEGER NOT NULL, watermark INTEGER NOT NULL)")
        db.execute("CREATE TABLE receipts (owner_id INTEGER NOT NULL, "
                   "repository_id INTEGER NOT NULL, request_id TEXT NOT NULL, "
                   "base_sha TEXT NOT NULL, digest TEXT NOT NULL, mode TEXT NOT NULL, "
                   "confirmed_at INTEGER NOT NULL, accepted_at INTEGER NOT NULL, "
                   "PRIMARY KEY (owner_id, repository_id, request_id))")
        db.execute("INSERT INTO metadata VALUES (1, ?, ?)", (SCHEMA_VERSION, instant))


class DurablePreparationJournal:
    """Same preparation entry point; no queued, sent or remote-write state."""
    def __init__(self, directory):
        self.directory = trusted_path(directory).parent

    def prepare(self, body, *, owner_action, repo, trusted_now):
        instant = timestamp(trusted_now)
        candidate = validate_preparation(body, owner_action=owner_action,
                                         repo=repo, trusted_now=instant)
        confirmed = timestamp(owner_action.confirmed_at)
        with transaction(self.directory) as db:
            meta = db.execute("SELECT id,version,watermark FROM metadata LIMIT 2").fetchall()
            require(len(meta) == 1 and meta[0][:2] == (1, SCHEMA_VERSION))
            previous_time = timestamp(meta[0][2])
            require(instant >= previous_time)
            row = db.execute("SELECT base_sha,digest,mode,confirmed_at,accepted_at "
                             "FROM receipts WHERE owner_id=? AND repository_id=? AND request_id=?",
                             (OWNER_ID, REPOSITORY_ID, candidate.request_id)).fetchone()
            if row is not None:
                base, digest, mode, old_confirmation, accepted = row
                require(type(base) is str and re.fullmatch(r"[a-f0-9]{40}", base)
                        and type(digest) is str and re.fullmatch(r"[a-f0-9]{64}", digest)
                        and mode in ("risparmio", "potenza"))
                require(timestamp(old_confirmation) <= timestamp(accepted) <= previous_time)
                require(accepted - old_confirmation <= MAX_CONFIRMATION_AGE)
                if digest != candidate.digest:
                    raise GateError("request ID already bound")
                require(base == candidate.base_sha and mode == candidate.mode_preference)
                # Revalidate fresh confirmation and exact head above on every replay.
                # Preserve the original committed receipt/confirmation, not the retry.
            else:
                require(db.execute("SELECT COUNT(*) FROM receipts").fetchone()[0] < MAX_RECEIPTS)
                db.execute("INSERT INTO receipts VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                           (OWNER_ID, REPOSITORY_ID, candidate.request_id,
                            candidate.base_sha, candidate.digest, candidate.mode_preference,
                            confirmed, instant))
            db.execute("UPDATE metadata SET watermark=? WHERE id=1", (instant,))
        return candidate

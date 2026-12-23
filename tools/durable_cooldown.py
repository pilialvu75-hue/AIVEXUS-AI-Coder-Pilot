"""Durable cooldown storage reference for one trusted, central owner-only broker.

Not wired to the live provider router; GitHub hosted runners are ephemeral.
Only a centrally administered owner-private directory may host this database.
The repository, CI artifacts, caches and provider prompts must never hold it.
"""
from __future__ import annotations

import contextlib
import os
import sqlite3
import stat
import time
from pathlib import Path
from enum import Enum

# Closed catalog of route IDs, not user-supplied names, keys or endpoint URLs.
PROVIDERS = frozenset({
    "copilot", "gemini", "nvidia-kimi", "nvidia-nemotron",
    "openrouter-nemotron", "openrouter-particle", "openrouter-flint",
    "groq-gpt-oss-120b", "groq-qwen-27b", "groq-gpt-oss-20b",
})
SCHEMA_VERSION = 1
MAX_TTL = 3600
DEFAULT_TTL = {"rate_limited": 300, "temporary": 60}
MAX_TIME = 253402300799  # 9999-12-31 UTC; reject unrealistic/corrupt timestamps.
DB_NAME = "provider-cooldown.sqlite3"

class StoreRejected(ValueError):
    """Stop rather than treat a failed or untrusted state store as empty."""

class Status(Enum):
    READY = "ready"
    RATE_LIMITED = "rate_limited"
    TEMPORARY = "temporary"
    REFUSED = "refused"

def require(condition):
    if not condition:
        raise StoreRejected("cooldown state rejected")

def timestamp(now):
    require(type(now) is int and 0 <= now <= MAX_TIME - MAX_TTL)
    return now

def trusted_path(directory):
    # Broker controls the parent hierarchy; no untrusted writers may rename it.
    # Require the final directory and database to be real, owner-only objects.
    path = Path(directory)
    require(path.is_absolute() and path.resolve(strict=True) == path)
    info = path.stat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid()
            and stat.S_IMODE(info.st_mode) == 0o700)
    return path / DB_NAME

def check_file(path):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid()
            and stat.S_IMODE(info.st_mode) == 0o600 and info.st_nlink == 1)

def connect(path):
    check_file(path)
    # No creation on read; missing/corrupt storage is a blocking failure.
    # A configured broker is the sole trusted writer; this file is never accepted
    # from a caller, model, GitHub artifact, caches or repository checkout.
    db = sqlite3.connect(path.as_uri() + "?mode=rw", uri=True, timeout=5,
                         isolation_level=None)
    db.execute("PRAGMA busy_timeout=5000")
    db.execute("PRAGMA synchronous=FULL")
    return db

@contextlib.contextmanager
def transaction(path):
    db = None
    try:
        db = connect(path)
        # One serialized read-modify-write transaction, including expiry checks.
        db.execute("BEGIN IMMEDIATE")
        yield db
        db.execute("COMMIT")
    except (OSError, sqlite3.Error):
        if db is not None and db.in_transaction:
            db.rollback()
        raise StoreRejected("cooldown storage unavailable") from None
    except BaseException:
        if db is not None and db.in_transaction:
            db.rollback()
        raise
    finally:
        if db is not None:
            db.close()

def provision(directory, now=None):
    """Explicit one-time initialization by broker admin; never auto-reset state."""
    path = trusted_path(directory)
    instant = timestamp(int(time.time()) if now is None else now)
    try:
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600)
        os.close(fd)
    except OSError:
        raise StoreRejected("cooldown initialization refused") from None
    # An interrupted initialization leaves an unusable file. It cannot reset
    # cooldowns implicitly: operator recovery is required.
    with transaction(path) as db:
        db.execute("CREATE TABLE metadata (id INTEGER PRIMARY KEY CHECK(id=1), version INTEGER NOT NULL, watermark INTEGER NOT NULL)")
        db.execute("CREATE TABLE cooldown (provider TEXT PRIMARY KEY, status TEXT NOT NULL, observed INTEGER NOT NULL, expires INTEGER NOT NULL)")
        db.execute("INSERT INTO metadata VALUES (1, ?, ?)", (SCHEMA_VERSION, instant))

def validated_state(db, now):
    meta = db.execute("SELECT id,version,watermark FROM metadata LIMIT 2").fetchall()
    require(len(meta) == 1 and meta[0][0:2] == (1,SCHEMA_VERSION))
    watermark = timestamp(meta[0][2])
    require(now >= watermark)  # Wall clock rollback: never shorten a cooldown.
    rows = db.execute("SELECT provider,status,observed,expires FROM cooldown LIMIT ?",
                      (len(PROVIDERS) + 1,)).fetchall()
    require(len(rows) <= len(PROVIDERS))
    state = {}
    for provider, status, observed, expires in rows:
        require(provider in PROVIDERS and provider not in state and status in DEFAULT_TTL)
        timestamp(observed)
        require(type(expires) is int and observed <= watermark
                and DEFAULT_TTL[status] <= expires - observed <= MAX_TTL)
        state[provider] = (status, observed, expires)
    # Prune expired records and persist clock high-water mark atomically.
    db.execute("DELETE FROM cooldown WHERE expires <= ?", (now,))
    db.execute("UPDATE metadata SET watermark=? WHERE id=1", (now,))
    return {name: row for name, row in state.items() if row[2] > now}

class DurableCooldown:
    """One routing operation bound to a verified provider allowlist.

    Store survives separate processes sharing the trusted directory. No claims of
    distributed persistence unless an actual shared broker/service is deployed.
    Policy refusal is terminal for this operation, never durable provider outage.
    """
    def __init__(self, directory, allowed_providers, *, wall=time.time, monotonic=time.monotonic):
        require(type(allowed_providers) in (set, frozenset)
                and bool(allowed_providers) and allowed_providers <= PROVIDERS)
        self.path = trusted_path(directory)
        self.allowed = frozenset(allowed_providers)
        self.wall = wall
        self.monotonic = monotonic
        self.last_wall = None
        self.last_mono = None
        self.terminal = False

    def now(self):
        wall, mono = self.wall(), self.monotonic()
        # A monotonic clock cannot itself be compared between processes/hosts;
        # use trusted UTC persisted high-water plus monotonic ordering per process.
        require(type(wall) in (float,int) and type(mono) in (float,int))
        require(0 <= wall <= MAX_TIME - MAX_TTL and 0 <= mono < float("inf"))
        if self.last_wall is not None:
            require(wall >= self.last_wall and mono >= self.last_mono)
            # Detect abrupt forward jumps within this process; tolerate one second
            # of ordinary clock drift. Across restarts the broker's UTC is trusted.
            require(wall - self.last_wall <= mono - self.last_mono + 1)
        self.last_wall, self.last_mono = wall, mono
        return timestamp(int(wall))

    def eligible(self, provider):
        require(type(provider) is str and provider in self.allowed and not self.terminal)
        with transaction(self.path) as db:
            return provider not in validated_state(db, self.now())

    def record(self, provider, status, retry_after=None):
        require(type(provider) is str and provider in self.allowed
                and type(status) is Status and not self.terminal)
        if status is Status.REFUSED:
            self.terminal = True
            raise StoreRejected("provider refused")
        require(retry_after is None or type(retry_after) is int)
        with transaction(self.path) as db:
            now = self.now()
            state = validated_state(db, now)
            if status is Status.READY:
                # A success racing an in-flight rate limit never clears its TTL.
                require(retry_after is None)
                return
            default = DEFAULT_TTL[status.value]
            duration = default if retry_after is None else min(MAX_TTL, max(default, retry_after))
            expires = now + duration
            # A late response cannot reduce a deadline established concurrently.
            if provider not in state or expires > state[provider][2]:
                db.execute("INSERT INTO cooldown VALUES (?, ?, ?, ?) ON CONFLICT(provider) DO UPDATE SET status=excluded.status, observed=excluded.observed, expires=excluded.expires",
                           (provider, status.value, now, expires))

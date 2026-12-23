import os
import sqlite3
import tempfile
import threading
import unittest
import subprocess
import sys
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

import durable_cooldown as c

class DurableTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        os.chmod(self.directory, 0o700)
        self.t = 1000
        self.m = 10
        c.provision(self.directory, self.t)

    def store(self, allowed=None):
        return c.DurableCooldown(self.directory, allowed or {"gemini","groq-gpt-oss-120b"},
                                  wall=lambda:self.t, monotonic=lambda:self.m)

    def advance(self, seconds):
        self.t += seconds
        self.m += seconds

    def rows(self):
        with sqlite3.connect(self.directory/c.DB_NAME) as db:
            return db.execute("SELECT provider,status,observed,expires FROM cooldown ORDER BY provider").fetchall()

    def test_persistence_restart_and_exact_expiry(self):
        s=self.store()
        s.record("gemini",c.Status.RATE_LIMITED)
        self.assertFalse(self.store().eligible("gemini"))
        self.assertTrue(self.store().eligible("groq-gpt-oss-120b"))
        self.advance(299)
        self.assertFalse(self.store().eligible("gemini"))
        self.advance(1)
        self.assertTrue(s.eligible("gemini"))
        self.assertEqual(self.rows(),[])

    def test_real_separate_process(self):
        self.store().record("groq-gpt-oss-120b",c.Status.TEMPORARY)
        code = ("import durable_cooldown as c,sys; "
                "s=c.DurableCooldown(sys.argv[1],{'groq-gpt-oss-120b'},wall=lambda:1059); "
                "assert not s.eligible('groq-gpt-oss-120b')")
        subprocess.run([sys.executable,"-B","-c",code,str(self.directory)],
                       cwd=Path(c.__file__).parent,check=True)
        self.advance(60)
        self.assertTrue(self.store().eligible("groq-gpt-oss-120b"))

    def test_concurrent_updates_keep_longest_and_independent_provider(self):
        # Independent connections, simultaneous writes, no external lock required.
        start=threading.Barrier(6)
        requests=[("gemini",c.Status.RATE_LIMITED,600),("gemini",c.Status.TEMPORARY,60),
                  ("gemini",c.Status.RATE_LIMITED,500),("gemini",c.Status.READY,None),
                  ("groq-gpt-oss-120b",c.Status.TEMPORARY,100),("groq-gpt-oss-120b",c.Status.TEMPORARY,500)]
        def worker(args):
            s=self.store()
            start.wait(timeout=5)
            s.record(*args)
        with ThreadPoolExecutor(max_workers=6) as pool:
            list(pool.map(worker, requests))
        self.assertEqual(self.rows(),[("gemini","rate_limited",1000,1600),
                                     ("groq-gpt-oss-120b","temporary",1000,1500)])

    def test_rollback_and_forward_jump_fail_closed(self):
        s=self.store()
        s.record("gemini",c.Status.RATE_LIMITED,500)
        self.advance(10)
        self.assertFalse(s.eligible("gemini"))
        self.t-=1
        with self.assertRaises(c.StoreRejected):
            self.store().eligible("gemini")
        self.t+=1000
        with self.assertRaises(c.StoreRejected):
            s.eligible("gemini")
        self.assertEqual(self.rows(),[("gemini","rate_limited",1000,1500)])

    def test_refusal_terminal_no_fallback_or_persistence(self):
        s=self.store()
        with self.assertRaises(c.StoreRejected):
            s.record("gemini",c.Status.REFUSED)
        for action in (lambda:s.eligible("groq-gpt-oss-120b"),
                       lambda:s.record("gemini",c.Status.TEMPORARY)):
            with self.assertRaises(c.StoreRejected):
                action()
        self.assertEqual(self.rows(),[])
        self.assertTrue(self.store().eligible("gemini"))

    def test_ttl_clamp_and_no_arbitrary_metadata(self):
        s=self.store()
        s.record("gemini",c.Status.RATE_LIMITED,999999)
        s.record("groq-gpt-oss-120b",c.Status.TEMPORARY,-99)
        self.assertEqual(self.rows(),[("gemini","rate_limited",1000,4600),
                                      ("groq-gpt-oss-120b","temporary",1000,1060)])
        for provider,status,retry in (("sk-secret",c.Status.TEMPORARY,None),
            ("copilot",c.Status.RATE_LIMITED,None),("gemini","429 raw body",None),
            ("gemini",c.Status.RATE_LIMITED,"Authorization: Bearer"),
            ("gemini",c.Status.READY,1)):
            with self.assertRaises(c.StoreRejected):
                s.record(provider,status,retry)
        self.assertEqual(len(self.rows()),2)

    def test_corruption_and_missing_do_not_reset(self):
        path=self.directory/c.DB_NAME
        with sqlite3.connect(path) as db:
            db.execute("INSERT INTO cooldown VALUES ('gemini','private prompt',1000,1500)")
        with self.assertRaises(c.StoreRejected):
            self.store().eligible("gemini")
        path.unlink()
        with self.assertRaises(c.StoreRejected):
            self.store().eligible("gemini")
        self.assertFalse(path.exists())

    def test_cannot_reprovision_or_follow_symlink(self):
        self.store().record("gemini",c.Status.RATE_LIMITED)
        with self.assertRaises(c.StoreRejected):
            c.provision(self.directory,self.t)
        self.assertFalse(self.store().eligible("gemini"))
        path=self.directory/c.DB_NAME
        actual=self.directory/"actual"
        path.rename(actual)
        path.symlink_to(actual)
        with self.assertRaises(c.StoreRejected):
            self.store().eligible("gemini")
        path.unlink()
        actual.rename(path)
        path.chmod(0o644)
        with self.assertRaises(c.StoreRejected):
            self.store().eligible("gemini")

if __name__=="__main__":
    unittest.main()

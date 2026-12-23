import copy
import hashlib
import json
import unittest
from unittest.mock import patch, Mock

import providers
import startup_proposal as s

A = "lib/app/runtime_bootstrap.dart"
B = "lib/core/app_legal/app_legal_initializer.dart"
RAW = {A: b"header\nsample local warmup\nreturn ready\n",
       B: b"consent gate\n"}
META = {"full_name": s.REPO, "private": False, "visibility":"public", "id":s.REPO_ID}
SPECS = [
    dict(path=A,start=2,end=3,blob=s.blob_sha(RAW[A]),editable=True,
         sha256=s.sha256(b"sample local warmup\nreturn ready")),
    dict(path=B,start=1,end=1,blob=s.blob_sha(RAW[B]),editable=False,
         sha256=s.sha256(b"consent gate")),
]
ENV = {"GITHUB_REPOSITORY":s.PILOT, "GITHUB_ACTOR_ID":s.OWNER_ID,
       "GITHUB_TRIGGERING_ACTOR":s.OWNER, "GITHUB_EVENT_NAME":"workflow_dispatch",
       "GITHUB_REF":"refs/heads/main", "STARTUP_PROPOSAL_VERIFIED":"true"}
GOOD = {"findings":[{"path":A,"line":2,"hypothesis":"Possible warmup delay",
                     "measurement":"Time phase before changes"}],
        "edits":[{"path":A,"start":2,"end":2,"before":"sample local warmup",
                  "after":"sample instrumented warmup","reason":"Measure the phase"}],
        "tests":[{"description":"cold start","expected":"readiness preserved"}]}
def fetch(url, limit):
    if url.startswith("https://api.github.com/"):
        return json.dumps(META).encode()
    for path in RAW:
        if url == s.public_url(path):
            return RAW[path]
    raise AssertionError("unexpected URL")

class StartupTests(unittest.TestCase):
    def setUp(self):
        self.patcher = patch.object(s,"SPECS",SPECS)
        self.patcher.start()
        self.addCleanup(self.patcher.stop)
        self.context = s.collect(fetch)

    def test_pinned_public_only(self):
        self.assertEqual(self.context["revision"],"5c0d6a9d5a286b700bbb8bfb146688841f8b03ed")
        self.assertTrue(s.public_url(A).endswith("/"+s.REVISION+"/"+A))
        self.assertNotIn("header",json.dumps(self.context))
        with self.assertRaises(s.Rejected): s.public_url(".env")

    def test_private_or_wrong_repo(self):
        for bad in [{"private":True}, {"visibility":"private"}, {"id":5}, {"full_name":"other/repo"}]:
            with self.subTest(bad=bad):
                network=Mock(return_value=json.dumps({**META,**bad}).encode())
                with self.assertRaises(s.Rejected): s.collect(network)
                self.assertEqual(network.call_count,1)

    def test_wrong_blob_and_size(self):
        for bad in (b"tamper", b"x"*(s.MAX_FILE+1)):
            def changed(url, limit):
                return fetch(url,limit) if url.startswith("https://api.github.com") else bad
            with self.assertRaises(s.Rejected): s.collect(changed)

    def test_context_manifest_checked(self):
        for key,value in (("revision","main"),("repository","other/repo")):
            ctx=copy.deepcopy(self.context);ctx[key]=value
            with self.assertRaises(s.Rejected): s.validate_context(ctx)
        for key,value in (("source","secret"),("path",".env"),("editable",False),("start",True)):
            ctx=copy.deepcopy(self.context);ctx["excerpts"][0][key]=value
            with self.assertRaises(s.Rejected): s.validate_context(ctx)
        ctx=copy.deepcopy(self.context);ctx["excerpts"][0]["raw_log"]="private"
        with self.assertRaises(s.Rejected): s.validate_context(ctx)

    def test_exact_owner_gate(self):
        for k in ENV:
            invalid=ENV.copy();invalid[k]="bad"
            route=Mock()
            with self.assertRaises(s.Rejected): s.propose(self.context,invalid,route,fetch)
            route.assert_not_called()
        route=Mock()
        with self.assertRaises(s.Rejected): s.propose(self.context,{},route,fetch)
        route.assert_not_called()

    def test_good_proposal_stays_unexecuted(self):
        route=Mock(return_value=json.dumps(GOOD))
        actual=s.propose(self.context,{**ENV,"OPENROUTER_API_KEY":"fake","GH_TOKEN":"not-for-model"},route,fetch)
        self.assertEqual(actual["status"],"UNTESTED_PROPOSAL_ONLY")
        self.assertEqual(actual["proposal"],GOOD)
        keys,messages=route.call_args.args
        self.assertEqual(keys,{"OPENROUTER_API_KEY":"fake"})
        self.assertEqual(json.loads(messages[1]["content"]),self.context)
        self.assertNotIn("not-for-model",str(messages))

    def test_refusal_not_retried(self):
        route=Mock(side_effect=providers.ProviderRefused("blocked"))
        with self.assertRaises(providers.ProviderRefused): s.propose(self.context,ENV,route,fetch)
        route.assert_called_once()

    def test_invalid_context_no_provider(self):
        ctx=copy.deepcopy(self.context);ctx["excerpts"][0]["source"]="tamper"
        route=Mock()
        with self.assertRaises(s.Rejected): s.propose(ctx,ENV,route,fetch)
        route.assert_not_called()

    def test_visibility_changed_no_provider(self):
        route=Mock()
        hidden=lambda url,cap: json.dumps({**META,"private":True,"visibility":"private"}).encode()
        with self.assertRaises(s.Rejected): s.propose(self.context,ENV,route,hidden)
        route.assert_not_called()

    def test_empty_edits_valid(self):
        good=copy.deepcopy(GOOD);good["edits"]=[]
        self.assertEqual(s.validate_proposal(json.dumps(good),self.context)["proposal"]["edits"],[])

    def test_bad_paths_ranges_anchors(self):
        for change in ({"path":B,"start":1,"end":1,"before":"consent gate"},
                       {"path":"../../file","start":1,"end":1},
                       {"start":1},{"end":5},{"start":True},{"before":"tampered"},
                       {"after":"sample local warmup"},{"after":"x"*2401}):
            candidate=copy.deepcopy(GOOD);candidate["edits"][0].update(change)
            with self.subTest(change=str(change)[:60]):
                with self.assertRaises(s.Rejected): s.validate_proposal(json.dumps(candidate),self.context)

    def test_duplicate_edit_rejected(self):
        candidate=copy.deepcopy(GOOD);candidate["edits"].append(candidate["edits"][0].copy())
        with self.assertRaises(s.Rejected): s.validate_proposal(json.dumps(candidate),self.context)

    def test_schema_refusals(self):
        for raw in ('{"findings":[],"findings":[],"edits":[],"tests":[]}', '{}','[1]',
                    'x'*(s.MAX_PROPOSAL+1),'{"status":"blocked"}','NaN'):
            with self.assertRaises(s.Rejected): s.validate_proposal(raw,self.context)
        candidate=copy.deepcopy(GOOD);candidate["commands"]=["anything"]
        with self.assertRaises(s.Rejected): s.validate_proposal(json.dumps(candidate),self.context)

    def test_findings_must_cite_excerpt(self):
        candidate=copy.deepcopy(GOOD);candidate["findings"][0]["line"]=100
        with self.assertRaises(s.Rejected): s.validate_proposal(json.dumps(candidate),self.context)

if __name__=="__main__":
    unittest.main()

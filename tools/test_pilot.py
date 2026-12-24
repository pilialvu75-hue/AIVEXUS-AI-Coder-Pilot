import copy
import json
import unittest
from unittest.mock import patch, MagicMock
import pilot
import providers

BASE = "a"*40
GOOD = {"path":pilot.TARGET,"content":"def add(a, b):\n    return a + b\n"}
EVENT = {"action":"created","repository":{"full_name":pilot.REPO,"private":False,"owner":{"id":pilot.OWNER}},"sender":{"id":pilot.OWNER},"issue":{"number":1,"user":{"id":pilot.OWNER}},"comment":{"id":456,"user":{"id":pilot.OWNER},"body":"/ai correggi la somma in demo/calculator.py"}}

RUN_ENV = {"BASE_SHA": BASE, "GITHUB_RUN_ID":"1234", "GITHUB_RUN_ATTEMPT":"1"}
RECEIPT = {"issue_number":1, "comment_id":456, "run_id":"1234",
           "run_attempt":"1", "mode":"risparmio"}

def generate(event, base, env):
    return pilot.generate(event, base, {**RUN_ENV, **env})

class TestPilot(unittest.TestCase):
    def test_event_provenance_matches_assigned_run_and_comment(self):
        proposal = {**GOOD, "base":BASE, "provenance":RECEIPT}
        pilot.verify_provenance(proposal, EVENT, RUN_ENV)
        for key, value in (("issue_number",2), ("comment_id",457),
                           ("run_id","1235"), ("run_attempt","2"),
                           ("mode","potenza"), ("issue_number",True)):
            tampered = {**proposal, "provenance":{**RECEIPT,key:value}}
            with self.assertRaises(ValueError):
                pilot.verify_provenance(tampered, EVENT, RUN_ENV)
        with self.assertRaises(ValueError):
            pilot.verify_provenance({**proposal,"base":"b"*40}, EVENT, RUN_ENV)
        with self.assertRaises(ValueError):
            pilot.verify_provenance({**GOOD,"base":BASE}, EVENT, RUN_ENV)

    def test_wrong_event_or_runtime_stops_before_provider_call(self):
        for part, key, value in (("issue","number",True), ("comment","id",0),
                                 ("comment","id","456")):
            malformed = copy.deepcopy(EVENT)
            malformed[part][key] = value
            with patch("providers.reply") as send:
                with self.assertRaises(ValueError):
                    generate(malformed, BASE, {"OPENROUTER_API_KEY":"dummy"})
                send.assert_not_called()
        for change in ({"GITHUB_RUN_ID":""},{"GITHUB_RUN_ATTEMPT":"0"}):
            with patch("providers.reply") as send:
                with self.assertRaises(ValueError):
                    generate(EVENT, BASE, {**change,"OPENROUTER_API_KEY":"dummy"})
                send.assert_not_called()

    def test_owner(self): self.assertIn("somma",pilot.authorize(EVENT))
    def test_stranger(self):
        e=copy.deepcopy(EVENT);e["comment"]["user"]["id"]=1
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_issue_author(self):
        e=copy.deepcopy(EVENT);e["issue"]["user"]["id"]=1
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_private_repo(self):
        e=copy.deepcopy(EVENT);e["repository"]["private"]=True
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_other_repo(self):
        e=copy.deepcopy(EVENT);e["repository"]["full_name"]="other/repo"
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_pr(self):
        e=copy.deepcopy(EVENT);e["issue"]["pull_request"]={}
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_no_command(self):
        e=copy.deepcopy(EVENT);e["comment"]["body"]="hi"
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_correct(self): pilot.verify(pilot.validate_model(json.dumps(GOOD)))
    def test_wrong(self):
        with self.assertRaises(ValueError): pilot.verify({"content":"def add(a,b):\n return a-b"})
    def test_path_escape(self):
        for path in ["../secret",".github/workflows/release.yml","/tmp/x"]:
            with self.assertRaises(ValueError): pilot.validate_model(json.dumps({**GOOD,"path":path}))
    def test_import(self):
        with self.assertRaises(ValueError): pilot.validate_source("import os\ndef add(a,b):\n return a+b")
    def test_call(self):
        with self.assertRaises(ValueError): pilot.validate_source("def add(a,b):\n return print(a)")
    def test_annotation(self):
        with self.assertRaises(ValueError): pilot.validate_source("def add(a: print(1),b):\n return a+b")
    def test_duplicate(self):
        with self.assertRaises(ValueError): pilot.validate_model('{"path":"x","path":"y","content":"x"}')
    def test_price(self):
        p=pilot.request_payload("test","sample")
        self.assertTrue(p["model"].endswith(":free"))
        self.assertEqual(p["provider"]["max_price"],{"prompt":0,"completion":0,"request":0})
        self.assertFalse(p["provider"]["allow_fallbacks"])
    def test_no_api_for_unauthorized(self):
        e=copy.deepcopy(EVENT);e["sender"]["id"]=1
        with patch("providers.reply") as client:
            with self.assertRaises(ValueError): generate(e,BASE,{"OPENROUTER_API_KEY":"dummy"})
            client.assert_not_called()
    def test_comment_stripped(self):
        self.assertEqual(pilot.validate_source("# bad stuff\ndef add(a,b):\n return a + b\n"),GOOD["content"])
    def test_exact_command(self):
        e=copy.deepcopy(EVENT);e["comment"]["body"] += " plus private content"
        with self.assertRaises(ValueError): pilot.authorize(e)
    def test_mock_provider(self):
        client=MagicMock()
        client.open.return_value.__enter__.return_value.read.return_value=json.dumps({"choices":[{"finish_reason":"stop","message":{"content":json.dumps(GOOD)}}]}).encode()
        with patch("providers.reply",return_value=json.loads(client.open.return_value.__enter__.return_value.read.return_value)):
            self.assertEqual(generate(EVENT,BASE,{"OPENROUTER_API_KEY":"dummy"}),{**GOOD,"base":BASE,"provenance":RECEIPT})
    def test_reject_incomplete(self):
        client=MagicMock()
        client.open.return_value.__enter__.return_value.read.return_value=json.dumps({"choices":[{"finish_reason":"length","message":{"content":json.dumps(GOOD)}}]}).encode()
        with patch("providers.reply",return_value=json.loads(client.open.return_value.__enter__.return_value.read.return_value)):
            with self.assertRaises(providers.ProviderRefused): generate(EVENT,BASE,{"OPENROUTER_API_KEY":"dummy"})

    def test_verified_fallback_order(self):
        env={"OPENROUTER_API_KEY":"a","NVIDIA_API_KEY":"b","NVIDIA_FREE_VERIFIED":"true","NVIDIA_KIMI_FREE_VERIFIED":"true","GEMINI_API_KEY":"c","GEMINI_FREE_VERIFIED":"true"}
        self.assertEqual([x[0] for x in providers.candidates(env,[{"content":"s"},{"content":"u"}])],["gemini","nvidia-kimi","nvidia-nemotron","openrouter-nemotron","openrouter-particle","openrouter-flint"])
    def test_nvidia_nemotron_independent_of_kimi(self):
        env={"NVIDIA_API_KEY":"dummy","NVIDIA_FREE_VERIFIED":"true"}
        self.assertEqual([x[0] for x in providers.candidates(env,[])],["nvidia-nemotron"])
        self.assertEqual(list(providers.candidates({"NVIDIA_API_KEY":"dummy","NVIDIA_KIMI_FREE_VERIFIED":"true"},[])),[])
    def test_unverified_disabled(self):
        self.assertEqual([x[0] for x in providers.candidates({"OPENROUTER_API_KEY":"a","NVIDIA_API_KEY":"b","GEMINI_API_KEY":"c","MISTRAL_API_KEY":"d"},[])],["openrouter-nemotron","openrouter-particle","openrouter-flint"])
    def test_network_fallback(self):
        result={"choices":[{"finish_reason":"stop","message":{"content":json.dumps(GOOD)}}]}
        with patch("providers.reply", side_effect=[providers.ProviderUnavailable(),result]) as call:
            self.assertEqual(generate(EVENT,BASE,{"OPENROUTER_API_KEY":"dummy"}),{**GOOD,"base":BASE,"provenance":RECEIPT})
            self.assertEqual(call.call_count,2)
    def test_safety_stop_no_fallback(self):
        with patch("providers.reply",side_effect=providers.ProviderRefused()) as call:
            with self.assertRaises(providers.ProviderRefused):
                generate(EVENT,BASE,{"OPENROUTER_API_KEY":"dummy"})
            self.assertEqual(call.call_count,1)
    def test_potenza_exact_owner_only(self):
        e=copy.deepcopy(EVENT)
        e["comment"]["body"]="/ai-potenza correggi la somma in demo/calculator.py"
        self.assertIn("somma",pilot.authorize(e))
        with patch("providers.route", return_value=json.dumps(GOOD)) as call:
            self.assertEqual(generate(e,BASE,{}),{**GOOD,"base":BASE,"provenance":{**RECEIPT,"mode":"potenza"}})
            self.assertEqual(call.call_args.args[2],providers.RoutingMode.POTENZA)
        e["comment"]["user"]["id"]=1
        with self.assertRaises(ValueError): pilot.authorize(e)

    def test_pilot_default_mode(self):
        with patch("providers.route", return_value=json.dumps(GOOD)) as call:
            self.assertEqual(generate(EVENT,BASE,{}),{**GOOD,"base":BASE,"provenance":RECEIPT})
            self.assertEqual(call.call_args.args[2],providers.RoutingMode.RISPARMIO)

    def test_planned_mode_order_and_unavailable_adapter(self):
        env={"OPENROUTER_API_KEY":"a","NVIDIA_API_KEY":"b","NVIDIA_FREE_VERIFIED":"true","GEMINI_API_KEY":"c","GEMINI_FREE_VERIFIED":"true",
             "COPILOT_GITHUB_TOKEN":"d","COPILOT_INCLUDED_CREDITS_VERIFIED":"true","COPILOT_HARD_STOP_VERIFIED":"true","COPILOT_PROPOSAL_VERIFIED":"true"}
        messages=[{"content":"s"},{"content":"u"}]
        free=[("gemini",True),("nvidia-nemotron",True),("openrouter-nemotron",True),("openrouter-particle",True),("openrouter-flint",True)]
        self.assertEqual(providers.planned_routes(env,messages), free+[("copilot",False)])
        self.assertEqual(providers.planned_routes(env,messages,"potenza"),[("copilot",False)]+free)
        adapter=MagicMock()
        self.assertEqual(providers.planned_routes(env,messages,copilot_client=adapter), free+[("copilot",True)])
        self.assertEqual(providers.planned_routes(env,messages,"potenza",copilot_client=adapter),[("copilot",True)]+free)
        adapter.assert_not_called()

    def test_mode_validation_before_network(self):
        with patch("providers.reply") as send:
            with self.assertRaises(ValueError): providers.route({"OPENROUTER_API_KEY":"a"},[],"unknown")
            send.assert_not_called()

    def test_copilot_all_gates_and_adapter_required(self):
        verified={"COPILOT_GITHUB_TOKEN":"dummy","COPILOT_INCLUDED_CREDITS_VERIFIED":"true","COPILOT_HARD_STOP_VERIFIED":"true","COPILOT_PROPOSAL_VERIFIED":"true"}
        adapter=MagicMock(return_value="proposal")
        for missing in verified:
            env={**verified, missing:""}
            with self.assertRaises(providers.ProviderUnavailable):
                providers.route(env,[],"potenza",copilot_client=adapter)
        adapter.assert_not_called()
        with self.assertRaises(providers.ProviderUnavailable):
            providers.route(verified,[],"potenza")
        with patch("providers.reply") as send:
            self.assertEqual(providers.route(verified,[],"potenza",copilot_client=adapter),"proposal")
            send.assert_not_called()

    def test_risparmio_never_spends_when_free_succeeds(self):
        env={"OPENROUTER_API_KEY":"a","COPILOT_GITHUB_TOKEN":"dummy","COPILOT_INCLUDED_CREDITS_VERIFIED":"true",
             "COPILOT_HARD_STOP_VERIFIED":"true","COPILOT_PROPOSAL_VERIFIED":"true"}
        adapter=MagicMock(return_value="copilot")
        result={"choices":[{"finish_reason":"stop","message":{"content":"free"}}]}
        with patch("providers.reply",return_value=result):
            self.assertEqual(providers.route(env,[],copilot_client=adapter),"free")
        adapter.assert_not_called()
        with patch("providers.reply",side_effect=providers.ProviderUnavailable()):
            self.assertEqual(providers.route(env,[],copilot_client=adapter),"copilot")
        adapter.assert_called_once_with([])

    def test_potenza_falls_back_only_for_provider_unavailability(self):
        env={"OPENROUTER_API_KEY":"a","COPILOT_GITHUB_TOKEN":"dummy","COPILOT_INCLUDED_CREDITS_VERIFIED":"true",
             "COPILOT_HARD_STOP_VERIFIED":"true","COPILOT_PROPOSAL_VERIFIED":"true"}
        result={"choices":[{"finish_reason":"stop","message":{"content":"free"}}]}
        with patch("providers.reply",return_value=result) as send:
            self.assertEqual(providers.route(env,[],"potenza",copilot_client=MagicMock(side_effect=providers.ProviderUnavailable())),"free")
            send.assert_called_once()
        with patch("providers.reply") as send:
            with self.assertRaises(providers.ProviderRefused):
                providers.route(env,[],"potenza",copilot_client=MagicMock(side_effect=providers.ProviderRefused()))
            with self.assertRaises(RuntimeError):
                providers.route(env,[],"potenza",copilot_client=MagicMock(side_effect=RuntimeError()))
            with self.assertRaises(providers.ProviderRefused):
                providers.route(env,[],"potenza",copilot_client=MagicMock(return_value=None))
            send.assert_not_called()

    def test_potenza_without_copilot_uses_verified_free_order(self):
        result={"choices":[{"finish_reason":"stop","message":{"content":"free"}}]}
        with patch("providers.reply",return_value=result) as send:
            self.assertEqual(providers.route({"OPENROUTER_API_KEY":"a"},[],"potenza"),"free")
            self.assertEqual(send.call_args.args[1]["model"],providers.MAIN_MODEL)

if __name__=="__main__": unittest.main()

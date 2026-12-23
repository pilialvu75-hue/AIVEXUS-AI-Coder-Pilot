import copy
import json
import unittest
import urllib.error
from unittest.mock import patch, MagicMock

import pilot
import providers
import groq_probe

MESSAGES = providers.groq_messages()
MODEL = "openai/gpt-oss-120b"
GOOD = {"path": pilot.TARGET, "content": "def add(a, b):\n    return a + b\n"}
ENV = {"GROQ_API_KEY": "dummy", "GROQ_FREE_VERIFIED": "true",
       **{entry[2]: "true" for entry in providers.GROQ_MODELS}}

def response(model=MODEL, **kwargs):
    return {"model": model, "choices": [{"finish_reason": "stop",
            "message": {"content": json.dumps(GOOD), **kwargs}}]}

class GroqTest(unittest.TestCase):
    def test_exact_pilot_messages(self):
        self.assertEqual(MESSAGES, pilot.request_payload(
            "Correggi add affinché restituisca la somma di a e b.",
            "def add(a, b):\n    return a - b\n")["messages"])

    def test_free_gate_and_secret_and_per_model_gate(self):
        for missing in ("GROQ_API_KEY", "GROQ_FREE_VERIFIED"):
            self.assertEqual(list(providers.candidates({**ENV, missing: ""}, MESSAGES)), [])
        for _, model, gate in providers.GROQ_MODELS:
            found = list(providers.candidates({**ENV, gate: "false"}, MESSAGES))
            self.assertEqual(len(found), 2)
            self.assertNotIn(model, [x[2]["model"] for x in found])
        self.assertEqual(list(providers.candidates({"GROQ_API_KEY": "dummy",
                        "GROQ_FREE_VERIFIED": "true"}, MESSAGES)), [])

    def test_modes_preserve_priorities(self):
        env = {**ENV, "OPENROUTER_API_KEY": "dummy"}
        free = [x[0] for x in providers.candidates(env, MESSAGES)]
        self.assertEqual(free, ["openrouter-nemotron", "openrouter-particle", "openrouter-flint",
                               "groq-gpt-oss-120b", "groq-qwen-27b", "groq-gpt-oss-20b"])
        self.assertEqual(providers.planned_routes(env, MESSAGES), [(x, True) for x in free]+[("copilot",False)])
        self.assertEqual(providers.planned_routes(env, MESSAGES, "potenza"), [("copilot",False)]+[(x,True) for x in free])

    def test_fixed_context_and_payload(self):
        for _, model, _ in providers.GROQ_MODELS:
            p = providers.groq_payload(model, MESSAGES)
            self.assertEqual(p["max_completion_tokens"],1024)
            self.assertEqual(p["tool_choice"],"none")
            self.assertNotIn("service_tier",p)
            self.assertNotIn("tools",p)
        bad = copy.deepcopy(MESSAGES)
        bad[1]["content"] = "private data"
        self.assertEqual(list(providers.candidates(ENV,bad)),[])
        with self.assertRaises(providers.ProviderRefused):
            providers.groq_payload(MODEL,bad)
        with self.assertRaises(providers.ProviderRefused):
            providers.groq_payload("paid-model",MESSAGES)

    def test_fallback_and_refusal(self):
        with patch("providers.reply", side_effect=[providers.ProviderUnavailable(), response("qwen/qwen3.8-27b")]) as send:
            self.assertEqual(json.loads(providers.route(ENV,MESSAGES)), GOOD)
            self.assertEqual(send.call_count,2)
            self.assertEqual(send.call_args.args[1]["model"],"qwen/qwen3.8-27b")
        for r in (response(refusal="blocked"), response(tool_calls=[{}]), response("wrong-model"),
                  {"model":MODEL, "choices":[]},
                  {"model":MODEL,"choices":[{"finish_reason":"length","message":{"content":"partial"}}]}):
            with patch("providers.reply",return_value=r) as send:
                with self.assertRaises(providers.ProviderRefused):
                    providers.route(ENV,MESSAGES)
                send.assert_called_once()

    def test_transport_bound_and_error_classification(self):
        p = providers.groq_payload(MODEL,MESSAGES)
        h = {"Authorization":"Bearer dummy"}
        with patch("providers.urllib.request.build_opener") as opener:
            opener.return_value.open.return_value.__enter__.return_value.read.return_value = json.dumps(response()).encode()
            self.assertEqual(providers.reply(providers.GROQ,p,h),response())
            self.assertEqual(opener.return_value.open.call_args.kwargs["timeout"],20)
            opener.return_value.open.assert_called_once()
        with patch("providers.urllib.request.build_opener") as opener:
            with self.assertRaises(providers.ProviderRefused):
                providers.reply(providers.GROQ,{**p,"service_tier":"performance"},h)
            opener.assert_not_called()
        for code, cls in ((429,providers.ProviderUnavailable),(503,providers.ProviderUnavailable),
                          (400,providers.ProviderRefused),(403,providers.ProviderRefused)):
            with patch("providers.urllib.request.build_opener") as opener:
                opener.return_value.open.side_effect=urllib.error.HTTPError(providers.GROQ,code,"private",{},None)
                with self.assertRaises(cls):
                    providers.reply(providers.GROQ,p,h)

    def test_probe_authorization_and_schema(self):
        e={"repository":{"full_name":pilot.REPO,"id":groq_probe.REPO_ID,"private":False,
            "owner":{"id":pilot.OWNER}},"sender":{"id":pilot.OWNER},"inputs":{"model":MODEL}}
        env={"GITHUB_EVENT_NAME":"workflow_dispatch","GITHUB_REPOSITORY":pilot.REPO,
             "GITHUB_REPOSITORY_ID":str(groq_probe.REPO_ID),"GITHUB_ACTOR_ID":str(pilot.OWNER),
             "GITHUB_REF":"refs/heads/main","GROQ_PROBE_MODEL":MODEL,"GROQ_API_KEY":"dummy","GROQ_FREE_VERIFIED":"true"}
        with patch("providers.reply",return_value=response()) as send:
            self.assertEqual(groq_probe.probe(e,env),MODEL)
            send.assert_called_once()
        for key,value in (("GROQ_FREE_VERIFIED","false"),("GITHUB_REF","refs/heads/other"),
                          ("GROQ_PROBE_MODEL","paid"),("GITHUB_ACTOR_ID","1"),("GROQ_API_KEY","")):
            with patch("providers.reply") as send:
                with self.assertRaises(ValueError):
                    groq_probe.probe(e,{**env,key:value})
                send.assert_not_called()
        with patch("providers.reply",return_value=response(content=json.dumps({**GOOD,"content":"def add(a,b):\n    return a-b\n"}))):
            with self.assertRaises(ValueError):
                groq_probe.probe(e,env)

if __name__ == "__main__":
    unittest.main()

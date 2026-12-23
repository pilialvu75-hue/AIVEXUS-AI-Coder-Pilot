"""Bounded provider fallback for synthetic public pilot; no paid route."""
import json
import urllib.error
import urllib.request
from urllib.parse import urlparse

OPENROUTER = "https://openrouter.ai/api/v1/chat/completions"
NVIDIA = "https://integrate.api.nvidia.com/v1/chat/completions"
GEMINI = "https://generativelanguage.googleapis.com/v1beta/models/gemini-helium:generateContent"
MAIN_MODEL = "nvidia/nemotron-3-ultra-550b-a55b:free"
FLINT_MODEL = "recursive/flint-v1.1:free"
PARTICLE_MODEL = "particle-ai/particle-1:free"
MAX_RESPONSE = 128000
# Mistral Free currently has no API allowance; not admitted to this router.
MISTRAL_STATUS = "disabled-no-free-api-allowance"

class ProviderUnavailable(Exception):
    pass
class ProviderRefused(Exception):
    pass
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise ProviderRefused("redirect refused")

def free_payload(model, messages):
    if model not in (MAIN_MODEL, PARTICLE_MODEL, FLINT_MODEL):
        raise ValueError("unapproved router model")
    return {"model": model, "messages": messages, "max_tokens": 2048,
            "temperature": 0.1, "provider": {"allow_fallbacks": False,
            "data_collection": "deny", "max_price": {"prompt": 0, "completion": 0, "request": 0}}}

def reply(endpoint, payload, headers):
    if endpoint not in (OPENROUTER,NVIDIA,GEMINI):
        raise ProviderRefused("unapproved endpoint")
    req = urllib.request.Request(endpoint, data=json.dumps(payload).encode(),
        headers={"Content-Type":"application/json",**headers})
    try:
        with urllib.request.build_opener(NoRedirect()).open(req, timeout=100) as response:
            raw=response.read(MAX_RESPONSE+1)
    except urllib.error.HTTPError as error:
        # Never pass provider body or request headers to logs or another
        # service. Do not retry policy/invalid-request (e.g. 400/403) failures.
        if error.code in (401,402,404,408,429,500,502,503,504):
            raise ProviderUnavailable("HTTP "+str(error.code)) from None
        raise ProviderRefused("HTTP "+str(error.code)) from None
    except (TimeoutError, urllib.error.URLError):
        raise ProviderUnavailable("transport unavailable") from None
    if len(raw)>MAX_RESPONSE:
        raise ProviderRefused("oversized response")
    return json.loads(raw)

def text_reply(data, route):
    if route=="gemini":
        if data.get("promptFeedback",{}).get("blockReason"):
            raise ProviderRefused("provider blocked request")
        candidate=data["candidates"][0]
        if candidate.get("finishReason")!="STOP":
            raise ProviderRefused("nonterminal/refused response")
        return "".join(part.get("text","") for part in candidate["content"]["parts"] if not part.get("thought"))
    choice=data["choices"][0]
    if choice.get("finish_reason")!="stop" or choice["message"].get("refusal"):
        raise ProviderRefused("nonterminal/refused response")
    return choice["message"]["content"]

def candidates(env,messages):
    # Gemini/NVIDIA require explicit confirmation of free-only project/endpoint
    # before putting their key into this isolated pilot.
    key=env.get("GEMINI_API_KEY")
    if key and env.get("GEMINI_FREE_VERIFIED")=="true":
        yield ("gemini",GEMINI,{"systemInstruction":{"parts":[{"text":messages[0]["content"]}]},
           "contents":[{"role":"user","parts":[{"text":messages[1]["content"]}]}],
           "generationConfig":{"maxOutputTokens":2048,"temperature":0.1,"responseMimeType":"application/json"}},
           {"x-goog-api-key":key})
    key=env.get("NVIDIA_API_KEY")
    if key and env.get("NVIDIA_FREE_VERIFIED")=="true" and env.get("NVIDIA_KIMI_FREE_VERIFIED")=="true":
        yield ("nvidia-kimi",NVIDIA,{"model":"moonshotai/kimi-k3.1-pro","messages":messages,
            "max_tokens":2048,"reasoning_effort":"low"},{"Authorization":"Bearer "+key})
    if key and env.get("NVIDIA_FREE_VERIFIED")=="true":
        yield ("nvidia-nemotron",NVIDIA,{"model":"nvidia/nemotron-3-ultra-550b-a55b","messages":messages,
            "max_tokens":2048,"temperature":0.1},{"Authorization":"Bearer "+key})
    key=env.get("OPENROUTER_API_KEY")
    if key:
        yield ("openrouter-nemotron", OPENROUTER, free_payload(MAIN_MODEL,messages), {"Authorization":"Bearer "+key})
    key=env.get("OPENROUTER_API_KEY")
    if key:
        yield ("openrouter-particle",OPENROUTER,free_payload(PARTICLE_MODEL,messages),{"Authorization":"Bearer "+key})
        yield ("openrouter-flint",OPENROUTER,free_payload(FLINT_MODEL,messages),{"Authorization":"Bearer "+key})

def route(env,messages):
    for name,url,payload,headers in candidates(env,messages):
        try:
            result = text_reply(reply(url,payload,headers),name)
        except ProviderUnavailable:
            print("PROVIDER_UNAVAILABLE",name)
            continue
        print("PROVIDER_RESPONDED",name)
        return result
    raise ProviderUnavailable("no confirmed free provider available")

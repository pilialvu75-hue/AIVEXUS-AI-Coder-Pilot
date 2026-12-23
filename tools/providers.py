"""Bounded provider fallback for synthetic public pilot; no paid route."""
import json
import urllib.error
import urllib.request
from enum import Enum

OPENROUTER = "https://openrouter.ai/api/v1/chat/completions"
NVIDIA = "https://integrate.api.nvidia.com/v1/chat/completions"
GEMINI = "https://generativelanguage.googleapis.com/v1beta/models/gemini-helium:generateContent"
MAIN_MODEL = "nvidia/nemotron-3-ultra-550b-a55b:free"
FLINT_MODEL = "recursive/flint-v1.1:free"
PARTICLE_MODEL = "particle-ai/particle-1:free"
MAX_RESPONSE = 128000
# Mistral Free currently has no API allowance; not admitted to this router.
MISTRAL_STATUS = "disabled-no-free-api-allowance"

class RoutingMode(str, Enum):
    RISPARMIO = "risparmio"
    POTENZA = "potenza"

def routing_mode(value=None):
    if value is None:
        return RoutingMode.RISPARMIO
    return RoutingMode(value)

def copilot_ready(env, client):
    # This gate is independent of route preference and the SDK smoke test.
    # No built-in Copilot proposal adapter exists yet. All flags and a
    # dedicated callable are required; the workflow deliberately passes none.
    return (callable(client) and bool(env.get("COPILOT_GITHUB_TOKEN"))
            and env.get("COPILOT_INCLUDED_CREDITS_VERIFIED") == "true"
            and env.get("COPILOT_HARD_STOP_VERIFIED") == "true"
            and env.get("COPILOT_PROPOSAL_VERIFIED") == "true")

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

def planned_routes(env, messages, mode=None, *, copilot_client=None):
    """Report preference, distinguishing eligible routes from a gated Copilot."""
    selected = routing_mode(mode)
    free = [(candidate[0], True) for candidate in candidates(env, messages)]
    copilot = [("copilot", copilot_ready(env, copilot_client))]
    return copilot + free if selected is RoutingMode.POTENZA else free + copilot

def route(env, messages, mode=None, *, copilot_client=None):
    """Try authorized providers only, in the chosen order.

    Future Copilot adapter contract: callable(messages) returns a complete
    proposal string. Only ProviderUnavailable permits failover; refusal,
    malformed output and unknown failures stop safely. No adapter is installed
    in the current workflow; an entitlement probe alone cannot authorize it.
    """
    selected = routing_mode(mode)
    free = {candidate[0]: candidate[1:] for candidate in candidates(env, messages)}
    for name, enabled in planned_routes(env, messages, selected, copilot_client=copilot_client):
        if not enabled:
            print("PROVIDER_SKIPPED", name, "UNVERIFIED_OR_UNAVAILABLE_ADAPTER")
            continue
        try:
            if name == "copilot":
                result = copilot_client(messages)
                if (not isinstance(result, str) or not result or
                        len(result.encode("utf-8")) > MAX_RESPONSE):
                    raise ProviderRefused("invalid Copilot proposal")
            else:
                url, payload, headers = free[name]
                result = text_reply(reply(url, payload, headers), name)
        except ProviderUnavailable:
            print("PROVIDER_UNAVAILABLE", name)
            continue
        print("PROVIDER_RESPONDED", name)
        return result
    raise ProviderUnavailable("no confirmed authorized provider available")

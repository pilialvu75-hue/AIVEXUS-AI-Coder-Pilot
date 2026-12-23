"""Single owner-dispatched, public synthetic Groq qualification. Never opens a PR."""
import json
import os
import sys
import time
from pathlib import Path
import pilot
import providers

REPO_ID = 1508533537

def authorize(event, env):
    repository, sender = event["repository"], event["sender"]
    model = env.get("GROQ_PROBE_MODEL")
    if (env.get("GITHUB_EVENT_NAME") != "workflow_dispatch"
            or env.get("GITHUB_REPOSITORY") != pilot.REPO
            or env.get("GITHUB_REPOSITORY_ID") != str(REPO_ID)
            or env.get("GITHUB_ACTOR_ID") != str(pilot.OWNER)
            or env.get("GITHUB_REF") != "refs/heads/main"
            or repository.get("full_name") != pilot.REPO
            or repository.get("id") != REPO_ID
            or repository.get("private") is not False
            or repository.get("owner", {}).get("id") != pilot.OWNER
            or sender.get("id") != pilot.OWNER
            or event.get("inputs", {}).get("model") != model
            or model not in {entry[1] for entry in providers.GROQ_MODELS}
            or env.get("GROQ_FREE_VERIFIED") != "true"
            or not env.get("GROQ_API_KEY")):
        raise ValueError("unapproved qualification")
    return model

def probe(event, env):
    model = authorize(event, env)
    payload = providers.groq_payload(model, providers.groq_messages())
    data = providers.reply(providers.GROQ, payload, {"Authorization": "Bearer " + env["GROQ_API_KEY"]})
    proposal = pilot.validate_model(providers.groq_reply(data, model))
    pilot.verify(proposal)
    # No model output, headers, raw exception or provider secrets returned.
    return model

def main():
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8"))
    start = time.monotonic()
    model = probe(event, os.environ)
    print("GROQ_SYNTHETIC_PROBE_PASS", model, round(time.monotonic()-start, 2))

if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print("Groq qualification stopped safely:", type(exc).__name__, file=sys.stderr)
        sys.exit(1)

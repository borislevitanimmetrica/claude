"""A chain of LLM models, tried in order, for the address and operator steps.

boris 2026-12-03: "The Gemini LLM model is returning 503 reliably. Switch to
a different model (try different Gemini, Anthropic, OpenAI models) and limit
the number of attempts before switching models to 3."

THE CHAIN, in this order, each model once:
  1. LLM_MODEL on LLM_API_URL with LLM_API_KEY, as before.
  2. LLM_MODELS, if set: a comma separated list of wire:model, for example
     gemini:gemini-3.5-flash-lite. A model on the wire of step 1 uses its
     URL and key; another wire uses its default URL and key below.
  3. Every other model each provider lists for the key, from its own model
     list, so no model name is guessed:
       gemini     GEMINI_API_KEY, or LLM_API_KEY when step 1 is Gemini;
                  models offering generateContent, flash first, then pro,
                  then flash-lite, then the rest
       anthropic  ANTHROPIC_API_KEY, or LLM_API_KEY when step 1 is Anthropic;
                  in the order the list gives, newest first
       openai     OPENAI_API_KEY, or LLM_API_KEY when step 1 is OpenAI;
                  gpt models only, newest name first
     at most LLM_MAX_PER_WIRE of each, default 6. A provider with no key is
     skipped, and the run says so.

KEYS are read from the environment, and, for any not set there, from the
file /home/boris/.config/trugeo/llm.env (LLM_ENV_FILE to use another), one
NAME=value per line, so they survive a new terminal. Free keys, no card:
  GEMINI_API_KEY      Google AI Studio, aistudio.google.com, Get API key;
                      GOOGLE_API_KEY, GEMINI_KEY, GOOGLE_GENAI_API_KEY,
                      GOOGLE_AI_API_KEY, GOOGLE_GEMINI_API_KEY and
                      GENAI_API_KEY are accepted for it
  GROQ_API_KEY        console.groq.com, API Keys
  OPENROUTER_API_KEY  openrouter.ai, Keys; only models whose id ends :free
                      are used, 50 requests a day without credit
Anthropic and OpenAI keys work too but need paid credit.

EACH MODEL gets at most LLM_ATTEMPTS tries, default 3. A rate limit, an
overloaded server (HTTP 429, 500, 502, 503, 504), a network failure or an
empty reply is tried again after LLM_RETRY_SLEEP times the attempt number
seconds, default 15; after the third, the next model. A refusal that will not
change (HTTP 400, 401, 403, 404) goes to the next model at once.
"""

import json
import os
import re
import time
import urllib.error
import urllib.request

import llm_adjudicate as llm

DEFAULT_URL = {"gemini": "https://generativelanguage.googleapis.com/v1beta",
               "groq": "https://api.groq.com/openai/v1/chat/completions",
               "openrouter": "https://openrouter.ai/api/v1/chat/completions",
               "anthropic": "https://api.anthropic.com/v1/messages",
               "openai": "https://api.openai.com/v1/chat/completions"}
KEY_ENV = {"gemini": "GEMINI_API_KEY", "groq": "GROQ_API_KEY", "openrouter": "OPENROUTER_API_KEY",
           "anthropic": "ANTHROPIC_API_KEY", "openai": "OPENAI_API_KEY"}
WIRE_OF = {"gemini": "gemini", "groq": "openai", "openrouter": "openai",
           "anthropic": "anthropic", "openai": "openai"}
PROVIDERS = ("gemini", "groq", "openrouter", "anthropic", "openai")
GEMINI_ALIASES = ("GOOGLE_API_KEY", "GEMINI_KEY", "GOOGLE_GENAI_API_KEY", "GOOGLE_AI_API_KEY",
                  "GOOGLE_GEMINI_API_KEY", "GENAI_API_KEY")
ENV_FILE = os.environ.get("LLM_ENV_FILE", "/home/boris/.config/trugeo/llm.env")
FILE_KEYS = ("LLM_API_URL", "LLM_API_KEY", "LLM_MODEL", "LLM_WIRE", "LLM_MODELS") + tuple(KEY_ENV.values())


def load_env_file(log=print):
    """Fill the variables above that the environment leaves unset from
    ENV_FILE. Returns the names taken from it."""
    taken = []
    try:
        with open(ENV_FILE, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except FileNotFoundError:
        return taken
    except OSError as e:
        log("  LLM: cannot read %s: %s" % (ENV_FILE, e))
        return taken
    for ln in lines:
        ln = ln.strip()
        if not ln or ln.startswith("#") or "=" not in ln:
            continue
        name, _, value = ln.partition("=")
        name = name.strip()
        if name.startswith("export "):
            name = name[7:].strip()
        value = value.strip().strip('"').strip("'")
        if name in GEMINI_ALIASES:
            name = "GEMINI_API_KEY"
        if name in FILE_KEYS and value and not os.environ.get(name, "").strip():
            os.environ[name] = value
            taken.append(name)
    if taken:
        log("  LLM: %s read from %s" % (", ".join(taken), ENV_FILE))
    return taken
RETRYABLE = (429, 500, 502, 503, 504)
SKIP_WORDS = ("embed", "tts", "audio", "image", "live", "vision", "realtime", "transcribe",
              "search", "moderation", "whisper", "dall", "aqa", "learnlm", "robotics", "computer")


def _get_json(url, headers, timeout=30):
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))


def _gemini_models(url, key):
    base = url.split("/models")[0].rstrip("/")
    if "/v1" not in base:
        base = base + "/v1beta"
    out, token = [], ""
    for _ in range(10):
        q = base + "/models?pageSize=1000" + ("&pageToken=" + token if token else "")
        d = _get_json(q, {"x-goog-api-key": key})
        for m in d.get("models", []):
            name = m.get("name", "").split("/")[-1]
            if "generateContent" in (m.get("supportedGenerationMethods") or []) \
                    and name.startswith("gemini") and not any(w in name for w in SKIP_WORDS):
                out.append(name)
        token = d.get("nextPageToken") or ""
        if not token:
            break

    def rank(n):
        tier = 3
        if "flash" in n and "lite" not in n:
            tier = 0
        elif "pro" in n:
            tier = 1
        elif "lite" in n:
            tier = 2
        preview = 1 if ("preview" in n or "exp" in n) else 0
        return (preview, tier, [-int(x) for x in re.findall(r"\d+", n)], n)
    return sorted(set(out), key=rank)


def _anthropic_models(url, key):
    base = url.split("/v1/")[0].rstrip("/") + "/v1/models?limit=100"
    d = _get_json(base, {"x-api-key": key, "anthropic-version": "2023-06-01"})
    return [m["id"] for m in d.get("data", []) if m.get("id")]


def _groq_models(url, key):
    base = url.split("/chat/completions")[0].rstrip("/") + "/models"
    d = _get_json(base, {"Authorization": "Bearer " + key})
    ids = [m["id"] for m in d.get("data", []) if m.get("id") and m.get("active", True) is not False
           and not any(w in m["id"] for w in SKIP_WORDS + ("guard",))]
    return sorted(set(ids), key=lambda n: (0 if "120b" in n or "70b" in n else 1, n))


def _openrouter_models(url, key):
    base = url.split("/chat/completions")[0].rstrip("/") + "/models"
    d = _get_json(base, {"Authorization": "Bearer " + key})
    return [m["id"] for m in d.get("data", []) if str(m.get("id", "")).endswith(":free")]


def _openai_models(url, key):
    base = url.split("/chat/completions")[0].rstrip("/") + "/models"
    d = _get_json(base, {"Authorization": "Bearer " + key})
    ids = [m["id"] for m in d.get("data", []) if m.get("id", "").startswith("gpt")
           and not any(w in m["id"] for w in SKIP_WORDS)]
    return sorted(set(ids), reverse=True)


LISTERS = {"gemini": _gemini_models, "groq": _groq_models, "openrouter": _openrouter_models,
           "anthropic": _anthropic_models, "openai": _openai_models}


def provider_of(url):
    u = url.lower()
    if "groq.com" in u:
        return "groq"
    if "openrouter.ai" in u:
        return "openrouter"
    return llm.infer_wire(url)


def build_chain(log=print):
    """[(wire, url, key, model)], first entry the primary. Empty when no
    model and key are configured at all."""
    load_env_file(log)
    for alias in GEMINI_ALIASES:
        if not os.environ.get("GEMINI_API_KEY", "").strip() and os.environ.get(alias, "").strip():
            os.environ["GEMINI_API_KEY"] = os.environ[alias].strip()
            log("  LLM: the Gemini key is taken from " + alias)
    url = os.environ.get("LLM_API_URL", "").strip()
    key = os.environ.get("LLM_API_KEY", "").strip()
    model = os.environ.get("LLM_MODEL", "").strip()
    primary_wire = os.environ.get("LLM_WIRE", "").strip().lower() or (provider_of(url) if url else "")
    if primary_wire and primary_wire not in WIRE_OF:
        raise SystemExit("LLM_WIRE must be one of " + ", ".join(PROVIDERS) + ", not " + repr(primary_wire))
    chain, seen = [], set()

    def access(wire):
        if wire == primary_wire and url and key:
            return url, key
        k = os.environ.get(KEY_ENV[wire], "").strip()
        return (DEFAULT_URL[wire], k) if k else (None, None)

    def add(wire, m):
        u, k = access(wire)
        if u and m and (wire, m) not in seen:
            seen.add((wire, m))
            chain.append((wire, u, k, m))

    if url and key and model:
        add(primary_wire, model)
    for item in [x.strip() for x in os.environ.get("LLM_MODELS", "").split(",") if x.strip()]:
        wire, _, m = item.partition(":")
        if wire.lower() not in WIRE_OF or not m:
            raise SystemExit("LLM_MODELS entries must be provider:model, provider one of "
                             + ", ".join(PROVIDERS) + "; not " + repr(item))
        if access(wire.lower())[0] is None:
            log("  LLM: no key for %s, so %s is skipped; set %s" % (wire, m, KEY_ENV[wire.lower()]))
        add(wire.lower(), m)
    try:
        per = max(0, int(os.environ.get("LLM_MAX_PER_WIRE", "6")))
    except ValueError:
        raise SystemExit("LLM_MAX_PER_WIRE must be a whole number")
    for wire in PROVIDERS:
        u, k = access(wire)
        if u is None:
            log("  LLM: no %s key, so no %s models are tried; set %s to add them"
                % (wire, wire, KEY_ENV[wire]))
            continue
        try:
            names = LISTERS[wire](u, k)
        except (urllib.error.URLError, OSError, ValueError, KeyError) as e:
            log("  LLM: could not list the %s models, %s; skipped"
                % (wire, llm.one_line(getattr(e, "reason", e))[:120]))
            continue
        for m in [n for n in names if (wire, n) not in seen][:per]:
            add(wire, m)
    return chain


def _call(provider, url, key, model, prompt, timeout):
    wire = WIRE_OF[provider]
    if wire != "openai":
        return llm.WIRES[wire](url, key, model, prompt, timeout)
    try:
        return llm.call_openai(url, key, model, prompt, timeout)
    except urllib.error.HTTPError as e:
        body = ""
        try:
            body = e.read().decode("utf-8", "replace")
        except Exception:
            pass
        if e.code != 400 or "temperature" not in body:
            raise
    req = urllib.request.Request(url, data=json.dumps({
        "model": model, "messages": [{"role": "user", "content": prompt}]}).encode("utf-8"), method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("Authorization", "Bearer " + key)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read().decode("utf-8"))["choices"][0]["message"]["content"]


def ask(chain, prompt, timeout=300, log=print, stats=None, deadline=None):
    """(reply text, 'wire:model' that answered, '') or (None, '', the last
    failure). Starts at chain[0]; a model that fails is moved to the end so
    the next request starts with one that worked.

    A reply Gemini withholds with finishReason SAFETY is final for that
    model: it goes to the next at once. boris's rerun of 2026-12-20 spent
    about 12 minutes before the first answer, retrying three models that
    returned SAFETY. When stats is a dict, stats['safety'] counts the models
    that ended on SAFETY in this call, so a caller can split the prompt.
    stats['transient'] counts those that ended on an overload, rate limit,
    timeout or empty reply, stats['permanent'] those refused for good (400,
    401, 403, 404). boris's rerun of 2026-12-21 split batches where one model
    said SAFETY and the others were overloaded, and ran out its 2 hours.

    deadline, a time.time() value: after the first attempt no further attempt
    or model is tried once it is reached, and stats['budget'] is set; each
    request's timeout is cut to the time left. The same rerun spent up to 5
    minutes in one request and over 20 in one call."""
    if stats is not None:
        stats.update({"safety": 0, "transient": 0, "permanent": 0, "budget": 0})

    def out_of_time():
        if deadline is not None and time.time() >= deadline:
            if stats is not None:
                stats["budget"] = 1
            return True
        return False
    first = True
    try:
        attempts = max(1, int(os.environ.get("LLM_ATTEMPTS", "3")))
        pause = float(os.environ.get("LLM_RETRY_SLEEP", "15"))
    except ValueError:
        raise SystemExit("LLM_ATTEMPTS and LLM_RETRY_SLEEP must be numbers")
    last = "no model configured"
    for _ in range(len(chain)):
        wire, url, key, model = chain[0]
        name = wire + ":" + model
        ended = "transient"
        for attempt in range(1, attempts + 1):
            if not first and out_of_time():
                return None, "", "the time budget ran out; last " + last
            first = False
            t = timeout if deadline is None else max(5, min(timeout, deadline - time.time()))
            try:
                text = _call(wire, url, key, model, prompt, t)
                if not (text or "").strip():
                    raise ValueError("an empty reply")
                return text, name, ""
            except urllib.error.HTTPError as e:
                last = "%s HTTP %d" % (name, e.code)
                ended = "transient"
                if e.code not in RETRYABLE:
                    ended = "permanent"
                    break
            except Exception as e:
                last = llm.one_line(name + " " + type(e).__name__ + ": " + str(e))[:200]
                ended = "transient"
                if "finishReason SAFETY" in str(e):
                    ended = "safety"
                    break
            if attempt < attempts:
                wait = pause * attempt
                if deadline is not None and time.time() + wait >= deadline:
                    if stats is not None:
                        stats[ended] += 1
                        stats["budget"] = 1
                    return None, "", "the time budget ran out; last " + last
                log("  the LLM request failed, %s; waiting %.0f s, attempt %d of %d"
                    % (last, wait, attempt + 1, attempts))
                time.sleep(wait)
        if stats is not None:
            stats[ended] += 1
        log("  %s failed: %s; switching model" % (name, last))
        chain.append(chain.pop(0))
    return None, "", last

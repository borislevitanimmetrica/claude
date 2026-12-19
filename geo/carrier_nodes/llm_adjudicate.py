"""
llm_adjudicate.py

STEP 3 of the algorithm, as a program rather than a conversation.

Boris 2026-11-25: "Any LLM can be used." His step 3 is: remaining matches go
through an LLM to determine whether there is any relationship between the two
brands, and if there is, record it. Until now that adjudication happened in
chat, which does not scale: 100 pairs are queued and there would be thousands
if the pre-filter were removed.

Reads the pairs that need deciding, asks an LLM about each, and writes the
verdict file that load_llm_pairings.sql already consumes. Standard library
only, so there is nothing to install.

WHAT THE PROMPT ASKS, AND WHY IT CHANGED. boris's step 3 is worded "whether
there is any relationship between the two brands". Run that way on
2026-11-25, gemini-3.6-flash answered the 25 queued pairs 25 for 25 related,
and it was right every time as corporate fact: nine of them were sister
brands under Astound Broadband, plus Cablevision and Suddenlink under Altice
and Level 3 and Quantum Fiber under Lumen. Those are real relationships and
useless ones, because Grande builds in Texas and RCN around Chicago, so
merging them attaches one ISP's address space to ground it does not serve.
boris then ruled: "keep the sister brands separate".

So the prompt below asks whether the two names denote the SAME SERVING
NETWORK, not whether the companies are related. This is not a change to the
algorithm, which is still table, then exact match, then LLM. It is a
narrowing of the question put to the LLM at step 3, and it changes the answer
on exactly the sister-brand pairs and nowhere else: a renaming still answers
y, because the plant is the same plant. Verified: 12 of the 25 queued pairs
moved from related to separate, all 12 correctly, and none of the 32 settled
pairs moved at all.

TWO INSTABILITIES FOUND AFTERWARDS, ONE FIXED AND ONE NOT.

The first is run to run. From a byte-identical prompt at temperature 0,
Optimum against Suddenlink answered y on one run and n on another. --votes
handles it: ask several times, record only where every run agrees, flag the
rest. Measured, that isolates exactly that one pair out of the 25.

The second is NOT fixed and is worse, because --votes cannot see it. The
verdict depends on WHAT ELSE IS IN THE BATCH. Grande against RCN answered n
unanimously over three votes inside a batch of 25, and y unanimously over
three votes when sent alone, reasoning that the two were "merged and
rebranded together under Astound Broadband". Within a batch the answer is
stable, so repeated voting on the same batch confirms a verdict that a
different batch would reverse.

The last three paragraphs of the prompt address that: a merger is not a
rebrand, the test is whether one subscriber address could be served by both
names, and each pair is judged alone. MEASURED, not assumed, by
prompt_stability_check.py on gemini-3.1-flash-lite with three votes per
question, asking all 25 queued pairs both alone and inside one batch of 25:

    21 of 25 answered the same both ways
     4 of 25 did not

Grande against RCN, the case that exposed the problem, is now a stable n
both ways, and all nine Astound sister pairs are stable n. Every
trading-name and legal-entity pair is a stable y.

THE FOUR THAT REMAIN ARE TWO QUESTIONS, each appearing twice as entity
variants: Level 3 against Quantum Fiber, and Optimum against Suddenlink.
Both are the same kind of ambiguity, a rebrand or asset transfer inside one
holding company, and the model answers y when asked alone and n when asked
beside the sister-brand cases. More prompt wording is the wrong tool for
them, because the question is not really about names: whether the two labels
cover the same premises is a fact in the BDC footprint, which
brand_footprint_overlap_direct.sql measures directly. Where the corporate
story is ambiguous, use the geography and not another opinion.

So the operating rule is: run prompt_stability_check.py before loading, and
send whatever it flags to the footprint measurement rather than recording it.

PROVIDER AGNOSTIC, because I do not know which API he has and will not guess.
Everything comes from the environment:

    LLM_API_URL   the endpoint. Required.
    LLM_API_KEY   the key. Required.
    LLM_MODEL     the model name. Required.
    LLM_WIRE      openai, anthropic or gemini. Optional; inferred from the
                  URL host, which covers the three endpoints below.
    LLM_THINKING_BUDGET   gemini only, optional. Send 0 to switch thinking
                  off on models that support the control, which stops a
                  thinking budget from consuming the output allowance.

Three wire formats, which cover what is actually deployed:

    openai      POST .../chat/completions, Authorization: Bearer
                spoken by OpenAI, Azure, Groq, Together, vLLM, Ollama,
                OpenRouter
    anthropic   POST https://api.anthropic.com/v1/messages, x-api-key
    gemini      POST https://generativelanguage.googleapis.com
                /v1beta/models/MODEL:generateContent, x-goog-api-key

Boris 2026-11-03 asked for a keyless test on Anthropic, or Gemini because it
is free. Measured against the live endpoints that day, neither is keyless:

    Anthropic, no key                 401 "x-api-key header is required"
    Anthropic, invalid x-api-key      401 "invalid x-api-key"
    Gemini, no key                    403 PERMISSION_DENIED
    Gemini, invalid x-goog-api-key    400 API_KEY_INVALID

Those two invalid-key probes are what fixed the header names used below.
Gemini is free of charge on its free tier, so it is the cheapest of the
three, but it still needs a key from Google AI Studio. Everything in this
file other than the vendors' own replies is tested by
llm_adjudicate_test.py, which serves each vendor's response envelope from a
local HTTP server, so the wires are verified without any key at all.

IT NEVER INVENTS A VERDICT. If a call fails, times out, returns something
unparseable, or omits a pair, that pair is written as 'flag' with the reason
stating exactly what happened. A failure must never read as "related",
because a wrong 'y' silently attaches one carrier's plant to another's
address space. The loader also rejects any row with an empty reason.

RESUMABLE. Pairs already carrying a verdict in the output file are skipped,
so an interrupted run continues where it stopped and costs nothing twice.

USAGE. Set LLM_API_URL, LLM_API_KEY and LLM_MODEL, then pass --todo with
the queue that load_llm_pairings.sql writes and --out with the verdict file
to produce. Each command below is one line, nothing to continue:

    python3 CARRIER_NODES/llm_adjudicate.py --todo QUEUE --out VERDICTS
    python3 CARRIER_NODES/llm_adjudicate.py --todo QUEUE --dry-run

--dry-run prints the first prompt, calls nothing and needs no key. The two
capitalised words are paths; the runnable form with the real paths is in the
chat message that shipped this file, not here, so that no line of this
docstring can be pasted and run by accident.
"""

import argparse
import csv
import json
import os
import sys
import time
import urllib.error
import urllib.request

PROMPT_HEADER = """You are deciding whether pairs of US broadband carrier names refer to the same serving network.

For each numbered pair, answer whether the two names denote one network of physical plant serving the same places, rather than merely two companies that are connected somehow.

Answer y when one name is a trading name, brand, shortened form, former name or legal entity of the other, or when one operator took over the plant of the other and now serves those same premises under its own name. A renaming is y, because the plant is the same plant under a new label.

Answer n when the two are separate networks that merely share an owner. Sister brands of one holding company, built in different parts of the country, are n even though the corporate relationship is real. A parent company owning both is not enough.

A MERGER IS NOT A REBRAND. When two operators are bought by the same company, or merged on paper, and each still serves the cities it built, the answer is n. Being combined under one holding company, one umbrella brand or one stock ticker does not join the plant. Ask whether a subscriber at a given address could be served by both names. If the two names cover different addresses, answer n however tightly the companies are tied.

Decide each pair only on the two names in it. Do not let the other pairs in this list change your answer.

Answer n when the names merely share a word, a region or an industry term, or when they are different companies that happen to sound alike. Sharing a place name or a generic word is NOT a relationship.

Answer unsure when you cannot establish it. Do not guess.

Reply with one line per pair, in this exact format and nothing else:

NUMBER|y|short reason
NUMBER|n|short reason
NUMBER|unsure|short reason

The reason must be one clause, under 160 characters, stating the basis.

Pairs:
"""


def read_pairs(path):
    """The todo file as written by load_llm_pairings.sql: ipapi_side,
    bdc_side, verdict, reason."""
    pairs = []
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.reader(handle, delimiter="\t")
        header = next(reader, None)
        if header is None:
            raise SystemExit("the todo file is empty: " + path)
        for row in reader:
            if len(row) < 2 or not row[0].strip() or not row[1].strip():
                continue
            pairs.append((row[0], row[1]))
    return pairs


def read_done(path):
    """Verdicts already decided, so a rerun costs nothing twice."""
    done = {}
    if not os.path.exists(path):
        return done
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.reader(handle, delimiter="\t")
        next(reader, None)
        for row in reader:
            if len(row) >= 4 and row[2].strip():
                done[(row[0], row[1])] = (row[2].strip(), row[3])
    return done


def build_prompt(batch):
    lines = [PROMPT_HEADER]
    for index, (left, right) in enumerate(batch, start=1):
        lines.append(str(index) + ". " + left + "  ||  " + right)
    return "\n".join(lines)


def call_openai(url, key, model, prompt, timeout):
    body = json.dumps({
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "temperature": 0,
    }).encode("utf-8")
    request = urllib.request.Request(url, data=body, method="POST")
    request.add_header("Content-Type", "application/json")
    request.add_header("Authorization", "Bearer " + key)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        payload = json.loads(response.read().decode("utf-8"))
    return payload["choices"][0]["message"]["content"]


def call_anthropic(url, key, model, prompt, timeout):
    body = json.dumps({
        "model": model,
        "max_tokens": 4096,
        "temperature": 0,
        "messages": [{"role": "user", "content": prompt}],
    }).encode("utf-8")
    request = urllib.request.Request(url, data=body, method="POST")
    request.add_header("Content-Type", "application/json")
    request.add_header("x-api-key", key)
    request.add_header("anthropic-version", "2023-06-01")
    with urllib.request.urlopen(request, timeout=timeout) as response:
        payload = json.loads(response.read().decode("utf-8"))
    return "".join(block.get("text", "") for block in payload["content"])


def one_line(text):
    """Reasons go into carrier_alias_tbl and get read by eye, so collapse
    every whitespace run to one space. A vendor error body arrives as
    pretty-printed JSON spanning a dozen lines; left alone it becomes a
    quoted multi-line CSV field that is correct but unreadable."""
    return " ".join(str(text).split())


def gemini_url(url, model):
    """Gemini puts the model in the path, so accept either the full
    generateContent URL or the API base and build the rest."""
    url = url.rstrip("/")
    if ":generateContent" in url:
        return url
    if url.endswith("/models"):
        return url + "/" + model + ":generateContent"
    if "/v1beta" in url or "/v1/" in url or url.endswith("/v1"):
        return url + "/models/" + model + ":generateContent"
    return url + "/v1beta/models/" + model + ":generateContent"


def gemini_text(payload):
    """The reply text, or an exception naming why there is none.

    Gemini can answer with no text in several ways that all have to become a
    flag rather than a crash or a silent empty string: the prompt itself can
    be blocked, the candidate list can be absent, a candidate can stop on
    MAX_TOKENS before emitting anything, and on thinking models the parts
    can be thoughts carrying no text."""
    feedback = payload.get("promptFeedback") or {}
    if feedback.get("blockReason"):
        raise ValueError("Gemini blocked the prompt, blockReason "
                         + str(feedback.get("blockReason")))
    candidates = payload.get("candidates") or []
    if not candidates:
        raise ValueError("Gemini returned no candidates: "
                         + json.dumps(payload)[:200])
    candidate = candidates[0]
    parts = (candidate.get("content") or {}).get("parts") or []
    text = "".join(part.get("text", "") for part in parts
                   if not part.get("thought"))
    if not text.strip():
        raise ValueError("Gemini returned no text, finishReason "
                         + str(candidate.get("finishReason")))
    return text


def call_gemini(url, key, model, prompt, timeout):
    config = {"temperature": 0, "maxOutputTokens": 8192}
    budget = os.environ.get("LLM_THINKING_BUDGET", "").strip()
    if budget:
        try:
            config["thinkingConfig"] = {"thinkingBudget": int(budget)}
        except ValueError:
            raise SystemExit("LLM_THINKING_BUDGET must be an integer, not "
                             + repr(budget))
    body = json.dumps({
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": config,
    }).encode("utf-8")
    request = urllib.request.Request(gemini_url(url, model), data=body,
                                     method="POST")
    request.add_header("Content-Type", "application/json")
    # measured 2026-11-03: this header name is what the service actually
    # reads. With it and a bad key the reply is API_KEY_INVALID; without it
    # the reply is PERMISSION_DENIED.
    request.add_header("x-goog-api-key", key)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        payload = json.loads(response.read().decode("utf-8"))
    return gemini_text(payload)


def infer_wire(url):
    host = url.lower()
    if "anthropic" in host:
        return "anthropic"
    if "generativelanguage" in host or "googleapis" in host:
        return "gemini"
    return "openai"


WIRES = {
    "openai": call_openai,
    "anthropic": call_anthropic,
    "gemini": call_gemini,
}


def parse_reply(text, batch_size):
    """Verdicts by pair number. A pair the model did not answer, or answered
    unparseably, is simply absent, and the caller turns that into a flag.
    Nothing here infers a verdict from a malformed line."""
    out = {}
    for raw in (text or "").splitlines():
        line = raw.strip()
        if not line or "|" not in line:
            continue
        parts = line.split("|", 2)
        if len(parts) < 3:
            continue
        number, verdict, reason = parts[0].strip(), parts[1].strip().lower(), parts[2].strip()
        number = number.rstrip(".").strip()
        if not number.isdigit():
            continue
        position = int(number)
        if position < 1 or position > batch_size:
            continue
        if verdict in ("y", "yes"):
            verdict = "y"
        elif verdict in ("n", "no"):
            verdict = "n"
        elif verdict in ("unsure", "flag", "unknown"):
            verdict = "flag"
        else:
            continue
        reason = one_line(reason)
        if not reason:
            continue
        out[position] = (verdict, reason[:300])
    return out


def main():
    parser = argparse.ArgumentParser(
        description="Adjudicate carrier name pairs with an LLM, step 3 of the matching algorithm.")
    parser.add_argument("--todo", required=True,
                        help="TSV of pairs to decide, as written by load_llm_pairings.sql")
    parser.add_argument("--out", help="TSV of verdicts to write. Required unless --dry-run.")
    parser.add_argument("--batch", type=int, default=20,
                        help="pairs per request. Default 20.")
    parser.add_argument("--limit", type=int, default=0,
                        help="stop after this many pairs. 0 means all.")
    parser.add_argument("--timeout", type=int, default=120, help="seconds per request")
    parser.add_argument("--retries", type=int, default=3, help="attempts per batch")
    parser.add_argument("--votes", type=int, default=1,
                        help="ask this many times and record a verdict only if"
                             " every run agrees. A pair the runs disagree on"
                             " is flagged, not recorded. Default 1.")
    parser.add_argument("--pace", type=float, default=0.0,
                        help="seconds to wait between requests, to stay under"
                             " a per-minute limit. Gemini's free tier counts"
                             " requests per minute as well as per day, so a"
                             " burst trips it. 5 keeps you under 12 a minute.")
    parser.add_argument("--rate-wait", type=float, default=65.0,
                        help="seconds to wait after a 429 before retrying."
                             " Must exceed the provider's rate window, so the"
                             " default is just over a minute. Lower it only"
                             " when testing.")
    parser.add_argument("--dry-run", action="store_true",
                        help="print the first prompt and exit without calling anything")
    args = parser.parse_args()

    if not os.path.exists(args.todo):
        raise SystemExit("no such todo file: " + args.todo
                         + "\nIt is written by load_llm_pairings.sql.")

    pairs = read_pairs(args.todo)
    if not pairs:
        raise SystemExit("the todo file holds no pairs: " + args.todo)

    if args.dry_run:
        first = pairs[:args.batch]
        sys.stdout.write("would send " + str(len(pairs)) + " pair(s) in batches of "
                         + str(args.batch) + ". The first prompt:\n\n")
        sys.stdout.write(build_prompt(first) + "\n")
        return

    if not args.out:
        raise SystemExit("--out is required unless --dry-run. Nothing was written.")

    url = os.environ.get("LLM_API_URL", "").strip()
    key = os.environ.get("LLM_API_KEY", "").strip()
    model = os.environ.get("LLM_MODEL", "").strip()
    missing = [name for name, value in
               (("LLM_API_URL", url), ("LLM_API_KEY", key), ("LLM_MODEL", model))
               if not value]
    if missing:
        raise SystemExit(
            "these environment variables are not set: " + ", ".join(missing)
            + "\nSet them for whichever LLM you want to use. Nothing was called"
              " and nothing was written. To see the prompt without an API, use"
              " --dry-run.")

    wire = os.environ.get("LLM_WIRE", "").strip().lower()
    if not wire:
        wire = infer_wire(url)
    if wire not in WIRES:
        raise SystemExit("LLM_WIRE must be one of "
                         + ", ".join(sorted(WIRES)) + ", not " + repr(wire))
    caller = WIRES[wire]

    done = read_done(args.out)
    todo = [pair for pair in pairs if pair not in done]
    if args.limit:
        todo = todo[:args.limit]
    sys.stderr.write("wire " + wire + ", model " + model + "\n")
    sys.stderr.write(str(len(done)) + " already decided, " + str(len(todo))
                     + " to decide\n")

    results = dict(done)
    stamp = time.strftime("%Y-%m-%d")

    for start in range(0, len(todo), args.batch):
        batch = todo[start:start + args.batch]
        prompt = build_prompt(batch)

        # One round per vote. With --votes 1 this is exactly the old single
        # call. With more, a verdict is recorded only where every round
        # agrees, because a verdict that moves between runs is not a finding.
        rounds = []
        failure = ""
        for round_number in range(max(1, args.votes)):
            if args.pace > 0 and (round_number > 0 or start > 0):
                time.sleep(args.pace)
            reply = None
            for attempt in range(1, args.retries + 1):
                rate_limited = False
                try:
                    reply = caller(url, key, model, prompt, args.timeout)
                    break
                except urllib.error.HTTPError as error:
                    detail = ""
                    try:
                        detail = one_line(
                            error.read().decode("utf-8", "replace"))[:200]
                    except Exception:
                        pass
                    failure = "HTTP " + str(error.code) + " " + detail
                    rate_limited = error.code == 429
                except Exception as error:
                    failure = type(error).__name__ + ": " + one_line(error)[:200]
                if attempt < args.retries:
                    # A 429 is not a transient error to retry past, it is an
                    # instruction to wait. Measured 2026-11-03: twenty-one
                    # requests in thirty-seven seconds tripped Gemini's
                    # per-minute limit, and a two second backoff could not
                    # clear it, so pairs came back flagged for no reason but
                    # haste. A per-minute window needs a wait longer than the
                    # window.
                    delay = (args.rate_wait if rate_limited
                             else min(2 ** attempt, 30))
                    sys.stderr.write("  retrying in " + str(delay)
                                     + "s after " + failure[:60] + "\n")
                    time.sleep(delay)
            rounds.append(parse_reply(reply, len(batch)) if reply is not None
                          else None)

        wanted = len(rounds)
        for position, (left, right) in enumerate(batch, start=1):
            answers = [r[position] for r in rounds
                       if r is not None and position in r]
            verdicts = set(verdict for verdict, _ in answers)

            if len(answers) < wanted:
                # NEVER a y. A round that failed, or that skipped this pair,
                # leaves the pair undecided rather than decided by the rounds
                # that happened to answer.
                if any(r is None for r in rounds):
                    why = "the request failed: " + failure
                elif wanted == 1:
                    why = "the model did not answer this pair"
                else:
                    why = ("the model answered this pair in only "
                           + str(len(answers)) + " of " + str(wanted)
                           + " run(s)")
                results[(left, right)] = (
                    "flag", why + " [" + model + ", " + stamp + "]")
            elif len(verdicts) == 1:
                verdict, reason = answers[0]
                results[(left, right)] = (
                    verdict, reason + " [" + model + ", " + stamp + "]")
            else:
                # UNSTABLE. Measured on gemini-3.6-flash 2026-11-03: Optimum
                # against Suddenlink answered y on one run and n on another
                # from a byte-identical prompt at temperature 0. Recording
                # either would make the decision depend on which run happened.
                tally = {}
                for verdict, _ in answers:
                    tally[verdict] = tally.get(verdict, 0) + 1
                split = ", ".join(k + " " + str(v)
                                  for k, v in sorted(tally.items()))
                basis = "; ".join(one_line(reason)[:90]
                                  for _, reason in answers)
                results[(left, right)] = (
                    "flag",
                    "the verdict is unstable across " + str(wanted)
                    + " runs, " + split + ". This pair needs your ruling."
                    + " The reasons given were: " + basis
                    + " [" + model + ", " + stamp + "]")

        sys.stderr.write("decided " + str(min(start + len(batch), len(todo)))
                         + " of " + str(len(todo)) + "\n")

        # written after every batch, so an interrupted run loses nothing
        with open(args.out, "w", newline="", encoding="utf-8") as handle:
            writer = csv.writer(handle, delimiter="\t", lineterminator="\n")
            writer.writerow(["ipapi_side", "bdc_side", "verdict", "reason"])
            for (left, right) in pairs:
                if (left, right) in results:
                    verdict, reason = results[(left, right)]
                    writer.writerow([left, right, verdict, reason])

    tally = {}
    for verdict, _ in results.values():
        tally[verdict] = tally.get(verdict, 0) + 1
    sys.stderr.write("verdicts: "
                     + ", ".join(k + " " + str(v) for k, v in sorted(tally.items()))
                     + "\n")
    sys.stderr.write("wrote " + args.out + "\n")
    sys.stderr.write("load it with: psql -f /home/boris/geo/src/claude/geo/"
                     "carrier_nodes/load_llm_pairings.sql after copying it over"
                     " llm_pairing_verdicts.tsv, or point that file's copy"
                     " command at this path\n")


if __name__ == "__main__":
    main()

"""
prompt_stability_check.py

Does step 3 give the same answer for a pair whether it is asked alone or
inside a full batch?

WHY THIS EXISTS. On 2026-11-03 the step 3 verdict was found to depend on what
else was in the request. Grande Communications Networks, LLC against RCN
answered n unanimously over three votes inside a batch of 25, and y
unanimously over three votes when sent alone, reasoning that the two were
"merged and rebranded together under Astound Broadband". Within a batch the
answer was stable, so llm_adjudicate.py --votes could not see it: repeated
voting on one batch confirms a verdict that a different batch reverses. Sent
alone it gave the answer boris's sister-brand ruling rejects.

That is a property of the prompt, not of the data, and it has to be measured
after any prompt change rather than assumed. This file measures it.

HOW. For each probe pair it asks twice over: once alone, and once as part of
the whole todo file in a single batch, each with --votes rounds. Then it
compares. A pair that answers differently in the two settings is a FAILURE,
because the recorded decision would then depend on batch size, which is an
operational detail and not evidence about carriers.

It calls llm_adjudicate.py rather than reimplementing anything, so what it
measures is the shipped path including the shipped prompt.

Standard library only. Needs LLM_API_URL, LLM_API_KEY and LLM_MODEL set, the
same three llm_adjudicate.py needs.

It writes no verdict file that the loader would read. Everything goes to a
temporary directory and the only output is the comparison.
"""

import argparse
import csv
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ADJUDICATE = os.path.join(HERE, "llm_adjudicate.py")


def read_pairs(path):
    pairs = []
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.reader(handle, delimiter="\t")
        next(reader, None)
        for row in reader:
            if len(row) >= 2 and row[0].strip() and row[1].strip():
                pairs.append((row[0], row[1]))
    return pairs


def write_todo(path, pairs):
    with open(path, "w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle, delimiter="\t", lineterminator="\n")
        writer.writerow(["ipapi_side", "bdc_side", "verdict", "reason"])
        for left, right in pairs:
            writer.writerow([left, right, "", ""])


def read_verdicts(path):
    out = {}
    if not os.path.exists(path):
        return out
    with open(path, newline="", encoding="utf-8") as handle:
        reader = csv.reader(handle, delimiter="\t")
        next(reader, None)
        for row in reader:
            if len(row) >= 4:
                out[(row[0], row[1])] = (row[2].strip(),
                                         row[3].split(" [")[0])
    return out


def adjudicate(todo, out, batch, votes, timeout, retries, pace):
    result = subprocess.run(
        [sys.executable, ADJUDICATE, "--todo", todo, "--out", out,
         "--batch", str(batch), "--votes", str(votes),
         "--timeout", str(timeout), "--retries", str(retries),
         "--pace", str(pace)],
        capture_output=True, text=True)
    return result


def main():
    parser = argparse.ArgumentParser(
        description="Check that a step 3 verdict does not depend on batch"
                    " composition.")
    parser.add_argument("--todo", required=True,
                        help="the full TSV of pairs, sent as one batch")
    parser.add_argument("--probe", action="append", default=[],
                        help="a pair to also ask alone, as two names separated"
                             " by a double pipe. Repeatable. Default is every"
                             " pair in the todo file, which costs one request"
                             " per pair per vote.")
    parser.add_argument("--votes", type=int, default=3,
                        help="rounds per question. Default 3.")
    parser.add_argument("--timeout", type=int, default=240)
    parser.add_argument("--retries", type=int, default=4)
    parser.add_argument("--pace", type=float, default=5.0,
                        help="seconds between requests. This check fires one"
                             " request per probe per vote in quick succession,"
                             " which trips a per-minute limit: measured"
                             " 2026-11-03, twenty-one requests in thirty-seven"
                             " seconds produced 429s that made two probes"
                             " incomparable. Default 5.")
    args = parser.parse_args()

    for name in ("LLM_API_URL", "LLM_API_KEY", "LLM_MODEL"):
        if not os.environ.get(name, "").strip():
            raise SystemExit(name + " is not set. This file calls the same API"
                                    " llm_adjudicate.py calls and needs the"
                                    " same three variables.")

    if not os.path.exists(args.todo):
        raise SystemExit("no such todo file: " + args.todo)

    all_pairs = read_pairs(args.todo)
    if not all_pairs:
        raise SystemExit("the todo file holds no pairs: " + args.todo)

    if args.probe:
        probes = []
        for raw in args.probe:
            if "||" not in raw:
                raise SystemExit("a probe must be two names separated by a"
                                 " double pipe, not: " + raw)
            left, right = raw.split("||", 1)
            probes.append((left.strip(), right.strip()))
        unknown = [p for p in probes if p not in all_pairs]
        if unknown:
            raise SystemExit(
                "these probe pairs are not in the todo file, so they cannot be"
                " compared against an in-batch answer: "
                + "; ".join(a + " || " + b for a, b in unknown))
    else:
        probes = all_pairs

    model = os.environ["LLM_MODEL"]
    requests = args.votes * (1 + len(probes))
    sys.stderr.write(
        "model " + model + ", " + str(len(all_pairs)) + " pairs in the batch, "
        + str(len(probes)) + " asked alone as well, " + str(args.votes)
        + " vote(s) each, about " + str(requests) + " requests\n")

    with tempfile.TemporaryDirectory() as work:
        batch_out = os.path.join(work, "batch.tsv")
        sys.stderr.write("asking the whole batch\n")
        done = adjudicate(args.todo, batch_out, len(all_pairs), args.votes,
                          args.timeout, args.retries, args.pace)
        if done.returncode != 0:
            sys.stderr.write(done.stderr[-500:] + "\n")
            raise SystemExit("the batch run failed, so there is nothing to"
                             " compare against")
        in_batch = read_verdicts(batch_out)

        alone = {}
        for index, pair in enumerate(probes, start=1):
            solo_todo = os.path.join(work, "solo.tsv")
            solo_out = os.path.join(work, "solo_out.tsv")
            write_todo(solo_todo, [pair])
            if os.path.exists(solo_out):
                os.remove(solo_out)
            sys.stderr.write("asking alone " + str(index) + " of "
                             + str(len(probes)) + "\n")
            adjudicate(solo_todo, solo_out, 1, args.votes, args.timeout,
                       args.retries, args.pace)
            got = read_verdicts(solo_out)
            alone[pair] = got.get(pair, ("missing", ""))

    agree = []
    differ = []
    unusable = []
    for pair in probes:
        a = alone.get(pair, ("missing", ""))
        b = in_batch.get(pair, ("missing", ""))
        if a[0] in ("flag", "missing") or b[0] in ("flag", "missing"):
            unusable.append((pair, a, b))
        elif a[0] == b[0]:
            agree.append((pair, a, b))
        else:
            differ.append((pair, a, b))

    sys.stdout.write("\nmodel " + model + ", " + str(args.votes)
                     + " vote(s) per question\n")
    sys.stdout.write("pairs compared        " + str(len(probes)) + "\n")
    sys.stdout.write("same answer both ways " + str(len(agree)) + "\n")
    sys.stdout.write("DIFFERENT answers     " + str(len(differ)) + "\n")
    sys.stdout.write("could not compare     " + str(len(unusable)) + "\n")

    if agree:
        sys.stdout.write("\nSame answer alone and in batch:\n")
        for (left, right), a, b in agree:
            sys.stdout.write("  " + a[0] + "   " + left + "  ||  " + right + "\n")

    if differ:
        sys.stdout.write("\nThese answers depend on batch composition, which"
                         " means the recorded decision would depend on batch"
                         " size:\n")
        for (left, right), a, b in differ:
            sys.stdout.write("  " + left + "  ||  " + right + "\n")
            sys.stdout.write("    alone      " + a[0] + "   " + a[1][:110] + "\n")
            sys.stdout.write("    in batch   " + b[0] + "   " + b[1][:110] + "\n")

    if unusable:
        sys.stdout.write("\nNot comparable, flagged or absent on one side."
                         " These are not passes:\n")
        for (left, right), a, b in unusable:
            sys.stdout.write("  " + left + "  ||  " + right
                             + "   alone " + a[0] + ", in batch " + b[0] + "\n")
            if a[0] == "flag":
                sys.stdout.write("    alone: " + a[1][:140] + "\n")
            if b[0] == "flag":
                sys.stdout.write("    in batch: " + b[1][:140] + "\n")

    if differ:
        sys.stdout.write("\nFAIL, the prompt is batch dependent.\n")
        raise SystemExit(1)
    if unusable:
        sys.stdout.write("\nINCONCLUSIVE, nothing disagreed but "
                         + str(len(unusable)) + " pair(s) could not be"
                         " compared.\n")
        raise SystemExit(2)
    sys.stdout.write("\nPASS, every pair answered the same alone and in"
                     " batch.\n")


if __name__ == "__main__":
    main()

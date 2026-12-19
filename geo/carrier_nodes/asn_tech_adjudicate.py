import argparse, csv, json, os, sys, time, urllib.error, urllib.request

NL = chr(10)
TECHNAME = {'10': 'copper or DSL', '40': 'cable', '50': 'fibre to the premises'}

HEADER = """You are identifying which kind of last-mile plant each US broadband ASN carries.

Each numbered line gives an autonomous system number, the name of its registered operator, the BDC brand it has been matched to, and the wireline technologies that brand actually files with the FCC. Choose which ONE of the listed technology codes that ASN's customer-serving routers belong to.

10 means copper or DSL. 40 means cable, meaning DOCSIS over coaxial plant. 50 means fibre to the premises.

Large carriers usually separate these onto different autonomous systems, which is why this is answerable: a fibre-to-the-premises network and a copper network of the same company are different plant in different buildings, and they are routed separately.

Answer mixed only when the ASN genuinely carries more than one of the listed technologies on the same routers. Answer unknown when you cannot establish it. Do not guess, and do not pick a code that is not in the allowed list for that line.

Reply with one line per item, in this exact format and nothing else:

NUMBER|CODE|short reason

where CODE is one of the allowed codes for that line, or mixed, or unknown. The reason must be one clause under 160 characters.

Items:
"""


def one_line(text):
    return ' '.join(str(text).split())


def read_queue(path):
    rows = []
    with open(path, newline='', encoding='utf-8') as fh:
        r = csv.reader(fh, delimiter=chr(9))
        head = next(r, None)
        if head is None:
            raise SystemExit('the queue file is empty: ' + path)
        for row in r:
            if len(row) >= 4 and row[0].strip():
                rows.append((row[0].strip(), row[1], row[2], row[3]))
    return rows


def read_done(path):
    done = {}
    if not os.path.exists(path):
        return done
    with open(path, newline='', encoding='utf-8') as fh:
        r = csv.reader(fh, delimiter=chr(9))
        next(r, None)
        for row in r:
            if len(row) >= 3 and row[1].strip():
                done[row[0]] = (row[1].strip(), row[2])
    return done


def build_prompt(batch):
    lines = [HEADER]
    for i, (asn, op, brand, allowed) in enumerate(batch, start=1):
        lines.append(str(i) + '. AS' + asn + ', operator ' + op
                     + ', brand ' + brand + ', allowed codes ' + allowed)
    return NL.join(lines)


def call_gemini(url, key, model, prompt, timeout):
    cfg = {'temperature': 0, 'maxOutputTokens': 8192}
    budget = os.environ.get('LLM_THINKING_BUDGET', '').strip()
    if budget:
        cfg['thinkingConfig'] = {'thinkingBudget': int(budget)}
    body = json.dumps({'contents': [{'role': 'user', 'parts': [{'text': prompt}]}],
                       'generationConfig': cfg}).encode('utf-8')
    base = url.rstrip('/')
    if ':generateContent' not in base:
        base = base + '/v1beta/models/' + model + ':generateContent'
    req = urllib.request.Request(base, data=body, method='POST')
    req.add_header('Content-Type', 'application/json')
    req.add_header('x-goog-api-key', key)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        payload = json.loads(resp.read().decode('utf-8'))
    fb = payload.get('promptFeedback') or {}
    if fb.get('blockReason'):
        raise ValueError('blocked, blockReason ' + str(fb.get('blockReason')))
    cands = payload.get('candidates') or []
    if not cands:
        raise ValueError('no candidates: ' + json.dumps(payload)[:200])
    parts = (cands[0].get('content') or {}).get('parts') or []
    text = ''.join(p.get('text', '') for p in parts if not p.get('thought'))
    if not text.strip():
        raise ValueError('no text, finishReason ' + str(cands[0].get('finishReason')))
    return text


def parse_reply(text, batch):
    out = {}
    for raw in (text or '').splitlines():
        line = raw.strip()
        if '|' not in line:
            continue
        parts = line.split('|', 2)
        if len(parts) < 3:
            continue
        num, code, reason = parts[0].strip().rstrip('.'), parts[1].strip().lower(), one_line(parts[2])
        if not num.isdigit():
            continue
        pos = int(num)
        if pos < 1 or pos > len(batch):
            continue
        if not reason:
            continue
        allowed = [a.strip() for a in batch[pos - 1][3].split(',') if a.strip()]
        if code in ('mixed', 'unknown'):
            out[pos] = (code, reason[:300])
        elif code in allowed:
            out[pos] = (code, reason[:300])
        else:
            out[pos] = ('flag', 'the model answered ' + code
                        + ' which is not among the allowed codes '
                        + batch[pos - 1][3] + '. ' + reason[:200])
    return out


def main():
    p = argparse.ArgumentParser(description='Ask an LLM which wireline technology each ASN carries.')
    p.add_argument('--queue', required=True)
    p.add_argument('--out', required=True)
    p.add_argument('--batch', type=int, default=40)
    p.add_argument('--votes', type=int, default=1)
    p.add_argument('--timeout', type=int, default=240)
    p.add_argument('--retries', type=int, default=3)
    p.add_argument('--rate-wait', type=float, default=65.0)
    p.add_argument('--pace', type=float, default=5.0)
    p.add_argument('--limit', type=int, default=0)
    args = p.parse_args()

    url = os.environ.get('LLM_API_URL', '').strip()
    key = os.environ.get('LLM_API_KEY', '').strip()
    model = os.environ.get('LLM_MODEL', '').strip()
    missing = [n for n, v in (('LLM_API_URL', url), ('LLM_API_KEY', key), ('LLM_MODEL', model)) if not v]
    if missing:
        raise SystemExit('not set: ' + ', '.join(missing) + '. Nothing was called.')

    rows = read_queue(args.queue)
    done = read_done(args.out)
    todo = [r for r in rows if r[0] not in done]
    if args.limit:
        todo = todo[:args.limit]
    sys.stderr.write('model ' + model + ', ' + str(len(done)) + ' already decided, '
                     + str(len(todo)) + ' to decide' + NL)

    results = dict(done)
    stamp = time.strftime('%Y-%m-%d')

    for start in range(0, len(todo), args.batch):
        batch = todo[start:start + args.batch]
        prompt = build_prompt(batch)
        rounds = []
        failure = ''
        for rnd in range(max(1, args.votes)):
            if args.pace > 0 and (rnd > 0 or start > 0):
                time.sleep(args.pace)
            reply = None
            for attempt in range(1, args.retries + 1):
                limited = False
                try:
                    reply = call_gemini(url, key, model, prompt, args.timeout)
                    break
                except urllib.error.HTTPError as e:
                    detail = ''
                    try:
                        detail = one_line(e.read().decode('utf-8', 'replace'))[:200]
                    except Exception:
                        pass
                    failure = 'HTTP ' + str(e.code) + ' ' + detail
                    limited = e.code == 429
                except Exception as e:
                    failure = type(e).__name__ + ': ' + one_line(e)[:200]
                if attempt < args.retries:
                    delay = args.rate_wait if limited else min(2 ** attempt, 30)
                    sys.stderr.write('  retrying in ' + str(delay) + 's after '
                                     + failure[:60] + NL)
                    time.sleep(delay)
            rounds.append(parse_reply(reply, batch) if reply is not None else None)

        wanted = len(rounds)
        for pos, item in enumerate(batch, start=1):
            answers = [r[pos] for r in rounds if r is not None and pos in r]
            codes = set(c for c, _ in answers)
            if len(answers) < wanted:
                why = ('the request failed: ' + failure if any(r is None for r in rounds)
                       else 'the model answered this item in only ' + str(len(answers))
                            + ' of ' + str(wanted) + ' run(s)')
                results[item[0]] = ('flag', why + ' [' + model + ', ' + stamp + ']')
            elif len(codes) == 1:
                code, reason = answers[0]
                results[item[0]] = (code, reason + ' [' + model + ', ' + stamp + ']')
            else:
                tally = {}
                for c, _ in answers:
                    tally[c] = tally.get(c, 0) + 1
                results[item[0]] = ('flag', 'unstable across ' + str(wanted) + ' runs, '
                                    + ', '.join(k + ' ' + str(v) for k, v in sorted(tally.items()))
                                    + '. Needs your ruling. [' + model + ', ' + stamp + ']')

        sys.stderr.write('decided ' + str(min(start + len(batch), len(todo)))
                         + ' of ' + str(len(todo)) + NL)
        with open(args.out, 'w', newline='', encoding='utf-8') as fh:
            w = csv.writer(fh, delimiter=chr(9), lineterminator=NL)
            w.writerow(['asn', 'technology', 'reason'])
            for r in rows:
                if r[0] in results:
                    code, reason = results[r[0]]
                    w.writerow([r[0], code, reason])

    tally = {}
    for code, _ in results.values():
        tally[code] = tally.get(code, 0) + 1
    sys.stderr.write('verdicts: ' + ', '.join(k + ' ' + str(v) for k, v in sorted(tally.items())) + NL)
    sys.stderr.write('wrote ' + args.out + NL)


if __name__ == '__main__':
    main()

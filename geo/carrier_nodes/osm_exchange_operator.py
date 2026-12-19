"""Find the carriers of the OSM exchange buildings that carry no operator or
name tag, from Nominatim and then from an LLM, each checked against the BDC.

boris 2026-12-02: "Verizon DOES have a CO at Bent Street. If no operator tag
is available in Osmium, obtain from Nominatim. If not there either, ask LLM.
This is a huge problem nationwide that must be resolved." And: "include BDC
as well, as first or second source."

THE SOURCES, in this order:
  1. OSM tags of the extract, osm_carrier_tbl.
  2. The BDC: osm_exchange_bdc_attr.py attributes a building to the one
     carrier filing DSL, technology 10, in its H3 cell, else in the six
     around it, and to every carrier filing cable or fibre there. The BDC lists no COs; it lists who files service where, and
     a single DSL filer around an exchange is taken as its carrier.
  3. Nominatim, then 4. the LLM, both here, for every building neither 1
     nor 2 attributed: several DSL filers around it, none, or only other
     technologies. A building 1 or 2 attributed is not asked again, so a
     second carrier sharing it is not found (my reading of the order).

WHICH BUILDINGS. Every kept telecom=exchange feature in osm_exchange_cell_tbl
that osm_exchange_bdc_attr_tbl leaves without a carrier.

THE CANDIDATES of a building are the carriers that file wireline service,
technology 10, 40 or 50, in its H3 resolution 8 cell or the six around it
(carrier_hex_tbl), with the technologies each files there. A carrier is
accepted for a building only when it is a candidate: a carrier that files
no wireline service within about 1 km does not run its CO.

THE TWO SOURCES HERE:
  1. NOMINATIM. Its lookup endpoint, 50 buildings per request, one request
     every 1.1 seconds, returns the CURRENT tags of each OSM object, which
     a stale extract may lack: operator, owner, brand, network and every
     name tag. A tag value accepts each candidate whose names share a
     distinctive word with it. An area id of the extract, a<k>, is the way
     k/2 when k is even and the relation (k-1)/2 when odd, the osmium
     convention.
  2. THE LLM, for every building Nominatim left without an accepted carrier.
     It is told the position, the OSM name and address if any, and the
     candidates, and asked which carriers have a CO, headend or wire centre
     in the building; several may share one, as AT&T and Verizon share 250
     Bent Street, Cambridge. A named carrier is accepted only when it is a
     candidate. Rejected names are kept and reported.
     boris ruled one question for all buildings to avoid the rate limit. A
     reply is capped, 8,192 tokens on the Gemini wire, about 500 answer
     lines, so the buildings go in requests of --chunk, default 200, with a
     pause between, each retried on HTTP 429 and 503 as before.

Every answer is appended to a CSV as it arrives, so a cancel loses nothing
and a rerun asks only for what is not settled:
  /home/boris/geo/osm_exchange_operator_nominatim.csv
  /home/boris/geo/osm_exchange_operator_llm.csv

WHAT IT WRITES, both derived from the two CSVs and replaced in one
transaction; nothing else changes:
  osm_exchange_operator_tbl          one row per accepted building and
                                     carrier, with the technologies it files
                                     there and the evidence
  osm_exchange_operator_outcome_tbl  one row per building: what Nominatim
                                     and the LLM said, and the outcome
osm_building_attr.sql then lists them as attribution 'nominatim tags' or
'llm', one row per technology, and carrier_node_inputs.sql makes them
buildings of the merge. Rerun the address scripts, the merge and steps 4 to
7 and 6 after it.

The LLM is a chain of models, llm_chain.py: LLM_MODEL first, then
LLM_MODELS, then every model the Gemini, Groq, OpenRouter, Anthropic and
OpenAI keys can use, at most 3 attempts each before the next. Keys come from
the shell or from /home/boris/.config/trugeo/llm.env. With no model
configured the Nominatim part runs and is saved, and the run ends NOT DONE
if any building still needs the LLM.

When no model answers, the buildings still unanswered are written as one
prompt, with their OSM ids, to
/home/boris/geo/osm_exchange_operator_pending_prompt.txt, and --prompt-only
writes and prints it without asking any model or changing any table.
Answers to it, from Kiro or anyone, go in
geo/carrier_nodes/osm_exchange_operator_answers.csv, one line per building:
osm_id,carriers,name; another name,reason,answered_by or
osm_id,unknown,,reason,answered_by. They are checked against the BDC filers
exactly like the LLM's.

Ends in one line beginning OSM OPERATOR DONE or OSM OPERATOR NOT DONE.

Usage:
    python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_operator.py
    python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_operator.py --chunk 200
    python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_operator.py --prompt-only
"""

import csv
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import llm_adjudicate as llm
import llm_chain

HERE = os.path.dirname(os.path.abspath(__file__))
NOM_CSV = os.environ.get("OPERATOR_NOMINATIM_CSV", "/home/boris/geo/osm_exchange_operator_nominatim.csv")
LLM_CSV = os.environ.get("OPERATOR_LLM_CSV", "/home/boris/geo/osm_exchange_operator_llm.csv")
BASE = os.environ.get("NOMINATIM_URL", "https://nominatim.openstreetmap.org")
PAUSE = float(os.environ.get("NOMINATIM_PAUSE", "1.1"))
RETRY_SLEEP = float(os.environ.get("NOMINATIM_RETRY_SLEEP", "10"))
CHUNK_PAUSE = float(os.environ.get("LLM_CHUNK_PAUSE", "20"))
AGENT = "TruGeo-carrier-nodes/1.0 (central office and headend operator lookup)"
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
NL = chr(10)
NOM_COLS = ["osm_id", "lookup_id", "status", "hints", "fetched_at"]
LLM_COLS = ["osm_id", "llm_status", "llm_answer", "llm_reason", "model", "fetched_at"]
ANSWERS_CSV = os.environ.get("OPERATOR_ANSWERS_CSV", os.path.join(HERE, "osm_exchange_operator_answers.csv"))
ANS_COLS = ["osm_id", "status", "answer", "reason", "answered_by"]
PENDING = os.environ.get("OPERATOR_PENDING_PROMPT", "/home/boris/geo/osm_exchange_operator_pending_prompt.txt")
REPLIES = os.environ.get("OPERATOR_LLM_REPLIES", "/home/boris/geo/osm_exchange_operator_llm_replies.txt")
OWN = "Built by osm_exchange_operator.py."
HINT_KEYS = ("operator", "owner", "brand", "network", "operator:short", "operator:en")
NAME_KEYS = ("name", "official_name", "alt_name", "short_name", "old_name", "name:en")
STOP = set("""inc llc l c corp corporation company co communications communication comm
telecom telecommunications telephone tel networks network broadband fiber fibre cable
internet services service solutions solution holdings holding group the of and a an lp
llp ltd plc technologies technology tech systems system digital online media
enterprises enterprise partners associates cooperative coop utilities utility wireless
telephony data access link net web global america american national usa us
incorporated d b exchange central office building switching center centre station
""".split())

PROMPT = """You are identifying which telecommunications carriers operate telephone central offices, cable headends or wire centres in specific buildings in the United States.

Each numbered line below is one building tagged as a telephone exchange in OpenStreetMap, with no operator recorded: its latitude and longitude, its name and street address in OpenStreetMap if any, and the carriers that file wireline broadband service in the area around it with the FCC.

For each building, name the carrier or carriers that have a central office, headend or wire centre IN THAT BUILDING. Several carriers can share one building. Use the carrier names as listed where you can. If you do not know, answer UNKNOWN. Do not guess, and judge each building on its own line only.

Reply with exactly one line per building, in one of these two forms, and nothing else:

NUMBER|CARRIERS|carrier name; another carrier name|short reason
NUMBER|UNKNOWN|short reason

Buildings:
"""

DDL = """
DROP TABLE IF EXISTS osm_exchange_operator_tbl;
DROP TABLE IF EXISTS osm_exchange_operator_outcome_tbl;
CREATE TABLE osm_exchange_operator_tbl (
    osm_id       text     NOT NULL,
    provider_id  integer  NOT NULL,
    technologies smallint[] NOT NULL,
    source       text     NOT NULL,
    evidence     text,
    PRIMARY KEY (osm_id, provider_id),
    CHECK (source IN ('nominatim tags', 'llm, bdc filer checked')));
CREATE TABLE osm_exchange_operator_outcome_tbl (
    osm_id            text PRIMARY KEY,
    candidates        integer NOT NULL,
    nominatim_status  text,
    nominatim_hints   text,
    llm_status        text,
    llm_answer        text,
    rejected_names    text,
    outcome           text NOT NULL);
"""

COMMENTS = """
COMMENT ON TABLE osm_exchange_operator_tbl IS 'Carriers of OSM exchange buildings with no operator or name tag, from the current Nominatim tags or else an LLM, accepted only when the carrier files wireline service, technology 10, 40 or 50, in the building H3 cell or the six around it; technologies are those it files there. Built by osm_exchange_operator.py.';
COMMENT ON TABLE osm_exchange_operator_outcome_tbl IS 'Every OSM exchange building with no operator or name tag: what Nominatim and the LLM said, the names rejected because the carrier files no wireline service around it, and the outcome. Built by osm_exchange_operator.py.';
"""

BUILDINGS_SQL = """
SELECT b.osm_id, s.lat, s.lon, s.name, coalesce(a.addr, '')
FROM (SELECT DISTINCT c.osm_id FROM osm_exchange_cell_tbl c
      WHERE NOT EXISTS (SELECT 1 FROM osm_exchange_bdc_attr_tbl x
                        WHERE x.osm_id = c.osm_id AND x.provider_id IS NOT NULL)
        AND NOT EXISTS (SELECT 1 FROM osm_exchange_bdc_bb_tbl y WHERE y.osm_id = c.osm_id)) b
JOIN (SELECT osm_id, min(lat) AS lat, min(lon) AS lon,
             coalesce(nullif(min(btrim(coalesce(name, ''))), ''), '') AS name
      FROM osm_exchange_stage_tbl GROUP BY osm_id) s ON s.osm_id = b.osm_id
LEFT JOIN (SELECT osm_id, nullif(btrim(coalesce(nullif(full_addr, ''),
                  concat_ws(' ', housenumber, street) || ', ' || concat_ws(' ', city, state, postcode))), ',') AS addr
           FROM osm_exchange_addr_tbl) a ON a.osm_id = b.osm_id
ORDER BY b.osm_id
"""

CANDIDATES_SQL = """
SELECT c.osm_id, h.provider_id, string_agg(DISTINCT h.technology::text, ' ' ORDER BY h.technology::text)
FROM osm_exchange_cell_tbl c
JOIN carrier_hex_tbl h ON h.h3_res8_id = c.h3_res8_id AND h.technology IN (10, 40, 50)
GROUP BY c.osm_id, h.provider_id
ORDER BY 1, 2
"""

NAMES_SQL = """
SELECT DISTINCT provider_id, brand_name FROM (
    SELECT provider_id, brand_name FROM bdc_carrier_tbl
    UNION SELECT provider_id, brand_name FROM brand_tech_tbl WHERE technology IN (10, 40, 50)) n
WHERE provider_id IS NOT NULL AND coalesce(btrim(brand_name), '') <> ''
ORDER BY 1, 2
"""


def not_done(reason, remedy=None):
    print("OSM OPERATOR NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def psql(args, what):
    try:
        p = subprocess.run(PSQL + args, capture_output=True, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH", "run this from the shell where psql works")
    if p.returncode != 0:
        print("  psql said:")
        for ln in [x for x in (p.stderr or "").splitlines() if x.strip()][-6:]:
            print("    " + ln)
        not_done(what + " failed, see the lines above",
                 "fix what they name and rerun; answers already fetched are kept in the two CSV files")
    return p.stdout


def rows_of(sql, what):
    return [r for r in csv.reader(io.StringIO(psql(["-t", "--csv", "-c", sql], what))) if r]


def words(text):
    return {w for w in re.split(r"[^a-z0-9]+", (text or "").lower()) if w and w not in STOP}


def compact(text):
    return re.sub(r"[^a-z0-9]", "", (text or "").lower())


def matches(text, cand, names):
    """The candidates whose names share a distinctive word with text, or
    equal it with every non-alphanumeric removed."""
    tw, tc = words(text), compact(text)
    out = set()
    for pid in cand:
        for nm in names.get(pid, ()):
            if (tw & words(nm)) or (tc and tc == compact(nm)):
                out.add(pid)
                break
    return out


def lookup_id(osm_id):
    """The Nominatim id of an extract id, or None."""
    m = re.fullmatch(r"([nwra])(\d+)", osm_id or "")
    if not m:
        return None
    kind, num = m.group(1), int(m.group(2))
    if kind == "a":
        return ("W%d" % (num // 2)) if num % 2 == 0 else ("R%d" % ((num - 1) // 2))
    return kind.upper() + str(num)


def nominatim_lookup(ids):
    """{lookup id: hints text} for the ids Nominatim knows; raises on failure."""
    q = urllib.parse.urlencode({"osm_ids": ",".join(ids), "format": "jsonv2",
                                "extratags": "1", "namedetails": "1"})
    req = urllib.request.Request(BASE.rstrip("/") + "/lookup?" + q, headers={"User-Agent": AGENT})
    last = ""
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                ans = json.loads(r.read().decode("utf-8"))
            out = {}
            for o in ans if isinstance(ans, list) else []:
                t = {"node": "N", "way": "W", "relation": "R"}.get(o.get("osm_type"), "")
                if not t or o.get("osm_id") is None:
                    continue
                hints = []
                ex = o.get("extratags") or {}
                nd = o.get("namedetails") or {}
                for k in HINT_KEYS:
                    if ex.get(k):
                        hints.append("%s=%s" % (k, llm.one_line(ex[k])[:120]))
                for k in NAME_KEYS:
                    if nd.get(k):
                        hints.append("%s=%s" % (k, llm.one_line(nd[k])[:120]))
                if o.get("name") and not nd.get("name"):
                    hints.append("name=" + llm.one_line(o["name"])[:120])
                out[t + str(o["osm_id"])] = "; ".join(hints)
            return out
        except urllib.error.HTTPError as e:
            last = "HTTP %d" % e.code
            if e.code not in (429, 500, 502, 503, 504):
                break
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as e:
            last = llm.one_line(type(e).__name__ + ": " + str(getattr(e, "reason", e)))[:200]
        time.sleep(RETRY_SLEEP * (attempt + 1))
    raise RuntimeError(last or "no usable answer")


def parse(text, count):
    """One answer per line, NUMBER|CARRIERS|names|reason or NUMBER|UNKNOWN|reason.
    Markdown a model may add around a line is ignored: bullets, bold or code
    marks, a table's outer pipes, and a dot or bracket after the number."""
    seen, dup = {}, set()
    for ln in (text or "").splitlines():
        ln = ln.replace("**", "").replace("`", "").strip()
        ln = ln.lstrip("*->#").strip()
        if ln.startswith("|"):
            ln = ln[1:].rstrip("|")
        parts = [p.strip() for p in ln.split("|")]
        if parts:
            parts[0] = parts[0].rstrip(".):").strip()
        if len(parts) < 2 or not parts[0].isdigit():
            continue
        n = int(parts[0])
        if not 1 <= n <= count:
            continue
        kind = parts[1].upper()
        if kind == "UNKNOWN":
            ans = ("unknown", "", llm.one_line(" ".join(parts[2:]))[:200])
        elif kind == "CARRIERS" and len(parts) >= 3 and parts[2]:
            ans = ("carriers", llm.one_line(parts[2])[:300], llm.one_line(" ".join(parts[3:]))[:200])
        elif kind not in ("CARRIERS", "KIND", "") and parts[1]:
            # Gemini, 2026-12-04, dropped the keyword: 1|Brightspeed|reason.
            # A second field that is no keyword is read as the carriers; the
            # BDC filer check that follows still rejects any name that files
            # nothing around the building.
            ans = ("carriers", llm.one_line(parts[1])[:300], llm.one_line(" ".join(parts[2:]))[:200])
        else:
            continue
        if n in seen:
            dup.add(n)
        seen[n] = ans
    for n in dup:
        del seen[n]
    return seen


def read_csv(path, cols, settled):
    done = {}
    if not os.path.exists(path):
        return done
    with open(path, newline="", encoding="utf-8") as fh:
        rd = csv.reader(fh)
        if next(rd, None) != cols:
            not_done(path + " exists but has a different header, so it was not written by this script",
                     "move it aside and rerun; nothing was changed")
        for row in rd:
            if len(row) == len(cols) and row[2 if cols is NOM_COLS else 1] in settled:
                done[row[0]] = row
    return done


def read_answers(path):
    """Answers given outside the API chain, for example by Kiro in the
    conversation from the pending prompt. Same shape of answer as the LLM's,
    and checked against the BDC filers the same way."""
    done = {}
    if not os.path.exists(path):
        return done
    with open(path, newline="", encoding="utf-8") as fh:
        rd = csv.reader(fh)
        if next(rd, None) != ANS_COLS:
            not_done(path + " does not start with the header " + ",".join(ANS_COLS),
                     "fix its first line; nothing was changed")
        for k, row in enumerate(rd, 2):
            if not row or not "".join(row).strip():
                continue
            if len(row) != len(ANS_COLS) or row[1] not in ("carriers", "unknown") \
                    or not row[0].strip() or (row[1] == "carriers") != bool(row[2].strip()):
                not_done("%s line %d is not osm_id,carriers or unknown,answer,reason,answered_by with an answer "
                         "exactly when the status is carriers: %s" % (path, k, ",".join(row)),
                         "fix that line; nothing was changed")
            done[row[0].strip()] = [row[0].strip(), row[1], row[2].strip(), row[3].strip(),
                                    "answers file, " + (row[4].strip() or "unnamed"), ""]
    return done


def prompt_text(part, cand, names, with_ids=False):
    lines = [PROMPT]
    for n, (osm_id, lat, lon, name, addr) in enumerate(part, 1):
        c = cand.get(osm_id, {})
        shown = "; ".join("/".join(names.get(pid, ["provider %d" % pid])[:3]) for pid in sorted(c)) or "none"
        lines.append("%d. %sLatitude %.7f, longitude %.7f. Name: %s. Address: %s. Carriers filing around it: %s."
                     % (n, ("OSM id %s. " % osm_id) if with_ids else "", lat, lon, name or "none",
                        addr or "none", shown))
    return NL.join(lines)


def write_pending(part, cand, names):
    """The buildings still unanswered, as one prompt with OSM ids, for a
    person or another model to answer into ANSWERS_CSV."""
    with open(PENDING, "w", encoding="utf-8") as fh:
        fh.write(prompt_text(part, cand, names, with_ids=True) + NL)
    return PENDING


def appender(path, cols):
    new = not os.path.exists(path)
    fh = open(path, "a", newline="", encoding="utf-8")
    w = csv.writer(fh, lineterminator=NL)
    if new:
        w.writerow(cols)
        fh.flush()
    return fh, w


def main():
    args = sys.argv[1:]
    chunk = 200
    prompt_only = False
    while args:
        if args[0] == "--prompt-only":
            prompt_only = True
            args = args[1:]
        elif len(args) >= 2 and args[0] == "--chunk" and args[1].isdigit() and 1 <= int(args[1]) <= 500:
            chunk = int(args[1])
            args = args[2:]
        else:
            not_done("the arguments are --chunk followed by a number from 1 to 500, and --prompt-only")
    missing = psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('osm_exchange_cell_tbl'), ('osm_exchange_stage_tbl'), "
        "('osm_exchange_addr_tbl'), ('osm_exchange_bdc_attr_tbl'), ('osm_exchange_bdc_bb_tbl'), ('carrier_hex_tbl'), "
        "('bdc_carrier_tbl'), ('brand_tech_tbl')) "
        "AS v(n) WHERE to_regclass(v.n) IS NULL"], "checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run osm_exchange_addr.py and osm_exchange_bdc_attr.py first")
    if psql(["-At", "-c", "SELECT coalesce(obj_description(to_regclass('osm_exchange_cell_tbl'), "
             "'pg_class'), '') LIKE '%Built by osm_exchange_bdc_attr.py.%'"], "checking the cells").strip() != "t":
        not_done("osm_exchange_cell_tbl was not built by osm_exchange_bdc_attr.py",
                 "python3 /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_bdc_attr.py")
    clash = psql(["-At", "-c",
        "SELECT string_agg(c.relname, ', ') FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
        "AND n.nspname = current_schema() WHERE c.relname IN ('osm_exchange_operator_tbl', "
        "'osm_exchange_operator_outcome_tbl') AND coalesce(obj_description(c.oid, 'pg_class'), '') "
        "NOT LIKE '%" + OWN + "%'"], "checking the output tables").strip()
    if clash:
        not_done("these tables exist and were not built by this program: " + clash + ". NOTHING WAS DROPPED",
                 "tell me what they are before anything replaces them")

    buildings = [(r[0], float(r[1]), float(r[2]), r[3], r[4])
                 for r in rows_of(BUILDINGS_SQL, "reading the buildings")]
    cand = {}
    for r in rows_of(CANDIDATES_SQL, "reading the candidates"):
        cand.setdefault(r[0], {})[int(r[1])] = sorted(int(t) for t in r[2].split())
    names = {}
    for r in rows_of(NAMES_SQL, "reading the carrier names"):
        names.setdefault(int(r[0]), []).append(r[1])
    print("%d exchange buildings that neither OSM tags nor the BDC rules attribute; %d have a carrier filing wireline "
          "service in or around their cell" % (len(buildings), sum(1 for b in buildings if cand.get(b[0]))),
          flush=True)

    # 1. NOMINATIM
    nom = read_csv(NOM_CSV, NOM_COLS, ("found", "not found", "no lookup id"))
    todo = [b for b in buildings if b[0] not in nom]
    print("Nominatim: %d settled in %s, %d to look up, %d per request" % (len(buildings) - len(todo), NOM_CSV,
                                                                          len(todo), 50), flush=True)
    nom_errors = 0
    fh, w = appender(NOM_CSV, NOM_COLS)
    try:
        batch = []
        for b in todo:
            lid = lookup_id(b[0])
            if lid is None:
                row = [b[0], "", "no lookup id", "", time.strftime("%Y-%m-%dT%H:%M:%S%z")]
                w.writerow(row)
                nom[b[0]] = row
                continue
            batch.append((b[0], lid))
        fh.flush()
        for i in range(0, len(batch), 50):
            part = batch[i:i + 50]
            t0 = time.time()
            stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
            try:
                got = nominatim_lookup([lid for _, lid in part])
            except RuntimeError as e:
                nom_errors += len(part)
                for osm_id, lid in part:
                    nom[osm_id] = [osm_id, lid, "error", llm.one_line(str(e))[:200], stamp]
                    w.writerow(nom[osm_id])
                got = None
            if got is not None:
                for osm_id, lid in part:
                    row = [osm_id, lid, "found" if lid in got else "not found", got.get(lid, ""), stamp]
                    w.writerow(row)
                    nom[osm_id] = row
            fh.flush()
            done_n = min(i + 50, len(batch))
            if done_n % 1000 < 50 or done_n == len(batch):
                print("  Nominatim: %d of %d looked up" % (done_n, len(batch)), flush=True)
            wait = PAUSE - (time.time() - t0)
            if wait > 0 and i + 50 < len(batch):
                time.sleep(wait)
    finally:
        fh.close()

    accepted, rejected = {}, {}
    for b in buildings:
        c = cand.get(b[0], {})
        row = nom.get(b[0])
        if not row or row[2] != "found" or not row[3]:
            continue
        for part in row[3].split("; "):
            val = part.split("=", 1)[-1]
            m = matches(val, c, names)
            for pid in m:
                accepted.setdefault(b[0], {})[pid] = ("nominatim tags", part)
            if not m and words(val):
                rejected.setdefault(b[0], set()).add(val)

    # 2. THE LLM
    llm_rows = read_csv(LLM_CSV, LLM_COLS, ("carriers", "unknown"))
    answers_file = read_answers(ANSWERS_CSV)
    from_file = 0
    for b in buildings:
        if b[0] not in accepted and b[0] not in llm_rows and b[0] in answers_file:
            llm_rows[b[0]] = answers_file[b[0]]
            from_file += 1
    if answers_file:
        print("Answers file: %d answers in %s, %d of them used for buildings no model has answered"
              % (len(answers_file), ANSWERS_CSV, from_file), flush=True)
    ask_list = [b for b in buildings if b[0] not in accepted and b[0] not in llm_rows]
    if prompt_only:
        if ask_list:
            write_pending(ask_list, cand, names)
            with open(PENDING, encoding="utf-8") as fh:
                sys.stdout.write(fh.read())
        print("OSM OPERATOR PROMPT WRITTEN: %d buildings to answer, in %s; nothing was asked and no table changed"
              % (len(ask_list), PENDING if ask_list else "no file"), flush=True)
        return
    chain = llm_chain.build_chain(lambda m: print(m, flush=True)) if ask_list else []
    llm_ran = bool(chain) or not ask_list
    llm_errors = 0
    no_model = bool(ask_list) and not chain
    if no_model:
        print("LLM: no model is configured, so the %d buildings Nominatim left were not asked" % len(ask_list),
              flush=True)
    elif ask_list:
        print("LLM: %d models to try in turn, at most %s attempts each: %s"
              % (len(chain), os.environ.get("LLM_ATTEMPTS", "3"),
                 ", ".join(w + ":" + m for w, _, _, m in chain)), flush=True)
        print("LLM: %d buildings settled in %s, %d to ask in %d requests of up to %d"
              % (len(llm_rows), LLM_CSV, len(ask_list), (len(ask_list) + chunk - 1) // chunk, chunk),
              flush=True)
        fh, w = appender(LLM_CSV, LLM_COLS)
        try:
            for i in range(0, len(ask_list), chunk):
                part = ask_list[i:i + chunk]
                if i:
                    time.sleep(CHUNK_PAUSE)
                reply, used, failure = llm_chain.ask(chain, prompt_text(part, cand, names), 300,
                                                     lambda m: print(m, flush=True))
                answers = parse(reply, len(part)) if reply is not None else {}
                stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
                if reply is not None and len(answers) < len(part):
                    with open(REPLIES, "a", encoding="utf-8") as rf:
                        rf.write("=== %s %s, %d of %d buildings parsed%s%s%s" % (stamp, used, len(answers), len(part),
                                                                              NL, reply, NL))
                    shown = [x for x in reply.splitlines() if x.strip()][:6]
                    print("  LLM: the reply answered %d of %d buildings in the expected form; it is saved in %s. "
                          "Its first lines:" % (len(answers), len(part), REPLIES), flush=True)
                    for x in shown:
                        print("    | " + x[:160], flush=True)
                for n, b in enumerate(part, 1):
                    if n in answers:
                        st, ans, why = answers[n]
                    else:
                        st, ans, why = "error", "", failure or "the reply did not answer this building"
                        llm_errors += 1
                    row = [b[0], st, ans, why, used, stamp]
                    w.writerow(row)
                    if st in ("carriers", "unknown"):
                        llm_rows[b[0]] = row
                fh.flush()
                print("  LLM: %d of %d asked, %d answered in this request%s"
                      % (min(i + chunk, len(ask_list)), len(ask_list), len(answers),
                         " by " + used if used else ", every model failed: " + failure), flush=True)
        finally:
            fh.close()
    for b in buildings:
        if b[0] in accepted:
            continue
        row = llm_rows.get(b[0])
        if not row or row[1] != "carriers":
            continue
        c = cand.get(b[0], {})
        for nm in row[2].split(";"):
            nm = nm.strip()
            m = matches(nm, c, names)
            for pid in m:
                accepted.setdefault(b[0], {})[pid] = ("llm, bdc filer checked", nm)
            if not m and nm:
                rejected.setdefault(b[0], set()).add(nm)

    op_rows, out_rows = [], []
    for b in buildings:
        c = cand.get(b[0], {})
        acc = accepted.get(b[0], {})
        for pid, (src, ev) in sorted(acc.items()):
            op_rows.append([b[0], pid, "{" + ",".join(str(t) for t in c[pid]) + "}", src, ev[:300]])
        nr = nom.get(b[0])
        lr = llm_rows.get(b[0])
        if acc:
            outcome = "a. attributed by Nominatim tags" if any(v[0] == "nominatim tags" for v in acc.values()) \
                else "b. attributed by the LLM"
        elif not c:
            outcome = "e. not attributed, no carrier files wireline around it"
        elif rejected.get(b[0]):
            outcome = "c. not attributed, the names given file no wireline around it"
        elif lr and lr[1] == "unknown":
            outcome = "d. not attributed, the LLM does not know"
        else:
            outcome = "f. not attributed, not yet asked or failed"
        out_rows.append([b[0], len(c), nr[2] if nr else "", nr[3] if nr else "", lr[1] if lr else "",
                         lr[2] if lr else "", "; ".join(sorted(rejected.get(b[0], ())))[:500], outcome])

    tmp = tempfile.mkdtemp(prefix="operator_")
    try:
        paths = {}
        for k, data in (("op", op_rows), ("out", out_rows)):
            paths[k] = os.path.join(tmp, k + ".csv")
            with open(paths[k], "w", newline="", encoding="utf-8") as f:
                csv.writer(f, lineterminator=NL).writerows(data)
        psql(["-1", "-c", DDL,
              "-c", "\\copy osm_exchange_operator_tbl (osm_id, provider_id, technologies, source, evidence) "
                    "FROM '" + paths["op"] + "' WITH (FORMAT csv, NULL '')",
              "-c", "\\copy osm_exchange_operator_outcome_tbl (osm_id, candidates, nominatim_status, "
                    "nominatim_hints, llm_status, llm_answer, rejected_names, outcome) FROM '"
                    + paths["out"] + "' WITH (FORMAT csv, NULL '')",
              "-c", COMMENTS], "saving the attribution")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    psql(["-f", os.path.join(HERE, "osm_building_attr.sql")], "rebuilding osm_building_attr_tbl")
    sys.stdout.write(psql(["-P", "pager=off", "-f", os.path.join(HERE, "osm_exchange_operator_report.sql")],
                          "the report, osm_exchange_operator_report.sql"))
    pending = [b for b in buildings if b[0] not in accepted and b[0] not in llm_rows]
    other_way = ""
    if pending and (no_model or llm_errors):
        write_pending(pending, cand, names)
        other_way = ("; or send the %d buildings in %s to Kiro, whose answers go in %s"
                     % (len(pending), PENDING, ANSWERS_CSV))
    if no_model:
        not_done("no LLM key is set, in the shell or in " + llm_chain.ENV_FILE + "; the Nominatim part is saved",
                 "put a free key in that file, GEMINI_API_KEY=, GROQ_API_KEY= or OPENROUTER_API_KEY=, "
                 "one per line, and rerun" + other_way)
    if nom_errors or llm_errors:
        not_done("%d Nominatim lookups and %d LLM answers failed; everything else is saved and the "
                 "tables were rebuilt from it" % (nom_errors, llm_errors),
                 "rerun the same command, which asks only for those" + other_way)
    print("OSM OPERATOR DONE: %d buildings, %d attributed to %d building and carrier pairs%s"
          % (len(buildings), len(accepted), len(op_rows),
             "" if llm_ran else "; the LLM was not asked, set LLM_API_URL, LLM_API_KEY and LLM_MODEL"))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "answers already fetched are kept in the two CSV files; rerun to resume")

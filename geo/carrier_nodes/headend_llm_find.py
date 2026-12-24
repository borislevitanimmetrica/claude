"""Step d of the ITDK-BDC description: the headends, central offices and
wire closets an LLM names near hops of a carrier that have no building.

WHY. boris 2026-12-08, the ITDK-BDC description: a. acquire OSM exchange
buildings; b. acquire customer-proximate carrier hops; c. adjust hop
locations to OSM buildings within a short distance; d. find the missing
headends and wire closets with the LLM near congregations of hops that have
no building. "LLM search should be confined geographically. MaxMind city
name may be used, but ip-api.com city name is fresher, more granular and
more reliable." Ruling 1 (a), tentative and reversible, is merged into this
step (boris: "My proposal is to merge ruling 1 into step d", approved): only
lasthop routers named by hoiho or by a CLLI code count, and since neither
gives a building position (the CLLI hints of the CAIDA ruleset carry no
coordinates; that the hoiho places are city level is my inference from the
ruleset, not measured), they give a city and CLLI codes, not a point.

A CONGREGATION is one carrier in one city and state, from two sources:
  ranges   the ip-api ranges of the carrier that step 6 left with no node of
           the carrier within building_max_km(), or within 25 km
           (ip_node_range_tbl of the last run), at the city and state_code
           ip-api gives them (ip2city_dbiplite_probe_tbl). Its centre is the
           median of their points.
  routers  the ITDK lasthop routers of the carrier's ASes (asn_bdc_brand_map_tbl),
           --routers named, the default, ruling 1 (a): those whose DNS name
           (itdk_lasthop_name_tbl) gives a hoiho place, IATA or facility
           hint with its place and state, or a CLLI code, whose state is
           its 5th and 6th letters and whose city is the nodes.geo city when
           the nodes.geo region is that state, or, when the region is empty,
           the rate centre clli_resolve.py found for the code in that state
           (clli_site_tbl, boris 2026-12-20). --routers all adds every
           other lasthop router at its nodes.geo city and region (MaxMind's
           city name; its point is never used, boris: MaxMind positions are
           unreliable). --routers none uses no routers. A congregation of
           routers alone counts only when no building of the carrier in
           headend_node_building_tbl of the last run has that city.
City names are compared upper case, punctuation removed, ST, FT and MT read
as SAINT, FORT and MOUNT. That folding is my choice.

THE QUESTION. One request per --chunk congregations, default 25: the
carrier's brand names, the city and state, and the CLLI codes in its router
names there. The model gives up to 5 street addresses per congregation, or
UNKNOWN.

THE CHECK. An address is ACCEPTED only when all hold, else it is kept with
the first test it fails:
  b. the Census geocoder finds it (geocoding.geo.census.gov,
     locations/onelineaddress, benchmark Public_AR_Current), with a house
     number; where it does not, Nominatim (boris 2026-12-20), one request
     every 1.1 s, the answer rebuilt from its house number, road, city,
     state and postcode
  c. in the city and state asked: the city and state the geocoder gives
     (the postal city) fold to the ones asked
  d. within --near-km of the centre of the congregation's ranges, default
     fibre_reach_max_km() of carrier_node_limits.sql, 80 km: boris
     2026-12-08, the longest practical all-fibre access link (see there);
     a congregation of routers alone has no centre and is judged by b, c
     and e
  e. the carrier files wireline service, technology 10, 40 or 50, in the H3
     resolution 8 cell of the point or the six around it (carrier_hex_tbl),
     as fcc_earth_station_attr.py does
The test is that a building exists at the address in that city where the
carrier files service. It is NOT a test that the building is a headend:
that is the model's word, and the table says so.

NOTHING ACCEPTED IS LOST. Every answer is appended as it arrives to
/home/boris/geo/headend_llm.csv with the congregation's city and centre at
the time it was asked, and every geocode to /home/boris/geo/headend_llm_geocode.csv.
A rerun asks only for congregations not yet answered, and judges every
answer ever given, so a site that places its ranges, and so ends its own
congregation, is kept. Delete the two files to start again.

WITHHELD FOR SAFETY. Gemini sometimes withholds a reply, finishReason
SAFETY. When every model either withheld it or refused for good, with none
overloaded, the request is asked again in two halves, down to one
congregation, which is then recorded as withheld and not asked again; it
waits in the pending prompt (boris 2026-12-20).

WHEN NO MODEL ANSWERS, the congregations left are written as one prompt,
with their keys, to /home/boris/geo/headend_llm_pending_prompt.txt, and
asking stops for this run: after a request every model failed, the next
would fail the same way. Answers to it, from Kiro or anyone, go in
geo/carrier_nodes/headend_llm_answers.csv, one line per address:
key,site,address,kind,reason,answered_by or key,unknown,,,reason,answered_by.
They are copied into the answer file and judged exactly as the model's.
The step still ends DONE, with the number left, so the rerun goes on; the
tables are built from what is settled.

WRITES, all derived, replaced in one transaction:
  headend_llm_cong_tbl    one row per congregation of this run
  headend_llm_answer_tbl  one row per address given, with its outcome
  headend_llm_site_tbl    one row per accepted site and technology filed
carrier_node_inputs.sql adds headend_llm_site_tbl to the merge buildings as
attribution 'llm headend', with the address the geocoder matched.

Usage:
    python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/headend_llm_find.py --count
    python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/headend_llm_find.py
    python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/headend_llm_find.py --prompt-only
Options: --routers named, all or none; --near-km N; --chunk N (1 to 100);
--max-minutes N, no new request or retry once N minutes of asking have
passed (boris's rerun of 2026-12-21 spent its whole 2 hours in this step);
the congregations left are counted and asked on a later run.
--max-requests N, at most N requests this run, the largest congregations
first, the rest left for later runs and counted as not yet answered.
rerun_from_operator.sh passes --max-requests 20, at most 500 congregations
a run: a request takes the LLM's time plus LLM_CHUNK_PAUSE, 20 s, and each
address one Census call, so an unbounded first run could take hours (not
measured). --count and --prompt-only ask nothing and change no table.
Ends in one line beginning HEADEND LLM DONE or HEADEND LLM NOT DONE.
"""

import collections
import csv
import json
import math
import os
import re
import shutil
import statistics
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import llm_adjudicate as llm
import llm_chain
import osm_exchange_operator as op
import step5_hex_reach as reach

HERE = os.path.dirname(os.path.abspath(__file__))
OWN = "Built by headend_llm_find.py."
TABLES = ("headend_llm_cong_tbl", "headend_llm_answer_tbl", "headend_llm_site_tbl")
ASK_CSV = os.environ.get("HEADEND_LLM_CSV", "/home/boris/geo/headend_llm.csv")
GEO_CSV = os.environ.get("HEADEND_GEOCODE_CSV", "/home/boris/geo/headend_llm_geocode.csv")
ANSWERS_CSV = os.environ.get("HEADEND_ANSWERS_CSV", os.path.join(HERE, "headend_llm_answers.csv"))
PENDING = os.environ.get("HEADEND_PENDING_PROMPT", "/home/boris/geo/headend_llm_pending_prompt.txt")
REPLIES = os.environ.get("HEADEND_LLM_REPLIES", "/home/boris/geo/headend_llm_replies.txt")
GEOCODER = os.environ.get("CENSUS_GEOCODER_URL", "https://geocoding.geo.census.gov")
GEO_PAUSE = float(os.environ.get("CENSUS_PAUSE", "0.2"))
GEO_RETRY = float(os.environ.get("GEOCODER_RETRY_SECONDS", "5"))
CHUNK_PAUSE = float(os.environ.get("LLM_CHUNK_PAUSE", "20"))
NL = chr(10)
ASK_COLS = ["key", "provider_id", "city", "state", "cong_lat", "cong_lon", "status", "address", "kind",
            "reason", "model", "fetched_at"]
GEO_COLS_V1 = ["address", "status", "lat", "lon", "matched_address", "city", "state", "zip", "fetched_at"]
# source is census or nominatim. A file in the first layout holds Census
# answers only and is converted, the original kept as .v1.bak.
GEO_COLS = GEO_COLS_V1 + ["source"]
NOMINATIM = os.environ.get("NOMINATIM_URL", "https://nominatim.openstreetmap.org")
NOM_PAUSE = float(os.environ.get("NOMINATIM_PAUSE", "1.1"))
NOM_AGENT = "TruGeo-carrier-nodes/1.0 (headend address check)"
ANS_COLS = ["key", "status", "address", "kind", "reason", "answered_by"]
MAX_SITES = 5
NO_NODE = ("no node of the carrier within building_max_km()", "no node of the carrier within 25 km")

PROMPT = """You are listing the network buildings of United States internet carriers: cable headends and hubs, telephone central offices, and remote terminals or wire centers, the last carrier buildings before the customers.

Each numbered line below is one carrier in one city. Where CLLI codes are given, they are in the DNS names of that carrier's routers in that city.

For each line, give the street address of every such building of THAT carrier in THAT city and state that you know of, at most 5. Give only buildings in the named city. Do not give offices, retail stores, call centers or data centers unless they are also a headend, hub or central office. Do not give the address of a different carrier. Do not invent a house number. Do not guess. If you know of none, answer UNKNOWN for that line. Judge each line on its own.

Reply with one line per building, and nothing else, in this form:
NUMBER|SITE|house number and street, city, state ZIP|headend, hub, central office or remote terminal|short reason
and, for a numbered line where you know of none:
NUMBER|UNKNOWN|short reason

Carriers and cities:
"""

DDL = """
DROP TABLE IF EXISTS headend_llm_site_tbl;
DROP TABLE IF EXISTS headend_llm_answer_tbl;
DROP TABLE IF EXISTS headend_llm_cong_tbl;
CREATE TABLE headend_llm_cong_tbl (
    key          text PRIMARY KEY,
    provider_id  integer NOT NULL,
    city         text NOT NULL,
    state        text NOT NULL,
    ranges       integer NOT NULL,
    routers      integer NOT NULL,
    clli_codes   text,
    cong_lat     double precision,
    cong_lon     double precision,
    asked        text NOT NULL,
    CHECK (asked IN ('answered', 'not yet answered', 'withheld for safety')));
CREATE TABLE headend_llm_answer_tbl (
    key          text NOT NULL,
    provider_id  integer NOT NULL,
    city         text NOT NULL,
    state        text NOT NULL,
    address      text NOT NULL,
    kind         text,
    reason       text,
    model        text,
    geocode      text NOT NULL,
    matched_address text,
    lat          double precision,
    lon          double precision,
    km_from_ranges double precision,
    outcome      text NOT NULL,
    site_id      text,
    PRIMARY KEY (key, address),
    CHECK ((outcome LIKE 'a.%') = (site_id IS NOT NULL)));
CREATE TABLE headend_llm_site_tbl (
    site_id      text NOT NULL,
    provider_id  integer NOT NULL,
    technology   smallint NOT NULL,
    ring         smallint NOT NULL,
    lat          double precision NOT NULL,
    lon          double precision NOT NULL,
    street_line  text,
    locality     text,
    state        text,
    postcode     text,
    kind         text,
    evidence     text NOT NULL,
    PRIMARY KEY (site_id, technology),
    CHECK (technology IN (10, 40, 50)),
    CHECK (ring IN (0, 1)));
"""

COMMENTS = """
COMMENT ON TABLE headend_llm_cong_tbl IS 'Step d: one row per carrier and city where its ip-api ranges have no node within building_max_km() or 25 km, or its named lasthop routers are and it has no building, with the CLLI codes of its router names there and the centre of the ranges. Built by headend_llm_find.py.';
COMMENT ON TABLE headend_llm_answer_tbl IS 'Step d: every address an LLM or the answers file gave for a congregation, with the Census geocoder result and the first test it fails, or a. accepted. Built by headend_llm_find.py.';
COMMENT ON TABLE headend_llm_site_tbl IS 'Step d: accepted LLM sites, one row per technology the carrier files in the H3 cell of the point, ring 0, else the six around it, ring 1. That a site is a headend or CO is the model word only; the checks are that the address exists, lies in the city asked, near the carrier ranges, where the carrier files. Built by headend_llm_find.py.';
"""

RANGES_SQL = """
SELECT c.pid, p.city, p.state_code, count(*),
       percentile_cont(0.5) WITHIN GROUP (ORDER BY r.lat), percentile_cont(0.5) WITHIN GROUP (ORDER BY r.lon)
FROM ip_node_range_tbl r
JOIN ip2city_dbiplite_probe_tbl p ON p.network = r.network AND p.mobile_transit = 'f'
CROSS JOIN LATERAL unnest(r.carriers) AS c(pid)
WHERE r.outcome IN ('""" + "', '".join(NO_NODE) + """')
  AND r.lat IS NOT NULL AND r.lon IS NOT NULL
GROUP BY 1, 2, 3
"""

ROUTERS_SQL = """
SELECT n.node_id, m.pid, coalesce(n.country, ''), coalesce(n.region, ''), coalesce(n.city, ''),
       coalesce(x.hint_type, ''), coalesce(x.code, ''), coalesce(x.place, ''), coalesce(x.st, ''),
       coalesce(x.status, '')
FROM itdk_lasthop_node_tbl n
JOIN (SELECT DISTINCT asn, bdc_provider_id AS pid FROM asn_bdc_brand_map_tbl
      WHERE decision = 'brand' AND bdc_provider_id IS NOT NULL) m ON m.asn = n.asn
LEFT JOIN (SELECT DISTINCT node_id, hint_type, code, place, st, status FROM itdk_lasthop_name_tbl
           WHERE hint_type IS NOT NULL) x ON x.node_id = n.node_id
ORDER BY 1, 2
"""


def not_done(reason, remedy=None):
    print("HEADEND LLM NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done


def me(arg=""):
    return ("python3 -u " + os.path.join(HERE, "headend_llm_find.py") + " " + arg).strip()


def rows_of(sql, what):
    return [r for r in csv.reader(reach.psql(["-At", "--csv", "-c", sql], what=what).splitlines()) if r]


def one(sql, what):
    return reach.psql(["-At", "-c", sql], what=what).strip()


def built_by(rel, owner):
    return one("SELECT coalesce(obj_description(to_regclass('%s'), 'pg_class'), '') LIKE '%%Built by %s.%%' "
               "AND coalesce(obj_description(to_regclass('%s'), 'pg_class'), '') NOT LIKE '%%INCOMPLETE%%'"
               % (rel, owner, rel), "checking " + rel) == "t"


def missing_columns(pairs):
    vals = ", ".join("('%s', '%s')" % p for p in pairs)
    return one("SELECT string_agg(v.t || '.' || v.c, ', ') FROM (VALUES " + vals + ") AS v(t, c) "
               "WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i WHERE i.table_schema = current_schema() "
               "AND i.table_name = v.t AND i.column_name = v.c)", "checking the columns")


def fold(city):
    """Upper case, punctuation removed, ST, FT and MT as SAINT, FORT, MOUNT."""
    words = re.sub(r"[^A-Z0-9]+", " ", (city or "").upper()).split()
    full = {"ST": "SAINT", "FT": "FORT", "MT": "MOUNT"}
    return " ".join(full.get(w, w) for w in words)


def km(lat1, lon1, lat2, lon2):
    d = ((lon2 - lon1 + 540) % 360) - 180
    return 6371 * math.sqrt(math.radians(lat2 - lat1) ** 2 +
                            (math.radians(d) * math.cos(math.radians((lat1 + lat2) / 2))) ** 2)


def parse(text, count):
    """{number: [(status, address, kind, reason)]}. SITE lines for a number
    win over an UNKNOWN for it; at most MAX_SITES distinct addresses each.
    Markdown a model may add is ignored, as osm_exchange_operator.parse does."""
    got = collections.defaultdict(list)
    for ln in (text or "").splitlines():
        ln = ln.replace("**", "").replace("`", "").strip().lstrip("*->#").strip()
        if ln.startswith("|"):
            ln = ln[1:].rstrip("|")
        parts = [p.strip() for p in ln.split("|")]
        if parts:
            parts[0] = parts[0].rstrip(".):").strip()
        if len(parts) < 2 or not parts[0].isdigit() or not 1 <= int(parts[0]) <= count:
            continue
        n, kind = int(parts[0]), parts[1].upper()
        if kind == "SITE" and len(parts) >= 3 and parts[2]:
            got[n].append(("site", llm.one_line(parts[2])[:300], llm.one_line(parts[3] if len(parts) > 3 else "")[:60],
                           llm.one_line(" ".join(parts[4:]))[:200]))
        elif kind == "UNKNOWN":
            got[n].append(("unknown", "", "", llm.one_line(" ".join(parts[2:]))[:200]))
    out = {}
    for n, items in got.items():
        sites, seen = [], set()
        for it in items:
            if it[0] == "site" and it[1].upper() not in seen and len(sites) < MAX_SITES:
                seen.add(it[1].upper())
                sites.append(it)
        out[n] = sites or [next(it for it in items if it[0] == "unknown")]
    return out


def geocode(address):
    """('found', lat, lon, matched, city, state, zip), ('not found', ...) or
    ('error', reason). Errors are not cached and are asked again next run."""
    q = urllib.parse.urlencode({"address": address, "benchmark": "Public_AR_Current", "format": "json"})
    url = GEOCODER.rstrip("/") + "/geocoder/locations/onelineaddress?" + q
    last = ""
    for attempt in range(4):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                body = json.loads(r.read().decode("utf-8"))
            ms = body["result"]["addressMatches"]
            if not ms:
                return ("not found", "", "", "", "", "", "")
            m = ms[0]
            c = m.get("addressComponents", {})
            return ("found", float(m["coordinates"]["y"]), float(m["coordinates"]["x"]),
                    m.get("matchedAddress", ""), c.get("city", ""), c.get("state", ""), c.get("zip", ""))
        except urllib.error.HTTPError as e:
            last = "HTTP %d" % e.code
            if e.code not in (429, 500, 502, 503, 504):
                break
        except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError, IndexError) as e:
            last = llm.one_line(type(e).__name__ + ": " + str(getattr(e, "reason", e)))[:150]
        if attempt < 3:
            time.sleep(GEO_RETRY * (attempt + 1))
    return ("error", last)


def state_codes():
    """{lower-case state name or upper-case USPS code: USPS code}, from the
    Census Bureau list census_state_codes.txt beside this file."""
    out = {}
    with open(os.path.join(HERE, "census_state_codes.txt"), encoding="utf-8") as fh:
        for r in csv.reader(fh, delimiter="|"):
            if len(r) == 4 and r[0] != "STATE":
                out[r[1].upper()] = r[1].upper()
                out[" ".join(r[2].lower().split())] = r[1].upper()
    return out


STATES = state_codes()


def geocode_nominatim(address):
    """As geocode(), from Nominatim, for an address the Census geocoder does
    not find (boris 2026-12-08: 1010 Pine St, St. Louis, the Southwestern
    Bell Building, is on no Census address range but is in OSM). The match
    is rebuilt from the house number, road, city, state and postcode, so the
    same house-number and city tests apply."""
    q = urllib.parse.urlencode({"format": "jsonv2", "q": address, "limit": "1", "countrycodes": "us",
                                "addressdetails": "1"})
    req = urllib.request.Request(NOMINATIM.rstrip("/") + "/search?" + q, headers={"User-Agent": NOM_AGENT})
    last = ""
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                ans = json.loads(r.read().decode("utf-8"))
            if not ans:
                return ("not found", "", "", "", "", "", "")
            a = ans[0].get("address", {})
            city = a.get("city") or a.get("town") or a.get("village") or a.get("hamlet") or a.get("municipality") or ""
            st = STATES.get(" ".join((a.get("state") or "").lower().split()), "")
            hn, road, pc = a.get("house_number", ""), a.get("road", ""), a.get("postcode", "")
            matched = (("%s %s, %s, %s, %s" % (hn, road, city, st, pc)) if hn else (road or ans[0].get("display_name", ""))).upper()
            return ("found", float(ans[0]["lat"]), float(ans[0]["lon"]), matched, city.upper(), st, pc)
        except urllib.error.HTTPError as e:
            last = "HTTP %d" % e.code
            if e.code not in (429, 500, 502, 503, 504):
                break
        except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError, IndexError) as e:
            last = llm.one_line(type(e).__name__ + ": " + str(getattr(e, "reason", e)))[:150]
        if attempt < 2:
            time.sleep(GEO_RETRY * (attempt + 1))
    return ("error", last)


def upgrade_geo():
    """Convert a geocode file of the first layout, keeping the original."""
    if not os.path.exists(GEO_CSV):
        return
    with open(GEO_CSV, newline="", encoding="utf-8") as fh:
        rows = list(csv.reader(fh))
    if not rows or rows[0] != GEO_COLS_V1:
        return
    backup = GEO_CSV + ".v1.bak"
    if os.path.exists(backup):
        not_done(GEO_CSV + " is in the first layout and " + backup + " already exists, so converting would "
                 "overwrite a backup", "move " + backup + " aside and rerun; nothing was changed")
    shutil.copy2(GEO_CSV, backup)
    tmp = GEO_CSV + ".tmp"
    with open(tmp, "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh, lineterminator=NL)
        w.writerow(GEO_COLS)
        for r in rows[1:]:
            if len(r) == len(GEO_COLS_V1):
                w.writerow(r + ["census"])
    os.replace(tmp, GEO_CSV)
    print("converted %s to the layout that records the geocoder; the original is kept as %s" % (GEO_CSV, backup),
          flush=True)


def read_rows(path, cols, what):
    if not os.path.exists(path):
        return []
    with open(path, newline="", encoding="utf-8") as fh:
        rd = csv.reader(fh)
        if next(rd, None) != cols:
            not_done(path + " exists but does not start with the header " + ",".join(cols)
                     + ", so it was not written by this program", "move it aside and rerun; nothing was changed")
        return [r for r in rd if len(r) == len(cols)]


def appender(path, cols):
    new = not os.path.exists(path)
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    fh = open(path, "a", newline="", encoding="utf-8")
    w = csv.writer(fh, lineterminator=NL)
    if new:
        w.writerow(cols)
        fh.flush()
    return fh, w


def read_answers(path):
    """{key: [(status, address, kind, reason, answered_by)]} from the answers file."""
    done = collections.defaultdict(list)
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
            if len(row) != len(ANS_COLS) or row[1] not in ("site", "unknown") or row[0].count("|") != 2 \
                    or (row[1] == "site") != bool(row[2].strip()):
                not_done("%s line %d is not key,site or unknown,address,kind,reason,answered_by with an address "
                         "exactly when the status is site: %s" % (path, k, ",".join(row)),
                         "fix that line; nothing was changed")
            done[row[0].strip()].append((row[1], row[2].strip(), row[3].strip(), row[4].strip(),
                                         "answers file, " + (row[5].strip() or "unnamed")))
    return done


def prompt_text(part, names, with_keys=False):
    lines = [PROMPT]
    for n, c in enumerate(part, 1):
        nm = " / ".join(names.get(c["pid"], ["provider %d" % c["pid"]])[:4])
        clli = ("CLLI codes in its router names there: " + ", ".join(sorted(c["clli"])) + ".") if c["clli"] else ""
        lines.append(("%d. %sCarrier: %s. City: %s, %s. %s" % (n, ("Key %s. " % c["key"]) if with_keys else "",
                                                            nm, c["city"], c["state"], clli)).rstrip())
    return NL.join(lines)


def write_pending(part, names):
    os.makedirs(os.path.dirname(os.path.abspath(PENDING)), exist_ok=True)
    with open(PENDING, "w", encoding="utf-8") as fh:
        fh.write(prompt_text(part, names, with_keys=True) + NL)
        fh.write(NL + "Answers go in " + ANSWERS_CSV + ", header " + ",".join(ANS_COLS) + NL)


def congregations(mode, report):
    """The congregations of this run, largest first, and the sources used."""
    cong = {}

    def get(pid, city, st):
        key = "%d|%s|%s" % (pid, fold(city), st.upper())
        c = cong.get(key)
        if c is None:
            c = cong[key] = {"key": key, "pid": pid, "spell": collections.Counter(), "state": st.upper(),
                             "ranges": 0, "routers": set(), "clli": set(), "centre": None, "centre_n": 0}
        return c

    sources = []
    if not built_by("ip_node_range_tbl", "step6_ip_node.sql"):
        print("NOTE: ip_node_range_tbl is missing or was not built by step6_ip_node.sql, so no ranges are used; "
              "rerun this after step 6 has run", flush=True)
        sources.append("ranges no (no step 6 result)")
    else:
        miss = missing_columns([("ip_node_range_tbl", c) for c in ("network", "carriers", "outcome", "lat", "lon")]
                               + [("ip2city_dbiplite_probe_tbl", c) for c in ("network", "city", "state_code",
                                                                             "mobile_transit")])
        if miss:
            not_done("these columns are missing: " + miss, "report this line; nothing was changed")
        no_city = 0
        for pid, city, st, n, la, lo in rows_of(RANGES_SQL, "reading the ranges with no node"):
            if not fold(city) or not re.fullmatch(r"[A-Za-z]{2}", st or ""):
                no_city += int(n)
                continue
            c = get(int(pid), city, st)
            c["spell"][city] += int(n)
            c["ranges"] += int(n)
            if int(n) > c["centre_n"]:
                c["centre"], c["centre_n"] = (float(la), float(lo)), int(n)
        report.append("ranges with no node of their carrier within building_max_km() or 25 km, by carrier: %d in "
                      "%d carrier and city pairs; %d with no city or two-letter state from ip-api, not used"
                      % (sum(c["ranges"] for c in cong.values()), len(cong), no_city))
        sources.append("ranges yes")

    if mode == "none":
        sources.append("routers no (--routers none)")
    elif not (built_by("itdk_lasthop_node_tbl", "itdk_lasthop_load.py")
              and built_by("itdk_lasthop_name_tbl", "itdk_router_names_load.py")):
        print("NOTE: itdk_lasthop_node_tbl or itdk_lasthop_name_tbl is missing, unfinished or not built by its "
              "loader, so no routers are used; run itdk_lasthop_load.py load and itdk_router_names_load.py load",
              flush=True)
        sources.append("routers no (tables not loaded)")
    else:
        has_bld = built_by("headend_node_building_tbl", "carrier_node_inputs.sql")
        bld = set()
        if has_bld:
            for pid, city, st in rows_of("SELECT DISTINCT provider_id, coalesce(match_city, ''), coalesce(state, '') "
                                         "FROM headend_node_building_tbl", "reading the building cities"):
                bld.add((int(pid), fold(city), st.upper()))
        else:
            print("NOTE: headend_node_building_tbl is missing, so every router city counts as having no building",
                  flush=True)
        # RATE CENTRES, boris 2026-12-20: a router whose nodes.geo region is
        # empty but whose name carries a CLLI code is placed at the rate
        # centre clli_resolve.py found for the code, when its state is the
        # code's. A rate centre is a tariff area, used here as the city.
        rcmap = {}
        if not missing_columns([("clli_site_tbl", c) for c in ("clli6", "rate_centre", "region")]):
            for code, rcn, reg in rows_of("SELECT clli6, min(rate_centre), min(region) FROM clli_site_tbl "
                                          "WHERE coalesce(btrim(rate_centre), '') <> '' GROUP BY clli6 "
                                          "HAVING count(DISTINCT rate_centre) = 1", "reading the rate centres"):
                rcmap[code.lower()] = (rcn, (reg or "").upper())
        else:
            print("NOTE: clli_site_tbl is missing or lacks clli6, rate_centre or region, so no router is placed by "
                  "its rate centre; run clli_resolve.py resolve --lasthop", flush=True)
        by_rc = 0
        per = {}
        for r in rows_of(ROUTERS_SQL, "reading the lasthop routers"):
            nid, pid = r[0], int(r[1])
            x = per.setdefault((nid, pid), {"country": r[2], "region": r[3].upper(), "city": r[4],
                                            "places": set(), "clli": set()})
            if r[5] == "clli" and len(r[6]) >= 6:
                x["clli"].add(r[6][:6].lower())
            elif r[5] in ("place", "iata", "facility") and r[9] == "located" and r[7] and re.fullmatch(r"[A-Za-z]{2}", r[8]):
                x["places"].add((r[7], r[8].upper()))
        why = collections.Counter()
        regions = collections.Counter()
        used = 0
        for (nid, pid), x in per.items():
            if x["country"] != "US":
                why["not in the US by nodes.geo"] += 1
                continue
            spots = set(x["places"])
            clli_here = collections.defaultdict(set)
            for code in x["clli"]:
                st = code[4:6].upper()
                if x["region"] == st and fold(x["city"]):
                    spots.add((x["city"], st))
                    clli_here[(fold(x["city"]), st)].add(code)
                elif not x["region"] and code in rcmap and rcmap[code][1] == st and fold(rcmap[code][0]):
                    city = rcmap[code][0].title()
                    spots.add((city, st))
                    clli_here[(fold(city), st)].add(code)
                    by_rc += 1
                else:
                    why["a CLLI code whose state is not the nodes.geo region"] += 1
                    regions[x["region"] or "(empty)"] += 1
            if not spots and mode == "all" and fold(x["city"]) and re.fullmatch(r"[A-Z]{2}", x["region"]):
                spots.add((x["city"], x["region"]))
                why["no usable name hint, used at its nodes.geo city (--routers all)"] += 1
            if not spots:
                if not x["clli"]:
                    why["no CLLI or located place in its name" if mode == "named" else "no city"] += 1
                continue
            used += 1
            for city, st in spots:
                c = get(pid, city, st)
                c["spell"][city] += 0
                c["routers"].add(nid)
                c["clli"] |= clli_here.get((fold(city), st), set())
        for c in cong.values():
            fcity = c["key"].split("|")[1]
            c["router_has_building"] = (c["pid"], fcity, c["state"]) in bld or (c["pid"], fcity, "") in bld
        report.append("lasthop routers of carriers, --routers %s: %d router and carrier pairs, %d give a city; "
                      "not used: %s" % (mode, len(per), used,
                                        "; ".join("%s %d" % kv for kv in sorted(why.items())) or "none"))
        report.append("CLLI codes of routers with no nodes.geo region placed by their rate centre, clli_site_tbl: %d"
                      % by_rc)
        if regions:
            report.append("nodes.geo regions of the routers whose CLLI state differs, most common: "
                          + ", ".join("%s %d" % kv for kv in regions.most_common(8)))
        sources.append("routers yes (%s)" % mode)

    out = []
    dropped = 0
    for c in cong.values():
        if c["ranges"] == 0 and c.get("router_has_building"):
            dropped += 1
            continue
        c["city"] = sorted(c["spell"].items(), key=lambda kv: (-kv[1], kv[0]))[0][0]
        out.append(c)
    if dropped:
        report.append("carrier and city pairs of routers alone where the carrier already has a building, not asked: %d"
                      % dropped)
    out.sort(key=lambda c: (-c["ranges"], -len(c["routers"]), c["key"]))
    return out, sources


def main():
    args = sys.argv[1:]
    mode, near, chunk, count_only, prompt_only, max_req, max_min = "named", None, 25, False, False, 0, 0.0
    while args:
        a = args.pop(0)
        if a == "--count":
            count_only = True
        elif a == "--prompt-only":
            prompt_only = True
        elif a == "--routers" and args and args[0] in ("named", "all", "none"):
            mode = args.pop(0)
        elif a == "--near-km" and args and re.fullmatch(r"[0-9]+([.][0-9]+)?", args[0]) and 0 < float(args[0]) <= 200:
            near = float(args.pop(0))
        elif a == "--chunk" and args and args[0].isdigit() and 1 <= int(args[0]) <= 100:
            chunk = int(args.pop(0))
        elif a == "--max-requests" and args and args[0].isdigit() and int(args[0]) >= 1:
            max_req = int(args.pop(0))
        elif a == "--max-minutes" and args and re.fullmatch(r"[0-9]+([.][0-9]+)?", args[0]) and float(args[0]) > 0:
            max_min = float(args.pop(0))
        else:
            not_done("unknown or incomplete argument " + repr(a),
                     "the arguments are --count, --prompt-only, --routers named, all or none, --near-km N "
                     "(above 0, at most 200), --chunk N (1 to 100), --max-requests N (1 or more) and --max-minutes N "
                     "(above 0)")

    reach.psql(["-f", os.path.join(HERE, "carrier_node_limits.sql")], what="defining the limits, carrier_node_limits.sql")
    if near is None:
        near = float(one("SELECT fibre_reach_max_km()", "reading fibre_reach_max_km()"))
    absent = one("SELECT string_agg(n, ', ') FROM (VALUES ('carrier_hex_tbl'), ('asn_bdc_brand_map_tbl'), "
                 "('bdc_carrier_tbl'), ('brand_tech_tbl')) AS v(n) WHERE to_regclass(v.n) IS NULL", "checking the tables")
    if absent:
        not_done("these are missing: " + absent, "run h3_coverage_build.sql and the BDC load first; nothing was changed")
    clash = one("SELECT string_agg(c.relname, ', ') FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
                "AND n.nspname = current_schema() WHERE c.relname IN ('" + "', '".join(TABLES) + "') "
                "AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE '%" + OWN + "%'", "checking the output tables")
    if clash:
        not_done("these tables exist and were not built by this program: " + clash + ". NOTHING WAS DROPPED",
                 "tell me what they are before anything replaces them")
    h3 = None
    if not (count_only or prompt_only):
        h3, _ = reach.h3_ready()

    report = []
    cong, sources = congregations(mode, report)
    for ln in report:
        print(ln, flush=True)
    names = collections.defaultdict(list)
    for r in rows_of(op.NAMES_SQL, "reading the carrier names"):
        names[int(r[0])].append(r[1])

    asked = read_rows(ASK_CSV, ASK_COLS, "the answers")
    settled = {r[0] for r in asked if r[6] in ("site", "unknown")}
    answers_file = read_answers(ANSWERS_CSV)
    todo = [c for c in cong if c["key"] not in settled]
    capped = []
    stale = sorted(set(answers_file) - {c["key"] for c in todo})
    if stale:
        print("NOTE: %d keys of %s are not congregations still to answer this run and are not used: %s"
              % (len(stale), ANSWERS_CSV, ", ".join(stale[:10])), flush=True)
    from_file = [c for c in todo if c["key"] in answers_file]
    # A congregation every model withheld for safety, alone, is not asked
    # again; it waits in the pending prompt for the answers file.
    blocked = {r[0] for r in asked if r[6] == "blocked"}
    withheld = [c for c in todo if c["key"] in blocked and c["key"] not in answers_file]
    ask_list = [c for c in todo if c["key"] not in answers_file and c["key"] not in blocked]
    if max_req and len(ask_list) > max_req * chunk:
        capped = ask_list[max_req * chunk:]
        ask_list = ask_list[:max_req * chunk]
    print("%d carrier and city congregations: %d with ranges, %d of routers alone; %d answered in %s, "
          "%d answered in the answers file %s, %d to ask in %d requests of up to %d"
          % (len(cong), sum(1 for c in cong if c["ranges"]), sum(1 for c in cong if not c["ranges"]),
             len(cong) - len(todo), ASK_CSV, len(from_file), ANSWERS_CSV, len(ask_list) + len(capped),
             (len(ask_list) + len(capped) + chunk - 1) // chunk, chunk), flush=True)
    if capped:
        print("--max-requests %d: the %d largest are asked this run, the %d after them on later runs"
              % (max_req, len(ask_list), len(capped)), flush=True)
    if count_only:
        print("the 15 largest:", flush=True)
        for c in cong[:15]:
            print("  %s  %s, %s: %d ranges, %d routers, CLLI %s" % (c["key"], c["city"], c["state"], c["ranges"],
                                                                    len(c["routers"]), " ".join(sorted(c["clli"])) or "-"),
                  flush=True)
        print("HEADEND LLM DONE: counted only, nothing asked and no table changed; sources: " + ", ".join(sources))
        return
    if prompt_only:
        if ask_list or withheld:
            write_pending(ask_list + withheld, names)
            with open(PENDING, encoding="utf-8") as fh:
                sys.stdout.write(fh.read())
        print("HEADEND LLM DONE: prompt only, %d congregations in %s; nothing asked and no table changed"
              % (len(ask_list) + len(withheld), PENDING if ask_list or withheld else "no file"))
        return

    stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    fh, w = appender(ASK_CSV, ASK_COLS)

    def record(c, status, address, kind, reason, model):
        la, lo = c["centre"] if c["centre"] else ("", "")
        row = [c["key"], c["pid"], c["city"], c["state"], la, lo, status, address, kind, reason, model, stamp]
        w.writerow(row)
        asked.append([str(v) for v in row])

    left = []
    timed_out = []
    try:
        for c in from_file:
            for st, ad, kind, why, by in answers_file[c["key"]]:
                record(c, st, ad, kind, why, by)
        fh.flush()
        chain = llm_chain.build_chain(lambda m: print(m, flush=True)) if ask_list else []
        if ask_list and not chain:
            print("LLM: no model is configured, so the %d congregations were not asked" % len(ask_list), flush=True)
            left = ask_list
        elif ask_list:
            print("LLM: %d models to try in turn, at most %s attempts each: %s"
                  % (len(chain), os.environ.get("LLM_ATTEMPTS", "3"),
                     ", ".join(x[0] + ":" + x[3] for x in chain)), flush=True)
            # A request every model withholds for safety is asked again in
            # two halves, down to one congregation, which is then recorded
            # as withheld. Halves count against a budget of twice
            # --max-requests, so a run cannot grow without bound.
            queue = [ask_list[i:i + chunk] for i in range(0, len(ask_list), chunk)]
            budget = 2 * max_req if max_req else None
            deadline = time.time() + 60 * max_min if max_min else None
            sent = asked_n = 0
            while queue:
                part = queue.pop(0)
                if deadline is not None and sent and time.time() >= deadline:
                    rest = part + [c for q in queue for c in q]
                    timed_out.extend(rest)
                    print("  LLM: --max-minutes %g reached after %d requests; the %d congregations left are not asked "
                          "this run" % (max_min, sent, len(rest)), flush=True)
                    break
                if budget is not None and sent >= budget:
                    rest = part + [c for q in queue for c in q]
                    left.extend(rest)
                    print("  LLM: %d requests sent, twice --max-requests; the %d congregations left are not asked "
                          "this run" % (sent, len(rest)), flush=True)
                    break
                if sent:
                    time.sleep(CHUNK_PAUSE)
                sent += 1
                stats = {}
                reply, used, failure = llm_chain.ask(chain, prompt_text(part, names), 300,
                                                     lambda m: print(m, flush=True), stats=stats,
                                                     deadline=deadline)
                if reply is None and stats.get("budget"):
                    rest = part + [c for q in queue for c in q]
                    timed_out.extend(rest)
                    print("  LLM: --max-minutes %g reached during a request; the %d congregations left are not asked "
                          "this run" % (max_min, len(rest)), flush=True)
                    break
                # Split only when no model failed for overload: under overload
                # a split only multiplies requests (boris's rerun of 2026-12-21).
                if reply is None and stats.get("safety") and not stats.get("transient"):
                    if len(part) > 1:
                        half = len(part) // 2
                        queue[:0] = [part[:half], part[half:]]
                        print("  LLM: %d models withheld the reply for safety; its %d congregations are asked in "
                              "two halves" % (stats["safety"], len(part)), flush=True)
                        continue
                    record(part[0], "blocked", "", "", "withheld for safety: " + failure, "")
                    withheld.append(part[0])
                    asked_n += 1
                    fh.flush()
                    print("  LLM: %s withheld for safety by every model; it waits for the answers file"
                          % part[0]["key"], flush=True)
                    continue
                if reply is None:
                    rest = part + [c for q in queue for c in q]
                    left.extend(rest)
                    print("  LLM: every model failed, %s; the %d congregations left are not asked this run"
                          % (failure, len(rest)), flush=True)
                    break
                got = parse(reply, len(part))
                if len(got) < len(part):
                    with open(REPLIES, "a", encoding="utf-8") as rf:
                        rf.write("=== %s %s, %d of %d parsed%s%s%s" % (stamp, used, len(got), len(part), NL, reply, NL))
                for n, c in enumerate(part, 1):
                    if n in got:
                        for st, ad, kind, why in got[n]:
                            record(c, st, ad, kind, why, used)
                    else:
                        record(c, "error", "", "", "the reply did not answer this line", used)
                        left.append(c)
                fh.flush()
                asked_n += len(part)
                print("  LLM: %d of %d asked, %d answered, by %s" % (asked_n, len(ask_list), len(got), used),
                      flush=True)
    finally:
        fh.close()

    # THE GEOCODER, for every address ever given that has no settled geocode.
    upgrade_geo()
    geo = {}
    for r in read_rows(GEO_CSV, GEO_COLS, "the geocodes"):
        geo[r[0]] = r
    want = sorted({r[7] for r in asked if r[6] == "site" and r[7] and r[7] not in geo})
    print("%d addresses given, %d already geocoded in %s, %d to geocode"
          % (len({r[7] for r in asked if r[6] == "site"}), len(geo), GEO_CSV, len(want)), flush=True)
    geo_errors, streak = {}, 0
    gfh, gw = appender(GEO_CSV, GEO_COLS)
    try:
        for k, ad in enumerate(want, 1):
            t0 = time.time()
            g = geocode(ad)
            if g[0] == "error":
                geo_errors[ad] = g[1]
                streak += 1
                if streak >= 5:
                    print("  the geocoder failed 5 times running, last %s; the %d addresses left wait for a rerun"
                          % (g[1], len(want) - k), flush=True)
                    for rest in want[k:]:
                        geo_errors[rest] = "not tried, the geocoder was failing"
                    break
                continue
            streak = 0
            row = [ad] + [str(v) for v in g] + [time.strftime("%Y-%m-%dT%H:%M:%S%z"), "census"]
            gw.writerow(row)
            gfh.flush()
            geo[ad] = row
            if k % 50 == 0 or k == len(want):
                print("  %d of %d geocoded" % (k, len(want)), flush=True)
            wait = GEO_PAUSE - (time.time() - t0)
            if wait > 0:
                time.sleep(wait)
        given = {r[7] for r in asked if r[6] == "site" and r[7]}
        nom_want = sorted(ad for ad in given if ad in geo and geo[ad][1] == "not found" and geo[ad][9] == "census")
        if nom_want:
            print("%d addresses the Census geocoder does not find, asked of Nominatim at one every %.1f s"
                  % (len(nom_want), NOM_PAUSE), flush=True)
        for k, ad in enumerate(nom_want, 1):
            t0 = time.time()
            g = geocode_nominatim(ad)
            if g[0] == "error":
                geo_errors[ad] = "Nominatim " + g[1]
            else:
                row = [ad] + [str(v) for v in g] + [time.strftime("%Y-%m-%dT%H:%M:%S%z"), "nominatim"]
                gw.writerow(row)
                gfh.flush()
                geo[ad] = row
            wait = NOM_PAUSE - (time.time() - t0)
            if wait > 0 and k < len(nom_want):
                time.sleep(wait)
    finally:
        gfh.close()

    # THE CHECK, of every address ever given.
    answers = {}
    for r in asked:
        if r[6] == "site" and r[7]:
            answers.setdefault((r[0], r[7]), r)
    pts = {}
    for (key, ad), r in answers.items():
        g = geo.get(ad)
        if g and g[1] == "found":
            pts[(key, ad)] = (float(g[2]), float(g[3]))
    cells = {}
    for (key, ad), (la, lo) in pts.items():
        c0 = h3.latlng_to_cell(la, lo, 8)
        cells[(c0, 0)] = True
        for nb in h3.grid_ring(c0, 1):
            cells[(nb, 1)] = True
    filed = collections.defaultdict(dict)
    if cells:
        tmp = tempfile.mkdtemp(prefix="headend_llm_")
        try:
            path = os.path.join(tmp, "cells.csv")
            with open(path, "w", newline="") as f:
                csv.writer(f, lineterminator=NL).writerows(sorted({(c,) for c, _ in cells}))
            for cell, pid, tech in rows_of_copy(path):
                filed[cell].setdefault(int(pid), set()).add(int(tech))
        finally:
            shutil.rmtree(tmp, ignore_errors=True)

    ans_rows, site_rows = [], {}
    for (key, ad), r in sorted(answers.items()):
        pid, city, st = int(r[1]), r[2], r[3]
        g = geo.get(ad)
        lat = lon = kmr = ""
        site_id = ""
        matched = g[4] if g else ""
        if not g or ad in geo_errors:
            gstat, outcome = "error", "f. geocoding failed, asked again next run: " + geo_errors.get(ad, "not tried")
        elif g[1] != "found":
            gstat, outcome = "not found", ("b. neither the Census geocoder nor Nominatim finds the address"
                                           if g[9] == "nominatim" else "b. the Census geocoder does not find the address")
        else:
            gstat = "found"
            lat, lon = float(g[2]), float(g[3])
            if not re.match(r"[0-9]", matched):
                outcome = "b. the %s match has no house number" % ("Nominatim" if g[9] == "nominatim" else "Census geocoder")
            elif fold(g[5]) != fold(city) or g[6].upper() != st:
                outcome = "c. the address is in %s, %s, not the city asked" % (g[5], g[6])
            elif r[4] and r[5] and km(float(r[4]), float(r[5]), lat, lon) > near:
                kmr = round(km(float(r[4]), float(r[5]), lat, lon), 2)
                outcome = "d. farther than %g km from the centre of the carrier's ranges" % near
            else:
                if r[4] and r[5]:
                    kmr = round(km(float(r[4]), float(r[5]), lat, lon), 2)
                c0 = h3.latlng_to_cell(lat, lon, 8)
                techs = {}
                for t in filed.get(c0, {}).get(pid, ()):
                    techs[t] = 0
                for nb in h3.grid_ring(c0, 1):
                    for t in filed.get(nb, {}).get(pid, ()):
                        techs.setdefault(t, 1)
                if not techs:
                    outcome = "e. the carrier files no wireline service in its cell or the six around it"
                else:
                    outcome = "a. accepted"
                    site_id = "llm:%d@%.4f,%.4f" % (pid, lat, lon)
                    parts = [p.strip() for p in matched.split(",")]
                    for t, ring in techs.items():
                        prev = site_rows.get((site_id, t))
                        ev = ("%s, %s for %s, %s, by %s" % (ad, r[8] or "kind not given", city, st, r[10]))[:300]
                        if prev is None or ring < prev[3]:
                            site_rows[(site_id, t)] = [site_id, pid, t, ring, lat, lon, parts[0] if parts else "",
                                                       g[5], g[6], g[7], r[8], ev]
        if kmr == "" and r[4] and r[5] and lat != "":
            kmr = round(km(float(r[4]), float(r[5]), lat, lon), 2)
        ans_rows.append([key, pid, city, st, ad, r[8], r[9], r[10], gstat, matched, lat, lon, kmr, outcome, site_id])

    settled_now = {r[0] for r in asked if r[6] in ("site", "unknown")}
    cong_rows = [[c["key"], c["pid"], c["city"], c["state"], c["ranges"], len(c["routers"]),
                  " ".join(sorted(c["clli"])), c["centre"][0] if c["centre"] else "", c["centre"][1] if c["centre"] else "",
                  "answered" if c["key"] in settled_now else
                  "withheld for safety" if c["key"] in {x["key"] for x in withheld} else "not yet answered"] for c in cong]
    tmp = tempfile.mkdtemp(prefix="headend_llm_")
    try:
        paths = {}
        for k, data in (("c", cong_rows), ("a", ans_rows), ("s", list(site_rows.values()))):
            paths[k] = os.path.join(tmp, k + ".csv")
            with open(paths[k], "w", newline="", encoding="utf-8") as f:
                csv.writer(f, lineterminator=NL).writerows(data)
        reach.psql(["-1", "-c", DDL,
                    "-c", "\\copy headend_llm_cong_tbl FROM '" + paths["c"] + "' WITH (FORMAT csv, NULL '')",
                    "-c", "\\copy headend_llm_answer_tbl FROM '" + paths["a"] + "' WITH (FORMAT csv, NULL '')",
                    "-c", "\\copy headend_llm_site_tbl FROM '" + paths["s"] + "' WITH (FORMAT csv, NULL '')",
                    "-c", COMMENTS], what="saving the step d tables")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.stdout.write(reach.psql(["-P", "pager=off",
        "-c", "SELECT outcome_class AS outcome, count(*) AS addresses, count(DISTINCT key) AS congregations FROM "
              "(SELECT key, CASE WHEN outcome LIKE 'c.%' THEN 'c. the address is in another city' ELSE outcome END "
              "AS outcome_class FROM headend_llm_answer_tbl) a GROUP BY 1 ORDER BY 1",
        "-c", "SELECT asked, count(*) AS congregations, sum(ranges) AS ranges, "
              "count(*) FILTER (WHERE EXISTS (SELECT 1 FROM headend_llm_answer_tbl a WHERE a.key = c.key "
              "AND a.outcome LIKE 'a.%')) AS with_an_accepted_site FROM headend_llm_cong_tbl c GROUP BY 1 ORDER BY 1",
        "-c", "SELECT s.provider_id, (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = s.provider_id) "
              "AS a_brand, count(DISTINCT s.site_id) AS sites, string_agg(DISTINCT s.technology::text, ' ') AS techs "
              "FROM headend_llm_site_tbl s GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 20"],
        what="reporting step d"))
    n_sites = len({r[0] for r in site_rows.values()})
    n_failed = len(left)
    left += capped + withheld + timed_out
    if left:
        write_pending(left, names)
        print("HEADEND LLM DONE, %d CONGREGATIONS NOT YET ANSWERED: %d sites accepted of %d addresses; %d not answered "
              "by a model, %d beyond --max-requests, %d withheld for safety, %d left when --max-minutes ran out; "
              "sources: %s. They are in %s for Kiro, whose answers go in %s, or a rerun asks them"
              % (len({c["key"] for c in left}), n_sites, len(ans_rows), n_failed, len(capped), len(withheld),
                 len(timed_out), ", ".join(sources), PENDING, ANSWERS_CSV))
    else:
        print("HEADEND LLM DONE: %d congregations, %d sites accepted of %d addresses, %d geocodes to retry; sources: %s"
              % (len(cong), n_sites, len(ans_rows), len(geo_errors), ", ".join(sources)))


def rows_of_copy(path):
    out = reach.psql(["-At", "--csv",
                      "-c", "CREATE TEMP TABLE hl_cell_tmp (h3_res8_id text PRIMARY KEY)",
                      "-c", "\\copy hl_cell_tmp FROM '" + path + "' WITH (FORMAT csv)",
                      "-c", "SELECT DISTINCT h.h3_res8_id, h.provider_id, h.technology FROM hl_cell_tmp e "
                            "JOIN carrier_hex_tbl h ON h.h3_res8_id = e.h3_res8_id AND h.technology IN (10, 40, 50)"],
                     what="reading the carriers filing around the sites")
    return [r for r in csv.reader(out.splitlines()) if len(r) == 3]


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "answers already fetched are kept in " + ASK_CSV + " and " + GEO_CSV
                 + "; rerun the same command to resume")

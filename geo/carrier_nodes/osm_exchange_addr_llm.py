"""Street addresses from an LLM for the exchange buildings OSM could not
address, each checked against the building's position before it is accepted.

WHY, boris: addresses come from OSM first, and from an LLM where no other
source has one. After osm_exchange_addr.py (own tags) and
osm_exchange_addr_fill.py (Nominatim, accepted out to building_max_km()),
the buildings left are those with no full street address from either.

THE CHECK: an LLM answer is ACCEPTED only when Nominatim's forward search
places it within building_max_km() of the building. That is 2 km, boris
2026-11-30, raised from 0.867 km, and is defined once in
carrier_node_limits.sql. An LLM can produce a plausible address that does not exist, and
an unchecked one would be a guess recorded as fact. Rejected answers are
kept, with the distance, and reported; nothing is dropped silently.

HOW
  1. For each remaining building: its carrier brands, its OSM name, its
     coordinates, and the road and locality Nominatim returned, if any.
  2. ONE LLM request for every building still to be asked, boris: "Ask in a
     single question to avoid rate limit." The first version asked one
     building per request and hit HTTP 429 on 40 of 134. llm_adjudicate.py
     measured that answers can change with what else is in a batch; here
     that risk is contained, because no answer is accepted until Nominatim
     places it within building_max_km() of the building. A building the reply leaves
     out is recorded as an error and asked again on a rerun.
  3. For an address answer, a Nominatim forward search, at most one request
     every 1.1 seconds, and the distance from its result to the building.
  4. Every answer is appended to /home/boris/geo/osm_exchange_addr_llm.csv as
     it arrives, so a cancel loses nothing and a rerun asks only for what is
     not yet settled.
  5. Loads osm_exchange_addr_llm_tbl in one transaction, then runs
     osm_exchange_addr_final.sql, which builds osm_building_addr_tbl: one
     address per attributed building, from the best source that has one.

The LLM is set by the same environment variables as llm_adjudicate.py:
LLM_API_URL, LLM_API_KEY, LLM_MODEL, and optionally LLM_WIRE.

Ends in one line beginning OSM ADDRESS LLM DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_addr_llm.py
"""

import csv
import json
import math
import os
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

HERE = os.path.dirname(os.path.abspath(__file__))
FINAL = os.path.join(HERE, "osm_exchange_addr_final.sql")
LIMITS = os.path.join(HERE, "carrier_node_limits.sql")
OUT = os.environ.get("ADDR_LLM_CSV", "/home/boris/geo/osm_exchange_addr_llm.csv")
BASE = os.environ.get("NOMINATIM_URL", "https://nominatim.openstreetmap.org")
PAUSE = float(os.environ.get("NOMINATIM_PAUSE", "1.1"))
RETRY_SLEEP = float(os.environ.get("NOMINATIM_RETRY_SLEEP", "10"))
LLM_RETRY_SLEEP = float(os.environ.get("LLM_RETRY_SLEEP", "60"))
AGENT = "TruGeo-carrier-nodes/1.0 (headend and central office address lookup)"
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
NL = chr(10)
COLS_V1 = ["osm_id", "llm_status", "llm_address", "llm_reason", "geocode_status",
           "geo_lat", "geo_lon", "km_from_building", "accepted", "model",
           "fetched_at"]
# limit_km is the limit an answer was judged against. An answer rejected for
# distance is asked again once when the limit is raised above it, and not
# again after that. A file in the first layout was judged at 0.867 km.
COLS = COLS_V1 + ["limit_km"]
V1_LIMIT = "0.867"

PROMPT = """You are finding the street addresses of telephone exchange, central office and cable headend buildings in the United States.

Each numbered line below is one building: the carrier, the name of the building in OpenStreetMap, its latitude and longitude, and the road OpenStreetMap places it on or near.

For each building give the street address of THAT building: house number, street, city, state and ZIP code.

If you do not know the address of a specific building, answer UNKNOWN for it. Do not give the address of a different building, and do not invent a house number. Do not guess. Judge each building on its own line only.

Reply with exactly one line per building, in one of these two forms, and nothing else:

NUMBER|ADDRESS|house number and street, city, state ZIP|short reason
NUMBER|UNKNOWN|short reason

Buildings:
"""

# The table holds nothing of its own: it is rebuilt from the CSV on every run,
# so a change of limit can never meet a CHECK written for the old one.
DDL = """
DROP TABLE IF EXISTS osm_exchange_addr_llm_tbl;
CREATE TABLE osm_exchange_addr_llm_tbl (
    osm_id           text PRIMARY KEY,
    llm_status       text NOT NULL,
    llm_address      text,
    llm_reason       text,
    geocode_status   text,
    geo_lat          double precision,
    geo_lon          double precision,
    km_from_building double precision,
    accepted         boolean NOT NULL,
    model            text,
    fetched_at       timestamptz NOT NULL,
    limit_km         numeric NOT NULL,
    CHECK (llm_status IN ('address', 'unknown', 'unparsable', 'error')),
    CHECK (NOT accepted OR (llm_status = 'address' AND geocode_status = 'found'
                            AND km_from_building <= building_max_km())));
COMMENT ON TABLE osm_exchange_addr_llm_tbl IS
'LLM answers for the attributed exchange buildings with no street address from OSM tags or Nominatim. accepted only when Nominatim places the answer within building_max_km() of the building. limit_km is the limit the answer was judged against. Built by osm_exchange_addr_llm.py from /home/boris/geo/osm_exchange_addr_llm.csv.';
"""

TODO_SQL = """
SELECT a.osm_id, min(s.lat), min(s.lon),
       coalesce(nullif(min(btrim(coalesce(s.name, ''))), ''), 'none') AS name,
       string_agg(DISTINCT c.brand_name, '; ' ORDER BY c.brand_name) AS brands,
       coalesce(nullif(btrim(concat_ws(', ', nullif(min(f.road), ''),
                nullif(min(f.locality), ''), nullif(min(f.state), ''),
                nullif(min(f.postcode), ''))), ''), 'nothing') AS near
FROM osm_exchange_addr_tbl a
JOIN osm_exchange_stage_tbl s ON s.osm_id = a.osm_id
JOIN osm_building_attr_tbl c ON c.osm_id = a.osm_id
LEFT JOIN osm_exchange_addr_fill_tbl f ON f.osm_id = a.osm_id
WHERE NOT ((coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '')
           OR coalesce(a.full_addr, '') <> '')
  AND NOT coalesce(f.status = 'ok' AND coalesce(f.house_number, '') <> ''
                   AND coalesce(f.road, '') <> ''
                   AND (f.same_feature OR f.km_from_building <= building_max_km()), false)
  AND s.lat IS NOT NULL AND s.lon IS NOT NULL
GROUP BY a.osm_id
ORDER BY a.osm_id
"""


def not_done(reason, remedy=None):
    print("OSM ADDRESS LLM NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def psql(args, what):
    try:
        p = subprocess.run(PSQL + args, capture_output=True, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH",
                 "run this from the same shell where psql works")
    if p.returncode != 0:
        tail = [ln for ln in (p.stderr or "").splitlines() if ln.strip()][-6:]
        print("  psql said:")
        for ln in tail:
            print("    " + ln)
        not_done(what + " failed, see the lines above",
                 "fix what they name and rerun; answers already fetched are kept in " + OUT)
    return p.stdout


def km(lat1, lon1, lat2, lon2):
    d = ((lon2 - lon1 + 540) % 360) - 180
    return 6371 * math.sqrt(math.radians(lat2 - lat1) ** 2 +
                            (math.radians(d) * math.cos(math.radians(lat1))) ** 2)


def parse(text, count):
    """Answers by building number, 1 to count. A number the model did not
    answer, answered twice or answered unparsably is absent, and the caller
    records it as an error. Nothing is inferred from a malformed line."""
    seen = {}
    dup = set()
    for ln in (text or "").splitlines():
        parts = [p.strip() for p in ln.strip().split("|")]
        if len(parts) < 2 or not parts[0].isdigit():
            continue
        n = int(parts[0])
        if not 1 <= n <= count:
            continue
        kind = parts[1].upper()
        if kind == "UNKNOWN":
            ans = ("unknown", "", llm.one_line(" ".join(parts[2:]))[:200])
        elif kind == "ADDRESS" and len(parts) >= 3 and parts[2]:
            ans = ("address", llm.one_line(parts[2])[:300],
                   llm.one_line(" ".join(parts[3:]))[:200])
        else:
            continue
        if n in seen:
            dup.add(n)
        seen[n] = ans
    for n in dup:
        del seen[n]
    return seen


def ask_all(caller, url, key, model, prompt):
    """The one request, retried on a rate limit or an overloaded server,
    waiting as the server asks when it says. Returns the reply text, or
    None and the reason."""
    last = ""
    for attempt in range(1, 5):
        try:
            return caller(url, key, model, prompt, 300), ""
        except urllib.error.HTTPError as e:
            last = "HTTP %d" % e.code
            if e.code not in (429, 500, 502, 503, 504):
                return None, last
            wait = LLM_RETRY_SLEEP * attempt
            try:
                wait = max(wait, float(e.headers.get("Retry-After", "0")))
            except (TypeError, ValueError):
                pass
        except Exception as e:
            last = llm.one_line(type(e).__name__ + ": " + str(e))[:200]
            wait = LLM_RETRY_SLEEP * attempt
        if attempt < 4:
            print("  the LLM request failed, %s; waiting %.0f s and asking again"
                  % (last, wait), flush=True)
            time.sleep(wait)
    return None, last


def geocode(address):
    q = urllib.parse.urlencode({"format": "jsonv2", "q": address, "limit": "1",
                                "countrycodes": "us"})
    req = urllib.request.Request(BASE.rstrip("/") + "/search?" + q,
                                 headers={"User-Agent": AGENT})
    last = ""
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                ans = json.loads(r.read().decode("utf-8"))
            if not ans:
                return "not found", None, None, ""
            return "found", float(ans[0]["lat"]), float(ans[0]["lon"]), ""
        except urllib.error.HTTPError as e:
            last = "HTTP %d" % e.code
            if e.code in (429, 500, 502, 503, 504):
                time.sleep(RETRY_SLEEP * (attempt + 1))
                continue
            return "error", None, None, last
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            last = "network: " + str(getattr(e, "reason", e))
            time.sleep(RETRY_SLEEP * (attempt + 1))
        except (ValueError, KeyError, IndexError, TypeError):
            return "error", None, None, "the answer was not usable JSON"
    return "error", None, None, last


def upgrade_v1():
    """Convert a CSV written by the first layout, keeping the original."""
    with open(OUT, newline="", encoding="utf-8") as fh:
        rows = list(csv.reader(fh))
    if not rows or rows[0] != COLS_V1:
        return
    backup = OUT + ".v1.bak"
    if os.path.exists(backup):
        not_done(OUT + " is in the first layout and " + backup + " already "
                 "exists, so converting would overwrite a backup",
                 "move " + backup + " aside and rerun; nothing was changed")
    shutil.copy2(OUT, backup)
    tmp = OUT + ".tmp"
    with open(tmp, "w", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh, lineterminator=NL)
        w.writerow(COLS)
        for row in rows[1:]:
            if len(row) == len(COLS_V1):
                w.writerow(row + [V1_LIMIT])
    os.replace(tmp, OUT)
    print("converted %s to the layout that records the limit; the original "
          "is kept as %s" % (OUT, backup), flush=True)


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    url = os.environ.get("LLM_API_URL", "").strip()
    key = os.environ.get("LLM_API_KEY", "").strip()
    model = os.environ.get("LLM_MODEL", "").strip()
    missing = [n for n, v in (("LLM_API_URL", url), ("LLM_API_KEY", key),
                              ("LLM_MODEL", model)) if not v]
    if missing:
        not_done("these environment variables are not set: " + ", ".join(missing),
                 "set them as for llm_adjudicate.py; nothing was called")
    wire = os.environ.get("LLM_WIRE", "").strip().lower() or llm.infer_wire(url)
    if wire not in llm.WIRES:
        not_done("LLM_WIRE must be one of " + ", ".join(sorted(llm.WIRES))
                 + ", not " + repr(wire))
    caller = llm.WIRES[wire]

    psql(["-f", LIMITS], "defining the distance limits, carrier_node_limits.sql")
    limit_text = psql(["-At", "-c", "SELECT building_max_km()"],
                      "reading the distance limit").strip()
    try:
        limit = float(limit_text)
    except ValueError:
        not_done("building_max_km() returned " + repr(limit_text),
                 "report this line")

    absent = psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('osm_exchange_addr_tbl'), "
        "('osm_exchange_addr_fill_tbl'), ('osm_carrier_tbl'), "
        "('osm_exchange_stage_tbl')) AS v(n) WHERE to_regclass(v.n) IS NULL"],
        "checking the tables").strip()
    if absent:
        not_done("these are missing: " + absent,
                 "run osm_exchange_addr.py and osm_exchange_addr_fill.py first")

    psql(["-f", os.path.join(HERE, "osm_building_attr.sql")],
         "listing every attributed building, osm_building_attr.sql")
    todo = []
    for row in csv.reader(psql(["-t", "--csv", "-c", TODO_SQL],
                               "listing the buildings").splitlines()):
        if row:
            todo.append((row[0], float(row[1]), float(row[2]), row[3], row[4], row[5]))

    if os.path.exists(OUT):
        upgrade_v1()
    done = {}
    accepted_now = 0
    reask = 0
    if os.path.exists(OUT):
        with open(OUT, newline="", encoding="utf-8") as fh:
            rd = csv.reader(fh)
            if next(rd, None) != COLS:
                not_done(OUT + " exists but has a different header, so it was "
                         "not written by this script",
                         "move it aside and rerun; nothing was changed")
            for row in rd:
                if not (len(row) == len(COLS) and row[1] in ("address", "unknown")
                        and row[4] in ("found", "not found", "")):
                    continue
                if row[1] == "address" and row[4] == "found":
                    dist = float(row[7])
                    if dist > limit and float(row[11]) < limit:
                        # Rejected for distance under a lower limit and still
                        # beyond this one: ask once more under this limit.
                        done.pop(row[0], None)
                        continue
                    row[8] = "t" if dist <= limit else "f"
                done[row[0]] = row
    todo_ids = {t[0] for t in todo}
    for k, row in done.items():
        if k in todo_ids and row[8] == "t" and float(row[11]) < limit:
            accepted_now += 1
    left = [t for t in todo if t[0] not in done]
    if accepted_now:
        print("%d answers rejected under an earlier, lower limit are within %s km "
              "and are accepted without asking again" % (accepted_now, limit_text),
              flush=True)
    print("wire %s, model %s. %d buildings need an address, %d already settled "
          "in %s, %d to ask" % (wire, model, len(todo), len(todo) - len(left),
                                OUT, len(left)), flush=True)

    rows = {k: v for k, v in done.items() if k in {t[0] for t in todo}}
    errors = 0
    new_file = not os.path.exists(OUT)
    with open(OUT, "a", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh, lineterminator=NL)
        if new_file:
            w.writerow(COLS)
        answers = {}
        failure = ""
        if left:
            lines = [PROMPT]
            for n, (osm_id, lat, lon, name, brands, near) in enumerate(left, 1):
                lines.append("%d. Carrier: %s. Name: %s. Latitude %.7f, longitude "
                             "%.7f. On or near: %s." % (n, brands, name, lat, lon, near))
            print("asking about all %d buildings in one request" % len(left),
                  flush=True)
            reply, failure = ask_all(caller, url, key, model, NL.join(lines))
            if reply is not None:
                answers = parse(reply, len(left))
                print("the reply answered %d of %d buildings"
                      % (len(answers), len(left)), flush=True)
        for n, (osm_id, lat, lon, name, brands, near) in enumerate(left, 1):
            stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
            if n in answers:
                status, address, reason = answers[n]
            elif failure:
                status, address, reason = "error", "", failure
            else:
                status, address, reason = ("error", "",
                                           "the reply did not answer this building")
            gstat, glat, glon, dist, ok = "", "", "", "", "f"
            if status == "address":
                t0 = time.time()
                gstat, la, lo, gerr = geocode(address)
                if gstat == "found":
                    glat, glon = la, lo
                    dist = round(km(lat, lon, la, lo), 4)
                    ok = "t" if dist <= limit else "f"
                elif gstat == "error":
                    reason = (reason + "; geocode " + gerr).strip("; ")
                wait = PAUSE - (time.time() - t0)
                if wait > 0:
                    time.sleep(wait)
            if status == "error" or gstat == "error":
                errors += 1
            row = [osm_id, status, address, reason, gstat, glat, glon, dist,
                   ok, model, stamp, limit_text]
            w.writerow(row)
            fh.flush()
            rows[osm_id] = row
            if n % 25 == 0 or n == len(left):
                print("%d of %d checked against Nominatim" % (n, len(left)),
                      flush=True)
        if failure:
            print("  the LLM request failed: " + failure, flush=True)

    psql(["-c", DDL], "creating osm_exchange_addr_llm_tbl")
    tmp = tempfile.mkdtemp(prefix="addr_llm_")
    try:
        path = os.path.join(tmp, "llm.csv")
        with open(path, "w", newline="", encoding="utf-8") as fh:
            csv.writer(fh, lineterminator=NL).writerows(rows.values())
        psql(["-1", "-c", "TRUNCATE osm_exchange_addr_llm_tbl",
              "-c", "\\copy osm_exchange_addr_llm_tbl (" + ", ".join(COLS)
                    + ") FROM '" + path + "' WITH (FORMAT csv, NULL '')"],
             "loading the answers")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.stdout.write(psql(["-P", "pager=off", "-f", FINAL],
                          "the final address build, osm_exchange_addr_final.sql"))
    if errors:
        not_done("%d of %d buildings failed, recorded as errors in the report "
                 "above; the other answers are saved" % (errors, len(left)),
                 "rerun the same command, which asks only for those")
    print("OSM ADDRESS LLM DONE: %d buildings in osm_exchange_addr_llm_tbl, "
          "and osm_building_addr_tbl rebuilt" % len(rows))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "answers already fetched are kept in " + OUT
                 + "; rerun the same command to resume")

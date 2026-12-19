"""Street addresses for the exchange buildings OSM gives no address tag,
from OSM's own reverse geocoder, Nominatim.

WHY. osm_exchange_addr.py found 1,336 of the 1,732 carrier attributed
exchange buildings with a full street address in their own tags, and 396
without. boris: addresses come from OSM first, then an LLM. An address is
often recorded in OSM on the address point inside a building rather than on
the building itself, and Nominatim's reverse lookup returns the address of
the OSM object at a coordinate. This asks it once for each of the 396.

WHAT IT DOES
  1. Takes the attributed buildings whose own tags give no full street
     address, with their points from osm_exchange_stage_tbl.
  2. Asks https://nominatim.openstreetmap.org/reverse for each, one request
     every 1.1 seconds, which is inside the published usage policy of at most
     one per second, identified by its User-Agent as the policy requires.
  3. Appends every answer to /home/boris/geo/osm_exchange_addr_fill.csv as it
     arrives, so a cancel or a network failure loses nothing and a rerun asks
     only for the buildings not yet answered.
  4. Loads that file into osm_exchange_addr_fill_tbl in one transaction and
     runs osm_exchange_addr_fill_report.sql.
It changes no other table.

WHAT IT RECORDS, not decides: the address Nominatim returns, the OSM object
it came from, whether that object IS the exchange building, and how far its
point is from the building's point. Whether a near but different object's
address is the building's address is for the report to show and boris to
rule on.

Ends in one line beginning OSM ADDRESS FILL DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_addr_fill.py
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

HERE = os.path.dirname(os.path.abspath(__file__))
REPORT = os.path.join(HERE, "osm_exchange_addr_fill_report.sql")
OUT = os.environ.get("ADDR_FILL_CSV", "/home/boris/geo/osm_exchange_addr_fill.csv")
BASE = os.environ.get("NOMINATIM_URL", "https://nominatim.openstreetmap.org")
PAUSE = float(os.environ.get("NOMINATIM_PAUSE", "1.1"))
RETRY_SLEEP = float(os.environ.get("NOMINATIM_RETRY_SLEEP", "10"))
AGENT = "TruGeo-carrier-nodes/1.0 (headend and central office address lookup)"
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
NL = chr(10)
COLS = ["osm_id", "status", "house_number", "road", "locality", "state",
        "postcode", "result_osm_type", "result_osm_id", "result_class",
        "result_type", "same_feature", "km_from_building", "fetched_at"]

DDL = """
CREATE TABLE IF NOT EXISTS osm_exchange_addr_fill_tbl (
    osm_id           text PRIMARY KEY,
    status           text NOT NULL,
    house_number     text,
    road             text,
    locality         text,
    state            text,
    postcode         text,
    result_osm_type  text,
    result_osm_id    bigint,
    result_class     text,
    result_type      text,
    same_feature     boolean,
    km_from_building double precision,
    fetched_at       timestamptz NOT NULL,
    CHECK (status IN ('ok', 'no result', 'error')));
COMMENT ON TABLE osm_exchange_addr_fill_tbl IS
'Nominatim reverse lookups for the attributed exchange buildings with no full street address in their own OSM tags. same_feature is true when the returned object is the exchange building itself. Built by osm_exchange_addr_fill.py from /home/boris/geo/osm_exchange_addr_fill.csv.';
"""


def not_done(reason, remedy=None):
    print("OSM ADDRESS FILL NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def psql(args, what, stdin_text=None):
    try:
        p = subprocess.run(PSQL + args, input=stdin_text, capture_output=True,
                           text=True)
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


def same_feature(osm_id, rtype, rid):
    # Ids from the osmium export: n node, w way, r relation, and a for an
    # area, which is twice the way id, or twice the relation id plus one.
    if not osm_id or rid is None:
        return False
    kind, num = osm_id[0], osm_id[1:]
    if not num.isdigit():
        return False
    num = int(num)
    if kind == "n":
        return rtype == "node" and rid == num
    if kind == "w":
        return rtype == "way" and rid == num
    if kind == "r":
        return rtype == "relation" and rid == num
    if kind == "a":
        if num % 2 == 0:
            return rtype == "way" and rid == num // 2
        return rtype == "relation" and rid == (num - 1) // 2
    return False


def ask(lat, lon):
    q = urllib.parse.urlencode({"format": "jsonv2", "lat": "%.7f" % lat,
                                "lon": "%.7f" % lon, "zoom": "18",
                                "addressdetails": "1"})
    req = urllib.request.Request(BASE.rstrip("/") + "/reverse?" + q,
                                 headers={"User-Agent": AGENT})
    last = ""
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.loads(r.read().decode("utf-8")), ""
        except urllib.error.HTTPError as e:
            last = "HTTP %d" % e.code
            if e.code in (429, 500, 502, 503, 504):
                time.sleep(RETRY_SLEEP * (attempt + 1))
                continue
            return None, last
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            last = "network: " + str(getattr(e, "reason", e))
            time.sleep(RETRY_SLEEP * (attempt + 1))
        except ValueError:
            return None, "the answer was not JSON"
    return None, last


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    missing = psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('osm_exchange_addr_tbl'), "
        "('osm_carrier_tbl'), ('osm_exchange_stage_tbl')) AS v(n) "
        "WHERE to_regclass(v.n) IS NULL"], "checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run osm_exchange_addr.py first")

    psql(["-f", os.path.join(HERE, "osm_building_attr.sql")],
         "listing every attributed building, osm_building_attr.sql")
    out = psql(["-At", "-F", ",", "-c",
        "SELECT a.osm_id, min(s.lat), min(s.lon) FROM osm_exchange_addr_tbl a "
        "JOIN osm_exchange_stage_tbl s ON s.osm_id = a.osm_id "
        "WHERE EXISTS (SELECT 1 FROM osm_building_attr_tbl c WHERE c.osm_id = a.osm_id) "
        "AND NOT ((coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '') "
        "OR coalesce(a.full_addr, '') <> '') "
        "AND s.lat IS NOT NULL AND s.lon IS NOT NULL "
        "GROUP BY a.osm_id ORDER BY a.osm_id"], "listing the buildings")
    todo = []
    for ln in out.splitlines():
        if ln.strip():
            i, la, lo = ln.split(",")
            todo.append((i, float(la), float(lo)))

    done = {}
    if os.path.exists(OUT):
        with open(OUT, newline="", encoding="utf-8") as fh:
            rd = csv.reader(fh)
            header = next(rd, None)
            if header != COLS:
                not_done(OUT + " exists but has a different header, so it was "
                         "not written by this script",
                         "move it aside and rerun; nothing was changed")
            for row in rd:
                if len(row) == len(COLS) and row[1] in ("ok", "no result"):
                    done[row[0]] = row
    left = [t for t in todo if t[0] not in done]
    print("%d buildings need an address, %d already answered in %s, %d to ask. "
          "About %.0f min at one request every %.1f s"
          % (len(todo), len(todo) - len(left), OUT, len(left),
             len(left) * PAUSE / 60.0, PAUSE), flush=True)

    rows = dict(done)
    new_file = not os.path.exists(OUT)
    errors = 0
    with open(OUT, "a", newline="", encoding="utf-8") as fh:
        w = csv.writer(fh, lineterminator=NL)
        if new_file:
            w.writerow(COLS)
        for n, (osm_id, lat, lon) in enumerate(left, 1):
            t0 = time.time()
            ans, err = ask(lat, lon)
            stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
            if ans is None:
                row = [osm_id, "error", "", "", "", "", "", "", "", "", "",
                       "", "", stamp]
                errors += 1
                print("  %s: %s" % (osm_id, err), flush=True)
                if err.startswith("network") and errors >= 3 and n == errors:
                    w.writerow(row)
                    fh.flush()
                    not_done("the first three requests all failed on the "
                             "network, last: " + err,
                             "check the connection and rerun; it resumes")
            elif "error" in ans or "address" not in ans:
                row = [osm_id, "no result", "", "", "", "", "", "", "", "",
                       "", "", "", stamp]
            else:
                a = ans.get("address") or {}
                rtype = ans.get("osm_type") or ""
                try:
                    rid = int(ans.get("osm_id"))
                except (TypeError, ValueError):
                    rid = None
                try:
                    dist = round(km(lat, lon, float(ans["lat"]), float(ans["lon"])), 4)
                except (KeyError, TypeError, ValueError):
                    dist = ""
                loc = (a.get("city") or a.get("town") or a.get("village")
                       or a.get("hamlet") or a.get("suburb") or "")
                row = [osm_id, "ok", a.get("house_number", ""), a.get("road", ""),
                       loc, a.get("state", ""), a.get("postcode", ""), rtype,
                       "" if rid is None else rid, ans.get("category", ""),
                       ans.get("type", ""),
                       "t" if same_feature(osm_id, rtype, rid) else "f",
                       dist, stamp]
            w.writerow(row)
            fh.flush()
            rows[osm_id] = row
            if n % 25 == 0 or n == len(left):
                print("%d of %d asked" % (n, len(left)), flush=True)
            wait = PAUSE - (time.time() - t0)
            if wait > 0 and n < len(left):
                time.sleep(wait)

    psql(["-c", DDL], "creating osm_exchange_addr_fill_tbl")
    tmp = tempfile.mkdtemp(prefix="addr_fill_")
    try:
        path = os.path.join(tmp, "fill.csv")
        with open(path, "w", newline="", encoding="utf-8") as fh:
            csv.writer(fh, lineterminator=NL).writerows(rows.values())
        psql(["-1",
              "-c", "TRUNCATE osm_exchange_addr_fill_tbl",
              "-c", "\\copy osm_exchange_addr_fill_tbl (" + ", ".join(COLS)
                    + ") FROM '" + path + "' WITH (FORMAT csv, NULL '')"],
             "loading the answers")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.stdout.write(psql(["-P", "pager=off", "-f", REPORT],
                          "the report, osm_exchange_addr_fill_report.sql"))
    if errors:
        not_done("%d of %d requests failed, recorded as errors in the report "
                 "above; the other answers are saved" % (errors, len(left)),
                 "rerun the same command, which asks only for those")
    print("OSM ADDRESS FILL DONE: %d buildings in osm_exchange_addr_fill_tbl; "
          "no other table changed" % len(rows))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "answers already fetched are kept in " + OUT
                 + "; rerun the same command to resume")

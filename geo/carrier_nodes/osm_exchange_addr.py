"""Street addresses of the OSM telecom=exchange buildings, from OSM itself.

WHY, boris: devices are to be congregated to carrier headends and central
offices by the ADDRESS of the building, and the address should be available
in OSM. osm_exchange_csv.py, which I wrote, kept only operator, name, ref,
telecom and building, and dropped every addr tag, so no address ever reached
the database. This reads the same extract again and keeps the addr tags.

WHAT IT DOES
  1. Reads /home/boris/geo/osm_exchange.geojsonseq, the extract the exchange
     layer was built from, and takes every addr tag of every feature.
  2. Loads them into osm_exchange_addr_tbl, one row per feature, replaced in
     one transaction.
  3. Runs osm_exchange_addr_report.sql: how many of the buildings attributed
     to a carrier have a street address, by carrier.
It changes no other table. The exchange layer, the sites and every step
after them are untouched.

WHAT IT DOES NOT DO: find an address for a building OSM gives none. That is
the next step, from the OSM address points around the building and then an
LLM, and is built once these counts show how many are missing.

Ends in one line beginning OSM ADDRESSES DONE or OSM ADDRESSES NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_addr.py
"""

import csv
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPORT = os.path.join(HERE, "osm_exchange_addr_report.sql")
SRC = os.environ.get("OSM_EXCHANGE_SRC", "/home/boris/geo/osm_exchange.geojsonseq")
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
RS = chr(30)
NL = chr(10)

FIELDS = ["housenumber", "street", "unit", "city", "state", "postcode",
          "full", "place"]

DDL = """
CREATE TABLE IF NOT EXISTS osm_exchange_addr_tbl (
    osm_id      text PRIMARY KEY,
    housenumber text,
    street      text,
    unit        text,
    city        text,
    state       text,
    postcode    text,
    full_addr   text,
    place       text,
    addr_tags   integer NOT NULL);
COMMENT ON TABLE osm_exchange_addr_tbl IS
'The addr tags OSM records on each telecom=exchange feature, from /home/boris/geo/osm_exchange.geojsonseq. addr_tags is how many addr keys the feature has. Built by osm_exchange_addr.py.';
"""


def not_done(reason, remedy=None):
    print("OSM ADDRESSES NOT DONE: " + reason)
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
                 "fix what they name and rerun; nothing was replaced")
    return p.stdout


def clean(v):
    if v is None:
        return ""
    return " ".join(str(v).split())


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    if not os.path.isfile(SRC):
        not_done("the OSM extract " + SRC + " does not exist",
                 "it is the file osm_exchange_csv.py reads; tell me where it is")

    missing = psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('osm_exchange_stage_tbl'), "
        "('osm_carrier_tbl')) AS v(n) WHERE to_regclass(v.n) IS NULL"],
        "checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run osm_exchange_ingest.sql and osm_fill_holes.sql first")

    rows = {}
    features = 0
    unparsable = 0
    no_id = 0
    with open(SRC, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip().lstrip(RS)
            if not line:
                continue
            try:
                feat = json.loads(line)
            except ValueError:
                unparsable += 1
                continue
            features += 1
            props = feat.get("properties") or {}
            # The same id rule as osm_exchange_csv.py, so the rows join.
            osm_id = feat.get("id") or props.get("id") or ""
            if not osm_id:
                no_id += 1
                continue
            addr = {k[5:]: clean(v) for k, v in props.items()
                    if isinstance(k, str) and k.startswith("addr:")}
            rows[str(osm_id)] = [str(osm_id)] + [addr.get(f, "") for f in FIELDS] \
                + [len(addr)]
    if not rows:
        not_done("read %d features from %s and found no feature ids"
                 % (features, SRC), "report this line")
    print("read %d features, %d with an id, %d unparsable lines"
          % (features, len(rows), unparsable), flush=True)

    psql(["-c", DDL], "creating osm_exchange_addr_tbl")
    tmp = tempfile.mkdtemp(prefix="osm_addr_")
    try:
        path = os.path.join(tmp, "addr.csv")
        with open(path, "w", newline="", encoding="utf-8") as fh:
            csv.writer(fh, lineterminator=NL).writerows(rows.values())
        psql(["-1",
              "-c", "TRUNCATE osm_exchange_addr_tbl",
              "-c", "\\copy osm_exchange_addr_tbl (osm_id, housenumber, street, "
                    "unit, city, state, postcode, full_addr, place, addr_tags) "
                    "FROM '" + path + "' WITH (FORMAT csv)"],
             "loading the addresses")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    psql(["-c", "ANALYZE osm_exchange_addr_tbl"], "analysing the addresses")

    sys.stdout.write(psql(["-P", "pager=off", "-f", REPORT],
                          "the report, osm_exchange_addr_report.sql"))
    print("OSM ADDRESSES DONE: %d features in osm_exchange_addr_tbl; no "
          "other table changed" % len(rows))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

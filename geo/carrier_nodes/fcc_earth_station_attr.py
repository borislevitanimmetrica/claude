"""Cable headends and carrier video sites from the FCC list of incumbent
C-band earth stations, as buildings of the carriers that file around them.

WHY. boris 2026-12-02: OSM must not be the sole source for headend, CO or
wire closet locations; 2026-12-04: start sources beyond OSM and ITDK. A
cable headend receives its video by satellite, and in 2018 every operator
registered its C-band receive dishes with the FCC to be protected and paid
in the 3.7 GHz transition. The Space Bureau publishes the result: the
"Updated Incumbent C-Band Earth Station List", DA 25-960, November 14,
2025, docs.fcc.gov/public/attachments/DA-25-960A2_Rcd.pdf, with the
licensee, the site address and GPS coordinates of every antenna. Comcast,
Mediacom, Cable One, Altice, Cox, Astound and others are among the
licensees. Parsed by fcc_cband_parse.py into
fcc_cband_earth_stations_2025_11_14.csv; the row count, 10,337, agrees
between the alphabetical and the by-state halves of the list.

THE RULE, one site per licensee and coordinate rounded to 4 decimals:
  1. Fixed earth stations only (class FES); temporary ones (TFE) move.
  2. A licensee whose name says it is not a carrier is left out: radio,
     broadcasting, educational, university, college, school, church,
     ministries, bible, foundation, public, commission. County and state
     are not in the list: Jefferson County Cable and Madison County Cable
     are cable operators.
  3. The carriers filing wireline service, 10, 40 or 50, in the site's H3
     resolution 8 cell or the six around it, from carrier_hex_tbl.
  4. The licensee name is matched against those carriers' names, as
     osm_exchange_operator.py matches an LLM's names: a shared distinctive
     word or an equal compact name. Carrier names are the BDC brands and,
     where ipapi_asn_tbl exists, the AS operator names of the ASNs mapped
     to them, which is how Comcast Cable Communications reaches Xfinity.
  5. Each matched carrier gets the site for every technology it files
     there. Unmatched sites are reported with the filers around them.
The coordinate is the registered antenna position, at the headend itself;
no street address is attached because the list joins site id, antenna id,
street, city and county into one field that does not split reliably.

WHAT IT WRITES, both derived: fcc_earth_station_site_tbl, one row per site;
fcc_earth_station_attr_tbl, one row per site, carrier and technology.
carrier_node_inputs.sql adds the attributed sites to the merge buildings
as attribution 'fcc earth station'.

Ends in one line beginning EARTH STATIONS DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/fcc_earth_station_attr.py
"""

import collections
import csv
import os
import re
import shutil
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach
import osm_exchange_operator as op

HERE = os.path.dirname(os.path.abspath(__file__))
CSV = os.environ.get("FCC_EARTH_STATION_CSV", os.path.join(HERE, "fcc_cband_earth_stations_2025_11_14.csv"))
NL = chr(10)
OWN = "Built by fcc_earth_station_attr.py."
NOT_CARRIER = re.compile(r"(?i)\b(radio|broadcasting|broadcasters?|educational|education|university|college|"
                         r"school|church|ministries|ministry|bible|foundation|public|commission)\b")
COLS = ["applicant", "callsign", "file_number", "filing_state", "station_class", "site_text",
        "state", "zip", "lat", "lon"]

DDL = """
DROP TABLE IF EXISTS fcc_earth_station_attr_tbl;
DROP TABLE IF EXISTS fcc_earth_station_site_tbl;
CREATE TABLE fcc_earth_station_site_tbl (
    site_id    text PRIMARY KEY,
    applicant  text NOT NULL,
    callsigns  text NOT NULL,
    antennas   integer NOT NULL,
    lat        double precision NOT NULL,
    lon        double precision NOT NULL,
    state      text,
    zip        text,
    site_text  text,
    outcome    text NOT NULL,
    filers_around text);
CREATE TABLE fcc_earth_station_attr_tbl (
    site_id     text NOT NULL REFERENCES fcc_earth_station_site_tbl (site_id),
    provider_id integer NOT NULL,
    technology  smallint NOT NULL,
    ring        smallint NOT NULL,
    evidence    text NOT NULL,
    PRIMARY KEY (site_id, provider_id, technology),
    CHECK (technology IN (10, 40, 50)),
    CHECK (ring IN (0, 1)));
"""

COMMENTS = """
COMMENT ON TABLE fcc_earth_station_site_tbl IS 'One row per site of the FCC incumbent C-band earth station list of 2025-11-14 (DA 25-960): fixed stations, licensee and coordinate to 4 decimals, with the outcome of matching the licensee to a carrier filing around it. Built by fcc_earth_station_attr.py.';
COMMENT ON TABLE fcc_earth_station_attr_tbl IS 'Earth station sites attributed to a carrier whose name the licensee matches and that files wireline service in the site H3 cell, ring 0, else the six around it, ring 1; one row per technology filed there. Built by fcc_earth_station_attr.py.';
"""


def not_done(reason, remedy=None):
    print("EARTH STATIONS NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done


def rows_of(sql, what):
    return [r for r in csv.reader(reach.psql(["-At", "--csv", "-c", sql], what=what).splitlines()) if r]


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    h3, _ = reach.h3_ready()
    missing = reach.psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('carrier_hex_tbl'), ('bdc_carrier_tbl'), ('brand_tech_tbl')) "
        "AS v(n) WHERE to_regclass(v.n) IS NULL"], what="checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing, "run h3_coverage_build.sql and the BDC load first")
    clash = reach.psql(["-At", "-c",
        "SELECT string_agg(c.relname, ', ') FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace "
        "AND n.nspname = current_schema() WHERE c.relname IN ('fcc_earth_station_site_tbl', "
        "'fcc_earth_station_attr_tbl') AND coalesce(obj_description(c.oid, 'pg_class'), '') "
        "NOT LIKE '%" + OWN + "%'"], what="checking the output tables").strip()
    if clash:
        not_done("these tables exist and were not built by this program: " + clash + ". NOTHING WAS DROPPED",
                 "tell me what they are before anything replaces them")
    if not os.path.exists(CSV):
        not_done(CSV + " is missing", "git pull the repository; the file is committed there")
    with open(CSV, newline="", encoding="utf-8") as fh:
        rd = csv.reader(fh)
        if next(rd, None) != COLS:
            not_done(CSV + " does not start with the header " + ",".join(COLS), "nothing was changed")
        raw = [dict(zip(COLS, r)) for r in rd if len(r) == len(COLS)]

    sites, skipped = {}, collections.Counter()
    for r in raw:
        if r["station_class"] != "FES":
            skipped["temporary station, TFE"] += 1
            continue
        if NOT_CARRIER.search(r["applicant"]):
            skipped["licensee is not a carrier by its name"] += 1
            continue
        la, lo = round(float(r["lat"]), 4), round(float(r["lon"]), 4)
        key = (r["applicant"], la, lo)
        s = sites.setdefault(key, {"callsigns": set(), "antennas": 0, "lat": la, "lon": lo, "state": r["state"],
                                   "zip": r["zip"], "site_text": r["site_text"]})
        s["callsigns"].add(r["callsign"])
        s["antennas"] += 1
    for k, s in sites.items():
        s["site_id"] = "es:%s@%.4f,%.4f" % (min(s["callsigns"]), s["lat"], s["lon"])
    # Two licensees can list one callsign at one point, when the antennas of
    # a callsign are being assigned to a new holder. Boris's run of
    # 2026-12-04 stopped on a duplicate site id, which a parser fault caused
    # (page numbers glued to names), but the case is real, so each licensee
    # after the first, in name order, gets /2, /3 on its id.
    by_id = collections.defaultdict(list)
    for k, s in sites.items():
        by_id[s["site_id"]].append(k)
    for sid, keys in by_id.items():
        for n, k in enumerate(sorted(keys)[1:], 2):
            sites[k]["site_id"] = "%s/%d" % (sid, n)
    print("%d antenna rows, %d sites of licensees that may be carriers; left out: %s"
          % (len(raw), len(sites), ", ".join("%s %d" % kv for kv in sorted(skipped.items()))), flush=True)

    cells = {}
    for k, s in sites.items():
        c = h3.latlng_to_cell(s["lat"], s["lon"], 8)
        cells[(s["site_id"], c)] = 0
        for nb in h3.grid_ring(c, 1):
            cells.setdefault((s["site_id"], nb), 1)
    tmp = tempfile.mkdtemp(prefix="earth_")
    try:
        path = os.path.join(tmp, "cells.csv")
        with open(path, "w", newline="") as fh:
            csv.writer(fh, lineterminator=NL).writerows([sid, c, ring] for (sid, c), ring in cells.items())
        filed = reach.psql(["-At", "--csv",
            "-c", "CREATE TEMP TABLE es_cell_tmp (site_id text, h3_res8_id text, ring smallint)",
            "-c", "\\copy es_cell_tmp FROM '" + path + "' WITH (FORMAT csv)",
            "-c", "SELECT DISTINCT e.site_id, h.provider_id, h.technology, e.ring FROM es_cell_tmp e "
                  "JOIN carrier_hex_tbl h ON h.h3_res8_id = e.h3_res8_id AND h.technology IN (10, 40, 50)"],
            what="reading the carriers around the sites")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    around = collections.defaultdict(dict)
    for r in csv.reader(filed.splitlines()):
        if len(r) != 4:
            continue
        sid, pid, tech, ring = r[0], int(r[1]), int(r[2]), int(r[3])
        cur = around[sid].setdefault(pid, {})
        cur[tech] = min(ring, cur.get(tech, 9))

    names = collections.defaultdict(list)
    for r in rows_of(op.NAMES_SQL, "reading the carrier names"):
        names[int(r[0])].append(r[1])
    has_asn = reach.psql(["-At", "-c", "SELECT to_regclass('ipapi_asn_tbl') IS NOT NULL AND "
                          "to_regclass('asn_bdc_brand_map_tbl') IS NOT NULL"], what="checking ipapi_asn_tbl").strip()
    if has_asn == "t":
        for r in rows_of("SELECT DISTINCT m.bdc_provider_id, a.as_operator FROM asn_bdc_brand_map_tbl m "
                         "JOIN ipapi_asn_tbl a ON a.asn = m.asn WHERE m.decision = 'brand' "
                         "AND m.bdc_provider_id IS NOT NULL AND coalesce(btrim(a.as_operator), '') <> ''",
                         "reading the AS operator names"):
            names[int(r[0])].append(r[1])
    else:
        print("NOTE: ipapi_asn_tbl is absent, so carriers are matched by their BDC brands only", flush=True)

    site_rows, attr_rows = [], []
    for (applicant, _, _), s in sorted(sites.items(), key=lambda kv: kv[1]["site_id"]):
        cand = around.get(s["site_id"], {})
        m = op.matches(applicant, cand, names)
        shown = "; ".join("/".join(names.get(p, ["provider %d" % p])[:2]) for p in sorted(cand))[:400]
        if m:
            outcome = "a. attributed"
            for pid in sorted(m):
                for tech, ring in sorted(cand[pid].items()):
                    attr_rows.append([s["site_id"], pid, tech, ring, ("licensee " + applicant)[:300]])
        elif cand:
            outcome = "b. no filer around it shares the licensee name"
        else:
            outcome = "c. no carrier files wireline around it"
        site_rows.append([s["site_id"], applicant, " ".join(sorted(s["callsigns"])), s["antennas"],
                          s["lat"], s["lon"], s["state"], s["zip"], s["site_text"][:300], outcome, shown])

    tmp = tempfile.mkdtemp(prefix="earth_")
    try:
        ps, pa = os.path.join(tmp, "s.csv"), os.path.join(tmp, "a.csv")
        with open(ps, "w", newline="") as fh:
            csv.writer(fh, lineterminator=NL).writerows(site_rows)
        with open(pa, "w", newline="") as fh:
            csv.writer(fh, lineterminator=NL).writerows(attr_rows)
        reach.psql(["-1", "-c", DDL,
                    "-c", "\\copy fcc_earth_station_site_tbl FROM '" + ps + "' WITH (FORMAT csv, NULL '')",
                    "-c", "\\copy fcc_earth_station_attr_tbl FROM '" + pa + "' WITH (FORMAT csv)",
                    "-c", COMMENTS], what="saving the earth stations")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.stdout.write(reach.psql(["-P", "pager=off",
        "-c", "SELECT outcome, count(*) AS sites, count(DISTINCT applicant) AS licensees "
              "FROM fcc_earth_station_site_tbl GROUP BY 1 ORDER BY 1",
        "-c", "SELECT a.provider_id, (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = a.provider_id) "
              "AS a_brand, count(DISTINCT a.site_id) AS sites, string_agg(DISTINCT a.technology::text, ' ') AS techs, "
              "min(s.applicant) AS a_licensee FROM fcc_earth_station_attr_tbl a "
              "JOIN fcc_earth_station_site_tbl s ON s.site_id = a.site_id GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 30",
        "-c", "SELECT applicant, count(*) AS sites, min(filers_around) AS filers_around_one "
              "FROM fcc_earth_station_site_tbl WHERE outcome LIKE 'b.%' "
              "AND applicant ~* '(cable|telephone|telecom|communications|broadband|fiber|fibre|cablevision|tv)' "
              "GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 30"],
        what="reporting the earth stations"))
    print("EARTH STATIONS DONE: %d sites, %d attributed to %d site and carrier pairs"
          % (len(site_rows), sum(1 for r in site_rows if r[9].startswith("a.")),
             len({(r[0], r[1]) for r in attr_rows})))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

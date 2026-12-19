"""Step 5 option C: what the any node choice would do to the pairs that were
never step 5 candidates. A MEASUREMENT for boris to rule on. It changes no
result: step5_site_tbl is untouched.

WHY. Step 5 only examines a pair when its second site is under twice the
nearest distance and more than one small tract further away. The any node
choice, ruled on 2026-11-30, was therefore computed only for those 116,496
candidates, and it can choose a node up to 6.61 times the nearest distance.
The other placed pairs keep their step 4 nearest node without ever being
tested for connection. This applies the same any node choice to them and
reports how many would move, so the ruling can be made on numbers.

THE RULE is the one step5_hex_area.py applies: the nearest node, by distance
from the tract centroid, that any of the tract's served hexagons connects to
through adjacent served hexagons, from the nodes step 4 could have chosen
for the pair (the same source, within 160.9344 km); the nearest node when it
connects to none.

WHAT IT WRITES. step5_hex_area_noncand_tbl only, replaced in one transaction
after every pair is computed. It always recomputes, because it is a quick
measurement and holds nothing that is not derived. Then it runs
step5_hex_area_noncand_report.sql.

Ends in one line beginning STEP 5 NONCANDIDATES DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_area_noncand.py
"""

import csv
import io
import os
import shutil
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach
import step5_hex_area as area

HERE = os.path.dirname(os.path.abspath(__file__))
REPORT = os.path.join(HERE, "step5_hex_area_noncand_report.sql")


def not_done(reason, remedy=None):
    print("STEP 5 NONCANDIDATES NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done
area.not_done = not_done

DDL = """
CREATE TABLE IF NOT EXISTS step5_hex_area_noncand_tbl (
    provider_id       integer  NOT NULL,
    technology        smallint NOT NULL,
    tract_geoid       text     NOT NULL,
    nearest_site_key  bigint   NOT NULL,
    nearest_km        double precision NOT NULL,
    nearest_connected boolean  NOT NULL,
    any_node_site_key bigint   NOT NULL,
    any_node_km       double precision NOT NULL,
    basis             text     NOT NULL,
    connected_nodes   integer  NOT NULL,
    tract_hexes       integer  NOT NULL,
    PRIMARY KEY (provider_id, technology, tract_geoid),
    CHECK (basis IN ('nearest connected node', 'nearest node, none connected')),
    CHECK ((connected_nodes = 0) = (basis = 'nearest node, none connected')));
COMMENT ON TABLE step5_hex_area_noncand_tbl IS
'A MEASUREMENT, not a result: the option C any node choice applied to the placed step 4 pairs that were never step 5 candidates. Built by step5_hex_area_noncand.py.';
"""


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    h3, h3i = reach.h3_ready()
    print("h3 " + h3.__version__ + " verified")
    t0 = time.time()

    missing = reach.psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('step4_osm_tbl'), "
        "('step5_candidate_tbl'), ('census_tract_tbl'), "
        "('provider_tech_site_osm_tbl'), ('carrier_hex_tract_tbl'), "
        "('h3_tract_done_tbl'), ('bdc_source_file_tbl')) AS v(n) "
        "WHERE to_regclass(v.n) IS NULL"], what="checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run h3_tract_coverage_build.sql and step5_hex_area.py first")
    done, files = reach.psql(["-At", "-F", ",", "-c",
        "SELECT (SELECT count(*) FROM h3_tract_done_tbl), "
        "(SELECT count(*) FROM bdc_source_file_tbl)"],
        what="checking the tract coverage").strip().split(",")
    if done != files:
        not_done("the tract coverage build is incomplete, %s of %s files"
                 % (done, files), "rerun h3_tract_coverage_build.sql; it resumes")
    reach.psql(["-c", DDL], what="creating step5_hex_area_noncand_tbl")

    rows = area.copy_out(
        "SELECT s.provider_id, s.technology, s.tract_geoid, t.lat, t.lon, "
        "s.site_key, s.nearest_km, s.site_source "
        "FROM step4_osm_tbl s "
        "JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid "
        "WHERE s.site_key IS NOT NULL AND NOT EXISTS (SELECT 1 FROM "
        "step5_candidate_tbl c WHERE c.provider_id = s.provider_id "
        "AND c.technology = s.technology AND c.tract_geoid = s.tract_geoid)",
        "reading the placed pairs that are not candidates")
    groups = {}
    for r in rows:
        groups.setdefault((int(r[0]), int(r[1])), []).append({
            "tract": r[2], "lat": float(r[3]), "lon": float(r[4]),
            "near_key": int(r[5]), "near_km": float(r[6]),
            "near_source": r[7]})
    n_pairs = len(rows)
    if not n_pairs:
        not_done("there are no placed pairs outside the candidates",
                 "report this line")

    keys = ",".join("(%d,%d)" % k for k in sorted(groups))
    nodes = {}
    for r in area.copy_out(
            "SELECT provider_id, technology, site_key, lat, lon, source "
            "FROM provider_tech_site_osm_tbl WHERE (provider_id, technology) "
            "IN (VALUES " + keys + ")", "reading the carrier nodes"):
        nodes.setdefault((int(r[0]), int(r[1])), []).append(
            (int(r[2]), float(r[3]), float(r[4]),
             h3i.latlng_to_cell(float(r[3]), float(r[4]), 8), r[5]))
    print("read %d placed pairs that are not candidates, in %d provider and "
          "technology pairs, %.1f s" % (n_pairs, len(groups), time.time() - t0),
          flush=True)

    out = []
    seen = set()
    last = time.time()
    for key, cells, tract_cells in area.stream(h3i, groups):
        do_carrier(h3i, key, groups[key], nodes.get(key, []), cells,
                   tract_cells, out)
        seen.add(key)
        if time.time() - last >= 10:
            print("%d of %d provider and technology pairs, %.1f min so far"
                  % (len(seen), len(groups), (time.time() - t0) / 60.0),
                  flush=True)
            last = time.time()
    for key in sorted(set(groups) - seen):
        do_carrier(h3i, key, groups[key], nodes.get(key, []), set(), {}, out)
    if len(out) != n_pairs:
        not_done("computed %d pairs of %d" % (len(out), n_pairs),
                 "report this line")

    tmp = tempfile.mkdtemp(prefix="step5_noncand_")
    try:
        path = os.path.join(tmp, "noncand.csv")
        with open(path, "w", newline="") as fh:
            csv.writer(fh, lineterminator=chr(10)).writerows(out)
        reach.psql(["-1",
                    "-c", "TRUNCATE step5_hex_area_noncand_tbl",
                    "-c", "\\copy step5_hex_area_noncand_tbl (provider_id, "
                          "technology, tract_geoid, nearest_site_key, nearest_km, "
                          "nearest_connected, any_node_site_key, any_node_km, "
                          "basis, connected_nodes, tract_hexes) FROM '" + path
                          + "' WITH (FORMAT csv)"],
                   what="saving the measurement")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    reach.psql(["-c", "ANALYZE step5_hex_area_noncand_tbl"],
               what="analysing the measurement")
    print("measured and saved: %d pairs in %.1f min"
          % (len(out), (time.time() - t0) / 60.0), flush=True)

    report = reach.psql(["-f", REPORT],
                        what="the report, step5_hex_area_noncand_report.sql",
                        remedy="the measurement is saved; fix what they name "
                        "and run the report by hand")
    sys.stdout.write(report)
    print("STEP 5 NONCANDIDATES DONE: a measurement only, step5_site_tbl is "
          "unchanged; results in step5_hex_area_noncand_tbl")


def do_carrier(h3i, key, pairs, nodes, cells, tract_cells, out):
    pieces = area.Pieces(h3i, cells)
    pid, tech = key
    node_by_root = {}
    for (skey, slat, slon, scell, ssource) in nodes:
        for r in pieces.site_roots(scell, 1):
            node_by_root.setdefault(r, []).append((skey, slat, slon, ssource))
    for g in pairs:
        hexes = tract_cells.get(g["tract"], [])
        roots = {pieces.root(c) for c, _ in hexes}
        best = None
        n_conn = 0
        near_conn = False
        seen_nodes = set()
        for r in roots:
            for (skey, slat, slon, ssource) in node_by_root.get(r, []):
                if skey in seen_nodes or ssource != g["near_source"]:
                    continue
                d = area.km(g["lat"], g["lon"], slat, slon)
                if d > area.RANGE_KM:
                    continue
                seen_nodes.add(skey)
                n_conn += 1
                if skey == g["near_key"]:
                    near_conn = True
                if best is None or (d, skey) < best:
                    best = (d, skey)
        if best is None:
            out.append([pid, tech, g["tract"], g["near_key"], g["near_km"],
                        "f", g["near_key"], g["near_km"],
                        "nearest node, none connected", 0, len(hexes)])
        else:
            out.append([pid, tech, g["tract"], g["near_key"], g["near_km"],
                        "t" if near_conn else "f", best[1], round(best[0], 3),
                        "nearest connected node", n_conn, len(hexes)])


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

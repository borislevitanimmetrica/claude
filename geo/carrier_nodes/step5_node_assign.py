"""Step 5 on the merged nodes: boris's rule with the 3 times limit.

THE RULE. Every placed pair of step4_node_tbl, one carrier, one technology
and one tract, gets the nearest headend or CO node that its tract's served
hexagons connect to, provided that node is within node_assign_max_multiple()
times the distance of its nearest node, 3 times. If no connected node is
that close, it keeps its nearest node. boris: "In the example, the connected
node should be favoured. Increase the distance limit to 3 times the distance
to the nearest node."

TERMS
  node      a node of headend_node_tbl of the pair's carrier in the matching
            merge group, dsl for technology 10, broadband for 40 and 50,
            within 160.9344 km of the tract centroid, as step 4.
  connects  a chain of adjacent hexagons the carrier serves with the pair's
            technology, from carrier_hex_tract_tbl, runs from one of the
            tract's served hexagons to the node's hexagon or one next to it.
            The same test as option C, which boris chose.
  distance  from the tract centroid, the same distance step 4 uses.

WHAT IT WRITES, in ONE transaction after every pair is computed, with the
checks in step5_node_check.sql inside it, so a failure replaces nothing:
step5_node_site_tbl, one row per pair of step4_node_tbl, unplaced included.
The current step 5 result, step5_site_tbl, is untouched. Then
step5_node_report.sql.

Ends in one line beginning STEP 5 NODES DONE or STEP 5 NODES NOT DONE.

INFRASTRUCTURE NODES, boris 2026-12-04: with --exclude-infrastructure the
nodes node_infra_decision.sql marks excluded are not candidates; step 4 must
have been run with -v exclude_infrastructure=1, and the table must be from
the current merge, or it stops.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_node_assign.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_node_assign.py --exclude-infrastructure
"""

import csv
import os
import shutil
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach
import step5_hex_area as area

HERE = os.path.dirname(os.path.abspath(__file__))
LIMITS = os.path.join(HERE, "carrier_node_limits.sql")
CHECK = os.path.join(HERE, "step5_node_check.sql")
REPORT = os.path.join(HERE, "step5_node_report.sql")
NL = chr(10)

DDL = """
DROP TABLE IF EXISTS step5_node_site_tbl;
CREATE TABLE step5_node_site_tbl (
    provider_id            integer  NOT NULL,
    technology             smallint NOT NULL,
    tract_geoid            text     NOT NULL,
    state_usps             text,
    footprint_source       text,
    merge_group            text,
    nearest_node_id        integer,
    nearest_km             double precision,
    node_id                integer,
    km                     double precision,
    basis                  text     NOT NULL,
    connected_nodes        integer,
    connected_within_limit integer,
    nearest_connected_node integer,
    nearest_connected_km   double precision,
    tract_hexes            integer,
    PRIMARY KEY (provider_id, technology, tract_geoid),
    CHECK (basis IN ('nearest connected node',
                     'nearest node, connected only beyond the limit',
                     'nearest node, none connected',
                     'unplaced, no node in range')),
    CHECK ((node_id IS NULL) = (basis = 'unplaced, no node in range')),
    CHECK (basis = 'nearest connected node' OR node_id IS NOT DISTINCT FROM nearest_node_id));
COMMENT ON TABLE step5_node_site_tbl IS
'Step 5 on the merged nodes: for every pair of step4_node_tbl, the nearest node its tract connects to within node_assign_max_multiple() times the nearest distance, else the nearest node; unplaced pairs kept. Built by step5_node_assign.py.';
"""


def not_done(reason, remedy=None):
    print("STEP 5 NODES NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done
area.not_done = not_done


def main():
    exclude = sys.argv[1:] == ["--exclude-infrastructure"]
    if sys.argv[1:] and not exclude:
        not_done("the only argument is --exclude-infrastructure")
    h3, h3i = reach.h3_ready()
    t0 = time.time()
    reach.psql(["-f", LIMITS], what="defining the limits, carrier_node_limits.sql")
    missing = reach.psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('step4_node_tbl'), ('headend_node_tbl'), "
        "('census_tract_tbl'), ('carrier_hex_tract_tbl'), ('h3_tract_done_tbl'), "
        "('bdc_source_file_tbl')) AS v(n) WHERE to_regclass(v.n) IS NULL"],
        what="checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run carrier_node_merge.py, step4_node.sql and h3_tract_coverage_build.sql")
    done, files = reach.psql(["-At", "-F", ",", "-c",
        "SELECT (SELECT count(*) FROM h3_tract_done_tbl), (SELECT count(*) FROM bdc_source_file_tbl)"],
        what="checking the coverage").strip().split(",")
    if done != files:
        not_done("h3_tract_coverage_build.sql is incomplete, %s of %s files" % (done, files),
                 "rerun it; it resumes")
    clash = reach.psql(["-At", "-c",
        "SELECT coalesce(obj_description(to_regclass('step5_node_site_tbl'), 'pg_class'), '') "
        "NOT LIKE '%Built by step5_node_assign.py.%' AND to_regclass('step5_node_site_tbl') IS NOT NULL"],
        what="checking the output table").strip()
    if clash == "t":
        not_done("step5_node_site_tbl exists and was not built by this program. NOTHING WAS DROPPED",
                 "tell me what it is before anything replaces it")
    stale = reach.psql(["-At", "-c",
        "SELECT count(*) FROM step4_node_tbl s WHERE s.node_id IS NOT NULL "
        "AND NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = s.node_id "
        "AND n.provider_id = s.provider_id AND n.merge_group = s.merge_group)"],
        what="checking step 4 against the nodes").strip()
    if stale != "0":
        not_done("%s step 4 pairs point at nodes that are not in headend_node_tbl, so the merge "
                 "was rerun after step 4" % stale,
                 "rerun psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/step4_node.sql")
    s4_excluded = reach.psql(["-At", "-c", "SELECT coalesce(obj_description(to_regclass('step4_node_tbl'), "
                              "'pg_class'), '') LIKE '%Infrastructure nodes excluded.%'"],
                             what="reading how step 4 was built").strip() == "t"
    if s4_excluded != exclude:
        not_done("step 4 was built %s the infrastructure nodes and this run is %s them"
                 % ("without" if exclude else "excluding", "excluding" if exclude else "with"),
                 "run step4_node.sql and this script the same way")
    node_filter = ""
    if exclude:
        fp_ok = reach.psql(["-At", "-c",
            "SELECT coalesce(obj_description(to_regclass('node_infra_decision_tbl'), 'pg_class'), '') "
            "LIKE '%Built by node_infra_decision.sql.%' AND NOT EXISTS (SELECT 1 FROM node_infra_decision_tbl d "
            "WHERE d.merge_fingerprint IS DISTINCT FROM (SELECT md5(string_agg(n.node_id || ':' || n.provider_id "
            "|| ':' || n.merge_group || ':' || n.lat || ':' || n.lon, ',' ORDER BY n.node_id)) FROM headend_node_tbl n))"],
            what="checking node_infra_decision_tbl").strip()
        if fp_ok != "t":
            not_done("node_infra_decision_tbl is missing, not built by node_infra_decision.sql, or from another merge",
                     "run node_infra_decision.sql after step 6, then step 4 and this script again")
        node_filter = (" WHERE node_id NOT IN (SELECT node_id FROM node_infra_decision_tbl "
                       "WHERE decision = 'excluded')")
    mm = float(reach.psql(["-At", "-c", "SELECT node_assign_max_multiple()"],
                          what="reading the limit").strip())

    rows = area.copy_out(
        "SELECT s.provider_id, s.technology, s.tract_geoid, t.lat, t.lon, s.node_id, "
        "s.nearest_km, s.merge_group FROM step4_node_tbl s "
        "JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid "
        "WHERE s.node_id IS NOT NULL", "reading the placed pairs")
    groups = {}
    for r in rows:
        groups.setdefault((int(r[0]), int(r[1])), []).append({
            "tract": r[2], "lat": float(r[3]), "lon": float(r[4]),
            "near": int(r[5]), "near_km": float(r[6]), "group": r[7]})
    nodes = {}
    for r in area.copy_out("SELECT provider_id, merge_group, node_id, lat, lon FROM headend_node_tbl" + node_filter,
                           "reading the nodes"):
        nodes.setdefault((int(r[0]), r[1]), []).append(
            (int(r[2]), float(r[3]), float(r[4]), h3i.latlng_to_cell(float(r[3]), float(r[4]), 8)))
    print("read %d placed pairs in %d carrier and technology pairs, and %d nodes; limit %.1f "
          "times the nearest distance, %.1f s"
          % (len(rows), len(groups), sum(len(v) for v in nodes.values()), mm, time.time() - t0),
          flush=True)

    result = {}
    seen = set()
    last = time.time()

    def run(key, cells, tract_cells):
        grp = "dsl" if key[1] == 10 else "broadband"
        do_pairs(h3i, key, groups[key], nodes.get((key[0], grp), []), cells, tract_cells,
                 mm, result)

    if groups:
        for key, cells, tract_cells in area.stream(h3i, groups):
            run(key, cells, tract_cells)
            seen.add(key)
            if time.time() - last >= 10:
                print("%d of %d carrier and technology pairs, %.1f min so far"
                      % (len(seen), len(groups), (time.time() - t0) / 60.0), flush=True)
                last = time.time()
    for key in sorted(set(groups) - seen):
        run(key, set(), {})
    if len(result) != len(rows):
        not_done("computed %d pairs of %d" % (len(result), len(rows)), "report this line")

    out = []
    for r in area.copy_out(
            "SELECT provider_id, technology, tract_geoid, state_usps, footprint_source, "
            "merge_group, node_id, nearest_km FROM step4_node_tbl", "reading every pair"):
        k = (int(r[0]), int(r[1]), r[2])
        if k in result:
            out.append(list(r[:8]) + result[k])
        else:
            out.append(list(r[:6]) + ["", "", "", "", "unplaced, no node in range",
                                      "", "", "", "", ""])

    tmp = tempfile.mkdtemp(prefix="step5_node_")
    try:
        path = os.path.join(tmp, "sites.csv")
        with open(path, "w", newline="") as fh:
            csv.writer(fh, lineterminator=NL).writerows(out)
        reach.psql(["-1", "-c", DDL,
                    "-c", "\\copy step5_node_site_tbl (provider_id, technology, tract_geoid, "
                          "state_usps, footprint_source, merge_group, nearest_node_id, nearest_km, "
                          "node_id, km, basis, connected_nodes, connected_within_limit, "
                          "nearest_connected_node, nearest_connected_km, tract_hexes) FROM '"
                          + path + "' WITH (FORMAT csv, NULL '')",
                    "-c", ("COMMENT ON TABLE step5_node_site_tbl IS 'Step 5 on the merged nodes: for every pair "
                           "of step4_node_tbl, the nearest node its tract connects to within node_assign_max_multiple() "
                           "times the nearest distance, else the nearest node; unplaced pairs kept. "
                           + ("Infrastructure nodes excluded. " if exclude else "Every node a candidate. ")
                           + "Built by step5_node_assign.py.'"),
                    "-f", CHECK], what="saving and checking step 5")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("NOTICE:  all step 5 node checks pass")
    print("saved %d pairs in %.1f min" % (len(out), (time.time() - t0) / 60.0), flush=True)
    sys.stdout.write(reach.psql(["-P", "pager=off", "-f", REPORT],
                                what="the report, step5_node_report.sql",
                                remedy="step 5 is saved; fix what they name and run the report by hand"))
    print("STEP 5 NODES DONE: %d pairs in step5_node_site_tbl; step5_site_tbl is unchanged" % len(out))


def do_pairs(h3i, key, pairs, nodes, cells, tract_cells, mm, result):
    pieces = area.Pieces(h3i, cells)
    pid, tech = key
    node_by_root = {}
    for (nid, la, lo, cell) in nodes:
        for r in pieces.site_roots(cell, 1):
            node_by_root.setdefault(r, []).append((nid, la, lo))
    for g in pairs:
        hexes = tract_cells.get(g["tract"], [])
        roots = {pieces.root(c) for c, _ in hexes}
        limit = mm * g["near_km"]
        best_all = best_lim = None
        n_conn = n_lim = 0
        seen = set()
        for r in roots:
            for (nid, la, lo) in node_by_root.get(r, []):
                if nid in seen:
                    continue
                d = area.km(g["lat"], g["lon"], la, lo)
                if d > area.RANGE_KM:
                    continue
                seen.add(nid)
                n_conn += 1
                if best_all is None or (d, nid) < best_all:
                    best_all = (d, nid)
                # The nearest node always qualifies, admitted by its id: its
                # recomputed distance can differ from step 4's in the last digits.
                if nid == g["near"] or d <= limit + 1e-9:
                    n_lim += 1
                    if best_lim is None or (d, nid) < best_lim:
                        best_lim = (d, nid)
        if best_lim is not None:
            if best_lim[1] == g["near"]:
                node, dist = g["near"], g["near_km"]
            else:
                node, dist = best_lim[1], round(best_lim[0], 4)
            basis = "nearest connected node"
        elif best_all is not None:
            node, dist, basis = g["near"], g["near_km"], "nearest node, connected only beyond the limit"
        else:
            node, dist, basis = g["near"], g["near_km"], "nearest node, none connected"
        result[(pid, tech, g["tract"])] = [
            node, dist, basis, n_conn, n_lim,
            "" if best_all is None else best_all[1],
            "" if best_all is None else round(best_all[0], 4), len(hexes)]


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

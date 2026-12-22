"""Why do so many tracts connect to no node in step 5? boris 2026-12-08:
"Do not apply answer 2. Investigate step 5 as you suggest."

coverage_connected_measure.sql found 77,111 tract pairs whose tract connects
to no node of its carrier, among them every carrier pair of ZCTAs such as
66502, 65401 and 73010, where 7 or 8 carriers serve and a node is 3 to 30 km
away. Step 5 counts a tract as connected to a node when a chain of adjacent
H3 resolution 8 cells the carrier serves with the pair's technology
(carrier_hex_tract_tbl) runs from one of the tract's served cells to the
node's own cell or a cell next to it (step5_node_assign.py, do_pairs). No gap
of even one unserved cell is allowed.

Each pair step 5 left 'nearest node, none connected' is given ONE cause, the
first that holds:
  a. the tract has no served cell of the carrier and technology
     (step5_node_site_tbl.tract_hexes = 0)
  b. no node of the carrier and merge group within 160.9344 km of the tract
     has a served cell at or next to its own cell, so no chain can reach any
  c. chains reach the tract and nodes, but separately: the pair connects
     once gaps of up to k unserved cells are allowed, k = 1, 2, 3, 5 or 10,
     the widening option C measured (step5_hex_area.py)
  d. still separate with gaps of 10 cells
For the nodes nearest to these pairs: how many cells from the node's cell to
the nearest served cell of the carrier, by node basis. Then each pair of the
ZCTAs named by --zctas, default those three.

WRITES step5_connect_cause_tbl only, one row per pair with its cause and,
for c, the gap in cells, then runs coverage_gap_tolerance.sql: the carrier
ZCTAs and ZCTAs served if gaps of up to 1, 2, 3, 5 or 10 cells were allowed
(boris 2026-12-20, to settle option 2 of answer 2). Same nodes as step 5 used:
when step5_node_site_tbl was built with the infrastructure nodes excluded,
the excluded nodes are left out here too.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_connect_diagnose.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_connect_diagnose.py --zctas 66502,65401
Ends in one line beginning STEP 5 CONNECT DIAGNOSE DONE or ... NOT DONE.
"""

import argparse
import csv
import os
import shutil
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import step5_hex_reach as reach
import step5_hex_area as area

LEVELS = (1, 2, 3, 5, 10)
RADII = (1, 2, 3, 5, 10)
NONE = "nearest node, none connected"


def not_done(reason, remedy=None):
    print("STEP 5 CONNECT DIAGNOSE NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done
area.not_done = not_done


def table(title, head, rows):
    print()
    print(title)
    print()
    w = [max(len(str(h)), *(len(str(r[i])) for r in rows)) if rows else len(str(h)) for i, h in enumerate(head)]
    print(" " + " | ".join(str(h).ljust(w[i]) for i, h in enumerate(head)))
    print("-" + "-+-".join("-" * x for x in w) + "-")
    for r in rows:
        print(" " + " | ".join(str(v).rjust(w[i]) if isinstance(v, (int, float)) else str(v).ljust(w[i])
                               for i, v in enumerate(r)))
    print("(%d rows)" % len(rows))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zctas", default="66502,65401,73010")
    a = ap.parse_args()
    zctas = [z.strip() for z in a.zctas.split(",") if z.strip()]
    if not all(z.isdigit() and len(z) == 5 for z in zctas):
        not_done("--zctas takes five-digit ZCTAs separated by commas")
    h3, h3i = reach.h3_ready()
    t0 = time.time()
    bad = reach.psql(["-At", "-c",
        "SELECT string_agg(v.t, ', ') FROM (VALUES ('step5_node_site_tbl', 'step5_node_assign.py'), "
        "('headend_node_tbl', 'carrier_node_merge.py'), ('tract_zcta_tbl', 'step7_tract_zcta.sql')) AS v(t, b) "
        "WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%'"],
        what="checking the tables").strip()
    if bad:
        not_done("these are missing or were not built by their step: " + bad,
                 "run sh /home/boris/geo/src/claude/geo/carrier_nodes/rerun_from_operator.sh")
    missing = reach.psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('census_tract_tbl'), ('carrier_hex_tract_tbl')) AS v(n) "
        "WHERE to_regclass(v.n) IS NULL"], what="checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing, "run h3_tract_coverage_build.sql")
    clash = reach.psql(["-At", "-c", "SELECT 1 WHERE to_regclass('step5_connect_cause_tbl') IS NOT NULL AND "
                        "coalesce(obj_description(to_regclass('step5_connect_cause_tbl'), 'pg_class'), '') "
                        "NOT LIKE '%Built by step5_connect_diagnose.py.%'"], what="checking step5_connect_cause_tbl").strip()
    if clash:
        not_done("step5_connect_cause_tbl exists and was not built by this program. NOTHING WAS DROPPED",
                 "tell me what it is before anything replaces it")
    excluded = reach.psql(["-At", "-c",
        "SELECT obj_description(to_regclass('step5_node_site_tbl'), 'pg_class') LIKE '%Infrastructure nodes excluded.%'"],
        what="reading how step 5 was built").strip() == "t"
    node_filter = ""
    if excluded:
        node_filter = (" WHERE node_id NOT IN (SELECT node_id FROM node_infra_decision_tbl "
                       "WHERE decision = 'excluded')")

    pairs = area.copy_out(
        "SELECT s.provider_id, s.technology, s.tract_geoid, t.lat, t.lon, s.nearest_node_id, s.nearest_km, "
        "s.merge_group, coalesce(s.tract_hexes, 0) FROM step5_node_site_tbl s "
        "JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid WHERE s.basis = " + reach_lit(NONE),
        "reading the pairs that connect to no node")
    nodes = {}
    for r in area.copy_out("SELECT provider_id, merge_group, node_id, lat, lon, basis FROM headend_node_tbl"
                           + node_filter, "reading the nodes"):
        nodes.setdefault((int(r[0]), r[1]), []).append(
            (int(r[2]), float(r[3]), float(r[4]), h3i.latlng_to_cell(float(r[3]), float(r[4]), 8), r[5]))
    print("%d pairs connect to no node; %d nodes read%s, %.1f s" % (
        len(pairs), sum(len(v) for v in nodes.values()),
        ", the excluded infrastructure and city centroid nodes left out" if excluded else "", time.time() - t0),
        flush=True)

    cause = {}
    groups = {}
    for r in pairs:
        k = (int(r[0]), int(r[1]), r[2])
        if int(r[8]) == 0:
            cause[k] = "a. the tract has no served cell of the carrier"
        else:
            groups.setdefault((int(r[0]), int(r[1])), []).append({
                "tract": r[2], "lat": float(r[3]), "lon": float(r[4]), "near": int(r[5]),
                "near_km": float(r[6]), "group": r[7]})
    node_radius = {}
    seen = set()
    last = time.time()

    def run(key, cells, tract_cells):
        pid, tech = key
        grp = "dsl" if tech == 10 else "broadband"
        cand = nodes.get((pid, grp), [])
        for (nid, la, lo, cell, basis) in cand:
            rad = "over 10"
            for rr in RADII:
                if any(c in cells for c in h3i.grid_disk(cell, rr)):
                    rad = rr
                    break
            node_radius[(pid, tech, nid)] = (rad, basis)
        pieces = area.Pieces(h3i, cells)
        todo = []
        for g in groups[key]:
            near = [n for n in cand if area.km(g["lat"], g["lon"], n[1], n[2]) <= area.RANGE_KM]
            if not any(any(c in cells for c in h3i.grid_disk(n[3], 1)) for n in near):
                cause[(pid, tech, g["tract"])] = "b. no node in range has a served cell at or next to it"
            else:
                todo.append((g, near))
        for lvl in LEVELS:
            if not todo:
                break
            pieces.widen(lvl)
            left = []
            for g, near in todo:
                troots = {pieces.root(c) for c, _ in tract_cells.get(g["tract"], [])}
                if any(troots & pieces.site_roots(n[3], 1) for n in near):
                    cause[(pid, tech, g["tract"])] = "c. connects with gaps of up to %d cells" % lvl
                else:
                    left.append((g, near))
            todo = left
        for g, near in todo:
            cause[(pid, tech, g["tract"])] = "d. still separate with gaps of 10 cells"

    for key, cells, tract_cells in area.stream(h3i, groups):
        run(key, cells, tract_cells)
        seen.add(key)
        if time.time() - last >= 10:
            print("%d of %d carrier and technology pairs, %.1f min so far"
                  % (len(seen), len(groups), (time.time() - t0) / 60.0), flush=True)
            last = time.time()
    for key in sorted(set(groups) - seen):
        run(key, set(), {})

    rows = []
    for r in pairs:
        k = (int(r[0]), int(r[1]), r[2])
        c = cause.get(k, "")
        gap = c.split("up to ")[1].split()[0] if "up to" in c else ""
        rows.append([k[0], k[1], k[2], r[7], c, gap])
    tmp = tempfile.mkdtemp(prefix="connect_")
    try:
        path = os.path.join(tmp, "c.csv")
        with open(path, "w", newline="") as fh:
            csv.writer(fh, lineterminator=chr(10)).writerows(rows)
        reach.psql(["-1", "-c", "DROP TABLE IF EXISTS step5_connect_cause_tbl",
                    "-c", "CREATE TABLE step5_connect_cause_tbl (provider_id integer NOT NULL, technology smallint NOT NULL, "
                          "tract_geoid text NOT NULL, merge_group text, cause text NOT NULL, gap_cells smallint, "
                          "PRIMARY KEY (provider_id, technology, tract_geoid))",
                    "-c", "\\copy step5_connect_cause_tbl FROM '" + path + "' WITH (FORMAT csv, NULL '')",
                    "-c", "COMMENT ON TABLE step5_connect_cause_tbl IS 'Each step 5 pair that connects to no node, "
                          "with the first cause that holds; gap_cells for cause c, the widest unserved gap the pair "
                          "needs to connect. From the step5_node_site_tbl of " + time.strftime("%Y-%m-%d %H:%M")
                          + ". Built by step5_connect_diagnose.py.'"], what="saving step5_connect_cause_tbl")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    counts = {}
    for k, c in cause.items():
        counts[c] = counts.get(c, 0) + 1
    order = sorted(counts, key=lambda c: (c[:2], int(c.split("up to ")[1].split()[0]) if "up to" in c else 0))
    table("1. THE PAIRS THAT CONNECT TO NO NODE, by cause.", ["cause", "pairs"],
          [[c, counts[c]] for c in order])

    near_nodes = {(int(r[0]), int(r[1]), int(r[5])) for r in pairs
                  if cause.get((int(r[0]), int(r[1]), r[2]), "").startswith(("b.", "c.", "d."))}
    by = {}
    for k in near_nodes:
        rad, basis = node_radius.get(k, ("not read", "?"))
        b = by.setdefault((basis, str(rad)), 0)
        by[(basis, str(rad))] = b + 1
    table("2. THE NEAREST NODES of those pairs (causes b to d), by basis and by how many cells from the\n"
          "node's own cell the nearest served cell of the carrier and technology lies. 1 means at or next\n"
          "to it, which step 5 needs.",
          ["node_basis", "cells_to_coverage", "nodes"],
          [[b, r, n] for (b, r), n in sorted(by.items(), key=lambda x: (x[0][0], RADII.index(int(x[0][1]))
                                                                          if x[0][1].isdigit() else 99))])

    if zctas:
        zt = area.copy_out("SELECT zcta, tract_geoid FROM tract_zcta_tbl WHERE arealand_part > 0 AND zcta IN ("
                           + ", ".join(reach_lit(z) for z in zctas) + ")", "reading the example ZCTAs")
        tz = {}
        for z, t in zt:
            tz.setdefault(t, []).append(z)
        rows = []
        for r in pairs:
            for z in tz.get(r[2], []):
                k = (int(r[0]), int(r[1]), r[2])
                rad, basis = node_radius.get((int(r[0]), int(r[1]), int(r[5])), ("-", "-"))
                rows.append([z, int(r[0]), int(r[1]), r[2], int(r[8]), int(r[5]), basis,
                             "%.1f" % float(r[6]), str(rad), cause.get(k, "")])
        rows.sort(key=lambda x: (x[0], x[1], x[2], x[3]))
        table("3. EVERY PAIR OF THE EXAMPLE ZCTAs %s that connects to no node." % ", ".join(zctas),
              ["zcta", "provider_id", "tech", "tract", "tract_cells", "nearest_node", "node_basis",
               "km", "node_cells_to_coverage", "cause"], rows)

    print()
    sys.stdout.write(reach.psql(["-P", "pager=off", "-f", os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                                     "coverage_gap_tolerance.sql")],
                                what="the gap tolerance measure, coverage_gap_tolerance.sql"))
    print("STEP 5 CONNECT DIAGNOSE DONE: %d pairs, %.1f min" % (len(cause), (time.time() - t0) / 60.0))


def reach_lit(s):
    return "'" + str(s).replace("'", "''") + "'"


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was written; run it again")

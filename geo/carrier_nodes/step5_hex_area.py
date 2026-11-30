"""Step 5, hexagon variant, option C: the tract area test.

THE RULES, boris 2026-11-30, and how they are put on the H3 grid, are set out
in step5_hex_area_prepare.sql. In short: a tract is reachable from a site
when ANY of its served hexagons connects to the site through adjacent served
hexagons, and a tract that connects to no node goes to its nearest node.

HOW. For each provider and technology with step 5 candidates it reads the
carrier's served hexagons, with their tracts and location counts, from
carrier_hex_tract_tbl, and joins every pair of adjacent served hexagons into
connected pieces. A path is reachable when one of the tract's hexagons is in
a piece the site touches. Every candidate is tested exactly, with no sample.

For the paths that are not reachable it then measures the widest obstacle on
the best route: it joins pieces whose edges are at most 1, 2, 3, 5 and 10
unserved hexagons apart, in turn, and records the first width at which the
tract and the site meet. It stops for a carrier as soon as every path is
settled. The cut at 10 bounds this measurement only.

WHAT IT WRITES. step5_hex_area_tbl, step5_hex_area_all_tbl and
step5_hex_area_meta_tbl, replaced in ONE transaction only after every path
has been computed, so a cancel or a failure leaves any previous result as it
was. Then step5_hex_area_report.sql makes the choice and compares it with
options A and B and with the tract walk.

EVERY OUTCOME ENDS IN ONE LINE beginning STEP 5 AREA DONE or STEP 5 AREA NOT
DONE, with the reason and what to do.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_area.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_area.py --rebuild
"""

import csv
import io
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach

HERE = os.path.dirname(os.path.abspath(__file__))
PREPARE = os.path.join(HERE, "step5_hex_area_prepare.sql")
REPORT = os.path.join(HERE, "step5_hex_area_report.sql")
LEVELS = (1, 2, 3, 5, 10)
# Step 4, osm_fill_holes.sql, takes a pair's nodes from ONE source: ITDK nodes
# when any is within 160.9344 km, otherwise OSM exchange buildings, and never
# beyond that range. The any node choice must draw from the same set, or it
# overrides the fill_holes ruling. My first version drew from every site of
# the carrier, and on boris's data 16,451 of its 18,235 third node choices
# were closer than the step 4 nearest, which step 4 itself makes impossible.
RANGE_KM = 160.9344
BAND = {1: "1", 2: "2", 3: "3", 5: "4 to 5", 10: "6 to 10"}


def not_done(reason, remedy=None):
    print("STEP 5 AREA NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


# The shared helpers report failures through not_done; make them say this
# script's name.
reach.not_done = not_done


def km(lat1, lon1, lat2, lon2):
    # The formula the prechecks use, which agrees with the step 4 distances
    # to within 0.5 km on every candidate. The longitude difference wraps.
    d = ((lon2 - lon1 + 540) % 360) - 180
    return 6371 * math.sqrt(math.radians(lat2 - lat1) ** 2 +
                            (math.radians(d) * math.cos(math.radians(lat1))) ** 2)


def copy_out(query, what):
    out = reach.psql(["-c", "\\copy (" + query + ") TO STDOUT WITH (FORMAT csv)"],
                     what=what)
    return [r for r in csv.reader(io.StringIO(out)) if r]


class Pieces:
    """Connected pieces of one carrier's served cells, which can be widened
    to join pieces separated by at most k unserved cells."""

    def __init__(self, h3i, cells):
        self.h3i = h3i
        self.cells = cells
        self.parent = {}
        self.edge = []
        for c in cells:
            on_edge = False
            for nb in h3i.grid_disk(c, 1):
                if nb == c:
                    continue
                if nb in cells:
                    if nb > c:
                        self._join(c, nb)
                else:
                    on_edge = True
            if on_edge:
                self.edge.append(c)
        self.reach = 1
        self.ring_failures = 0

    def root(self, x):
        parent = self.parent
        r = x
        while parent.get(r, r) != r:
            r = parent[r]
        while parent.get(x, x) != r:
            nxt = parent[x]
            parent[x] = r
            x = nxt
        return r

    def _join(self, a, b):
        ra, rb = self.root(a), self.root(b)
        if ra != rb:
            self.parent[ra] = rb

    def widen(self, k):
        # Join served cells up to k + 1 apart, that is, with at most k
        # unserved cells between them. Only edge cells need to look: the
        # last served cell before any obstacle on a route is an edge cell.
        for r in range(self.reach + 1, k + 2):
            for c in self.edge:
                try:
                    ring = self.h3i.grid_ring(c, r)
                except Exception:
                    self.ring_failures += 1
                    continue
                for nb in ring:
                    if nb in self.cells:
                        self._join(c, nb)
        self.reach = max(self.reach, k + 1)

    def site_roots(self, site, radius):
        return {self.root(c) for c in self.h3i.grid_disk(site, radius)
                if c in self.cells}


def main():
    rebuild = "--rebuild" in sys.argv[1:]
    extra = [a for a in sys.argv[1:] if a != "--rebuild"]
    if extra:
        not_done("unrecognised argument " + extra[0],
                 "the only option is --rebuild")
    h3, h3i = reach.h3_ready()
    print("h3 " + h3.__version__ + " verified")

    args = ["-At", "-f", PREPARE]
    if rebuild:
        args = ["-v", "rebuild=yes"] + args
    out = reach.psql(args, what="the preparation step, step5_hex_area_prepare.sql")
    lines = [ln for ln in out.splitlines() if ln.strip()]
    status = lines[-1] if lines else ""
    if not re.fullmatch(r"(compute|up_to_date)[|]c1(:[0-9a-f]{32}){4}", status):
        not_done("the preparation step returned an unexpected status: "
                 + repr(status), "report this line")
    state, fingerprint = status.split("|")
    if state == "up_to_date":
        print("the area test is already complete for these inputs, "
              "reporting only")

    if state == "compute":
        compute(h3i, fingerprint)

    report = reach.psql(["-f", REPORT], what="the report, step5_hex_area_report.sql",
                        remedy="the area test itself is saved; fix what they "
                        "name, then rerun the same command, which only reports")
    sys.stdout.write(report)
    print("STEP 5 AREA DONE: every candidate tract tested by its served "
          "hexagons; results in step5_hex_area_tbl, step5_hex_area_all_tbl "
          "and step5_hex_area_choice_tbl")


def compute(h3i, fingerprint):
    t0 = time.time()
    cand_rows = copy_out(
        "SELECT c.provider_id, c.technology, c.tract_geoid, t.lat, t.lon, "
        "c.site_key, c.nearest_km, n.lat, n.lon, c.second_site_key, m.lat, m.lon, "
        "n.source "
        "FROM step5_candidate_tbl c "
        "JOIN census_tract_tbl t ON t.tract_geoid = c.tract_geoid "
        "JOIN provider_tech_site_osm_tbl n ON n.site_key = c.site_key "
        "JOIN provider_tech_site_osm_tbl m ON m.site_key = c.second_site_key",
        "reading the candidates")
    groups = {}
    for r in cand_rows:
        key = (int(r[0]), int(r[1]))
        groups.setdefault(key, []).append({
            "tract": r[2], "lat": float(r[3]), "lon": float(r[4]),
            "near_key": int(r[5]), "near_km": float(r[6]),
            "near_cell": h3i.latlng_to_cell(float(r[7]), float(r[8]), 8),
            "sec_cell": h3i.latlng_to_cell(float(r[10]), float(r[11]), 8),
            "near_source": r[12]})
    n_cands = len(cand_rows)

    sites = {}
    for r in copy_out(
            "SELECT provider_id, technology, site_key, lat, lon, source "
            "FROM provider_tech_site_osm_tbl WHERE (provider_id, technology) "
            "IN (SELECT DISTINCT provider_id, technology FROM step5_candidate_tbl)",
            "reading the carrier nodes"):
        sites.setdefault((int(r[0]), int(r[1])), []).append(
            (int(r[2]), float(r[3]), float(r[4]),
             h3i.latlng_to_cell(float(r[3]), float(r[4]), 8), r[5]))
    print("read %d candidates in %d provider and technology pairs, and %d "
          "nodes, %.1f s" % (n_cands, len(groups),
                             sum(len(v) for v in sites.values()),
                             time.time() - t0), flush=True)

    total_cells = int(reach.psql(["-At", "-c",
        "SELECT count(*) FROM carrier_hex_tbl WHERE (provider_id, technology) "
        "IN (SELECT DISTINCT provider_id, technology FROM step5_candidate_tbl)"],
        what="counting the served cells").strip())

    path_rows = []
    all_rows = []
    done_cells = 0
    ring_failures = 0
    seen = set()
    t1 = time.time()
    last = t1

    for key, cells, tract_cells in stream(h3i, groups):
        do_carrier(h3i, key, groups[key], sites.get(key, []), cells,
                   tract_cells, path_rows, all_rows)
        seen.add(key)
        done_cells += len(cells)
        ring_failures += do_carrier.ring_failures
        now = time.time()
        if now - last >= 10 or done_cells == total_cells:
            rate = done_cells / (now - t1) if now > t1 else 0.0
            left = (total_cells - done_cells) / rate / 60.0 if rate else 0.0
            print("%d of %d served cells, %d of %d pairs, %.1f min so far, "
                  "about %.1f min left" % (done_cells, total_cells, len(seen),
                  len(groups), (now - t1) / 60.0, left), flush=True)
            last = now
    if done_cells != total_cells:
        not_done("read %d served cells but expected %d"
                 % (done_cells, total_cells), "rerun; nothing was replaced")
    for key in sorted(set(groups) - seen):
        do_carrier(h3i, key, groups[key], sites.get(key, []), set(), {},
                   path_rows, all_rows)
    if len(path_rows) != 2 * n_cands or len(all_rows) != n_cands:
        not_done("computed %d paths and %d choices for %d candidates"
                 % (len(path_rows), len(all_rows), n_cands), "report this line")
    if ring_failures:
        print("note: %d hexagon rings could not be drawn, near an H3 "
              "pentagon, and were skipped in the obstacle measure only"
              % ring_failures)

    # Both tables and the meta row are replaced in ONE transaction, so the
    # data goes through two files rather than one standard input.
    tmp = tempfile.mkdtemp(prefix="step5_area_")
    try:
        ppath = os.path.join(tmp, "paths.csv")
        apath = os.path.join(tmp, "choices.csv")
        with open(ppath, "w", newline="") as fh:
            csv.writer(fh, lineterminator=chr(10)).writerows(path_rows)
        with open(apath, "w", newline="") as fh:
            csv.writer(fh, lineterminator=chr(10)).writerows(all_rows)
        secs = round(time.time() - t0, 1)
        reach.psql(["-1",
                    "-c", "TRUNCATE step5_hex_area_tbl, step5_hex_area_all_tbl",
                    "-c", "\\copy step5_hex_area_tbl (provider_id, technology, "
                          "tract_geoid, which, reachable, tract_hexes, "
                          "tract_locations, connected_hexes, connected_locations, "
                          "obstacle_band) FROM '" + ppath + "' WITH (FORMAT csv)",
                    "-c", "\\copy step5_hex_area_all_tbl (provider_id, technology, "
                          "tract_geoid, site_key, km, basis, connected_nodes) "
                          "FROM '" + apath + "' WITH (FORMAT csv)",
                    "-c", "DELETE FROM step5_hex_area_meta_tbl",
                    "-c", "INSERT INTO step5_hex_area_meta_tbl (fingerprint, seconds) "
                          "VALUES ('" + fingerprint + "', " + str(secs) + ")"],
                   what="saving the area test")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    reach.psql(["-c", "ANALYZE step5_hex_area_tbl",
                "-c", "ANALYZE step5_hex_area_all_tbl"],
               what="analysing the result")
    print("area test computed and saved: %d paths in %.1f min"
          % (len(path_rows), secs / 60.0), flush=True)


def stream(h3i, groups):
    """Yield (key, served cells, {tract: [(cell, locations)]}) per carrier,
    holding only that carrier's tract lists for candidate tracts."""
    keys = ",".join("(%d,%d)" % k for k in sorted(groups))
    q = ("SELECT provider_id, technology, h3_res8_id, tract_geoid, locations "
         "FROM carrier_hex_tract_tbl WHERE (provider_id, technology) IN "
         "(VALUES " + keys + ") ORDER BY provider_id, technology")
    cmd = reach.PSQL + ["-c", "\\copy (" + q + ") TO STDOUT WITH (FORMAT csv)"]
    try:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH",
                 "run this from the same shell where psql works")
    key, cells, tracts, wanted = None, set(), {}, set()
    for line in p.stdout:
        a, b, c, t, n = line.rstrip(chr(10)).split(",")
        k = (int(a), int(b))
        if k != key:
            if key is not None:
                yield key, cells, tracts
            key, cells, tracts = k, set(), {}
            wanted = {g["tract"] for g in groups[k]}
        cell = int(c, 16)
        cells.add(cell)
        if t in wanted:
            tracts.setdefault(t, []).append((cell, int(n)))
    if key is not None:
        yield key, cells, tracts
    err = p.stderr.read()
    if p.wait() != 0:
        reach.show_psql_error(err)
        not_done("reading carrier_hex_tract_tbl failed, see the lines above",
                 "fix what it names and rerun; nothing was replaced")


def do_carrier(h3i, key, cands, nodes, cells, tract_cells, path_rows, all_rows):
    pieces = Pieces(h3i, cells)
    pid, tech = key

    # Which nodes touch which piece, for the any node choice.
    node_by_root = {}
    for (skey, slat, slon, scell, ssource) in nodes:
        for r in pieces.site_roots(scell, 1):
            node_by_root.setdefault(r, []).append((skey, slat, slon, ssource))

    open_paths = []
    for g in cands:
        hexes = tract_cells.get(g["tract"], [])
        roots = [pieces.root(c) for c, _ in hexes]
        t_hexes = len(hexes)
        t_locs = sum(n for _, n in hexes)
        for which, site in (("nearest", g["near_cell"]),
                            ("second", g["sec_cell"])):
            touch = pieces.site_roots(site, 1)
            c_hexes = sum(1 for r in roots if r in touch)
            c_locs = sum(n for (_, n), r in zip(hexes, roots) if r in touch)
            row = [pid, tech, g["tract"], which,
                   "t" if c_hexes else "f", t_hexes, t_locs, c_hexes, c_locs,
                   "connected" if c_hexes else
                   ("no served hexagon" if t_hexes == 0 else "more than 10")]
            path_rows.append(row)
            if not c_hexes and t_hexes:
                open_paths.append((row, [c for c, _ in hexes], site))

        best = None
        n_conn = 0
        seen_nodes = set()
        for r in set(roots):
            for (skey, slat, slon, ssource) in node_by_root.get(r, []):
                if skey in seen_nodes or ssource != g["near_source"]:
                    continue
                d = km(g["lat"], g["lon"], slat, slon)
                if d > RANGE_KM:
                    continue
                seen_nodes.add(skey)
                n_conn += 1
                if best is None or (d, skey) < best:
                    best = (d, skey)
        if best is None:
            all_rows.append([pid, tech, g["tract"], g["near_key"],
                             g["near_km"], "nearest node, none connected", 0])
        else:
            all_rows.append([pid, tech, g["tract"], best[1], round(best[0], 3),
                             "nearest connected node", n_conn])

    for k in LEVELS:
        if not open_paths:
            break
        pieces.widen(k)
        still = []
        for row, hexes, site in open_paths:
            touch = pieces.site_roots(site, k + 1)
            if any(pieces.root(c) in touch for c in hexes):
                row[9] = BAND[k]
            else:
                still.append((row, hexes, site))
        open_paths = still
    do_carrier.ring_failures = pieces.ring_failures


do_carrier.ring_failures = 0


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

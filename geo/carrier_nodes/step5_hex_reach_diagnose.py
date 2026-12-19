"""Step 5, option B: why the paths with no served route have none. READ ONLY.

It writes nothing to the database. It recomputes the connected pieces of
each carrier's served cells exactly as step5_hex_reach.py does, checks that
it reproduces every stored verdict in step5_hex_reach_tbl, and then sorts
each path with no route into one of:

    tract unattached   the tract centroid cell touches no served cell
    site unattached    the site cell touches no served cell
    both unattached    neither does
    different pieces   both touch served cells, but not the same piece

For an unattached endpoint it reports how many rings out the nearest served
cell is. It looks out to 10 rings, about 9 km, and reports anything further
as beyond 10. That is a limit on this report only; it changes no result.

It also reports how fragmented each carrier's served area is, as pieces and
the share of served cells in pieces of 10 cells or fewer.

The land area bands are the same as step5_hex_reach_report.sql, my proxy for
urban and rural, not a ruling.

Ends in one line beginning STEP 5 REACH DIAGNOSIS DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_reach_diagnose.py
"""

import csv
import io
import os
import sys
import time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach

MAX_RING = 10
BANDS = ["under 1 sq mi", "1 to 10 sq mi", "10 to 100 sq mi",
         "100 sq mi or more", "no land area"]


def not_done(reason, remedy=None):
    print("STEP 5 REACH DIAGNOSIS NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


# The shared helpers report failures through not_done; make them say this
# script's name rather than the route test's.
reach.not_done = not_done


def band(aland):
    if aland is None:
        return "no land area"
    if aland < 1:
        return "under 1 sq mi"
    if aland < 10:
        return "1 to 10 sq mi"
    if aland < 100:
        return "10 to 100 sq mi"
    return "100 sq mi or more"


def ring_distance(h3i, cell, served):
    for k in range(2, MAX_RING + 1):
        for c in h3i.grid_ring(cell, k):
            if c in served:
                return k
    return None


def ring_bucket(k):
    if k is None:
        return "beyond 10"
    if k <= 3:
        return str(k)
    if k <= 5:
        return "4 to 5"
    return "6 to 10"


RING_BUCKETS = ["2", "3", "4 to 5", "6 to 10", "beyond 10"]


def median(xs):
    if not xs:
        return ""
    s = sorted(xs)
    return s[len(s) // 2]


def table(title, header, rows):
    print()
    print(title)
    widths = [max(len(str(h)), *(len(str(r[i])) for r in rows)) if rows
              else len(str(h)) for i, h in enumerate(header)]
    print("  " + " | ".join(str(h).rjust(w) for h, w in zip(header, widths)))
    print("  " + "-+-".join("-" * w for w in widths))
    for r in rows:
        print("  " + " | ".join(str(v).rjust(w) for v, w in zip(r, widths)))


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    h3, h3i = reach.h3_ready()
    print("h3 " + h3.__version__ + " verified")
    t0 = time.time()

    n_stored = int(reach.psql(["-At", "-c",
        "SELECT count(*) FROM step5_hex_reach_tbl"],
        what="counting step5_hex_reach_tbl").strip() or 0)
    n_cands = int(reach.psql(["-At", "-c",
        "SELECT count(*) FROM step5_candidate_tbl"],
        what="counting the candidates").strip())
    if n_stored != 2 * n_cands:
        not_done("step5_hex_reach_tbl holds %d paths but %d candidates need %d"
                 % (n_stored, n_cands, 2 * n_cands),
                 "run step5_hex_reach.py first")

    stored = {}
    out = reach.psql(["-c", "\\copy (SELECT r.provider_id, r.technology, "
        "r.tract_geoid, r.which, r.how, t.aland_sqmi "
        "FROM step5_hex_reach_tbl r "
        "JOIN census_tract_tbl t ON t.tract_geoid = r.tract_geoid) "
        "TO STDOUT WITH (FORMAT csv)"], what="reading step5_hex_reach_tbl")
    for row in csv.reader(io.StringIO(out)):
        if row:
            aland = float(row[5]) if row[5] != "" else None
            stored[(int(row[0]), int(row[1]), row[2], row[3])] = (row[4], aland)
    if len(stored) != n_stored:
        not_done("read %d stored paths with a tract, expected %d"
                 % (len(stored), n_stored),
                 "a stored tract is missing from census_tract_tbl; report this")

    groups, _ = reach.load_candidates(h3i)
    print("read %d stored paths and the candidates, %.1f s"
          % (len(stored), time.time() - t0), flush=True)

    kinds = defaultdict(Counter)
    tract_rings = defaultdict(Counter)
    site_rings = defaultdict(Counter)
    tract_piece = defaultdict(list)
    site_piece = defaultdict(list)
    small_tract_piece = Counter()
    frag = Counter()
    mismatch = 0
    seen = set()

    def classify(key, pieces, served):
        nonlocal mismatch
        for tract, which, site, tcell in groups[key]:
            how, _ = reach.judge(h3i, pieces, site, tcell)
            s_how, aland = stored[(key[0], key[1], tract, which)]
            if how != s_how:
                mismatch += 1
            b = (band(aland), which)
            kinds[b]["paths"] += 1
            if how != "no route":
                continue
            kinds[b]["no route"] += 1
            tp = pieces.touching(tcell) if pieces else set()
            sp = pieces.touching(site) if pieces else set()
            if not tp and not sp:
                kinds[b]["both unattached"] += 1
            elif not tp:
                kinds[b]["tract unattached"] += 1
            elif not sp:
                kinds[b]["site unattached"] += 1
            else:
                kinds[b]["different pieces"] += 1
                ts = max(pieces.size[r] for r in tp)
                tract_piece[b].append(ts)
                site_piece[b].append(max(pieces.size[r] for r in sp))
                if ts <= 10:
                    small_tract_piece[b] += 1
            if not tp:
                tract_rings[b][ring_bucket(ring_distance(h3i, tcell, served))] += 1
            if not sp:
                site_rings[b][ring_bucket(ring_distance(h3i, site, served))] += 1

    for key, cells in reach.stream_served(groups):
        pieces = reach.Pieces(h3i, cells)
        frag["served cells"] += len(cells)
        frag["pieces"] += len(pieces.size)
        frag["single cell pieces"] += sum(1 for v in pieces.size.values() if v == 1)
        frag["cells in pieces of 10 or fewer"] += sum(
            v for v in pieces.size.values() if v <= 10)
        classify(key, pieces, cells)
        seen.add(key)
    for key in sorted(set(groups) - seen):
        classify(key, None, set())

    if mismatch:
        not_done("%d paths came out differently from step5_hex_reach_tbl, so "
                 "this diagnosis would not describe the stored result"
                 % mismatch, "report this line")
    print("every one of %d stored verdicts reproduced, %.1f min"
          % (len(stored), (time.time() - t0) / 60.0), flush=True)

    keys = [(bd, w) for bd in BANDS for w in ("nearest", "second")
            if kinds[(bd, w)]["paths"]]

    table("WHY NO ROUTE. Paths with no served route, by what stops them.",
          ["land area", "which", "paths", "no route", "tract unattached",
           "site unattached", "both unattached", "different pieces"],
          [[bd, w, kinds[(bd, w)]["paths"], kinds[(bd, w)]["no route"],
            kinds[(bd, w)]["tract unattached"], kinds[(bd, w)]["site unattached"],
            kinds[(bd, w)]["both unattached"], kinds[(bd, w)]["different pieces"]]
           for bd, w in keys])

    table("UNATTACHED TRACT CENTROIDS. Rings out to the nearest served cell, "
          "about 0.97 km per ring.",
          ["land area", "which"] + RING_BUCKETS,
          [[bd, w] + [tract_rings[(bd, w)][r] for r in RING_BUCKETS]
           for bd, w in keys])

    table("UNATTACHED SITES. Rings out to the nearest served cell.",
          ["land area", "which"] + RING_BUCKETS,
          [[bd, w] + [site_rings[(bd, w)][r] for r in RING_BUCKETS]
           for bd, w in keys])

    table("DIFFERENT PIECES. Size in cells of the largest piece each end "
          "touches, median, and how many tract pieces are 10 cells or fewer.",
          ["land area", "which", "paths", "median tract piece",
           "median site piece", "tract piece 10 or fewer"],
          [[bd, w, len(tract_piece[(bd, w)]), median(tract_piece[(bd, w)]),
            median(site_piece[(bd, w)]), small_tract_piece[(bd, w)]]
           for bd, w in keys])

    sc = frag["served cells"]
    table("FRAGMENTATION of the served cells of the carriers with candidates.",
          ["served cells", "pieces", "single cell pieces",
           "cells in pieces of 10 or fewer", "pct of served cells"],
          [[sc, frag["pieces"], frag["single cell pieces"],
            frag["cells in pieces of 10 or fewer"],
            "%.1f" % (100.0 * frag["cells in pieces of 10 or fewer"] / sc)
            if sc else ""]])

    print()
    print("STEP 5 REACH DIAGNOSIS DONE: read only, nothing was written, "
          "%.1f min" % ((time.time() - t0) / 60.0))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was written; rerun the same command")

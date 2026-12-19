"""Step 5: how often the served hexagons of one tract would go to different
nodes. A MEASUREMENT. READ ONLY: it writes nothing to the database.

WHY, boris 2026-11-30: "Per tract is correct. Different hexagons inside a
tract may be served by different nodes (rarely). Measure the incidence."

TERMS
    pair      one carrier, one technology, one census tract, a step 4 row.
              Only placed pairs are measured, those with a node in range.
    node      a site of that carrier and technology that step 4 could have
              chosen for the pair: the same source as the step 4 nearest,
              ITDK node or OSM exchange building, within 160.9344 km of the
              tract centroid.
    tract node  the node the pair gets under option C: the nearest node, from
              the tract centroid, that any of the tract's served hexagons
              connects to; the step 4 nearest node when none connects. For
              the step 5 candidates this is step5_hex_area_all_tbl, for the
              rest step5_hex_area_noncand_tbl, and this script STOPS if it
              does not reproduce both exactly.
    hexagon node  the same choice made for one served hexagon on its own:
              the nearest node, from the hexagon centre, that the hexagon
              connects to; none if it connects to none.

WHAT IT COUNTS, per pair:
    one node            every hexagon connects, and every hexagon node is the
                        tract node
    different nodes     at least one hexagon connects to a node other than
                        the tract node. Split into those where that node is
                        within the minimum separation of the tract node, so
                        that the two are plausibly one facility, and those
                        further apart.
    partly unconnected  no hexagon has a different node, but some connect to
                        no node
    none connects       no hexagon connects to any node
    no served hexagon   the tract has no served hexagon at all; the coverage
                        build found none of these on boris's data
and the share of the tract's served locations in the hexagons concerned.

Ends in one line beginning STEP 5 SPLIT MEASURE DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_split_measure.py
"""

import os
import sys
import time
from collections import Counter, defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach
import step5_hex_area as area

BANDS = ["under 1 sq mi", "1 to 10 sq mi", "10 to 100 sq mi",
         "100 sq mi or more", "no land area"]
KINDS = ["no served hexagon", "one node", "different nodes, within min separation",
         "different nodes, further apart", "partly unconnected",
         "none connects"]


def not_done(reason, remedy=None):
    print("STEP 5 SPLIT MEASURE NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done
area.not_done = not_done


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


def table(title, header, rows):
    print()
    print(title)
    widths = [max([len(str(h))] + [len(str(r[i])) for r in rows])
              for i, h in enumerate(header)]
    print("  " + " | ".join(str(h).rjust(w) for h, w in zip(header, widths)))
    print("  " + "-+-".join("-" * w for w in widths))
    for r in rows:
        print("  " + " | ".join(str(v).rjust(w) for v, w in zip(r, widths)))


def pct(a, b):
    return "%.2f" % (100.0 * a / b) if b else ""


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    h3, h3i = reach.h3_ready()
    print("h3 " + h3.__version__ + " verified")
    t0 = time.time()

    missing = reach.psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('step4_osm_tbl'), "
        "('census_tract_tbl'), ('provider_tech_site_osm_tbl'), "
        "('carrier_hex_tract_tbl'), ('step5_hex_area_all_tbl'), "
        "('step5_hex_area_noncand_tbl'), ('step5_config_tbl')) AS v(n) "
        "WHERE to_regclass(v.n) IS NULL"], what="checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run step5_hex_area.py and step5_hex_area_noncand.py first")
    min_sep = float(reach.psql(["-At", "-c",
        "SELECT min_separation_km FROM step5_config_tbl "
        "ORDER BY config_id DESC LIMIT 1"], what="reading the config").strip())

    rows = area.copy_out(
        "SELECT s.provider_id, s.technology, s.tract_geoid, t.lat, t.lon, "
        "t.aland_sqmi, s.site_key, s.site_source, "
        "coalesce(a.site_key, n.any_node_site_key) "
        "FROM step4_osm_tbl s "
        "JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid "
        "LEFT JOIN step5_hex_area_all_tbl a ON a.provider_id = s.provider_id "
        "AND a.technology = s.technology AND a.tract_geoid = s.tract_geoid "
        "LEFT JOIN step5_hex_area_noncand_tbl n ON n.provider_id = s.provider_id "
        "AND n.technology = s.technology AND n.tract_geoid = s.tract_geoid "
        "WHERE s.site_key IS NOT NULL",
        "reading the placed pairs")
    groups = {}
    no_stored = 0
    for r in rows:
        if r[8] == "":
            no_stored += 1
            continue
        groups.setdefault((int(r[0]), int(r[1])), []).append({
            "tract": r[2], "lat": float(r[3]), "lon": float(r[4]),
            "aland": float(r[5]) if r[5] != "" else None,
            "near_key": int(r[6]), "near_source": r[7],
            "stored": int(r[8])})
    if no_stored:
        not_done("%d placed pairs have no stored option C node, so the "
                 "option C tables are out of date with step 4" % no_stored,
                 "rerun step5_hex_area.py and step5_hex_area_noncand.py")
    n_pairs = sum(len(v) for v in groups.values())

    keys = ",".join("(%d,%d)" % k for k in sorted(groups))
    nodes = {}
    for r in area.copy_out(
            "SELECT provider_id, technology, site_key, lat, lon, source "
            "FROM provider_tech_site_osm_tbl WHERE (provider_id, technology) "
            "IN (VALUES " + keys + ")", "reading the carrier nodes"):
        nodes.setdefault((int(r[0]), int(r[1])), []).append(
            (int(r[2]), float(r[3]), float(r[4]),
             h3i.latlng_to_cell(float(r[3]), float(r[4]), 8), r[5]))
    print("read %d placed pairs in %d provider and technology pairs, min "
          "separation %.3f km, %.1f s" % (n_pairs, len(groups), min_sep,
                                          time.time() - t0), flush=True)

    stats = {"pairs": defaultdict(Counter), "locs": defaultdict(Counter),
             "moved_locs": defaultdict(Counter), "extra_km": [],
             "why": Counter(),
             "mismatch": 0}
    seen = set()
    last = time.time()
    for key, cells, tract_cells in area.stream(h3i, groups):
        do_carrier(h3i, key, groups[key], nodes.get(key, []), cells,
                   tract_cells, min_sep, stats)
        seen.add(key)
        if time.time() - last >= 10:
            print("%d of %d provider and technology pairs, %.1f min so far"
                  % (len(seen), len(groups), (time.time() - t0) / 60.0),
                  flush=True)
            last = time.time()
    for key in sorted(set(groups) - seen):
        do_carrier(h3i, key, groups[key], nodes.get(key, []), set(), {},
                   min_sep, stats)

    if stats["mismatch"]:
        not_done("%d pairs got a different tract node here than the stored "
                 "option C result, so this would not measure the result in "
                 "use" % stats["mismatch"], "report this line")
    total = sum(sum(c.values()) for c in stats["pairs"].values())
    if total != n_pairs:
        not_done("classified %d pairs of %d" % (total, n_pairs),
                 "report this line")
    print("every one of %d tract nodes reproduced, %.1f min"
          % (n_pairs, (time.time() - t0) / 60.0))

    bands = [b for b in BANDS if stats["pairs"][b]]
    all_p = Counter()
    all_l = Counter()
    all_m = Counter()
    for b in bands:
        all_p.update(stats["pairs"][b])
        all_l.update(stats["locs"][b])
        all_m.update(stats["moved_locs"][b])

    table("PAIRS, by what their served hexagons do.",
          ["land area", "pairs"] + KINDS,
          [[b, sum(stats["pairs"][b].values())]
           + [stats["pairs"][b][k] for k in KINDS] for b in bands]
          + [["all", sum(all_p.values())] + [all_p[k] for k in KINDS]])

    table("PERCENT OF PAIRS.",
          ["land area"] + KINDS,
          [[b] + [pct(stats["pairs"][b][k], sum(stats["pairs"][b].values()))
                  for k in KINDS] for b in bands]
          + [["all"] + [pct(all_p[k], sum(all_p.values())) for k in KINDS]])

    table("SERVED LOCATIONS in hexagons whose own node differs from the "
          "tract node, or that connect to no node, against all served "
          "locations of placed pairs.",
          ["land area", "all locations", "different node, within min sep",
           "different node, further", "pct further", "connect to none",
           "pct none"],
          [[b, stats["locs"][b]["all"],
            stats["moved_locs"][b]["near"], stats["moved_locs"][b]["far"],
            pct(stats["moved_locs"][b]["far"], stats["locs"][b]["all"]),
            stats["moved_locs"][b]["none"],
            pct(stats["moved_locs"][b]["none"], stats["locs"][b]["all"])]
           for b in bands]
          + [["all", all_l["all"], all_m["near"], all_m["far"],
              pct(all_m["far"], all_l["all"]), all_m["none"],
              pct(all_m["none"], all_l["all"])]])

    if stats["why"]:
        table("HEXAGONS with a different node further than the minimum "
              "separation away, by why their node differs.",
              ["why", "hexagons"],
              [[k, v] for k, v in sorted(stats["why"].items())])
    ek = sorted(stats["extra_km"])
    if ek:
        table("For those hexagons: km from the hexagon to its own node minus "
              "km to the tract node. Positive means its own node is further.",
              ["hexagons", "min", "median", "p90", "max"],
              [[len(ek), "%.1f" % ek[0], "%.1f" % ek[len(ek) // 2],
                "%.1f" % ek[min(len(ek) - 1, int(len(ek) * 0.9))],
                "%.1f" % ek[-1]]])

    print()
    print("STEP 5 SPLIT MEASURE DONE: read only, nothing was written, "
          "%.1f min" % ((time.time() - t0) / 60.0))


def do_carrier(h3i, key, pairs, nodes, cells, tract_cells, min_sep, stats):
    pieces = area.Pieces(h3i, cells)
    node_by_root = {}
    where = {}
    for (skey, slat, slon, scell, ssource) in nodes:
        where[skey] = (slat, slon)
        for r in pieces.site_roots(scell, 1):
            node_by_root.setdefault(r, []).append((skey, slat, slon, ssource))

    for g in pairs:
        b = band(g["aland"])
        hexes = tract_cells.get(g["tract"], [])
        cache = {}

        def eligible(root):
            if root not in cache:
                out = []
                for (skey, slat, slon, ssource) in node_by_root.get(root, []):
                    if ssource != g["near_source"]:
                        continue
                    if area.km(g["lat"], g["lon"], slat, slon) > area.RANGE_KM:
                        continue
                    out.append((skey, slat, slon))
                cache[root] = out
            return cache[root]

        roots = [pieces.root(c) for c, _ in hexes]
        best = None
        for r in set(roots):
            for (skey, slat, slon) in eligible(r):
                d = area.km(g["lat"], g["lon"], slat, slon)
                if best is None or (d, skey) < best:
                    best = (d, skey)
        tract_node = best[1] if best else g["near_key"]
        if tract_node != g["stored"]:
            stats["mismatch"] += 1

        n_near = n_far = n_none = 0
        for (c, locs), r in zip(hexes, roots):
            stats["locs"][b]["all"] += locs
            el = eligible(r)
            if not el:
                n_none += 1
                stats["moved_locs"][b]["none"] += locs
                continue
            if len(el) == 1:
                hnode, hlat, hlon = el[0]
                if hnode == tract_node:
                    continue
                clat, clon = h3i.cell_to_latlng(c)
                hd = area.km(clat, clon, hlat, hlon)
            else:
                clat, clon = h3i.cell_to_latlng(c)
                hd, hnode = min((area.km(clat, clon, la, lo), sk)
                                for (sk, la, lo) in el)
                if hnode == tract_node:
                    continue
            tl = where[tract_node]
            hl = where[hnode]
            if area.km(tl[0], tl[1], hl[0], hl[1]) <= min_sep:
                n_near += 1
                stats["moved_locs"][b]["near"] += locs
            else:
                n_far += 1
                stats["moved_locs"][b]["far"] += locs
                stats["extra_km"].append(
                    hd - area.km(clat, clon, tl[0], tl[1]))
                if any(sk == tract_node for (sk, _, _) in el):
                    stats["why"]["connects to the tract node too, another node is nearer"] += 1
                else:
                    stats["why"]["does not connect to the tract node"] += 1

        if not hexes:
            kind = "no served hexagon"
        elif n_none == len(hexes):
            kind = "none connects"
        elif n_far:
            kind = "different nodes, further apart"
        elif n_near:
            kind = "different nodes, within min separation"
        elif n_none:
            kind = "partly unconnected"
        else:
            kind = "one node"
        stats["pairs"][b][kind] += 1


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was written; rerun the same command")

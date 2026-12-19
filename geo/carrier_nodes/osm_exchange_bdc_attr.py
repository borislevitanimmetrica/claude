"""Attribute OSM exchange buildings that no name matched to the carrier that
files DSL around them in the BDC. boris 2026-11-30: agreed.

WHY. Only 1,732 of the 8,417 telecom=exchange features in the OSM extract
are attributed to a carrier, because attribution was by the operator or name
tag and most buildings carry neither. In Omaha five exchange buildings with
no tag at all lie within 12 km of the three CenturyLink buildings OSM does
name. A telephone exchange is the local carrier's; the local carrier is the
one that files copper, technology 10, around it.

THE RULE, for every kept telecom=exchange feature that osm_carrier_tbl does
not attribute:
  1. The carriers that file technology 10 in the building's own H3
     resolution 8 cell, from carrier_hex_tbl.
  2. If none files there, the carriers that file it in the six cells around
     it, about 1 km.
  Exactly one carrier: the building is attributed to it, for DSL only. A
  DSL CO need not carry fibre (boris: the Brookline CO serves only DSL), so
  no broadband technology is inferred. Two or more, or none: not
  attributed, and the reason is recorded.

CABLE AND FIBRE, boris 2026-12-03: copper is minor; a building is also
attributed, for broadband, to EVERY carrier filing cable or fibre, 40 or
50, in its cell, else in the six cells around it, since carriers share
buildings to interconnect.

WHAT IT WRITES, all derived: osm_exchange_cell_tbl, the cells of each
building; osm_exchange_bdc_attr_tbl, one row per building with the DSL
outcome; osm_exchange_bdc_bb_tbl, one row per building and cable or fibre
carrier. Nothing else changes.

Ends in one line beginning BDC ATTRIBUTION DONE or NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/osm_exchange_bdc_attr.py
"""

import csv
import os
import shutil
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import step5_hex_reach as reach

HERE = os.path.dirname(os.path.abspath(__file__))
SQL = os.path.join(HERE, "osm_exchange_bdc_attr.sql")
NL = chr(10)

DDL = """
DROP TABLE IF EXISTS osm_exchange_cell_tbl;
CREATE TABLE osm_exchange_cell_tbl (
    osm_id     text     NOT NULL,
    h3_res8_id text     NOT NULL,
    ring       smallint NOT NULL,
    PRIMARY KEY (osm_id, h3_res8_id),
    CHECK (ring IN (0, 1)));
COMMENT ON TABLE osm_exchange_cell_tbl IS
'The H3 resolution 8 cell of each unattributed OSM exchange building, ring 0, and the six around it, ring 1. Built by osm_exchange_bdc_attr.py.';
"""


def not_done(reason, remedy=None):
    print("BDC ATTRIBUTION NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


reach.not_done = not_done


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    h3, h3i = reach.h3_ready()
    missing = reach.psql(["-At", "-c",
        "SELECT string_agg(n, ', ') FROM (VALUES ('osm_exchange_stage_tbl'), "
        "('osm_feature_keep_tbl'), ('osm_carrier_tbl'), ('carrier_hex_tbl'), "
        "('h3_coverage_done_tbl'), ('bdc_source_file_tbl'), ('brand_tech_tbl')) "
        "AS v(n) WHERE to_regclass(v.n) IS NULL"], what="checking the tables").strip()
    if missing:
        not_done("these are missing: " + missing,
                 "run osm_fill_holes.sql and h3_coverage_build.sql first")
    done, files = reach.psql(["-At", "-F", ",", "-c",
        "SELECT (SELECT count(*) FROM h3_coverage_done_tbl), "
        "(SELECT count(*) FROM bdc_source_file_tbl)"],
        what="checking the coverage build").strip().split(",")
    if done != files:
        not_done("h3_coverage_build.sql is incomplete, %s of %s files" % (done, files),
                 "rerun it; it resumes")
    clash = reach.psql(["-At", "-c",
        "SELECT string_agg(c.relname, ', ') FROM pg_class c JOIN pg_namespace n "
        "ON n.oid = c.relnamespace AND n.nspname = current_schema() "
        "WHERE c.relname IN ('osm_exchange_cell_tbl', 'osm_exchange_bdc_attr_tbl', 'osm_exchange_bdc_bb_tbl') "
        "AND coalesce(obj_description(c.oid, 'pg_class'), '') "
        "NOT LIKE '%Built by osm_exchange_bdc_attr.py.%'"],
        what="checking the output tables").strip()
    if clash:
        not_done("these tables already exist and were not built by this program: "
                 + clash + ". NOTHING WAS DROPPED",
                 "tell me what they are before anything replaces them")

    rows = []
    out = reach.psql(["-At", "-F", ",", "-c",
        "SELECT s.osm_id, min(s.lat), min(s.lon) FROM osm_exchange_stage_tbl s "
        "JOIN osm_feature_keep_tbl k ON k.osm_id = s.osm_id AND k.is_kept "
        "WHERE btrim(coalesce(s.telecom, '')) = 'exchange' "
        "AND s.lat IS NOT NULL AND s.lon IS NOT NULL "
        "AND NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = s.osm_id) "
        "GROUP BY s.osm_id ORDER BY s.osm_id"], what="reading the buildings")
    n = 0
    for ln in out.splitlines():
        if not ln.strip():
            continue
        osm_id, lat, lon = ln.split(",")
        c = h3.latlng_to_cell(float(lat), float(lon), 8)
        rows.append([osm_id, c, 0])
        for nb in h3.grid_ring(c, 1):
            rows.append([osm_id, nb, 1])
        n += 1
    print("%d kept exchange buildings no name attributes" % n, flush=True)

    tmp = tempfile.mkdtemp(prefix="bdc_attr_")
    try:
        path = os.path.join(tmp, "cells.csv")
        with open(path, "w", newline="") as fh:
            csv.writer(fh, lineterminator=NL).writerows(rows)
        reach.psql(["-1", "-c", DDL,
                    "-c", "\\copy osm_exchange_cell_tbl (osm_id, h3_res8_id, ring) "
                          "FROM '" + path + "' WITH (FORMAT csv)",
                    "-f", SQL], what="building the attribution, osm_exchange_bdc_attr.sql")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.stdout.write(reach.psql(["-P", "pager=off", "-c",
        "SELECT outcome, count(*) AS buildings FROM osm_exchange_bdc_attr_tbl "
        "GROUP BY 1 ORDER BY 1",
        "-c", "SELECT a.provider_id, min(b.brand_name) AS a_brand, count(DISTINCT a.osm_id) AS buildings "
              "FROM osm_exchange_bdc_attr_tbl a LEFT JOIN brand_tech_tbl b "
              "ON b.provider_id = a.provider_id AND b.technology = 10 "
              "WHERE a.provider_id IS NOT NULL GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 25",
        "-c", "SELECT 'cable or fibre' AS attribution, count(DISTINCT osm_id) AS buildings, "
              "count(*) AS building_carriers, count(DISTINCT osm_id) FILTER (WHERE ring = 0) AS by_own_cell, "
              "count(DISTINCT osm_id) FILTER (WHERE ring = 1) AS by_cells_around FROM osm_exchange_bdc_bb_tbl",
        "-c", "SELECT carriers, count(*) AS buildings FROM (SELECT osm_id, count(*) AS carriers "
              "FROM osm_exchange_bdc_bb_tbl GROUP BY 1) t GROUP BY 1 ORDER BY 1",
        "-c", "SELECT b.provider_id, (SELECT min(c.brand_name) FROM bdc_carrier_tbl c WHERE c.provider_id = b.provider_id) "
              "AS a_brand, count(*) AS buildings FROM osm_exchange_bdc_bb_tbl b GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 25"],
        what="reporting the attribution"))
    print("BDC ATTRIBUTION DONE: %d buildings in osm_exchange_bdc_attr_tbl; nothing "
          "else changed" % n)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

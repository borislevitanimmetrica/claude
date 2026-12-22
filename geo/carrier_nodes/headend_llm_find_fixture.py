"""Write SQL for the headend_llm_find.py check to standard output. Needs the
h3 library. Loaded after carrier_node_merge_fixture.sql and a merge, whose
carriers it uses: 1 (P1 Cable 40, P1 DSL 10, P1 Fiber 50; ASNs 101, 102,
103) and 2 (P2 40; ASN 201). The SQL refuses to run outside osm_dedupe_test.

RANGES with no node, ip_node_range_tbl and ip2city_dbiplite_probe_tbl:
  carrier 1, Springfield IL   three within building_max_km() or 25 km, one
                              spelled springfield, one of carriers 1 and 2;
                              plus one placed and one with no city, not used
  carrier 2, St. Louis MO     one spelled St. Louis, one Saint Louis: one
                              congregation
ROUTERS, itdk_lasthop_node_tbl and itdk_lasthop_name_tbl:
  N1 carrier 1  CLLI spfdil, nodes.geo Springfield IL   joins Springfield
  N2 carrier 2  hoiho place Peoria IL                   routers alone
  N3 carrier 1  hoiho place Newton MA, where carrier 1 has a building: not asked
  N4 carrier 1  CLLI chcgil, nodes.geo region WI        state differs, not used
  N5 carrier 1  no name, nodes.geo Decatur IL           only with --routers all
  N6 carrier 1  nodes.geo country CA                    not in the US
  N7 carrier 1  CLLI spfdil, no nodes.geo region        joins Springfield by
                                                        the rate centre of
                                                        clli_site_tbl
FILINGS, carrier_hex_tbl, at the points census_geocoder_mock.py gives:
  100 Good St     carrier 1, 40 and 50, its own cell
  500 Bare St     carrier 2 only, 10: carrier 1 files nothing there
  600 Phone Ave   carrier 2, 40, one cell away only: ring 1
  700 Fiber Way   carrier 2, 40, its own cell
  1010 Pine St    carrier 2, 40, its own cell; not on the Census mock, found
                  by its Nominatim stand in
  750 Edge Rd     carrier 2, 40, its own cell, 45 km from the St. Louis
                  ranges: accepted under fibre_reach_max_km(), 80 km, and
                  rejected under the 25 km first proposed
  800 Kiro St     carrier 1, 10, its own cell
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
try:
    import h3
except ImportError:
    sys.exit("headend_llm_find_fixture: the h3 library is not installed")
from census_geocoder_mock import ADDRESSES


def cell(address):
    la, lo = ADDRESSES[address][:2]
    return h3.latlng_to_cell(la, lo, 8)


phone = sorted(h3.grid_ring(cell("600 PHONE AVE, PEORIA, IL"), 1))[0]
hexes = [(1, 40, cell("100 GOOD ST, SPRINGFIELD, IL 62701")), (1, 50, cell("100 GOOD ST, SPRINGFIELD, IL 62701")),
         (2, 10, cell("500 BARE ST, SPRINGFIELD, IL")), (2, 40, phone),
         (2, 40, cell("700 FIBER WAY, ST. LOUIS, MO 63101")), (1, 10, cell("800 KIRO ST, URBANA, IL 61801")),
         (2, 40, cell("750 EDGE RD, ST. LOUIS, MO")), (2, 40, h3.latlng_to_cell(38.6282, -90.1955, 8))]
NO2 = "no node of the carrier within building_max_km()"
NO25 = "no node of the carrier within 25 km"
ranges = [("10.20.0.0/24", "{1}", NO2, 39.800, -89.650, "Springfield", "IL"),
          ("10.20.1.0/24", "{1}", NO2, 39.802, -89.652, "Springfield", "IL"),
          ("10.20.2.0/24", "{1}", NO25, 39.798, -89.648, "Springfield", "IL"),
          ("10.20.3.0/24", "{1}", "placed", 39.800, -89.650, "Springfield", "IL"),
          ("10.20.4.0/24", "{1}", NO2, 39.800, -89.650, "", "IL"),
          ("10.20.5.0/24", "{1}", NO2, 39.900, -89.700, "springfield", "IL"),
          ("10.20.7.0/24", "{1,2}", NO2, 39.800, -89.650, "Springfield", "IL"),
          ("10.21.0.0/24", "{2}", NO2, 38.630, -90.190, "St. Louis", "MO"),
          ("10.21.1.0/24", "{2}", NO25, 38.632, -90.195, "Saint Louis", "MO")]
nodes = [("N1", 103, "US", "IL", "Springfield"), ("N2", 201, "US", "IL", "Peoria"),
         ("N3", 101, "US", "MA", "Newton"), ("N4", 102, "US", "WI", "Milwaukee"),
         ("N5", 101, "US", "IL", "Decatur"), ("N6", 101, "CA", "ON", "Toronto"), ("N7", 103, "US", "", "")]
names = [("198.51.110.1", "N1", "ae1.spfdil01.p1.example", "clli", "spfdil", None, None, "clli code, needs clli_resolve"),
         ("198.51.110.2", "N2", "xe1.peoria.il.p2.example", "place", "peoria", "Peoria", "IL", "located"),
         ("198.51.110.3", "N3", "xe1.newton.ma.p1.example", "place", "newton", "Newton", "MA", "located"),
         ("198.51.110.4", "N4", "ae1.chcgil01.p1.example", "clli", "chcgil", None, None, "clli code, needs clli_resolve"),
         ("198.51.110.5", "N5", "host.p1.example", None, None, None, None, "no rule for this domain"),
         ("198.51.110.7", "N7", "ae2.spfdil02.p1.example", "clli", "spfdil", None, None, "clli code, needs clli_resolve")]


def q(v):
    return "NULL" if v is None else "'" + str(v).replace("'", "''") + "'"


out = ["DO $guard$ BEGIN IF current_database() <> 'osm_dedupe_test' THEN "
       "RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.'; END IF; END $guard$;"]
out.append("CREATE TABLE IF NOT EXISTS carrier_hex_tbl (provider_id integer NOT NULL, "
           "technology smallint NOT NULL, h3_res8_id text NOT NULL, footprint_source text NOT NULL);")
out.append("INSERT INTO carrier_hex_tbl VALUES " + ", ".join("(%d, %d, '%s', 'native')" % h for h in hexes) + ";")
out.append("ALTER TABLE ip2city_dbiplite_probe_tbl ADD COLUMN IF NOT EXISTS lat double precision, "
           "ADD COLUMN IF NOT EXISTS lon double precision, ADD COLUMN IF NOT EXISTS mobile_transit varchar(1), "
           "ADD COLUMN IF NOT EXISTS city text, ADD COLUMN IF NOT EXISTS state_code text;")
out.append("INSERT INTO ip2city_dbiplite_probe_tbl (network, mobile_transit, lat, lon, city, state_code) VALUES "
           + ", ".join("('%s', 'f', %r, %r, %s, '%s')" % (r[0], r[3], r[4], q(r[5]), r[6]) for r in ranges) + ";")
out.append("CREATE TABLE ip_node_range_tbl (network cidr PRIMARY KEY, carriers integer[], outcome text, "
           "lat double precision, lon double precision);")
out.append("COMMENT ON TABLE ip_node_range_tbl IS 'fixture. Built by step6_ip_node.sql.';")
out.append("INSERT INTO ip_node_range_tbl VALUES "
           + ", ".join("('%s', '%s', '%s', %r, %r)" % r[:5] for r in ranges) + ";")
out.append("CREATE TABLE itdk_lasthop_node_tbl (node_id text PRIMARY KEY, asn bigint NOT NULL, continent text, "
           "country text, region text, city text, lat double precision, lon double precision, method text);")
out.append("COMMENT ON TABLE itdk_lasthop_node_tbl IS 'fixture. Built by itdk_lasthop_load.py.';")
out.append("INSERT INTO itdk_lasthop_node_tbl VALUES "
           + ", ".join("('%s', %d, 'NA', '%s', '%s', '%s', 40.0, -89.0, 'maxmind')" % n for n in nodes) + ";")
out.append("CREATE TABLE itdk_lasthop_name_tbl (address inet PRIMARY KEY, node_id text NOT NULL, hostname text NOT NULL, "
           "hint_type text, code text, place text, st text, status text NOT NULL);")
out.append("COMMENT ON TABLE itdk_lasthop_name_tbl IS 'fixture. Built by itdk_router_names_load.py.';")
out.append("INSERT INTO itdk_lasthop_name_tbl VALUES "
           + ", ".join("(" + ", ".join(q(v) for v in n) + ")" for n in names) + ";")
out.append("CREATE TABLE clli_site_tbl (clli6 text NOT NULL, clli_full text NOT NULL, rate_centre text, region text, "
           "source text NOT NULL, PRIMARY KEY (clli6, clli_full));")
out.append("INSERT INTO clli_site_tbl VALUES ('spfdil', 'SPFDILSG01T', 'SPRINGFIELD', 'IL', 'fixture');")
sys.stdout.write(chr(10).join(out) + chr(10))

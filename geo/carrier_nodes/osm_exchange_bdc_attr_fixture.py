"""Write SQL for the osm_exchange_bdc_attr.py check to standard output.
Needs the h3 library. The SQL refuses to run outside osm_dedupe_test.

Buildings on latitude 41.26, each 10 km apart, and what each must give:
    x1  one DSL filer, provider 1, in its own cell        a. attributed to 1
    x2  none in its cell, provider 2 in a neighbour       b. attributed to 2
    x3  providers 1 and 3 in its own cell                 c. not attributed
    x4  none in its cell, providers 1 and 2 around it     d. not attributed
    x5  nothing anywhere                                  e. not attributed
    x6  provider 1 in its cell, but attributed by name    absent
    x7  provider 1 in its cell, but a dropped duplicate   absent
    x8  provider 4 in its cell for fibre only, 50         e. not attributed
                                                          for DSL; for
                                                          broadband, to 4
    x9  cable 5 and fibre 6 in its cell, fibre 7 around   broadband 5 and 6
    x10 fibre 7 only around it                            broadband 7
"""

import sys

try:
    import h3
except ImportError:
    sys.exit("osm_exchange_bdc_attr_fixture: the h3 library is not installed")

LAT = 41.26
pts = {"x%d" % i: (LAT, -96.0 + 0.12 * i) for i in range(1, 11)}
cell = {k: h3.latlng_to_cell(la, lo, 8) for k, (la, lo) in pts.items()}
ring = {k: sorted(h3.grid_ring(c, 1)) for k, c in cell.items()}

hexes = [(1, 10, cell["x1"]), (2, 10, ring["x2"][0]),
         (1, 10, cell["x3"]), (3, 10, cell["x3"]),
         (1, 10, ring["x4"][0]), (2, 10, ring["x4"][3]),
         (1, 10, cell["x6"]), (1, 10, cell["x7"]), (4, 50, cell["x8"]),
         (5, 40, cell["x9"]), (6, 50, cell["x9"]), (7, 50, ring["x9"][2]), (7, 50, ring["x10"][4])]

out = ["DO $guard$ BEGIN IF current_database() <> 'osm_dedupe_test' THEN "
       "RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was "
       "changed.'; END IF; END $guard$;"]
out.append("CREATE TABLE IF NOT EXISTS osm_feature_keep_tbl (osm_id text, is_kept boolean, reason text);")
out.append("CREATE TABLE IF NOT EXISTS osm_carrier_tbl (osm_id text, provider_id integer, brand_name text);")
out.append("CREATE TABLE IF NOT EXISTS carrier_hex_tbl (provider_id integer NOT NULL, "
           "technology smallint NOT NULL, h3_res8_id text NOT NULL, footprint_source text NOT NULL);")
out.append("CREATE TABLE IF NOT EXISTS h3_coverage_done_tbl (source_file_id smallint PRIMARY KEY, "
           "rows_in_file bigint NOT NULL, seconds numeric NOT NULL, done_at timestamptz NOT NULL DEFAULT now());")
out.append("INSERT INTO bdc_source_file_tbl (source_file_id, source_file, row_count) "
           "VALUES (1, 'fixture.zip', 1) ON CONFLICT DO NOTHING;")
out.append("INSERT INTO h3_coverage_done_tbl (source_file_id, rows_in_file, seconds) "
           "SELECT source_file_id, 1, 0 FROM bdc_source_file_tbl ON CONFLICT DO NOTHING;")
out.append("INSERT INTO osm_exchange_stage_tbl (osm_id, lon, lat, operator, name, ref, telecom, building) VALUES "
           + ", ".join("('%s', %r, %r, '', '', '', 'exchange', 'yes')" % (k, lo, la)
                       for k, (la, lo) in sorted(pts.items())) + ";")
out.append("INSERT INTO osm_feature_keep_tbl VALUES "
           + ", ".join("('%s', %s, 'x')" % (k, "false" if k == "x7" else "true")
                       for k in sorted(pts)) + ";")
out.append("INSERT INTO osm_carrier_tbl VALUES ('x6', 1, 'P1 DSL');")
out.append("INSERT INTO carrier_hex_tbl VALUES "
           + ", ".join("(%d, %d, '%s', 'native')" % h for h in hexes) + ";")
out.append("INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES "
           "(1, 'P1 DSL', 10), (2, 'P2 Phone', 10), (2, 'P2 Rural', 10), (3, 'P3', 10), (4, 'P4', 50), "
           "(5, 'P5', 40), (6, 'P6', 50), (7, 'P7', 50);")
sys.stdout.write(chr(10).join(out) + chr(10))

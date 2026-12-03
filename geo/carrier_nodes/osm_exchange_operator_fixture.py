"""Write SQL adding the osm_exchange_operator.py cases to the suite 12
database, after osm_exchange_bdc_attr_fixture.py. Needs the h3 library. The
SQL refuses to run outside osm_dedupe_test.

Buildings on latitude 41.40, 0.12 degrees of longitude apart, at longitudes
none of the bdc fixture buildings uses, since the mock LLM answers by it:
    w101  DSL filers 1 and 3 in its cell; Nominatim operator P3 Telco
          accepted, carrier 3
    a204  DSL filers 1 and 3, fibre filer 1; Nominatim operator Acme
          Telephone rejected, telephone being a generic word, though carrier
          3 is also P3 Telephone; the LLM names P1 DSL and P3, both accepted,
          carrier 1 with technologies 10 and 50
    w103  DSL filers 2 and 3; Nominatim has no such object; the LLM does
          not know
    a211  only a fibre filer, 4; Nominatim name P4 Fiber Hub accepted
    w106  no filer; the LLM names P1 DSL, rejected
    w107  one DSL filer, 2: the BDC rule attributes it, so it is not asked
    n108  DSL filers 1 and 3; Nominatim has no tags; the LLM names
          Unrelated Telco, rejected
"""

import sys

try:
    import h3
except ImportError:
    sys.exit("osm_exchange_operator_fixture: the h3 library is not installed")

LAT = 41.40
pts = {"w101": -95.94, "a204": -95.82, "w103": -95.70, "a211": -95.58, "w106": -95.46,
       "w107": -95.34, "n108": -95.22}
cell = {k: h3.latlng_to_cell(LAT, lo, 8) for k, lo in pts.items()}
hexes = [(1, 10, "w101"), (3, 10, "w101"), (1, 10, "a204"), (3, 10, "a204"), (1, 50, "a204"),
         (2, 10, "w103"), (3, 10, "w103"), (4, 50, "a211"), (2, 10, "w107"), (1, 10, "n108"),
         (3, 10, "n108")]
out = ["DO $guard$ BEGIN IF current_database() <> 'osm_dedupe_test' THEN RAISE EXCEPTION "
       "'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.'; END IF; END $guard$;"]
out.append("INSERT INTO osm_exchange_stage_tbl (osm_id, lon, lat, operator, name, ref, telecom, building) VALUES "
           + ", ".join("('%s', %r, %r, '', '', '', 'exchange', 'yes')" % (k, lo, LAT)
                       for k, lo in sorted(pts.items())) + ";")
out.append("INSERT INTO osm_feature_keep_tbl VALUES "
           + ", ".join("('%s', true, 'x')" % k for k in sorted(pts)) + ";")
out.append("INSERT INTO carrier_hex_tbl VALUES "
           + ", ".join("(%d, %d, '%s', 'native')" % (p, t, cell[k]) for p, t, k in hexes) + ";")
out.append("INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES (1, 'P1 Fiber', 50);")
out.append("INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES ('0003', 3, 'P3 Telephone') "
           "ON CONFLICT DO NOTHING;")
out.append("CREATE TABLE IF NOT EXISTS osm_exchange_addr_tbl (osm_id text PRIMARY KEY, housenumber text, "
           "street text, unit text, city text, state text, postcode text, full_addr text, place text, "
           "addr_tags integer NOT NULL);")
out.append("INSERT INTO osm_exchange_addr_tbl VALUES ('a204', '7', 'Main Street', NULL, 'Town', 'NE', '68000', "
           "NULL, NULL, 4);")
sys.stdout.write(chr(10).join(out) + chr(10))

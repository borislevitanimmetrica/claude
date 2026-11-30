"""Write SQL for the option C fixture to standard output.

Run AFTER step5_fixture.sql, step5_coverage_choice.sql and step5_walk.sql in
the throwaway database osm_dedupe_test, then pipe into psql. The SQL refuses
to run anywhere else. Needs the h3 library, version 4.

The candidates are those of step5_fixture.sql, on latitude 39:
    tract A 08001000000, centroid at -104.00: nearest S1 at -104.10,
                                              second S2 at -103.80
    tract B 08001000003, centroid at -102.00: nearest S2, second S1
and this adds a third node S3 at -100.00, 172.8 km from tract B, so beyond
both of its candidates.

THE SERVED HEXAGONS, every one placed so a part of the rule can fail:
    P1      S1 and its six neighbours, a piece of its own
    ABLOB   tract A, 7 hexagons of 5 locations, 5 hexagons from S1 so that
            EXACTLY 2 unserved hexagons separate it from P1, and at least 3
            from the tract A centroid, which therefore touches nothing
    A2      tract A, 1 hexagon of 3 locations, isolated
    ACOR    a corridor from ABLOB north of the centroid to S2, and on east
            to a fourth node S4 at -103.50, so that tract A connects to TWO
            nodes and the nearest of them must be the one taken
    B1      tract B, S3 hexagon area: 7 hexagons of 4 locations around a
            point 4.3 km west of the centroid, at least 2 from the centroid,
            joined to S3 by a corridor that keeps 2 from the centroid
So:
    A nearest, S1   C: no route, obstacle 2.  B: no route.
    A second,  S2   C: connected by ABLOB, 35 of 38 locations.
                    B: NO route, because the centroid touches nothing. This
                    is the rural case C exists for.
    B nearest, S2   C: no route, obstacle more than 10
    B second,  S1   C: no route, obstacle more than 10
    two candidate choice: A moves to S2, B keeps S2 for want of either
    any node choice: A takes S2, not the further S4, and NOT the closer S5,
    an OSM exchange building on the corridor 5.6 km away, because step 4
    used ITDK nodes for this pair; B connects only to S3, which is 172.8 km
    away and beyond step 4's 160.9 km range, so B falls back to its
    nearest node S2

NOT CANDIDATES, for step5_hex_area_noncand.py and step5_promote.sql. Three
more step 4 pairs, added after the candidates were chosen:
    tract C 08001000005 at -104.13: nearest S1 2.6 km, second S2 28.5 km,
            eleven times as far, so never a candidate. Its one served
            hexagon is the ABLOB centre, which connects to S2 and not to
            S1, so the any node choice would move it to S2.
    tract D 08001000006 at -100.02: nearest S3 1.7 km, no second site. Its
            one served hexagon is on the corridor to S3, so it connects to
            its nearest node and would keep it.
    tract E 08001000007: unplaced, no site in range.
    tract F 08001000004 at -104.12: nearest S1 1.7 km, second S2 far, so
            never a candidate. It has TWO served hexagons: one beside S1,
            and one in ABLOB, which connects to S2 and S4. Its tract node is
            S1, and its ABLOB hexagon's own node is S2, 25.9 km from S1: the
            case step5_hex_split_measure.py counts as different nodes.
"""

import math
import sys

try:
    import h3
except ImportError:
    sys.exit("step5_hex_area_fixture: the h3 library is not installed")

R = 8


def cell(lat, lon):
    return h3.latlng_to_cell(lat, lon, R)


def dist(a, b):
    return h3.grid_distance(a, b)


def mindist(xs, ys):
    return min(dist(x, y) for x in xs for y in ys)


def path_via(points):
    out = []
    for a, b in zip(points, points[1:]):
        out.extend(h3.grid_path_cells(a, b))
    return set(out)


def fail(msg):
    sys.exit("step5_hex_area_fixture: " + msg)


S1 = cell(39.0, -104.10)
S2 = cell(39.0, -103.80)
S3 = cell(39.0, -100.00)
S4 = cell(39.0, -103.50)
CA = cell(39.0, -104.00)
CB = cell(39.0, -102.00)

P1 = set(h3.grid_disk(S1, 1))

ring = sorted(h3.grid_ring(S1, 5))
choices = sorted((dist(c, CA), c) for c in ring if dist(c, CA) >= 4
                 and h3.cell_to_latlng(c)[0] > 39.0)
if not choices:
    fail("no blob centre five from S1 and four from the tract A centroid")
ABC = choices[0][1]
ABLOB = set(h3.grid_disk(ABC, 1))
if mindist(ABLOB, P1) != 3:
    fail("the tract A blob is not exactly two unserved hexagons from P1")

ACOR = path_via([ABC, cell(39.05, -104.0), cell(39.05, -103.8), S2, S4]) - ABLOB
A2 = {cell(38.95, -104.0)}

B1C = cell(39.0, -102.05)
B1 = set(h3.grid_disk(B1C, 1))
BCOR = path_via([B1C, cell(39.06, -102.05), cell(39.06, -100.0), S3]) - B1

served_other = P1 | ACOR | BCOR
tract_a = {c: 5 for c in ABLOB}
tract_a.update({c: 3 for c in A2})
tract_b = {c: 4 for c in B1}

if mindist(ABLOB | ACOR | A2, {CA}) < 2:
    fail("tract A coverage touches the tract A centroid")
if mindist(B1 | BCOR, {CB}) < 2:
    fail("tract B coverage touches the tract B centroid")
if mindist(A2, P1 | ABLOB | ACOR) < 5:
    fail("A2 is not isolated")
if cell(39.05, -104.0) not in ACOR:
    fail("the OSM exchange building S5 is not on the corridor, so it would not be connected")
if mindist(ACOR, P1) < 3:
    fail("the corridor to S2 comes within two of P1")
if mindist(B1 | BCOR, P1 | ABLOB | ACOR | A2) <= 11:
    fail("tract B coverage is within 10 unserved hexagons of the west")
if set(tract_a) & served_other or set(tract_b) & served_other:
    fail("a tract hexagon is also a corridor hexagon")

rows = []
for c in sorted(served_other):
    rows.append((c, "08001000001", 1))
for c, n in sorted(tract_a.items()):
    rows.append((c, "08001000000", n))
for c, n in sorted(tract_b.items()):
    rows.append((c, "08001000003", n))
cells = sorted({c for c, _, _ in rows})

def km(a, b):
    d = ((b[1] - a[1] + 540) % 360) - 180
    return 6371 * math.sqrt(math.radians(b[0] - a[0]) ** 2 +
                            (math.radians(d) * math.cos(math.radians(a[0]))) ** 2)


TC, TD, TF = (39.0, -104.13), (39.0, -100.02), (39.0, -104.12)
F_P1 = sorted(P1 - {S1})[0]
F_BLOB = sorted(ABLOB - {ABC})[0]
rows.append((F_P1, "08001000004", 6))
rows.append((F_BLOB, "08001000004", 4))
D_HEX = cell(39.06, -100.0)
if D_HEX not in BCOR:
    fail("the tract D hexagon is not on the corridor to S3")
extra_tracts = [("08001000005", TC, ABC, 2), ("08001000006", TD, D_HEX, 3)]
for t, _, c, _ in extra_tracts:
    rows.append((c, t, 2))

out = []
out.append("DO $guard$ BEGIN IF current_database() <> 'osm_dedupe_test' THEN "
           "RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing "
           "was changed.'; END IF; END $guard$;")
out.append("CREATE TABLE IF NOT EXISTS carrier_hex_tbl (provider_id integer NOT NULL, "
           "technology smallint NOT NULL, h3_res8_id text NOT NULL, "
           "footprint_source text NOT NULL, "
           "PRIMARY KEY (provider_id, technology, h3_res8_id));")
out.append("CREATE TABLE IF NOT EXISTS bdc_hex_any_tbl (h3_res8_id text PRIMARY KEY);")
out.append("CREATE TABLE IF NOT EXISTS h3_coverage_done_tbl (source_file_id smallint "
           "PRIMARY KEY, rows_in_file bigint NOT NULL, seconds numeric NOT NULL, "
           "done_at timestamptz NOT NULL DEFAULT now());")
out.append("CREATE TABLE IF NOT EXISTS h3_coverage_meta_tbl (fingerprint text NOT NULL, "
           "created_at timestamptz NOT NULL DEFAULT now());")
out.append("CREATE TABLE IF NOT EXISTS carrier_hex_tract_tbl (provider_id integer NOT NULL, "
           "technology smallint NOT NULL, h3_res8_id text NOT NULL, "
           "tract_geoid text NOT NULL, locations integer NOT NULL, "
           "n_files smallint NOT NULL, footprint_source text NOT NULL, "
           "PRIMARY KEY (provider_id, technology, h3_res8_id, tract_geoid));")
out.append("CREATE TABLE IF NOT EXISTS h3_tract_done_tbl (source_file_id smallint "
           "PRIMARY KEY, rows_in_file bigint NOT NULL, seconds numeric NOT NULL, "
           "done_at timestamptz NOT NULL DEFAULT now());")
out.append("CREATE TABLE IF NOT EXISTS h3_tract_meta_tbl (fingerprint text NOT NULL, "
           "created_at timestamptz NOT NULL DEFAULT now());")
out.append("TRUNCATE carrier_hex_tbl, bdc_hex_any_tbl, h3_coverage_done_tbl, "
           "h3_coverage_meta_tbl, carrier_hex_tract_tbl, h3_tract_done_tbl, "
           "h3_tract_meta_tbl;")
out.append("INSERT INTO bdc_source_file_tbl (source_file_id, source_file, row_count) "
           "VALUES (1, 'fixture.zip', 1) ON CONFLICT DO NOTHING;")
out.append("INSERT INTO h3_coverage_done_tbl (source_file_id, rows_in_file, seconds) "
           "SELECT source_file_id, 1, 0 FROM bdc_source_file_tbl;")
out.append("INSERT INTO h3_tract_done_tbl (source_file_id, rows_in_file, seconds) "
           "SELECT source_file_id, 1, 0 FROM bdc_source_file_tbl;")
out.append("INSERT INTO h3_coverage_meta_tbl (fingerprint) VALUES ('v3:area-fixture');")
out.append("INSERT INTO h3_tract_meta_tbl (fingerprint) VALUES ('t1:area-fixture');")
out.append("INSERT INTO carrier_hex_tbl VALUES " + ", ".join(
    "(900001, 50, '%s', 'native')" % c for c in cells) + ";")
out.append("INSERT INTO bdc_hex_any_tbl VALUES " + ", ".join(
    "('%s')" % c for c in cells) + ";")
out.append("INSERT INTO carrier_hex_tract_tbl VALUES " + ", ".join(
    "(900001, 50, '%s', '%s', %d, 1, 'native')" % r for r in rows) + ";")
out.append("DELETE FROM provider_tech_site_osm_tbl WHERE site_key IN (3, 4, 5);")
out.append("INSERT INTO provider_tech_site_osm_tbl (site_key, provider_id, brand_name, "
           "technology, tech_basis, city, region, lat, lon, nodes_aggregated, source, "
           "osm_id) VALUES (5, 900001, 'Testco', 50, 'osm', 'Corridor exchange', "
           "NULL, 39.05, -104.0, 1, 'osm_exchange', 'w1');")
out.append("INSERT INTO provider_tech_site_osm_tbl (site_key, provider_id, brand_name, "
           "technology, tech_basis, city, region, lat, lon, nodes_aggregated, source, "
           "osm_id) VALUES (4, 900001, 'Testco', 50, 'itdk_node', 'Further east site', "
           "NULL, 39.0, -103.5, 1, 'itdk_node', NULL);")
out.append("INSERT INTO provider_tech_site_osm_tbl (site_key, provider_id, brand_name, "
           "technology, tech_basis, city, region, lat, lon, nodes_aggregated, source, "
           "osm_id) VALUES (3, 900001, 'Testco', 50, 'itdk_node', 'Far east site', "
           "NULL, 39.0, -100.0, 1, 'itdk_node', NULL);")
out.append("DELETE FROM step4_osm_tbl WHERE tract_geoid IN "
           "('08001000004', '08001000005', '08001000006', '08001000007');")
out.append("DELETE FROM census_tract_tbl WHERE tract_geoid IN "
           "('08001000004', '08001000005', '08001000006', '08001000007');")
out.append("INSERT INTO census_tract_tbl (tract_geoid, county_geoid, state_usps, "
           "aland_sqmi, lat, lon) VALUES "
           "('08001000004', '08001', 'CO', 0.284, %r, %r), "
           "('08001000005', '08001', 'CO', 0.284, %r, %r), "
           "('08001000006', '08001', 'CO', 0.284, %r, %r), "
           "('08001000007', '08001', 'CO', 0.284, 39.0, -90.0);"
           % (TF[0], TF[1], TC[0], TC[1], TD[0], TD[1]))
out.append("INSERT INTO step4_osm_tbl (provider_id, technology, tract_geoid, "
           "state_usps, footprint_source, site_key, site_source, nearest_km, "
           "second_site_key, second_km) VALUES "
           "(900001, 50, '08001000004', 'CO', 'native', 1, 'itdk_node', %.3f, 2, %.3f), "
           "(900001, 50, '08001000005', 'CO', 'native', 1, 'itdk_node', %.3f, 2, %.3f), "
           "(900001, 50, '08001000006', 'CO', 'native', 3, 'itdk_node', %.3f, NULL, NULL), "
           "(900001, 50, '08001000007', 'CO', 'native', NULL, NULL, NULL, NULL, NULL);"
           % (km(TF, (39.0, -104.10)), km(TF, (39.0, -103.80)),
              km(TC, (39.0, -104.10)), km(TC, (39.0, -103.80)),
              km(TD, (39.0, -100.0))))
sys.stdout.write(chr(10).join(out) + chr(10))
sys.stderr.write("step5_hex_area_fixture: %d served hexagons, tract A %d, "
                 "tract B %d\n" % (len(cells), len(tract_a), len(tract_b)))

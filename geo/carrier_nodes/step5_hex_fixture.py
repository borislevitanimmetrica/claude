"""Write SQL for a step 5 hexagon walk fixture to standard output.

Run AFTER step5_fixture.sql, step5_coverage_choice.sql and step5_walk.sql in
the throwaway database osm_dedupe_test, then pipe the output into psql. The
SQL it writes refuses to run anywhere else.

It builds hexagon coverage whose cells are placed so that each part of the
hexagon rule can fail visibly. All four candidate paths lie along latitude
39. Every cell on any of them is classified by the longitude of its centre:

    west of -104.0          GAP: holds locations, carrier does not serve
    -103.0 to -102.5        UNKNOWN: holds no locations at all
    everything else         SERVED

So, with sites at -104.1 and -103.8 and tracts at -104.0 and -102.0:
    tract -104.0 nearest, west to -104.1    interior is gap      interrupted
    tract -104.0 second, east to -103.8     interior is served   continuous
    tract -102.0 nearest, west to -103.8    served plus unknown  continuous,
                                            which proves an unknown cell
                                            does not interrupt
    tract -102.0 second, west to -104.1     crosses the gap      interrupted

Since boris ruled on 2026-11-30 that a cell with no locations is a gap, the
straight line test interrupts the control nearest path at the UNKNOWN band.

THE DETOUR. A loop of SERVED cells leaves the straight line west of the
UNKNOWN band, runs about 7 km north of it, and rejoins the line east of it,
never touching a cell of any straight path. So:
    the straight line test, step5_hex_walk.py, sees the empty band and
        interrupts the control nearest path, because it ignores the loop
    the route test, step5_hex_reach.py, goes round by the loop and finds
        the control nearest path continuous
There is no loop round the GAP band, so both tests interrupt every path that
crosses it, which proves the route test does not step on unserved cells.

The expected choices are the same as the tract walk on the same fixture:
the first tract moves to the second site, the control keeps its nearest.
Needs the h3 library, version 4.
"""

import sys

try:
    import h3
except ImportError:
    sys.exit("step5_hex_fixture: the h3 library is not installed")

TRACT_A = (39.0, -104.0)
TRACT_B = (39.0, -102.0)
SITE_WEST = (39.0, -104.10)
SITE_EAST = (39.0, -103.80)
PATHS = [(TRACT_A, SITE_WEST), (TRACT_A, SITE_EAST),
         (TRACT_B, SITE_EAST), (TRACT_B, SITE_WEST)]


def cells_on(a, b):
    ca = h3.latlng_to_cell(a[0], a[1], 8)
    cb = h3.latlng_to_cell(b[0], b[1], 8)
    return h3.grid_path_cells(ca, cb)


allcells = set()
for a, b in PATHS:
    allcells.update(cells_on(a, b))

served, located = [], []
for c in sorted(allcells):
    lon = h3.cell_to_latlng(c)[1]
    if lon < -104.0:
        located.append(c)
    elif -103.0 < lon < -102.5:
        pass
    else:
        served.append(c)
        located.append(c)


def line_cell_nearest(lon):
    return min(served, key=lambda c: abs(h3.cell_to_latlng(c)[1] - lon))


# The loop starts and ends on served cells of the straight line, so it is
# connected to them by construction, and every leg is a grid path, so it is
# contiguous.
leave = line_cell_nearest(-103.15)
rejoin = line_cell_nearest(-102.35)
north_w = h3.latlng_to_cell(39.06, -103.15, 8)
north_e = h3.latlng_to_cell(39.06, -102.35, 8)
loop = set()
for a, b in ((leave, north_w), (north_w, north_e), (north_e, rejoin)):
    loop.update(h3.grid_path_cells(a, b))
loop -= allcells
for c in sorted(loop):
    lat, lon = h3.cell_to_latlng(c)
    if lat < 39.02 and -103.0 < lon < -102.5:
        sys.exit("step5_hex_fixture: the loop touches the empty band, "
                 "so it would not test a detour")
served.extend(sorted(loop))
located.extend(sorted(loop))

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
out.append("TRUNCATE carrier_hex_tbl, bdc_hex_any_tbl, h3_coverage_done_tbl, "
           "h3_coverage_meta_tbl;")
out.append("INSERT INTO bdc_source_file_tbl (source_file_id, source_file, row_count) "
           "VALUES (1, 'fixture.zip', 1) ON CONFLICT DO NOTHING;")
out.append("INSERT INTO h3_coverage_done_tbl (source_file_id, rows_in_file, seconds) "
           "SELECT source_file_id, 1, 0 FROM bdc_source_file_tbl;")
out.append("INSERT INTO h3_coverage_meta_tbl (fingerprint) VALUES ('v3:fixture');")
if served:
    out.append("INSERT INTO carrier_hex_tbl VALUES " + ", ".join(
        "(900001, 50, '%s', 'native')" % c for c in served) + ";")
if located:
    out.append("INSERT INTO bdc_hex_any_tbl VALUES " + ", ".join(
        "('%s')" % c for c in located) + ";")
sys.stdout.write("\n".join(out) + "\n")
sys.stderr.write("step5_hex_fixture: %d line cells, %d loop cells, %d served, "
                 "%d located\n"
                 % (len(allcells), len(loop), len(served), len(located)))

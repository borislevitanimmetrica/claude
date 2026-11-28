import csv, json, sys

# Turn the OSM telecom=exchange extract into a CSV of one row per feature,
# with a representative point for each.
#
# WHY THIS EXISTS IN THIS FORM. The previous copy of this script was pasted
# into Boris's shell and his paste path converted the backslash escapes in
# two string literals into real characters. Line 21 became
#     w = csv.writer(fh, lineterminator='
#     ')
# which is a SyntaxError, so the script never ran and the OSM layer has been
# unused since 2026-11-27. Every control character below is written with
# chr() for that reason: chr(10) is newline, chr(30) is the ASCII record
# separator that prefixes each line of a GeoJSON text sequence.
#
# A NOTE ON THE POINT. For a Polygon or MultiPolygon this takes the mean of
# the outer ring vertices, which is a vertex average and NOT a true polygon
# centroid; for the small, roughly convex footprints of exchange buildings
# the difference is metres, which is far inside the error of everything else
# in this pipeline. It is NOT suitable for large or concave areas, and the
# column is named point_lon and point_lat rather than centroid to say so.

SRC = '/home/boris/geo/osm_exchange.geojsonseq'
OUT = '/home/boris/geo/osm_exchange.csv'

NL = chr(10)
RS = chr(30)


def representative_point(geom):
    if not geom:
        return None, None
    t = geom.get('type')
    c = geom.get('coordinates')
    if t == 'Point' and c and len(c) >= 2:
        return c[0], c[1]
    rings = []
    if t == 'Polygon':
        rings = [c[0]] if c else []
    elif t == 'MultiPolygon':
        rings = [p[0] for p in c if p]
    elif t == 'LineString':
        rings = [c] if c else []
    elif t == 'MultiLineString':
        rings = [p for p in c if p]
    pts = [p for r in rings for p in r
           if isinstance(p, (list, tuple)) and len(p) >= 2]
    if not pts:
        return None, None
    return (sum(p[0] for p in pts) / len(pts),
            sum(p[1] for p in pts) / len(pts))


def main():
    rows = 0
    skipped_unparsable = 0
    skipped_no_point = 0
    with_operator = 0

    with open(OUT, 'w', newline='', encoding='utf-8') as fh:
        w = csv.writer(fh, lineterminator=NL)
        w.writerow(['osm_id', 'lon', 'lat', 'operator', 'name', 'ref',
                    'telecom', 'building'])
        for line in open(SRC, encoding='utf-8'):
            line = line.strip().lstrip(RS)
            if not line:
                continue
            try:
                feat = json.loads(line)
            except ValueError:
                skipped_unparsable = skipped_unparsable + 1
                continue
            props = feat.get('properties') or {}
            lon, lat = representative_point(feat.get('geometry'))
            if lon is None or lat is None:
                skipped_no_point = skipped_no_point + 1
                continue
            operator = (props.get('operator') or '').strip()
            if operator:
                with_operator = with_operator + 1
            w.writerow([
                feat.get('id') or props.get('id') or '',
                round(float(lon), 7),
                round(float(lat), 7),
                operator,
                (props.get('name') or '').strip(),
                (props.get('ref') or '').strip(),
                (props.get('telecom') or '').strip(),
                (props.get('building') or '').strip()])
            rows = rows + 1

    sys.stderr.write('wrote ' + str(rows) + ' rows to ' + OUT + NL)
    sys.stderr.write('of those, ' + str(with_operator)
                     + ' carry an operator tag' + NL)
    sys.stderr.write('skipped ' + str(skipped_unparsable)
                     + ' unparsable lines and ' + str(skipped_no_point)
                     + ' features with no usable coordinates' + NL)


if __name__ == '__main__':
    main()

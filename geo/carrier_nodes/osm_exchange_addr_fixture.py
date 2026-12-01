"""Write a GeoJSON text sequence for the osm_exchange_addr.py check.

Reads osm ids, one per line, on standard input, in sorted order, and writes
one feature per id to standard output, each prefixed with the record
separator as osmium writes them. The address cases:
    1st input id   addr:housenumber and addr:street, city, state, postcode
    2nd input id   addr:street only
    other input    no addr tag
    n900001        addr:postcode only, an extra feature not in the stage
    n900002        addr:full only, likewise
    n900003        no addr tag, likewise
plus one unparsable line and one feature with no id, which must be skipped.
The extra features are added whatever the input, so every case is present
however few ids the fixture database holds.
"""

import json
import sys

RS = chr(30)
NL = chr(10)

CASES = [
    {"addr:housenumber": "1", "addr:street": "Main  Street",
     "addr:city": "Newton", "addr:state": "MA", "addr:postcode": "02458"},
    {"addr:street": "Elm Street"},
    {"addr:postcode": "02445"},
    {"addr:full": "9 Pine Road, Brookline, MA 02446"},
]

ids = [ln.strip() for ln in sys.stdin if ln.strip()]
if len(ids) < 2:
    sys.exit("osm_exchange_addr_fixture: needs at least two input ids")
cases = {ids[0]: CASES[0], ids[1]: CASES[1],
         "n900001": CASES[2], "n900002": CASES[3], "n900003": {}}
ids = ids + ["n900001", "n900002", "n900003"]
out = []
for osm_id in ids:
    props = {"telecom": "exchange"}
    props.update(cases.get(osm_id, {}))
    out.append(RS + json.dumps({"type": "Feature", "id": osm_id,
                                "properties": props,
                                "geometry": {"type": "Point",
                                             "coordinates": [-71.2, 42.3]}}))
out.append(RS + "{not json")
out.append(RS + json.dumps({"type": "Feature", "properties": {"addr:street": "X"},
                            "geometry": None}))
sys.stdout.write(NL.join(out) + NL)

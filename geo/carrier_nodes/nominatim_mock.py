"""A stand in for the Nominatim reverse endpoint, for the check of
osm_exchange_addr_fill.py only. Serves on 127.0.0.1 at the port given as the
first argument and answers by latitude, as osm_exchange_addr_fill_fixture.sql
lays the buildings out. It also records every request it receives, with its
User-Agent, to the file given as the second argument.
"""

import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = sys.argv[2]


def answer(lat, lon):
    key = round(lat, 2)
    if key == 40.01:
        return 200, {"osm_type": "way", "osm_id": 1, "lat": str(lat), "lon": str(lon),
                     "category": "building", "type": "yes",
                     "address": {"house_number": "5", "road": "Alpha Street",
                                 "city": "Newton", "state": "Massachusetts",
                                 "postcode": "02458"}}
    if key == 40.02:
        return 200, {"osm_type": "way", "osm_id": 2, "lat": str(lat), "lon": str(lon),
                     "category": "building", "type": "yes",
                     "address": {"house_number": "7", "road": "Beta Road",
                                 "town": "Brookline", "state": "Massachusetts"}}
    if key == 40.03:
        return 200, {"osm_type": "node", "osm_id": 99, "lat": str(lat + 0.0003),
                     "lon": str(lon), "category": "place", "type": "house",
                     "address": {"house_number": "9", "road": "Gamma Lane",
                                 "village": "Ayer", "state": "Massachusetts"}}
    if key == 40.04:
        return 200, {"osm_type": "way", "osm_id": 77, "lat": str(lat + 0.003),
                     "lon": str(lon), "category": "highway", "type": "residential",
                     "address": {"road": "Delta Avenue", "state": "Massachusetts"}}
    if key == 40.05:
        return 200, {"error": "Unable to geocode"}
    return 500, {"error": "server"}


class H(BaseHTTPRequestHandler):
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        lat = float(q["lat"][0])
        lon = float(q["lon"][0])
        with open(LOG, "a") as fh:
            fh.write("%.2f %s" % (lat, self.headers.get("User-Agent", "")) + chr(10))
        code, body = answer(lat, lon)
        data = json.dumps(body).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *a):
        pass


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

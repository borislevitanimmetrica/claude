"""A stand in for the Census Bureau geocoder, for the checks only. Serves on
127.0.0.1 at the port given as the first argument and appends one line per
request to the file given as the second.

geographies/coordinates, for step8_ip_zip.py: a point in ANSWERS gets that
ZCTA; any other point gets an empty ZCTA layer, as the real service gives for
water or a point outside the US.

locations/onelineaddress, for headend_llm_find.py: an address in ADDRESSES,
upper case, gets that match, in the layout the real service gave for 185 Bent
St, Cambridge MA on 2026-12-08; any other gets no match, as the real service
gives for 99999 Nowhere Rd. headend_llm_find_fixture.py imports ADDRESSES to
put the carriers' cells at the same points.
"""

import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

ANSWERS = {
    "38.8986,-77.0365": "20004",
}
# point: state, for the States layer asked by carrier_node_merge.py
STATE_ANSWERS = {
    "42.6334,-71.3162": "MA",
}
# address: Nominatim search answer, for the /search path headend_llm_find.py
# asks when the Census geocoder finds nothing
NOMINATIM = {
    "1010 PINE ST, ST. LOUIS, MO 63101": {"lat": "38.6282", "lon": "-90.1955", "display_name": "Southwestern Bell Building",
        "address": {"house_number": "1010", "road": "Pine Street", "city": "Saint Louis", "state": "Missouri",
                    "postcode": "63101"}},
}
LAYER = "2020 Census ZIP Code Tabulation Areas"

# address: (lat, lon, matched address, city, state, zip)
ADDRESSES = {
    "100 GOOD ST, SPRINGFIELD, IL 62701": (39.8010, -89.6510, "100 GOOD ST, SPRINGFIELD, IL, 62701", "SPRINGFIELD", "IL", "62701"),
    "200 FAR RD, CHATHAM, IL 62629": (39.6760, -89.7040, "200 FAR RD, CHATHAM, IL, 62629", "CHATHAM", "IL", "62629"),
    "400 REMOTE RD, SPRINGFIELD, IL": (40.6000, -89.6500, "400 REMOTE RD, SPRINGFIELD, IL, 62707", "SPRINGFIELD", "IL", "62707"),
    "500 BARE ST, SPRINGFIELD, IL": (39.7800, -89.6200, "500 BARE ST, SPRINGFIELD, IL, 62703", "SPRINGFIELD", "IL", "62703"),
    "600 PHONE AVE, PEORIA, IL": (40.6940, -89.5890, "600 PHONE AVE, PEORIA, IL, 61602", "PEORIA", "IL", "61602"),
    "700 FIBER WAY, ST. LOUIS, MO 63101": (38.6310, -90.1930, "700 FIBER WAY, SAINT LOUIS, MO, 63101", "SAINT LOUIS", "MO", "63101"),
    "750 EDGE RD, ST. LOUIS, MO": (39.0300, -90.1930, "750 EDGE RD, SAINT LOUIS, MO, 63137", "SAINT LOUIS", "MO", "63137"),
    "800 KIRO ST, URBANA, IL 61801": (40.1110, -88.2070, "800 KIRO ST, URBANA, IL, 61801", "URBANA", "IL", "61801"),
    "MAIN STREET, SPRINGFIELD, IL": (39.8000, -89.6500, "MAIN ST, SPRINGFIELD, IL, 62701", "SPRINGFIELD", "IL", "62701"),
}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send_json(self, body):
        data = json.dumps(body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path.endswith("/search"):
            ad = q["q"][0]
            with open(sys.argv[2], "a") as fh:
                fh.write("search " + ad + "\n")
            m = NOMINATIM.get(ad.upper())
            data = json.dumps([m] if m else []).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if u.path.endswith("/locations/onelineaddress"):
            ad = q["address"][0]
            with open(sys.argv[2], "a") as fh:
                fh.write("address " + ad + "\n")
            m = ADDRESSES.get(ad.upper())
            matches = []
            if m:
                matches = [{"coordinates": {"x": m[1], "y": m[0]}, "matchedAddress": m[2],
                            "addressComponents": {"city": m[3], "state": m[4], "zip": m[5]}}]
            self.send_json({"result": {"input": {}, "addressMatches": matches}})
            return
        y, x = float(q["y"][0]), float(q["x"][0])
        with open(sys.argv[2], "a") as fh:
            fh.write("%.6f,%.6f\n" % (y, x))
        if "States" in q.get("layers", [""])[0]:
            st = STATE_ANSWERS.get("%.4f,%.4f" % (y, x))
            self.send_json({"result": {"input": {}, "geographies": {"States": [{"STUSAB": st}] if st else []}}})
            return
        z = ANSWERS.get("%.4f,%.4f" % (y, x))
        geo = {LAYER: [{"ZCTA5": z, "GEOID": z}] if z else []}
        self.send_json({"result": {"input": {}, "geographies": geo}})


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

"""A stand in for the Census Bureau geocoder, geographies/coordinates, for
the checks of step8_ip_zip.py only. Serves on 127.0.0.1 at the port given as
the first argument and appends one line per request to the file given as
the second. A point in ANSWERS gets that ZCTA; any other point gets an empty
ZCTA layer, as the real service gives for water or a point outside the US.
"""

import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

ANSWERS = {
    "38.8986,-77.0365": "20004",
}
LAYER = "2020 Census ZIP Code Tabulation Areas"


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        y, x = float(q["y"][0]), float(q["x"][0])
        with open(sys.argv[2], "a") as fh:
            fh.write("%.6f,%.6f\n" % (y, x))
        z = ANSWERS.get("%.4f,%.4f" % (y, x))
        geo = {LAYER: [{"ZCTA5": z, "GEOID": z}] if z else []}
        body = json.dumps({"result": {"input": {}, "geographies": geo}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

"""A stand in for the Nominatim reverse and search endpoints, and for an
OpenAI style LLM endpoint, for the checks of osm_exchange_addr_fill.py and
osm_exchange_addr_llm.py only. Serves on 127.0.0.1 at the port given as the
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
    if key == 40.09:
        return 200, {"osm_type": "node", "osm_id": 88, "lat": str(lat + 0.03),
                     "lon": str(lon), "category": "place", "type": "house",
                     "address": {"house_number": "40", "road": "Epsilon Street",
                                 "town": "Lowell", "state": "Massachusetts"}}
    return 500, {"error": "server"}


def search(q):
    if "Accept Street" in q:
        return [{"lat": "40.045", "lon": "-71.0"}]
    if "Far Street" in q:
        return [{"lat": "41.0", "lon": "-71.0"}]
    return []


def llm_reply(prompt):
    out = []
    for ln in prompt.splitlines():
        head = ln.split(".", 1)[0]
        if not head.isdigit():
            continue
        n = head
        if "Latitude 40.0400000" in ln:
            out.append(n + "|ADDRESS|12 Accept Street, Ayer, MA 01432|listed central office")
        elif "Latitude 40.0500000" in ln:
            out.append(n + "|ADDRESS|1 Far Street, Boston, MA 02110|a guess")
        elif "Latitude 40.0600000" in ln:
            continue
        else:
            out.append(n + "|UNKNOWN|not known")
    return chr(10).join(out)


POSTS = [0]


class H(BaseHTTPRequestHandler):
    def send_json(self, code, body):
        data = json.dumps(body).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(n).decode("utf-8"))
        prompt = body["messages"][0]["content"]
        POSTS[0] += 1
        with open(LOG, "a") as fh:
            fh.write("llm " + self.headers.get("Authorization", "") + chr(10))
        if POSTS[0] == 1:
            self.send_json(429, {"error": "rate limited"})
            return
        self.send_json(200, {"choices": [{"message": {"content": llm_reply(prompt)}}]})

    def do_GET(self):
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path.endswith("/models"):
            self.send_json(200, {"data": []})
            return
        q = urllib.parse.parse_qs(parsed.query)
        if parsed.path.endswith("/search"):
            with open(LOG, "a") as fh:
                fh.write("search " + self.headers.get("User-Agent", "") + chr(10))
            self.send_json(200, search(q["q"][0]))
            return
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

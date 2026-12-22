"""A stand in for the ip-api.com batch endpoint, for the checks of
ipapi_router_test.py, ipapi_hosting_sample.py and zip_probe_validate.py only. Serves on 127.0.0.1 at the port given as the
first argument. The first request is refused with HTTP 429 and X-Ttl 1, so
the retry is exercised; later ones are answered from the table below.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

ANSWERS = {
    "10.0.0.1": {"city": "Newton", "region": "MA", "zip": "02458", "lat": 42.3370, "lon": -71.2092, "as": "AS101 P1"},
    "10.0.0.11": {"city": "Newton", "region": "MA", "zip": "02459", "lat": 42.3380, "lon": -71.2100, "as": "AS101 P1"},
    "192.0.2.10": {"city": "Chicago", "region": "IL", "zip": "60601", "lat": 41.8800, "lon": -87.6300, "as": "AS101 P1"},
    "198.18.7.85": {"city": "Newton", "region": "MA", "zip": "02458", "lat": 42.3370, "lon": -71.2092, "as": "AS101 P1"},
    "198.18.7.170": {"city": "Brookline", "region": "MA", "zip": "02445", "lat": 42.3318, "lon": -71.1212, "as": "AS101 P1"},
    "198.18.8.0": {"city": "Nowhere", "region": "AK", "zip": "99999", "lat": 61.0, "lon": -150.0, "as": "AS101 P1"},
    "198.18.8.1": {"city": "Brookline", "region": "MA", "zip": "02445", "lat": 42.3318, "lon": -71.1212, "as": "AS101 P1"},
    # for zip_probe_validate.py: in the set, not in it, a success with no ZIP
    "10.30.0.128": {"city": "Springfield", "region": "IL", "zip": "62701", "lat": 39.80, "lon": -89.65, "as": "AS101 P1"},
    "10.30.1.128": {"city": "Springfield", "region": "IL", "zip": "99999", "lat": 39.80, "lon": -89.65, "as": "AS101 P1"},
    "10.30.2.128": {"city": "Springfield", "region": "IL", "zip": "", "lat": 39.80, "lon": -89.65, "as": "AS101 P1"},
    "10.30.1.7": {"city": "Springfield", "region": "IL", "zip": "62703", "lat": 39.78, "lon": -89.62, "as": "AS101 P1"},
    "10.30.4.128": {"city": "Springfield", "region": "IL", "zip": "62701-0001", "lat": 39.80, "lon": -89.65, "as": "AS101 P1"},
}
STATE = {"calls": 0}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        STATE["calls"] += 1
        n = int(self.headers.get("Content-Length") or 0)
        ips = json.loads(self.rfile.read(n).decode())
        if STATE["calls"] == 1:
            self.send_response(429)
            self.send_header("X-Ttl", "1")
            self.end_headers()
            return
        out = []
        for ip in ips:
            a = ANSWERS.get(ip)
            if a is None and ip.startswith("10.1.") and ip.endswith(".128"):
                # for ipapi_hosting_sample.py, the middle address of a 10.1 range:
                # hosting when the third octet is odd
                a = {"hosting": int(ip.split(".")[2]) % 2 == 1, "proxy": False, "mobile": False}
            if a:
                g = dict(a, status="success", query=ip)
            else:
                g = {"status": "fail", "message": "reserved range", "query": ip}
            out.append(g)
        body = json.dumps(out).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("X-Rl", "14")
        self.send_header("X-Ttl", "60")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

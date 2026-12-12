"""A stand in for the Nominatim lookup endpoint and an OpenAI style LLM, for
the checks of osm_exchange_operator.py only. Serves on 127.0.0.1 at the port
given as the first argument, and appends one line per request to the file
given as the second. The first LLM request is refused with HTTP 429.
"""

import json
import sys
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = sys.argv[2]
OBJECTS = {
    "W101": {"osm_type": "way", "osm_id": 101, "extratags": {"operator": "P3 Telco"}, "namedetails": {}},
    "W102": {"osm_type": "way", "osm_id": 102, "extratags": {"operator": "Acme Telephone"}, "namedetails": {}},
    "R105": {"osm_type": "relation", "osm_id": 105, "extratags": {}, "namedetails": {"name": "P4 Fiber Hub"}},
    "W106": {"osm_type": "way", "osm_id": 106, "extratags": {}, "namedetails": {}},
    "N108": {"osm_type": "node", "osm_id": 108, "extratags": {}, "namedetails": {}},
}
ANSWERS = {"-95.8200000": "CARRIERS|P1 DSL; P3|both listed",
           "-95.4600000": "CARRIERS|P1 DSL|a guess",
           "-95.2200000": "CARRIERS|Unrelated Telco|a guess"}
POSTS = [0]


def log(text):
    with open(LOG, "a") as fh:
        fh.write(text + chr(10))


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send_json(self, code, body):
        data = json.dumps(body).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        p = urllib.parse.urlparse(self.path)
        if p.path.endswith("/models"):
            log("models")
            self.send_json(200, {"data": [{"id": "fixture-model"}, {"id": "gpt-down"},
                                          {"id": "gpt-backup"}, {"id": "gpt-audio-x"}]})
            return
        q = urllib.parse.parse_qs(p.query)
        ids = q.get("osm_ids", [""])[0].split(",")
        log("lookup %d %s %s" % (len(ids), q.get("extratags", ["0"])[0], self.headers.get("User-Agent", "")))
        self.send_json(200, [OBJECTS[i] for i in ids if i in OBJECTS])

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(n).decode("utf-8"))
        prompt = body["messages"][0]["content"]
        POSTS[0] += 1
        log("llm %d %s" % (POSTS[0], body.get("model")))
        if body.get("model") == "gpt-down":
            self.send_json(503, {"error": "overloaded"})
            return
        if POSTS[0] == 1:
            self.send_json(429, {"error": "rate limited"})
            return
        out = []
        for ln in prompt.splitlines():
            head = ln.split(".", 1)[0]
            if not head.isdigit():
                continue
            ans = "UNKNOWN|not known"
            for lon, a in ANSWERS.items():
                if "longitude " + lon in ln:
                    ans = a
            if body.get("model") == "fixture-nokeyword":
                out.append(head + "|" + (ans[len("CARRIERS|"):] if ans.startswith("CARRIERS|") else ans))
            elif body.get("model") == "fixture-markdown":
                out.append("| **" + head + ".** | " + " | ".join(ans.split("|")) + " |")
            else:
                out.append(head + "|" + ans)
        if body.get("model") == "fixture-markdown":
            out = ["Here are the answers:", "```", "| NUMBER | KIND | CARRIERS | REASON |"] + out + ["```"]
        if body.get("model") == "fixture-prose":
            out = ["I cannot determine the carriers of these buildings.", "Please consult the FCC."]
        self.send_json(200, {"choices": [{"message": {"content": chr(10).join(out)}}]})


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

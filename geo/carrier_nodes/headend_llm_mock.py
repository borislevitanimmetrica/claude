"""A stand in for an OpenAI style LLM, for the checks of headend_llm_find.py
only. Serves on 127.0.0.1 at the port given as the first argument, and
appends one line per request to the file given as the second.

The first request is refused with HTTP 429. Model fixture-down always gets
HTTP 503. Answers depend on the city of each numbered line:
  Springfield, IL with the CLLI code spfdil   seven SITE lines, one a repeat,
                                              six distinct, one past the cap
  Saint Louis, MO                             two SITE lines as markdown table rows,
                                              one 45 km from the ranges
  Peoria, IL                                  two SITE lines
  anything else, or Springfield without spfdil  UNKNOWN
A request on the Gemini path (.../models/MODEL:generateContent) gets the
same lines in Gemini form, except that one naming Peoria, IL is withheld
with finishReason SAFETY, as Gemini did on boris's run of 2026-12-20. The
Gemini model gemini-down always gets HTTP 503.
"""

import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

LOG = sys.argv[2]
POSTS = [0]
SPRINGFIELD = ["SITE|100 Good St, Springfield, IL 62701|headend|known",
               "SITE|100 Good St, Springfield, IL 62701|headend|repeated",
               "SITE|200 Far Rd, Chatham, IL 62629|hub|a neighbouring town",
               "SITE|300 Nowhere Ln, Springfield, IL|hub|no such street",
               "SITE|400 Remote Rd, Springfield, IL|hub|far out",
               "SITE|500 Bare St, Springfield, IL|central office|no filing there",
               "SITE|Main Street, Springfield, IL|hub|past the cap of five"]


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
        log("models")
        self.send_json(200, {"data": []})

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = json.loads(self.rfile.read(n).decode("utf-8"))
        gemini = ":generateContent" in self.path
        prompt = body["contents"][0]["parts"][0]["text"] if gemini else body["messages"][0]["content"]
        POSTS[0] += 1
        log("llm %d %s" % (POSTS[0], self.path.split("/")[-1] if gemini else body.get("model")))
        if body.get("model") == "fixture-down" or (gemini and "gemini-down" in self.path):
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
            if "City: Springfield, IL." in ln and "CLLI codes in its router names there: spfdil." in ln \
                    and "Carrier: P1 " in ln:
                out += [head + "|" + a for a in SPRINGFIELD]
            elif "City: Saint Louis, MO." in ln:
                out.append("| **" + head + ".** | SITE | 700 Fiber Way, St. Louis, MO 63101 | headend | known |")
                out.append("| **" + head + ".** | SITE | 1010 Pine St, St. Louis, MO 63101 | central office | not on Census ranges |")
                out.append("| **" + head + ".** | SITE | 750 Edge Rd, St. Louis, MO | hub | 45 km out |")
            elif "City: Peoria, IL." in ln:
                out.append(head + "|SITE|600 Phone Ave, Peoria, IL|central office|known")
                out.append(head + "|SITE|Main Street, Springfield, IL|hub|no house number")
            else:
                out.append(head + "|UNKNOWN|not known")
        if gemini:
            if "City: Peoria, IL." in prompt:
                self.send_json(200, {"candidates": [{"finishReason": "SAFETY", "content": {"parts": []}}]})
            else:
                self.send_json(200, {"candidates": [{"finishReason": "STOP",
                                                     "content": {"parts": [{"text": chr(10).join(out)}]}}]})
            return
        self.send_json(200, {"choices": [{"message": {"content": chr(10).join(out)}}]})


HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()

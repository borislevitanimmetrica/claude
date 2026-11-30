"""Step 5, hexagon variant, option B: the route test.

THE RULE, boris 2026-11-03: if a path from the headend or central office to
the hexagon is available through continuous coverage, with minor exceptions
such as buildings without access agreements, there is continuous coverage.
How that is put on the H3 grid is set out in step5_hex_reach_prepare.sql.

HOW. For each provider and technology that has step 5 candidates, it reads
the carrier's served cells from carrier_hex_tbl and joins every pair of
adjacent served cells, which splits the carrier's served area into connected
pieces. A candidate path is continuous when its site and its tract touch the
same piece. That answers every path exactly, with no sampling and no detour
limit, in one pass over the served cells.

WHAT IT WRITES. step5_hex_reach_tbl and step5_hex_reach_meta_tbl, replaced
in ONE transaction only after every path has been computed. A cancel or a
failure before that leaves any previous result as it was. It then runs
step5_hex_reach_report.sql, which makes the choice and compares it with the
straight line walk and the tract walk.

EVERY OUTCOME ENDS IN ONE LINE beginning STEP 5 REACH DONE or STEP 5 REACH
NOT DONE, with the reason and what to do.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_reach.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_reach.py --rebuild
"""

import csv
import io
import os
import re
import subprocess
import sys
import time
from collections import Counter

HERE = os.path.dirname(os.path.abspath(__file__))
PREPARE = os.path.join(HERE, "step5_hex_reach_prepare.sql")
REPORT = os.path.join(HERE, "step5_hex_reach_report.sql")
EXPECT_CELL = "88268c34c1fffff"
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]


def not_done(reason, remedy=None):
    print("STEP 5 REACH NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def show_psql_error(stderr):
    tail = [ln for ln in (stderr or "").splitlines() if ln.strip()][-6:]
    print("  psql said:")
    for ln in tail:
        print("    " + ln)


def psql(args, stdin_text=None, what="a database step",
         remedy="fix what they name and rerun; nothing was replaced"):
    try:
        p = subprocess.run(PSQL + args, input=stdin_text, capture_output=True,
                           text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH",
                 "run this from the same shell where psql works")
    if p.returncode != 0:
        show_psql_error(p.stderr)
        not_done(what + " failed, see the lines above", remedy)
    return p.stdout


def h3_ready():
    try:
        import h3
        import h3.api.basic_int as h3i
    except ImportError:
        not_done("the h3 Python library is not installed for " + sys.executable,
                 'pip3 install --user --break-system-packages "h3>=4,<5"')
    got = h3.latlng_to_cell(39.0, -104.0, 8)
    if got != EXPECT_CELL:
        not_done("h3 " + h3.__version__ + " converted 39, -104 to " + got
                 + ", expected " + EXPECT_CELL,
                 "do not use this installation; report the two values")
    if h3i.str_to_int(got) != int(got, 16):
        not_done("h3 integer and string cell ids disagree",
                 "report the h3 version")
    return h3, h3i


def load_candidates(h3i):
    q = ("SELECT c.provider_id, c.technology, c.tract_geoid, "
         "t.lat, t.lon, n.lat, n.lon, m.lat, m.lon "
         "FROM step5_candidate_tbl c "
         "JOIN census_tract_tbl t ON t.tract_geoid = c.tract_geoid "
         "JOIN provider_tech_site_osm_tbl n ON n.site_key = c.site_key "
         "JOIN provider_tech_site_osm_tbl m ON m.site_key = c.second_site_key")
    out = psql(["-c", "\\copy (" + q + ") TO STDOUT WITH (FORMAT csv)"],
               what="reading the candidates")
    groups = {}
    n = 0
    for row in csv.reader(io.StringIO(out)):
        if not row:
            continue
        pid, tech, tract = int(row[0]), int(row[1]), row[2]
        tcell = h3i.latlng_to_cell(float(row[3]), float(row[4]), 8)
        ncell = h3i.latlng_to_cell(float(row[5]), float(row[6]), 8)
        mcell = h3i.latlng_to_cell(float(row[7]), float(row[8]), 8)
        paths = groups.setdefault((pid, tech), [])
        paths.append((tract, "nearest", ncell, tcell))
        paths.append((tract, "second", mcell, tcell))
        n += 1
    return groups, n


class Pieces:
    """The connected pieces of one carrier's served cells."""

    def __init__(self, h3i, cells):
        self.h3i = h3i
        self.cells = cells
        self.parent = {}
        for c in cells:
            for nb in h3i.grid_disk(c, 1):
                if nb > c and nb in cells:
                    self._join(c, nb)
        self.size = Counter(self.root(c) for c in cells)

    def root(self, x):
        parent = self.parent
        r = x
        while parent.get(r, r) != r:
            r = parent[r]
        while parent.get(x, x) != r:
            nxt = parent[x]
            parent[x] = r
            x = nxt
        return r

    def _join(self, a, b):
        ra, rb = self.root(a), self.root(b)
        if ra != rb:
            self.parent[ra] = rb

    def touching(self, cell):
        return {self.root(nb) for nb in self.h3i.grid_disk(cell, 1)
                if nb in self.cells}


def judge(h3i, pieces, site, tract):
    if site == tract or tract in h3i.grid_disk(site, 1):
        return "adjacent", None
    if pieces is None:
        return "no route", None
    shared = pieces.touching(site) & pieces.touching(tract)
    if not shared:
        return "no route", None
    return "served route", max(pieces.size[r] for r in shared)


def stream_served(groups):
    keys = ",".join("(%d,%d)" % k for k in sorted(groups))
    q = ("SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl "
         "WHERE (provider_id, technology) IN (VALUES " + keys + ") "
         "ORDER BY provider_id, technology")
    cmd = PSQL + ["-c", "\\copy (" + q + ") TO STDOUT WITH (FORMAT csv)"]
    try:
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE,
                             stderr=subprocess.PIPE, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH",
                 "run this from the same shell where psql works")
    key, cells = None, set()
    for line in p.stdout:
        a, b, c = line.rstrip(chr(10)).split(",")
        k = (int(a), int(b))
        if k != key:
            if key is not None:
                yield key, cells
            key, cells = k, set()
        cells.add(int(c, 16))
    if key is not None:
        yield key, cells
    err = p.stderr.read()
    if p.wait() != 0:
        show_psql_error(err)
        not_done("reading carrier_hex_tbl failed, see the lines above",
                 "fix what it names and rerun; nothing was replaced")


def main():
    rebuild = "--rebuild" in sys.argv[1:]
    extra = [a for a in sys.argv[1:] if a != "--rebuild"]
    if extra:
        not_done("unrecognised argument " + extra[0],
                 "the only option is --rebuild")
    h3, h3i = h3_ready()
    print("h3 " + h3.__version__ + " verified")

    args = ["-At", "-f", PREPARE]
    if rebuild:
        args = ["-v", "rebuild=yes"] + args
    out = psql(args, what="the preparation step, step5_hex_reach_prepare.sql")
    lines = [ln for ln in out.splitlines() if ln.strip()]
    status = lines[-1] if lines else ""
    if not re.fullmatch(r"(compute|up_to_date)[|]r1:[0-9a-f]{32}:[0-9a-f]{32}:[0-9a-f]{32}", status):
        not_done("the preparation step returned an unexpected status: "
                 + repr(status), "report this line")
    state, fingerprint = status.split("|")
    if state == "up_to_date":
        print("the route test is already complete for these inputs, "
              "reporting only")

    if state == "compute":
        t0 = time.time()
        groups, n_cands = load_candidates(h3i)
        print("read %d candidates, %d paths, in %d provider and technology "
              "pairs, %.1f s" % (n_cands, 2 * n_cands, len(groups),
                                 time.time() - t0), flush=True)
        total_cells = int(psql(["-At", "-c",
            "SELECT count(*) FROM carrier_hex_tbl WHERE (provider_id, "
            "technology) IN (SELECT DISTINCT provider_id, technology "
            "FROM step5_candidate_tbl)"],
            what="counting the served cells").strip())
        rows = []
        seen = set()
        done_cells = 0
        t1 = time.time()
        last = t1
        for key, cells in stream_served(groups):
            pieces = Pieces(h3i, cells)
            for tract, which, site, tcell in groups[key]:
                how, size = judge(h3i, pieces, site, tcell)
                rows.append((key[0], key[1], tract, which, how, site, tcell,
                             size))
            seen.add(key)
            done_cells += len(cells)
            now = time.time()
            if now - last >= 10 or done_cells == total_cells:
                rate = done_cells / (now - t1) if now > t1 else 0.0
                left = (total_cells - done_cells) / rate / 60.0 if rate else 0.0
                print("%d of %d served cells, %d of %d pairs, %.1f min so far, "
                      "about %.1f min left" % (done_cells, total_cells,
                      len(seen), len(groups), (now - t1) / 60.0, left),
                      flush=True)
                last = now
        if done_cells != total_cells:
            not_done("read %d served cells but expected %d"
                     % (done_cells, total_cells),
                     "rerun; nothing was replaced")
        for key in sorted(set(groups) - seen):
            for tract, which, site, tcell in groups[key]:
                how, size = judge(h3i, None, site, tcell)
                rows.append((key[0], key[1], tract, which, how, site, tcell,
                             size))
        if len(rows) != 2 * n_cands:
            not_done("computed %d paths but there are %d"
                     % (len(rows), 2 * n_cands), "report this line")

        buf = io.StringIO()
        w = csv.writer(buf, lineterminator=chr(10))
        for pid, tech, tract, which, how, site, tcell, size in rows:
            w.writerow([pid, tech, tract, which,
                        "f" if how == "no route" else "t", how,
                        h3i.int_to_str(site), h3i.int_to_str(tcell),
                        "" if size is None else size])
        secs = round(time.time() - t0, 1)
        psql(["-1",
              "-c", "TRUNCATE step5_hex_reach_tbl",
              "-c", "\\copy step5_hex_reach_tbl (provider_id, technology, "
                    "tract_geoid, which, reachable, how, site_cell, tract_cell, "
                    "component_cells) FROM STDIN WITH (FORMAT csv)",
              "-c", "DELETE FROM step5_hex_reach_meta_tbl",
              "-c", "INSERT INTO step5_hex_reach_meta_tbl (fingerprint, seconds) "
                    "VALUES ('" + fingerprint + "', " + str(secs) + ")"],
             stdin_text=buf.getvalue(), what="saving the route test")
        psql(["-c", "ANALYZE step5_hex_reach_tbl"], what="analysing the result")
        print("route test computed and saved: %d paths in %.1f min"
              % (len(rows), secs / 60.0), flush=True)

    report = psql(["-f", REPORT], what="the report, step5_hex_reach_report.sql",
                  remedy="the route test itself is saved; fix what they name, "
                  "then rerun the same command, which only reports")
    sys.stdout.write(report)
    print("STEP 5 REACH DONE: every candidate path tested for a served route; "
          "results in step5_hex_reach_tbl and step5_hex_reach_choice_tbl")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

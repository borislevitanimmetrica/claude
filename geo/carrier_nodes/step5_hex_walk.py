"""Step 5, hexagon variant: walk every candidate path on the H3 grid.

WHAT IT DOES. For each of the step 5 candidates, it takes the H3 resolution 8
grid path from the tract centroid to the nearest site and to the second site,
then has PostgreSQL classify every interior cell as served, gap or unknown
against carrier_hex_tbl and bdc_hex_any_tbl. A path is continuous only when
every interior cell is served; gap and unknown cells both interrupt, per
boris 2026-11-03. The rule is set out in step5_hex_prepare.sql. The result goes to step5_hex_path_tbl, and
step5_hex_report.sql then makes the choice and compares it with the tract
walk, decision by decision.

HOW IT RUNS. Python does only the geometry, which costs microseconds per
cell. The database does the lookups, in 50 chunks, each committed with a done
marker, so a cancel loses at most one chunk and a rerun resumes. It talks to
the database only through psql, inheriting the usual PG environment, so no
database driver is needed.

EVERY OUTCOME ENDS IN ONE LINE beginning STEP 5 HEX DONE or STEP 5 HEX NOT
DONE, with the reason and what to do. No outcome ends in a traceback.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_walk.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_walk.py --rebuild

--rebuild discards a previous hexagon walk. Without it, a walk whose inputs
have changed stops and says so; nothing is discarded without asking.
"""

import csv
import io
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
PREPARE = os.path.join(HERE, "step5_hex_prepare.sql")
REPORT = os.path.join(HERE, "step5_hex_report.sql")
N_CHUNKS = 50
EXPECT_CELL = "88268c34c1fffff"
SELF = os.path.abspath(__file__)


def not_done(reason, remedy=None):
    print("STEP 5 HEX NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def psql(args, stdin_text=None, what="a database step"):
    cmd = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"] + args
    try:
        p = subprocess.run(cmd, input=stdin_text, capture_output=True,
                           text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH",
                 "run this from the same shell where psql works")
    if p.returncode != 0:
        tail = [ln for ln in (p.stderr or "").splitlines() if ln.strip()][-6:]
        print("  psql said:")
        for ln in tail:
            print("    " + ln)
        not_done(what + " failed, see the lines above",
                 "fix what they name and rerun; completed chunks are kept")
    return p.stdout


def h3_ready():
    try:
        import h3
    except ImportError:
        not_done("the h3 Python library is not installed for " + sys.executable,
                 'pip3 install --user --break-system-packages "h3>=4,<5"')
    got = h3.latlng_to_cell(39.0, -104.0, 8)
    if got != EXPECT_CELL:
        not_done("h3 " + h3.__version__ + " converted 39, -104 to " + got
                 + ", expected " + EXPECT_CELL,
                 "do not use this installation; report the two values")
    if not hasattr(h3, "grid_path_cells"):
        not_done("h3 " + h3.__version__ + " has no grid_path_cells, which "
                 "means it is not the 4.x series",
                 'pip3 install --user --break-system-packages "h3>=4,<5"')
    return h3


def chunk_expr():
    # Same chunk assignment as step5_walk.sql, so a chunk means the same
    # candidates in both variants.
    return ("mod(abs(('x' || substr(md5(c.provider_id::text || ':' || "
            "c.technology::text || ':' || c.tract_geoid), 1, 8))::bit(32)::int), "
            + str(N_CHUNKS) + ")")


def load_candidates():
    q = ("SELECT " + chunk_expr() + " AS chunk, c.provider_id, c.technology, "
         "c.tract_geoid, t.lat, t.lon, n.lat, n.lon, m.lat, m.lon "
         "FROM step5_candidate_tbl c "
         "JOIN census_tract_tbl t ON t.tract_geoid = c.tract_geoid "
         "JOIN provider_tech_site_osm_tbl n ON n.site_key = c.site_key "
         "JOIN provider_tech_site_osm_tbl m ON m.site_key = c.second_site_key "
         "WHERE NOT EXISTS (SELECT 1 FROM step5_hex_chunk_done_tbl d "
         "WHERE d.chunk = " + chunk_expr() + ")")
    out = psql(["-c", "\\copy (" + q + ") TO STDOUT WITH (FORMAT csv)"],
               what="reading the candidates")
    by_chunk = {}
    for row in csv.reader(io.StringIO(out)):
        if not row:
            continue
        k = int(row[0])
        by_chunk.setdefault(k, []).append(
            (int(row[1]), int(row[2]), row[3],
             float(row[4]), float(row[5]), float(row[6]),
             float(row[7]), float(row[8]), float(row[9])))
    return by_chunk


def interior(h3, a_lat, a_lon, b_lat, b_lon):
    ca = h3.latlng_to_cell(a_lat, a_lon, 8)
    cb = h3.latlng_to_cell(b_lat, b_lon, 8)
    if ca == cb:
        return True, []
    try:
        path = h3.grid_path_cells(ca, cb)
    except Exception:
        return False, []
    return True, list(path[1:-1])


def stage_csv(h3, k, rows):
    buf = io.StringIO()
    w = csv.writer(buf, lineterminator=chr(10))
    n_cells = 0
    for (pid, tech, tract, t_lat, t_lon, n_lat, n_lon, m_lat, m_lon) in rows:
        for which, lat, lon in (("nearest", n_lat, n_lon),
                                ("second", m_lat, m_lon)):
            ok, cells = interior(h3, t_lat, t_lon, lat, lon)
            n_cells += len(cells)
            w.writerow([k, pid, tech, tract, which,
                        "t" if ok else "f", len(cells),
                        "{" + ",".join(cells) + "}"])
    return buf.getvalue(), n_cells


CLASSIFY = """
BEGIN;
INSERT INTO step5_hex_path_tbl
       (provider_id, technology, tract_geoid, which, path_ok, interior_cells,
        served_cells, gap_cells, unknown_cells, uninterrupted)
SELECT s.provider_id, s.technology, s.tract_geoid, s.which, s.path_ok,
       s.n_interior,
       coalesce(x.served, 0), coalesce(x.gap, 0), coalesce(x.unknown, 0),
       CASE WHEN NOT s.path_ok THEN false
            WHEN s.n_interior = 0 THEN true
            ELSE coalesce(x.served, 0) = s.n_interior
       END
FROM step5_hex_stage_tbl s
LEFT JOIN LATERAL (
    SELECT count(*) FILTER (WHERE h.h3_res8_id IS NOT NULL) AS served,
           count(*) FILTER (WHERE h.h3_res8_id IS NULL
                              AND a.h3_res8_id IS NOT NULL) AS gap,
           count(*) FILTER (WHERE h.h3_res8_id IS NULL
                              AND a.h3_res8_id IS NULL) AS unknown
    FROM unnest(s.cells) AS u(cell)
    LEFT JOIN carrier_hex_tbl h
      ON h.provider_id = s.provider_id
     AND h.technology = s.technology
     AND h.h3_res8_id = u.cell
    LEFT JOIN bdc_hex_any_tbl a ON a.h3_res8_id = u.cell) x ON true
WHERE s.chunk = {k}
ON CONFLICT (provider_id, technology, tract_geoid, which) DO NOTHING;
INSERT INTO step5_hex_chunk_done_tbl (chunk, paths, cells, seconds)
VALUES ({k}, {paths}, {cells}, {secs});
COMMIT;
"""


def main():
    rebuild = "--rebuild" in sys.argv[1:]
    unknown = [a for a in sys.argv[1:] if a != "--rebuild"]
    if unknown:
        not_done("unrecognised argument " + unknown[0],
                 "the only option is --rebuild")
    h3 = h3_ready()
    print("h3 " + h3.__version__ + " verified")

    args = ["-f", PREPARE]
    if rebuild:
        args = ["-v", "rebuild=yes"] + args
    out = psql(args, what="the preparation step, step5_hex_prepare.sql")
    print("prepared")

    by_chunk = load_candidates()
    todo = sorted(by_chunk)
    if not todo:
        print("all chunks already walked")
    total_paths = sum(len(v) for v in by_chunk.values()) * 2
    done_secs = 0.0
    done_paths = 0
    for i, k in enumerate(todo, 1):
        t0 = time.time()
        rows = by_chunk[k]
        data, n_cells = stage_csv(h3, k, rows)
        psql(["-c", "TRUNCATE step5_hex_stage_tbl"],
             what="clearing the stage for chunk " + str(k))
        psql(["-c", "\\copy step5_hex_stage_tbl (chunk, provider_id, "
              "technology, tract_geoid, which, path_ok, n_interior, cells) "
              "FROM STDIN WITH (FORMAT csv)"],
             stdin_text=data, what="loading chunk " + str(k))
        psql(["-c", "ANALYZE step5_hex_stage_tbl"],
             what="analysing chunk " + str(k))
        secs = time.time() - t0
        sql = CLASSIFY.format(k=k, paths=len(rows) * 2, cells=n_cells,
                              secs=0)
        t1 = time.time()
        psql(["-f", "-"], stdin_text=sql,
             what="classifying chunk " + str(k))
        secs = time.time() - t0
        psql(["-c", "UPDATE step5_hex_chunk_done_tbl SET seconds = "
              + str(round(secs, 1)) + " WHERE chunk = " + str(k)],
             what="recording the time of chunk " + str(k))
        done_secs += secs
        done_paths += len(rows) * 2
        left = (done_secs / done_paths * (total_paths - done_paths) / 60.0
                if done_paths else 0.0)
        print("chunk %d of %d: %.1f s, %d paths, %d cells. About %.1f min left"
              % (i, len(todo), secs, len(rows) * 2, n_cells, left), flush=True)

    psql(["-c", "TRUNCATE step5_hex_stage_tbl"], what="clearing the stage")
    report = psql(["-f", REPORT], what="the report, step5_hex_report.sql")
    sys.stdout.write(report)
    print("STEP 5 HEX DONE: every candidate path walked on the H3 grid; "
          "results in step5_hex_path_tbl and step5_hex_choice_tbl")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "completed chunks are kept; rerun the same "
                 "command to resume")

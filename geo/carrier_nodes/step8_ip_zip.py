"""Step 8, the ITDK-BDC deliverable: every placed carrier range and the ZIP
codes it targets, in ip_zip_tbl.

A range placed by step 6 (ip_node_tbl) targets every ZIP its node serves
(node_zip_tbl, step 7 on the second pass): one row per range, node and ZIP,
zip_kind 'ZCTA' or 'single-building ZIP'. A range in both merge groups has
the ZIPs of both nodes (boris 2026-12-01).

A NODE THAT SERVES NO TRACT, boris 2026-12-05, answer (b): its ranges get
the ZCTA the node itself sits in, zip_kind 'ZCTA the node sits in'. That is
a point in polygon test, so it is asked of the Census Bureau geocoder,
geographies/coordinates, layer 2020 Census ZIP Code Tabulation Areas, one
node point at a time. A point in no ZCTA (water, outside the US) has none,
and its ranges target no ZIP; the report counts them. Answers are kept in
CACHE, one line per point, written as each arrives, so a run that stops
loses nothing and the next run asks only for the points still missing.

Writes ip_zip_tbl only. Ends in one line beginning STEP 8 DONE or STEP 8 NOT
DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step8_ip_zip.py
"""

import csv
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
CACHE = os.environ.get("NODE_ZCTA_CACHE", "/home/boris/geo/node_point_zcta.csv")
GEOCODER = os.environ.get("CENSUS_GEOCODER_URL", "https://geocoding.geo.census.gov")
RETRY_SECONDS = float(os.environ.get("GEOCODER_RETRY_SECONDS", "5"))
LAYER = "2020 Census ZIP Code Tabulation Areas"
NL = "\n"


def not_done(reason, remedy=None):
    print("STEP 8 NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def lit(s):
    return "'" + str(s).replace("'", "''") + "'"


def psql(args, what):
    try:
        p = subprocess.run(PSQL + args, capture_output=True, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH", "run this from the shell where psql works")
    if p.returncode != 0:
        for ln in [x for x in p.stderr.splitlines() if x.strip()][-3:]:
            print("  psql said: " + ln)
        not_done(what + " failed", "fix what it names and run this again")
    return p.stdout


def rows(query, what):
    out = psql(["-c", "COPY (" + query + ") TO STDOUT WITH (FORMAT csv)"], what)
    return [r for r in csv.reader(io.StringIO(out)) if r]


def built_by(rel, own):
    q = ("SELECT coalesce(obj_description(to_regclass(%s), 'pg_class'), '') LIKE %s"
         % (lit(rel), lit("%Built by " + own + ".%")))
    return rows(q, "checking " + rel)[0][0] == "t"


def key(lat, lon):
    return "%.6f,%.6f" % (float(lat), float(lon))


def read_cache():
    got = {}
    if os.path.exists(CACHE):
        with open(CACHE, newline="") as fh:
            for r in csv.reader(fh):
                if len(r) >= 3 and r[0] != "lat":
                    got[key(r[0], r[1])] = r[2]
    return got


def geocode(lat, lon):
    """The ZCTA the point is in, '' when it is in none."""
    q = urllib.parse.urlencode({"x": "%.6f" % lon, "y": "%.6f" % lat, "benchmark": "Public_AR_Current",
                                "vintage": "Current_Current", "layers": LAYER, "format": "json"})
    url = GEOCODER + "/geocoder/geographies/coordinates?" + q
    last = ""
    for attempt in range(4):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                body = json.loads(r.read().decode())
            geo = body["result"]["geographies"]
            zs = [g.get("ZCTA5") or g.get("GEOID") or "" for g in geo.get(LAYER, [])]
            zs = sorted(z for z in zs if z)
            return zs[0] if zs else ""
        except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError) as exc:
            last = str(exc)
            if attempt < 3:
                time.sleep(RETRY_SECONDS)
    not_done("the Census geocoder did not answer for %.6f, %.6f: %s" % (lat, lon, last),
             "check the network and run this again; the answers already received are kept in " + CACHE)


def main():
    if sys.argv[1:]:
        not_done("this script takes no arguments")
    for rel, own in (("ip_node_tbl", "step6_ip_node.sql"), ("node_zip_tbl", "step7_node_zcta.sql"),
                     ("headend_node_tbl", "carrier_node_merge.py")):
        if not built_by(rel, own):
            not_done(rel + " is missing or was not built by " + own,
                     "run sh /home/boris/geo/src/claude/geo/carrier_nodes/rerun_from_operator.sh")
    if rows("SELECT to_regclass('ip_zip_tbl') IS NOT NULL AND coalesce(obj_description(to_regclass('ip_zip_tbl'), "
            "'pg_class'), '') NOT LIKE '%Built by step8_ip_zip.py.%'", "checking ip_zip_tbl")[0][0] == "t":
        not_done("ip_zip_tbl exists and was not built by step8_ip_zip.py. NOTHING WAS DROPPED",
                 "rename or drop that table yourself, then run this again")
    stale = rows("SELECT count(*) FROM (SELECT DISTINCT node_id FROM ip_node_tbl) i "
                 "LEFT JOIN headend_node_tbl n ON n.node_id = i.node_id WHERE n.node_id IS NULL",
                 "checking the nodes of ip_node_tbl")[0][0]
    if stale != "0":
        not_done("%s nodes of ip_node_tbl are not in headend_node_tbl, so step 6 is from another merge" % stale,
                 "run sh /home/boris/geo/src/claude/geo/carrier_nodes/rerun_from_operator.sh")

    need = rows("SELECT i.node_id, n.lat, n.lon FROM (SELECT DISTINCT node_id FROM ip_node_tbl) i "
                "JOIN headend_node_tbl n ON n.node_id = i.node_id "
                "LEFT JOIN (SELECT DISTINCT node_id FROM node_zip_tbl) z ON z.node_id = i.node_id "
                "WHERE z.node_id IS NULL ORDER BY i.node_id", "reading the nodes that serve no tract")
    cache = read_cache()
    todo = sorted({key(r[1], r[2]) for r in need} - set(cache))
    print("%d nodes holding placed ranges serve no tract; %d of their points already answered in %s, %d to ask"
          % (len(need), len({key(r[1], r[2]) for r in need}) - len(todo), CACHE, len(todo)), flush=True)
    if todo:
        new = not os.path.exists(CACHE)
        with open(CACHE, "a", newline="") as fh:
            w = csv.writer(fh, lineterminator=NL)
            if new:
                w.writerow(["lat", "lon", "zcta", "answered_at"])
            t0 = last = time.time()
            for i, k in enumerate(todo, 1):
                la, lo = (float(x) for x in k.split(","))
                z = geocode(la, lo)
                w.writerow([k.split(",")[0], k.split(",")[1], z, time.strftime("%Y-%m-%d %H:%M:%S")])
                fh.flush()
                cache[k] = z
                if time.time() - last >= 10:
                    print("  %d of %d points asked, %.1f min so far" % (i, len(todo), (time.time() - t0) / 60.0),
                          flush=True)
                    last = time.time()

    tmp = tempfile.mkdtemp(prefix="step8_")
    try:
        path = os.path.join(tmp, "points.csv")
        with open(path, "w", newline="") as fh:
            w = csv.writer(fh, lineterminator=NL)
            for r in need:
                w.writerow([r[0], cache.get(key(r[1], r[2]), "")])
        sql = os.path.join(tmp, "build.sql")
        with open(sql, "w") as fh:
            fh.write("""
CREATE TEMP TABLE s8_point_tmp (node_id integer PRIMARY KEY, zcta text);
\\copy s8_point_tmp FROM '%s' WITH (FORMAT csv, NULL '')
BEGIN;
DROP TABLE IF EXISTS ip_zip_tbl;
CREATE TABLE ip_zip_tbl AS
SELECT i.network, i.provider_id, i.merge_group, i.node_id, z.zip, z.zip_kind
FROM ip_node_tbl i JOIN node_zip_tbl z ON z.node_id = i.node_id
UNION ALL
SELECT i.network, i.provider_id, i.merge_group, i.node_id, p.zcta, 'ZCTA the node sits in'
FROM ip_node_tbl i JOIN s8_point_tmp p ON p.node_id = i.node_id
WHERE p.zcta IS NOT NULL;
ALTER TABLE ip_zip_tbl ADD PRIMARY KEY (network, node_id, zip);
CREATE INDEX ip_zip_zip_ix ON ip_zip_tbl (zip);
COMMENT ON TABLE ip_zip_tbl IS 'The ITDK-BDC deliverable: each range step 6 placed (ip_node_tbl), its carrier, node and every ZIP that node serves (node_zip_tbl), or, for a node that serves no tract, the ZCTA the node sits in by the Census geocoder (boris 2026-12-05, answer b). Built by step8_ip_zip.py.';
COMMIT;
ANALYZE ip_zip_tbl;
\\echo
\\echo ===========================================================
\\echo STEP 8, THE DELIVERABLE: placed ranges and the ZIP codes they target.
\\echo ===========================================================
\\echo
SELECT CASE WHEN z.kinds IS NULL THEN 'c. no ZIP: its nodes serve no tract and sit in no ZCTA'
            WHEN z.kinds = 'ZCTA the node sits in' THEN 'b. the ZCTA its node sits in'
            WHEN z.kinds LIKE '%%ZCTA the node sits in%%' THEN 'b. the ZIPs one node serves and the ZCTA another sits in'
            ELSE 'a. the ZIPs its nodes serve' END AS source,
       count(*) AS ranges
FROM (SELECT DISTINCT network FROM ip_node_tbl) i
LEFT JOIN (SELECT network, string_agg(DISTINCT zip_kind, ', ' ORDER BY zip_kind) AS kinds
           FROM ip_zip_tbl GROUP BY network) z ON z.network = i.network
GROUP BY 1 ORDER BY 1;
\\echo
\\echo ZIP codes per placed range.
\\echo
SELECT CASE WHEN n = 0 THEN 'a. none' WHEN n = 1 THEN 'b. 1' WHEN n <= 3 THEN 'c. 2 to 3'
            WHEN n <= 10 THEN 'd. 4 to 10' WHEN n <= 30 THEN 'e. 11 to 30' ELSE 'f. over 30' END AS zips_per_range,
       count(*) AS ranges
FROM (SELECT i.network, count(DISTINCT z.zip) AS n
      FROM (SELECT DISTINCT network FROM ip_node_tbl) i
      LEFT JOIN ip_zip_tbl z ON z.network = i.network GROUP BY i.network) q
GROUP BY 1 ORDER BY 1;
""" % path.replace("'", "''"))
        out = psql(["-P", "pager=off", "-f", sql], "building ip_zip_tbl")
        print(out, end="")
    finally:
        for f in os.listdir(tmp):
            os.remove(os.path.join(tmp, f))
        os.rmdir(tmp)
    r = rows("SELECT (SELECT count(DISTINCT network) FROM ip_node_tbl), (SELECT count(*) FROM ip_zip_tbl), "
             "(SELECT count(DISTINCT network) FROM ip_zip_tbl)", "counting ip_zip_tbl")[0]
    print("STEP 8 DONE: %s placed ranges, %s with a ZIP, %s rows in ip_zip_tbl"
          % (r[0], r[2], r[1]))


if __name__ == "__main__":
    main()

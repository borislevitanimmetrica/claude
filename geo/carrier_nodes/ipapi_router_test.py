"""Test, by ip-api.com, whether a carrier's sites in one city are decisive.

boris 2026-12-01: "Run several IP addresses from each of two such routers
through ip-api.com and see which of the two carrier sites they report ...
Verizon FIOS in Cambridge, MA, where there's a long-distance routing centre
A and local distribution centre B to Cambridge customers. If ip-api.com
decisively localises IP addresses to A or B or both, we can live with
--devices all ... But scatter of unrelated geographies in ip-api.com (such
as long-distance links) for A would invalidate --devices all."

THE SITES are every node of the carrier in the merge, headend_node_tbl,
within --radius-km of a point. Selection was by city name first, and on
boris's data it matched Cambridge, Maryland, for Cambridge, MA. The default
point, 42.3687, -71.0863, is where ITDK nodes.geo puts Cambridge, MA on his
data. ITDK lasthop nodes are not sites: those 18 in Cambridge proved to be
customer addresses, Verizon Wireless and FiOS pools, not routers.

THE ADDRESSES of a site, up to --per-site of them:
  its devices, then the other interfaces ITDK knows on the same routers
  (itdk_link_member_tbl), when loaded
Each goes to ip-api.com in batches of up to 100, which the free service
allows 15 times a minute. Nothing is written to the database.

THE REPORT, per address: where ip-api puts it, the distance from its own
site, and which listed site is nearest to that point. Per site: how many
land within 2, 10 and 50 km of it, how many land nearest another listed
site, and how many land more than 50 km from every listed site, which is
the scatter boris's test looks for.

Usage, defaults Verizon (provider 131425), 6 km around Cambridge, MA, 10
addresses per node:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/ipapi_router_test.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/ipapi_router_test.py --provider 131425 --lat 42.3687 --lon -71.0863 --radius-km 6 --per-site 10
Ends in one line beginning IPAPI ROUTER TEST DONE or ... NOT DONE.
"""

import argparse
import csv
import io
import json
import math
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request

PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
URL = os.environ.get("IPAPI_URL", "http://ip-api.com")
FIELDS = "status,message,country,region,regionName,city,zip,lat,lon,isp,org,as,query"


def not_done(reason, remedy=None):
    print("IPAPI ROUTER TEST NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def lit(s):
    return "'" + str(s).replace("'", "''") + "'"


def psql_rows(query, what):
    try:
        p = subprocess.run(PSQL + ["-c", "COPY (" + query + ") TO STDOUT WITH (FORMAT csv)"],
                           capture_output=True, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH", "run this from the shell where psql works")
    if p.returncode != 0:
        for ln in [x for x in p.stderr.splitlines() if x.strip()][-3:]:
            print("  psql said: " + ln)
        not_done(what + " failed", "fix what it names and run this again")
    return [r for r in csv.reader(io.StringIO(p.stdout)) if r]


def exists(rel, own=None):
    q = "SELECT to_regclass(%s) IS NOT NULL" % lit(rel)
    if own:
        q = ("SELECT coalesce(obj_description(to_regclass(%s), 'pg_class'), '') LIKE %s "
             "AND coalesce(obj_description(to_regclass(%s), 'pg_class'), '') NOT LIKE '%%INCOMPLETE%%'"
             % (lit(rel), lit("%Built by " + own + ".%"), lit(rel)))
    return psql_rows(q, "checking " + rel)[0][0] == "t"


def km(a, b, c, d):
    dl = ((d - b + 540) % 360) - 180
    return 6371 * math.sqrt(math.radians(c - a) ** 2 +
                            (math.radians(dl) * math.cos(math.radians((a + c) / 2))) ** 2)


def ipapi(addrs):
    """ip-api answers, keyed by address, in batches of 100."""
    out = {}
    for i in range(0, len(addrs), 100):
        chunk = addrs[i:i + 100]
        for attempt in range(6):
            req = urllib.request.Request(URL + "/batch?fields=" + FIELDS,
                                         data=json.dumps(chunk).encode(),
                                         headers={"Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(req, timeout=60) as r:
                    body = json.loads(r.read().decode())
                    rl, ttl = r.headers.get("X-Rl"), r.headers.get("X-Ttl")
                break
            except urllib.error.HTTPError as exc:
                if exc.code == 429 and attempt < 5:
                    wait = int(exc.headers.get("X-Ttl") or 60) + 1
                    print("  ip-api: rate limited, waiting %d s" % wait, flush=True)
                    time.sleep(wait)
                    continue
                not_done("ip-api.com answered HTTP %d" % exc.code, "run this again later")
            except (urllib.error.URLError, OSError, ValueError) as exc:
                not_done("ip-api.com could not be reached: %s" % exc, "check the network and run this again")
        else:
            not_done("ip-api.com kept refusing with HTTP 429", "run this again in a few minutes")
        if not isinstance(body, list) or len(body) != len(chunk):
            not_done("ip-api.com answered a batch of %d with something else" % len(chunk))
        for a, g in zip(chunk, body):
            out[a] = g
        print("  ip-api: %d of %d addresses answered" % (len(out), len(addrs)), flush=True)
        if rl == "0" and i + 100 < len(addrs):
            wait = int(ttl or 60) + 1
            print("  ip-api: batch allowance used up, waiting %d s" % wait, flush=True)
            time.sleep(wait)
    return out


def main():
    ap = argparse.ArgumentParser(description="ip-api.com test of a carrier's sites in one city")
    ap.add_argument("--provider", type=int, default=131425)
    ap.add_argument("--lat", type=float, default=42.3687)
    ap.add_argument("--lon", type=float, default=-71.0863)
    ap.add_argument("--radius-km", type=float, default=6.0)
    ap.add_argument("--per-site", type=int, default=10)
    a = ap.parse_args()
    if not 1 <= a.per_site <= 100:
        not_done("--per-site must be between 1 and 100")
    if not 0 < a.radius_km <= 50:
        not_done("--radius-km must be over 0 and at most 50")
    for rel, own in (("headend_node_tbl", "carrier_node_merge.py"),
                     ("headend_node_member_tbl", "carrier_node_merge.py")):
        if not exists(rel, own):
            not_done(rel + " is missing or was not built by " + own,
                     "python3 /home/boris/geo/src/claude/geo/carrier_nodes/carrier_node_merge.py")
    P = a.provider
    dev_ip = "CASE WHEN m.member_kind = 'device' THEN m.member_id::inet END"
    dist = ("6371 * sqrt(pow(radians(n.lat - %r), 2) + pow(radians(((n.lon - %r + 540) - "
            "floor((n.lon - %r + 540) / 360) * 360) - 180) * cos(radians((n.lat + %r) / 2)), 2))"
            % (a.lat, a.lon, a.lon, a.lat))

    sites = {}
    for r in psql_rows(
            "SELECT n.node_id, n.merge_group, n.basis, n.lat, n.lon, "
            "coalesce(nullif(concat_ws(', ', nullif(n.street_line, ''), nullif(n.locality, ''), "
            "nullif(n.state, '')), ''), 'no street address'), "
            "n.devices, round((%s)::numeric, 2) FROM headend_node_tbl n "
            "WHERE n.provider_id = %d AND n.lat BETWEEN %r AND %r AND %s <= %r "
            "ORDER BY 8, n.node_id" % (dist, P, a.lat - 0.5, a.lat + 0.5, dist, a.radius_km),
            "finding the merge nodes"):
        sites["node " + r[0]] = {"lat": float(r[3]), "lon": float(r[4]),
                                 "label": "%s %s, %s devices, %s km from the point: %s"
                                          % (r[1], r[2], r[6], r[7], r[5]), "addrs": []}
    if sites:
        ids = ",".join(k.split()[1] for k in sites)
        sib = ""
        if exists("itdk_iface_tbl") and exists("itdk_link_member_tbl"):
            sib = (" UNION SELECT m.node_id, host(l.address), 2 FROM headend_node_member_tbl m "
                   "JOIN itdk_iface_tbl i ON i.address = %s "
                   "JOIN itdk_link_member_tbl l ON l.node_id = i.node_id AND l.address IS NOT NULL "
                   "WHERE m.node_id IN (%s)" % (dev_ip, ids))
        for r in psql_rows("SELECT m.node_id, host(%s), 1 FROM headend_node_member_tbl m "
                           "WHERE m.node_id IN (%s) AND m.member_kind = 'device'%s ORDER BY 1, 3, 2"
                           % (dev_ip, ids, sib), "reading the node addresses"):
            s = sites["node " + r[0]]
            if r[1] not in s["addrs"] and len(s["addrs"]) < a.per_site:
                s["addrs"].append(r[1])
    if not sites:
        not_done("no node of provider %d is within %.1f km of %.4f, %.4f"
                 % (P, a.radius_km, a.lat, a.lon), "check the provider id, or widen --radius-km")
    names = {}
    if exists("carrier_node_tbl"):
        allips = sorted({x for s in sites.values() for x in s["addrs"]})
        if allips:
            for r in psql_rows("SELECT host(node_ip), min(hostname) FROM carrier_node_tbl "
                               "WHERE node_ip IN (%s) GROUP BY 1" % ",".join(lit(x) + "::inet" for x in allips),
                               "reading the hostnames"):
                names[r[0]] = r[1]

    addrs = sorted({x for s in sites.values() for x in s["addrs"]})
    print("%d nodes of provider %d within %.1f km of %.4f, %.4f, %d addresses to ask ip-api.com about"
          % (len(sites), P, a.radius_km, a.lat, a.lon, len(addrs)), flush=True)
    for k in sites:
        print("  %-10s %.5f %.5f  %2d addresses  %s" % (k, sites[k]["lat"], sites[k]["lon"],
                                                         len(sites[k]["addrs"]), sites[k]["label"]))
    keys = list(sites)
    if len(keys) <= 12:
        print("  distance between nodes, km:")
        for i, x in enumerate(keys):
            for y in keys[i + 1:]:
                print("    %-10s %-10s %7.2f" % (x, y, km(sites[x]["lat"], sites[x]["lon"],
                                                       sites[y]["lat"], sites[y]["lon"])))
    if not addrs:
        not_done("no site has an address to test")
    geo = ipapi(addrs)

    scatter_total = 0
    for k in keys:
        s = sites[k]
        print()
        print("SITE %s, %s" % (k, s["label"]))
        print("  %-16s %-40s %-26s %8s  %-12s %8s  %s" % ("address", "hostname", "ip-api city", "km",
                                                          "nearest site", "km", "ip-api as"))
        own, near_other, scatter, bands, cities = 0, 0, 0, [0, 0, 0], set()
        dists = []
        for x in s["addrs"]:
            g = geo.get(x) or {}
            if g.get("status") != "success" or g.get("lat") is None:
                print("  %-16s %-40s %s" % (x, (names.get(x) or "")[:40],
                                            "ip-api: " + str(g.get("message") or g.get("status"))))
                continue
            d = km(s["lat"], s["lon"], g["lat"], g["lon"])
            best = min(keys, key=lambda y: km(sites[y]["lat"], sites[y]["lon"], g["lat"], g["lon"]))
            bd = km(sites[best]["lat"], sites[best]["lon"], g["lat"], g["lon"])
            if d <= bd + 0.01:
                best, bd = k, d
            dists.append(d)
            cities.add((g.get("city"), g.get("region")))
            for j, lim in enumerate((2, 10, 50)):
                if d <= lim:
                    bands[j] += 1
            if bd > 50:
                scatter += 1
            elif best == k:
                own += 1
            else:
                near_other += 1
            print("  %-16s %-40s %-26s %8.1f  %-12s %8.1f  %s" % (
                x, (names.get(x) or "")[:40], ("%s, %s" % (g.get("city"), g.get("region")))[:26], d,
                best, bd, (g.get("as") or "")[:40]))
        n = len(dists)
        scatter_total += scatter
        dists.sort()
        print("  %d located: median %s km from the site; within 2 km %d, 10 km %d, 50 km %d; "
              "nearest this site %d, nearest another listed site %d, over 50 km from every site %d; "
              "%d distinct cities" % (n, "%.1f" % dists[n // 2] if n else "-", bands[0], bands[1],
                                      bands[2], own, near_other, scatter, len(cities)))
    print()
    print("IPAPI ROUTER TEST DONE: %d sites, %d addresses, %d more than 50 km from every listed site"
          % (len(sites), len(addrs), scatter_total))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled; nothing was written anywhere")

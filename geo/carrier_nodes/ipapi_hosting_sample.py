"""How many ranges ip-api.com calls hosting, by how densely ranges share
their point. boris 2026-12-05: hosting is out of scope; the points holding
the most ranges with no node within building_max_km() were largely cloud
datacentres, and the placed ranges cluster at dense points the same way.

THE SAMPLE: the ranges step 6 placed and the ranges with no node of their
carrier within building_max_km() (ip_node_range_tbl), each banded as
city_point_verify.sql bands them, by how many ranges of the same carriers
share their point to 4 decimals. In each group and band, --per-band ranges
(default 100) in network-hash order, so the same ones come back on the same
data. One address per range, its middle one. ip-api is asked for its
hosting, proxy and mobile flags in batches of 100, which the free service
allows 15 times a minute.

Nothing is written to the database. Ends in one line beginning HOSTING
SAMPLE DONE or HOSTING SAMPLE NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/ipapi_hosting_sample.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/ipapi_hosting_sample.py --per-band 50
"""

import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ipapi_router_test as rt


def not_done(reason, remedy=None):
    print("HOSTING SAMPLE NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


rt.not_done = not_done
rt.FIELDS = "status,message,query,hosting,proxy,mobile"

BANDS = "CASE WHEN g.n = 1 THEN 'a. alone' WHEN g.n < 5 THEN 'b. 2 to 4' WHEN g.n < 10 THEN 'c. 5 to 9' " \
        "WHEN g.n < 20 THEN 'd. 10 to 19' WHEN g.n < 100 THEN 'e. 20 to 99' ELSE 'f. 100 or more' END"
GROUPS = (("placed", "placed"), ("no node within the limit", "no node of the carrier within building_max_km()"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--per-band", type=int, default=100)
    a = ap.parse_args()
    if a.per_band < 1:
        not_done("--per-band must be 1 or more")
    if not rt.exists("ip_node_range_tbl", "step6_ip_node.sql"):
        not_done("ip_node_range_tbl is missing or was not built by step6_ip_node.sql",
                 "run sh /home/boris/geo/src/claude/geo/carrier_nodes/rerun_from_operator.sh")
    q = ("WITH r AS (SELECT network, carriers, outcome, round(lat::numeric, 4) AS la, round(lon::numeric, 4) AS lo "
         "FROM ip_node_range_tbl), "
         "g AS (SELECT carriers, la, lo, count(*) AS n FROM r GROUP BY 1, 2, 3), "
         "b AS (SELECT r.network, r.outcome, " + BANDS + " AS band, "
         "row_number() OVER (PARTITION BY r.outcome, " + BANDS + " ORDER BY md5(r.network::text)) AS k "
         "FROM r JOIN g ON g.carriers = r.carriers AND g.la = r.la AND g.lo = r.lo "
         "WHERE r.outcome IN (" + ", ".join(rt.lit(x[1]) for x in GROUPS) + ")) "
         "SELECT outcome, band, network::text, host(CASE WHEN family(network) = 4 AND masklen(network) < 31 "
         "THEN network::inet + (2 ^ (32 - masklen(network)) / 2)::bigint "
         "WHEN family(network) = 6 AND masklen(network) < 127 THEN network::inet + 1 ELSE network::inet END) "
         "FROM b WHERE k <= %d ORDER BY 1, 2, 3" % a.per_band)
    sample = rt.psql_rows(q, "choosing the sample")
    if not sample:
        not_done("ip_node_range_tbl holds no placed range and none beyond the limit", "run step 6 first")
    addrs = sorted({r[3] for r in sample})
    print("asking ip-api about %d addresses, one per sampled range" % len(addrs), flush=True)
    got = rt.ipapi(addrs)

    print()
    print("HOSTING BY BAND. answered: ip-api status success. pct_hosting is of the answered.")
    print()
    head = "%-26s | %-14s | %6s | %8s | %7s | %11s | %5s | %6s" % (
        "group", "band", "ranges", "answered", "hosting", "pct_hosting", "proxy", "mobile")
    print(head)
    print("-" * len(head))
    for label, outcome in GROUPS:
        bands = sorted({r[1] for r in sample if r[0] == outcome})
        for band in bands + ["all"]:
            rs = [r for r in sample if r[0] == outcome and (band == "all" or r[1] == band)]
            ok = [got.get(r[3], {}) for r in rs if got.get(r[3], {}).get("status") == "success"]
            h = sum(1 for g in ok if g.get("hosting") is True)
            print("%-26s | %-14s | %6d | %8d | %7d | %11s | %5d | %6d" % (
                label, band, len(rs), len(ok), h,
                ("%.1f" % (100.0 * h / len(ok))) if ok else "", sum(1 for g in ok if g.get("proxy") is True),
                sum(1 for g in ok if g.get("mobile") is True)))
    print()
    print("HOSTING SAMPLE DONE: %d ranges sampled, %d addresses answered"
          % (len(sample), sum(1 for x in addrs if got.get(x, {}).get("status") == "success")))


if __name__ == "__main__":
    main()

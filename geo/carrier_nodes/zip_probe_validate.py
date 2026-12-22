"""The validation probe: does ip-api.com, asked again today, put an address
of a placed range in one of the ZIPs ip_zip_tbl gives that range?

WHY. The stored comparison (ip-api's ZIP is among the range's ZIPs for
190,327 of 242,972 placed ranges, boris's run of 2026-12-07) uses the ZIP
ip-api gave when the range was probed, which may be old, and the same ZIP
helped place the range. A fresh answer for one address inside the range is
a separate reading. It is still ip-api, so agreement is consistency with
ip-api, not proof of the true ZIP.

THE SAMPLE. The ranges of ip_zip_tbl, in two bands each:
  ZIP set size   how many ZIPs ip_zip_tbl gives the range: 1, 2 to 3, 4 to
                 10, 11 to 30, over 30. A larger set agrees more easily, so
                 the bands keep that visible
  probe age      the age of the stored probe, ip2city_dbiplite_probe_tbl
                 ran_at: under 30 days, 30 to 180, 180 to 365, over 365,
                 unknown
--per-cell ranges per pair of bands, default 120, in network-hash order so
the same ranges come back on the same data: 25 cells, at most 3,000
addresses. One address per range, its middle one, as ipapi_hosting_sample.py
takes it, asked in batches of 100, which the free service allows 15 times a
minute.

THE ADDRESS ASKED, boris 2026-12-20: the address the prober asked about,
the query column of ip2city_dbiplite_probe_tbl, when that column exists and
holds an IPv4 address inside the range; else the middle address. So a fresh
ZIP that differs from the stored one is the effect of time, not of another
address. address_source says which, and the report splits by it.

PER ADDRESS: fresh in set, the fresh ZIP is in the range's ZIP set; stored
in set, the stored ZIP is; fresh is stored, the two ZIPs are equal. An
address ip-api does not answer, or answers with no ZIP, is counted apart.

WRITES zip_probe_validate_tbl, one row per sampled range, replaced each
run, and nothing else. Ends in one line beginning ZIP PROBE DONE or ZIP
PROBE NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/zip_probe_validate.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/zip_probe_validate.py --per-cell 40
"""

import argparse
import csv
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ipapi_router_test as rt

OWN = "Built by zip_probe_validate.py."
NL = chr(10)


def not_done(reason, remedy=None):
    print("ZIP PROBE NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


rt.not_done = not_done
rt.FIELDS = "status,message,query,zip,city,region"

SIZE = ("CASE WHEN s.n = 1 THEN 'a. 1' WHEN s.n <= 3 THEN 'b. 2 to 3' WHEN s.n <= 10 THEN 'c. 4 to 10' "
        "WHEN s.n <= 30 THEN 'd. 11 to 30' ELSE 'e. over 30' END")
AGE = ("CASE WHEN p.ran_at IS NULL THEN 'e. unknown' WHEN p.ran_at > now() - interval '30 days' THEN 'a. under 30 days' "
       "WHEN p.ran_at > now() - interval '180 days' THEN 'b. 30 to 180 days' "
       "WHEN p.ran_at > now() - interval '365 days' THEN 'c. 180 to 365 days' ELSE 'd. over 365 days' END")
STORED = ("(CASE WHEN p.query::text ~ '^((25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])[.]){3}(25[0-5]|2[0-4][0-9]|1?[0-9]?[0-9])$' THEN CASE WHEN "
          "p.query::text::inet <<= s.network THEN host(p.query::text::inet) END END)")
MIDDLE = ("host(CASE WHEN family(s.network) = 4 AND masklen(s.network) < 31 "
          "THEN s.network::inet + (2 ^ (32 - masklen(s.network)) / 2)::bigint "
          "WHEN family(s.network) = 6 AND masklen(s.network) < 127 THEN s.network::inet + 1 ELSE s.network::inet END)")

DDL = """
DROP TABLE IF EXISTS zip_probe_validate_tbl;
CREATE TABLE zip_probe_validate_tbl (
    network      cidr PRIMARY KEY,
    address      inet NOT NULL,
    size_band    text NOT NULL,
    age_band     text NOT NULL,
    zips         integer NOT NULL,
    stored_zip   text,
    fresh_status text NOT NULL,
    fresh_zip    text,
    fresh_in_set boolean,
    stored_in_set boolean,
    fresh_is_stored boolean,
    address_source text NOT NULL);
COMMENT ON TABLE zip_probe_validate_tbl IS 'The validation probe: a sample of the ranges of ip_zip_tbl by ZIP set size and stored probe age, one address each asked of ip-api.com again, and whether the fresh ZIP, and the stored one, is in the range ZIP set. Built by zip_probe_validate.py.';
"""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--per-cell", type=int, default=120)
    a = ap.parse_args()
    if not 1 <= a.per_cell <= 1000:
        not_done("--per-cell must be from 1 to 1000")
    for rel, own in (("ip_zip_tbl", "step8_ip_zip.py"), ("ip_node_range_tbl", "step6_ip_node.sql")):
        if not rt.exists(rel, own):
            not_done(rel + " is missing or was not built by " + own,
                     "run sh /home/boris/geo/src/claude/geo/carrier_nodes/rerun_from_operator.sh")
    miss = rt.psql_rows("SELECT v.c FROM (VALUES ('network'), ('zip'), ('ran_at')) AS v(c) "
                        "WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i WHERE i.table_schema = current_schema() "
                        "AND i.table_name = 'ip2city_dbiplite_probe_tbl' AND i.column_name = v.c)", "checking the columns")
    if miss:
        not_done("ip2city_dbiplite_probe_tbl lacks the columns " + ", ".join(r[0] for r in miss),
                 "report this line; nothing was changed")
    clash = rt.psql_rows("SELECT 1 WHERE to_regclass('zip_probe_validate_tbl') IS NOT NULL AND "
                         "coalesce(obj_description(to_regclass('zip_probe_validate_tbl'), 'pg_class'), '') "
                         "NOT LIKE '%" + OWN + "%'", "checking zip_probe_validate_tbl")
    if clash:
        not_done("zip_probe_validate_tbl exists and was not built by this program. NOTHING WAS DROPPED",
                 "tell me what it is before anything replaces it")
    q = ("WITH s AS (SELECT network, count(DISTINCT zip) AS n, string_agg(DISTINCT zip, ' ' ORDER BY zip) AS zips "
         "FROM ip_zip_tbl GROUP BY network), "
         "b AS (SELECT s.network, s.n, s.zips, " + SIZE + " AS size_band, " + AGE + " AS age_band, "
         "left(btrim(p.zip), 5) AS stored_zip, " + MIDDLE + " AS address FROM s "
         "LEFT JOIN ip2city_dbiplite_probe_tbl p ON p.network = s.network AND p.mobile_transit = 'f'), "
         "k AS (SELECT b.*, row_number() OVER (PARTITION BY size_band, age_band ORDER BY md5(network::text)) AS k FROM b) "
         "SELECT network::text, address, size_band, age_band, n, coalesce(stored_zip, ''), zips FROM k "
         "WHERE k <= %d ORDER BY size_band, age_band, network" % a.per_cell)
    has_tier = rt.psql_rows("SELECT 1 FROM information_schema.columns WHERE table_schema = current_schema() "
                            "AND table_name = 'ip2city_dbiplite_probe_tbl' AND column_name = 'mobile_transit'",
                            "checking mobile_transit")
    if not has_tier:
        q = q.replace(" AND p.mobile_transit = 'f'", "")
    has_query = rt.psql_rows("SELECT 1 FROM information_schema.columns WHERE table_schema = current_schema() "
                             "AND table_name = 'ip2city_dbiplite_probe_tbl' AND column_name = 'query'",
                             "checking the query column")
    if has_query:
        q = q.replace(MIDDLE + " AS address", "coalesce(" + STORED + ", " + MIDDLE + ") AS address, "
                      "CASE WHEN " + STORED + " IS NOT NULL THEN 'the stored probe address' ELSE "
                      "'the middle of the range' END AS address_source")
    else:
        print("NOTE: ip2city_dbiplite_probe_tbl has no query column, so the middle address of each range is asked",
              flush=True)
        q = q.replace(MIDDLE + " AS address", MIDDLE + " AS address, 'the middle of the range' AS address_source")
    q = q.replace("SELECT network::text, address, size_band, age_band, n, coalesce(stored_zip, ''), zips FROM k",
                  "SELECT network::text, address, size_band, age_band, n, coalesce(stored_zip, ''), zips, "
                  "address_source FROM k")
    if q.count("address_source") != 2:
        not_done("the sample query could not be composed", "report this line; nothing was changed")
    sample = rt.psql_rows(q, "choosing the sample")
    if not sample:
        not_done("ip_zip_tbl holds no range", "run the rerun to step 8 first")
    addrs = sorted({r[1] for r in sample})
    print("asking ip-api about %d addresses, one per sampled range, in %d cells of ZIP set size and probe age"
          % (len(addrs), len({(r[2], r[3]) for r in sample})), flush=True)
    got = rt.ipapi(addrs)

    rows = []
    for net, addr, size, age, n, stored, zips, source in sample:
        zset = set(zips.split())
        g = got.get(addr, {})
        fz = (g.get("zip") or "").strip()[:5] if g.get("status") == "success" else ""
        status = "no answer" if g.get("status") != "success" else ("no ZIP" if not fz else "ZIP")
        rows.append([net, addr, size, age, n, stored or "", status, fz,
                     ("t" if fz in zset else "f") if fz else "",
                     ("t" if stored in zset else "f") if stored else "",
                     ("t" if fz == stored else "f") if fz and stored else "", source])
    tmp = tempfile.mkdtemp(prefix="zip_probe_")
    try:
        path = os.path.join(tmp, "p.csv")
        with open(path, "w", newline="") as fh:
            csv.writer(fh, lineterminator=NL).writerows(rows)
        p = subprocess.run(rt.PSQL + ["-1", "-c", DDL, "-c", "\\copy zip_probe_validate_tbl FROM '" + path
                                      + "' WITH (FORMAT csv, NULL '')"], capture_output=True, text=True)
        if p.returncode != 0:
            for ln in [x for x in (p.stderr or "").splitlines() if x.strip()][-5:]:
                print("    " + ln)
            not_done("saving zip_probe_validate_tbl failed, see the lines above", "report them")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    def line(label, rs):
        z = [r for r in rs if r[6] == "ZIP"]
        st = [r for r in rs if r[9]]
        both = [r for r in rs if r[10]]
        f_in = sum(1 for r in z if r[8] == "t")
        s_in = sum(1 for r in st if r[9] == "t")
        same = sum(1 for r in both if r[10] == "t")
        pct = lambda k, m: ("%.1f" % (100.0 * k / m)) if m else ""
        print("%-30s | %7d | %8d | %7d | %12d | %9s | %10s | %13s" % (
            label, len(rs), len(z), len(rs) - len(z), f_in, pct(f_in, len(z)), pct(s_in, len(st)),
            pct(same, len(both))))

    head = "%-30s | %7s | %8s | %7s | %12s | %9s | %10s | %13s" % (
        "band", "ranges", "with_zip", "no_zip", "fresh_in_set", "pct_fresh", "pct_stored", "pct_unchanged")
    print()
    print("FRESH ip-api ZIPs AGAINST THE ZIP SETS. pct_fresh: of the addresses with a fresh ZIP, the share in the")
    print("range's ZIP set; pct_stored: the same for the stored ZIP; pct_unchanged: fresh ZIP equals the stored one.")
    print("no_zip counts the addresses ip-api did not answer or answered with no ZIP.")
    for title, col in (("BY ZIP SET SIZE", 2), ("BY STORED PROBE AGE", 3), ("BY THE ADDRESS ASKED", 11)):
        print()
        print(title)
        print(head)
        print("-" * len(head))
        for band in sorted({r[col] for r in rows}):
            line(band, [r for r in rows if r[col] == band])
        line("all", rows)
    print()
    print("ZIP PROBE DONE: %d ranges sampled, %d with a fresh ZIP, %d of those in their range's ZIP set"
          % (len(rows), sum(1 for r in rows if r[6] == "ZIP"), sum(1 for r in rows if r[8] == "t")))


if __name__ == "__main__":
    main()

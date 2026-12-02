"""Write the two ip-api name sheets for boris to fill, limited to the names
step 6 needs: the ip-api isp names of fixed ranges for which neither of the
approved maps found a carrier (step 6 outcome 'no carrier identified'), and
that are not yet decided in ipapi_bdc_name_map_tbl. Ordered by how many such
ranges each name holds, so filling from the top places the most ranges.

  /home/boris/geo/carrier_name_candidates.tsv
      names with name-match candidates from carrier_name_match.sql, up to
      five rows per name, one candidate BDC brand per row. Fill the last
      column, approved, on ONE row of a name: the BDC brand name to use
      (copy it from brand_name), or NOT A CARRIER, or leave it blank.
  /home/boris/geo/carrier_name_unmatched.tsv
      names with no candidate. Fill bdc_brand_name_you_give the same way.

The layout is the one load_name_map.sql reads, column for column; the
second column holds the fixed ranges step 6 could not place for the name.
Then load_name_map.sql loads the answers.

NEVER OVERWRITES AN ANSWER. If either sheet already on disk has any answer
filled in, nothing is written and it says so. Otherwise the sheet on disk is
kept as .prev before the new one is written.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/step6_name_sheets.py
Ends in one line beginning NAME SHEETS DONE or NAME SHEETS NOT DONE.
"""

import csv
import os
import shutil
import subprocess
import sys

CAND = "carrier_name_candidates.tsv"
UNM = "carrier_name_unmatched.tsv"
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]

PRECHECK = r"""
DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(v.t || '.' || v.c, ', ') INTO missing
    FROM (VALUES ('ip_node_range_tbl', 'isp'), ('ip_node_range_tbl', 'id_source'),
                 ('ipapi_bdc_name_map_tbl', 'ipapi_name'),
                 ('ipapi_name_candidate_tbl', 'ipapi_name'), ('ipapi_name_candidate_tbl', 'rank_for_name'),
                 ('ipapi_name_candidate_tbl', 'tier'), ('ipapi_name_candidate_tbl', 'provider_id'),
                 ('ipapi_name_candidate_tbl', 'brand_name'), ('ipapi_name_candidate_tbl', 'shared_tokens'),
                 ('ipapi_name_candidate_tbl', 'compact_equal'),
                 ('ipapi_name_candidate_tbl', 'brand_within_name'),
                 ('ipapi_name_candidate_tbl', 'name_within_brand'),
                 ('ip2city_dbiplite_probe_tbl', 'isp'), ('ip2city_dbiplite_probe_tbl', 'org'),
                 ('ip2city_dbiplite_probe_tbl', 'as'),
                 ('ip2city_dbiplite_probe_tbl', 'mobile_transit')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = v.t AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %', missing;
    END IF;
    IF coalesce(obj_description(to_regclass('ip_node_range_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by step6_ip_node.sql.%' THEN
        RAISE EXCEPTION 'ip_node_range_tbl was not built by step6_ip_node.sql';
    END IF;
END
$precheck$;
"""

FOCUS = """
CREATE TEMP TABLE ns_focus_tmp AS
SELECT r.isp AS ipapi_name, count(*) AS unplaced
FROM ip_node_range_tbl r
WHERE r.id_source = 'no carrier identified' AND coalesce(btrim(r.isp), '') <> ''
  AND NOT EXISTS (SELECT 1 FROM ipapi_bdc_name_map_tbl m WHERE m.ipapi_name = r.isp)
GROUP BY r.isp;
CREATE TEMP TABLE ns_probe_tmp AS
SELECT p.isp AS ipapi_name,
       count(*) FILTER (WHERE p.mobile_transit = 'f') AS zip_capable,
       count(*) FILTER (WHERE p.mobile_transit IN ('m', 't')) AS dma_only,
       count(*) FILTER (WHERE p.mobile_transit IS NULL) AS unclassified,
       min(p.org) AS org, min(p."as") AS as_
FROM ip2city_dbiplite_probe_tbl p
WHERE p.isp IN (SELECT ipapi_name FROM ns_focus_tmp)
GROUP BY p.isp;
"""

CAND_Q = ("COPY (SELECT f.ipapi_name, f.unplaced AS unplaced_fixed_ranges, c.rank_for_name, c.tier, "
          "c.provider_id, c.brand_name, c.shared_tokens, c.compact_equal, c.brand_within_name, "
          "c.name_within_brand, p.org AS ipapi_org, p.as_ AS ipapi_as, p.zip_capable AS zip_capable_ranges, "
          "p.dma_only AS dma_only_ranges, p.unclassified AS unclassified_ranges, NULL::text AS approved "
          "FROM ns_focus_tmp f JOIN ipapi_name_candidate_tbl c ON c.ipapi_name = f.ipapi_name "
          "LEFT JOIN ns_probe_tmp p ON p.ipapi_name = f.ipapi_name "
          "ORDER BY f.unplaced DESC, f.ipapi_name, c.rank_for_name) "
          "TO STDOUT WITH (FORMAT csv, DELIMITER E'\\t', HEADER true)")

UNM_Q = ("COPY (SELECT f.ipapi_name, f.unplaced AS unplaced_fixed_ranges, p.zip_capable AS zip_capable_ranges, "
         "p.dma_only AS dma_only_ranges, p.unclassified AS unclassified_ranges, p.org AS ipapi_org, "
         "p.as_ AS ipapi_as, NULL::text AS bdc_brand_name_you_give "
         "FROM ns_focus_tmp f LEFT JOIN ns_probe_tmp p ON p.ipapi_name = f.ipapi_name "
         "WHERE NOT EXISTS (SELECT 1 FROM ipapi_name_candidate_tbl c WHERE c.ipapi_name = f.ipapi_name) "
         "ORDER BY f.unplaced DESC, f.ipapi_name) "
         "TO STDOUT WITH (FORMAT csv, DELIMITER E'\\t', HEADER true)")

COVER_Q = ("SELECT n, count(*) OVER () AS names, sum(unplaced) OVER () AS total, "
           "sum(unplaced) OVER (ORDER BY unplaced DESC, ipapi_name) AS cum, "
           "EXISTS (SELECT 1 FROM ipapi_name_candidate_tbl c WHERE c.ipapi_name = x.ipapi_name) AS has_cand "
           "FROM (SELECT ipapi_name, unplaced, row_number() OVER (ORDER BY unplaced DESC, ipapi_name) AS n "
           "FROM ns_focus_tmp) x ORDER BY n")

NONAME_Q = ("SELECT count(*) FROM ip_node_range_tbl WHERE id_source = 'no carrier identified' "
            "AND coalesce(btrim(isp), '') = ''")


def not_done(reason, remedy=None):
    print("NAME SHEETS NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def answers_in(path):
    """Filled answers in the last column of an existing sheet."""
    try:
        with open(path, newline="", encoding="utf-8") as fh:
            rows = list(csv.reader(fh, delimiter="\t"))
    except (OSError, UnicodeDecodeError, csv.Error) as exc:
        not_done("cannot read %s: %s. Nothing was written" % (path, exc),
                 "move it aside yourself if it is not a sheet you filled")
    return sum(1 for r in rows[1:] if r and r[-1].strip())


def main():
    d = "/home/boris/geo"
    args = sys.argv[1:]
    if args:
        if len(args) == 2 and args[0] == "--dir":
            d = args[1]
        else:
            not_done("the only argument is --dir followed by a directory",
                     "run it with no argument to write to /home/boris/geo")
    if not os.path.isdir(d):
        not_done(d + " is not a directory")
    paths = {k: os.path.join(d, k) for k in (CAND, UNM)}
    for k, p in paths.items():
        if os.path.exists(p):
            n = answers_in(p)
            if n:
                not_done("%s already has %d answers filled in. NOTHING WAS WRITTEN, so they "
                         "are not lost" % (p, n),
                         "load them first with psql -X -f /home/boris/geo/src/claude/geo/"
                         "carrier_nodes/load_name_map.sql, then run this again")

    sql = PRECHECK + FOCUS
    outs = {}
    for k, q in ((CAND, CAND_Q), (UNM, UNM_Q), ("cover", COVER_Q), ("noname", NONAME_Q)):
        flags = ["-At", "-F", "\t"] if k in ("cover", "noname") else []
        try:
            p = subprocess.run(PSQL + flags + ["-c", sql, "-c", q], capture_output=True, text=True)
        except FileNotFoundError:
            not_done("psql was not found on the PATH", "run this from the shell where psql works")
        if p.returncode != 0:
            tail = [ln for ln in p.stderr.splitlines() if ln.strip()][-3:]
            for ln in tail:
                print("  psql said: " + ln)
            remedy = "fix what it names and run this again; nothing was written"
            if "ipapi_name_candidate_tbl" in p.stderr:
                remedy = ("build the candidates first: psql -X -f /home/boris/geo/src/claude/geo/"
                          "carrier_nodes/carrier_name_match.sql (it also writes these two sheets, "
                          "which this then replaces), then run this again")
            elif "ip_node_range_tbl" in p.stderr:
                remedy = ("run step 6 first: psql -X -f /home/boris/geo/src/claude/geo/"
                          "carrier_nodes/step6_ip_node.sql")
            not_done("reading the database failed. Nothing was written", remedy)
        outs[k] = p.stdout

    for k, p in paths.items():
        if os.path.exists(p):
            shutil.copy2(p, p + ".prev")
        tmp = p + ".new"
        with open(tmp, "w", encoding="utf-8", newline="") as fh:
            fh.write(outs[k])
        os.replace(tmp, p)

    rows = [ln.split("\t") for ln in outs["cover"].splitlines() if ln.strip()]
    noname = int(outs["noname"].strip() or 0)
    print("Fixed ranges step 6 could not give a carrier, and whose ip-api name is undecided:")
    if not rows:
        print("  none.")
    else:
        names, total = int(rows[0][1]), int(rows[0][2])
        cand = sum(1 for r in rows if r[4] == "t")
        print("  %d names, %d ranges; %d names in the candidate sheet, %d in the unmatched sheet"
              % (names, total, cand, names - cand))
        print("  answering the first N names, in sheet order, would give a carrier to:")
        for n in (10, 25, 50, 100, 200, 500, 1000):
            if n <= names:
                cum = int(rows[n - 1][3])
                print("    %5d names  %9d ranges  %5.1f per cent" % (n, cum, 100.0 * cum / total))
    print("  %d more such ranges have no ip-api isp name, so no sheet can place them" % noname)
    print("  Answer on one row per name. The previous sheets, which held no answers, are kept as .prev.")
    print("NAME SHEETS DONE: %s and %s" % (paths[CAND], paths[UNM]))


if __name__ == "__main__":
    main()

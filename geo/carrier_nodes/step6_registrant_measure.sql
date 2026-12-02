-- ---------------------------------------------------------------------------
-- WHO HOLDS THE FIXED RANGES, measured for boris's ruling of 2026-12-01: a
-- range whose registrant is not a carrier is out of the scope of the
-- ITDK-BDC integration, even where a carrier's AS routes it. READ ONLY.
--
-- ip-api gives three names per range: isp, org and the "as" text. Step 6
-- finds the carrier by the AS alone. This counts, among the fixed ranges,
-- how often org is empty, equals isp, or names someone else, by step 6
-- outcome; and lists the largest names among the ranges with no carrier.
-- Whether org is the registrant is my reading of the ip-api fields, not
-- verified; the lists below are there to check it.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/step6_registrant_measure.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
BEGIN
    IF coalesce(obj_description(to_regclass('ip_node_range_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by step6_ip_node.sql.%' THEN
        RAISE EXCEPTION 'ip_node_range_tbl is missing or was not built by step6_ip_node.sql. Nothing was measured.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = current_schema()
                   AND table_name = 'ip2city_dbiplite_probe_tbl' AND column_name = 'org') THEN
        RAISE EXCEPTION 'ip2city_dbiplite_probe_tbl has no org column. Nothing was measured.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE rg_tmp AS
SELECT r.network, r.outcome, r.isp, p.org, p."as" AS as_text,
       CASE WHEN coalesce(btrim(p.org), '') = '' THEN 'a. org empty'
            WHEN lower(btrim(p.org)) = lower(btrim(coalesce(r.isp, ''))) THEN 'b. org equals isp'
            ELSE 'c. org names someone else' END AS registrant
FROM ip_node_range_tbl r
JOIN ip2city_dbiplite_probe_tbl p ON p.network = r.network;
CREATE INDEX ON rg_tmp (isp);
ANALYZE rg_tmp;

\echo
\echo The fixed ranges by whether org names someone other than the isp, by
\echo step 6 outcome.
\echo
SELECT registrant,
       count(*) AS ranges,
       count(*) FILTER (WHERE outcome = 'placed') AS placed,
       count(*) FILTER (WHERE outcome = 'no carrier identified') AS no_carrier
FROM rg_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo The 25 placed ranges in the largest groups whose org names someone else,
\echo by isp and org, to judge whether org is a customer of the carrier.
\echo
SELECT isp, org, min(as_text) AS an_as, count(*) AS placed_ranges
FROM rg_tmp WHERE outcome = 'placed' AND registrant = 'c. org names someone else'
GROUP BY 1, 2 ORDER BY 4 DESC, 1, 2 LIMIT 25;

\echo
\echo The 25 isp names holding the most ranges with no carrier, with their
\echo commonest org and an AS.
\echo
SELECT isp, (SELECT r2.org FROM rg_tmp r2 WHERE r2.isp = x.isp AND r2.outcome = 'no carrier identified'
             GROUP BY r2.org ORDER BY count(*) DESC, r2.org NULLS LAST LIMIT 1) AS commonest_org,
       an_as, ranges
FROM (SELECT isp, min(as_text) AS an_as, count(*) AS ranges FROM rg_tmp
      WHERE outcome = 'no carrier identified' GROUP BY isp) x
ORDER BY ranges DESC, isp LIMIT 25;

\echo
\echo STEP 6 REGISTRANT MEASURE DONE

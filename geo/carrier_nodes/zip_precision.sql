\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- FIXING MY OWN INTEGER DIVISION BUG, 2026-11-28.
--
-- zip_deliverable.sql statement 4 bucketed the land share of each tract's
-- dominant ZIP into four bands and returned only two, 50.9 percent at "95
-- percent or more" and 49.1 percent at "under 60 percent", with both middle
-- bands empty. A continuous ratio cannot do that. The cause is that
--     shared_land_m2 / tract_land_m2
-- is INTEGER division when both columns are an integer type, so it returns 1
-- when the ZIP covers the whole tract and 0 otherwise. The two populated
-- bands were share = 1 and share = 0, not a distribution.
--
-- Statement 1 prints the declared types so the diagnosis is on screen rather
-- than asserted, and every ratio below carries an explicit numeric cast.
--
-- WHY THIS MATTERS FOR THE DELIVERABLE. The subsystem targets by ZIP. Tract
-- to ZIP is not one to one, averaging 1.98 ZIPs per tract, so the share of
-- tracts that are effectively a single ZIP is the precision CEILING on
-- tract-based ZIP assignment, whatever step 5 does about headends. If that
-- ceiling is low, block level assignment is required rather than optional,
-- and the TIGER tabblock20 load that step 5 needs anyway would also supply it.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('tract2zip_tbl'), ('step4_tech_tbl'),
                 ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was reported.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. THE PROOF OF THE BUG. If these two columns are an
\echo integer type then the previous run divided integers and its share
\echo column could only ever be 1 or 0. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
SELECT column_name, data_type, numeric_precision, numeric_scale
FROM information_schema.columns
WHERE table_schema = 'public' AND table_name = 'tract2zip_tbl'
ORDER BY ordinal_position;

\echo
\echo The same ratio computed both ways on five real tracts. If bad_share is
\echo only ever 1 or 0 while good_share varies, the bug is confirmed.
\echo
SELECT t.tract_geoid, t.zip, t.shared_land_m2, t.tract_land_m2,
       t.shared_land_m2 / nullif(t.tract_land_m2, 0) AS bad_share,
       round(t.shared_land_m2::numeric
             / nullif(t.tract_land_m2::numeric, 0), 4) AS good_share
FROM tract2zip_tbl t
WHERE t.tract_land_m2 > 0
  AND t.shared_land_m2 < t.tract_land_m2
  AND t.shared_land_m2 > 0
ORDER BY t.tract_geoid
LIMIT 5;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. THE REAL PRECISION DISTRIBUTION, with the cast.
\echo EXPECT UNDER A MINUTE. This is the ceiling on tract based ZIP
\echo assignment for the tracts step 4 actually placed.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS tract_zip_dominant_tbl;
CREATE TABLE tract_zip_dominant_tbl AS
SELECT DISTINCT ON (t.tract_geoid)
       t.tract_geoid, t.zip AS dominant_zip,
       round(t.shared_land_m2::numeric
             / nullif(t.tract_land_m2::numeric, 0), 6) AS share
FROM tract2zip_tbl t
WHERE t.tract_land_m2 > 0
ORDER BY t.tract_geoid, t.shared_land_m2 DESC, t.zip;

CREATE INDEX tzd_tract_ix ON tract_zip_dominant_tbl (tract_geoid);
CREATE INDEX tzd_zip_ix ON tract_zip_dominant_tbl (dominant_zip);
ANALYZE tract_zip_dominant_tbl;

WITH placed AS (
  SELECT DISTINCT tract_geoid FROM step4_tech_tbl WHERE nearest_km IS NOT NULL)
SELECT CASE WHEN d.share >= 0.99 THEN 'a. 99 percent or more, one ZIP'
            WHEN d.share >= 0.95 THEN 'b. 95 to 99 percent'
            WHEN d.share >= 0.80 THEN 'c. 80 to 95 percent'
            WHEN d.share >= 0.60 THEN 'd. 60 to 80 percent'
            WHEN d.share >= 0.40 THEN 'e. 40 to 60 percent'
            ELSE                      'f. under 40 percent, badly split' END AS precision,
       count(*) AS tracts,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct,
       count(DISTINCT d.dominant_zip) AS distinct_zips
FROM tract_zip_dominant_tbl d
JOIN placed p ON p.tract_geoid = d.tract_geoid
GROUP BY 1 ORDER BY 1;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. The same, weighted by how many carrier and technology
\echo rows ride on each tract, because a badly split tract that carries many
\echo carriers costs more than one that carries few. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT CASE WHEN d.share >= 0.99 THEN 'a. 99 percent or more, one ZIP'
            WHEN d.share >= 0.95 THEN 'b. 95 to 99 percent'
            WHEN d.share >= 0.80 THEN 'c. 80 to 95 percent'
            WHEN d.share >= 0.60 THEN 'd. 60 to 80 percent'
            WHEN d.share >= 0.40 THEN 'e. 40 to 60 percent'
            ELSE                      'f. under 40 percent, badly split' END AS precision,
       count(*) AS carrier_tech_tract_rows,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct
FROM step4_tech_tbl s
JOIN tract_zip_dominant_tbl d ON d.tract_geoid = s.tract_geoid
WHERE s.nearest_km IS NOT NULL
GROUP BY 1 ORDER BY 1;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. THE DELIVERABLE, restated honestly. EXPECT UNDER A
\echo MINUTE. clean_rows uses a 95 percent threshold that now means what it
\echo says.
\echo ===========================================================
\echo
SELECT count(*) AS carrier_tech_zip_rows,
       count(DISTINCT d.dominant_zip) AS distinct_zips,
       count(DISTINCT (s.provider_id, s.technology)) AS carrier_tech_combos,
       count(*) FILTER (WHERE d.share >= 0.95) AS clean_rows,
       round(100.0 * count(*) FILTER (WHERE d.share >= 0.95)
             / nullif(count(*), 0), 1) AS pct_clean
FROM step4_tech_tbl s
JOIN tract_zip_dominant_tbl d ON d.tract_geoid = s.tract_geoid
WHERE s.nearest_km IS NOT NULL;

\echo
\echo How much of the national ZIP space that is reached at all.
\echo
SELECT (SELECT count(DISTINCT zip) FROM tract2zip_tbl) AS zips_in_the_crosswalk,
       (SELECT count(DISTINCT d.dominant_zip)
        FROM step4_tech_tbl s
        JOIN tract_zip_dominant_tbl d ON d.tract_geoid = s.tract_geoid
        WHERE s.nearest_km IS NOT NULL) AS zips_we_can_name,
       (SELECT count(DISTINCT d.dominant_zip)
        FROM step4_tech_tbl s
        JOIN tract_zip_dominant_tbl d ON d.tract_geoid = s.tract_geoid
        WHERE s.nearest_km IS NOT NULL AND d.share >= 0.95) AS zips_from_clean_tracts;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. Which ZIPs carry the most carriers, as a sanity read:
\echo a dense urban ZIP should show several carriers and technologies.
\echo EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT d.dominant_zip,
       count(DISTINCT s.provider_id) AS carriers,
       count(DISTINCT s.technology) AS technologies,
       count(*) AS rows,
       round(min(s.nearest_km)::numeric, 1) AS nearest_site_km
FROM step4_tech_tbl s
JOIN tract_zip_dominant_tbl d ON d.tract_geoid = s.tract_geoid
WHERE s.nearest_km IS NOT NULL
GROUP BY d.dominant_zip
ORDER BY carriers DESC, rows DESC
LIMIT 20;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. Is a block level crosswalk already loaded. Step 5
\echo needs TIGER tabblock20 centroids for the four block gap test, and the
\echo same table would give block to ZIP, which is far finer than tract to
\echo ZIP. EXPECT UNDER ONE SECOND.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
SELECT c.relname AS table_name, c.reltuples::bigint AS est_rows,
       string_agg(a.attname, ', ' ORDER BY a.attnum) AS columns
FROM pg_class c
JOIN pg_namespace ns ON ns.oid = c.relnamespace AND ns.nspname = 'public'
JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0
                   AND NOT a.attisdropped
WHERE c.relkind = 'r'
  AND (c.relname LIKE '%block%' OR c.relname LIKE '%tabblock%'
       OR c.relname LIKE '%zcta%')
GROUP BY c.relname, c.reltuples
ORDER BY c.relname;

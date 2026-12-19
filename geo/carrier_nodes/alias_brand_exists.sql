-- alias_brand_exists.sql
--
-- Does the BDC side of each recorded pairing name a brand that BDC actually
-- carries?
--
-- WHY THIS EXISTS. boris ran brand_footprint_overlap.sql on real data on
-- 2026-11-25 and three of the six brand pairs reported came back "one side is
-- not a BDC wireline brand": Lumen with 0 tracts against CenturyLink with
-- 11,364, and Mediacom against Xtream with 0 tracts on BOTH sides. A pairing
-- whose BDC side is not a BDC brand name can never resolve to a footprint, so
-- it is dead weight at best. If it is a near miss, a brand that BDC files
-- under a slightly different string, then the pairing is one edit away from
-- working and the crosswalk is matching against the wrong name.
--
-- WHAT IT REPORTS, per BDC side of every confirmed or llm pairing:
--
--   absent          the string is not a BDC brand name at all. Near misses
--                   are listed beside it so the right string is visible.
--   no wireline     it is a BDC brand but files no copper, cable or fibre to
--                   the premises, so it will never appear in wireline work.
--                   Fixed wireless and satellite only.
--   wireline        it files wireline service. Nothing to do.
--
-- It reports and writes nothing. No pairing and no brand name is altered,
-- because choosing the right string for a near miss is boris's call.
--
-- INPUT   carrier_alias_tbl, bdc_carrier_tbl, bdc_availability_tbl
-- OUTPUT  reports only

\timing on
\pset pager off

-- Without this the precheck raises and psql carries on, so the headings print
-- and an aborted run reads as a clean one.
\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    missing text;
BEGIN
    SELECT string_agg(needed, ', ')
      INTO missing
    FROM (VALUES ('carrier_alias_tbl'), ('bdc_carrier_tbl'),
                 ('bdc_availability_tbl')) AS v(needed)
    WHERE to_regclass(v.needed) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was reported.', missing;
    END IF;

    SELECT string_agg(t || '.' || c, ', ')
      INTO missing
    FROM (VALUES ('carrier_alias_tbl', 'bdc_side'),
                 ('carrier_alias_tbl', 'status'),
                 ('bdc_carrier_tbl', 'brand_name'),
                 ('bdc_carrier_tbl', 'carrier_key'),
                 ('bdc_availability_tbl', 'carrier_key'),
                 ('bdc_availability_tbl', 'technology')) AS v(t, c)
    WHERE NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = v.t AND column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was reported.', missing;
    END IF;

    RAISE NOTICE 'precheck passed';
END
$precheck$;

-- Every distinct BDC side of a recorded pairing.
DROP TABLE IF EXISTS alias_side_tmp_tbl;
CREATE TEMP TABLE alias_side_tmp_tbl AS
SELECT DISTINCT bdc_side
FROM carrier_alias_tbl
WHERE status IN ('confirmed', 'llm')
  AND btrim(coalesce(bdc_side, '')) <> '';

ANALYZE alias_side_tmp_tbl;

-- Which BDC brands file wireline service. Technologies 10, 40 and 50 are
-- copper, cable and fibre to the premises. A brand with no row here either
-- does not exist in BDC or files only wireless, and those two are different
-- problems, so they are reported separately below.
DROP TABLE IF EXISTS bdc_wireline_brand_tmp_tbl;
CREATE TEMP TABLE bdc_wireline_brand_tmp_tbl AS
SELECT c.brand_name, count(DISTINCT a.carrier_key) AS filers
FROM bdc_carrier_tbl c
JOIN bdc_availability_tbl a ON a.carrier_key = c.carrier_key
                           AND a.technology IN (10, 40, 50)
WHERE c.brand_name IS NOT NULL
GROUP BY 1;

CREATE UNIQUE INDEX bdc_wireline_brand_tmp_ix
    ON bdc_wireline_brand_tmp_tbl (brand_name);
ANALYZE bdc_wireline_brand_tmp_tbl;

DROP TABLE IF EXISTS bdc_any_brand_tmp_tbl;
CREATE TEMP TABLE bdc_any_brand_tmp_tbl AS
SELECT DISTINCT brand_name
FROM bdc_carrier_tbl
WHERE brand_name IS NOT NULL;

CREATE UNIQUE INDEX bdc_any_brand_tmp_ix ON bdc_any_brand_tmp_tbl (brand_name);
ANALYZE bdc_any_brand_tmp_tbl;

\echo
\echo How the BDC side of recorded pairings lands against the BDC brand list.
\echo
SELECT CASE WHEN w.brand_name IS NOT NULL THEN 'wireline'
            WHEN b.brand_name IS NOT NULL THEN 'no wireline, wireless or satellite only'
            ELSE 'absent, not a BDC brand name'
       END AS standing,
       count(*) AS brand_names
FROM alias_side_tmp_tbl s
LEFT JOIN bdc_any_brand_tmp_tbl b ON b.brand_name = s.bdc_side
LEFT JOIN bdc_wireline_brand_tmp_tbl w ON w.brand_name = s.bdc_side
GROUP BY 1
ORDER BY 2 DESC;

\echo
\echo The ones that are not BDC brand names at all, with any BDC brand that
\echo contains the same leading word. A near miss means the pairing is one
\echo string away from resolving; no near miss means the name is not in BDC.
\echo
WITH absent AS (
    SELECT s.bdc_side
    FROM alias_side_tmp_tbl s
    LEFT JOIN bdc_any_brand_tmp_tbl b ON b.brand_name = s.bdc_side
    WHERE b.brand_name IS NULL
), lead_word AS (
    SELECT bdc_side,
           lower(split_part(btrim(bdc_side), ' ', 1)) AS word
    FROM absent
)
SELECT a.bdc_side AS not_in_bdc,
       coalesce(string_agg(DISTINCT w.brand_name, ' | '
                           ORDER BY w.brand_name), '(no near miss found)')
           AS bdc_brands_sharing_the_leading_word,
       count(DISTINCT w.brand_name) AS candidates
FROM lead_word a
LEFT JOIN bdc_wireline_brand_tmp_tbl w
       ON lower(w.brand_name) LIKE '%' || a.word || '%'
      AND length(a.word) >= 4
GROUP BY 1
ORDER BY 3 DESC, 1;

\echo
\echo Pairings affected, so the cost of each absent name is visible rather
\echo than left as a count of strings.
\echo
SELECT s.bdc_side AS not_in_bdc,
       count(*)   AS pairings_that_can_never_resolve,
       string_agg(a.ipapi_side, ' | ' ORDER BY a.ipapi_side) AS isp_sides
FROM alias_side_tmp_tbl s
JOIN carrier_alias_tbl a ON a.bdc_side = s.bdc_side
                        AND a.status IN ('confirmed', 'llm')
LEFT JOIN bdc_any_brand_tmp_tbl b ON b.brand_name = s.bdc_side
WHERE b.brand_name IS NULL
GROUP BY 1
ORDER BY 2 DESC, 1;

\echo
\echo Nothing was written.
\echo

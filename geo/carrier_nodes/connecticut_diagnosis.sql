-- ---------------------------------------------------------------------------
-- WHY ARE CONNECTICUT TRACTS MISSING, AND IS IT REALLY A NEW ID SET?
--
-- boris: "Can you fix Connecticut? I don't believe it's a new ID set; you
-- should be able to check."
--
-- He is right that I should check. I have twice described the cause as a 2022
-- county to planning region GEOID change WITHOUT verifying it, which is a
-- hypothesis dressed as a finding. This file settles it from the data.
--
-- WHAT IS ALREADY KNOWN, and it is only this. 1,016 tract prefixes appear in
-- the BDC footprint and not in census_tract_tbl, 883 of them in state 09,
-- which costs 2,273 step 4 pairs. census_tract_tbl is loaded by
-- geo/carrier_nodes/coverage_holes.py from the Census 2024 national tract
-- GAZETTEER, taking GEOID, INTPTLAT and INTPTLONG. BDC tract_geoid is not
-- loaded at all: bdc_availability_tbl generates it as left(block_geoid, 11),
-- so it inherits whatever block vintage the FCC filed.
--
-- THE THREE POSSIBLE ANSWERS, which this file distinguishes.
--
--   A. COUNTY RECODE. Census replaced Connecticut's eight counties with nine
--      planning regions for 2022 and later vintages. The 2024 gazetteer would
--      then carry 091xx county codes while BDC blocks carry the older 090xx.
--      Same ground, different middle three digits. This is what I assumed.
--
--   B. DIFFERENT TRACT VINTAGE. The tract numbering itself differs, not just
--      the county part, so there is no digit for digit correspondence.
--
--   C. NOT LOADED. census_tract_tbl simply has little or no Connecticut,
--      because the gazetteer row was skipped or the load was partial. The
--      loader drops any row with no GEOID, no INTPTLAT or no INTPTLONG, and
--      any GEOID shorter than five characters, silently.
--
-- Statement 2 separates A from B by asking whether the six digit tract part
-- is the same set on both sides once the county part is set aside. Statement 1
-- separates C from both by counting what is actually there.
--
-- READ ONLY. Nothing is created or changed.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('census_tract_tbl'), ('provider_brand_tract_tech_tbl'),
                 ('carrier_tract_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was read.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 5. What each side actually holds for state 09. EXPECT
\echo UNDER A MINUTE.
\echo
\echo If census_tract_tbl shows county codes beginning 091 and BDC shows 090,
\echo the cause is the county recode. If census_tract_tbl shows almost
\echo nothing for state 09, the cause is a failed load and nothing to do with
\echo identifiers at all.
\echo ===========================================================
\echo
SELECT 'census_tract_tbl' AS side,
       left(tract_geoid, 5) AS county_prefix,
       count(*) AS tracts
FROM census_tract_tbl
WHERE left(tract_geoid, 2) = '09'
GROUP BY 2
UNION ALL
SELECT 'BDC footprint',
       left(tract_geoid, 5),
       count(DISTINCT tract_geoid)
FROM provider_brand_tract_tech_tbl
WHERE left(tract_geoid, 2) = '09'
GROUP BY 2
ORDER BY side, county_prefix;

\echo
\echo The totals, so the shape of the problem is one line.
\echo
SELECT (SELECT count(*) FROM census_tract_tbl WHERE left(tract_geoid,2) = '09')
         AS gazetteer_ct_tracts,
       (SELECT count(DISTINCT tract_geoid) FROM provider_brand_tract_tech_tbl
        WHERE left(tract_geoid,2) = '09') AS bdc_ct_tracts,
       (SELECT count(DISTINCT f.tract_geoid) FROM provider_brand_tract_tech_tbl f
        WHERE left(f.tract_geoid,2) = '09'
          AND NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                          WHERE t.tract_geoid = f.tract_geoid))
         AS bdc_ct_tracts_we_cannot_place;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 5. THE DECISIVE TEST. Is it only the county digits?
\echo EXPECT UNDER A MINUTE.
\echo
\echo A tract GEOID is state 2, county 3, tract 6. This strips the county
\echo digits and compares the state plus six digit tract part on both sides.
\echo
\echo If both_sides is large and the two only_ columns are small, the ground
\echo is the same and ONLY the county digits changed, which is answer A and is
\echo fixable by a crosswalk. If both_sides is small, the numbering itself
\echo differs, which is answer B and needs the matching tract vintage.
\echo ===========================================================
\echo
WITH gaz AS (
    SELECT DISTINCT right(tract_geoid, 6) AS tract_part
    FROM census_tract_tbl WHERE left(tract_geoid, 2) = '09'
), bdc AS (
    SELECT DISTINCT right(tract_geoid, 6) AS tract_part
    FROM provider_brand_tract_tech_tbl WHERE left(tract_geoid, 2) = '09'
)
SELECT (SELECT count(*) FROM gaz) AS gazetteer_tract_parts,
       (SELECT count(*) FROM bdc) AS bdc_tract_parts,
       (SELECT count(*) FROM gaz JOIN bdc USING (tract_part)) AS both_sides,
       (SELECT count(*) FROM bdc WHERE tract_part NOT IN
            (SELECT tract_part FROM gaz)) AS only_bdc,
       (SELECT count(*) FROM gaz WHERE tract_part NOT IN
            (SELECT tract_part FROM bdc)) AS only_gazetteer;

\echo
\echo And whether a BDC Connecticut tract has exactly ONE gazetteer tract
\echo sharing its six digit part. One is a clean crosswalk. More than one is
\echo ambiguous, because a tract number is only unique within its county.
\echo
WITH bdc AS (
    SELECT DISTINCT tract_geoid, right(tract_geoid, 6) AS tract_part
    FROM provider_brand_tract_tech_tbl
    WHERE left(tract_geoid, 2) = '09'
      AND NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                      WHERE t.tract_geoid = provider_brand_tract_tech_tbl.tract_geoid)
)
SELECT candidates, count(*) AS bdc_tracts
FROM (
    SELECT b.tract_geoid,
           (SELECT count(*) FROM census_tract_tbl g
            WHERE left(g.tract_geoid, 2) = '09'
              AND right(g.tract_geoid, 6) = b.tract_part) AS candidates
    FROM bdc b) q
GROUP BY candidates
ORDER BY candidates;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 5. Is Connecticut special, or is this nationwide? EXPECT
\echo UNDER A MINUTE.
\echo
\echo The same unplaceable count per state. If only 09 and the territories
\echo appear, the cause is specific to them. If many states appear, the cause
\echo is a vintage mismatch across the whole load and Connecticut is just the
\echo largest instance.
\echo ===========================================================
\echo
SELECT left(f.tract_geoid, 2) AS state_fips,
       count(DISTINCT f.tract_geoid) AS bdc_tracts_not_in_gazetteer
FROM provider_brand_tract_tech_tbl f
WHERE NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                  WHERE t.tract_geoid = f.tract_geoid)
GROUP BY 1
ORDER BY bdc_tracts_not_in_gazetteer DESC
LIMIT 20;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 5. What it costs, so the fix can be judged against the
\echo work. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT left(ct.tract_geoid, 2) AS state_fips,
       count(*) AS footprint_pairs_lost,
       count(DISTINCT ct.provider_id) AS providers_affected
FROM carrier_tract_tbl ct
WHERE NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                  WHERE t.tract_geoid = ct.tract_geoid)
GROUP BY 1
ORDER BY footprint_pairs_lost DESC
LIMIT 10;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 5. The Connecticut county codes spelled out, so the
\echo answer is readable rather than inferred from prefixes. EXPECT UNDER
\echo FIVE SECONDS.
\echo
\echo Connecticut replaced eight COUNTIES with nine PLANNING REGIONS for the
\echo 2022 and later vintages. The old codes run 09001 to 09015 odd. The new
\echo ones run 09110 to 09190 in tens. Whichever appears on each side below
\echo names the vintage that side was built from, without me asserting it.
\echo ===========================================================
\echo
SELECT 'census_tract_tbl' AS side,
       string_agg(DISTINCT left(tract_geoid, 5), ', ' ORDER BY left(tract_geoid, 5))
         AS county_codes_present
FROM census_tract_tbl WHERE left(tract_geoid, 2) = '09'
UNION ALL
SELECT 'BDC footprint',
       string_agg(DISTINCT left(tract_geoid, 5), ', ' ORDER BY left(tract_geoid, 5))
FROM provider_brand_tract_tech_tbl WHERE left(tract_geoid, 2) = '09';

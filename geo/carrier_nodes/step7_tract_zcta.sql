-- ---------------------------------------------------------------------------
-- STEP 7, PART 1: census tract to ZIP Code Tabulation Area, from the Census
-- Bureau 2020 relationship file tab20_zcta520_tract20_natl.txt, pipe
-- delimited, with a header. Download it first, 24.3 MB:
--   https://www2.census.gov/geo/docs/maps-data/data/rel2020/zcta520/tab20_zcta520_tract20_natl.txt
--
-- Each row of the file is one intersection of a 2020 ZCTA and a 2020 tract,
-- with the land area of the intersection, AREALAND_PART. Rows with no ZCTA
-- are the parts of a tract no ZCTA covers, uninhabited land or water; they
-- are dropped. share is a tract's land in the ZCTA over its land in all
-- ZCTAs, so the shares of one tract add up to 1.
--
-- A ZCTA is the Census approximation of a ZIP Code: each block goes to the
-- ZIP most of its addresses use. Not every ZIP has a ZCTA.
--
-- 2020 tracts in Connecticut use the old county codes 09001 to 09015, the
-- same codes the BDC uses and connecticut_fix.sql kept, so they join.
--
-- Usage: the file is read from standard input, because psql does not
-- expand variables inside \copy:
--   psql -X -f step7_tract_zcta.sql < /home/boris/geo/tab20_zcta520_tract20_natl.txt
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
BEGIN
    IF to_regclass('tract_zcta_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('tract_zcta_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by step7_tract_zcta.sql.%' THEN
        RAISE EXCEPTION 'tract_zcta_tbl exists and was not built by step7_tract_zcta.sql. NOTHING WAS DROPPED.';
    END IF;
END
$precheck$;

CREATE TEMP TABLE tract_zcta_stage_tmp (
    oid_zcta text, zcta text, namelsad_zcta text, arealand_zcta text, areawater_zcta text,
    mtfcc_zcta text, classfp_zcta text, funcstat_zcta text, oid_tract text, tract text,
    namelsad_tract text, arealand_tract text, areawater_tract text, mtfcc_tract text,
    funcstat_tract text, arealand_part text, areawater_part text);

\copy tract_zcta_stage_tmp FROM pstdin WITH (FORMAT csv, DELIMITER '|', HEADER true)

DO $check$
DECLARE n_bad bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM tract_zcta_stage_tmp) THEN
        RAISE EXCEPTION 'the file has no rows. Nothing was built.';
    END IF;
    SELECT count(*) INTO n_bad FROM tract_zcta_stage_tmp
    WHERE tract !~ '^[0-9]{11}$' OR (coalesce(zcta, '') <> '' AND zcta !~ '^[0-9]{5}$')
       OR arealand_part !~ '^[0-9]+$';
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% rows have a tract that is not 11 digits, a ZCTA that is not 5 digits, or a land area that is not a number, so this is not the 2020 tract to ZCTA file. Nothing was built.', n_bad;
    END IF;
END
$check$;

BEGIN;
DROP TABLE IF EXISTS tract_zcta_tbl;
CREATE TABLE tract_zcta_tbl AS
WITH r AS (
    SELECT tract AS tract_geoid, zcta, sum(arealand_part::bigint) AS arealand_part
    FROM tract_zcta_stage_tmp
    WHERE coalesce(zcta, '') <> ''
    GROUP BY tract, zcta)
SELECT tract_geoid, zcta, arealand_part,
       CASE WHEN sum(arealand_part) OVER (PARTITION BY tract_geoid) > 0
            THEN arealand_part::double precision / sum(arealand_part) OVER (PARTITION BY tract_geoid)
       END AS share
FROM r;
ALTER TABLE tract_zcta_tbl ADD PRIMARY KEY (tract_geoid, zcta);
COMMENT ON TABLE tract_zcta_tbl IS
'2020 census tract to ZCTA, from the Census Bureau relationship file tab20_zcta520_tract20_natl.txt. share is the tract land in the ZCTA over its land in all ZCTAs; NULL for a tract whose parts have no land. Built by step7_tract_zcta.sql.';
COMMIT;
ANALYZE tract_zcta_tbl;

\echo
\echo ===========================================================
\echo TRACT TO ZCTA, loaded.
\echo ===========================================================
\echo
SELECT count(*) AS rows, count(DISTINCT tract_geoid) AS tracts, count(DISTINCT zcta) AS zctas,
       count(*) FILTER (WHERE share IS NULL) AS rows_with_no_land
FROM tract_zcta_tbl;

\echo
\echo How many ZCTAs a tract falls in.
\echo
SELECT CASE WHEN n = 1 THEN '1' WHEN n = 2 THEN '2' WHEN n <= 4 THEN '3 to 4' ELSE '5 or more' END AS zctas_per_tract,
       count(*) AS tracts
FROM (SELECT tract_geoid, count(*) AS n FROM tract_zcta_tbl GROUP BY 1) t
GROUP BY 1 ORDER BY 1;

SELECT to_regclass('census_tract_tbl') IS NOT NULL AS has_tracts \gset
\if :has_tracts
\echo
\echo Tracts of census_tract_tbl with no ZCTA, which step 7 cannot place.
\echo
SELECT count(*) AS tracts, count(*) FILTER (WHERE NOT EXISTS (
           SELECT 1 FROM tract_zcta_tbl z WHERE z.tract_geoid = t.tract_geoid)) AS without_zcta
FROM census_tract_tbl t;
\endif

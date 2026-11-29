\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- BLOCK TO ZIP, EXACTLY. 2026-11-28.
--
-- WHY BLOCKS AND NOT TRACTS. The subsystem targets by ZIP. Measured in
-- zip_precision.sql: only 58.6 percent of carrier-tract rows sit in a tract
-- that is 95 percent or more one ZIP. 41.4 percent are genuinely split, so
-- tract-to-ZIP cannot name a ZIP for them without guessing.
--
-- bdc_availability_tbl already carries block_geoid. Carrier availability is
-- reported per BLOCK. And the Census Bureau delineated the 2020 ZCTAs USING
-- 2020 blocks, so a block sits inside one ZCTA rather than straddling
-- several. Carrier to block to ZIP is therefore exact, with no land share
-- weighting and no dominant-ZIP choice. Statement 4 TESTS that nesting
-- rather than trusting it.
--
-- The same table is what step 5 needs for the four-block gap test, and
-- tract_geoid is the first 11 characters of a block GEOID, so the tract path
-- stays available for comparison at no extra cost.
--
-- SOURCE, verified by range request on 2026-11-28 rather than inferred:
--   https://www2.census.gov/geo/docs/maps-data/data/rel2020/zcta520/tab20_zcta520_tabblock20_natl.txt
--   1,057,697,144 bytes, last modified 2021-12-09, pipe delimited, 17
--   columns, header row. The .zip form of that name returns 404.
-- Explanation of the file:
--   https://www2.census.gov/geo/pdfs/maps-data/data/rel2020/zcta520/explanation_tab20_zcta520_tabblock20_natl.pdf
--
-- ZCTAs are NOT wall to wall, so many blocks have an empty ZCTA. The first
-- two data rows of the file are exactly that case. Those blocks are real and
-- are kept in staging; they simply cannot carry a ZIP.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('census_tract_tbl'), ('tract2zip_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. The staging table. All columns are text so an empty
\echo ZCTA field cannot fail a numeric cast. Naming follows your existing
\echo zcta_tract_stage_tbl. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS zcta_block_stage_tbl;
CREATE TABLE zcta_block_stage_tbl (
    oid_zcta        text,
    geoid_zcta      text,
    namelsad_zcta   text,
    arealand_zcta   text,
    areawater_zcta  text,
    mtfcc_zcta      text,
    classfp_zcta    text,
    funcstat_zcta   text,
    oid_block       text,
    geoid_block     text,
    namelsad_block  text,
    arealand_block  text,
    areawater_block text,
    mtfcc_block     text,
    funcstat_block  text,
    arealand_part   text,
    areawater_part  text);


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. Load the file. THIS IS THE LONG ONE: 1.06 GB and
\echo roughly 8 to 9 million rows. A single COPY prints nothing until it
\echo finishes, so the completion signal is the COPY line with its row count
\echo immediately after. On a local SSD expect a few minutes.
\echo ===========================================================
\echo
\copy zcta_block_stage_tbl FROM '/home/boris/geo/tab20_zcta520_tabblock20_natl.txt' WITH (FORMAT csv, DELIMITER '|', HEADER true)

ANALYZE zcta_block_stage_tbl;

SELECT count(*) AS rows_loaded,
       count(*) FILTER (WHERE coalesce(geoid_zcta, '') <> '') AS rows_with_a_zcta,
       count(DISTINCT geoid_block) AS distinct_blocks,
       count(DISTINCT geoid_zcta) AS distinct_zctas
FROM zcta_block_stage_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. Sanity on the GEOID shapes BEFORE anything is derived
\echo from them. A 2020 block GEOID is 15 characters and a tract GEOID is its
\echo first 11. EXPECT UNDER A MINUTE. Any row in the unexpected columns
\echo means my substring assumption is wrong for that row.
\echo ===========================================================
\echo
SELECT length(geoid_block) AS block_geoid_length,
       count(*) AS rows
FROM zcta_block_stage_tbl
GROUP BY 1 ORDER BY 1;

SELECT count(*) AS blocks_whose_tract_prefix_is_not_a_known_tract
FROM (SELECT DISTINCT substring(geoid_block, 1, 11) AS tract_geoid
      FROM zcta_block_stage_tbl
      WHERE length(geoid_block) = 15) q
WHERE NOT EXISTS (SELECT 1 FROM census_tract_tbl c
                  WHERE c.tract_geoid = q.tract_geoid);


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. THE NESTING TEST. If the Census delineated ZCTAs from
\echo blocks then no block should carry two different ZCTAs. EXPECT UNDER TWO
\echo MINUTES.
\echo
\echo blocks_with_two_or_more_zctas MUST be 0. If it is not, block to ZIP is
\echo not exact after all and statement 5 will still be correct, because it
\echo takes the largest overlapping part, but the claim in my notes would be
\echo wrong and I want that on the screen.
\echo ===========================================================
\echo
SELECT count(*) AS blocks_with_two_or_more_zctas
FROM (SELECT geoid_block
      FROM zcta_block_stage_tbl
      WHERE coalesce(geoid_zcta, '') <> ''
      GROUP BY geoid_block
      HAVING count(DISTINCT geoid_zcta) > 1) q;

\echo
\echo And whether the part area of a block equals its whole area, which is
\echo same question asked a second way.
\echo
SELECT CASE WHEN arealand_part = arealand_block THEN 'a. part equals whole, not split'
            ELSE 'b. part is smaller, block is split across ZCTAs' END AS shape,
       count(*) AS rows
FROM zcta_block_stage_tbl
WHERE coalesce(geoid_zcta, '') <> ''
  AND coalesce(arealand_block, '') <> ''
GROUP BY 1 ORDER BY 1;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. Build the clean crosswalk: one row per block, its ZIP
\echo and its tract. Where a block somehow spans ZCTAs the largest land part
\echo wins, so this is correct whatever statement 4 reported. EXPECT TWO TO
\echo FIVE MINUTES.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS block_zip_tbl;
CREATE TABLE block_zip_tbl AS
SELECT DISTINCT ON (s.geoid_block)
       s.geoid_block AS block_geoid,
       substring(s.geoid_block, 1, 11) AS tract_geoid,
       s.geoid_zcta AS zip,
       nullif(s.arealand_block, '')::bigint AS block_land_m2,
       nullif(s.arealand_part, '')::bigint AS part_land_m2
FROM zcta_block_stage_tbl s
WHERE coalesce(s.geoid_zcta, '') <> ''
  AND length(s.geoid_block) = 15
ORDER BY s.geoid_block,
         nullif(s.arealand_part, '')::bigint DESC NULLS LAST,
         s.geoid_zcta;

ALTER TABLE block_zip_tbl ADD PRIMARY KEY (block_geoid);
CREATE INDEX block_zip_tract_ix ON block_zip_tbl (tract_geoid);
CREATE INDEX block_zip_zip_ix ON block_zip_tbl (zip);
ANALYZE block_zip_tbl;

COMMENT ON TABLE block_zip_tbl IS
'One row per 2020 census block with its ZCTA and its tract. Built from the Census ZCTA to TABBLOCK relationship file. This is the exact ZIP path: bdc_availability_tbl reports availability per block_geoid, and ZCTAs were delineated from blocks, so a carrier block maps to one ZIP without land share weighting. Replaces the dominant-ZIP approximation over tract2zip_tbl, which could only resolve 58.6 percent of carrier rows cleanly.';

SELECT count(*) AS blocks,
       count(DISTINCT zip) AS zips,
       count(DISTINCT tract_geoid) AS tracts
FROM block_zip_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. What this buys, measured against the tract path. For
\echo every tract step 4 placed, how many of its blocks resolve to a ZIP, and
\echo how many distinct ZIPs those blocks name. EXPECT UNDER TWO MINUTES.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
WITH placed AS (
  SELECT DISTINCT tract_geoid FROM step4_tech_tbl WHERE nearest_km IS NOT NULL),
per_tract AS (
  SELECT b.tract_geoid,
         count(*) AS blocks,
         count(DISTINCT b.zip) AS zips
  FROM block_zip_tbl b
  JOIN placed p ON p.tract_geoid = b.tract_geoid
  GROUP BY b.tract_geoid)
SELECT CASE WHEN zips = 1 THEN 'a. every block in one ZIP'
            WHEN zips = 2 THEN 'b. two ZIPs, now resolved per block'
            WHEN zips <= 4 THEN 'c. three or four ZIPs, now resolved per block'
            ELSE 'd. five or more ZIPs, now resolved per block' END AS shape,
       count(*) AS tracts,
       sum(blocks) AS blocks,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct_of_tracts
FROM per_tract GROUP BY 1 ORDER BY 1;

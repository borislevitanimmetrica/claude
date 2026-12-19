-- ---------------------------------------------------------------------------
-- DO AT&T AND CENTURYLINK FILE FIBRE IN THE SAME TRACTS?
--
-- boris, on my saying that a 100 mile radius could not distinguish a shared
-- territory from mere adjacency: "Query the BDC data."
--
-- This file is READ ONLY. It builds nothing and changes nothing, so it is
-- safe to re-run and cheap to iterate on. It exists separately from
-- osm_fill_holes.sql so that answering this question does not cost a four
-- minute pipeline rebuild.
--
-- WHY THE QUESTION MATTERS. Lumen sold its retail fibre to AT&T. If our BDC
-- snapshot was taken after that, AT&T should already be filing fibre inside
-- former CenturyLink territory and the two fibre footprints will overlap. If
-- it was taken before, they will be largely disjoint and AT&T's 1,910
-- apparent gains are explained by the two carriers being neighbours rather
-- than by them covering the same ground. Both readings are consistent with
-- the 1,910, which is why that number could not settle it.
--
-- No provider_id is written down here. Both carriers are found by compact
-- name key, so this cannot point at an id I invented.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_carrier_tbl'), ('provider_brand_tract_tech_tbl'),
                 ('bdc_availability_tbl'), ('step4_osm_tbl'),
                 ('bdc_source_file_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run osm_fill_holes.sql first. Nothing was read.',
          missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 4. The two fibre footprints, and their overlap.
\echo EXPECT UNDER A MINUTE.
\echo
\echo READ overlap_tracts. If it is a large share of the CenturyLink column,
\echo AT&T is already filing fibre on CenturyLink ground and the snapshot is
\echo after the sale. If it is near zero, the snapshot predates the sale and
\echo the two carriers are merely neighbours.
\echo ===========================================================
\echo
WITH att AS (
    SELECT DISTINCT f.tract_geoid
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    WHERE carrier_name_compact(b.brand_name) = 'att' AND f.technology = 50
), cl AS (
    SELECT DISTINCT f.tract_geoid
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    WHERE carrier_name_compact(b.brand_name) = 'centurylink'
      AND f.technology = 50
)
SELECT (SELECT count(*) FROM att) AS att_fibre_tracts,
       (SELECT count(*) FROM cl)  AS centurylink_fibre_tracts,
       (SELECT count(*) FROM att JOIN cl USING (tract_geoid))
         AS overlap_tracts,
       round(100.0 * (SELECT count(*) FROM att JOIN cl USING (tract_geoid))
             / nullif((SELECT count(*) FROM cl), 0), 1)
         AS pct_of_centurylink_shared;

\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. The sharper version. Of the AT&T fibre tracts that
\echo no site reaches today, how many are tracts CenturyLink ALSO files
\echo fibre in. EXPECT UNDER A MINUTE.
\echo
\echo This is the honest form of the 1,910. A tract counted here is one where
\echo AT&T sells fibre, CenturyLink sells fibre, and we have no site for
\echo AT&T. A CenturyLink building there is evidence about AT&T, not a
\echo coincidence of distance.
\echo ===========================================================
\echo
WITH cl AS (
    SELECT DISTINCT f.tract_geoid
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    WHERE carrier_name_compact(b.brand_name) = 'centurylink'
      AND f.technology = 50
), att_unplaced AS (
    SELECT s.tract_geoid
    FROM step4_osm_tbl s
    WHERE s.technology = 50
      AND s.nearest_km IS NULL
      AND s.provider_id IN (SELECT DISTINCT b.provider_id FROM bdc_carrier_tbl b
                            WHERE carrier_name_compact(b.brand_name) = 'att'
                              AND b.provider_id IS NOT NULL)
)
SELECT (SELECT count(*) FROM att_unplaced) AS att_fibre_unplaced,
       (SELECT count(*) FROM att_unplaced u
        WHERE EXISTS (SELECT 1 FROM cl WHERE cl.tract_geoid = u.tract_geoid))
         AS also_centurylink_fibre;

\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. Is what CenturyLink still files RESIDENTIAL or
\echo BUSINESS. EXPECT ONE TO THREE MINUTES, it reads bdc_availability_tbl
\echo through the carrier_key and technology index.
\echo
\echo Lumen sold the MASS MARKET fibre and kept enterprise. So if the
\echo snapshot is after the sale, what remains under the CenturyLink name
\echo should lean to business. If residential is still large, the snapshot
\echo predates the sale. BDC codes: R is residential only, B is business
\echo only, X is both.
\echo ===========================================================
\echo
SELECT a.business_residential_code,
       count(*)                        AS location_rows,
       count(DISTINCT a.tract_geoid)   AS tracts
FROM bdc_availability_tbl a
WHERE a.technology = 50
  AND a.carrier_key IN (SELECT b.carrier_key FROM bdc_carrier_tbl b
                        WHERE carrier_name_compact(b.brand_name) = 'centurylink')
GROUP BY a.business_residential_code
ORDER BY a.business_residential_code;

\echo
\echo The same for AT&T fibre, as the comparison. A carrier that still sells
\echo mass market fibre should show a large residential share, so this is the
\echo shape that the CenturyLink answer above should be read against.
\echo
SELECT a.business_residential_code,
       count(*)                        AS location_rows,
       count(DISTINCT a.tract_geoid)   AS tracts
FROM bdc_availability_tbl a
WHERE a.technology = 50
  AND a.carrier_key IN (SELECT b.carrier_key FROM bdc_carrier_tbl b
                        WHERE carrier_name_compact(b.brand_name) = 'att')
GROUP BY a.business_residential_code
ORDER BY a.business_residential_code;

\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. Which BDC vintage we are actually reading, since
\echo every answer above is a statement about the snapshot and not about the
\echo world. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
SELECT * FROM bdc_source_file_tbl ORDER BY 1 LIMIT 20;

-- ---------------------------------------------------------------------------
-- FIX CONNECTICUT BY CROSSWALKING THE COUNTY DIGITS.
--
-- WHAT THE DIAGNOSIS ESTABLISHED, run 2026-11-29. boris was right that this
-- is not a new identifier set, and my description of it as one was wrong.
--
--   census_tract_tbl holds 884 Connecticut tracts under county codes 09110 to
--   09190, the nine PLANNING REGIONS, because it is loaded from the Census
--   2024 gazetteer.
--
--   The BDC footprint holds 876 Connecticut tracts under county codes 09001 to
--   09015, the eight old COUNTIES, because bdc_availability_tbl derives
--   tract_geoid as left(block_geoid, 11) from the block vintage the FCC filed.
--
--   Stripping the county digits, all 876 BDC tracts match a gazetteer tract on
--   the six digit tract part, only_bdc is 0, and EVERY ONE of the 876 has
--   exactly ONE gazetteer candidate. The tract numbering is identical. Only
--   the middle three digits moved.
--
--   It costs 2,273 step 4 pairs across 7 providers, and state 09 is the only
--   state that loses any. Guam, the USVI, the Northern Marianas and American
--   Samoa are missing 115 tracts between them and cost ZERO pairs, so they
--   are left alone.
--
-- HOW THIS FIXES IT, and why not the other way round. The crosswalk is
-- applied by REWRITING the 876 Connecticut rows of census_tract_tbl into the
-- BDC form, in place, keeping their centroids and land areas. The alternative,
-- adding the BDC form alongside the gazetteer form, was rejected: it would
-- leave two tracts at the same centroid, one of them in the carrier footprint
-- and one not, so the step 5 path test would find the unserved twin and
-- invent coverage gaps all over Connecticut. That is the exact failure the
-- off-grid rule was written to avoid, and it would have been worse because
-- the sample would land on a real tract.
--
-- IDEMPOTENT, AND IT SURVIVES A RELOAD ONLY IF RE-RUN. census_tract_tbl is
-- owned by geo/carrier_nodes/coverage_holes.py, which TRUNCATES and reloads
-- it from the gazetteer. A reload therefore puts the planning region codes
-- back. This file is safe to run repeatedly and must be re-run after any
-- census_tract_tbl reload. To make that impossible to forget, statement 4
-- installs a check that other files can call, and
-- carrier_footprint_extension.sql now BLOCKS when Connecticut is in the wrong
-- form rather than silently losing 2,273 pairs again.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('census_tract_tbl'), ('provider_brand_tract_tech_tbl'))
         AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was changed.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 5. Build the crosswalk and PROVE it is one to one before
\echo anything is changed. EXPECT UNDER A MINUTE.
\echo
\echo The crosswalk is derived, not written down by me: a gazetteer tract and
\echo a BDC tract are paired when they share a state and a six digit tract
\echo part. The DO block then refuses to continue unless every pairing is
\echo unique in both directions.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS tract_geoid_crosswalk_tbl (
    bdc_tract_geoid       text PRIMARY KEY,
    gazetteer_tract_geoid text NOT NULL UNIQUE,
    state_fips            text NOT NULL,
    note                  text NOT NULL,
    created_at            timestamptz NOT NULL DEFAULT now());

COMMENT ON TABLE tract_geoid_crosswalk_tbl IS
'Maps a BDC tract GEOID to the gazetteer tract GEOID for the same ground, where the two vintages disagree on the county digits. Connecticut 2022 planning regions are the only known case. Derived from the data, verified one to one.';

INSERT INTO tract_geoid_crosswalk_tbl
       (bdc_tract_geoid, gazetteer_tract_geoid, state_fips, note)
SELECT b.tract_geoid, g.tract_geoid, '09',
       'derived 2026-11-29: same state and same six digit tract part, county digits differ because census_tract_tbl is the 2024 gazetteer with planning regions and BDC carries the older county codes.'
FROM (SELECT DISTINCT tract_geoid FROM provider_brand_tract_tech_tbl
      WHERE left(tract_geoid, 2) = '09') b
JOIN census_tract_tbl g
  ON left(g.tract_geoid, 2) = '09'
 AND right(g.tract_geoid, 6) = right(b.tract_geoid, 6)
WHERE b.tract_geoid <> g.tract_geoid
  -- A BDC TRACT THAT CENSUS_TRACT_TBL ALREADY HOLDS NEEDS NO CROSSWALK, and
  -- pairing it anyway is a bug the fixture caught. Without this clause a tract
  -- already in the footprint form, 09003009999 in the fixture, was paired to
  -- an unrelated planning region tract that merely shared its six digit part,
  -- and the rewrite then collided with the existing row and failed on a
  -- duplicate key. It would not have fired on Boris's data, where all 876 are
  -- missing, which is precisely why the fixture has to contain the case.
  AND NOT EXISTS (SELECT 1 FROM census_tract_tbl x
                  WHERE x.tract_geoid = b.tract_geoid)
  AND NOT EXISTS (SELECT 1 FROM tract_geoid_crosswalk_tbl k
                  WHERE k.bdc_tract_geoid = b.tract_geoid);

DO $verify$
DECLARE n integer;
BEGIN
    SELECT count(*) INTO n FROM tract_geoid_crosswalk_tbl WHERE state_fips = '09';
    IF n = 0 THEN
        RAISE NOTICE 'no Connecticut crosswalk rows were added, which means either this already ran or census_tract_tbl is already in the BDC form. Nothing further will change.';
        RETURN;
    END IF;

    SELECT count(*) INTO n
    FROM (SELECT gazetteer_tract_geoid FROM tract_geoid_crosswalk_tbl
          GROUP BY 1 HAVING count(*) > 1) q;
    IF n > 0 THEN
        RAISE EXCEPTION
          '% gazetteer tracts are claimed by more than one BDC tract, so the crosswalk is ambiguous and NOTHING has been rewritten. A tract number is only unique within its county, so this must be one to one before it can be trusted.', n;
    END IF;

    -- THE CHECKS BELOW APPLY ONLY TO PENDING REWRITES, and the first version
    -- did not, which made this file fail on its SECOND run. Once a rewrite has
    -- happened the gazetteer side identifier is GONE from census_tract_tbl by
    -- design, so a check demanding that it still exist reports the finished
    -- state as corruption. That matters because the whole point of this file
    -- is to be re-run after coverage_holes.py reloads the gazetteer, and I had
    -- told Boris it was safe to do so.
    --
    -- A row is pending when its gazetteer side is still present. A row whose
    -- gazetteer side is absent and whose BDC side is present is already
    -- applied, which is success, not an error.
    SELECT count(*) INTO n
    FROM tract_geoid_crosswalk_tbl c
    WHERE NOT EXISTS (SELECT 1 FROM census_tract_tbl g
                      WHERE g.tract_geoid = c.gazetteer_tract_geoid)
      AND NOT EXISTS (SELECT 1 FROM census_tract_tbl g
                      WHERE g.tract_geoid = c.bdc_tract_geoid);
    IF n > 0 THEN
        RAISE EXCEPTION
          '% crosswalk rows name neither their gazetteer tract nor their BDC tract, so census_tract_tbl holds neither end and something has gone wrong that this file should not paper over. Nothing has been rewritten.', n;
    END IF;

    -- A PENDING rewrite must not collide with an existing identifier. An
    -- already applied row trivially has its BDC side present, so it is
    -- excluded rather than counted as a collision.
    SELECT count(*) INTO n
    FROM tract_geoid_crosswalk_tbl c
    WHERE EXISTS (SELECT 1 FROM census_tract_tbl g
                  WHERE g.tract_geoid = c.gazetteer_tract_geoid)
      AND EXISTS (SELECT 1 FROM census_tract_tbl g
                  WHERE g.tract_geoid = c.bdc_tract_geoid);
    IF n > 0 THEN
        RAISE EXCEPTION
          '% crosswalk rows would rewrite a tract onto an identifier census_tract_tbl already holds, which would either fail on the primary key or silently merge two tracts. Nothing has been rewritten.', n;
    END IF;

    SELECT count(*) INTO n
    FROM tract_geoid_crosswalk_tbl c
    WHERE EXISTS (SELECT 1 FROM census_tract_tbl g
                  WHERE g.tract_geoid = c.gazetteer_tract_geoid);
    RAISE NOTICE 'crosswalk verified one to one, % rewrites pending', n;
END
$verify$;

SELECT count(*) AS crosswalk_rows,
       count(DISTINCT left(bdc_tract_geoid, 5)) AS bdc_counties,
       count(DISTINCT left(gazetteer_tract_geoid, 5)) AS gazetteer_regions
FROM tract_geoid_crosswalk_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 5. Rewrite the Connecticut tract identifiers in place.
\echo EXPECT UNDER A MINUTE.
\echo
\echo The centroid and land area are untouched; only the GEOID changes, from
\echo the planning region form to the form the footprint uses. county_geoid is
\echo set from the new GEOID so the two stay consistent.
\echo ===========================================================
\echo
UPDATE census_tract_tbl g
SET tract_geoid = c.bdc_tract_geoid,
    county_geoid = left(c.bdc_tract_geoid, 5)
FROM tract_geoid_crosswalk_tbl c
WHERE g.tract_geoid = c.gazetteer_tract_geoid;

ANALYZE census_tract_tbl;

SELECT left(tract_geoid, 5) AS county_prefix, count(*) AS tracts
FROM census_tract_tbl
WHERE left(tract_geoid, 2) = '09'
GROUP BY 1 ORDER BY 1;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 5. Did it work. EXPECT UNDER A MINUTE.
\echo
\echo bdc_tracts_we_cannot_place must now be 0 for state 09. The pairs are not
\echo recovered until step 4 is rebuilt, because carrier_tract_tbl and
\echo step4_osm_tbl were built before this.
\echo ===========================================================
\echo
SELECT (SELECT count(*) FROM census_tract_tbl WHERE left(tract_geoid,2) = '09')
         AS ct_tracts_held,
       (SELECT count(DISTINCT tract_geoid) FROM provider_brand_tract_tech_tbl
        WHERE left(tract_geoid,2) = '09') AS ct_tracts_in_bdc,
       (SELECT count(DISTINCT f.tract_geoid) FROM provider_brand_tract_tech_tbl f
        WHERE left(f.tract_geoid,2) = '09'
          AND NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                          WHERE t.tract_geoid = f.tract_geoid))
         AS ct_tracts_we_cannot_place;

\echo
\echo No tract may appear twice, which is what the rejected approach of adding
\echo rows alongside would have caused. Any row here is a bug.
\echo
SELECT tract_geoid, count(*) AS times
FROM census_tract_tbl GROUP BY 1 HAVING count(*) > 1 LIMIT 5;

\echo
\echo And no two tracts may now share a centroid in Connecticut, which is the
\echo other shape that failure would have taken.
\echo
SELECT round(lat::numeric, 6) AS lat, round(lon::numeric, 6) AS lon,
       count(*) AS tracts
FROM census_tract_tbl
WHERE left(tract_geoid, 2) = '09' AND lat IS NOT NULL
GROUP BY 1, 2 HAVING count(*) > 1 LIMIT 5;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 5. WHICH FORM DOES THE ZIP PATH USE. EXPECT UNDER A
\echo MINUTE.
\echo
\echo This is the question I have NOT answered and will not guess. Step 7
\echo allocates tracts to ZIPs through block_zip_tbl and tract2zip_tbl, which
\echo came from the Census block to ZCTA crosswalk and carry their OWN tract
\echo vintage. If they hold the planning region form, they now disagree with
\echo census_tract_tbl and Connecticut ZIP allocation needs the same crosswalk
\echo applied there.
\echo
\echo If the counts below are under 09001 to 09015, they already agree and
\echo nothing more is needed. If they are under 09110 to 09190, they do not,
\echo and that is the next fix.
\echo ===========================================================
\echo
-- block_zip_tbl is referenced directly because its DDL is in
-- geo/carrier_nodes/block_zip_load.sql and I have read it. tract2zip_tbl has
-- no CREATE TABLE anywhere in the repository that I could verify, so it is
-- reached through EXECUTE, which is resolved at RUN time. A to_regclass guard
-- around a static reference would NOT have worked: PostgreSQL does parse
-- analysis before execution, so naming a table that does not exist fails even
-- inside a CASE that would never evaluate. I made exactly that mistake
-- earlier today and the validator caught it.
SELECT 'block_zip_tbl' AS source,
       string_agg(DISTINCT left(tract_geoid, 5), ', ' ORDER BY left(tract_geoid, 5))
         AS ct_county_codes
FROM block_zip_tbl WHERE left(tract_geoid, 2) = '09';

DO $t2z$
DECLARE codes text;
BEGIN
    IF to_regclass('tract2zip_tbl') IS NULL THEN
        RAISE NOTICE 'tract2zip_tbl does not exist here, so nothing is known about its tract vintage.';
        RETURN;
    END IF;
    EXECUTE 'SELECT string_agg(DISTINCT left(tract_geoid, 5), '', '' ORDER BY left(tract_geoid, 5)) FROM tract2zip_tbl WHERE left(tract_geoid, 2) = ''09'''
      INTO codes;
    RAISE NOTICE 'tract2zip_tbl Connecticut county codes: %', coalesce(codes, 'none');
END
$t2z$;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 5. Install the guard, so a gazetteer reload cannot
\echo silently undo this. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
-- THIS GUARD TESTS THE CONSEQUENCE, NOT A PROXY, and my first version tested
-- the proxy. It asked whether any planning region county code survives in
-- census_tract_tbl, which the fixture showed is the wrong question: a
-- gazetteer tract with NO footprint counterpart legitimately keeps its
-- planning region code and costs nothing, so the proxy reports a failure
-- where there is none. What matters is whether every Connecticut tract the
-- footprint actually uses can be placed.
CREATE OR REPLACE FUNCTION connecticut_tracts_are_aligned() RETURNS boolean
LANGUAGE sql STABLE AS $fn$
  SELECT NOT EXISTS (
    SELECT 1
    FROM provider_brand_tract_tech_tbl f
    WHERE left(f.tract_geoid, 2) = '09'
      AND NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                      WHERE t.tract_geoid = f.tract_geoid))
$fn$;

COMMENT ON FUNCTION connecticut_tracts_are_aligned() IS
'False when the BDC footprint names a Connecticut tract that census_tract_tbl cannot place, which is what happens after coverage_holes.py reloads the gazetteer and puts the 2022 planning region county codes back. When false, connecticut_fix.sql must be re-run or 2,273 footprint pairs are dropped silently.';

SELECT connecticut_tracts_are_aligned() AS connecticut_is_aligned;

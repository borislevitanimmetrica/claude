-- ---------------------------------------------------------------------------
-- ASSERTIONS FOR THE ALSO-SERVES RULING. Run after osm_also_serves_fixture.sql
-- and osm_fill_holes.sql, in the throwaway database. Read only, and RAISES on
-- failure so a regression stops the run.
-- ---------------------------------------------------------------------------

\echo
\echo The OSM site inventory the ruling produced.
\echo
SELECT provider_id, brand_name, technology, tech_basis, osm_id
FROM provider_tech_site_osm_tbl
WHERE source = 'osm_exchange'
ORDER BY osm_id, provider_id, technology;

DO $assert$
DECLARE n integer;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM provider_tech_site_osm_tbl
                   WHERE osm_id = 'w111' AND provider_id = 130228
                     AND technology = 50 AND tech_basis = 'osm_building') THEN
        RAISE EXCEPTION
          'CenturyLink LOST its own fibre building. The ruling was add, not move.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM provider_tech_site_osm_tbl
                   WHERE osm_id = 'w111' AND provider_id = 130077
                     AND technology = 50
                     AND tech_basis = 'osm_building_also_serves') THEN
        RAISE EXCEPTION
          'AT&T did not gain the CenturyLink labelled building for fibre.';
    END IF;

    IF EXISTS (SELECT 1 FROM provider_tech_site_osm_tbl
               WHERE osm_id = 'w111' AND provider_id = 130077
                 AND technology = 10) THEN
        RAISE EXCEPTION
          'AT&T gained COPPER at a CenturyLink building. The ruling covers fibre only.';
    END IF;

    SELECT count(*) INTO n FROM provider_tech_site_osm_tbl
    WHERE osm_id = 'w222' AND provider_id = 130077 AND technology = 50;
    IF n <> 1 THEN
        RAISE EXCEPTION
          'AT&T has % fibre sites at its own building w222, expected exactly 1. The no-double-add guard failed.', n;
    END IF;

    -- Both carriers must be placed in the specific shared tract. Asserted on
    -- that tract and those two providers rather than on a global count, so
    -- that adding cases to the fixture cannot make this pass or fail by
    -- accident.
    SELECT count(*) INTO n FROM step4_osm_tbl
    WHERE tract_geoid = '08001000100' AND technology = 50
      AND provider_id IN (130077, 130228)
      AND nearest_km IS NOT NULL;
    IF n <> 2 THEN
        RAISE EXCEPTION
          'expected both carriers placed in shared tract 08001000100, got % placed pairs.', n;
    END IF;

    RAISE NOTICE 'all 5 also-serves assertions pass';
END
$assert$;

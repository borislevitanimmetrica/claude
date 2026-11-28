-- ---------------------------------------------------------------------------
-- ASSERTIONS FOR THE APPENDED FOOTPRINT. Run after
-- osm_also_serves_fixture.sql, carrier_footprint_extension.sql and
-- osm_fill_holes.sql, in the throwaway database. Read only, RAISES on
-- failure.
--
-- The fixture has CenturyLink filing fibre in tract 08001000100 and AT&T
-- filing fibre there too, plus CenturyLink-only fibre in 08001000200. So the
-- test can tell an append from a move, and a correct dedupe from a double
-- count.
-- ---------------------------------------------------------------------------

\echo
\echo The extended footprint the rules produced.
\echo
SELECT provider_id, technology, tract_geoid, footprint_source
FROM carrier_tract_ext_tbl
ORDER BY provider_id, technology, tract_geoid;

DO $assert$
DECLARE n integer;
BEGIN
    -- AT&T must gain the CenturyLink-only fibre tract as an extension.
    IF NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
                   WHERE provider_id = 130077 AND technology = 50
                     AND tract_geoid = '08001000200'
                     AND footprint_source = 'extension') THEN
        RAISE EXCEPTION
          'AT&T did not gain the CenturyLink fibre tract as an extension.';
    END IF;

    -- CenturyLink must still hold it. An append is not a move.
    IF NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
                   WHERE provider_id = 130228 AND technology = 50
                     AND tract_geoid = '08001000200'
                     AND footprint_source = 'native') THEN
        RAISE EXCEPTION
          'CenturyLink LOST a fibre tract. The ruling was append, not move.';
    END IF;

    -- A tract AT&T already filed stays native and is not also an extension.
    SELECT count(*) INTO n FROM carrier_tract_ext_tbl
    WHERE provider_id = 130077 AND technology = 50
      AND tract_geoid = '08001000100';
    IF n <> 1 THEN
        RAISE EXCEPTION
          'tract 08001000100 appears % times for AT&T, expected exactly 1. A tract AT&T already files must stay native, not be double counted.', n;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
                   WHERE provider_id = 130077 AND technology = 50
                     AND tract_geoid = '08001000100'
                     AND footprint_source = 'native') THEN
        RAISE EXCEPTION
          'tract 08001000100 should be native for AT&T, which files it directly.';
    END IF;

    -- AT&T must NOT gain CenturyLink copper. AT&T bought the fibre only.
    IF EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
               WHERE provider_id = 130077 AND technology = 10
                 AND footprint_source = 'extension') THEN
        RAISE EXCEPTION
          'AT&T gained COPPER by extension. The ruling is technology 50 only.';
    END IF;

    -- The native rows must reproduce carrier_tract_tbl exactly.
    SELECT (SELECT count(*) FROM carrier_tract_tbl)
         - (SELECT count(*) FROM carrier_tract_ext_tbl
            WHERE footprint_source = 'native') INTO n;
    IF n <> 0 THEN
        RAISE EXCEPTION
          'native rows differ from carrier_tract_tbl by %.', n;
    END IF;

    -- step 4 must carry the provenance through.
    IF NOT EXISTS (SELECT 1 FROM step4_osm_tbl
                   WHERE footprint_source = 'extension') THEN
        RAISE EXCEPTION
          'step4_osm_tbl has no extension rows, so the provenance was lost.';
    END IF;

    RAISE NOTICE 'all 7 extension assertions pass';
END
$assert$;

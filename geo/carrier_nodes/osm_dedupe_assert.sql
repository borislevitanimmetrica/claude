-- ---------------------------------------------------------------------------
-- ASSERTIONS FOR THE OSM EXCHANGE DEDUPE. Run after osm_dedupe_fixture.sql
-- and osm_fill_holes.sql, in the throwaway database. This file is read only.
--
-- It RAISES rather than printing a table, so a regression stops the run
-- instead of scrolling past.
-- ---------------------------------------------------------------------------

\echo
\echo What the dedupe decided for each fixture case.
\echo
SELECT osm_id, is_kept, reason FROM osm_feature_keep_tbl ORDER BY osm_id;

DO $assert$
DECLARE
    bad text;
    missing_case7 boolean;
BEGIN
    SELECT string_agg(e.osm_id || ' wanted ' || e.want || ' got '
                      || coalesce(k.is_kept::text, 'MISSING'), '; ')
      INTO bad
    FROM (VALUES
     ('w1453994325', true), ('a2907988650', false),
     ('r500000',     true), ('a1000001',    false),
     ('a1999999998', true),
     ('n700',        true), ('w800',        false),
     ('n900',        true), ('n901',        true),
     ('n1000',       true), ('n1001',       true)) AS e(osm_id, want)
    LEFT JOIN osm_feature_keep_tbl k ON k.osm_id = e.osm_id
    WHERE k.is_kept IS DISTINCT FROM e.want;

    SELECT EXISTS (SELECT 1 FROM osm_feature_keep_tbl WHERE osm_id = 'n1100')
      INTO missing_case7;

    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'DEDUPE REGRESSION: %', bad;
    END IF;
    IF missing_case7 THEN
        RAISE EXCEPTION
          'DEDUPE REGRESSION: n1100 is not telecom=exchange and must not be considered at all.';
    END IF;
    RAISE NOTICE 'all 12 dedupe assertions pass';
END
$assert$;

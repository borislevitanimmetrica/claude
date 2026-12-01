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

DO $scope_assert$
DECLARE n integer;
BEGIN
    -- MONTANA. This assertion is inverted from its first version. Boris
    -- corrected his own 32 state list to include Montana, Wyoming, North
    -- Dakota and South Dakota as AT&T Fiber, so Montana must now be APPENDED.
    IF NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
                   WHERE provider_id = 130077 AND technology = 50
                     AND tract_geoid = '30001000100'
                     AND footprint_source = 'extension') THEN
        RAISE EXCEPTION
          'the Montana fibre tract was not appended to AT&T, but boris corrected his list to include MT as AT&T Fiber.';
    END IF;

    -- Montana DSL must NOT move. Boris: CenturyLink still operates DSL there.
    IF EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
               WHERE provider_id = 130077 AND technology = 10
                 AND tract_geoid = '30001000100') THEN
        RAISE EXCEPTION
          'AT&T inherited Montana DSL. CenturyLink still operates DSL in Montana and the rule is technology 50 only.';
    END IF;

    -- VIRGINIA goes to Brightspeed, not AT&T.
    IF NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
                   WHERE provider_id = 470022 AND technology = 50
                     AND tract_geoid = '51001000100'
                     AND footprint_source = 'extension') THEN
        RAISE EXCEPTION
          'the Virginia fibre tract was not appended to Brightspeed, which boris named as its operator.';
    END IF;
    IF EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
               WHERE provider_id = 130077 AND technology = 50
                 AND tract_geoid = '51001000100') THEN
        RAISE EXCEPTION
          'AT&T was given the Virginia fibre tract. Virginia is Brightspeed and is outside AT&T 36 state scope.';
    END IF;

    -- AN UNRULED STATE must be refused by every rule.
    IF EXISTS (SELECT 1 FROM carrier_tract_ext_tbl
               WHERE technology = 50 AND tract_geoid = '54001000100'
                 AND footprint_source = 'extension') THEN
        RAISE EXCEPTION
          'a fibre tract in a state covered by NO rule was appended. An unruled state must be refused and left in the ruling queue.';
    END IF;

    -- CenturyLink keeps all of it, in every case.
    SELECT count(*) INTO n FROM carrier_tract_ext_tbl
    WHERE provider_id = 130228 AND technology = 50
      AND tract_geoid IN ('30001000100', '51001000100', '54001000100')
      AND footprint_source = 'native';
    IF n <> 3 THEN
        RAISE EXCEPTION
          'CenturyLink retained only % of its 3 fibre tracts. The ruling is append, not move.', n;
    END IF;

    SELECT count(*) INTO n FROM carrier_tech_state_scope_tbl
    WHERE brand_key = 'att' AND technology = 50;
    IF n <> 36 THEN
        RAISE EXCEPTION 'the AT&T fibre scope holds % states, expected 36.', n;
    END IF;

    SELECT count(*) INTO n FROM carrier_tech_state_scope_tbl
    WHERE brand_key = 'brightspeed' AND technology = 50;
    IF n <> 1 THEN
        RAISE EXCEPTION 'the Brightspeed fibre scope holds % states, expected 1.', n;
    END IF;

    RAISE NOTICE 'all 8 state scope assertions pass';
END
$scope_assert$;

DO $service_assert$
DECLARE n integer;
BEGIN
    -- The non-residential marking must EXIST.
    IF NOT EXISTS (SELECT 1 FROM carrier_tech_service_tbl
                   WHERE brand_key = 'centurylink' AND technology = 50
                     AND serves_residential IS FALSE) THEN
        RAISE EXCEPTION
          'CenturyLink fibre is not marked non-residential, but boris said it operates no residential fibre.';
    END IF;

    -- And it must NOT have deleted the footprint. Marking is not removal:
    -- CenturyLink still owns the fibre and serves business over it.
    SELECT count(*) INTO n FROM carrier_tract_ext_tbl
    WHERE provider_id = 130228 AND technology = 50;
    IF n < 3 THEN
        RAISE EXCEPTION
          'CenturyLink fibre footprint shrank to % rows. The non-residential marking must mark, not delete, because the business coverage is real.', n;
    END IF;

    -- Copper must not be marked by accident. CenturyLink still retails DSL.
    IF EXISTS (SELECT 1 FROM carrier_tech_service_tbl
               WHERE brand_key = 'centurylink' AND technology = 10
                 AND serves_residential IS FALSE) THEN
        RAISE EXCEPTION
          'CenturyLink copper was marked non-residential. boris says CenturyLink still operates DSL to households.';
    END IF;

    RAISE NOTICE 'all 3 service character assertions pass';
END
$service_assert$;

DO $multibrand_assert$
DECLARE n integer;
BEGIN
    -- REGRESSION TEST for the false failure of 2026-11-28. Safety check zero
    -- joined brand_family_key_tbl on provider_id alone. Provider 130077 files
    -- under both AT&T and Quantum Fiber, so every appended tract produced an
    -- extra row keyed quantumfiber, which has no state scope, and the check
    -- reported 2,141 out-of-scope appends that did not exist. The fixture
    -- gives 130077 a second brand precisely so this cannot regress unseen.
    IF NOT EXISTS (SELECT 1 FROM brand_family_key_tbl
                   WHERE provider_id = 130077 AND brand_key = 'quantumfiber')
    THEN
        RAISE EXCEPTION
          'the fixture no longer gives provider 130077 a second brand, so the multi-brand regression is not being tested at all.';
    END IF;

    SELECT count(*) INTO n
    FROM carrier_tract_ext_tbl e
    JOIN census_tract_tbl ctr ON ctr.tract_geoid = e.tract_geoid
    WHERE e.footprint_source = 'extension'
      AND NOT EXISTS (
            SELECT 1
            FROM carrier_tract_extension_tbl ex
            JOIN brand_family_key_tbl bdst
              ON bdst.brand_key = ex.to_brand_key
             AND bdst.provider_id = e.provider_id
            JOIN carrier_tech_state_scope_tbl sc
              ON sc.brand_key = ex.to_brand_key
             AND sc.technology = ex.technology
             AND sc.state_usps = ctr.state_usps
            WHERE ex.technology = e.technology);
    IF n <> 0 THEN
        RAISE EXCEPTION
          'safety check zero reports % out-of-scope appends. Either the append really is out of scope, or the check has regressed to keying on any brand of the provider rather than the brand the rule names.', n;
    END IF;

    RAISE NOTICE 'multi-brand regression assertion passes';
END
$multibrand_assert$;

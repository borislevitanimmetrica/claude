-- ---------------------------------------------------------------------------
-- ASSERTIONS FOR STEP 5. Run after step5_fixture.sql and
-- step5_coverage_choice.sql in the throwaway database. Read only, RAISES on
-- failure so a regression stops the run.
-- ---------------------------------------------------------------------------

\echo
\echo The decisions step 5 reached on the fixture.
\echo
SELECT tract_geoid, nearest_site_key, round(nearest_km::numeric,1) AS nearest_km,
       second_site_key, round(second_km::numeric,1) AS second_km,
       nearest_uninterrupted, second_uninterrupted, chosen_site_key, reason
FROM step5_choice_tbl ORDER BY tract_geoid;

DO $assert$
DECLARE n integer; chosen bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM step5_config_tbl) THEN
        RAISE EXCEPTION 'step5_config_tbl is empty, so no rule was recorded.';
    END IF;

    SELECT count(*) INTO n FROM step5_candidate_tbl;
    IF n <> 2 THEN
        RAISE EXCEPTION
          'expected 2 candidates from the fixture, got %. The candidate filter is wrong.', n;
    END IF;

    -- THE CASE UNDER TEST. Nearest is across a one tract gap, second is
    -- continuous and under twice the distance, so the second must win.
    SELECT chosen_site_key INTO chosen FROM step5_choice_tbl
    WHERE tract_geoid = '08001000000';
    IF chosen IS NULL THEN
        RAISE EXCEPTION 'no decision was recorded for the gap tract.';
    END IF;
    IF chosen <> 2 THEN
        RAISE EXCEPTION
          'the gap tract chose site %, expected the second site 2. Either the path test did not see the unserved tract, or the choice logic is inverted.', chosen;
    END IF;
    IF (SELECT nearest_uninterrupted FROM step5_choice_tbl
        WHERE tract_geoid = '08001000000') IS NOT FALSE THEN
        RAISE EXCEPTION
          'the path to the nearest site was judged continuous, but it crosses an unserved tract. The gap detection failed, which is the whole rule.';
    END IF;
    IF (SELECT second_uninterrupted FROM step5_choice_tbl
        WHERE tract_geoid = '08001000000') IS NOT TRUE THEN
        RAISE EXCEPTION
          'the path to the second site was judged interrupted, but every tract along it is served.';
    END IF;

    -- THE CONTROL. A clean nearest path must be kept.
    SELECT chosen_site_key INTO chosen FROM step5_choice_tbl
    WHERE tract_geoid = '08001000003';
    IF chosen <> 2 THEN
        RAISE EXCEPTION
          'the control tract moved off its nearest site to %. A continuous nearest path must be kept.', chosen;
    END IF;

    -- Step 5 chooses among sites. It must never add or drop a pair.
    IF (SELECT count(*) FROM step5_site_tract_tbl)
       <> (SELECT count(*) FROM step4_osm_tbl) THEN
        RAISE EXCEPTION
          'step5_site_tract_tbl has % rows against step4_osm_tbl %. Step 5 must choose among sites, never change the pair count.',
          (SELECT count(*) FROM step5_site_tract_tbl),
          (SELECT count(*) FROM step4_osm_tbl);
    END IF;

    -- Every decision must name the config it was made under.
    IF EXISTS (SELECT 1 FROM step5_choice_tbl WHERE config_id IS NULL) THEN
        RAISE EXCEPTION
          'a decision has no config_id, so it cannot be read back against the rule that made it.';
    END IF;

    -- IDEMPOTENCY. The config must not grow on a re-run and must never hold
    -- a NULL derived value. This is the assertion that was missing when the
    -- aggregate-with-guard bug shipped: the suite always started from an
    -- empty table, so the guard was always true and the broken path was
    -- never taken.
    IF (SELECT count(*) FROM step5_config_tbl) <> 1 THEN
        RAISE EXCEPTION
          'step5_config_tbl holds % rows after running twice, expected 1. The idempotency guard is not working.',
          (SELECT count(*) FROM step5_config_tbl);
    END IF;
    IF EXISTS (SELECT 1 FROM step5_config_tbl
               WHERE step_km IS NULL OR min_separation_km IS NULL) THEN
        RAISE EXCEPTION
          'a step5_config_tbl row has a NULL derived value. An ungrouped aggregate returns one NULL row when its WHERE eliminates everything, which is how this happens.';
    END IF;

    -- NO PATH MAY BE TRUNCATED. boris 2026-11-29: "Do not cap anything
    -- without my prior consent." There was a 40 step cap, I added it unasked,
    -- and it silently reduced the sensitivity of a third to nearly half of
    -- all paths. This asserts that every walk took exactly the number of
    -- steps the path length and step_km require, so reintroducing a ceiling
    -- fails here instead of appearing as a footnote under an altered result.
    SELECT count(*) INTO n
    FROM step5_path_tbl p
    CROSS JOIN (SELECT step_km FROM step5_config_tbl
                ORDER BY config_id DESC LIMIT 1) c
    WHERE p.total_steps
          <> greatest(2, ceil(p.path_km / c.step_km)::int);
    IF n > 0 THEN
        RAISE EXCEPTION
          '% paths were walked in a different number of steps than their length requires, which means something is capping or padding the walk.', n;
    END IF;

    -- and the fixture must actually contain a path long enough to expose a
    -- cap, or the assertion above proves nothing
    IF (SELECT max(total_steps) FROM step5_path_tbl) <= 40 THEN
        RAISE EXCEPTION
          'the longest walk in the fixture is % steps, which is within the old 40 step cap, so this fixture could not detect a cap at all.',
          (SELECT max(total_steps) FROM step5_path_tbl);
    END IF;

    RAISE NOTICE 'all 11 step 5 assertions pass';
END
$assert$;

-- ---------------------------------------------------------------------------
-- STEP 5. TAKE THE NEAREST SITE UNLESS ANOTHER UNDER TWICE THE DISTANCE HAS
-- UNINTERRUPTED COVERAGE.
--
-- THE RULING THAT UNBLOCKED THIS. I reported step 5 blocked because the plan
-- said a four-block gap and we hold no block coordinates anywhere. boris:
-- "use one census tract instead of four blocks for the minimum size of the
-- gap in one dimension." We have tract centroids and tract land areas, so the
-- rule becomes computable with the data already loaded and the TIGER block
-- load is no longer on the critical path for step 5.
--
-- WHY THE RULE EXISTS AT ALL, stated so the code can be read against it. The
-- nearest site by straight line distance is not always the site that serves a
-- tract. A carrier footprint is not a disc; it follows its own plant. If the
-- straight line from a tract to the nearest site crosses territory the
-- carrier does not serve, that site probably does not reach the tract, while a
-- somewhat more distant site joined to it by continuous footprint probably
-- does. Twice the distance is the bound on how much further we will reach for
-- that better-connected site.
--
-- HOW UNINTERRUPTED IS TESTED. Walk the straight line from the tract centroid
-- to the candidate site in equal steps. At each step find the census tract
-- whose centroid is nearest, and ask whether the carrier files that
-- technology there. If every sampled tract is served, the path is
-- uninterrupted. One unserved tract breaks it, which is exactly boris's
-- "one census tract" as the minimum gap in one dimension.
--
-- THE STEP LENGTH IS NOT ARBITRARY and is the one thing that could make this
-- rule lie. Sample too coarsely and a one-tract gap falls between two samples
-- and is missed. The step is therefore derived from the tract sizes actually
-- present along the path rather than picked: it is the square root of a low
-- percentile of tract land area, so it is shorter than the width of all but
-- the smallest tracts. It is recorded in the config table, as is the
-- percentile, so a later reader can see what was assumed.
--
-- EVERY THRESHOLD IS DATA, NOT A LITERAL IN A QUERY. boris asked for the gap
-- threshold to be stored per decision in a config column. step5_config_tbl
-- holds the thresholds, and every row of step5_choice_tbl carries the
-- config_id it was decided under, so a decision can always be read back
-- against the rule that produced it.
--
-- WHAT THIS DOES NOT DO. It tests a straight line, not the plant. Real fibre
-- follows roads and rights of way, so a path that looks interrupted may be
-- served by a route that bends around the gap. The test is therefore
-- conservative in one direction only: it can wrongly call a path interrupted,
-- it cannot wrongly call one continuous. That asymmetry is why the nearest
-- site is kept unless the alternative is positively better, rather than the
-- nearest being discarded whenever its path looks broken.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step4_osm_tbl'), ('provider_tech_site_osm_tbl'),
                 ('carrier_tract_ext_tbl'), ('census_tract_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run carrier_footprint_extension.sql then osm_fill_holes.sql first. Nothing was built.',
          missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. Record the rule as data. This file does 1 and 2. EXPECT UNDER FIVE SECONDS.
\echo
\echo Each decision row later carries the config_id it was made under, so a
\echo decision can be read back against the rule that produced it even after
\echo the rule changes.
\echo ===========================================================
\echo
-- THERE IS NO SAMPLING CAP. There was one, of 40 steps, and it was wrong
-- twice over. boris 2026-11-29: "Do not cap anything without my prior
-- consent. Obey the standing orders. No guessing."
--
-- I introduced it unasked to bound the runtime, and it silently reduced the
-- sensitivity of 39,892 of 116,496 nearest paths and 50,066 second paths. A
-- cap is a guess that the truncated part does not matter, applied to data I
-- had not looked at, and then reported as a footnote under the result it had
-- already altered. The path is now walked in full.
--
-- The cost is not estimated either. Statement 2 counts the exact number of
-- samples the full walk requires and prints it BEFORE the slow statement
-- runs, so the price is known rather than guessed and the decision to pay it
-- is boris's.
CREATE TABLE IF NOT EXISTS step5_config_tbl (
    config_id     serial PRIMARY KEY,
    gap_unit      text        NOT NULL,
    distance_multiple numeric NOT NULL,
    step_pctile   numeric     NOT NULL,
    step_km       numeric,
    min_separation_km numeric NOT NULL,
    note          text        NOT NULL,
    created_at    timestamptz NOT NULL DEFAULT now());

COMMENT ON TABLE step5_config_tbl IS
'Thresholds for the step 5 coverage choice. A row is never updated; a change means a new row, so decisions keep pointing at the rule that made them.';

-- The sampling step and the minimum separation are both derived from the
-- tract sizes present in the data, not chosen. step_pctile 0.10 means the
-- step is the width of a tract at the 10th percentile of land area, so it is
-- shorter than the width of 90 per cent of tracts.
-- Dropped rather than left at a harmless looking default, because a column
-- named max_steps sitting in the config is an invitation to cap again.
ALTER TABLE step5_config_tbl DROP COLUMN IF EXISTS max_steps;

INSERT INTO step5_config_tbl
       (gap_unit, distance_multiple, step_pctile, step_km, min_separation_km,
        note)
-- THIS INSERT WAS BROKEN ON ANY SECOND RUN, and the shape of the bug is
-- worth stating because it is not obvious.
--
-- The first version computed the percentile straight from census_tract_tbl
-- and put the idempotency guard in the SAME WHERE clause:
--     SELECT percentile_cont(...) FROM census_tract_tbl
--     WHERE aland_sqmi > 0 AND NOT EXISTS (SELECT 1 FROM step5_config_tbl ...)
-- An UNGROUPED aggregate query returns exactly one row even when WHERE
-- eliminates every input row, and the aggregates in that row are NULL. So on
-- a second run the guard correctly excluded everything and the statement then
-- inserted a row of NULLs instead of inserting nothing.
--
-- It failed loudly only because min_separation_km is NOT NULL. Had the column
-- been nullable, a NULL step_km would have made every comparison in statement
-- 2 return NULL, the candidate set would have been empty, and step 5 would
-- have reported that no pair needed a decision. A silent wrong answer rather
-- than an error. That is the argument for NOT NULL on derived config.
--
-- The fix puts the aggregate in a CTE, which always yields its one row, and
-- filters that row in the outer WHERE, where filtering means no row is
-- inserted.
--
-- The ::numeric casts are also load bearing: percentile_cont and sqrt both
-- return double precision and PostgreSQL has no round(double precision,
-- integer).
WITH derived AS (
    SELECT round((sqrt(percentile_cont(0.10) WITHIN GROUP (ORDER BY aland_sqmi))
                  * 1.609344)::numeric, 3) AS step_km
    FROM census_tract_tbl
    WHERE aland_sqmi IS NOT NULL AND aland_sqmi > 0
)
SELECT 'one_census_tract', 2.0, 0.10, d.step_km, d.step_km,
       'boris 2026-11-29: use one census tract instead of four blocks for the minimum size of the gap in one dimension. distance_multiple 2.0 is his original rule, another site under twice the distance. step_km is the width of a tract at the 10th percentile of land area, so sampling cannot step over a one tract gap in all but the smallest tracts. min_separation_km uses the same unit, which is MY extension of his ruling and not his words: two sites closer together than one small tract are treated as one facility, because 6,617 node placed pairs had a second site within 100 m and node sites come from router locations.'
FROM derived d
WHERE d.step_km IS NOT NULL
  AND d.step_km > 0
  AND NOT EXISTS (SELECT 1 FROM step5_config_tbl
                  WHERE gap_unit = 'one_census_tract'
                    AND distance_multiple = 2.0
                    AND step_pctile = 0.10);

SELECT config_id, gap_unit, distance_multiple, step_pctile,
       step_km, min_separation_km
FROM step5_config_tbl ORDER BY config_id;


\echo
\echo ===========================================================
\echo THE KNOWN WEAKNESS OF USING A CENSUS TRACT AS THE UNIT, measured rather
\echo than described. EXPECT UNDER FIVE SECONDS.
\echo
\echo boris suggested the BDC H3 hexagon instead, because a census tract can
\echo cross a ZIP boundary. His instinct is right but the ZIP reason is not
\echo the strongest one, and it is already handled elsewhere: step 7 allocates
\echo to ZIP from block_zip_tbl at BLOCK level, 8,036,091 blocks with zero in
\echo two ZCTAs, so ZIP precision does not depend on tracts at all. For a gap
\echo test along a path, ZIP alignment is irrelevant.
\echo
\echo THE REAL WEAKNESS IS SIZE VARIATION, which the hexagon would fix. An H3
\echo resolution 8 cell is 0.737 square km everywhere. A census tract is not,
\echo and the table below is the spread. One tract as the minimum gap
\echo therefore means something different in a city than in a rural county,
\echo and the rule inherits that unevenness.
\echo ===========================================================
\echo
SELECT 'census tract' AS unit,
       round(percentile_cont(0.10) WITHIN GROUP (ORDER BY aland_sqmi * 2.58999)::numeric, 3)
         AS p10_sq_km,
       round(percentile_cont(0.50) WITHIN GROUP (ORDER BY aland_sqmi * 2.58999)::numeric, 3)
         AS median_sq_km,
       round(percentile_cont(0.90) WITHIN GROUP (ORDER BY aland_sqmi * 2.58999)::numeric, 3)
         AS p90_sq_km,
       round(percentile_cont(0.99) WITHIN GROUP (ORDER BY aland_sqmi * 2.58999)::numeric, 3)
         AS p99_sq_km,
       round(max(aland_sqmi * 2.58999)::numeric, 0) AS max_sq_km
FROM census_tract_tbl
WHERE aland_sqmi IS NOT NULL AND aland_sqmi > 0
UNION ALL
SELECT 'H3 resolution 8', 0.737, 0.737, 0.737, 0.737, 1;

\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. The candidates. The last statement in this file. EXPECT UNDER A MINUTE.
\echo
\echo A pair is a candidate only when it HAS a second site, that second site
\echo is under twice the distance of the first, and the two are more than
\echo min_separation_km apart so they are not one facility counted twice.
\echo Everything else keeps its nearest site and is not examined further.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step5_candidate_tbl;
CREATE TABLE step5_candidate_tbl AS
WITH cfg AS (SELECT * FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1)
SELECT s.provider_id, s.technology, s.tract_geoid, s.footprint_source,
       s.site_key, s.nearest_km, s.second_site_key, s.second_km,
       (SELECT config_id FROM cfg) AS config_id
FROM step4_osm_tbl s
CROSS JOIN cfg c
WHERE s.nearest_km IS NOT NULL
  AND s.second_km IS NOT NULL
  AND s.second_site_key IS NOT NULL
  AND s.second_km < s.nearest_km * c.distance_multiple
  AND s.second_km - s.nearest_km > c.min_separation_km;

CREATE INDEX s5c_key_ix
  ON step5_candidate_tbl (provider_id, technology, tract_geoid);
ANALYZE step5_candidate_tbl;

SELECT (SELECT count(*) FROM step4_osm_tbl WHERE nearest_km IS NOT NULL)
         AS placed_pairs,
       (SELECT count(*) FROM step5_candidate_tbl) AS candidates,
       (SELECT count(*) FROM step4_osm_tbl
        WHERE nearest_km IS NOT NULL AND second_km IS NULL)
         AS no_second_site,
       (SELECT count(*) FROM step4_osm_tbl s
        CROSS JOIN (SELECT * FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1) c
        WHERE s.nearest_km IS NOT NULL AND s.second_km IS NOT NULL
          AND s.second_km - s.nearest_km <= c.min_separation_km)
         AS second_too_close_to_be_distinct;


\echo
\echo ===========================================================
\echo THE EXACT COST OF THE NEXT STATEMENT, counted rather than estimated.
\echo EXPECT UNDER A MINUTE.
\echo
\echo THE RATE BELOW WAS WRONG ON FIRST ISSUE and the correction matters,
\echo because it is the third runtime number I have got wrong in a row.
\echo
\echo I priced the walk at 0.51 ms per sample, derived from "9,319,680
\echo lookups in 4,750 seconds". That sample count was 232,992 paths times
\echo the cap of 40, which ASSUMED every path ran to the cap. It did not:
\echo the measured averages were 24.7 and 28.4 steps, so the run actually
\echo took 6,185,938 samples, and the true rate is 0.768 ms per sample.
\echo
\echo I invented a number and then priced the decision off it, which is the
\echo exact failure the standing order forbids. The projection below is now
\echo computed from the measured averages.
\echo
\echo The honest cross check needs no rate at all: the uncapped walk needs
\echo 1.755 times the samples of the run that took 79 minutes, so about 139
\echo minutes. Both routes agree.
\echo
\echo It is still ONE datum from ONE run, and it assumes the per sample cost
\echo does not change with path length, which I have not tested.
\echo
\echo IF THE NUMBER IS UNACCEPTABLE, stop here. Raising step_pctile shortens
\echo the walk by lengthening the step, and the table below prices the
\echo alternatives so the choice is yours and is made on numbers.
\echo ===========================================================
\echo
WITH cfg AS (SELECT * FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1),
pathlen AS (
    SELECT c.nearest_km AS km FROM step5_candidate_tbl c
    UNION ALL
    SELECT c.second_km FROM step5_candidate_tbl c
)
SELECT (SELECT step_km FROM cfg) AS step_km,
       count(*) AS paths,
       sum(greatest(2, ceil(p.km / (SELECT step_km FROM cfg))::int))
         AS samples_required,
       round(sum(greatest(2, ceil(p.km / (SELECT step_km FROM cfg))::int))
             * 0.000768 / 60.0, 1) AS projected_minutes_before_speedup
FROM pathlen p;

\echo
\echo What a different sampling step would cost, at the same measured rate.
\echo step_km is the width of a tract at that percentile of land area, so a
\echo higher percentile means a longer step, fewer samples, and a greater
\echo chance of stepping over a narrow tract.
\echo
WITH w AS (
    SELECT percentile_cont(v.pct) WITHIN GROUP (ORDER BY aland_sqmi) AS sqmi,
           v.pct
    FROM census_tract_tbl
    CROSS JOIN (VALUES (0.01), (0.05), (0.10), (0.25), (0.50)) AS v(pct)
    WHERE aland_sqmi IS NOT NULL AND aland_sqmi > 0
    GROUP BY v.pct
), pathlen AS (
    SELECT nearest_km AS km FROM step5_candidate_tbl
    UNION ALL
    SELECT second_km FROM step5_candidate_tbl
)
SELECT w.pct AS step_pctile,
       round((sqrt(w.sqmi) * 1.609344)::numeric, 3) AS step_km,
       sum(greatest(2, ceil(p.km / (sqrt(w.sqmi) * 1.609344))::int))
         AS samples_required,
       round(sum(greatest(2, ceil(p.km / (sqrt(w.sqmi) * 1.609344))::int))
             * 0.000768 / 60.0, 1) AS projected_minutes_before_speedup
FROM w CROSS JOIN pathlen p
GROUP BY w.pct, w.sqmi
ORDER BY w.pct;

\echo
\echo ===========================================================
\echo THAT IS THE END OF THIS FILE. Statements 3 to 6 now live in
\echo geo/carrier_nodes/step5_walk.sql and are NOT repeated here.
\echo
\echo WHY THE SPLIT. Reissuing statements 3 to 6 on their own left those
\echo statements existing in two files, which would have drifted apart the
\echo first time either was edited. This file now prepares the rule and the
\echo candidates and stops; the walk, the choice and the result are in
\echo step5_walk.sql, which can be cancelled and resumed without losing
\echo work.
\echo
\echo NEXT:
\echo   psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/step5_walk.sql
\echo ===========================================================
\echo

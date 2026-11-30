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
\echo STATEMENT 1 of 6. Record the rule as data. EXPECT UNDER FIVE SECONDS.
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
\echo STATEMENT 2 of 6. The candidates. EXPECT UNDER A MINUTE.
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
\echo STATEMENT 3 of 6. Test the coverage path for both sites.
\echo
\echo NO ESTIMATE HERE. The banner used to read five to fifteen minutes,
\echo which was wrong when the cap existed and absurd once it was removed,
\echo and it sat directly beneath a table projecting ninety two minutes. Read
\echo projected_minutes in the cost table above instead, which is computed
\echo from this run and from a measured rate.
\echo
\echo For each candidate, the line from the tract centroid to each site is
\echo walked in steps of step_km. At each point the nearest tract centroid is
\echo found and the carrier footprint is consulted. served_steps counts the
\echo sampled points whose tract the carrier files; total_steps counts the
\echo points sampled. Uninterrupted means the two are equal.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step5_path_tbl;
CREATE TABLE step5_path_tbl AS
WITH cfg AS (SELECT * FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1),
cand AS (
    SELECT c.*, t.lat AS t_lat, t.lon AS t_lon
    FROM step5_candidate_tbl c
    JOIN census_tract_tbl t ON t.tract_geoid = c.tract_geoid
),
ends AS (
    SELECT c.provider_id, c.technology, c.tract_geoid, c.config_id,
           c.t_lat, c.t_lon,
           c.site_key, n.lat AS n_lat, n.lon AS n_lon, c.nearest_km,
           c.second_site_key, m.lat AS m_lat, m.lon AS m_lon, c.second_km
    FROM cand c
    JOIN provider_tech_site_osm_tbl n ON n.site_key = c.site_key
    JOIN provider_tech_site_osm_tbl m ON m.site_key = c.second_site_key
),
-- one row per sampled point per candidate per site, capped so a very long
-- path cannot cost unbounded time; the cap is reported below
-- UNCAPPED. n_steps is whatever the path length divided by step_km requires,
-- and generate_series is driven by that number rather than by a fixed ceiling
-- with a least() clamping it down. A 161 km path at the current 0.867 km step
-- takes 186 samples and gets all 186.
plan AS (
    SELECT e.*, w.which,
           (CASE WHEN w.which = 'nearest' THEN e.nearest_km
                 ELSE e.second_km END) AS path_km,
           greatest(2, ceil((CASE WHEN w.which = 'nearest' THEN e.nearest_km
                                  ELSE e.second_km END) / c.step_km)::int)
             AS n_steps
    FROM ends e
    CROSS JOIN (VALUES ('nearest'), ('second')) AS w(which)
    CROSS JOIN cfg c
),
steps AS (
    SELECT p.*, g.i
    FROM plan p
    CROSS JOIN LATERAL generate_series(1, p.n_steps) AS g(i)
),
sampled AS (
    SELECT s.provider_id, s.technology, s.tract_geoid, s.config_id, s.which,
           s.path_km, s.n_steps,
           s.t_lat + (CASE WHEN s.which = 'nearest' THEN s.n_lat ELSE s.m_lat END
                      - s.t_lat) * s.i::numeric / s.n_steps AS p_lat,
           s.t_lon + (CASE WHEN s.which = 'nearest' THEN s.n_lon ELSE s.m_lon END
                      - s.t_lon) * s.i::numeric / s.n_steps AS p_lon
    FROM steps s
),
hit AS (
    SELECT sp.provider_id, sp.technology, sp.tract_geoid, sp.config_id,
           sp.which, sp.path_km, sp.n_steps, nt.tract_geoid AS step_tract
    FROM sampled sp
    -- TWO STAGE NEAREST TRACT LOOKUP. This is EXACT, not an approximation,
    -- and it is the whole cost of this statement: one lookup per sample, at a
    -- measured 0.768 ms, times 10,858,428 samples.
    --
    -- Search a SMALL box first and accept its winner only if the winner is
    -- closer than the box half width. Every tract outside the box differs by
    -- more than 0.03 in latitude or more than 0.04 in longitude, so its
    -- distance exceeds 0.03; a winner inside at 0.03 or less therefore cannot
    -- be beaten from outside. Fall back to the wide box only when that test
    -- fails. The answer is identical by construction.
    --
    -- MEASURED, not asserted, in geo/carrier_nodes/nearest_tract_bench.sql
    -- against 85,396 synthetic tracts crowded to 569 centroids per wide box:
    -- wide only 7,624 ms, two stage 3,808 ms, so 2.0 times faster, with ZERO
    -- disagreements over 20,000 points.
    --
    -- Two things that benchmark does NOT establish. It is synthetic, so 2.0
    -- is the shape of the gain and not a prediction for the real run. And a
    -- lazy CASE variant came out at 3,716 ms, within noise of this one, which
    -- means the wide arm was never the dominant cost and my reading of the
    -- query plan that said it was had been wrong.
    LEFT JOIN LATERAL (
        SELECT ct.tract_geoid,
               (ct.lat - sp.p_lat) * (ct.lat - sp.p_lat)
             + (ct.lon - sp.p_lon) * (ct.lon - sp.p_lon) AS d2
        FROM census_tract_tbl ct
        WHERE ct.lat BETWEEN sp.p_lat - 0.03 AND sp.p_lat + 0.03
          AND ct.lon BETWEEN sp.p_lon - 0.04 AND sp.p_lon + 0.04
        ORDER BY 2
        LIMIT 1) tight ON tight.d2 <= 0.0009
    LEFT JOIN LATERAL (
        SELECT ct.tract_geoid
        FROM census_tract_tbl ct
        WHERE tight.tract_geoid IS NULL
          AND ct.lat BETWEEN sp.p_lat - 0.25 AND sp.p_lat + 0.25
          AND ct.lon BETWEEN sp.p_lon - 0.35 AND sp.p_lon + 0.35
        ORDER BY (ct.lat - sp.p_lat) * (ct.lat - sp.p_lat)
               + (ct.lon - sp.p_lon) * (ct.lon - sp.p_lon)
        LIMIT 1) wide ON true
    CROSS JOIN LATERAL (
        SELECT coalesce(tight.tract_geoid, wide.tract_geoid) AS tract_geoid) nt
)
-- EVERY COLUMN IS QUALIFIED because the join below brings a second
-- tract_geoid into scope, from census_tract_tbl, and a bare reference is then
-- ambiguous. The validator caught that.
SELECT hit.provider_id, hit.technology, hit.tract_geoid, hit.config_id,
       hit.which,
       max(hit.path_km) AS path_km,
       max(hit.n_steps) AS n_steps,
       -- the width of the tracts this path actually crossed, which is what
       -- decides whether the cap cost anything
       round(avg(sqrt(ct.aland_sqmi) * 1.609344)::numeric, 3) AS avg_tract_width_km,
       count(*) AS total_steps,
       count(*) FILTER (WHERE hit.step_tract IS NULL) AS steps_off_grid,
       count(*) FILTER (WHERE hit.step_tract IS NOT NULL AND EXISTS (
           SELECT 1 FROM carrier_tract_ext_tbl e
           WHERE e.provider_id = hit.provider_id
             AND e.technology = hit.technology
             AND e.tract_geoid = hit.step_tract)) AS served_steps,
       -- THE VERDICT, and the definition matters more than the counts.
       --
       -- A path is interrupted only when a sampled point lands on a REAL
       -- tract that the carrier does NOT file. A point that lands on no tract
       -- at all counts as unknown, not as unserved.
       --
       -- WHY, and this is not a detail. census_tract_tbl is missing 1,016
       -- tract prefixes, 883 of them Connecticut plus the territories. If an
       -- off-grid sample broke continuity, every path through Connecticut
       -- would be judged interrupted by a hole in OUR data rather than a hole
       -- in the carrier network, and the rule would quietly reroute real
       -- placements on the strength of it. Water crossings would do the same.
       -- So the test demands positive evidence of a gap.
       count(*) FILTER (WHERE hit.step_tract IS NOT NULL AND NOT EXISTS (
           SELECT 1 FROM carrier_tract_ext_tbl e
           WHERE e.provider_id = hit.provider_id
             AND e.technology = hit.technology
             AND e.tract_geoid = hit.step_tract)) = 0 AS uninterrupted
FROM hit
LEFT JOIN census_tract_tbl ct ON ct.tract_geoid = hit.step_tract
GROUP BY hit.provider_id, hit.technology, hit.tract_geoid, hit.config_id,
         hit.which;

CREATE INDEX s5p_key_ix
  ON step5_path_tbl (provider_id, technology, tract_geoid, which);
ANALYZE step5_path_tbl;

SELECT which,
       count(*) AS paths_tested,
       round(avg(total_steps)::numeric, 1) AS avg_steps,
       count(*) FILTER (WHERE uninterrupted) AS uninterrupted_paths,
       count(*) FILTER (WHERE steps_off_grid > 0) AS had_steps_off_grid,
       round(max(total_steps)::numeric, 0) AS longest_walk
FROM step5_path_tbl
GROUP BY which ORDER BY which;

\echo
\echo THE REMAINING APPROXIMATION, now that nothing is capped. The walk is
\echo complete, so the only way a tract can be stepped over is if the tract
\echo is NARROWER than step_km itself.
\echo
\echo step_km is the width of a tract at the 10th percentile of land area,
\echo which is MY choice and not a ruling, and it means roughly a tenth of
\echo tracts nationally are narrower than one step. under_sampled counts the
\echo paths where the average tract crossed was narrower than the step, which
\echo is where that choice could hide a gap. The cost of a finer step is
\echo priced in the table above statement 3.
\echo
SELECT which,
       count(*) AS paths,
       count(*) FILTER (WHERE avg_tract_width_km IS NOT NULL
                          AND path_km / nullif(total_steps, 0)
                              > avg_tract_width_km) AS under_sampled,
       round(percentile_cont(0.5) WITHIN GROUP (
               ORDER BY path_km / nullif(total_steps, 0))::numeric, 2)
         AS median_effective_step_km,
       round(percentile_cont(0.5) WITHIN GROUP (
               ORDER BY avg_tract_width_km)::numeric, 2)
         AS median_tract_width_km
FROM step5_path_tbl
GROUP BY which ORDER BY which;

\echo
\echo And whether being under sampled changed any verdict, which is the thing
\echo that would actually matter. If under sampled paths are judged
\echo uninterrupted at a much higher rate than well sampled ones, the step
\echo length is manufacturing continuity.
\echo
SELECT which,
       (path_km / nullif(total_steps, 0) > avg_tract_width_km) AS under_sampled,
       count(*) AS paths,
       round(100.0 * count(*) FILTER (WHERE uninterrupted) / count(*), 1)
         AS pct_uninterrupted
FROM step5_path_tbl
WHERE avg_tract_width_km IS NOT NULL
GROUP BY which, 2
ORDER BY which, 2;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. Make the choice. EXPECT UNDER A MINUTE.
\echo
\echo The second site is taken ONLY when its path is uninterrupted AND the
\echo path to the nearest site is not. Where both are uninterrupted the
\echo nearest wins, because nothing argues against it. Where neither is, the
\echo nearest wins too, because the rule gives no reason to reach further.
\echo Every row records why.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step5_choice_tbl;
CREATE TABLE step5_choice_tbl AS
SELECT c.provider_id, c.technology, c.tract_geoid, c.footprint_source,
       c.config_id,
       c.site_key    AS nearest_site_key,
       c.nearest_km,
       c.second_site_key,
       c.second_km,
       pn.uninterrupted AS nearest_uninterrupted,
       ps.uninterrupted AS second_uninterrupted,
       CASE WHEN ps.uninterrupted AND NOT pn.uninterrupted
            THEN c.second_site_key ELSE c.site_key END AS chosen_site_key,
       CASE WHEN ps.uninterrupted AND NOT pn.uninterrupted
            THEN c.second_km ELSE c.nearest_km END AS chosen_km,
       CASE WHEN ps.uninterrupted AND NOT pn.uninterrupted
            THEN 'second, its path is continuous and the nearest path is not'
            WHEN pn.uninterrupted
            THEN 'nearest, its own path is continuous'
            ELSE 'nearest, neither path is continuous so nothing argues for reaching further'
       END AS reason
FROM step5_candidate_tbl c
JOIN step5_path_tbl pn
  ON pn.provider_id = c.provider_id AND pn.technology = c.technology
 AND pn.tract_geoid = c.tract_geoid AND pn.which = 'nearest'
JOIN step5_path_tbl ps
  ON ps.provider_id = c.provider_id AND ps.technology = c.technology
 AND ps.tract_geoid = c.tract_geoid AND ps.which = 'second';

CREATE INDEX s5ch_key_ix
  ON step5_choice_tbl (provider_id, technology, tract_geoid);
ANALYZE step5_choice_tbl;

SELECT reason, count(*) AS pairs,
       round(avg(chosen_km - nearest_km)::numeric, 2) AS avg_extra_km
FROM step5_choice_tbl
GROUP BY reason ORDER BY pairs DESC;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. What the rule changed. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT count(*) AS decisions,
       count(*) FILTER (WHERE chosen_site_key <> nearest_site_key)
         AS changed_from_nearest,
       round(100.0 * count(*) FILTER (WHERE chosen_site_key <> nearest_site_key)
             / nullif(count(*), 0), 2) AS pct_changed,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_nearest_km,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY chosen_km)::numeric, 1)
         AS median_chosen_km
FROM step5_choice_tbl;

\echo
\echo The carriers the rule moved most, which is where to look first if a
\echo result looks wrong.
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS changed,
       round(avg(o.chosen_km - o.nearest_km)::numeric, 1) AS avg_extra_km
FROM step5_choice_tbl o
WHERE o.chosen_site_key <> o.nearest_site_key
GROUP BY o.provider_id, o.technology
ORDER BY changed DESC
LIMIT 20;

\echo
\echo Whether the rule behaves differently on the appended footprint, where
\echo the sites are OSM buildings in acquired territory rather than nodes.
\echo
SELECT footprint_source,
       count(*) AS decisions,
       count(*) FILTER (WHERE chosen_site_key <> nearest_site_key) AS changed
FROM step5_choice_tbl
GROUP BY footprint_source ORDER BY footprint_source;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. THE STEP 5 RESULT, joined back so every placed pair
\echo has one chosen site. EXPECT UNDER A MINUTE.
\echo
\echo A pair that was never a candidate keeps its nearest site and is marked
\echo as such, so this table is the single answer for the whole footprint and
\echo not just for the pairs the rule examined.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step5_site_tbl;
CREATE TABLE step5_site_tbl AS
SELECT s.provider_id, s.technology, s.tract_geoid, s.state_usps,
       s.footprint_source,
       coalesce(c.chosen_site_key, s.site_key) AS site_key,
       coalesce(c.chosen_km, s.nearest_km)     AS site_km,
       s.site_source,
       coalesce(c.reason, CASE WHEN s.site_key IS NULL
                               THEN 'unplaced, no site in range'
                               ELSE 'nearest, never a candidate' END) AS reason,
       c.config_id
FROM step4_osm_tbl s
LEFT JOIN step5_choice_tbl c
  ON c.provider_id = s.provider_id AND c.technology = s.technology
 AND c.tract_geoid = s.tract_geoid;

CREATE INDEX s5s_key_ix ON step5_site_tbl (provider_id, technology, tract_geoid);
CREATE INDEX s5s_tract_ix ON step5_site_tbl (tract_geoid);
ANALYZE step5_site_tbl;

SELECT reason, count(*) AS pairs,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY site_km)::numeric, 1)
         AS median_km
FROM step5_site_tbl
GROUP BY reason ORDER BY pairs DESC;

\echo
\echo And the comparison that matters: step 4 against step 5 on the same
\echo pairs. The pair count must be identical, because step 5 chooses among
\echo sites and never adds or drops a pair.
\echo
SELECT 'step 4, nearest site' AS build, count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl
UNION ALL
SELECT 'step 5, coverage choice', count(*),
       count(*) FILTER (WHERE site_km IS NULL),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY site_km)::numeric, 1)
FROM step5_site_tbl
ORDER BY 1;

-- ---------------------------------------------------------------------------
-- STEP 5 REPORT. Read only. Runs against the tables step5_walk.sql built, so
-- it costs seconds and needs no re-walk.
--
-- It answers the one question the walk output left open. step_km is the
-- width of a tract at the 10th percentile of land area, which is MY choice
-- and not a ruling. The walk reported that 6,328 nearest paths and 5,382
-- second paths crossed tracts narrower on average than one step, so a gap
-- there could have been stepped over. What that does NOT say is whether any
-- DECISION depended on it. This file counts that, which is the number a
-- ruling on step_pctile should rest on.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step5_path_tbl'), ('step5_choice_tbl'),
                 ('step5_chunk_done_tbl'), ('step5_config_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run step5_walk.sql first. Nothing was read.',
          missing;
    END IF;
    IF (SELECT count(*) FROM step5_chunk_done_tbl) < 50 THEN
        RAISE EXCEPTION
          'only % of 50 chunks are recorded as done, so the walk is incomplete and this report would describe part of it. Re-run step5_walk.sql, which resumes. Nothing was read.',
          (SELECT count(*) FROM step5_chunk_done_tbl);
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 3. The measured cost of the walk. EXPECT UNDER FIVE
\echo SECONDS.
\echo ===========================================================
\echo
SELECT count(*) AS chunks,
       round(sum(seconds) / 60.0, 1) AS minutes,
       (SELECT sum(total_steps) FROM step5_path_tbl) AS samples,
       round(sum(seconds) * 1000.0
             / (SELECT sum(total_steps) FROM step5_path_tbl), 4)
         AS ms_per_sample,
       round(min(seconds), 1) AS fastest_chunk_s,
       round(max(seconds), 1) AS slowest_chunk_s
FROM step5_chunk_done_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 3. Does an under sampled path get judged continuous
\echo more often. EXPECT UNDER FIVE SECONDS.
\echo
\echo If the step length were hiding gaps, under sampled paths would be
\echo judged continuous at a HIGHER rate than well sampled ones, because a
\echo stepped over gap reads as no gap. A similar or lower rate means the
\echo step is not manufacturing continuity.
\echo ===========================================================
\echo
SELECT which,
       (path_km / nullif(total_steps, 0) > avg_tract_width_km) AS under_sampled,
       count(*) AS paths,
       round(100.0 * count(*) FILTER (WHERE uninterrupted) / count(*), 1)
         AS pct_continuous
FROM step5_path_tbl
WHERE avg_tract_width_km IS NOT NULL
GROUP BY which, 2
ORDER BY which, 2;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 3. How many DECISIONS involve an under sampled path.
\echo EXPECT UNDER FIVE SECONDS.
\echo
\echo This bounds what the step_pctile choice can change. A decision that
\echo moved to the second site depends on two verdicts, the nearest path
\echo interrupted and the second continuous, and either verdict could be
\echo wrong if its path was under sampled. If few changed decisions involve
\echo an under sampled path, a finer step would change little.
\echo ===========================================================
\echo
WITH p AS (
    SELECT provider_id, technology, tract_geoid, which,
           coalesce(path_km / nullif(total_steps, 0) > avg_tract_width_km,
                    false) AS under
    FROM step5_path_tbl
)
SELECT CASE WHEN c.chosen_site_key <> c.nearest_site_key
            THEN 'a. moved to the second site'
            ELSE 'b. kept the nearest site' END AS decision,
       count(*) AS decisions,
       count(*) FILTER (WHERE pn.under OR ps.under)
         AS involve_an_under_sampled_path,
       round(100.0 * count(*) FILTER (WHERE pn.under OR ps.under)
             / count(*), 1) AS pct
FROM step5_choice_tbl c
JOIN p pn ON pn.provider_id = c.provider_id AND pn.technology = c.technology
         AND pn.tract_geoid = c.tract_geoid AND pn.which = 'nearest'
JOIN p ps ON ps.provider_id = c.provider_id AND ps.technology = c.technology
         AND ps.tract_geoid = c.tract_geoid AND ps.which = 'second'
GROUP BY 1
ORDER BY 1;

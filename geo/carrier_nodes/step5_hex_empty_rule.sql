-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT: EMPTY HEXAGON AS PASSABLE AGAINST EMPTY AS A GAP.
--
-- READ ONLY. It writes no permanent table, only temporary ones that vanish
-- when psql exits. It does not walk again: it recomputes both readings from
-- the cell counts stored in step5_hex_path_tbl, which are the same under
-- both rules, so it gives the same answer before and after the walk is
-- rebuilt with the 2026-11-03 rule.
--
-- THE TWO READINGS, both on the straight line, interior cells, endpoints
-- excluded:
--   empty passes   the rule before 2026-11-03. Uninterrupted when no gap
--                  cell and at least one served cell, or no interior at all.
--   empty is gap   boris 2026-11-03, the rule the walk now applies.
--                  Uninterrupted when EVERY interior cell is served, or no
--                  interior at all.
-- The second can only take continuity away, never add it, and the check
-- below proves that on the stored rows.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    n_paths  bigint;
    n_cands  bigint;
    n_old    bigint;
    n_new    bigint;
    n_bad    bigint;
BEGIN
    IF to_regclass('step5_hex_path_tbl') IS NULL
       OR to_regclass('step5_choice_tbl') IS NULL THEN
        RAISE EXCEPTION 'step5_hex_path_tbl or step5_choice_tbl is missing. Run step5_hex_walk.py first. Nothing was read.';
    END IF;

    SELECT count(*) INTO n_paths FROM step5_hex_path_tbl;
    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;
    IF n_paths <> 2 * n_cands THEN
        RAISE EXCEPTION
          'step5_hex_path_tbl holds % paths but % candidates need %. The walk is incomplete. Nothing was compared.',
          n_paths, n_cands, 2 * n_cands;
    END IF;

    SELECT count(*) INTO n_bad
    FROM step5_hex_path_tbl
    WHERE served_cells + gap_cells + unknown_cells <> interior_cells;
    IF n_bad > 0 THEN
        RAISE EXCEPTION
          '% stored paths have cell counts that do not add up to their interior. Nothing was compared.',
          n_bad;
    END IF;

    -- The stored verdicts must follow one of the two formulas on EVERY row,
    -- or the formulas in this file are not the rules the walk applied.
    SELECT count(*) FILTER (WHERE uninterrupted IS DISTINCT FROM
               (path_ok AND (interior_cells = 0
                             OR (gap_cells = 0 AND served_cells > 0)))),
           count(*) FILTER (WHERE uninterrupted IS DISTINCT FROM
               (path_ok AND (interior_cells = 0
                             OR served_cells = interior_cells)))
      INTO n_old, n_new
    FROM step5_hex_path_tbl;
    IF n_new = 0 THEN
        RAISE NOTICE 'precheck passed: % paths, stored verdicts follow the empty is gap rule of 2026-11-03', n_paths;
    ELSIF n_old = 0 THEN
        RAISE NOTICE 'precheck passed: % paths, stored verdicts follow the empty passes rule from before 2026-11-03', n_paths;
    ELSE
        RAISE EXCEPTION
          'the stored verdicts follow neither formula in this file: % rows disagree with empty passes and % with empty is gap. Nothing was compared.',
          n_old, n_new;
    END IF;
END
$precheck$;

CREATE TEMP TABLE empty_rule_path AS
SELECT provider_id, technology, tract_geoid, which,
       interior_cells, served_cells, gap_cells, unknown_cells,
       path_ok AND (interior_cells = 0 OR (gap_cells = 0 AND served_cells > 0))
         AS empty_passes,
       path_ok AND (interior_cells = 0 OR served_cells = interior_cells)
         AS empty_is_gap
FROM step5_hex_path_tbl;

DO $check$
DECLARE n_gain bigint;
BEGIN
    SELECT count(*) INTO n_gain FROM empty_rule_path
    WHERE empty_is_gap AND NOT empty_passes;
    IF n_gain > 0 THEN
        RAISE EXCEPTION
          '% paths are continuous only when empty is a gap, which should be impossible. Nothing was compared.',
          n_gain;
    END IF;
    RAISE NOTICE 'empty is gap only removes continuity, checked on every path';
END
$check$;

CREATE TEMP TABLE empty_rule_choice AS
SELECT c.provider_id, c.technology, c.tract_geoid,
       c.site_key AS nearest_site_key, c.nearest_km,
       c.second_site_key, c.second_km,
       CASE WHEN ps.empty_passes AND NOT pn.empty_passes
            THEN c.second_site_key ELSE c.site_key END AS empty_passes_site,
       CASE WHEN ps.empty_is_gap AND NOT pn.empty_is_gap
            THEN c.second_site_key ELSE c.site_key END AS empty_is_gap_site,
       CASE WHEN ps.empty_is_gap AND NOT pn.empty_is_gap
            THEN 'second, its path is continuous and the nearest path is not'
            WHEN pn.empty_is_gap
            THEN 'nearest, its own path is continuous'
            ELSE 'nearest, neither path is continuous'
       END AS empty_is_gap_reason
FROM step5_candidate_tbl c
JOIN empty_rule_path pn
  ON pn.provider_id = c.provider_id AND pn.technology = c.technology
 AND pn.tract_geoid = c.tract_geoid AND pn.which = 'nearest'
JOIN empty_rule_path ps
  ON ps.provider_id = c.provider_id AND ps.technology = c.technology
 AND ps.tract_geoid = c.tract_geoid AND ps.which = 'second';

\echo
\echo ===========================================================
\echo PATHS. Continuous under each reading.
\echo
\echo lost_continuity is the paths that are continuous when an empty
\echo hexagon passes and interrupted when it is a gap.
\echo ===========================================================
\echo
SELECT which,
       count(*) AS paths,
       count(*) FILTER (WHERE empty_passes) AS continuous_empty_passes,
       count(*) FILTER (WHERE empty_is_gap) AS continuous_empty_is_gap,
       count(*) FILTER (WHERE empty_passes AND NOT empty_is_gap) AS lost_continuity
FROM empty_rule_path
GROUP BY which ORDER BY which;

\echo
\echo How many empty hexagons it took to stop each of those paths.
\echo
SELECT which,
       count(*) AS lost_paths,
       min(unknown_cells) AS min_empty,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY unknown_cells) AS median_empty,
       percentile_disc(0.9) WITHIN GROUP (ORDER BY unknown_cells) AS p90_empty,
       max(unknown_cells) AS max_empty,
       count(*) FILTER (WHERE unknown_cells = 1) AS stopped_by_one,
       count(*) FILTER (WHERE unknown_cells <= 3) AS stopped_by_three_or_fewer,
       round(avg(100.0 * unknown_cells / interior_cells), 1)
         AS avg_pct_of_interior_empty
FROM empty_rule_path
WHERE empty_passes AND NOT empty_is_gap
GROUP BY which ORDER BY which;

\echo
\echo ===========================================================
\echo DECISIONS when an empty hexagon is a gap.
\echo ===========================================================
\echo
SELECT empty_is_gap_reason AS reason, count(*) AS pairs,
       round(avg(CASE WHEN empty_is_gap_site = second_site_key
                      THEN second_km - nearest_km ELSE 0 END)::numeric, 2)
         AS avg_extra_km
FROM empty_rule_choice
GROUP BY empty_is_gap_reason ORDER BY pairs DESC;

\echo
\echo Empty passes against empty is gap, decision by decision. The diagonal
\echo is agreement.
\echo
SELECT CASE WHEN empty_passes_site = nearest_site_key
            THEN 'empty passes kept nearest'
            ELSE 'empty passes moved to second' END AS empty_passes,
       count(*) FILTER (WHERE empty_is_gap_site = nearest_site_key)
         AS empty_is_gap_kept_nearest,
       count(*) FILTER (WHERE empty_is_gap_site <> nearest_site_key)
         AS empty_is_gap_moved_to_second
FROM empty_rule_choice
GROUP BY 1 ORDER BY 1;

\echo
\echo The tract walk decision against empty is gap.
\echo
SELECT CASE WHEN t.chosen_site_key = t.nearest_site_key
            THEN 'tract kept nearest' ELSE 'tract moved to second' END
         AS tract_walk,
       count(*) FILTER (WHERE e.empty_is_gap_site = e.nearest_site_key)
         AS empty_is_gap_kept_nearest,
       count(*) FILTER (WHERE e.empty_is_gap_site <> e.nearest_site_key)
         AS empty_is_gap_moved_to_second
FROM step5_choice_tbl t
JOIN empty_rule_choice e
  ON e.provider_id = t.provider_id AND e.technology = t.technology
 AND e.tract_geoid = t.tract_geoid
GROUP BY 1 ORDER BY 1;

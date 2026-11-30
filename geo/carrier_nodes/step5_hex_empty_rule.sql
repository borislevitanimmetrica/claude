-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT: WHAT CHANGES IF AN EMPTY HEXAGON IS A GAP.
--
-- READ ONLY. It writes no permanent table, only temporary ones that vanish
-- when psql exits. It does not walk again: it recomputes continuity from the
-- cell counts already stored in step5_hex_path_tbl, which takes seconds.
--
-- THE QUESTION. boris ruled that a gap is one hexagon that has no locations
-- served by the carrier. The walk already counts a hexagon as served when the
-- carrier serves at least one location in it, so unserved locations without
-- an access agreement, in a hexagon where the carrier serves anyone, do not
-- make a gap. The one place the walk differs from the ruling as worded is a
-- hexagon with NO BDC locations at all, water or empty land. The ruling as
-- worded makes it a gap. The walk calls it unknown and lets the path through.
--
-- THE TWO READINGS, both on the interior cells with the endpoints excluded:
--   as walked   uninterrupted when no gap cell and at least one served cell,
--               or when there is no interior cell at all
--   as worded   uninterrupted when EVERY interior cell is served, or when
--               there is no interior cell at all
-- The worded reading can only take continuity away, never add it, and the
-- precheck below proves that on the stored rows.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    n_paths bigint;
    n_cands bigint;
    n_bad   bigint;
BEGIN
    IF to_regclass('step5_hex_path_tbl') IS NULL
       OR to_regclass('step5_hex_choice_tbl') IS NULL
       OR to_regclass('step5_choice_tbl') IS NULL THEN
        RAISE EXCEPTION 'step5_hex_path_tbl, step5_hex_choice_tbl or step5_choice_tbl is missing. Run step5_hex_walk.py first. Nothing was read.';
    END IF;

    SELECT count(*) INTO n_paths FROM step5_hex_path_tbl;
    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;
    IF n_paths <> 2 * n_cands THEN
        RAISE EXCEPTION
          'step5_hex_path_tbl holds % paths but % candidates need %. The walk is incomplete. Nothing was compared.',
          n_paths, n_cands, 2 * n_cands;
    END IF;

    -- The as walked formula below must reproduce the stored verdict exactly,
    -- or this file is comparing against a rule the walk did not apply.
    SELECT count(*) INTO n_bad
    FROM step5_hex_path_tbl
    WHERE uninterrupted IS DISTINCT FROM
          (path_ok AND (interior_cells = 0
                        OR (gap_cells = 0 AND served_cells > 0)));
    IF n_bad > 0 THEN
        RAISE EXCEPTION
          '% stored paths disagree with the as walked formula in this file, so the comparison would be wrong. Nothing was compared.',
          n_bad;
    END IF;

    SELECT count(*) INTO n_bad
    FROM step5_hex_path_tbl
    WHERE served_cells + gap_cells + unknown_cells <> interior_cells;
    IF n_bad > 0 THEN
        RAISE EXCEPTION
          '% stored paths have cell counts that do not add up to their interior. Nothing was compared.',
          n_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % paths, the stored verdicts match the as walked formula', n_paths;
END
$precheck$;

CREATE TEMP TABLE empty_rule_path AS
SELECT provider_id, technology, tract_geoid, which,
       interior_cells, served_cells, gap_cells, unknown_cells,
       uninterrupted AS as_walked,
       path_ok AND (interior_cells = 0 OR served_cells = interior_cells)
         AS as_worded
FROM step5_hex_path_tbl;

DO $check$
DECLARE n_gain bigint;
BEGIN
    SELECT count(*) INTO n_gain FROM empty_rule_path
    WHERE as_worded AND NOT as_walked;
    IF n_gain > 0 THEN
        RAISE EXCEPTION
          '% paths are continuous only under the worded reading, which should be impossible. Nothing was compared.',
          n_gain;
    END IF;
    RAISE NOTICE 'the worded reading only removes continuity, checked on every path';
END
$check$;

CREATE TEMP TABLE empty_rule_choice AS
SELECT c.provider_id, c.technology, c.tract_geoid,
       c.nearest_site_key, c.nearest_km, c.second_site_key, c.second_km,
       c.chosen_site_key AS as_walked_site,
       CASE WHEN ps.as_worded AND NOT pn.as_worded
            THEN c.second_site_key ELSE c.nearest_site_key END
         AS as_worded_site,
       CASE WHEN ps.as_worded AND NOT pn.as_worded
            THEN 'second, its path is continuous and the nearest path is not'
            WHEN pn.as_worded
            THEN 'nearest, its own path is continuous'
            ELSE 'nearest, neither path is continuous'
       END AS as_worded_reason
FROM step5_hex_choice_tbl c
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
\echo lost_continuity is the paths the walk let through that the worded
\echo reading stops, because they cross at least one hexagon with no
\echo locations and no other gap.
\echo ===========================================================
\echo
SELECT which,
       count(*) AS paths,
       count(*) FILTER (WHERE as_walked) AS continuous_as_walked,
       count(*) FILTER (WHERE as_worded) AS continuous_as_worded,
       count(*) FILTER (WHERE as_walked AND NOT as_worded) AS lost_continuity
FROM empty_rule_path
GROUP BY which ORDER BY which;

\echo
\echo How many empty hexagons it took to stop each of those paths. If most
\echo were stopped by one or two, the worded reading turns on single empty
\echo cells such as a park or a lake shore.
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
WHERE as_walked AND NOT as_worded
GROUP BY which ORDER BY which;

\echo
\echo ===========================================================
\echo DECISIONS. The choice under the worded reading.
\echo ===========================================================
\echo
SELECT as_worded_reason AS reason, count(*) AS pairs,
       round(avg(CASE WHEN as_worded_site = second_site_key
                      THEN second_km - nearest_km ELSE 0 END)::numeric, 2)
         AS avg_extra_km
FROM empty_rule_choice
GROUP BY as_worded_reason ORDER BY pairs DESC;

\echo
\echo The hexagon decision as walked against as worded. The diagonal is
\echo agreement.
\echo
SELECT CASE WHEN as_walked_site = nearest_site_key
            THEN 'as walked kept nearest' ELSE 'as walked moved to second' END
         AS as_walked,
       count(*) FILTER (WHERE as_worded_site = nearest_site_key)
         AS as_worded_kept_nearest,
       count(*) FILTER (WHERE as_worded_site <> nearest_site_key)
         AS as_worded_moved_to_second
FROM empty_rule_choice
GROUP BY 1 ORDER BY 1;

\echo
\echo The tract walk decision against the worded hexagon reading.
\echo
SELECT CASE WHEN t.chosen_site_key = t.nearest_site_key
            THEN 'tract kept nearest' ELSE 'tract moved to second' END
         AS tract_walk,
       count(*) FILTER (WHERE e.as_worded_site = e.nearest_site_key)
         AS as_worded_kept_nearest,
       count(*) FILTER (WHERE e.as_worded_site <> e.nearest_site_key)
         AS as_worded_moved_to_second
FROM step5_choice_tbl t
JOIN empty_rule_choice e
  ON e.provider_id = t.provider_id AND e.technology = t.technology
 AND e.tract_geoid = t.tract_geoid
GROUP BY 1 ORDER BY 1;

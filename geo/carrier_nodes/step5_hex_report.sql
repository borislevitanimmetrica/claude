-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT, THE CHOICE AND THE COMPARISON. Run by
-- step5_hex_walk.py after the walk, and safe to run again by hand: it reads
-- step5_hex_path_tbl and rebuilds only step5_hex_choice_tbl.
--
-- The choice rule is the tract walk's, unchanged: the second site is taken
-- only when its path is uninterrupted and the nearest path is not.
--
-- THIS DOES NOT REPLACE step5_site_tbl. The tract result stays the result
-- until boris rules on which unit to use. This file shows where the two
-- disagree so that the ruling can be made on numbers.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE n_paths bigint; n_cands bigint;
BEGIN
    SELECT count(*) INTO n_paths FROM step5_hex_path_tbl;
    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;
    IF n_paths <> 2 * n_cands THEN
        RAISE EXCEPTION
          'step5_hex_path_tbl holds % paths but there are % candidates, which need %. The walk is incomplete; rerun step5_hex_walk.py, which resumes.',
          n_paths, n_cands, 2 * n_cands;
    END IF;
END
$precheck$;

DROP TABLE IF EXISTS step5_hex_choice_tbl;
CREATE TABLE step5_hex_choice_tbl AS
SELECT c.provider_id, c.technology, c.tract_geoid, c.footprint_source,
       c.site_key AS nearest_site_key, c.nearest_km,
       c.second_site_key, c.second_km,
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
JOIN step5_hex_path_tbl pn
  ON pn.provider_id = c.provider_id AND pn.technology = c.technology
 AND pn.tract_geoid = c.tract_geoid AND pn.which = 'nearest'
JOIN step5_hex_path_tbl ps
  ON ps.provider_id = c.provider_id AND ps.technology = c.technology
 AND ps.tract_geoid = c.tract_geoid AND ps.which = 'second';

CREATE INDEX s5hc_key_ix
  ON step5_hex_choice_tbl (provider_id, technology, tract_geoid);
ANALYZE step5_hex_choice_tbl;

\echo
\echo ===========================================================
\echo THE HEXAGON WALK. What the cells were.
\echo ===========================================================
\echo
SELECT which,
       count(*) AS paths,
       sum(interior_cells) AS interior_cells,
       round(100.0 * sum(gap_cells) / nullif(sum(interior_cells), 0), 2)
         AS pct_gap_cells,
       round(100.0 * sum(unknown_cells) / nullif(sum(interior_cells), 0), 2)
         AS pct_unknown_cells,
       count(*) FILTER (WHERE uninterrupted) AS uninterrupted_paths,
       count(*) FILTER (WHERE interior_cells = 0) AS no_interior,
       count(*) FILTER (WHERE interior_cells > 0 AND served_cells = 0
                          AND gap_cells = 0) AS knew_nothing,
       count(*) FILTER (WHERE NOT path_ok) AS path_failed
FROM step5_hex_path_tbl
GROUP BY which ORDER BY which;

\echo
\echo The choice the hexagon walk makes.
\echo
SELECT reason, count(*) AS pairs,
       round(avg(chosen_km - nearest_km)::numeric, 2) AS avg_extra_km
FROM step5_hex_choice_tbl
GROUP BY reason ORDER BY pairs DESC;

\echo
\echo ===========================================================
\echo HEXAGON AGAINST TRACT, decision by decision, on the same candidates.
\echo
\echo The diagonal is agreement. The off diagonal cells are the decisions the
\echo choice of unit changes, and are what a ruling between them rests on.
\echo ===========================================================
\echo
SELECT CASE WHEN t.chosen_site_key = t.nearest_site_key
            THEN 'tract kept nearest' ELSE 'tract moved to second' END
         AS tract_walk,
       count(*) FILTER (WHERE h.chosen_site_key = h.nearest_site_key)
         AS hex_kept_nearest,
       count(*) FILTER (WHERE h.chosen_site_key <> h.nearest_site_key)
         AS hex_moved_to_second
FROM step5_choice_tbl t
JOIN step5_hex_choice_tbl h
  ON h.provider_id = t.provider_id AND h.technology = t.technology
 AND h.tract_geoid = t.tract_geoid
GROUP BY 1 ORDER BY 1;

\echo
\echo And the per path verdicts, which is finer than the decisions: how often
\echo the two units agree that a given path is continuous.
\echo
SELECT p.which,
       count(*) FILTER (WHERE p.uninterrupted AND h.uninterrupted) AS both_continuous,
       count(*) FILTER (WHERE NOT p.uninterrupted AND NOT h.uninterrupted) AS both_interrupted,
       count(*) FILTER (WHERE p.uninterrupted AND NOT h.uninterrupted) AS only_tract_continuous,
       count(*) FILTER (WHERE NOT p.uninterrupted AND h.uninterrupted) AS only_hex_continuous
FROM step5_path_tbl p
JOIN step5_hex_path_tbl h
  ON h.provider_id = p.provider_id AND h.technology = p.technology
 AND h.tract_geoid = p.tract_geoid AND h.which = p.which
GROUP BY p.which ORDER BY p.which;

\echo
\echo The time the walk took, measured.
\echo
SELECT count(*) AS chunks, sum(paths) AS paths, sum(cells) AS cells,
       round(sum(seconds) / 60.0, 1) AS minutes
FROM step5_hex_chunk_done_tbl;

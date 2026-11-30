-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT, OPTION B: THE CHOICE AND THE COMPARISON. Run by
-- step5_hex_reach.py, and safe to run again by hand: it reads
-- step5_hex_reach_tbl and rebuilds only step5_hex_reach_choice_tbl.
--
-- The choice rule is the same as the other two variants: the second site is
-- taken only when its path is continuous and the nearest path is not.
--
-- It compares three results on the same candidates:
--   tract    step5_choice_tbl, the tract walk, still the step 5 result
--   A        step5_hex_choice_tbl, the straight line on hexagons, with an
--            empty hexagon counted as a gap
--   B        this route test
-- It needs A to have been rebuilt under the 2026-11-03 rule, and stops if
-- it has not, so the comparison is never made against the old rule.
--
-- THE LAND AREA BANDS are my proxy for urban and rural, not a ruling. Census
-- tracts are drawn to hold roughly similar populations, so a small tract is
-- a dense one. The band edges, 1, 10 and 100 square miles, are my choice.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    n_cands  bigint;
    n_rows   bigint;
    n_bad    bigint;
    v_cand   text;
    v_cov    text;
    v_fp     text;
    v_rule   text := 'route through adjacent served cells, endpoints need not be served, same or adjacent endpoints are continuous, no detour limit';
BEGIN
    IF to_regclass('step5_hex_reach_tbl') IS NULL
       OR to_regclass('step5_hex_path_tbl') IS NULL
       OR to_regclass('step5_hex_choice_tbl') IS NULL
       OR to_regclass('step5_choice_tbl') IS NULL THEN
        RAISE EXCEPTION 'one of step5_hex_reach_tbl, step5_hex_path_tbl, step5_hex_choice_tbl, step5_choice_tbl is missing. Nothing was compared.';
    END IF;

    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;
    SELECT count(*) INTO n_rows FROM step5_hex_reach_tbl;
    IF n_rows <> 2 * n_cands THEN
        RAISE EXCEPTION
          'step5_hex_reach_tbl holds % paths but % candidates need %. Run step5_hex_reach.py. Nothing was compared.',
          n_rows, n_cands, 2 * n_cands;
    END IF;

    SELECT count(*) INTO n_bad
    FROM step5_candidate_tbl c
    CROSS JOIN (VALUES ('nearest'), ('second')) AS w(which)
    LEFT JOIN step5_hex_reach_tbl r
      ON r.provider_id = c.provider_id AND r.technology = c.technology
     AND r.tract_geoid = c.tract_geoid AND r.which = w.which
    WHERE r.tract_geoid IS NULL;
    IF n_bad > 0 THEN
        RAISE EXCEPTION
          '% candidate paths have no route test row. Run step5_hex_reach.py --rebuild. Nothing was compared.',
          n_bad;
    END IF;

    SELECT md5(coalesce(string_agg(provider_id || ':' || technology || ':'
                                   || tract_geoid || ':' || site_key || ':'
                                   || second_site_key, ','
                                   ORDER BY provider_id, technology,
                                   tract_geoid), ''))
      INTO v_cand FROM step5_candidate_tbl;
    SELECT md5(coalesce((SELECT fingerprint FROM h3_coverage_meta_tbl
                         ORDER BY created_at DESC LIMIT 1), '') || ':'
               || (SELECT count(*) FROM h3_coverage_done_tbl))
      INTO v_cov;
    v_fp := 'r1:' || v_cand || ':' || v_cov || ':' || md5(v_rule);
    IF (SELECT fingerprint FROM step5_hex_reach_meta_tbl
        ORDER BY created_at DESC LIMIT 1) IS DISTINCT FROM v_fp THEN
        RAISE EXCEPTION 'the route test was computed on different inputs than the current ones. Run step5_hex_reach.py, which says which changed. Nothing was compared.';
    END IF;

    SELECT count(*) INTO n_bad FROM step5_hex_path_tbl;
    IF n_bad <> 2 * n_cands THEN
        RAISE EXCEPTION 'the straight line walk A is incomplete, % of % paths. Run step5_hex_walk.py. The route test is saved. Nothing was compared.',
          n_bad, 2 * n_cands;
    END IF;
    SELECT count(*) INTO n_bad FROM step5_hex_path_tbl
    WHERE uninterrupted IS DISTINCT FROM
          (path_ok AND (interior_cells = 0 OR served_cells = interior_cells));
    IF n_bad > 0 THEN
        RAISE EXCEPTION 'the straight line walk A still holds % verdicts from the rule before 2026-11-03. Run python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_walk.py --rebuild first. The route test is saved. Nothing was compared.',
          n_bad;
    END IF;

    -- A straight line of served cells is itself a served route, so a path
    -- that A calls continuous must be reachable under B. A row breaking that
    -- is a bug in one of the two, and the comparison would be meaningless.
    SELECT count(*) INTO n_bad
    FROM step5_hex_path_tbl a
    JOIN step5_hex_reach_tbl r
      ON r.provider_id = a.provider_id AND r.technology = a.technology
     AND r.tract_geoid = a.tract_geoid AND r.which = a.which
    WHERE a.uninterrupted AND NOT r.reachable;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% paths are continuous on the straight line but have no served route, which is impossible. This is a bug; report this line. Nothing was compared.',
          n_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % paths, inputs match, A is on the 2026-11-03 rule, every straight line continuous path is reachable', n_rows;
END
$precheck$;

DROP TABLE IF EXISTS step5_hex_reach_choice_tbl;
CREATE TABLE step5_hex_reach_choice_tbl AS
SELECT c.provider_id, c.technology, c.tract_geoid, c.footprint_source,
       c.site_key AS nearest_site_key, c.nearest_km,
       c.second_site_key, c.second_km,
       rn.reachable AS nearest_reachable,
       rs.reachable AS second_reachable,
       CASE WHEN rs.reachable AND NOT rn.reachable
            THEN c.second_site_key ELSE c.site_key END AS chosen_site_key,
       CASE WHEN rs.reachable AND NOT rn.reachable
            THEN c.second_km ELSE c.nearest_km END AS chosen_km,
       CASE WHEN rs.reachable AND NOT rn.reachable
            THEN 'second, it has a served route and the nearest has none'
            WHEN rn.reachable
            THEN 'nearest, it has a served route'
            ELSE 'nearest, neither has a served route'
       END AS reason
FROM step5_candidate_tbl c
JOIN step5_hex_reach_tbl rn
  ON rn.provider_id = c.provider_id AND rn.technology = c.technology
 AND rn.tract_geoid = c.tract_geoid AND rn.which = 'nearest'
JOIN step5_hex_reach_tbl rs
  ON rs.provider_id = c.provider_id AND rs.technology = c.technology
 AND rs.tract_geoid = c.tract_geoid AND rs.which = 'second';

CREATE INDEX s5hrc_key_ix
  ON step5_hex_reach_choice_tbl (provider_id, technology, tract_geoid);
ANALYZE step5_hex_reach_choice_tbl;

\echo
\echo ===========================================================
\echo OPTION B, THE ROUTE TEST. Paths.
\echo
\echo adjacent means the site and tract cells are the same or neighbours.
\echo served_route means a chain of served cells joins them. straight_line
\echo is option A. only_by_detour is the paths B finds continuous and A does
\echo not, which is what the route test adds.
\echo ===========================================================
\echo
SELECT r.which,
       count(*) AS paths,
       count(*) FILTER (WHERE r.how = 'adjacent') AS adjacent,
       count(*) FILTER (WHERE r.how = 'served route') AS served_route,
       count(*) FILTER (WHERE r.how = 'no route') AS no_route,
       count(*) FILTER (WHERE a.uninterrupted) AS straight_line,
       count(*) FILTER (WHERE r.reachable AND NOT a.uninterrupted) AS only_by_detour
FROM step5_hex_reach_tbl r
JOIN step5_hex_path_tbl a
  ON a.provider_id = r.provider_id AND a.technology = r.technology
 AND a.tract_geoid = r.tract_geoid AND a.which = r.which
GROUP BY r.which ORDER BY r.which;

\echo
\echo The size of the served area each route ran through, in resolution 8
\echo cells of about 0.74 square km. A small number is a route inside an
\echo isolated pocket of coverage; a large one is a route through a whole
\echo network.
\echo
SELECT which,
       count(*) AS routed_paths,
       min(component_cells) AS min_cells,
       percentile_disc(0.1) WITHIN GROUP (ORDER BY component_cells) AS p10_cells,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY component_cells) AS median_cells,
       percentile_disc(0.9) WITHIN GROUP (ORDER BY component_cells) AS p90_cells,
       max(component_cells) AS max_cells
FROM step5_hex_reach_tbl
WHERE how = 'served route'
GROUP BY which ORDER BY which;

\echo
\echo ===========================================================
\echo DECISIONS under the route test.
\echo ===========================================================
\echo
SELECT reason, count(*) AS pairs,
       round(avg(chosen_km - nearest_km)::numeric, 2) AS avg_extra_km
FROM step5_hex_reach_choice_tbl
GROUP BY reason ORDER BY pairs DESC;

\echo
\echo Option A, the straight line, against option B, the route test. The
\echo diagonal is agreement.
\echo
SELECT CASE WHEN a.chosen_site_key = a.nearest_site_key
            THEN 'A kept nearest' ELSE 'A moved to second' END AS option_a,
       count(*) FILTER (WHERE b.chosen_site_key = b.nearest_site_key)
         AS b_kept_nearest,
       count(*) FILTER (WHERE b.chosen_site_key <> b.nearest_site_key)
         AS b_moved_to_second
FROM step5_hex_choice_tbl a
JOIN step5_hex_reach_choice_tbl b
  ON b.provider_id = a.provider_id AND b.technology = a.technology
 AND b.tract_geoid = a.tract_geoid
GROUP BY 1 ORDER BY 1;

\echo
\echo The tract walk against option B.
\echo
SELECT CASE WHEN t.chosen_site_key = t.nearest_site_key
            THEN 'tract kept nearest' ELSE 'tract moved to second' END
         AS tract_walk,
       count(*) FILTER (WHERE b.chosen_site_key = b.nearest_site_key)
         AS b_kept_nearest,
       count(*) FILTER (WHERE b.chosen_site_key <> b.nearest_site_key)
         AS b_moved_to_second
FROM step5_choice_tbl t
JOIN step5_hex_reach_choice_tbl b
  ON b.provider_id = t.provider_id AND b.technology = t.technology
 AND b.tract_geoid = t.tract_geoid
GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo URBAN AND RURAL, by tract land area, all three results.
\echo
\echo nearest_continuous is the share of tracts whose nearest path is
\echo continuous. moved is the share sent to the second site.
\echo ===========================================================
\echo
SELECT CASE WHEN ct.aland_sqmi IS NULL THEN 'no land area'
            WHEN ct.aland_sqmi < 1 THEN 'under 1 sq mi'
            WHEN ct.aland_sqmi < 10 THEN '1 to 10 sq mi'
            WHEN ct.aland_sqmi < 100 THEN '10 to 100 sq mi'
            ELSE '100 sq mi or more' END AS land_area,
       count(*) AS pairs,
       round(100.0 * count(*) FILTER (WHERE a.nearest_uninterrupted) / count(*), 1)
         AS pct_nearest_continuous_a,
       round(100.0 * count(*) FILTER (WHERE b.nearest_reachable) / count(*), 1)
         AS pct_nearest_continuous_b,
       round(100.0 * count(*) FILTER (WHERE t.chosen_site_key <> t.nearest_site_key) / count(*), 1)
         AS pct_moved_tract,
       round(100.0 * count(*) FILTER (WHERE a.chosen_site_key <> a.nearest_site_key) / count(*), 1)
         AS pct_moved_a,
       round(100.0 * count(*) FILTER (WHERE b.chosen_site_key <> b.nearest_site_key) / count(*), 1)
         AS pct_moved_b
FROM step5_hex_reach_choice_tbl b
JOIN step5_hex_choice_tbl a
  ON a.provider_id = b.provider_id AND a.technology = b.technology
 AND a.tract_geoid = b.tract_geoid
JOIN step5_choice_tbl t
  ON t.provider_id = b.provider_id AND t.technology = b.technology
 AND t.tract_geoid = b.tract_geoid
JOIN census_tract_tbl ct ON ct.tract_geoid = b.tract_geoid
GROUP BY 1 ORDER BY min(coalesce(ct.aland_sqmi, -1));

\echo
\echo The time the route test took, measured.
\echo
SELECT round(seconds / 60.0, 1) AS minutes, created_at
FROM step5_hex_reach_meta_tbl;

-- ---------------------------------------------------------------------------
-- REPORT for step5_hex_area_noncand.py. READ ONLY. What the option C any
-- node choice would do to the placed pairs that were never step 5
-- candidates. Nothing here changes step5_site_tbl.
--
-- The land area bands are my proxy for urban and rural, as in the other
-- step 5 reports.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    n_expect bigint;
    n_bad    bigint;
BEGIN
    IF to_regclass('step5_hex_area_noncand_tbl') IS NULL THEN
        RAISE EXCEPTION 'step5_hex_area_noncand_tbl is missing. Run step5_hex_area_noncand.py. Nothing was reported.';
    END IF;

    SELECT count(*) INTO n_expect
    FROM step4_osm_tbl s
    WHERE s.site_key IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM step5_candidate_tbl c
                      WHERE c.provider_id = s.provider_id
                        AND c.technology = s.technology
                        AND c.tract_geoid = s.tract_geoid);
    SELECT count(*) INTO n_bad
    FROM step5_hex_area_noncand_tbl n
    JOIN step4_osm_tbl s
      ON s.provider_id = n.provider_id AND s.technology = n.technology
     AND s.tract_geoid = n.tract_geoid AND s.site_key = n.nearest_site_key
    WHERE NOT EXISTS (SELECT 1 FROM step5_candidate_tbl c
                      WHERE c.provider_id = n.provider_id
                        AND c.technology = n.technology
                        AND c.tract_geoid = n.tract_geoid);
    IF n_bad <> n_expect OR (SELECT count(*) FROM step5_hex_area_noncand_tbl) <> n_expect THEN
        RAISE EXCEPTION 'step5_hex_area_noncand_tbl does not match the current step 4 pairs and candidates: % expected, % matching. Rerun step5_hex_area_noncand.py. Nothing was reported.',
          n_expect, n_bad;
    END IF;

    -- The any node choice draws from the nodes step 4 could have chosen, so
    -- it can never be closer than the step 4 nearest, of another source, or
    -- beyond the range; and a pair whose nearest node is connected must keep
    -- a node at that distance.
    SELECT count(*) INTO n_bad
    FROM step5_hex_area_noncand_tbl n
    JOIN step4_osm_tbl s
      ON s.provider_id = n.provider_id AND s.technology = n.technology
     AND s.tract_geoid = n.tract_geoid
    JOIN provider_tech_site_osm_tbl sa ON sa.site_key = n.any_node_site_key
    WHERE n.any_node_km < n.nearest_km - 0.5
       OR n.any_node_km > 160.9344 + 0.5
       OR sa.source IS DISTINCT FROM s.site_source
       OR (n.nearest_connected AND n.any_node_km > n.nearest_km + 0.5);
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs have an any node choice that step 4 makes impossible. This is a bug; report this line. Nothing was reported.', n_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % placed pairs that are not candidates', n_expect;
END
$precheck$;

CREATE TEMP TABLE noncand_tmp AS
SELECT n.*, s.second_site_key, s.second_km, ct.aland_sqmi,
       CASE WHEN s.second_site_key IS NULL THEN 'a. no second site in range'
            WHEN s.second_km - s.nearest_km <= cfg.min_separation_km
            THEN 'b. second site within the minimum separation'
            WHEN s.second_km >= s.nearest_km * cfg.distance_multiple
            THEN 'c. second site at twice the distance or more'
            ELSE 'd. none of these, which should not happen' END AS why_not_candidate,
       n.any_node_site_key <> n.nearest_site_key AS would_move
FROM step5_hex_area_noncand_tbl n
JOIN step4_osm_tbl s
  ON s.provider_id = n.provider_id AND s.technology = n.technology
 AND s.tract_geoid = n.tract_geoid
JOIN census_tract_tbl ct ON ct.tract_geoid = n.tract_geoid
CROSS JOIN (SELECT distance_multiple, min_separation_km FROM step5_config_tbl
            ORDER BY config_id DESC LIMIT 1) cfg;

\echo
\echo ===========================================================
\echo THE PAIRS STEP 5 NEVER EXAMINED, under the any node choice.
\echo
\echo would_move is the pairs whose nearest node the tract does not connect
\echo to, and that connect to another node step 4 could have chosen. They
\echo keep their step 4 nearest node in step5_site_tbl until boris rules.
\echo ===========================================================
\echo
SELECT why_not_candidate,
       count(*) AS pairs,
       count(*) FILTER (WHERE nearest_connected) AS nearest_connected,
       count(*) FILTER (WHERE would_move) AS would_move,
       count(*) FILTER (WHERE basis = 'nearest node, none connected') AS connects_to_none,
       round(avg(any_node_km - nearest_km) FILTER (WHERE would_move)::numeric, 1)
         AS avg_extra_km_if_moved
FROM noncand_tmp
GROUP BY why_not_candidate ORDER BY why_not_candidate;

\echo
\echo How far the moves would go, as a multiple of the nearest distance.
\echo Step 5 examines a second site only under 2.0 times; the any node choice
\echo for the candidates already went to 6.61 times.
\echo
SELECT count(*) AS would_move,
       round(min(any_node_km / nullif(nearest_km, 0))::numeric, 2) AS min_multiple,
       round((percentile_disc(0.5) WITHIN GROUP
              (ORDER BY any_node_km / nullif(nearest_km, 0)))::numeric, 2) AS median_multiple,
       round((percentile_disc(0.9) WITHIN GROUP
              (ORDER BY any_node_km / nullif(nearest_km, 0)))::numeric, 2) AS p90_multiple,
       round(max(any_node_km / nullif(nearest_km, 0))::numeric, 2) AS max_multiple,
       count(*) FILTER (WHERE any_node_km < nearest_km * 2.0) AS under_twice,
       round((percentile_disc(0.5) WITHIN GROUP
              (ORDER BY any_node_km - nearest_km))::numeric, 1) AS median_extra_km
FROM noncand_tmp
WHERE would_move;

\echo
\echo By tract land area.
\echo
SELECT CASE WHEN aland_sqmi IS NULL THEN 'no land area'
            WHEN aland_sqmi < 1 THEN 'under 1 sq mi'
            WHEN aland_sqmi < 10 THEN '1 to 10 sq mi'
            WHEN aland_sqmi < 100 THEN '10 to 100 sq mi'
            ELSE '100 sq mi or more' END AS land_area,
       count(*) AS pairs,
       round(100.0 * count(*) FILTER (WHERE nearest_connected) / count(*), 1)
         AS pct_nearest_connected,
       round(100.0 * count(*) FILTER (WHERE would_move) / count(*), 1)
         AS pct_would_move,
       round(100.0 * count(*) FILTER (WHERE basis = 'nearest node, none connected')
             / count(*), 1) AS pct_connects_to_none
FROM noncand_tmp
GROUP BY 1 ORDER BY min(coalesce(aland_sqmi, -1));

\echo
\echo For comparison, the same three shares for the step 5 candidates.
\echo
SELECT count(*) AS candidates,
       round(100.0 * count(*) FILTER (WHERE nearest_reachable) / count(*), 1)
         AS pct_nearest_connected,
       round(100.0 * count(*) FILTER (WHERE any_node_site_key <> nearest_site_key)
             / count(*), 1) AS pct_moved,
       round(100.0 * count(*) FILTER (WHERE any_node_basis = 'nearest node, none connected')
             / count(*), 1) AS pct_connects_to_none
FROM step5_hex_area_choice_tbl;

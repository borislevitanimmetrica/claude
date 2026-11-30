-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT, OPTION C: THE CHOICE AND THE COMPARISON. Run by
-- step5_hex_area.py, and safe to run again by hand: it reads the area test
-- and rebuilds only step5_hex_area_choice_tbl.
--
-- Compared on the same candidates:
--   tract   step5_choice_tbl, the tract walk, still the step 5 result
--   A       step5_hex_choice_tbl, the straight line on hexagons
--   B       step5_hex_reach_choice_tbl, the route from the tract centroid
--   C       this file, the route from any served hexagon of the tract,
--           with the two candidate choice, and the any node choice beside it
--
-- THE LAND AREA BANDS are my proxy for urban and rural, as in the B report.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    n_cands bigint;
    n_bad   bigint;
    v_cand  text;
    v_cov   text;
    v_site  text;
    v_rule  text := 'any served tract hexagon connects, site touches by own cell or neighbour, two candidate and any node choices, any node from the step 4 source within 160.9344 km, obstacle bands 1 2 3 5 10';
BEGIN
    IF to_regclass('step5_hex_area_tbl') IS NULL
       OR to_regclass('step5_hex_area_all_tbl') IS NULL
       OR to_regclass('step5_hex_reach_choice_tbl') IS NULL
       OR to_regclass('step5_hex_reach_tbl') IS NULL
       OR to_regclass('step5_hex_choice_tbl') IS NULL
       OR to_regclass('step5_choice_tbl') IS NULL THEN
        RAISE EXCEPTION 'one of step5_hex_area_tbl, step5_hex_area_all_tbl, step5_hex_reach_tbl, step5_hex_reach_choice_tbl, step5_hex_choice_tbl, step5_choice_tbl is missing. Nothing was compared.';
    END IF;

    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;
    SELECT count(*) INTO n_bad FROM step5_hex_area_tbl;
    IF n_bad <> 2 * n_cands THEN
        RAISE EXCEPTION 'step5_hex_area_tbl holds % paths but % candidates need %. Run step5_hex_area.py. Nothing was compared.',
          n_bad, n_cands, 2 * n_cands;
    END IF;
    SELECT count(*) INTO n_bad FROM step5_hex_area_all_tbl;
    IF n_bad <> n_cands THEN
        RAISE EXCEPTION 'step5_hex_area_all_tbl holds % rows for % candidates. Run step5_hex_area.py. Nothing was compared.',
          n_bad, n_cands;
    END IF;

    SELECT count(*) INTO n_bad
    FROM step5_candidate_tbl c
    CROSS JOIN (VALUES ('nearest'), ('second')) AS w(which)
    WHERE NOT EXISTS (SELECT 1 FROM step5_hex_area_tbl a
                      WHERE a.provider_id = c.provider_id
                        AND a.technology = c.technology
                        AND a.tract_geoid = c.tract_geoid
                        AND a.which = w.which)
       OR NOT EXISTS (SELECT 1 FROM step5_hex_area_all_tbl a
                      WHERE a.provider_id = c.provider_id
                        AND a.technology = c.technology
                        AND a.tract_geoid = c.tract_geoid);
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% candidate paths have no area test row. Run step5_hex_area.py --rebuild. Nothing was compared.', n_bad;
    END IF;

    SELECT md5(coalesce(string_agg(provider_id || ':' || technology || ':'
                                   || tract_geoid || ':' || site_key || ':'
                                   || second_site_key, ','
                                   ORDER BY provider_id, technology,
                                   tract_geoid), ''))
      INTO v_cand FROM step5_candidate_tbl;
    SELECT md5(coalesce((SELECT fingerprint FROM h3_tract_meta_tbl
                         ORDER BY created_at DESC LIMIT 1), '') || ':'
               || (SELECT count(*) FROM h3_tract_done_tbl))
      INTO v_cov;
    SELECT md5(coalesce(string_agg(site_key || ':' || provider_id || ':'
                                   || technology || ':' || lat || ':' || lon
                                   || ':' || coalesce(source, ''),
                                   ',' ORDER BY site_key, provider_id,
                                   technology), ''))
      INTO v_site
    FROM provider_tech_site_osm_tbl
    WHERE (provider_id, technology) IN
          (SELECT provider_id, technology FROM step5_candidate_tbl);
    IF (SELECT fingerprint FROM step5_hex_area_meta_tbl
        ORDER BY created_at DESC LIMIT 1) IS DISTINCT FROM
       'c1:' || v_cand || ':' || v_cov || ':' || v_site || ':' || md5(v_rule) THEN
        RAISE EXCEPTION 'the area test was computed on different inputs than the current ones. Run step5_hex_area.py, which says which changed. Nothing was compared.';
    END IF;

    SELECT count(*) INTO n_bad FROM step5_hex_reach_tbl;
    IF n_bad <> 2 * n_cands THEN
        RAISE EXCEPTION 'option B, step5_hex_reach_tbl, is incomplete. Run step5_hex_reach.py. The area test is saved. Nothing was compared.';
    END IF;

    -- A served route found from the centroid means the centroid cell or a
    -- neighbour is in a piece the site touches. That alone does not imply a
    -- tract hexagon is in it, so no implication between B and C is
    -- asserted. What must hold: when the nearest node is connected, the any
    -- node choice is a connected node no further than the nearest one.
    SELECT count(*) INTO n_bad
    FROM step5_hex_area_all_tbl a
    JOIN step5_candidate_tbl c
      ON c.provider_id = a.provider_id AND c.technology = a.technology
     AND c.tract_geoid = a.tract_geoid
    JOIN step5_hex_area_tbl n
      ON n.provider_id = a.provider_id AND n.technology = a.technology
     AND n.tract_geoid = a.tract_geoid AND n.which = 'nearest'
    WHERE n.reachable
      AND (a.basis <> 'nearest connected node' OR a.km > c.nearest_km + 0.5);
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% tracts connect to their nearest node but the any node choice is not a connected node at most that far. This is a bug; report this line. Nothing was compared.', n_bad;
    END IF;
    -- Step 4 took the nearest node of one source within range, so the any
    -- node choice, drawn from the same set, can never be closer than the
    -- step 4 nearest, of another source, or beyond the range. This check
    -- would have stopped the first version, which drew from every site.
    SELECT count(*) INTO n_bad
    FROM step5_hex_area_all_tbl a
    JOIN step5_candidate_tbl c
      ON c.provider_id = a.provider_id AND c.technology = a.technology
     AND c.tract_geoid = a.tract_geoid
    JOIN provider_tech_site_osm_tbl sn ON sn.site_key = c.site_key
    JOIN provider_tech_site_osm_tbl sa ON sa.site_key = a.site_key
    WHERE a.km < c.nearest_km - 0.5
       OR a.km > 160.9344 + 0.5
       OR sa.source IS DISTINCT FROM sn.source;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% any node choices are closer than the step 4 nearest, beyond 160.9 km, or of another source than step 4 used. Step 4 makes all three impossible, so this is a bug; report this line. Nothing was compared.', n_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % paths, inputs match', 2 * n_cands;
END
$precheck$;

DROP TABLE IF EXISTS step5_hex_area_choice_tbl;
CREATE TABLE step5_hex_area_choice_tbl AS
SELECT c.provider_id, c.technology, c.tract_geoid, c.footprint_source,
       c.site_key AS nearest_site_key, c.nearest_km,
       c.second_site_key, c.second_km,
       an.reachable AS nearest_reachable,
       asd.reachable AS second_reachable,
       CASE WHEN asd.reachable AND NOT an.reachable
            THEN c.second_site_key ELSE c.site_key END AS chosen_site_key,
       CASE WHEN asd.reachable AND NOT an.reachable
            THEN c.second_km ELSE c.nearest_km END AS chosen_km,
       CASE WHEN asd.reachable AND NOT an.reachable
            THEN 'second, the tract connects to it and not to the nearest'
            WHEN an.reachable
            THEN 'nearest, the tract connects to it'
            ELSE 'nearest, the tract connects to neither'
       END AS reason,
       al.site_key AS any_node_site_key, al.km AS any_node_km,
       al.basis AS any_node_basis, al.connected_nodes
FROM step5_candidate_tbl c
JOIN step5_hex_area_tbl an
  ON an.provider_id = c.provider_id AND an.technology = c.technology
 AND an.tract_geoid = c.tract_geoid AND an.which = 'nearest'
JOIN step5_hex_area_tbl asd
  ON asd.provider_id = c.provider_id AND asd.technology = c.technology
 AND asd.tract_geoid = c.tract_geoid AND asd.which = 'second'
JOIN step5_hex_area_all_tbl al
  ON al.provider_id = c.provider_id AND al.technology = c.technology
 AND al.tract_geoid = c.tract_geoid;

CREATE INDEX s5hac_key_ix
  ON step5_hex_area_choice_tbl (provider_id, technology, tract_geoid);
ANALYZE step5_hex_area_choice_tbl;

\echo
\echo ===========================================================
\echo OPTION C, THE TRACT AREA TEST. Paths.
\echo
\echo continuous_c is the paths where any served hexagon of the tract
\echo connects to the site. continuous_b is the route from the centroid.
\echo only_c and only_b are the paths one finds continuous and the other not.
\echo ===========================================================
\echo
SELECT a.which,
       count(*) AS paths,
       count(*) FILTER (WHERE a.reachable) AS continuous_c,
       count(*) FILTER (WHERE r.reachable) AS continuous_b,
       count(*) FILTER (WHERE a.reachable AND NOT r.reachable) AS only_c,
       count(*) FILTER (WHERE r.reachable AND NOT a.reachable) AS only_b,
       count(*) FILTER (WHERE a.tract_hexes = 0) AS no_served_hexagon
FROM step5_hex_area_tbl a
JOIN step5_hex_reach_tbl r
  ON r.provider_id = a.provider_id AND r.technology = a.technology
 AND r.tract_geoid = a.tract_geoid AND r.which = a.which
GROUP BY a.which ORDER BY a.which;

\echo
\echo MEASURED, NOT RULED ON. Of the continuous paths, the share of the
\echo tract locations that are in hexagons connected to the site. The ruling
\echo is any hexagon, so a path with a small share still counts.
\echo
SELECT which,
       count(*) AS continuous_paths,
       count(*) FILTER (WHERE connected_locations = tract_locations) AS all_locations,
       count(*) FILTER (WHERE connected_locations < tract_locations
                          AND connected_locations * 2 >= tract_locations) AS half_or_more,
       count(*) FILTER (WHERE connected_locations * 2 < tract_locations
                          AND connected_locations * 10 >= tract_locations) AS tenth_to_half,
       count(*) FILTER (WHERE connected_locations * 10 < tract_locations) AS under_a_tenth
FROM step5_hex_area_tbl
WHERE reachable
GROUP BY which ORDER BY which;

\echo
\echo ===========================================================
\echo THE OBSTACLES. For the paths that do not connect, the width in
\echo hexagons of the widest obstacle on the best route, about 0.97 km each.
\echo An obstacle is any run of hexagons the carrier serves no one in.
\echo ===========================================================
\echo
SELECT CASE WHEN ct.aland_sqmi IS NULL THEN 'no land area'
            WHEN ct.aland_sqmi < 1 THEN 'under 1 sq mi'
            WHEN ct.aland_sqmi < 10 THEN '1 to 10 sq mi'
            WHEN ct.aland_sqmi < 100 THEN '10 to 100 sq mi'
            ELSE '100 sq mi or more' END AS land_area,
       a.which,
       count(*) AS not_connected,
       count(*) FILTER (WHERE a.obstacle_band = '1') AS w1,
       count(*) FILTER (WHERE a.obstacle_band = '2') AS w2,
       count(*) FILTER (WHERE a.obstacle_band = '3') AS w3,
       count(*) FILTER (WHERE a.obstacle_band = '4 to 5') AS w4_5,
       count(*) FILTER (WHERE a.obstacle_band = '6 to 10') AS w6_10,
       count(*) FILTER (WHERE a.obstacle_band = 'more than 10') AS over_10,
       count(*) FILTER (WHERE a.obstacle_band = 'no served hexagon') AS no_hexagon
FROM step5_hex_area_tbl a
JOIN census_tract_tbl ct ON ct.tract_geoid = a.tract_geoid
WHERE NOT a.reachable
GROUP BY 1, a.which
ORDER BY min(coalesce(ct.aland_sqmi, -1)), a.which;

\echo
\echo ===========================================================
\echo DECISIONS, the two candidate choice.
\echo ===========================================================
\echo
SELECT reason, count(*) AS pairs,
       round(avg(chosen_km - nearest_km)::numeric, 2) AS avg_extra_km
FROM step5_hex_area_choice_tbl
GROUP BY reason ORDER BY pairs DESC;

\echo
\echo C against B, A and the tract walk, decision by decision.
\echo
SELECT 'B, centroid route' AS against,
       count(*) FILTER (WHERE o.chosen_site_key = o.nearest_site_key
                          AND c.chosen_site_key = c.nearest_site_key) AS both_nearest,
       count(*) FILTER (WHERE o.chosen_site_key <> o.nearest_site_key
                          AND c.chosen_site_key <> c.nearest_site_key) AS both_second,
       count(*) FILTER (WHERE o.chosen_site_key = o.nearest_site_key
                          AND c.chosen_site_key <> c.nearest_site_key) AS only_c_moves,
       count(*) FILTER (WHERE o.chosen_site_key <> o.nearest_site_key
                          AND c.chosen_site_key = c.nearest_site_key) AS only_other_moves
FROM step5_hex_area_choice_tbl c
JOIN step5_hex_reach_choice_tbl o
  ON o.provider_id = c.provider_id AND o.technology = c.technology
 AND o.tract_geoid = c.tract_geoid
UNION ALL
SELECT 'A, straight line',
       count(*) FILTER (WHERE o.chosen_site_key = o.nearest_site_key
                          AND c.chosen_site_key = c.nearest_site_key),
       count(*) FILTER (WHERE o.chosen_site_key <> o.nearest_site_key
                          AND c.chosen_site_key <> c.nearest_site_key),
       count(*) FILTER (WHERE o.chosen_site_key = o.nearest_site_key
                          AND c.chosen_site_key <> c.nearest_site_key),
       count(*) FILTER (WHERE o.chosen_site_key <> o.nearest_site_key
                          AND c.chosen_site_key = c.nearest_site_key)
FROM step5_hex_area_choice_tbl c
JOIN step5_hex_choice_tbl o
  ON o.provider_id = c.provider_id AND o.technology = c.technology
 AND o.tract_geoid = c.tract_geoid
UNION ALL
SELECT 'tract walk',
       count(*) FILTER (WHERE o.chosen_site_key = o.nearest_site_key
                          AND c.chosen_site_key = c.nearest_site_key),
       count(*) FILTER (WHERE o.chosen_site_key <> o.nearest_site_key
                          AND c.chosen_site_key <> c.nearest_site_key),
       count(*) FILTER (WHERE o.chosen_site_key = o.nearest_site_key
                          AND c.chosen_site_key <> c.nearest_site_key),
       count(*) FILTER (WHERE o.chosen_site_key <> o.nearest_site_key
                          AND c.chosen_site_key = c.nearest_site_key)
FROM step5_hex_area_choice_tbl c
JOIN step5_choice_tbl o
  ON o.provider_id = c.provider_id AND o.technology = c.technology
 AND o.tract_geoid = c.tract_geoid;

\echo
\echo ===========================================================
\echo THE ANY NODE CHOICE, the ruling as worded: the nearest of ALL the
\echo carrier nodes the tract connects to, else the nearest node. Beside the
\echo two candidate choice, which only ever looks at two nodes.
\echo ===========================================================
\echo
SELECT any_node_basis,
       CASE WHEN any_node_site_key = chosen_site_key THEN 'same node'
            WHEN any_node_site_key IN (nearest_site_key, second_site_key)
            THEN 'the other candidate'
            ELSE 'a third node' END AS against_two_candidate_choice,
       count(*) AS pairs,
       round(avg(any_node_km)::numeric, 1) AS avg_km_any_node,
       round(avg(chosen_km)::numeric, 1) AS avg_km_two_candidate,
       round(avg(connected_nodes)::numeric, 1) AS avg_connected_nodes
FROM step5_hex_area_choice_tbl
GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo How far the third nodes are, as a multiple of the nearest node distance.
\echo
SELECT count(*) AS third_node_pairs,
       round(min(any_node_km / nullif(nearest_km, 0))::numeric, 2) AS min_multiple,
       round((percentile_disc(0.5) WITHIN GROUP
              (ORDER BY any_node_km / nullif(nearest_km, 0)))::numeric, 2) AS median_multiple,
       round((percentile_disc(0.9) WITHIN GROUP
              (ORDER BY any_node_km / nullif(nearest_km, 0)))::numeric, 2) AS p90_multiple,
       round(max(any_node_km / nullif(nearest_km, 0))::numeric, 2) AS max_multiple,
       count(*) FILTER (WHERE any_node_km < nearest_km - 0.5) AS closer_than_step4_nearest
FROM step5_hex_area_choice_tbl
WHERE any_node_site_key NOT IN (nearest_site_key, second_site_key);

\echo
\echo ===========================================================
\echo URBAN AND RURAL, by tract land area. Share of tracts whose nearest
\echo path is continuous under A, B and C, and the share each sends away
\echo from the nearest node.
\echo ===========================================================
\echo
SELECT CASE WHEN ct.aland_sqmi IS NULL THEN 'no land area'
            WHEN ct.aland_sqmi < 1 THEN 'under 1 sq mi'
            WHEN ct.aland_sqmi < 10 THEN '1 to 10 sq mi'
            WHEN ct.aland_sqmi < 100 THEN '10 to 100 sq mi'
            ELSE '100 sq mi or more' END AS land_area,
       count(*) AS pairs,
       round(100.0 * count(*) FILTER (WHERE a.nearest_uninterrupted) / count(*), 1) AS cont_a,
       round(100.0 * count(*) FILTER (WHERE b.nearest_reachable) / count(*), 1) AS cont_b,
       round(100.0 * count(*) FILTER (WHERE c.nearest_reachable) / count(*), 1) AS cont_c,
       round(100.0 * count(*) FILTER (WHERE t.chosen_site_key <> t.nearest_site_key) / count(*), 1) AS moved_tract,
       round(100.0 * count(*) FILTER (WHERE a.chosen_site_key <> a.nearest_site_key) / count(*), 1) AS moved_a,
       round(100.0 * count(*) FILTER (WHERE b.chosen_site_key <> b.nearest_site_key) / count(*), 1) AS moved_b,
       round(100.0 * count(*) FILTER (WHERE c.chosen_site_key <> c.nearest_site_key) / count(*), 1) AS moved_c,
       round(100.0 * count(*) FILTER (WHERE c.any_node_site_key <> c.nearest_site_key) / count(*), 1) AS moved_c_any_node
FROM step5_hex_area_choice_tbl c
JOIN step5_hex_reach_choice_tbl b
  ON b.provider_id = c.provider_id AND b.technology = c.technology
 AND b.tract_geoid = c.tract_geoid
JOIN step5_hex_choice_tbl a
  ON a.provider_id = c.provider_id AND a.technology = c.technology
 AND a.tract_geoid = c.tract_geoid
JOIN step5_choice_tbl t
  ON t.provider_id = c.provider_id AND t.technology = c.technology
 AND t.tract_geoid = c.tract_geoid
JOIN census_tract_tbl ct ON ct.tract_geoid = c.tract_geoid
GROUP BY 1 ORDER BY min(coalesce(ct.aland_sqmi, -1));

\echo
\echo The time the area test took, measured.
\echo
SELECT round(seconds / 60.0, 1) AS minutes, created_at
FROM step5_hex_area_meta_tbl;

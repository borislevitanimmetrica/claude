-- ---------------------------------------------------------------------------
-- REPORT for step5_node_assign.py. READ ONLY. Step 5 on the merged nodes,
-- and against the current step 5 result, step5_site_tbl.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

\echo
\echo ===========================================================
\echo STEP 5 ON THE NODES, every pair of step4_node_tbl.
\echo ===========================================================
\echo
SELECT CASE WHEN basis = 'nearest connected node' AND node_id = nearest_node_id
            THEN 'a. nearest node, the tract connects to it'
            WHEN basis = 'nearest connected node'
            THEN 'b. moved to a further connected node'
            WHEN basis = 'nearest node, connected only beyond the limit'
            THEN 'c. nearest node, connected nodes are all beyond the limit'
            WHEN basis = 'nearest node, none connected'
            THEN 'd. nearest node, the tract connects to no node'
            ELSE 'e. unplaced, no node in range' END AS outcome,
       count(*) AS pairs,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY km))::numeric, 1) AS median_km
FROM step5_node_site_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo The moves, as a multiple of the nearest distance.
\echo
SELECT count(*) AS moved,
       round(min(km / nullif(nearest_km, 0))::numeric, 2) AS min_multiple,
       round((percentile_disc(0.5) WITHIN GROUP (ORDER BY km / nullif(nearest_km, 0)))::numeric, 2) AS median_multiple,
       round(max(km / nullif(nearest_km, 0))::numeric, 2) AS max_multiple,
       round((percentile_disc(0.5) WITHIN GROUP (ORDER BY km - nearest_km))::numeric, 1) AS median_extra_km
FROM step5_node_site_tbl WHERE node_id <> nearest_node_id;

\echo
\echo By technology.
\echo
SELECT technology, count(*) AS pairs,
       count(*) FILTER (WHERE node_id IS NULL) AS unplaced,
       count(*) FILTER (WHERE node_id <> nearest_node_id) AS moved,
       count(*) FILTER (WHERE basis = 'nearest node, none connected') AS connects_to_none,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY km))::numeric, 1) AS median_km
FROM step5_node_site_tbl GROUP BY 1 ORDER BY 1;

SELECT to_regclass('step5_site_tbl') IS NOT NULL AS has_site_tbl \gset
\if :has_site_tbl
\echo
\echo ===========================================================
\echo AGAINST THE CURRENT STEP 5 RESULT, step5_site_tbl, built on the
\echo city-averaged sites. The node ids and site keys differ, so this
\echo compares placement and distance only.
\echo ===========================================================
\echo
SELECT count(*) AS pairs,
       count(*) FILTER (WHERE o.site_km IS NOT NULL AND n.km IS NULL) AS placed_before_unplaced_now,
       count(*) FILTER (WHERE o.site_km IS NULL AND n.km IS NOT NULL) AS unplaced_before_placed_now,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY o.site_km))::numeric, 1) AS median_km_before,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY n.km))::numeric, 1) AS median_km_now,
       count(*) FILTER (WHERE n.km < o.site_km - 1) AS nearer_by_1km,
       count(*) FILTER (WHERE n.km > o.site_km + 1) AS further_by_1km
FROM step5_node_site_tbl n
LEFT JOIN step5_site_tbl o
  ON o.provider_id = n.provider_id AND o.technology = n.technology AND o.tract_geoid = n.tract_geoid;
\endif

\echo
\echo The chosen nodes, by basis: a building node is a CO or headend with an
\echo OSM building; a devices node has no building.
\echo
SELECT hn.merge_group, hn.basis, count(DISTINCT s.node_id) AS nodes,
       count(*) AS pairs, count(*) FILTER (WHERE coalesce(hn.street_line, '') <> '') AS pairs_with_address
FROM step5_node_site_tbl s JOIN headend_node_tbl hn ON hn.node_id = s.node_id
GROUP BY 1, 2 ORDER BY 1, 2;

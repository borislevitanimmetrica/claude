-- ---------------------------------------------------------------------------
-- REPORT for carrier_node_merge.py. READ ONLY apart from its own checks.
-- What the merge made of the devices and buildings, and the checks that it
-- kept every ruling.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql



\echo
\echo ===========================================================
\echo THE NODES, by carrier group and basis. A building node holds at least
\echo one OSM exchange building; a devices node holds devices only.
\echo ===========================================================
\echo
SELECT merge_group, basis, count(*) AS nodes, sum(buildings) AS buildings,
       sum(devices) AS devices,
       count(*) FILTER (WHERE street_line IS NOT NULL AND street_line <> '') AS with_address,
       count(DISTINCT provider_id) AS carriers
FROM headend_node_tbl GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo How the members joined.
\echo
SELECT merge_group, member_kind, how, count(*) AS members,
       round((percentile_disc(0.5) WITHIN GROUP (ORDER BY km_to_node))::numeric, 3) AS median_km_to_node,
       round(max(km_to_node)::numeric, 3) AS max_km_to_node
FROM headend_node_member_tbl GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

\echo
\echo Devices left out, by reason.
\echo
SELECT merge_group, reason, count(*) AS devices
FROM headend_node_excluded_tbl GROUP BY 1, 2 ORDER BY 1, 3 DESC;

\echo
\echo ===========================================================
\echo THE SPREAD of each node: the furthest member from the node point.
\echo ===========================================================
\echo
SELECT merge_group, basis,
       count(*) FILTER (WHERE spread_km < 0.01) AS one_point,
       count(*) FILTER (WHERE spread_km >= 0.01 AND spread_km < 0.5) AS under_half_km,
       count(*) FILTER (WHERE spread_km >= 0.5 AND spread_km < 1) AS half_to_1_km,
       count(*) FILTER (WHERE spread_km >= 1 AND spread_km <= 2) AS km_1_to_2,
       count(*) FILTER (WHERE spread_km > 2) AS over_2_km
FROM headend_node_tbl GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The ten widest nodes, to check none conflates separate buildings.
\echo
SELECT n.node_id, n.provider_id, n.merge_group, n.basis, n.buildings, n.devices,
       round(n.spread_km::numeric, 2) AS spread_km,
       coalesce(nullif(n.street_line, ''), '') AS street_line, n.locality
FROM headend_node_tbl n
ORDER BY n.spread_km DESC, n.node_id LIMIT 10;

\echo
\echo ===========================================================
\echo NODES KEPT APART although closer than the minimum separation, because
\echo joining them would put buildings more than the minimum separation
\echo apart in one node. For a ruling.
\echo ===========================================================
\echo
SELECT count(*) AS pairs,
       round(min(km)::numeric, 3) AS min_km, round(max(km)::numeric, 3) AS max_km,
       round(max(building_span_km)::numeric, 3) AS max_building_span_km
FROM headend_node_close_pair_tbl;

\echo
\echo ===========================================================
\echo AGAINST THE SITES step 4 uses now, provider_tech_site_osm_tbl, counted
\echo the same way: one per carrier, technology and location.
\echo ===========================================================
\echo
SELECT 'sites now, provider_tech_site_osm_tbl' AS what, count(*) AS rows
FROM provider_tech_site_osm_tbl WHERE technology IN (10, 40, 50)
UNION ALL
SELECT 'merged nodes, one row per technology', count(*)
FROM headend_node_tbl n, unnest(n.technologies) t;

\echo
\echo The 20 carriers with the most nodes.
\echo
SELECT provider_id,
       count(*) FILTER (WHERE merge_group = 'broadband') AS broadband_nodes,
       count(*) FILTER (WHERE merge_group = 'dsl') AS dsl_nodes,
       count(*) FILTER (WHERE basis = 'building') AS building_nodes,
       sum(devices) AS devices
FROM headend_node_tbl GROUP BY provider_id
ORDER BY count(*) DESC, provider_id LIMIT 20;

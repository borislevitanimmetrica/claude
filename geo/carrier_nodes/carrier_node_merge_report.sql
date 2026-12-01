-- ---------------------------------------------------------------------------
-- REPORT for carrier_node_merge.py. READ ONLY apart from its own checks.
-- What the merge made of the devices and buildings, and the checks that it
-- kept every ruling.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql

DO $check$
DECLARE
    n_bad bigint;
    sep   double precision;
BEGIN
    IF to_regclass('headend_node_tbl') IS NULL OR to_regclass('headend_node_member_tbl') IS NULL
       OR to_regclass('headend_node_close_pair_tbl') IS NULL THEN
        RAISE EXCEPTION 'the merge tables are missing. Run carrier_node_merge.py. Nothing was reported.';
    END IF;
    SELECT min_separation_km INTO sep FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1;

    -- 1. Separation: no two nodes of one carrier and group within the
    -- minimum separation, except the pairs recorded as kept apart.
    SELECT count(*) INTO n_bad
    FROM headend_node_tbl a
    JOIN headend_node_tbl b
      ON b.provider_id = a.provider_id AND b.merge_group = a.merge_group
     AND b.node_id > a.node_id
     AND b.lat BETWEEN a.lat - sep / 110.0 AND a.lat + sep / 110.0
    WHERE 6371 * sqrt(pow(radians(b.lat - a.lat), 2) +
            pow(radians(((b.lon - a.lon + 540) - floor((b.lon - a.lon + 540) / 360) * 360) - 180)
                * cos(radians(a.lat)), 2)) < sep
      AND NOT EXISTS (SELECT 1 FROM headend_node_close_pair_tbl c
                      WHERE c.node_a = a.node_id AND c.node_b = b.node_id);
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs of nodes are within the minimum separation and not recorded as kept apart. This is a bug; report this line.', n_bad;
    END IF;

    -- 2. No node holds two buildings further apart than the minimum
    -- separation: separate COs in one city are never conflated.
    SELECT count(*) INTO n_bad
    FROM headend_node_member_tbl x
    JOIN headend_node_member_tbl y
      ON y.node_id = x.node_id AND y.member_kind = 'building' AND y.member_id > x.member_id
    WHERE x.member_kind = 'building'
      AND 6371 * sqrt(pow(radians(y.lat - x.lat), 2) +
            pow(radians(((y.lon - x.lon + 540) - floor((y.lon - x.lon + 540) / 360) * 360) - 180)
                * cos(radians(x.lat)), 2)) >= sep;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs of buildings in one node are further apart than the minimum separation. This is a bug; report this line.', n_bad;
    END IF;

    -- 3. Groups: a dsl node holds only technology 10, a broadband node only
    -- 40 and 50; one carrier per node.
    SELECT count(*) INTO n_bad FROM headend_node_tbl
    WHERE (merge_group = 'dsl' AND technologies <> '{10}')
       OR (merge_group = 'broadband' AND (10 = ANY (technologies) OR NOT technologies <@ '{40,50}'));
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% nodes mix DSL with cable or fibre. This is a bug; report this line.', n_bad;
    END IF;
    SELECT count(*) INTO n_bad
    FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id
    WHERE m.provider_id <> n.provider_id OR m.merge_group <> n.merge_group;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% members belong to another carrier or group than their node. This is a bug; report this line.', n_bad;
    END IF;

    -- 4. A device joined to a building lies within building_max_km().
    SELECT count(*) INTO n_bad FROM headend_node_member_tbl
    WHERE how = 'device to building' AND km_to_node > building_max_km();
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% devices joined a building further than building_max_km(). This is a bug; report this line.', n_bad;
    END IF;
    RAISE NOTICE 'all 4 merge checks pass';
END
$check$;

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

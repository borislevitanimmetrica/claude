-- ---------------------------------------------------------------------------
-- EXAMPLES FOR TWO DECISIONS boris asked to see before ruling, 2026-12-05.
--
-- 1. CITY CENTROID NODES (the merge, boris ruling 2 b): a node made of
--    devices that ITDK and ip-api place only at a city point, where the
--    carrier has no OSM exchange building in that city. The two that serve
--    the most tract pairs in step 5, each with its devices, the tracts it
--    serves, its ZCTAs, and the nearest node of the same carrier and group
--    that is not a city centroid.
--
-- 2. RANGES WITH NO NODE OF THEIR CARRIER WITHIN building_max_km(): the
--    largest group of unplaced ranges in step 6. Two per carrier for the
--    four carriers with the most, picked by a hash of the network so the
--    same ones come back on every run of the same data. Each with the
--    nearest node of its carrier in any group, and the ITDK lasthop routers
--    of the carrier within building_max_km() of the range point, which
--    shows whether ITDK sees a router there that no building source has.
--
-- READ ONLY: it writes temp tables and nothing else.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/decision_examples.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('headend_node_tbl', 'carrier_node_merge.py'), ('headend_node_member_tbl', 'carrier_node_merge.py'),
                 ('headend_node_device_tbl', 'carrier_node_inputs.sql'), ('step5_node_site_tbl', 'step5_node_assign.py'),
                 ('node_zcta_tbl', 'step7_node_zcta.sql'), ('ip_node_range_tbl', 'step6_ip_node.sql'),
                 ('itdk_lasthop_member_tbl', 'itdk_lasthop_member.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Run rerun_from_operator.sh first.', bad;
    END IF;
    IF EXISTS (SELECT 1 FROM step5_node_site_tbl s LEFT JOIN headend_node_tbl n ON n.node_id = s.node_id
               WHERE s.node_id IS NOT NULL AND n.node_id IS NULL) THEN
        RAISE EXCEPTION 'step5_node_site_tbl names nodes headend_node_tbl does not hold, so it is from another merge. Run rerun_from_operator.sh first.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

\echo
\echo ===========================================================
\echo 1. CITY CENTROID NODES: the two serving the most tract pairs.
\echo ===========================================================
\echo

CREATE TEMP TABLE dx_cc_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.lat, n.lon, n.brands,
       count(*) AS tract_pairs, round(min(s.km)::numeric, 1) AS nearest_tract_km,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY s.km))::numeric, 1) AS median_tract_km,
       round(max(s.km)::numeric, 1) AS furthest_tract_km
FROM headend_node_tbl n
JOIN step5_node_site_tbl s ON s.node_id = n.node_id
WHERE n.basis = 'city centroid'
GROUP BY n.node_id, n.provider_id, n.merge_group, n.lat, n.lon, n.brands
ORDER BY count(*) DESC, n.node_id
LIMIT 2;

SELECT c.node_id, array_to_string(c.brands, ', ') AS brands, c.merge_group,
       round(c.lat::numeric, 5) AS lat, round(c.lon::numeric, 5) AS lon,
       c.tract_pairs, c.nearest_tract_km, c.median_tract_km, c.furthest_tract_km,
       coalesce(z.zctas, 0) AS zctas, coalesce(z.some_zctas, '') AS some_zctas
FROM dx_cc_tmp c
LEFT JOIN (SELECT node_id, count(*) AS zctas,
                  string_agg(zcta, ' ' ORDER BY zcta) FILTER (WHERE rn <= 8) AS some_zctas
           FROM (SELECT node_id, zcta, row_number() OVER (PARTITION BY node_id ORDER BY zcta) AS rn
                 FROM node_zcta_tbl WHERE node_id IN (SELECT node_id FROM dx_cc_tmp)) q
           GROUP BY node_id) z ON z.node_id = c.node_id
ORDER BY c.tract_pairs DESC, c.node_id;

\echo
\echo Their devices: where ITDK or ip-api puts each, and its location grade.
\echo
SELECT DISTINCT m.node_id, host(d.node_ip) AS device_ip, d.city, d.region_eff AS region, d.grade,
       round(d.lat::numeric, 4) AS lat, round(d.lon::numeric, 4) AS lon
FROM headend_node_member_tbl m
JOIN dx_cc_tmp c ON c.node_id = m.node_id
JOIN headend_node_device_tbl d ON host(d.node_ip) = m.member_id AND d.provider_id = c.provider_id
WHERE m.member_kind = 'device'
ORDER BY 1, 2;

\echo
\echo The nearest node of the same carrier and group that is not a city
\echo centroid, out to 160.9344 km, the step 4 search limit.
\echo
SELECT c.node_id, q.node_id AS nearest_other_node, q.basis, round(q.km::numeric, 1) AS km,
       coalesce(nullif(q.street_line, ''), 'no street address') AS street_line, coalesce(q.locality, '') AS locality
FROM dx_cc_tmp c
LEFT JOIN LATERAL (
    SELECT n.node_id, n.basis, n.street_line, n.locality,
           6371 * sqrt(pow(radians(n.lat - c.lat), 2) +
             pow(radians(((n.lon - c.lon + 540) - floor((n.lon - c.lon + 540) / 360) * 360) - 180)
                 * cos(radians((n.lat + c.lat) / 2)), 2)) AS km
    FROM headend_node_tbl n
    WHERE n.provider_id = c.provider_id AND n.merge_group = c.merge_group AND n.basis <> 'city centroid'
      AND n.lat BETWEEN c.lat - 1.4474 AND c.lat + 1.4474
    ORDER BY 5, 1 LIMIT 1) q ON q.km <= 160.9344
ORDER BY c.tract_pairs DESC, c.node_id;

\echo
\echo ===========================================================
\echo 2. RANGES WITH NO NODE OF THEIR CARRIER WITHIN building_max_km().
\echo ===========================================================
\echo

CREATE TEMP TABLE dx_far_tmp AS
SELECT r.network, r.carriers[1] AS provider_id, r.isp, left(btrim(coalesce(r.zip, '')), 5) AS zip,
       r.lat, r.lon, r.nearest_km
FROM ip_node_range_tbl r
WHERE r.outcome = 'no node of the carrier within building_max_km()' AND cardinality(r.carriers) = 1;
ANALYZE dx_far_tmp;

\echo The carriers with the most such ranges.
\echo
SELECT f.provider_id, coalesce(min(b.brands), '') AS brands, count(*) AS ranges,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY f.nearest_km))::numeric, 1) AS median_nearest_km,
       count(*) FILTER (WHERE f.nearest_km IS NULL) AS none_within_25_km
FROM dx_far_tmp f
LEFT JOIN (SELECT provider_id, min(array_to_string(brands, ', ')) AS brands FROM headend_node_tbl GROUP BY 1) b
       ON b.provider_id = f.provider_id
GROUP BY f.provider_id ORDER BY count(*) DESC, f.provider_id LIMIT 4;

CREATE TEMP TABLE dx_pick_tmp AS
SELECT network, provider_id, isp, zip, lat, lon, nearest_km FROM (
    SELECT f.*, row_number() OVER (PARTITION BY f.provider_id ORDER BY md5(f.network::text)) AS rn
    FROM dx_far_tmp f
    WHERE f.provider_id IN (SELECT provider_id FROM dx_far_tmp GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 4)) q
WHERE rn <= 2;

CREATE TEMP TABLE dx_router_tmp AS
SELECT lasthop_node_id, provider_id, lat::double precision AS lat, lon::double precision AS lon, shared_point
FROM itdk_lasthop_member_tbl
WHERE lat IS NOT NULL AND provider_id IN (SELECT provider_id FROM dx_pick_tmp);
CREATE INDEX ON dx_router_tmp (provider_id, lat);
ANALYZE dx_router_tmp;

\echo
\echo Two examples per carrier. nearest_node is the nearest node of the carrier
\echo in either group; routers_within_limit counts the ITDK lasthop routers of
\echo the carrier within building_max_km() of the range point, and how many of
\echo those sit at shared city points.
\echo
SELECT p.provider_id, p.network::text AS network, p.isp, p.zip,
       round(p.lat::numeric, 4) AS lat, round(p.lon::numeric, 4) AS lon,
       n.node_id AS nearest_node, n.basis, round(n.km::numeric, 1) AS km,
       coalesce(nullif(n.street_line, ''), 'no street address') AS street_line,
       coalesce(r.routers, 0) AS routers_within_limit, coalesce(r.at_shared_points, 0) AS at_shared_points
FROM dx_pick_tmp p
LEFT JOIN LATERAL (
    SELECT h.node_id, h.basis, h.street_line,
           6371 * sqrt(pow(radians(h.lat - p.lat), 2) +
             pow(radians(((h.lon - p.lon + 540) - floor((h.lon - p.lon + 540) / 360) * 360) - 180)
                 * cos(radians((h.lat + p.lat) / 2)), 2)) AS km
    FROM headend_node_tbl h
    WHERE h.provider_id = p.provider_id AND h.lat BETWEEN p.lat - 0.23 AND p.lat + 0.23
    ORDER BY 4, 1 LIMIT 1) n ON true
LEFT JOIN LATERAL (
    SELECT count(DISTINCT x.lasthop_node_id) AS routers,
           count(DISTINCT x.lasthop_node_id) FILTER (WHERE x.shared_point) AS at_shared_points
    FROM dx_router_tmp x
    WHERE x.provider_id = p.provider_id
      AND x.lat BETWEEN p.lat - building_max_km() / 110.0 AND p.lat + building_max_km() / 110.0
      AND 6371 * sqrt(pow(radians(x.lat - p.lat), 2) +
            pow(radians(((x.lon - p.lon + 540) - floor((x.lon - p.lon + 540) / 360) * 360) - 180)
                * cos(radians((x.lat + p.lat) / 2)), 2)) <= building_max_km()) r ON true
ORDER BY p.provider_id, p.network;

\echo
\echo DECISION EXAMPLES DONE

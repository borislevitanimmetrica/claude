-- ---------------------------------------------------------------------------
-- WHAT THE INFRASTRUCTURE NODES SERVE, and what removing them would do.
-- READ ONLY: temporary tables only.
--
-- boris ruling 3, 2026-12-03: a node is infrastructure only when EVERY range
-- near it is at a ZIP that is not a building ZIP, a P.O. box ZIP above all
-- (step6_ip_node.sql says how a building ZIP is told). step6_ip_node.sql
-- writes that to node_role_tbl, from the ranges alone: ruling 1, boris
-- 2026-12-04, device addresses do not count.
--
-- Nothing is removed yet. This measures, for the tract pairs step 5 gave to
-- infrastructure nodes, what step 4 would find without them: the nearest
-- other node of the same carrier and merge group within 160.9344 km of the
-- tract centroid, by the step 4 distance. Step 5 would then also weigh
-- connected nodes within 3 times; that is not repeated here, so a moved
-- pair's new node is the nearest, not necessarily the one step 5 would take.
-- A pair with no other node in range would become unplaced, and a carrier
-- ZCTA all of whose tracts become unplaced would no longer be served.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/node_role_measure.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('headend_node_tbl', 'carrier_node_merge.py'), ('node_role_tbl', 'step6_ip_node.sql'),
                 ('step5_node_site_tbl', 'step5_node_assign.py'), ('tract_zcta_tbl', 'step7_tract_zcta.sql'),
                 ('node_zcta_tbl', 'step7_node_zcta.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was measured.', bad;
    END IF;
    IF to_regclass('census_tract_tbl') IS NULL THEN
        RAISE EXCEPTION 'census_tract_tbl is missing. Nothing was measured.';
    END IF;
    IF EXISTS (SELECT 1 FROM step5_node_site_tbl s WHERE s.node_id IS NOT NULL
               AND NOT EXISTS (SELECT 1 FROM node_role_tbl r WHERE r.node_id = s.node_id))
       OR EXISTS (SELECT 1 FROM node_role_tbl r
                  WHERE NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = r.node_id)) THEN
        RAISE EXCEPTION 'step5_node_site_tbl or node_role_tbl is from another merge than headend_node_tbl. Rerun steps 4, 5, 7 and 6. Nothing was measured.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

\echo
\echo ===========================================================
\echo NODE ROLES and what each serves now.
\echo ===========================================================
\echo
-- Counted once per node and joined: a count in the select list runs once
-- per node, and step5_node_site_tbl is not keyed on node_id.
CREATE TEMP TABLE nm_pairs_tmp AS
SELECT node_id, count(*) AS pairs FROM step5_node_site_tbl WHERE node_id IS NOT NULL GROUP BY 1;
CREATE TEMP TABLE nm_zctas_tmp AS
SELECT node_id, count(*) AS zctas FROM node_zcta_tbl GROUP BY 1;
SELECT r.merge_group, r.role, count(*) AS nodes,
       count(*) FILTER (WHERE n.basis = 'building') AS building_nodes,
       sum(r.ranges_building_zip) AS ranges_building_zip, sum(r.ranges_not_building_zip) AS ranges_not_building_zip,
       coalesce(sum(p.pairs), 0) AS tract_pairs,
       coalesce(sum(z.zctas), 0) AS node_zctas
FROM node_role_tbl r JOIN headend_node_tbl n ON n.node_id = r.node_id
LEFT JOIN nm_pairs_tmp p ON p.node_id = r.node_id
LEFT JOIN nm_zctas_tmp z ON z.node_id = r.node_id
GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The Boston nodes tested by ip-api on 2026-12-02. Node ids change when
\echo the merge is rerun; these are the ids of the run they were tested on.
\echo
SELECT r.node_id, r.role, r.ranges_building_zip, r.ranges_not_building_zip, r.ranges_no_zip,
       round(n.lat::numeric, 5) AS lat, round(n.lon::numeric, 5) AS lon,
       coalesce(nullif(n.street_line, ''), 'no street address') AS street_line
FROM node_role_tbl r JOIN headend_node_tbl n ON n.node_id = r.node_id
WHERE r.node_id IN (9634, 9636, 9637) ORDER BY 1;

CREATE TEMP TABLE nm_pair_tmp AS
SELECT s.provider_id, s.technology, s.tract_geoid, s.node_id, s.merge_group, t.lat, t.lon
FROM step5_node_site_tbl s
JOIN node_role_tbl r ON r.node_id = s.node_id AND r.role = 'infrastructure'
JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid;

CREATE TEMP TABLE nm_move_tmp AS
SELECT p.*, q.node_id AS new_node_id, q.km AS new_km
FROM nm_pair_tmp p
LEFT JOIN LATERAL (
    SELECT x.node_id, x.km FROM (
        SELECT n.node_id,
               6371 * sqrt(pow(radians(n.lat - p.lat), 2) +
                 pow(radians(((n.lon - p.lon + 540) - floor((n.lon - p.lon + 540) / 360) * 360) - 180)
                 * cos(radians(p.lat)), 2)) AS km
        FROM headend_node_tbl n
        JOIN node_role_tbl r ON r.node_id = n.node_id AND r.role <> 'infrastructure'
        WHERE n.provider_id = p.provider_id AND n.merge_group = p.merge_group
          AND n.lat BETWEEN p.lat - 1.4474 AND p.lat + 1.4474) x
    WHERE x.km <= 160.9344 ORDER BY x.km, x.node_id LIMIT 1) q ON true;

\echo
\echo ===========================================================
\echo WITHOUT THE INFRASTRUCTURE NODES: the tract pairs they serve now.
\echo ===========================================================
\echo
SELECT merge_group, count(*) AS pairs,
       count(new_node_id) AS would_move,
       count(*) - count(new_node_id) AS would_be_unplaced,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY new_km))::numeric, 1) AS median_new_km
FROM nm_move_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo Carrier ZCTAs that no node of the carrier would serve, because every
\echo tract of the carrier in them would be unplaced.
\echo
CREATE TEMP TABLE nm_unplaced_tmp AS
SELECT DISTINCT provider_id, technology, tract_geoid FROM nm_move_tmp WHERE new_node_id IS NULL;
ALTER TABLE nm_unplaced_tmp ADD PRIMARY KEY (provider_id, technology, tract_geoid);
ANALYZE nm_unplaced_tmp;
WITH cz AS (
    SELECT s.provider_id, s.merge_group, z.zcta,
           bool_and(u.provider_id IS NOT NULL) AS all_unplaced
    FROM step5_node_site_tbl s
    JOIN tract_zcta_tbl z ON z.tract_geoid = s.tract_geoid AND z.arealand_part > 0
    LEFT JOIN nm_unplaced_tmp u ON u.provider_id = s.provider_id AND u.technology = s.technology
                               AND u.tract_geoid = s.tract_geoid
    WHERE s.node_id IS NOT NULL
      AND s.provider_id IN (SELECT provider_id FROM nm_unplaced_tmp)
    GROUP BY 1, 2, 3)
SELECT merge_group, count(*) FILTER (WHERE all_unplaced) AS carrier_zctas_lost
FROM cz GROUP BY 1 ORDER BY 1;

\echo
\echo The 15 infrastructure nodes serving the most tract pairs.
\echo
SELECT p.node_id, p.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = p.provider_id) AS a_brand,
       p.merge_group, r.ranges_not_building_zip, count(*) AS pairs,
       count(*) FILTER (WHERE p.new_node_id IS NULL) AS would_be_unplaced,
       round(n.lat::numeric, 5) AS lat, round(n.lon::numeric, 5) AS lon,
       coalesce(nullif(n.street_line, ''), 'no street address') AS street_line
FROM nm_move_tmp p
JOIN node_role_tbl r ON r.node_id = p.node_id
JOIN headend_node_tbl n ON n.node_id = p.node_id
GROUP BY p.node_id, p.provider_id, p.merge_group, r.ranges_not_building_zip, n.lat, n.lon, n.street_line
ORDER BY count(*) DESC, p.node_id LIMIT 15;

\echo
\echo NODE ROLE MEASURE DONE

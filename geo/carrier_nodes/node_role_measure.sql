-- ---------------------------------------------------------------------------
-- WHAT THE INFRASTRUCTURE NODES SERVE, and what removing them would do.
-- READ ONLY: temporary tables only.
--
-- boris ruling 3, 2026-12-03: a node is infrastructure only when EVERY range
-- near it is at a P.O. box or unique ZIP, one with no ZCTA. step6_ip_node.sql
-- writes that to node_role_tbl, from the ranges alone.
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
-- It also counts, where the tables exist, the nodes whose only evidence is
-- their device addresses, which ruling 1 is about: they are not
-- infrastructure under ranges alone.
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
SELECT r.merge_group, r.role, count(*) AS nodes,
       count(*) FILTER (WHERE n.basis = 'building') AS building_nodes,
       sum(r.ranges_zcta) AS ranges_zcta, sum(r.ranges_no_zcta) AS ranges_no_zcta,
       sum((SELECT count(*) FROM step5_node_site_tbl s WHERE s.node_id = r.node_id)) AS tract_pairs,
       sum((SELECT count(*) FROM node_zcta_tbl z WHERE z.node_id = r.node_id)) AS node_zctas
FROM node_role_tbl r JOIN headend_node_tbl n ON n.node_id = r.node_id
GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The Boston nodes tested by ip-api on 2026-12-02. Node ids change when
\echo the merge is rerun; these are the ids of the run they were tested on.
\echo
SELECT r.node_id, r.role, r.ranges_zcta, r.ranges_no_zcta, r.ranges_no_zip,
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
WITH u AS (SELECT provider_id, technology, tract_geoid FROM nm_move_tmp WHERE new_node_id IS NULL),
cz AS (
    SELECT s.provider_id, s.merge_group, z.zcta,
           bool_and(EXISTS (SELECT 1 FROM u WHERE u.provider_id = s.provider_id
                            AND u.technology = s.technology AND u.tract_geoid = s.tract_geoid)) AS all_unplaced
    FROM step5_node_site_tbl s
    JOIN tract_zcta_tbl z ON z.tract_geoid = s.tract_geoid AND z.arealand_part > 0
    WHERE s.node_id IS NOT NULL
      AND EXISTS (SELECT 1 FROM u WHERE u.provider_id = s.provider_id)
    GROUP BY 1, 2, 3)
SELECT merge_group, count(*) FILTER (WHERE all_unplaced) AS carrier_zctas_lost
FROM cz GROUP BY 1 ORDER BY 1;

\echo
\echo The 15 infrastructure nodes serving the most tract pairs.
\echo
SELECT p.node_id, p.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = p.provider_id) AS a_brand,
       p.merge_group, r.ranges_no_zcta, count(*) AS pairs,
       count(*) FILTER (WHERE p.new_node_id IS NULL) AS would_be_unplaced,
       round(n.lat::numeric, 5) AS lat, round(n.lon::numeric, 5) AS lon,
       coalesce(nullif(n.street_line, ''), 'no street address') AS street_line
FROM nm_move_tmp p
JOIN node_role_tbl r ON r.node_id = p.node_id
JOIN headend_node_tbl n ON n.node_id = p.node_id
GROUP BY p.node_id, p.provider_id, p.merge_group, r.ranges_no_zcta, n.lat, n.lon, n.street_line
ORDER BY count(*) DESC, p.node_id LIMIT 15;

SELECT to_regclass('headend_node_member_tbl') IS NOT NULL AND to_regclass('node_ipapi_tbl') IS NOT NULL AS has_devices \gset
\if :has_devices
\echo
\echo ===========================================================
\echo RULING 1: nodes with no range evidence whose device addresses ip-api
\echo answered for. Under ranges alone they are not infrastructure. dev_far
\echo counts devices ip-api puts more than 50 km away or at a ZIP with no
\echo ZCTA.
\echo ===========================================================
\echo
WITH d AS (
    SELECT m.node_id,
           count(*) AS dev_answered,
           count(*) FILTER (WHERE 6371 * sqrt(pow(radians(q.lat - n.lat), 2) +
                     pow(radians(((q.lon - n.lon + 540) - floor((q.lon - n.lon + 540) / 360) * 360) - 180)
                         * cos(radians((q.lat + n.lat) / 2)), 2)) > 50
                     OR NOT EXISTS (SELECT 1 FROM tract_zcta_tbl z WHERE z.zcta = left(btrim(q.zip), 5))) AS dev_far
    FROM headend_node_member_tbl m
    JOIN headend_node_tbl n ON n.node_id = m.node_id
    JOIN node_ipapi_tbl q ON q.node_ip = CASE WHEN m.member_kind = 'device' THEN m.member_id::inet END
    WHERE m.member_kind = 'device' AND q.status = 'success' AND q.lat IS NOT NULL
    GROUP BY m.node_id)
SELECT r.merge_group,
       count(*) AS nodes_no_range_evidence_with_device_answers,
       count(*) FILTER (WHERE d.dev_far = d.dev_answered) AS all_devices_far,
       sum((SELECT count(*) FROM step5_node_site_tbl s WHERE s.node_id = r.node_id))
           FILTER (WHERE d.dev_far = d.dev_answered) AS their_tract_pairs
FROM node_role_tbl r JOIN d ON d.node_id = r.node_id
WHERE r.role = 'no evidence'
GROUP BY 1 ORDER BY 1;
\else
\echo
\echo headend_node_member_tbl or node_ipapi_tbl is absent, so the device
\echo addresses of ruling 1 are not counted.
\endif

\echo
\echo NODE ROLE MEASURE DONE

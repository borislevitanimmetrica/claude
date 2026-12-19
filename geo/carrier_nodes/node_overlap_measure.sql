-- ---------------------------------------------------------------------------
-- NEARBY NODES AND SHARED ZIP CODES, measured. READ ONLY: temporary tables
-- only.
--
-- It tests the problem behind boris's last-hop ruling: that after the merge,
-- nearby nodes of one carrier remain in large numbers, and that they share
-- ZIP codes with the nodes that serve them, or catch IP ranges that should go
-- to those nodes. Three measurements, per carrier and merge group:
--   1. pairs of nodes by distance apart
--   2. carrier ZCTAs in the sets of two or more nodes, by how far apart the
--      furthest two of those nodes are
--   3. nodes that serve no ZCTA, by the distance to the nearest node of the
--      same carrier and group that does, with the step 6 ranges they hold
-- Distances use the cosine of the mean latitude, as the merge does.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/node_overlap_measure.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('headend_node_tbl', 'carrier_node_merge.py'), ('node_zcta_tbl', 'step7_node_zcta.sql'),
                 ('ip_node_tbl', 'step6_ip_node.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was measured.', bad;
    END IF;
    IF EXISTS (SELECT 1 FROM node_zcta_tbl z WHERE NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = z.node_id))
       OR EXISTS (SELECT 1 FROM ip_node_tbl i WHERE NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = i.node_id)) THEN
        RAISE EXCEPTION 'node_zcta_tbl or ip_node_tbl names nodes headend_node_tbl does not hold, so they are from an older merge. Rerun steps 4, 5, 7 and 6. Nothing was measured.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE ov_node_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.basis, n.lat, n.lon,
       EXISTS (SELECT 1 FROM node_zcta_tbl z WHERE z.node_id = n.node_id) AS serves_zip,
       (SELECT count(*) FROM ip_node_tbl i WHERE i.node_id = n.node_id) AS ranges
FROM headend_node_tbl n;
CREATE INDEX ON ov_node_tmp (provider_id, merge_group, lat);
ANALYZE ov_node_tmp;

CREATE TEMP TABLE ov_pair_tmp AS
SELECT a.node_id AS a, b.node_id AS b, a.merge_group,
       6371 * sqrt(pow(radians(b.lat - a.lat), 2) +
         pow(radians(((b.lon - a.lon + 540) - floor((b.lon - a.lon + 540) / 360) * 360) - 180)
             * cos(radians((a.lat + b.lat) / 2)), 2)) AS km
FROM ov_node_tmp a
JOIN ov_node_tmp b ON b.provider_id = a.provider_id AND b.merge_group = a.merge_group
                  AND b.node_id > a.node_id AND b.lat BETWEEN a.lat - 0.226 AND a.lat + 0.226;
DELETE FROM ov_pair_tmp WHERE km > 25;

\echo
\echo ===========================================================
\echo 1. PAIRS OF NODES of one carrier and group, by distance apart, out to
\echo 25 km. The merge joins nodes closer than the minimum separation.
\echo ===========================================================
\echo
SELECT merge_group,
       count(*) FILTER (WHERE km < 0.867) AS under_0_867_km,
       count(*) FILTER (WHERE km >= 0.867 AND km < 2) AS km_0_867_to_2,
       count(*) FILTER (WHERE km >= 2 AND km < 5) AS km_2_to_5,
       count(*) FILTER (WHERE km >= 5 AND km < 10) AS km_5_to_10,
       count(*) FILTER (WHERE km >= 10) AS km_10_to_25
FROM ov_pair_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo Nodes with another node of the same carrier and group within 2 km and
\echo within 5 km, against all nodes.
\echo
SELECT n.merge_group, count(*) AS nodes,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM ov_pair_tmp p WHERE (p.a = n.node_id OR p.b = n.node_id) AND p.km < 2)) AS with_one_within_2_km,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM ov_pair_tmp p WHERE (p.a = n.node_id OR p.b = n.node_id) AND p.km < 5)) AS with_one_within_5_km
FROM ov_node_tmp n GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo 2. CARRIER ZCTAs in the sets of two or more nodes of one group, by the
\echo distance between the furthest two of those nodes.
\echo ===========================================================
\echo
WITH m AS (
    SELECT provider_id, merge_group, zcta, array_agg(node_id ORDER BY node_id) AS nodes
    FROM node_zcta_tbl GROUP BY 1, 2, 3 HAVING count(*) > 1),
s AS (
    SELECT m.merge_group, m.zcta, m.provider_id,
           (SELECT max(6371 * sqrt(pow(radians(y.lat - x.lat), 2) +
                    pow(radians(((y.lon - x.lon + 540) - floor((y.lon - x.lon + 540) / 360) * 360) - 180)
                        * cos(radians((x.lat + y.lat) / 2)), 2)))
            FROM ov_node_tmp x JOIN ov_node_tmp y ON y.node_id > x.node_id
            WHERE x.node_id = ANY (m.nodes) AND y.node_id = ANY (m.nodes)) AS span_km
    FROM m)
SELECT merge_group,
       CASE WHEN span_km < 2 THEN 'a. under 2 km' WHEN span_km < 5 THEN 'b. 2 to 5 km'
            WHEN span_km < 10 THEN 'c. 5 to 10 km' WHEN span_km < 25 THEN 'd. 10 to 25 km'
            ELSE 'e. 25 km or more' END AS nodes_apart,
       count(*) AS carrier_zctas
FROM s GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo ===========================================================
\echo 3. NODES THAT SERVE NO ZCTA, by the distance to the nearest node of the
\echo same carrier and group that serves one, with the step 6 ranges they
\echo hold. A range held by such a node targets no ZIP code.
\echo ===========================================================
\echo
WITH d AS (
    SELECT n.node_id, n.merge_group, n.basis, n.ranges,
           (SELECT min(p.km)
            FROM ov_pair_tmp p JOIN ov_node_tmp o ON o.node_id = CASE WHEN p.a = n.node_id THEN p.b ELSE p.a END
            WHERE (p.a = n.node_id OR p.b = n.node_id) AND o.serves_zip) AS km
    FROM ov_node_tmp n WHERE NOT n.serves_zip)
SELECT merge_group,
       CASE WHEN km IS NULL THEN 'e. none within 25 km' WHEN km < 2 THEN 'a. under 2 km'
            WHEN km < 5 THEN 'b. 2 to 5 km' WHEN km < 10 THEN 'c. 5 to 10 km'
            ELSE 'd. 10 to 25 km' END AS nearest_node_serving_a_zip,
       count(*) AS nodes, sum(ranges) AS ranges_held
FROM d GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The nodes that serve no ZCTA, by basis, against all nodes.
\echo
SELECT merge_group, basis, count(*) AS nodes,
       count(*) FILTER (WHERE NOT serves_zip) AS serve_no_zcta,
       sum(ranges) FILTER (WHERE NOT serves_zip) AS ranges_held
FROM ov_node_tmp GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo NODE OVERLAP MEASURE DONE

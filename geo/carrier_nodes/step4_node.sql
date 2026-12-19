-- ---------------------------------------------------------------------------
-- STEP 4 ON THE MERGED NODES. For every carrier, technology and tract in the
-- footprint, the nearest and second nearest headend or CO node of that
-- carrier in the matching merge group, measured from the tract centroid,
-- within 160.9344 km as the current step 4.
--
--   technology 10           the carrier's dsl nodes
--   technologies 40 and 50  the carrier's broadband nodes: cable, hybrid and
--                           fibre are one network (boris)
--   any other technology    no node, so the pair is unplaced
--
-- It writes step4_node_tbl only. step4_osm_tbl, the current step 4 built
-- from city-averaged sites, is untouched, and the report compares the two.
-- The distance is the one the current step 4 uses, so the two are
-- comparable and the step 5 prechecks recompute it exactly.
--
-- INFRASTRUCTURE NODES, boris 2026-12-04: with -v exclude_infrastructure=1
-- the nodes node_infra_decision.sql marks excluded, infrastructure and city
-- centroid nodes (boris 2026-12-05), are not searched; those
-- it keeps, the only node for some carrier ZCTA, are. It stops if that
-- table is from another merge. Without the variable every node is searched,
-- as the first pass of rerun_from_operator.sh needs.
--   psql -X -v exclude_infrastructure=1 -f /home/boris/geo/src/claude/geo/carrier_nodes/step4_node.sql
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('carrier_tract_ext_tbl'), ('census_tract_tbl'), ('headend_node_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Run carrier_node_merge.py first. Nothing was built.', missing;
    END IF;
    IF coalesce(obj_description(to_regclass('headend_node_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by carrier_node_merge.py.%' THEN
        RAISE EXCEPTION 'headend_node_tbl was not built by carrier_node_merge.py. Nothing was built.';
    END IF;
    IF to_regclass('step4_node_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('step4_node_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by step4_node.sql.%' THEN
        RAISE EXCEPTION 'step4_node_tbl exists and was not built by step4_node.sql. NOTHING WAS DROPPED.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE INDEX IF NOT EXISTS headend_node_pgl_ix ON headend_node_tbl (provider_id, merge_group, lat);
ANALYZE headend_node_tbl;

\if :{?exclude_infrastructure}
DO $infra$
BEGIN
    IF coalesce(obj_description(to_regclass('node_infra_decision_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by node_infra_decision.sql.%' THEN
        RAISE EXCEPTION 'exclude_infrastructure is set but node_infra_decision_tbl is missing or was not built by node_infra_decision.sql. Nothing was built.';
    END IF;
    IF EXISTS (SELECT 1 FROM node_infra_decision_tbl d WHERE d.merge_fingerprint IS DISTINCT FROM
               (SELECT md5(string_agg(n.node_id || ':' || n.provider_id || ':' || n.merge_group || ':' || n.lat || ':' || n.lon,
                                      ',' ORDER BY n.node_id)) FROM headend_node_tbl n)) THEN
        RAISE EXCEPTION 'node_infra_decision_tbl was built on another merge. Run steps 4, 5, 7 and 6 and node_infra_decision.sql again. Nothing was built.';
    END IF;
    RAISE NOTICE 'infrastructure and city centroid nodes excluded: %, kept: %',
        (SELECT count(*) FROM node_infra_decision_tbl WHERE decision = 'excluded'),
        (SELECT count(*) FROM node_infra_decision_tbl WHERE decision = 'kept');
END
$infra$;
CREATE TEMP TABLE s4_node_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.lat, n.lon FROM headend_node_tbl n
WHERE n.node_id NOT IN (SELECT node_id FROM node_infra_decision_tbl WHERE decision = 'excluded');
\set s4_note 'Infrastructure nodes excluded.'
\else
CREATE TEMP TABLE s4_node_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.lat, n.lon FROM headend_node_tbl n;
\set s4_note 'Every node searched.'
\endif
CREATE INDEX ON s4_node_tmp (provider_id, merge_group, lat);
ANALYZE s4_node_tmp;

\echo
\echo ===========================================================
\echo STEP 4 ON THE NODES. The current step 4 took two to four minutes.
\echo ===========================================================
\echo
BEGIN;
DROP TABLE IF EXISTS step4_node_tbl;
CREATE TABLE step4_node_tbl AS
WITH p AS (
    SELECT ct.provider_id, ct.technology, ct.tract_geoid, ct.footprint_source,
           t.state_usps, t.lat, t.lon,
           CASE WHEN ct.technology = 10 THEN 'dsl'
                WHEN ct.technology IN (40, 50) THEN 'broadband' END AS merge_group
    FROM carrier_tract_ext_tbl ct
    JOIN census_tract_tbl t ON t.tract_geoid = ct.tract_geoid
    WHERE t.lat IS NOT NULL AND t.lon IS NOT NULL)
SELECT p.provider_id, p.technology, p.tract_geoid, p.state_usps, p.footprint_source,
       p.merge_group, n1.node_id, n1.km AS nearest_km,
       n2.node_id AS second_node_id, n2.km AS second_km
FROM p
LEFT JOIN LATERAL (
    SELECT q.node_id, q.km FROM (
        SELECT n.node_id,
               6371 * sqrt(pow(radians(n.lat - p.lat), 2) +
                 pow(radians(((n.lon - p.lon + 540) -
                   floor((n.lon - p.lon + 540) / 360) * 360) - 180)
                 * cos(radians(p.lat)), 2)) AS km
        FROM s4_node_tmp n
        WHERE n.provider_id = p.provider_id AND n.merge_group = p.merge_group
          AND n.lat BETWEEN p.lat - 1.4474 AND p.lat + 1.4474) q
    WHERE q.km <= 160.9344 ORDER BY q.km, q.node_id LIMIT 1) n1 ON true
LEFT JOIN LATERAL (
    SELECT q.node_id, q.km FROM (
        SELECT n.node_id,
               6371 * sqrt(pow(radians(n.lat - p.lat), 2) +
                 pow(radians(((n.lon - p.lon + 540) -
                   floor((n.lon - p.lon + 540) / 360) * 360) - 180)
                 * cos(radians(p.lat)), 2)) AS km
        FROM s4_node_tmp n
        WHERE n.provider_id = p.provider_id AND n.merge_group = p.merge_group
          AND n.node_id <> n1.node_id
          AND n.lat BETWEEN p.lat - 1.4474 AND p.lat + 1.4474) q
    WHERE q.km <= 160.9344 ORDER BY q.km, q.node_id LIMIT 1) n2 ON true;

CREATE INDEX s4n_key_ix ON step4_node_tbl (provider_id, technology, tract_geoid);
SELECT 'Step 4 on the merged headend and CO nodes: per footprint pair, the nearest and second nearest node of the carrier in the matching merge group, within 160.9344 km of the tract centroid. ' || :'s4_note' || ' Built by step4_node.sql.' AS s4_comment \gset
COMMENT ON TABLE step4_node_tbl IS :'s4_comment';
COMMIT;
ANALYZE step4_node_tbl;

\echo
\echo ===========================================================
\echo THE NEW STEP 4 AGAINST THE CURRENT ONE, step4_osm_tbl.
\echo ===========================================================
\echo
SELECT 'a. current, step4_osm_tbl' AS build, count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km))::numeric, 1) AS median_km,
       round((percentile_cont(0.9) WITHIN GROUP (ORDER BY nearest_km))::numeric, 1) AS p90_km
FROM step4_osm_tbl
UNION ALL
SELECT 'b. nodes, step4_node_tbl', count(*), count(*) FILTER (WHERE nearest_km IS NULL),
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km))::numeric, 1),
       round((percentile_cont(0.9) WITHIN GROUP (ORDER BY nearest_km))::numeric, 1)
FROM step4_node_tbl
ORDER BY 1;

\echo
\echo Pair by pair, by technology. lost is placed before and unplaced now;
\echo gained the reverse. nearer and further compare the nearest distance.
\echo
SELECT n.technology,
       count(*) AS pairs,
       count(*) FILTER (WHERE o.nearest_km IS NOT NULL AND n.nearest_km IS NULL) AS lost,
       count(*) FILTER (WHERE o.nearest_km IS NULL AND n.nearest_km IS NOT NULL) AS gained,
       count(*) FILTER (WHERE n.nearest_km < o.nearest_km - 1) AS nearer_by_1km,
       count(*) FILTER (WHERE n.nearest_km > o.nearest_km + 1) AS further_by_1km,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY n.nearest_km - o.nearest_km))::numeric, 2)
         AS median_change_km
FROM step4_node_tbl n
LEFT JOIN step4_osm_tbl o
  ON o.provider_id = n.provider_id AND o.technology = n.technology
 AND o.tract_geoid = n.tract_geoid
GROUP BY n.technology ORDER BY n.technology;

\echo
\echo The 15 carriers losing the most placed pairs.
\echo
SELECT n.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = n.provider_id) AS a_brand,
       count(*) FILTER (WHERE o.nearest_km IS NOT NULL AND n.nearest_km IS NULL) AS lost,
       count(*) FILTER (WHERE o.nearest_km IS NULL AND n.nearest_km IS NOT NULL) AS gained,
       count(*) AS pairs
FROM step4_node_tbl n
LEFT JOIN step4_osm_tbl o
  ON o.provider_id = n.provider_id AND o.technology = n.technology
 AND o.tract_geoid = n.tract_geoid
GROUP BY n.provider_id
HAVING count(*) FILTER (WHERE o.nearest_km IS NOT NULL AND n.nearest_km IS NULL) > 0
ORDER BY 3 DESC, 1 LIMIT 15;

\echo
\echo The nodes the new step 4 uses, by basis.
\echo
SELECT hn.merge_group, hn.basis, count(DISTINCT s.node_id) AS nodes_used,
       count(*) AS pairs_nearest
FROM step4_node_tbl s JOIN headend_node_tbl hn ON hn.node_id = s.node_id
GROUP BY 1, 2 ORDER BY 1, 2;

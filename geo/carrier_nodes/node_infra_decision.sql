-- ---------------------------------------------------------------------------
-- WHICH INFRASTRUCTURE AND CITY CENTROID NODES STEPS 4 AND 5 MAY STILL USE.
--
-- boris 2026-12-05: city centroid nodes (the merge, ruling 2 b) are treated
-- as infrastructure nodes are: excluded from steps 4 and 5 unless they alone
-- serve some carrier ZCTA. kind says which a node is.
--
-- boris 2026-12-04: "include infrastructure nodes the removal of which would
-- leave carrier ZCTAs without a node among the nodes considered in the
-- search for the ZCTA's serving node. Many devices at a node are invisible
-- or otherwise missing from ITDK." So an infrastructure node (node_role_tbl,
-- ruling 3) is EXCLUDED from steps 4 and 5, unless removing it would leave a
-- carrier ZCTA with no node, in which case it is KEPT as a candidate.
--
-- How a lost carrier ZCTA is found, from the run before the exclusion: each
-- tract pair step 5 gave an infrastructure node looks for the nearest node of
-- its carrier and merge group that is neither kind, within 160.9344 km
-- of the tract centroid, as step 4 searches. A pair with none would be
-- unplaced. A carrier ZCTA is lost when every placed pair of that carrier and
-- group with land in it would be unplaced. Every infrastructure node holding
-- such a pair is kept. This is the measure in node_role_measure.sql; step 5
-- weighs connected nodes as well, which is not repeated here.
--
-- WRITES node_infra_decision_tbl, one row per infrastructure or city centroid
-- node, and node_pass1_carrier_zcta_tbl, the carrier ZCTAs of the first pass
-- for pipeline_result_checks.sql to compare with the second. The first has
-- a fingerprint of headend_node_tbl so that step 4 and step 5 refuse it after
-- the merge is rerun. Run after step 6 of the first pass and before
--   psql -X -v exclude_infrastructure=1 -f .../step4_node.sql
--   python3 .../step5_node_assign.py --exclude-infrastructure
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/node_infra_decision.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('headend_node_tbl', 'carrier_node_merge.py'), ('node_role_tbl', 'step6_ip_node.sql'),
                 ('node_zcta_tbl', 'step7_node_zcta.sql'), ('step5_node_site_tbl', 'step5_node_assign.py'), ('tract_zcta_tbl', 'step7_tract_zcta.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was built.', bad;
    END IF;
    IF coalesce(obj_description(to_regclass('step5_node_site_tbl'), 'pg_class'), '') LIKE '%Infrastructure nodes excluded.%' THEN
        RAISE EXCEPTION 'step5_node_site_tbl was built with the infrastructure nodes excluded, so it cannot say which ZCTAs they alone serve. Run step4_node.sql and step5_node_assign.py without the exclusion first. Nothing was built.';
    END IF;
    IF EXISTS (SELECT 1 FROM node_role_tbl r WHERE NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = r.node_id))
       OR EXISTS (SELECT 1 FROM headend_node_tbl n WHERE NOT EXISTS (SELECT 1 FROM node_role_tbl r WHERE r.node_id = n.node_id)) THEN
        RAISE EXCEPTION 'node_role_tbl is from another merge than headend_node_tbl. Rerun step6_ip_node.sql. Nothing was built.';
    END IF;
    IF to_regclass('census_tract_tbl') IS NULL THEN
        RAISE EXCEPTION 'census_tract_tbl is missing. Nothing was built.';
    END IF;
    SELECT string_agg(v.t, ', ') INTO bad
    FROM (VALUES ('node_infra_decision_tbl'), ('node_pass1_carrier_zcta_tbl')) AS v(t)
    WHERE to_regclass(v.t) IS NOT NULL
      AND coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by node_infra_decision.sql.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these exist and were not built by node_infra_decision.sql: %. NOTHING WAS DROPPED.', bad;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE ni_cand_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group,
       CASE WHEN n.basis = 'city centroid' THEN 'city centroid' ELSE 'infrastructure' END AS kind
FROM headend_node_tbl n JOIN node_role_tbl r ON r.node_id = n.node_id
WHERE r.role = 'infrastructure' OR n.basis = 'city centroid';
ALTER TABLE ni_cand_tmp ADD PRIMARY KEY (node_id);

CREATE TEMP TABLE ni_pair_tmp AS
SELECT s.provider_id, s.technology, s.tract_geoid, s.node_id, s.merge_group, t.lat, t.lon
FROM step5_node_site_tbl s
JOIN ni_cand_tmp c ON c.node_id = s.node_id
JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid;

CREATE TEMP TABLE ni_other_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.lat, n.lon
FROM headend_node_tbl n WHERE n.node_id NOT IN (SELECT node_id FROM ni_cand_tmp);
CREATE INDEX ON ni_other_tmp (provider_id, merge_group, lat);
ANALYZE ni_other_tmp;

CREATE TEMP TABLE ni_unplaced_tmp AS
SELECT p.provider_id, p.technology, p.tract_geoid, p.node_id, p.merge_group
FROM ni_pair_tmp p
WHERE NOT EXISTS (
    SELECT 1 FROM ni_other_tmp o
    WHERE o.provider_id = p.provider_id AND o.merge_group = p.merge_group
      AND o.lat BETWEEN p.lat - 1.4474 AND p.lat + 1.4474
      AND 6371 * sqrt(pow(radians(o.lat - p.lat), 2) +
            pow(radians(((o.lon - p.lon + 540) - floor((o.lon - p.lon + 540) / 360) * 360) - 180)
                * cos(radians(p.lat)), 2)) <= 160.9344);
ALTER TABLE ni_unplaced_tmp ADD PRIMARY KEY (provider_id, technology, tract_geoid);
ANALYZE ni_unplaced_tmp;

CREATE TEMP TABLE ni_lost_tmp AS
SELECT s.provider_id, s.merge_group, z.zcta
FROM step5_node_site_tbl s
JOIN tract_zcta_tbl z ON z.tract_geoid = s.tract_geoid AND z.arealand_part > 0
LEFT JOIN ni_unplaced_tmp u ON u.provider_id = s.provider_id AND u.technology = s.technology
                           AND u.tract_geoid = s.tract_geoid
WHERE s.node_id IS NOT NULL AND s.provider_id IN (SELECT provider_id FROM ni_unplaced_tmp)
GROUP BY 1, 2, 3
HAVING bool_and(u.provider_id IS NOT NULL);

CREATE TEMP TABLE ni_keep_tmp AS
SELECT u.node_id, count(DISTINCT l.zcta) AS lost_zctas
FROM ni_unplaced_tmp u
JOIN tract_zcta_tbl z ON z.tract_geoid = u.tract_geoid AND z.arealand_part > 0
JOIN ni_lost_tmp l ON l.provider_id = u.provider_id AND l.merge_group = u.merge_group AND l.zcta = z.zcta
GROUP BY u.node_id;

BEGIN;
DROP TABLE IF EXISTS node_infra_decision_tbl;
DROP TABLE IF EXISTS node_pass1_carrier_zcta_tbl;
CREATE TABLE node_pass1_carrier_zcta_tbl AS
SELECT DISTINCT provider_id, merge_group, zcta FROM node_zcta_tbl;
ALTER TABLE node_pass1_carrier_zcta_tbl ADD PRIMARY KEY (provider_id, merge_group, zcta);
COMMENT ON TABLE node_pass1_carrier_zcta_tbl IS
'The carrier ZCTAs of node_zcta_tbl in the first pass, before nodes are excluded from steps 4 and 5, for pipeline_result_checks.sql. Built by node_infra_decision.sql.';
CREATE TABLE node_infra_decision_tbl AS
SELECT r.node_id, r.provider_id, r.merge_group, r.kind,
       CASE WHEN k.node_id IS NOT NULL THEN 'kept' ELSE 'excluded' END AS decision,
       coalesce(k.lost_zctas, 0)::integer AS carrier_zctas_it_alone_serves,
       (SELECT md5(string_agg(n.node_id || ':' || n.provider_id || ':' || n.merge_group || ':' || n.lat || ':' || n.lon,
                              ',' ORDER BY n.node_id)) FROM headend_node_tbl n) AS merge_fingerprint
FROM ni_cand_tmp r
LEFT JOIN ni_keep_tmp k ON k.node_id = r.node_id;
ALTER TABLE node_infra_decision_tbl ADD PRIMARY KEY (node_id);
COMMENT ON TABLE node_infra_decision_tbl IS
'Each infrastructure node of node_role_tbl and each city centroid node of the merge (kind): excluded from steps 4 and 5, or kept because removing it would leave carrier ZCTAs with no node (boris 2026-12-04, 2026-12-05). merge_fingerprint is of headend_node_tbl when this was built. Built by node_infra_decision.sql.';
COMMIT;

\echo
\echo ===========================================================
\echo INFRASTRUCTURE AND CITY CENTROID NODES, excluded from steps 4 and 5 or kept.
\echo ===========================================================
\echo
SELECT d.merge_group, d.kind, d.decision, count(*) AS nodes, sum(d.carrier_zctas_it_alone_serves) AS carrier_zctas_kept_served,
       coalesce(sum(c.pairs), 0) AS tract_pairs
FROM node_infra_decision_tbl d
LEFT JOIN (SELECT node_id, count(*) AS pairs FROM ni_pair_tmp GROUP BY 1) c ON c.node_id = d.node_id
GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

\echo
\echo NODE INFRA DECISION DONE

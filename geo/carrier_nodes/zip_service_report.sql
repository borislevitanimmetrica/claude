-- ---------------------------------------------------------------------------
-- SERVED AND UNSERVED ZIPs, per carrier and over all carriers. boris
-- 2026-12-08: "Also track served and unserved ZIPs." "Unserved means
-- unserved per carrier." A residential ZIP is a ZCTA with any permanent
-- settlement, and BDC locations imply settlement; airport ZIPs need no
-- special handling, "the absence of ZCTA resolves the problem."
--
-- DEFINITIONS, mine where not boris's:
--   carrier ZCTA  a carrier and a ZCTA where the carrier files wireline
--                 service, technology 10, 40 or 50, in a tract with land in
--                 the ZCTA: a pair of step5_node_site_tbl, which holds every
--                 footprint pair of step 4, and tract_zcta_tbl with
--                 arealand_part above 0, as step 7 joins them
--   served        a node of the carrier serves the ZCTA in node_zcta_tbl,
--                 the second pass of step 7, either merge group
--   unserved      a carrier ZCTA no node of the carrier serves. Step 5 gives
--                 every pair with a step 4 node one, so an unserved carrier
--                 ZCTA is one where no node of the carrier in the matching
--                 merge group lies within 160.9344 km of the tract centroids
--   nearest node  for an unserved carrier ZCTA, the nearest node of the
--                 carrier in the matching merge group, without a distance
--                 limit, from the centroid of its tract with most land in
--                 the ZCTA; the nodes node_infra_decision.sql excluded are
--                 not searched, as in the second pass of step 4. The
--                 distance is step 4's, the longitude scaled by the cosine
--                 of the tract latitude: with the mean latitude 7 carrier
--                 ZCTAs at 160.7 to 160.9 km fell on the other side of the
--                 160.9344 km limit (boris's run of 2026-12-19)
-- Single-building ZIPs with no ZCTA are not counted: they are not
-- residential by boris's definition.
--
-- WRITES, its own tables only:
--   zip_service_tbl          one row per carrier ZCTA, replaced each run
--   zip_service_history_tbl  one row per run, APPENDED and never dropped,
--                            so the effect of a change, such as step d's
--                            sites, can be read across runs
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/zip_service_report.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('step5_node_site_tbl', 'step5_node_assign.py'), ('node_zcta_tbl', 'step7_node_zcta.sql'),
                 ('tract_zcta_tbl', 'step7_tract_zcta.sql'), ('headend_node_tbl', 'carrier_node_merge.py'),
                 ('node_infra_decision_tbl', 'node_infra_decision.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was built.', bad;
    END IF;
    SELECT string_agg(v.t || '.' || v.c, ', ') INTO bad
    FROM (VALUES ('census_tract_tbl', 'tract_geoid'), ('census_tract_tbl', 'lat'), ('census_tract_tbl', 'lon'),
                 ('bdc_carrier_tbl', 'provider_id'), ('bdc_carrier_tbl', 'brand_name')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i WHERE i.table_schema = current_schema()
                      AND i.table_name = v.t AND i.column_name = v.c);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was built.', bad;
    END IF;
    SELECT string_agg(c.relname, ', ') INTO bad
    FROM pg_class c JOIN pg_namespace s ON s.oid = c.relnamespace AND s.nspname = current_schema()
    WHERE c.relname IN ('zip_service_tbl', 'zip_service_history_tbl')
      AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE '%Built by zip_service_report.sql.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these tables exist and were not built by zip_service_report.sql: %. NOTHING WAS DROPPED.', bad;
    END IF;
END
$precheck$;

CREATE TEMP TABLE zs_pair_tmp AS
SELECT DISTINCT s.provider_id, s.merge_group, z.zcta, s.tract_geoid, z.arealand_part
FROM step5_node_site_tbl s
JOIN tract_zcta_tbl z ON z.tract_geoid = s.tract_geoid AND z.arealand_part > 0
WHERE s.technology IN (10, 40, 50) AND s.merge_group IS NOT NULL;
ANALYZE zs_pair_tmp;

CREATE TEMP TABLE zs_served_tmp AS
SELECT provider_id, zcta, array_agg(DISTINCT node_id ORDER BY node_id) AS nodes
FROM node_zcta_tbl GROUP BY 1, 2;
ALTER TABLE zs_served_tmp ADD PRIMARY KEY (provider_id, zcta);

CREATE TEMP TABLE zs_carrier_tmp AS
SELECT p.provider_id, p.zcta, string_agg(DISTINCT p.merge_group, ' ' ORDER BY p.merge_group) AS merge_groups,
       count(DISTINCT p.tract_geoid)::integer AS tracts, s.nodes
FROM zs_pair_tmp p
LEFT JOIN zs_served_tmp s ON s.provider_id = p.provider_id AND s.zcta = p.zcta
GROUP BY p.provider_id, p.zcta, s.nodes;
ALTER TABLE zs_carrier_tmp ADD PRIMARY KEY (provider_id, zcta);

-- The point of each unserved carrier ZCTA and merge group: the centroid of
-- its tract with most land in the ZCTA, ties to the lower tract id.
CREATE TEMP TABLE zs_point_tmp AS
SELECT DISTINCT ON (p.provider_id, p.merge_group, p.zcta) p.provider_id, p.merge_group, p.zcta, t.lat, t.lon
FROM zs_pair_tmp p
JOIN zs_carrier_tmp c ON c.provider_id = p.provider_id AND c.zcta = p.zcta AND c.nodes IS NULL
JOIN census_tract_tbl t ON t.tract_geoid = p.tract_geoid
WHERE t.lat IS NOT NULL AND t.lon IS NOT NULL
ORDER BY p.provider_id, p.merge_group, p.zcta, p.arealand_part DESC, p.tract_geoid;

CREATE TEMP TABLE zs_node_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.lat, n.lon FROM headend_node_tbl n
WHERE n.node_id NOT IN (SELECT node_id FROM node_infra_decision_tbl WHERE decision = 'excluded');
CREATE INDEX ON zs_node_tmp (provider_id, merge_group);
ANALYZE zs_node_tmp;

CREATE TEMP TABLE zs_near_tmp AS
SELECT DISTINCT ON (x.provider_id, x.zcta) x.provider_id, x.zcta, x.node_id, x.km
FROM (SELECT p.provider_id, p.zcta, q.node_id, q.km
      FROM zs_point_tmp p
      JOIN LATERAL (
          SELECT n.node_id,
                 6371 * sqrt(pow(radians(n.lat - p.lat), 2) +
                   pow(radians(((n.lon - p.lon + 540) - floor((n.lon - p.lon + 540) / 360) * 360) - 180)
                       * cos(radians(p.lat)), 2)) AS km
          FROM zs_node_tmp n
          WHERE n.provider_id = p.provider_id AND n.merge_group = p.merge_group
          ORDER BY 2, 1 LIMIT 1) q ON true) x
ORDER BY x.provider_id, x.zcta, x.km, x.node_id;
ALTER TABLE zs_near_tmp ADD PRIMARY KEY (provider_id, zcta);

BEGIN;
DROP TABLE IF EXISTS zip_service_tbl;
CREATE TABLE zip_service_tbl AS
SELECT c.provider_id, c.zcta, c.merge_groups, c.tracts, c.nodes IS NOT NULL AS served,
       c.nodes AS serving_nodes, n.node_id AS nearest_node_id, round(n.km::numeric, 1) AS nearest_km
FROM zs_carrier_tmp c
LEFT JOIN zs_near_tmp n ON n.provider_id = c.provider_id AND n.zcta = c.zcta AND c.nodes IS NULL;
ALTER TABLE zip_service_tbl ADD PRIMARY KEY (provider_id, zcta);
ALTER TABLE zip_service_tbl ADD CHECK (served = (serving_nodes IS NOT NULL));
ALTER TABLE zip_service_tbl ADD CHECK (NOT served OR nearest_node_id IS NULL);
COMMENT ON TABLE zip_service_tbl IS
'One row per carrier ZCTA: a carrier and a ZCTA where it files wireline service (10, 40, 50) in a tract with land in it. served when a node of the carrier serves it in node_zcta_tbl; else the nearest node of the carrier in the matching merge group, no distance limit, excluded nodes not searched. Built by zip_service_report.sql.';

CREATE TABLE IF NOT EXISTS zip_service_history_tbl (
    run_at              timestamptz PRIMARY KEY DEFAULT clock_timestamp(),
    carriers            integer NOT NULL,
    carrier_zctas       integer NOT NULL,
    served              integer NOT NULL,
    unserved            integer NOT NULL,
    zctas               integer NOT NULL,
    zctas_some_carrier_serves integer NOT NULL,
    zctas_no_carrier_serves   integer NOT NULL,
    nodes               integer NOT NULL,
    llm_headend_sites   integer);
COMMENT ON TABLE zip_service_history_tbl IS
'One row per run of zip_service_report.sql, appended, never dropped: the served and unserved carrier ZCTAs and ZCTAs at that run. llm_headend_sites is the step d sites in headend_llm_site_tbl, NULL when absent. Built by zip_service_report.sql.';
INSERT INTO zip_service_history_tbl (carriers, carrier_zctas, served, unserved, zctas, zctas_some_carrier_serves,
                                     zctas_no_carrier_serves, nodes, llm_headend_sites)
SELECT (SELECT count(DISTINCT provider_id) FROM zip_service_tbl), (SELECT count(*) FROM zip_service_tbl),
       (SELECT count(*) FROM zip_service_tbl WHERE served), (SELECT count(*) FROM zip_service_tbl WHERE NOT served),
       count(*), count(*) FILTER (WHERE any_served), count(*) FILTER (WHERE NOT any_served),
       (SELECT count(*) FROM headend_node_tbl), NULL
FROM (SELECT zcta, bool_or(served) AS any_served FROM zip_service_tbl GROUP BY zcta) z;
COMMIT;

DO $llm$
BEGIN
    IF coalesce(obj_description(to_regclass('headend_llm_site_tbl'), 'pg_class'), '') LIKE '%Built by headend_llm_find.py.%' THEN
        EXECUTE 'UPDATE zip_service_history_tbl SET llm_headend_sites = (SELECT count(DISTINCT site_id) FROM headend_llm_site_tbl)
                 WHERE run_at = (SELECT max(run_at) FROM zip_service_history_tbl)';
    END IF;
END
$llm$;

\echo
\echo ===========================================================
\echo SERVED AND UNSERVED ZIPs. A carrier ZCTA is a carrier and a ZCTA where it
\echo files wireline service; served when a node of the carrier serves it.
\echo ===========================================================
\echo
\echo Over all carriers. A ZCTA counts as served when any carrier serves it.
\echo
SELECT count(DISTINCT provider_id) AS carriers, count(*) AS carrier_zctas,
       count(*) FILTER (WHERE served) AS served, count(*) FILTER (WHERE NOT served) AS unserved,
       round(100.0 * count(*) FILTER (WHERE served) / greatest(count(*), 1), 1) AS pct_served,
       (SELECT count(DISTINCT zcta) FROM zip_service_tbl) AS zctas,
       (SELECT count(DISTINCT zcta) FROM zip_service_tbl WHERE served) AS zctas_some_carrier_serves,
       (SELECT count(*) FROM (SELECT zcta FROM zip_service_tbl GROUP BY zcta HAVING NOT bool_or(served)) q) AS zctas_no_carrier_serves
FROM zip_service_tbl;

\echo
\echo Per carrier, the 40 with most unserved ZCTAs. nearest_km is of the unserved
\echo ones, from the nearest node of the carrier, no distance limit.
\echo
SELECT z.provider_id, b.a_brand, count(*) AS carrier_zctas, count(*) FILTER (WHERE z.served) AS served,
       count(*) FILTER (WHERE NOT z.served) AS unserved,
       round(100.0 * count(*) FILTER (WHERE z.served) / count(*), 1) AS pct_served,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY z.nearest_km)::numeric, 0) AS median_nearest_km,
       count(*) FILTER (WHERE NOT z.served AND z.nearest_node_id IS NULL) AS unserved_no_node_at_all
FROM zip_service_tbl z
LEFT JOIN (SELECT provider_id, min(brand_name) AS a_brand FROM bdc_carrier_tbl GROUP BY 1) b ON b.provider_id = z.provider_id
GROUP BY z.provider_id, b.a_brand
ORDER BY 5 DESC, 1 LIMIT 40;

\echo
\echo Unserved carrier ZCTAs by the distance to the nearest node of the carrier.
\echo
SELECT CASE WHEN nearest_node_id IS NULL THEN 'e. the carrier has no node in that merge group'
            WHEN nearest_km <= 160.9 THEN 'a. within 160.9 km, not expected: step 5 should have served it'
            WHEN nearest_km <= 250 THEN 'b. 161 to 250 km'
            WHEN nearest_km <= 500 THEN 'c. 250 to 500 km'
            ELSE 'd. over 500 km' END AS nearest_node, count(*) AS carrier_zctas, count(DISTINCT provider_id) AS carriers
FROM zip_service_tbl WHERE NOT served GROUP BY 1 ORDER BY 1;

\echo
\echo The last 10 runs, from zip_service_history_tbl.
\echo
SELECT to_char(run_at, 'YYYY-MM-DD HH24:MI') AS run_at, carriers, carrier_zctas, served, unserved, zctas,
       zctas_some_carrier_serves, zctas_no_carrier_serves, nodes, llm_headend_sites
FROM zip_service_history_tbl ORDER BY run_at DESC LIMIT 10;

\echo
\echo ZIP SERVICE REPORT DONE: zip_service_tbl rebuilt and a row added to zip_service_history_tbl.

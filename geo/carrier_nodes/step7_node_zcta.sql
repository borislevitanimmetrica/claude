-- ---------------------------------------------------------------------------
-- STEP 7, PART 2: the ZIP codes each headend or CO node serves, as a SET.
--
-- boris: a ZIP is served by a carrier from its node. There are no shares or
-- proportions: the IP addresses at a node target every ZIP that node serves.
--
-- From step 5 on the nodes, step5_node_site_tbl, every placed pair, carrier,
-- technology and tract, has one node. The node serves every ZCTA its tracts
-- have land in, from tract_zcta_tbl. A tract part with no land, water only,
-- does not make the node serve that ZCTA.
--
--   node_zcta_tbl   one row per node and ZCTA it serves: the carrier, the
--                   merge group, the technologies and the number of tracts
--                   that put the ZCTA in the node's set
--
-- A ZCTA can be in the sets of several nodes of one carrier, because step 5
-- assigns per tract and one ZCTA spans several tracts. The report counts it.
--
-- A ZCTA is the Census approximation of a ZIP Code. Building ZIPs with no
-- ZCTA, boris 2026-12-04, "Build it": a single-building ZIP such as 10118
-- has no ZCTA but sits on TIGER address ranges, and zip_building_tract_2025.sql
-- gives the tracts those ranges lie in. A node serves such a ZIP when a
-- tract assigned to it in step 5 holds one of its range points. So:
--
--   node_zip_tbl    one row per node and ZIP it serves: every row of
--                   node_zcta_tbl as zip_kind 'ZCTA', and the building ZIPs
--                   with no ZCTA as zip_kind 'single-building ZIP'. This is the
--                   ZIP set of a node; node_zcta_tbl is kept as it was for
--                   the files that read ZCTAs.
--
-- P.O. box ZIPs are on no address range, so they are on neither list. The
-- few single-building ZIPs on no TIGER range (zip_building_knowledge.sql)
-- have no tract and get no node; the report counts them.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir zip_building_tract_2025.sql
\ir zip_building_knowledge.sql

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step5_node_site_tbl'), ('tract_zcta_tbl'), ('headend_node_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was built.', missing;
    END IF;
    IF coalesce(obj_description(to_regclass('step5_node_site_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by step5_node_assign.py.%' THEN
        RAISE EXCEPTION 'step5_node_site_tbl was not built by step5_node_assign.py. Nothing was built.';
    END IF;
    IF coalesce(obj_description(to_regclass('tract_zcta_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by step7_tract_zcta.sql.%' THEN
        RAISE EXCEPTION 'tract_zcta_tbl was not built by step7_tract_zcta.sql. Nothing was built.';
    END IF;
    IF to_regclass('node_zcta_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('node_zcta_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by step7_node_zcta.sql.%' THEN
        RAISE EXCEPTION 'node_zcta_tbl exists and was not built by step7_node_zcta.sql. NOTHING WAS DROPPED.';
    END IF;
    IF to_regclass('node_zip_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('node_zip_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by step7_node_zcta.sql.%' THEN
        RAISE EXCEPTION 'node_zip_tbl exists and was not built by step7_node_zcta.sql. NOTHING WAS DROPPED.';
    END IF;
    IF EXISTS (SELECT 1 FROM step5_node_site_tbl s
               WHERE s.node_id IS NOT NULL
                 AND NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = s.node_id)) THEN
        RAISE EXCEPTION 'step5_node_site_tbl names nodes that headend_node_tbl does not hold, so it is from an older merge. Rerun step 4 and step 5 on the nodes. Nothing was built.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

BEGIN;
DROP TABLE IF EXISTS node_zcta_tbl;
CREATE TABLE node_zcta_tbl AS
SELECT s.node_id, n.provider_id, n.merge_group, z.zcta,
       array_agg(DISTINCT s.technology ORDER BY s.technology) AS technologies,
       count(DISTINCT s.tract_geoid)::integer AS tracts
FROM step5_node_site_tbl s
JOIN headend_node_tbl n ON n.node_id = s.node_id
JOIN tract_zcta_tbl z ON z.tract_geoid = s.tract_geoid AND z.arealand_part > 0
WHERE s.node_id IS NOT NULL
GROUP BY s.node_id, n.provider_id, n.merge_group, z.zcta;
ALTER TABLE node_zcta_tbl ADD PRIMARY KEY (node_id, zcta);
CREATE INDEX node_zcta_zcta_ix ON node_zcta_tbl (zcta);
COMMENT ON TABLE node_zcta_tbl IS
'The set of ZCTAs each headend or CO node serves: every ZCTA a tract assigned to the node in step 5 has land in. No shares. Built by step7_node_zcta.sql.';
DROP TABLE IF EXISTS node_zip_tbl;
CREATE TABLE node_zip_tbl AS
SELECT node_id, provider_id, merge_group, zcta AS zip, 'ZCTA'::text AS zip_kind, technologies, tracts
FROM node_zcta_tbl
UNION ALL
SELECT s.node_id, n.provider_id, n.merge_group, b.zip, 'single-building ZIP',
       array_agg(DISTINCT s.technology ORDER BY s.technology),
       count(DISTINCT s.tract_geoid)::integer
FROM step5_node_site_tbl s
JOIN headend_node_tbl n ON n.node_id = s.node_id
JOIN zip_building_tract_tmp b ON b.tract_geoid = s.tract_geoid
WHERE s.node_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM tract_zcta_tbl z WHERE z.zcta = b.zip)
GROUP BY s.node_id, n.provider_id, n.merge_group, b.zip;
ALTER TABLE node_zip_tbl ADD PRIMARY KEY (node_id, zip);
CREATE INDEX node_zip_zip_ix ON node_zip_tbl (zip);
COMMENT ON TABLE node_zip_tbl IS
'The set of ZIP codes each headend or CO node serves: its ZCTAs from node_zcta_tbl, and the single-building ZIPs with no ZCTA whose TIGER address ranges lie in a tract assigned to the node in step 5 (zip_kind). No shares. Built by step7_node_zcta.sql.';
COMMIT;
ANALYZE node_zcta_tbl;
ANALYZE node_zip_tbl;

\echo
\echo ===========================================================
\echo BUILDING ZIPS WITH NO ZCTA, served through their tracts.
\echo ===========================================================
\echo
SELECT (SELECT count(DISTINCT zip) FROM zip_building_tract_tmp) AS building_zips_located,
       (SELECT count(DISTINCT b.zip) FROM zip_building_tract_tmp b
        WHERE NOT EXISTS (SELECT 1 FROM tract_zcta_tbl t WHERE t.tract_geoid = b.tract_geoid)) AS in_a_tract_unknown_here,
       (SELECT count(DISTINCT zip) FROM node_zip_tbl WHERE zip_kind = 'single-building ZIP') AS served_by_a_node,
       (SELECT count(*) FROM node_zip_tbl WHERE zip_kind = 'single-building ZIP') AS node_rows,
       (SELECT count(*) FROM zip_building_knowledge_tmp k
        WHERE NOT EXISTS (SELECT 1 FROM zip_building_tract_tmp b WHERE b.zip = k.zip)) AS known_buildings_without_a_tract;

\echo
\echo The 20 single-building ZIPs served by the most nodes, with their carriers.
\echo
SELECT zip, count(*) AS nodes, count(DISTINCT provider_id) AS carriers,
       string_agg(DISTINCT merge_group, ', ') AS groups
FROM node_zip_tbl WHERE zip_kind = 'single-building ZIP'
GROUP BY zip ORDER BY 2 DESC, 1 LIMIT 20;

\echo
\echo ===========================================================
\echo NODES AND THE ZIP CODES THEY SERVE.
\echo ===========================================================
\echo
SELECT count(DISTINCT node_id) AS nodes_with_zctas,
       (SELECT count(DISTINCT node_id) FROM node_zip_tbl) AS nodes_with_zips,
       (SELECT count(DISTINCT node_id) FROM step5_node_site_tbl WHERE node_id IS NOT NULL) AS nodes_used_by_step5,
       count(DISTINCT zcta) AS zctas,
       count(DISTINCT (provider_id, zcta)) AS carrier_zctas,
       count(*) AS node_zcta_rows
FROM node_zcta_tbl;

\echo
\echo How many ZCTAs a node serves.
\echo
SELECT merge_group,
       CASE WHEN n = 1 THEN 'a. 1' WHEN n <= 3 THEN 'b. 2 to 3' WHEN n <= 10 THEN 'c. 4 to 10'
            WHEN n <= 30 THEN 'd. 11 to 30' ELSE 'e. over 30' END AS zctas_per_node,
       count(*) AS nodes
FROM (SELECT node_id, merge_group, count(*) AS n FROM node_zcta_tbl GROUP BY 1, 2) t
GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo A carrier ZCTA in the sets of more than one node of the same merge
\echo group, because its tracts went to different nodes in step 5.
\echo
SELECT merge_group,
       CASE WHEN n = 1 THEN 'a. one node' WHEN n = 2 THEN 'b. two nodes' ELSE 'c. three or more' END AS nodes_per_carrier_zcta,
       count(*) AS carrier_zctas
FROM (SELECT provider_id, merge_group, zcta, count(*) AS n FROM node_zcta_tbl GROUP BY 1, 2, 3) t
GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo Memberships carried only by small parts of tracts: the largest share
\echo of a member tract land that lies in the ZCTA. A tract that touches a
\echo ZCTA with a sliver of land still puts it in the node set.
\echo
WITH m AS (
    SELECT s.node_id, z.zcta, max(z.share) AS top_share
    FROM step5_node_site_tbl s
    JOIN tract_zcta_tbl z ON z.tract_geoid = s.tract_geoid AND z.arealand_part > 0
    WHERE s.node_id IS NOT NULL
    GROUP BY 1, 2)
SELECT CASE WHEN top_share < 0.01 THEN 'a. under 1 pct'
            WHEN top_share < 0.05 THEN 'b. 1 to 5 pct'
            WHEN top_share < 0.25 THEN 'c. 5 to 25 pct'
            ELSE 'd. 25 pct or more' END AS largest_tract_share,
       count(*) AS node_zctas
FROM m GROUP BY 1 ORDER BY 1;

\echo
\echo Placed pairs whose tract has no ZCTA with land, and so add nothing.
\echo
SELECT count(*) AS placed_pairs,
       count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM tract_zcta_tbl z
                                          WHERE z.tract_geoid = s.tract_geoid AND z.arealand_part > 0)) AS tract_without_zcta
FROM step5_node_site_tbl s WHERE s.node_id IS NOT NULL;

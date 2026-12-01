-- ---------------------------------------------------------------------------
-- STEP 7, PART 2: the ZIP codes each headend or CO node serves.
--
-- From step 5 on the nodes, step5_node_site_tbl, every pair, carrier,
-- technology and tract, has one node. Each pair is weighted by the number of
-- locations the carrier serves in the tract with that technology, from
-- carrier_hex_tract_tbl, and its tract is split across ZCTAs by land share,
-- from tract_zcta_tbl. So a node's weight on a ZCTA is the served locations
-- it carries there, by that estimate.
--
--   node_zcta_tbl   one row per node and ZCTA: locations, tracts, share of
--                   the node's locations
--
-- The land share is the split the Census file gives. Splitting by the
-- locations in each part would be more exact, from the block to ZCTA file,
-- and is not done here.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step5_node_site_tbl'), ('tract_zcta_tbl'), ('carrier_hex_tract_tbl'),
                 ('headend_node_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was built.', missing;
    END IF;
    IF to_regclass('node_zcta_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('node_zcta_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by step7_node_zcta.sql.%' THEN
        RAISE EXCEPTION 'node_zcta_tbl exists and was not built by step7_node_zcta.sql. NOTHING WAS DROPPED.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

BEGIN;
DROP TABLE IF EXISTS node_zcta_tbl;
CREATE TABLE node_zcta_tbl AS
WITH loc AS (
    SELECT provider_id, technology, tract_geoid, sum(locations) AS locations
    FROM carrier_hex_tract_tbl GROUP BY 1, 2, 3),
p AS (
    SELECT s.node_id, s.provider_id, s.technology, s.tract_geoid,
           coalesce(l.locations, 0) AS locations
    FROM step5_node_site_tbl s
    LEFT JOIN loc l ON l.provider_id = s.provider_id AND l.technology = s.technology
                   AND l.tract_geoid = s.tract_geoid
    WHERE s.node_id IS NOT NULL),
z AS (
    SELECT p.node_id, z.zcta, sum(p.locations * z.share) AS locations,
           count(DISTINCT p.tract_geoid) AS tracts
    FROM p JOIN tract_zcta_tbl z ON z.tract_geoid = p.tract_geoid AND z.share IS NOT NULL
    GROUP BY p.node_id, z.zcta)
SELECT node_id, zcta, locations, tracts,
       CASE WHEN sum(locations) OVER (PARTITION BY node_id) > 0
            THEN locations / sum(locations) OVER (PARTITION BY node_id) END AS share
FROM z;
ALTER TABLE node_zcta_tbl ADD PRIMARY KEY (node_id, zcta);
COMMENT ON TABLE node_zcta_tbl IS
'The ZCTAs each headend or CO node serves: the served locations of its step 5 pairs, split across ZCTAs by tract land share. share is of the node locations. Built by step7_node_zcta.sql.';
COMMIT;
ANALYZE node_zcta_tbl;

\echo
\echo ===========================================================
\echo NODES AND THEIR ZIP CODES.
\echo ===========================================================
\echo
SELECT count(DISTINCT node_id) AS nodes_with_zctas,
       (SELECT count(DISTINCT node_id) FROM step5_node_site_tbl WHERE node_id IS NOT NULL) AS nodes_used_by_step5,
       count(DISTINCT zcta) AS zctas, round(sum(locations)) AS locations
FROM node_zcta_tbl;

\echo
\echo How concentrated each node is: the share of its locations in its
\echo largest ZCTA, and how many ZCTAs it touches.
\echo
WITH n AS (SELECT node_id, max(share) AS top, count(*) AS zctas FROM node_zcta_tbl GROUP BY node_id)
SELECT CASE WHEN top >= 0.9 THEN 'a. 90 pct or more in one ZCTA'
            WHEN top >= 0.5 THEN 'b. 50 to 90 pct'
            WHEN top >= 0.25 THEN 'c. 25 to 50 pct'
            ELSE 'd. under 25 pct' END AS concentration,
       count(*) AS nodes,
       round((percentile_disc(0.5) WITHIN GROUP (ORDER BY zctas))::numeric, 0) AS median_zctas
FROM n GROUP BY 1 ORDER BY 1;

\echo
\echo Pairs whose tract has no ZCTA, or no served locations, and so add nothing.
\echo
SELECT count(*) AS placed_pairs,
       count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM tract_zcta_tbl z
                                          WHERE z.tract_geoid = s.tract_geoid AND z.share IS NOT NULL)) AS tract_without_zcta,
       count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM carrier_hex_tract_tbl h
                                          WHERE h.provider_id = s.provider_id AND h.technology = s.technology
                                            AND h.tract_geoid = s.tract_geoid)) AS no_served_locations
FROM step5_node_site_tbl s WHERE s.node_id IS NOT NULL;

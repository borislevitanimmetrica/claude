-- ---------------------------------------------------------------------------
-- ITDK LASTHOP ROUTERS AS MEMBERS OF BUILDING NODES.
--
-- boris 2026-12-04: a lasthop router that has an address seen mid-path
-- joins the nearest building node of its own carrier within 2 km as a
-- member. Confirmed first on Astound around Brookline 02446
-- (carrier_point_check.sql, boris's run of 2026-12-04): 2 mid-path lasthop
-- routers within 3 km against a carrier median of 1 and 90th percentile of
-- 29, and ip-api one point for 02446 as for the median Astound ZIP, so no
-- density finer than ip-api normally gives is lost by the join.
--
--   lasthop router  a node of itdk_lasthop_node_tbl, the ITDK nodes whose
--                   bdrmapIT heuristic is lasthop, in an AS mapped to a
--                   carrier brand in asn_bdc_brand_map_tbl
--   mid-path        an address of it has the ifaces flag T, so traffic
--                   passed through it: a router, not only a destination
--   merge group     dsl when the brand files technology 10, broadband when
--                   it files 40 or 50, from brand_tech_tbl; both when it
--                   files both, and both when brand_tech_tbl has no row
--   joins           the nearest node of basis building of the same carrier
--                   and group within building_max_km(), by the router's
--                   nodes.geo point, which boris ruled is never precise to
--                   a building, hence the building's address
--
-- A SHARED CITY POINT. boris's run of 2026-12-04, itdk_lasthop_measure.sql
-- section b: 426,462 of the routers sit at points holding over 100 routers
-- of one carrier, maxmind city points, not sites. boris 2026-12-05: move
-- such a router to a real building rather than leave it at the centroid.
-- A router at a point shared by 4 or more routers of its carrier, to 4
-- decimals, joins the building node when exactly one building node of the
-- carrier and group is within building_max_km(), as the merge joins a
-- city-centroid device to the sole building in its city. With several
-- within the limit, which one holds it is unknown, so it joins none
-- (outcome g). The threshold of 4 is my choice, the band the measure
-- prints as 4 to 10.
--
-- A MARK, NOT A MERGE: it writes itdk_lasthop_member_tbl and nothing else.
-- headend_node_tbl, its members, and steps 4 to 7 are unchanged, so no ZIP
-- set moves. A router whose address is already a device of the merge is
-- recorded as such and not joined twice.
--
-- Usage, after carrier_node_merge.py and itdk_lasthop_load.py:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/itdk_lasthop_member.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t, ', ') INTO bad
    FROM (VALUES ('itdk_lasthop_node_tbl'), ('itdk_lasthop_iface_tbl')) AS v(t)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by itdk_lasthop_load.py.%'
       OR coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') LIKE '%INCOMPLETE%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION '% did not come from a finished itdk_lasthop_load.py load. Run its load. Nothing was built.', bad;
    END IF;
    IF coalesce(obj_description(to_regclass('headend_node_tbl'), 'pg_class'), '') NOT LIKE '%Built by carrier_node_merge.py.%' THEN
        RAISE EXCEPTION 'headend_node_tbl is missing or was not built by carrier_node_merge.py. Nothing was built.';
    END IF;
    SELECT string_agg(v.t, ', ') INTO bad
    FROM (VALUES ('asn_bdc_brand_map_tbl'), ('brand_tech_tbl'), ('headend_node_device_tbl')) AS v(t)
    WHERE to_regclass(v.t) IS NULL;
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was built.', bad;
    END IF;
    IF to_regclass('itdk_lasthop_member_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('itdk_lasthop_member_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by itdk_lasthop_member.sql.%' THEN
        RAISE EXCEPTION 'itdk_lasthop_member_tbl exists and was not built by itdk_lasthop_member.sql. NOTHING WAS DROPPED.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE INDEX IF NOT EXISTS headend_node_pgl_ix ON headend_node_tbl (provider_id, merge_group, lat);

CREATE TEMP TABLE lm_router_tmp AS
SELECT n.node_id AS lasthop_node_id, m.bdc_provider_id AS provider_id, m.bdc_brand_name AS brand_name,
       n.lat, n.lon, n.country, n.city
FROM itdk_lasthop_node_tbl n
JOIN (SELECT DISTINCT asn, bdc_provider_id, bdc_brand_name FROM asn_bdc_brand_map_tbl
      WHERE decision = 'brand' AND bdc_provider_id IS NOT NULL) m ON m.asn = n.asn;

CREATE TEMP TABLE lm_point_tmp AS
SELECT provider_id, round(lat::numeric, 4) AS la, round(lon::numeric, 4) AS lo, count(*) AS routers
FROM lm_router_tmp WHERE lat IS NOT NULL GROUP BY 1, 2, 3;
ALTER TABLE lm_point_tmp ADD PRIMARY KEY (provider_id, la, lo);

CREATE TEMP TABLE lm_flag_tmp AS
SELECT node_id, bool_or(transit) AS mid_path, count(transit) AS flagged
FROM itdk_lasthop_iface_tbl GROUP BY node_id;
ALTER TABLE lm_flag_tmp ADD PRIMARY KEY (node_id);

CREATE TEMP TABLE lm_dev_tmp AS
SELECT DISTINCT i.node_id, d.provider_id
FROM itdk_lasthop_iface_tbl i JOIN headend_node_device_tbl d ON d.node_ip = i.address;

CREATE TEMP TABLE lm_group_tmp AS
SELECT DISTINCT r.provider_id, r.brand_name, g.merge_group
FROM (SELECT DISTINCT provider_id, brand_name FROM lm_router_tmp) r
CROSS JOIN (VALUES ('dsl'), ('broadband')) AS g(merge_group)
WHERE NOT EXISTS (SELECT 1 FROM brand_tech_tbl b WHERE b.provider_id = r.provider_id AND b.brand_name = r.brand_name)
   OR EXISTS (SELECT 1 FROM brand_tech_tbl b WHERE b.provider_id = r.provider_id AND b.brand_name = r.brand_name
              AND (CASE WHEN b.technology = 10 THEN 'dsl' WHEN b.technology IN (40, 50) THEN 'broadband' END) = g.merge_group);

CREATE TEMP TABLE lm_cand_tmp AS
SELECT DISTINCT r.lasthop_node_id, r.provider_id, g.merge_group, r.lat, r.lon, r.country, r.city,
       coalesce(f.mid_path, false) AS mid_path, coalesce(f.flagged, 0) > 0 AS flags_known,
       (d.node_id IS NOT NULL) AS already_device,
       coalesce(pt.routers, 0) >= 4 AS shared_point
FROM lm_router_tmp r
LEFT JOIN lm_point_tmp pt ON pt.provider_id = r.provider_id AND pt.la = round(r.lat::numeric, 4)
                         AND pt.lo = round(r.lon::numeric, 4)
JOIN lm_group_tmp g ON g.provider_id = r.provider_id AND g.brand_name = r.brand_name
LEFT JOIN lm_flag_tmp f ON f.node_id = r.lasthop_node_id
LEFT JOIN lm_dev_tmp d ON d.node_id = r.lasthop_node_id AND d.provider_id = r.provider_id;

-- The nearest building node, in one set-based pass: candidates in the
-- latitude band of the limit, then the nearest per router and group.
CREATE TEMP TABLE lm_within_tmp AS
SELECT c.lasthop_node_id, c.provider_id, c.merge_group, n.node_id, x.km
FROM lm_cand_tmp c
JOIN headend_node_tbl n ON n.provider_id = c.provider_id AND n.merge_group = c.merge_group
                       AND n.basis = 'building'
                       AND n.lat BETWEEN c.lat - building_max_km() / 111.0 AND c.lat + building_max_km() / 111.0
CROSS JOIN LATERAL (SELECT 6371 * sqrt(pow(radians(n.lat - c.lat), 2) +
          pow(radians(((n.lon - c.lon + 540) - floor((n.lon - c.lon + 540) / 360) * 360) - 180)
              * cos(radians((n.lat + c.lat) / 2)), 2)) AS km) x
WHERE c.lat IS NOT NULL AND c.country = 'US' AND c.mid_path AND NOT c.already_device
  AND x.km <= building_max_km();

CREATE TEMP TABLE lm_near_tmp AS
SELECT DISTINCT ON (lasthop_node_id, provider_id, merge_group)
       lasthop_node_id, provider_id, merge_group, node_id, km,
       count(*) OVER (PARTITION BY lasthop_node_id, provider_id, merge_group) AS within
FROM lm_within_tmp
ORDER BY lasthop_node_id, provider_id, merge_group, km, node_id;

BEGIN;
DROP TABLE IF EXISTS itdk_lasthop_member_tbl;
CREATE TABLE itdk_lasthop_member_tbl AS
SELECT c.lasthop_node_id, c.provider_id, c.merge_group, c.city,
       round(c.lat::numeric, 6) AS lat, round(c.lon::numeric, 6) AS lon,
       CASE WHEN NOT c.shared_point OR n.within = 1 THEN n.node_id END AS node_id,
       round(n.km::numeric, 3) AS km, c.shared_point, coalesce(n.within, 0)::integer AS building_nodes_within,
       CASE WHEN c.lat IS NULL OR coalesce(c.country, '') <> 'US' THEN 'f. no US location'
            WHEN NOT c.flags_known THEN 'e. flags unknown, loaded without the ifaces file'
            WHEN NOT c.mid_path THEN 'd. never mid-path, a destination only'
            WHEN c.already_device THEN 'c. already a device of the merge'
            WHEN n.node_id IS NOT NULL AND c.shared_point AND n.within > 1
                 THEN 'g. at a shared city point, several building nodes within the limit'
            WHEN n.node_id IS NOT NULL THEN 'a. joined the nearest building node'
            ELSE 'b. no building node of the carrier within building_max_km()' END AS outcome
FROM lm_cand_tmp c
LEFT JOIN lm_near_tmp n ON n.lasthop_node_id = c.lasthop_node_id AND n.provider_id = c.provider_id
                       AND n.merge_group = c.merge_group;
ALTER TABLE itdk_lasthop_member_tbl ADD PRIMARY KEY (lasthop_node_id, provider_id, merge_group);
CREATE INDEX itdk_lasthop_member_node_ix ON itdk_lasthop_member_tbl (node_id);
COMMENT ON TABLE itdk_lasthop_member_tbl IS
'Each ITDK lasthop router of a carrier, per merge group of its brand, and the building node of that carrier and group it joins as a member: the nearest within building_max_km() when the router has a mid-path address (ifaces flag T) and is not already a device of the merge (boris 2026-12-04); at a point shared by 4 or more routers of the carrier, only when that building node is the only one within the limit (boris 2026-12-05: move it to a real building). A mark only; headend_node_tbl and steps 4 to 7 are unchanged. Built by itdk_lasthop_member.sql.';
COMMIT;
ANALYZE itdk_lasthop_member_tbl;

\echo
\echo ===========================================================
\echo LASTHOP ROUTERS of the carriers, by outcome, one row per router,
\echo carrier and merge group.
\echo ===========================================================
\echo
SELECT merge_group, outcome, count(*) FILTER (WHERE shared_point) AS at_shared_points, count(DISTINCT lasthop_node_id) AS routers,
       count(DISTINCT node_id) AS building_nodes, round(percentile_cont(0.5) WITHIN GROUP (ORDER BY km)::numeric, 2) AS median_km
FROM itdk_lasthop_member_tbl GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo Building nodes with lasthop routers as members, against all building
\echo nodes: the customer-facing edge on the ITDK side.
\echo
SELECT n.merge_group, count(*) AS building_nodes,
       count(*) FILTER (WHERE j.node_id IS NOT NULL) AS with_lasthop_routers,
       coalesce(sum(j.routers), 0) AS lasthop_routers
FROM headend_node_tbl n
LEFT JOIN (SELECT node_id, count(*) AS routers FROM itdk_lasthop_member_tbl
           WHERE node_id IS NOT NULL GROUP BY 1) j ON j.node_id = n.node_id
WHERE n.basis = 'building' GROUP BY 1 ORDER BY 1;

\echo
\echo The 20 carriers with the most mid-path lasthop routers no building node
\echo of theirs is within the limit of: where building sources are missing.
\echo
SELECT m.provider_id,
       (SELECT min(b.brand_name) FROM brand_tech_tbl b WHERE b.provider_id = m.provider_id) AS a_brand,
       count(DISTINCT m.lasthop_node_id) AS routers,
       count(DISTINCT (m.lat, m.lon)) AS distinct_points,
       left(string_agg(DISTINCT m.city, ', ') FILTER (WHERE m.city <> ''), 80) AS some_cities
FROM itdk_lasthop_member_tbl m
WHERE m.outcome LIKE 'b.%'
GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 20;

\echo
\echo ITDK LASTHOP MEMBERS DONE

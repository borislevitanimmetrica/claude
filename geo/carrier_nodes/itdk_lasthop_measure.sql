-- ---------------------------------------------------------------------------
-- THE ITDK LASTHOP ROUTERS of the carriers, as candidate customer-facing
-- devices. READ ONLY: temporary tables only.
--
-- boris 2026-12-01: take the router next to the customers whatever its
-- address, locate it by nodes.geo, and attach the address of a nearby
-- headend, CO or wire closet, because the coordinate is never precise to
-- the building. This measures how far that can go before anything is built:
--   a. how many lasthop routers each carrier has, and how they are located
--   b. how many coordinates are shared by many routers, the sign of a city
--      centroid rather than a site
--   c. the distance to the nearest building of the same carrier, which is
--      where an address would come from; building_max_km() is the limit the
--      merge uses
--   d. how many are already among our devices
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/itdk_lasthop_measure.sql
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
        RAISE EXCEPTION '% did not come from a finished itdk_lasthop_load.py load. Run its load. Nothing was measured.', bad;
    END IF;
    SELECT string_agg(v.t, ', ') INTO bad
    FROM (VALUES ('asn_bdc_brand_map_tbl'), ('headend_node_building_tbl'), ('node_asn_wide_tbl')) AS v(t)
    WHERE to_regclass(v.t) IS NULL;
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was measured.', bad;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE lh_tmp AS
SELECT DISTINCT n.node_id, m.bdc_provider_id AS provider_id, n.asn, n.country, n.region, n.city,
       n.lat, n.lon, n.method,
       (n.country = 'US' AND coalesce(n.city, '') <> '' AND n.lat IS NOT NULL) AS placed,
       (SELECT CASE WHEN count(i.transit) = 0 THEN 'c. flags unknown'
                    WHEN bool_or(i.transit) THEN 'a. router, an address seen mid-path'
                    ELSE 'b. never mid-path, a destination or end host' END
        FROM itdk_lasthop_iface_tbl i WHERE i.node_id = n.node_id) AS kind
FROM itdk_lasthop_node_tbl n
JOIN asn_bdc_brand_map_tbl m ON m.asn = n.asn AND m.decision = 'brand' AND m.bdc_provider_id IS NOT NULL;
CREATE INDEX ON lh_tmp (node_id);
ANALYZE lh_tmp;

CREATE TEMP TABLE lh_bld_tmp AS
SELECT DISTINCT provider_id, osm_id, lat, lon FROM headend_node_building_tbl;
CREATE INDEX ON lh_bld_tmp (provider_id, lat);
ANALYZE lh_bld_tmp;

CREATE TEMP TABLE lh_near_tmp AS
SELECT l.node_id, l.provider_id, b.km
FROM lh_tmp l
LEFT JOIN LATERAL (
    SELECT x.km FROM (
        SELECT 6371 * sqrt(pow(radians(g.lat - l.lat), 2) +
                 pow(radians(((g.lon - l.lon + 540) - floor((g.lon - l.lon + 540) / 360) * 360) - 180)
                     * cos(radians((g.lat + l.lat) / 2)), 2)) AS km
        FROM lh_bld_tmp g
        WHERE g.provider_id = l.provider_id AND g.lat BETWEEN l.lat - 0.226 AND l.lat + 0.226) x
    WHERE x.km <= 25 ORDER BY x.km LIMIT 1) b ON true
WHERE l.placed AND l.kind LIKE 'a.%';

CREATE TEMP TABLE lh_pile_tmp AS
SELECT provider_id, round(lat::numeric, 4) AS la, round(lon::numeric, 4) AS lo, count(*) AS routers
FROM lh_tmp WHERE placed AND kind LIKE 'a.%' GROUP BY 1, 2, 3;

\echo
\echo ===========================================================
\echo a. LASTHOP ROUTERS in carrier ASes, one row per router and carrier
\echo (an AS approved for several brands counts once per carrier).
\echo ===========================================================
\echo
SELECT count(DISTINCT node_id) AS routers, count(*) AS router_carriers,
       count(*) FILTER (WHERE placed) AS in_us_with_a_city,
       count(*) FILTER (WHERE lat IS NULL) AS no_location,
       count(*) FILTER (WHERE lat IS NOT NULL AND NOT placed) AS outside_us_or_no_city,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM itdk_lasthop_iface_tbl i WHERE i.node_id = lh_tmp.node_id)) AS with_an_address
FROM lh_tmp;

\echo
\echo By the ifaces flags of their addresses. On the data of boris, the 18 Verizon
\echo lasthop nodes in Cambridge, MA were customer addresses by PTR, and 17 had
\echo only the flag D. Only a node with an address seen mid-path (T) is
\echo taken as a router below: sections b to d count routers only.
\echo
SELECT kind, count(*) AS router_carriers, count(*) FILTER (WHERE placed) AS in_us_with_a_city
FROM lh_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo How the placed routers are located: hoiho reads the router name, ix is an
\echo exchange, maxmind geolocates the router address at city level.
\echo
SELECT method, count(*) AS router_carriers FROM lh_tmp WHERE placed AND kind LIKE 'a.%' GROUP BY 1 ORDER BY 2 DESC;

\echo
\echo ===========================================================
\echo b. SHARED COORDINATES. A point holding many routers of one carrier is
\echo a city centroid, not a site.
\echo ===========================================================
\echo
SELECT CASE WHEN routers = 1 THEN 'a. alone' WHEN routers <= 3 THEN 'b. 2 to 3'
            WHEN routers <= 10 THEN 'c. 4 to 10' WHEN routers <= 100 THEN 'd. 11 to 100'
            ELSE 'e. over 100' END AS routers_at_the_point,
       count(*) AS points, sum(routers) AS routers
FROM lh_pile_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo c. DISTANCE TO THE NEAREST BUILDING of the same carrier, for the placed
\echo routers. An address can be attached within building_max_km().
\echo ===========================================================
\echo
SELECT CASE WHEN km IS NULL THEN 'e. none within 25 km' WHEN km < 0.5 THEN 'a. under 0.5 km'
            WHEN km <= building_max_km() THEN 'b. 0.5 km to the limit'
            WHEN km < 5 THEN 'c. the limit to 5 km' ELSE 'd. 5 to 25 km' END AS nearest_building,
       count(*) AS router_carriers
FROM lh_near_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo d. THE 20 CARRIERS with the most placed lasthop routers (flag T).
\echo ===========================================================
\echo
SELECT l.provider_id,
       (SELECT min(m.bdc_brand_name) FROM asn_bdc_brand_map_tbl m WHERE m.bdc_provider_id = l.provider_id) AS a_brand,
       count(*) AS placed_routers,
       count(DISTINCT (round(l.lat::numeric, 4), round(l.lon::numeric, 4))) AS distinct_points,
       count(*) FILTER (WHERE nr.km <= building_max_km()) AS within_limit_of_a_building,
       count(*) FILTER (WHERE o.node_id IS NOT NULL) AS already_our_devices
FROM lh_tmp l LEFT JOIN lh_near_tmp nr ON nr.node_id = l.node_id AND nr.provider_id = l.provider_id
LEFT JOIN (SELECT DISTINCT i.node_id FROM itdk_lasthop_iface_tbl i
           JOIN node_asn_wide_tbl w ON w.node_ip = i.address) o ON o.node_id = l.node_id
WHERE l.placed AND l.kind LIKE 'a.%'
GROUP BY l.provider_id ORDER BY 3 DESC, 1 LIMIT 20;

\echo
\echo ITDK LASTHOP MEASURE DONE

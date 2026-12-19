-- ---------------------------------------------------------------------------
-- WHAT ONE CARRIER HAS AROUND ONE POINT, and whether that is more than it
-- has around its other sites. READ ONLY: temporary tables only.
--
-- boris 2026-12-04: before lasthop routers join building nodes, confirm it
-- destroys no information, using RCN/Astound in Brookline, MA, ZIP 02446,
-- whose serving trunk runs under Beacon Street. ip-api resolves a 02446
-- address of RCN to 02446, which may mean ip-api is finer for RCN there, or
-- only that a wire cabinet with equipment that answers is in 02446. Report
-- the carrier's nodes, devices, ITDK lasthop routers and ip-api points in
-- or near the ZIP; an unusually high number would support localisation
-- finer than ip-api normally delivers.
--
-- The defaults are that case: provider 130079, Astound Broadband in the
-- BDC, and the 2020 ZCTA internal point of 02446, 42.343499, -71.122244
-- (Census gazetteer; land 3.33 km2). Any other case:
--   psql -X -P pager=off -v provider=130079 -v lat=42.343499 -v lon=-71.122244 -v zip=02446 -f /home/boris/geo/src/claude/geo/carrier_nodes/carrier_point_check.sql
--
-- "Near" is within 3 km of the point. The comparison takes every node of
-- the carrier and counts the carrier's nodes, lasthop routers and distinct
-- ip-api points within 3 km of it, so the point's counts can be read
-- against the carrier's own median and 90th percentile.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/carrier_point_check.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\if :{?provider}
\else
\set provider 130079
\endif
\if :{?lat}
\else
\set lat 42.343499
\endif
\if :{?lon}
\else
\set lon -71.122244
\endif
\if :{?zip}
\else
\set zip 02446
\endif

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(v.t, ', ') INTO missing
    FROM (VALUES ('headend_node_tbl'), ('headend_node_member_tbl'), ('asn_bdc_brand_map_tbl'),
                 ('ip2city_dbiplite_probe_tbl'), ('headend_node_device_tbl')) AS v(t)
    WHERE to_regclass(v.t) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was measured.', missing;
    END IF;
    SELECT string_agg(v.t || '.' || v.c, ', ') INTO missing
    FROM (VALUES ('ip2city_dbiplite_probe_tbl', 'network'), ('ip2city_dbiplite_probe_tbl', 'lat'),
                 ('ip2city_dbiplite_probe_tbl', 'lon'), ('ip2city_dbiplite_probe_tbl', 'zip'),
                 ('ip2city_dbiplite_probe_tbl', 'as'), ('ip2city_dbiplite_probe_tbl', 'mobile_transit'),
                 ('headend_node_device_tbl', 'grade')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema() AND i.table_name = v.t AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was measured.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE OR REPLACE FUNCTION pg_temp.km(la1 double precision, lo1 double precision,
                                      la2 double precision, lo2 double precision)
RETURNS double precision LANGUAGE sql IMMUTABLE AS $f$
SELECT 6371 * sqrt(pow(radians(la2 - la1), 2) +
       pow(radians(((lo2 - lo1 + 540) - floor((lo2 - lo1 + 540) / 360) * 360) - 180)
           * cos(radians((la1 + la2) / 2)), 2))
$f$;

CREATE TEMP TABLE pc_asn_tmp AS
SELECT DISTINCT asn FROM asn_bdc_brand_map_tbl
WHERE decision = 'brand' AND bdc_provider_id = :provider;

\echo
\echo ===========================================================
\echo THE CARRIER AND ITS ASNs, from asn_bdc_brand_map_tbl.
\echo ===========================================================
\echo
SELECT m.asn, string_agg(DISTINCT m.bdc_brand_name, ', ') AS brands
FROM asn_bdc_brand_map_tbl m
WHERE m.decision = 'brand' AND m.bdc_provider_id = :provider
GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo 1. NODES of the carrier within 3 km of the point.
\echo ===========================================================
\echo
SELECT n.node_id, n.merge_group, n.basis, round(pg_temp.km(:lat, :lon, n.lat, n.lon)::numeric, 2) AS km,
       round(n.lat::numeric, 5) AS lat, round(n.lon::numeric, 5) AS lon,
       coalesce(nullif(n.street_line, ''), '') AS street_line, n.postcode, n.buildings, n.devices
FROM headend_node_tbl n
WHERE n.provider_id = :provider AND n.lat BETWEEN :lat - 0.03 AND :lat + 0.03
  AND pg_temp.km(:lat, :lon, n.lat, n.lon) <= 3
ORDER BY 4, 1;

\echo
\echo ===========================================================
\echo 2. ITDK DEVICES of the carrier within 3 km, by location grade.
\echo ===========================================================
\echo
SELECT coalesce(d.grade, 'none') AS grade, count(DISTINCT d.node_ip) AS devices,
       count(DISTINCT (round(d.lat::numeric, 4), round(d.lon::numeric, 4))) AS distinct_points,
       round(min(pg_temp.km(:lat, :lon, d.lat, d.lon))::numeric, 2) AS nearest_km
FROM headend_node_device_tbl d
WHERE d.provider_id = :provider AND d.lat BETWEEN :lat - 0.03 AND :lat + 0.03
  AND pg_temp.km(:lat, :lon, d.lat, d.lon) <= 3
GROUP BY 1 ORDER BY 1;

SELECT to_regclass('itdk_lasthop_node_tbl') IS NOT NULL AND to_regclass('itdk_lasthop_iface_tbl') IS NOT NULL AS has_lasthop \gset
\if :has_lasthop
CREATE TEMP TABLE pc_lh_tmp AS
SELECT n.node_id, n.lat, n.lon, n.city, n.method,
       EXISTS (SELECT 1 FROM itdk_lasthop_iface_tbl i WHERE i.node_id = n.node_id AND i.transit) AS mid_path
FROM itdk_lasthop_node_tbl n
WHERE n.asn IN (SELECT asn FROM pc_asn_tmp) AND n.lat IS NOT NULL;
\echo
\echo ===========================================================
\echo 3. ITDK LASTHOP ROUTERS in the carrier ASNs within 3 km. mid_path:
\echo an address of the router had the ifaces flag T, seen as an
\echo intermediate hop of a traceroute, so a router and not an end host.
\echo ===========================================================
\echo
SELECT method, mid_path, count(*) AS routers,
       count(DISTINCT (round(lat::numeric, 4), round(lon::numeric, 4))) AS distinct_points,
       string_agg(DISTINCT city, ', ') AS cities,
       round(min(pg_temp.km(:lat, :lon, lat, lon))::numeric, 2) AS nearest_km
FROM pc_lh_tmp
WHERE lat BETWEEN :lat - 0.03 AND :lat + 0.03 AND pg_temp.km(:lat, :lon, lat, lon) <= 3
GROUP BY 1, 2 ORDER BY 1, 2;
\else
CREATE TEMP TABLE pc_lh_tmp (node_id text, lat double precision, lon double precision,
                             city text, method text, mid_path boolean);
\echo
\echo itdk_lasthop_node_tbl is absent, so section 3 is empty.
\endif

CREATE INDEX ON pc_lh_tmp (lat);
ANALYZE pc_lh_tmp;

CREATE TEMP TABLE pc_ip_tmp AS
SELECT p.network, p.lat::double precision AS lat, p.lon::double precision AS lon,
       left(btrim(coalesce(p.zip, '')), 5) AS zip
FROM ip2city_dbiplite_probe_tbl p
WHERE p.mobile_transit = 'f' AND p.lat IS NOT NULL AND p.lon IS NOT NULL
  AND p."as" ~ '^AS[0-9]+'
  AND substring(p."as" FROM '^AS([0-9]+)')::bigint IN (SELECT asn FROM pc_asn_tmp);
CREATE INDEX ON pc_ip_tmp (lat);
ANALYZE pc_ip_tmp;

\echo
\echo ===========================================================
\echo 4. IP-API, fixed ranges of the carrier ASNs. First those ip-api puts
\echo in the ZIP, then every ZIP it gives within 3 km of the point, with
\echo how many distinct points it uses for each.
\echo ===========================================================
\echo
SELECT count(*) AS ranges_at_the_zip,
       count(DISTINCT (round(lat::numeric, 4), round(lon::numeric, 4))) AS distinct_points,
       round(max(pg_temp.km(:lat, :lon, lat, lon))::numeric, 2) AS farthest_km_from_the_point
FROM pc_ip_tmp WHERE zip = :'zip';

SELECT zip, count(*) AS ranges,
       count(DISTINCT (round(lat::numeric, 4), round(lon::numeric, 4))) AS distinct_points,
       round(avg(lat)::numeric, 5) AS lat, round(avg(lon)::numeric, 5) AS lon
FROM pc_ip_tmp
WHERE lat BETWEEN :lat - 0.03 AND :lat + 0.03 AND pg_temp.km(:lat, :lon, lat, lon) <= 3
GROUP BY 1 ORDER BY 2 DESC, 1;

\echo
\echo ===========================================================
\echo 5. IS THE POINT UNUSUAL FOR THIS CARRIER? Around every node of the
\echo carrier, the carrier nodes, mid-path lasthop routers and distinct
\echo ip-api points within 3 km, then the same around the point. Distinct
\echo ip-api points per ZIP, over every ZIP of the carrier, the same way.
\echo ===========================================================
\echo
CREATE TEMP TABLE pc_round_tmp AS
SELECT n.node_id,
       (SELECT count(*) FROM headend_node_tbl o WHERE o.provider_id = :provider
          AND o.lat BETWEEN n.lat - 0.03 AND n.lat + 0.03 AND pg_temp.km(n.lat, n.lon, o.lat, o.lon) <= 3) AS nodes,
       (SELECT count(*) FROM pc_lh_tmp l WHERE l.mid_path
          AND l.lat BETWEEN n.lat - 0.03 AND n.lat + 0.03 AND pg_temp.km(n.lat, n.lon, l.lat, l.lon) <= 3) AS lasthop_routers,
       (SELECT count(DISTINCT (round(i.lat::numeric, 4), round(i.lon::numeric, 4))) FROM pc_ip_tmp i
          WHERE i.lat BETWEEN n.lat - 0.03 AND n.lat + 0.03 AND pg_temp.km(n.lat, n.lon, i.lat, i.lon) <= 3) AS ipapi_points
FROM headend_node_tbl n WHERE n.provider_id = :provider;

SELECT 'around the carrier nodes, median' AS what,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY nodes) AS nodes,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY lasthop_routers) AS lasthop_routers,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY ipapi_points) AS ipapi_points
FROM pc_round_tmp
UNION ALL
SELECT 'around the carrier nodes, 90th percentile',
       percentile_disc(0.9) WITHIN GROUP (ORDER BY nodes),
       percentile_disc(0.9) WITHIN GROUP (ORDER BY lasthop_routers),
       percentile_disc(0.9) WITHIN GROUP (ORDER BY ipapi_points)
FROM pc_round_tmp
UNION ALL
SELECT 'around the point',
       (SELECT count(*) FROM headend_node_tbl o WHERE o.provider_id = :provider
          AND o.lat BETWEEN :lat - 0.03 AND :lat + 0.03 AND pg_temp.km(:lat, :lon, o.lat, o.lon) <= 3),
       (SELECT count(*) FROM pc_lh_tmp l WHERE l.mid_path
          AND l.lat BETWEEN :lat - 0.03 AND :lat + 0.03 AND pg_temp.km(:lat, :lon, l.lat, l.lon) <= 3),
       (SELECT count(DISTINCT (round(i.lat::numeric, 4), round(i.lon::numeric, 4))) FROM pc_ip_tmp i
          WHERE i.lat BETWEEN :lat - 0.03 AND :lat + 0.03 AND pg_temp.km(:lat, :lon, i.lat, i.lon) <= 3);

WITH z AS (
    SELECT zip, count(DISTINCT (round(lat::numeric, 4), round(lon::numeric, 4))) AS points
    FROM pc_ip_tmp WHERE zip <> '' GROUP BY 1)
SELECT (SELECT count(*) FROM z) AS carrier_zips,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY points) AS median_points_per_zip,
       percentile_disc(0.9) WITHIN GROUP (ORDER BY points) AS p90_points_per_zip,
       (SELECT points FROM z WHERE zip = :'zip') AS points_at_the_zip
FROM z;

\echo
\echo CARRIER POINT CHECK DONE

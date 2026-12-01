-- ---------------------------------------------------------------------------
-- NODES CLOSER THAN THE MINIMUM SEPARATION. A MEASUREMENT. READ ONLY: it
-- writes only temporary tables, which vanish when psql exits.
--
-- WHY, boris: "Devices (IP addresses of customer-proximate equipment) should
-- be congregated to carrier headends/COs by ADDRESS of the CO, headend or
-- wiring cabinet. This is where the minimum separation should apply. Once
-- this is done, no nodes with different location within the minimum
-- separation should remain."
--
-- WHAT EXISTS TODAY, verified in the repository:
--   No street address is held for any node. ITDK nodes carry coordinates,
--   city and region only. OSM exchange buildings carry a building outline,
--   reduced to one point; osm_exchange_csv.py keeps no addr tags.
--   The site build groups devices by provider, brand, technology, CITY and
--   region, and places the site at the plain mean of the device
--   coordinates. Nothing merges by distance.
--
-- WHAT THIS MEASURES:
--   Part 1, the sites step 4 chooses from, provider_tech_site_osm_tbl: pairs
--     of sites of the same provider and technology closer together than the
--     minimum separation, by source, split into those at the same point and
--     those at different points.
--   Part 2, the devices behind the ITDK sites, node_asn_wide_tbl: how far
--     the devices of one city group spread around the mean point the site
--     is placed at. A wide spread means several real buildings were averaged
--     into one point that is none of them.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(t || '.' || c, ', ') INTO missing
    FROM (VALUES ('provider_tech_site_osm_tbl', 'site_key'),
                 ('provider_tech_site_osm_tbl', 'provider_id'),
                 ('provider_tech_site_osm_tbl', 'technology'),
                 ('provider_tech_site_osm_tbl', 'source'),
                 ('provider_tech_site_osm_tbl', 'lat'),
                 ('provider_tech_site_osm_tbl', 'lon'),
                 ('provider_tech_site_osm_tbl', 'nodes_aggregated'),
                 ('node_asn_wide_tbl', 'node_ip'),
                 ('node_asn_wide_tbl', 'lat'),
                 ('node_asn_wide_tbl', 'lon'),
                 ('node_asn_wide_tbl', 'city'),
                 ('node_asn_wide_tbl', 'region_eff'),
                 ('node_asn_wide_tbl', 'grade'),
                 ('node_asn_wide_tbl', 'origin_asn'),
                 ('step5_config_tbl', 'min_separation_km')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = v.t AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was measured.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

SELECT min_separation_km AS min_sep FROM step5_config_tbl
ORDER BY config_id DESC LIMIT 1 \gset
\echo
\echo The minimum separation, km:
\echo :min_sep

CREATE TEMP TABLE close_pair_tmp AS
SELECT a.provider_id, a.technology, a.site_key AS key_a, b.site_key AS key_b,
       a.source AS source_a, b.source AS source_b,
       6371 * sqrt(pow(radians(b.lat - a.lat), 2) +
         pow(radians(((b.lon - a.lon + 540) - floor((b.lon - a.lon + 540) / 360) * 360) - 180)
             * cos(radians(a.lat)), 2)) AS km
FROM provider_tech_site_osm_tbl a
JOIN provider_tech_site_osm_tbl b
  ON b.provider_id = a.provider_id AND b.technology = a.technology
 AND b.site_key > a.site_key
 AND b.lat BETWEEN a.lat - :min_sep / 110.0 AND a.lat + :min_sep / 110.0
WHERE a.lat IS NOT NULL AND b.lat IS NOT NULL;

DELETE FROM close_pair_tmp WHERE km > :min_sep;

\echo
\echo ===========================================================
\echo PART 1. Sites of the same provider and technology closer together than
\echo the minimum separation. same_point is under 10 metres apart.
\echo ===========================================================
\echo
SELECT CASE WHEN source_a = source_b THEN source_a || ' and ' || source_b
            WHEN source_a < source_b THEN source_a || ' and ' || source_b
            ELSE source_b || ' and ' || source_a END AS sources,
       count(*) AS close_pairs,
       count(*) FILTER (WHERE km < 0.01) AS same_point,
       count(*) FILTER (WHERE km >= 0.01) AS different_points,
       round((percentile_disc(0.5) WITHIN GROUP (ORDER BY km))::numeric, 3) AS median_km
FROM close_pair_tmp
GROUP BY 1 ORDER BY 1;

\echo
\echo How many sites are in at least one such pair, out of all sites.
\echo
SELECT (SELECT count(*) FROM provider_tech_site_osm_tbl) AS sites,
       (SELECT count(*) FROM (SELECT key_a FROM close_pair_tmp
                              UNION SELECT key_b FROM close_pair_tmp) k) AS sites_in_a_close_pair,
       (SELECT count(DISTINCT (provider_id, technology)) FROM close_pair_tmp)
         AS provider_technology_pairs_affected;

\echo
\echo ===========================================================
\echo PART 2. The devices behind each ITDK city group: how far they lie from
\echo the mean point the site is placed at. Grouped by origin ASN, city and
\echo region, the part of the site key available here. Groups whose devices
\echo all sit within 10 metres of each other are not spread at all.
\echo ===========================================================
\echo
CREATE TEMP TABLE city_group_tmp AS
WITH n AS (
    SELECT origin_asn, city, region_eff, node_ip, lat, lon, grade
    FROM node_asn_wide_tbl
    WHERE origin_asn IS NOT NULL AND lat IS NOT NULL AND lon IS NOT NULL
      AND grade IS DISTINCT FROM 'facility'
), g AS (
    SELECT origin_asn, city, region_eff, avg(lat) AS mlat, avg(lon) AS mlon,
           count(DISTINCT node_ip) AS devices,
           count(DISTINCT (round(lat::numeric, 4), round(lon::numeric, 4))) AS distinct_points
    FROM n GROUP BY origin_asn, city, region_eff
)
SELECT g.origin_asn, g.city, g.region_eff, g.devices, g.distinct_points,
       max(6371 * sqrt(pow(radians(n.lat - g.mlat), 2) +
           pow(radians(((n.lon - g.mlon + 540) - floor((n.lon - g.mlon + 540) / 360) * 360) - 180)
               * cos(radians(g.mlat)), 2))) AS max_km_from_mean
FROM g
JOIN n ON n.origin_asn = g.origin_asn
      AND n.city IS NOT DISTINCT FROM g.city
      AND n.region_eff IS NOT DISTINCT FROM g.region_eff
GROUP BY g.origin_asn, g.city, g.region_eff, g.devices, g.distinct_points;

SELECT CASE WHEN distinct_points = 1 THEN 'a. one point'
            WHEN max_km_from_mean <= :min_sep THEN 'b. all within the minimum separation of the mean'
            WHEN max_km_from_mean <= 5 THEN 'c. spread up to 5 km from the mean'
            WHEN max_km_from_mean <= 25 THEN 'd. spread 5 to 25 km'
            ELSE 'e. spread over 25 km' END AS spread,
       count(*) AS city_groups,
       sum(devices) AS devices,
       round(avg(distinct_points), 1) AS avg_distinct_points
FROM city_group_tmp
GROUP BY 1 ORDER BY 1;

\echo
\echo The device grades in the groups spread beyond the minimum separation,
\echo to tell measured locations from city centroid placements.
\echo
SELECT coalesce(n.grade, 'none') AS grade, count(*) AS devices
FROM node_asn_wide_tbl n
JOIN city_group_tmp g
  ON g.origin_asn = n.origin_asn
 AND g.city IS NOT DISTINCT FROM n.city
 AND g.region_eff IS NOT DISTINCT FROM n.region_eff
WHERE g.max_km_from_mean > :min_sep
  AND n.lat IS NOT NULL AND n.grade IS DISTINCT FROM 'facility'
GROUP BY 1 ORDER BY 2 DESC;

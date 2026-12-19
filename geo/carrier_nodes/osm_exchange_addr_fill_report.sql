-- ---------------------------------------------------------------------------
-- REPORT for osm_exchange_addr_fill.py. READ ONLY. What Nominatim returned
-- for the exchange buildings with no full street address in their own tags.
--
--   same building     the returned object IS the exchange building
--   within 50 m       another object, its point within 50 m of the building
--   50 to 200 m       likewise, further
--   200 m to limit    likewise, out to building_max_km(), which is accepted
--   over the limit    likewise, further, which is not accepted
-- A full address is a house number and a road. building_max_km() is 2 km,
-- boris 2026-11-30, defined once in carrier_node_limits.sql.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql

DO $precheck$
BEGIN
    IF to_regclass('osm_exchange_addr_fill_tbl') IS NULL THEN
        RAISE EXCEPTION 'osm_exchange_addr_fill_tbl is missing. Run osm_exchange_addr_fill.py. Nothing was reported.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE fill_tmp AS
SELECT f.*,
       CASE WHEN f.status <> 'ok' THEN 'f. ' || f.status
            WHEN f.same_feature THEN 'a. same building'
            WHEN f.km_from_building <= 0.05 THEN 'b. within 50 m'
            WHEN f.km_from_building <= 0.2 THEN 'c. 50 to 200 m'
            WHEN f.km_from_building <= building_max_km()
            THEN 'd. 200 m to ' || building_max_km() || ' km'
            ELSE 'e. over ' || building_max_km() || ' km' END AS source_object,
       f.same_feature OR f.km_from_building <= building_max_km() AS within_limit,
       coalesce(f.house_number, '') <> '' AND coalesce(f.road, '') <> '' AS full_address
FROM osm_exchange_addr_fill_tbl f;

\echo
\echo ===========================================================
\echo NOMINATIM ANSWERS for the attributed buildings with no full street
\echo address in their own OSM tags.
\echo ===========================================================
\echo
SELECT source_object,
       count(*) AS buildings,
       count(*) FILTER (WHERE full_address) AS full_address,
       count(*) FILTER (WHERE NOT full_address AND coalesce(road, '') <> '') AS road_only,
       count(*) FILTER (WHERE coalesce(road, '') = '' AND status = 'ok') AS no_road
FROM fill_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo What kind of object the answers came from.
\echo
SELECT coalesce(result_class, '') || ' / ' || coalesce(result_type, '') AS object,
       count(*) AS answers,
       count(*) FILTER (WHERE full_address) AS full_address
FROM fill_tmp WHERE status = 'ok'
GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 15;

\echo
\echo All attributed buildings, own tags and Nominatim together, by brand,
\echo for the 25 brands with the most buildings. near_full is a full address
\echo from the building itself or an object within building_max_km().
\echo
SELECT c.brand_name,
       count(DISTINCT c.osm_id) AS buildings,
       count(DISTINCT c.osm_id) FILTER (WHERE (coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '') OR coalesce(a.full_addr, '') <> '') AS own_tags,
       count(DISTINCT c.osm_id) FILTER (WHERE f.full_address
           AND f.status = 'ok' AND f.within_limit) AS near_full,
       count(DISTINCT c.osm_id) FILTER (WHERE NOT ((coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '') OR coalesce(a.full_addr, '') <> '')
           AND NOT coalesce(f.full_address AND f.status = 'ok' AND f.within_limit, false))
         AS still_missing
FROM osm_building_attr_tbl c
JOIN osm_exchange_addr_tbl a ON a.osm_id = c.osm_id
LEFT JOIN fill_tmp f ON f.osm_id = c.osm_id
GROUP BY c.brand_name
ORDER BY buildings DESC, c.brand_name
LIMIT 25;

\echo
\echo Ten answers from another object, nearest first, to judge whether a
\echo nearby address is the building address.
\echo
SELECT osm_id, round(km_from_building::numeric * 1000) AS metres,
       result_class || ' / ' || result_type AS object,
       nullif(btrim(concat_ws(' ', nullif(house_number, ''), nullif(road, ''))), '') AS street_line,
       locality, state, postcode
FROM fill_tmp
WHERE status = 'ok' AND NOT same_feature AND full_address
ORDER BY km_from_building, osm_id
LIMIT 10;

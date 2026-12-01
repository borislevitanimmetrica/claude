-- ---------------------------------------------------------------------------
-- REPORT for osm_exchange_addr.py. READ ONLY. How many of the exchange
-- buildings attributed to a carrier carry a street address in OSM.
--
--   street address   addr:housenumber and addr:street, or addr:full
--   street only      addr:street with no house number
--   locality only    a city, postcode or place, no street
--   none             no addr tag at all
-- Only buildings kept after the duplicate removal and attributed to a carrier
-- in osm_carrier_tbl are counted, which are the buildings step 4 can use.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE n_missing bigint;
BEGIN
    IF to_regclass('osm_exchange_addr_tbl') IS NULL OR to_regclass('osm_carrier_tbl') IS NULL THEN
        RAISE EXCEPTION 'osm_exchange_addr_tbl or osm_carrier_tbl is missing. Run osm_exchange_addr.py. Nothing was reported.';
    END IF;
    SELECT count(DISTINCT c.osm_id) INTO n_missing
    FROM osm_carrier_tbl c
    WHERE NOT EXISTS (SELECT 1 FROM osm_exchange_addr_tbl a WHERE a.osm_id = c.osm_id);
    IF n_missing > 0 THEN
        RAISE EXCEPTION '% attributed buildings are not in the extract that was read, so it is not the extract the exchange layer was built from. Nothing was reported.', n_missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

-- The loader's CSV import stores an empty field as NULL, so every test
-- below goes through coalesce; NULL compared with '' is NULL, not true.
CREATE TEMP TABLE addr_class_tmp AS
SELECT a.osm_id, coalesce(a.housenumber, '') AS housenumber,
       coalesce(a.street, '') AS street, coalesce(a.unit, '') AS unit,
       coalesce(a.city, '') AS city, coalesce(a.state, '') AS state,
       coalesce(a.postcode, '') AS postcode, coalesce(a.full_addr, '') AS full_addr,
       coalesce(a.place, '') AS place, a.addr_tags,
       CASE WHEN (coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '')
                 OR coalesce(a.full_addr, '') <> ''
            THEN 'a. street address'
            WHEN coalesce(a.street, '') <> '' THEN 'b. street only'
            WHEN coalesce(a.city, '') <> '' OR coalesce(a.postcode, '') <> ''
                 OR coalesce(a.place, '') <> '' THEN 'c. locality only'
            ELSE 'd. none' END AS addr_class
FROM osm_exchange_addr_tbl a;

\echo
\echo ===========================================================
\echo OSM ADDRESSES of the exchange buildings attributed to a carrier.
\echo ===========================================================
\echo
SELECT x.addr_class, count(DISTINCT x.osm_id) AS buildings
FROM addr_class_tmp x
WHERE EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = x.osm_id)
GROUP BY 1 ORDER BY 1;

\echo
\echo And for every telecom=exchange feature in the extract, attributed or not.
\echo
SELECT addr_class, count(*) AS features FROM addr_class_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo By carrier brand, the 25 with the most buildings.
\echo
SELECT c.brand_name,
       count(DISTINCT c.osm_id) AS buildings,
       count(DISTINCT c.osm_id) FILTER (WHERE x.addr_class = 'a. street address') AS street_address,
       count(DISTINCT c.osm_id) FILTER (WHERE x.addr_class IN ('b. street only', 'c. locality only')) AS partial,
       count(DISTINCT c.osm_id) FILTER (WHERE x.addr_class = 'd. none') AS no_address
FROM osm_carrier_tbl c
JOIN addr_class_tmp x ON x.osm_id = c.osm_id
GROUP BY c.brand_name
ORDER BY buildings DESC, c.brand_name
LIMIT 25;

\echo
\echo Ten examples with a street address, to check the fields are read right.
\echo
SELECT x.osm_id, min(c.brand_name) AS brand,
       nullif(btrim(concat_ws(' ', nullif(x.housenumber, ''), nullif(x.street, ''))), '') AS street_line,
       nullif(x.full_addr, '') AS full_addr, nullif(x.city, '') AS city,
       nullif(x.state, '') AS state, nullif(x.postcode, '') AS postcode
FROM addr_class_tmp x
JOIN osm_carrier_tbl c ON c.osm_id = x.osm_id
WHERE x.addr_class = 'a. street address'
GROUP BY x.osm_id, x.housenumber, x.street, x.full_addr, x.city, x.state, x.postcode
ORDER BY x.osm_id
LIMIT 10;

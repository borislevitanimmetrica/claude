-- ---------------------------------------------------------------------------
-- ONE STREET ADDRESS PER ATTRIBUTED EXCHANGE BUILDING, from the best source
-- that has one. Run by osm_exchange_addr_llm.py, and safe to run by hand.
-- It rebuilds only osm_building_addr_tbl, which is derived from the three
-- source tables below and holds nothing of its own.
--
-- THE SOURCES, in order, first one wins:
--   a. osm tags          the building's own addr tags, a house number and a
--                        street, or addr:full
--   b. nominatim         Nominatim's reverse answer, with a house number and
--                        road, from the building itself or an object within
--                        building_max_km() of it
--   c. llm, verified     an LLM answer that Nominatim places within
--                        building_max_km() of the building
-- building_max_km() is 2 km, boris 2026-11-30, and is defined once in
-- carrier_node_limits.sql.
-- A house number such as 43;45;51;53 is kept as it is: boris ruled that
-- multi-number addresses are valid.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql
\ir osm_building_attr.sql

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('osm_exchange_addr_tbl'), ('osm_exchange_addr_fill_tbl'),
                 ('osm_exchange_addr_llm_tbl'), ('osm_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Run osm_exchange_addr.py, osm_exchange_addr_fill.py and osm_exchange_addr_llm.py. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

BEGIN;
DROP TABLE IF EXISTS osm_building_addr_tbl;
CREATE TABLE osm_building_addr_tbl AS
WITH b AS (SELECT DISTINCT osm_id FROM osm_building_attr_tbl),
own AS (
    SELECT a.osm_id,
           CASE WHEN coalesce(a.full_addr, '') <> ''
                 AND NOT (coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '')
                THEN a.full_addr
                ELSE btrim(concat_ws(' ', a.housenumber, a.street,
                                     nullif(a.unit, ''))) END AS street_line,
           nullif(a.city, '') AS locality, nullif(a.state, '') AS state,
           nullif(a.postcode, '') AS postcode
    FROM osm_exchange_addr_tbl a
    WHERE (coalesce(a.housenumber, '') <> '' AND coalesce(a.street, '') <> '')
       OR coalesce(a.full_addr, '') <> ''),
nom AS (
    SELECT f.osm_id, btrim(f.house_number || ' ' || f.road) AS street_line,
           nullif(f.locality, '') AS locality, nullif(f.state, '') AS state,
           nullif(f.postcode, '') AS postcode,
           CASE WHEN f.same_feature THEN 0 ELSE f.km_from_building END AS km
    FROM osm_exchange_addr_fill_tbl f
    WHERE f.status = 'ok' AND coalesce(f.house_number, '') <> ''
      AND coalesce(f.road, '') <> ''
      AND (f.same_feature OR f.km_from_building <= building_max_km())),
llm AS (
    SELECT l.osm_id, l.llm_address, l.km_from_building AS km
    FROM osm_exchange_addr_llm_tbl l
    WHERE l.accepted)
SELECT b.osm_id,
       CASE WHEN own.osm_id IS NOT NULL THEN 'a. osm tags'
            WHEN nom.osm_id IS NOT NULL THEN 'b. nominatim'
            WHEN llm.osm_id IS NOT NULL THEN 'c. llm, verified'
            ELSE 'd. none' END AS source,
       coalesce(own.street_line, nom.street_line, llm.llm_address) AS street_line,
       coalesce(own.locality, nom.locality) AS locality,
       coalesce(own.state, nom.state) AS state,
       coalesce(own.postcode, nom.postcode) AS postcode,
       CASE WHEN own.osm_id IS NOT NULL THEN 0::double precision
            WHEN nom.osm_id IS NOT NULL THEN nom.km
            ELSE llm.km END AS km_from_building
FROM b
LEFT JOIN own ON own.osm_id = b.osm_id
LEFT JOIN nom ON nom.osm_id = b.osm_id
LEFT JOIN llm ON llm.osm_id = b.osm_id;

ALTER TABLE osm_building_addr_tbl ADD PRIMARY KEY (osm_id);
COMMENT ON TABLE osm_building_addr_tbl IS
'One street address per carrier attributed exchange building: OSM tags, else Nominatim within building_max_km(), else an LLM answer Nominatim places within building_max_km(). source d means none of the three has one. For an LLM address the whole address is in street_line. Built by osm_exchange_addr_final.sql.';
COMMIT;

\echo
\echo ===========================================================
\echo LLM ANSWERS, and whether each passed the check, within building_max_km().
\echo ===========================================================
\echo
SELECT llm_status,
       coalesce(geocode_status, '') AS geocode,
       count(*) AS buildings,
       count(*) FILTER (WHERE accepted) AS accepted,
       round((percentile_disc(0.5) WITHIN GROUP (ORDER BY km_from_building))::numeric, 3)
         AS median_km
FROM osm_exchange_addr_llm_tbl
GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo Rejected LLM addresses, the 10 nearest misses, to judge the check.
\echo
SELECT osm_id, llm_address, round(km_from_building::numeric, 2) AS km
FROM osm_exchange_addr_llm_tbl
WHERE llm_status = 'address' AND geocode_status = 'found' AND NOT accepted
ORDER BY km_from_building, osm_id LIMIT 10;

\echo
\echo ===========================================================
\echo EVERY ATTRIBUTED BUILDING, by where its address came from.
\echo ===========================================================
\echo
SELECT source, count(*) AS buildings FROM osm_building_addr_tbl
GROUP BY 1 ORDER BY 1;

\echo
\echo By carrier brand, the 25 with the most buildings.
\echo
SELECT c.brand_name, count(DISTINCT c.osm_id) AS buildings,
       count(DISTINCT c.osm_id) FILTER (WHERE a.source = 'a. osm tags') AS osm_tags,
       count(DISTINCT c.osm_id) FILTER (WHERE a.source = 'b. nominatim') AS nominatim,
       count(DISTINCT c.osm_id) FILTER (WHERE a.source = 'c. llm, verified') AS llm,
       count(DISTINCT c.osm_id) FILTER (WHERE a.source = 'd. none') AS none
FROM osm_building_attr_tbl c
JOIN osm_building_addr_tbl a ON a.osm_id = c.osm_id
GROUP BY c.brand_name ORDER BY buildings DESC, c.brand_name LIMIT 25;

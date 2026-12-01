-- ---------------------------------------------------------------------------
-- EVERY ATTRIBUTED EXCHANGE BUILDING, by name and by BDC. Run, with \ir or
-- psql -f, by the address files and by carrier_node_inputs.sql. Rebuilds
-- only osm_building_attr_tbl, which is derived.
--
--   osm name        osm_carrier_tbl, attribution by operator or name tag
--   bdc dsl filer   osm_exchange_bdc_attr_tbl, when it exists: the one
--                   carrier filing DSL around a building no name attributes,
--                   with each of that carrier's DSL brands
--
-- A TABLE, not a view, on purpose: a view would depend on osm_carrier_tbl,
-- and osm_fill_holes.sql drops and rebuilds that table.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $build$
BEGIN
    IF to_regclass('osm_carrier_tbl') IS NULL THEN
        RAISE EXCEPTION 'osm_carrier_tbl is missing. Run osm_fill_holes.sql. Nothing was built.';
    END IF;
    IF to_regclass('osm_building_attr_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('osm_building_attr_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by osm_building_attr.sql.%' THEN
        RAISE EXCEPTION 'osm_building_attr_tbl exists and was not built by osm_building_attr.sql. NOTHING WAS DROPPED.';
    END IF;
    DROP TABLE IF EXISTS osm_building_attr_tbl;
    IF to_regclass('osm_exchange_bdc_attr_tbl') IS NOT NULL THEN
        EXECUTE $q$
        CREATE TABLE osm_building_attr_tbl AS
        SELECT DISTINCT c.osm_id, c.provider_id, c.brand_name, 'osm name'::text AS attribution
        FROM osm_carrier_tbl c
        UNION
        SELECT a.osm_id, a.provider_id,
               coalesce(bt.brand_name, 'provider ' || a.provider_id), 'bdc dsl filer'
        FROM osm_exchange_bdc_attr_tbl a
        LEFT JOIN brand_tech_tbl bt
          ON bt.provider_id = a.provider_id AND bt.technology = 10
        WHERE a.provider_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = a.osm_id)
        $q$;
    ELSE
        EXECUTE $q$
        CREATE TABLE osm_building_attr_tbl AS
        SELECT DISTINCT c.osm_id, c.provider_id, c.brand_name, 'osm name'::text AS attribution
        FROM osm_carrier_tbl c
        $q$;
    END IF;
    EXECUTE $q$COMMENT ON TABLE osm_building_attr_tbl IS 'Every attributed OSM exchange building: by operator or name tag, and, where osm_exchange_bdc_attr_tbl exists, by the single BDC DSL filer around it. Built by osm_building_attr.sql.'$q$;
END
$build$;

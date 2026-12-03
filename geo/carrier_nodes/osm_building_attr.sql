-- ---------------------------------------------------------------------------
-- EVERY ATTRIBUTED EXCHANGE BUILDING, by every source. Run, with \ir or
-- psql -f, by the address files, osm_exchange_operator.py and
-- carrier_node_inputs.sql. Rebuilds only osm_building_attr_tbl, which is
-- derived. The sources, in boris's order:
--
--   osm name        osm_carrier_tbl, attribution by operator or name tag
--   bdc dsl filer   osm_exchange_bdc_attr_tbl, when it exists: the one
--                   carrier filing DSL around a building no name attributes,
--                   with each of that carrier's DSL brands, technology 10
--   bdc broadband   osm_exchange_bdc_bb_tbl, when it exists: every carrier
--   filer           filing cable or fibre in the building's cell, else around
--                   it, one row per technology
--   nominatim tags  osm_exchange_operator_tbl, when it exists, for a
--   llm             building neither of the above attributes: one row per
--                   technology the carrier files around it
--
-- technology is NULL for osm name; the merge takes those from
-- provider_tech_site_osm_tbl.
--
-- A TABLE, not a view, on purpose: a view would depend on osm_carrier_tbl,
-- and osm_fill_holes.sql drops and rebuilds that table.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $build$
DECLARE q text;
BEGIN
    IF to_regclass('osm_carrier_tbl') IS NULL THEN
        RAISE EXCEPTION 'osm_carrier_tbl is missing. Run osm_fill_holes.sql. Nothing was built.';
    END IF;
    IF to_regclass('osm_building_attr_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('osm_building_attr_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by osm_building_attr.sql.%' THEN
        RAISE EXCEPTION 'osm_building_attr_tbl exists and was not built by osm_building_attr.sql. NOTHING WAS DROPPED.';
    END IF;
    q := $q$
        SELECT DISTINCT c.osm_id, c.provider_id, c.brand_name, 'osm name'::text AS attribution,
               NULL::smallint AS technology
        FROM osm_carrier_tbl c$q$;
    IF to_regclass('osm_exchange_bdc_attr_tbl') IS NOT NULL THEN
        q := q || $q$
        UNION
        SELECT a.osm_id, a.provider_id,
               coalesce(bt.brand_name, 'provider ' || a.provider_id), 'bdc dsl filer', 10::smallint
        FROM osm_exchange_bdc_attr_tbl a
        LEFT JOIN brand_tech_tbl bt
          ON bt.provider_id = a.provider_id AND bt.technology = 10
        WHERE a.provider_id IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = a.osm_id)$q$;
    END IF;
    IF to_regclass('osm_exchange_bdc_bb_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('osm_exchange_bdc_bb_tbl'), 'pg_class'), '')
           LIKE '%Built by osm_exchange_bdc_attr.py.%' THEN
        q := q || $q$
        UNION
        SELECT b.osm_id, b.provider_id, coalesce(bt.brand_name, 'provider ' || b.provider_id),
               'bdc broadband filer', t.technology::smallint
        FROM osm_exchange_bdc_bb_tbl b
        CROSS JOIN LATERAL unnest(b.technologies) AS t(technology)
        LEFT JOIN brand_tech_tbl bt ON bt.provider_id = b.provider_id AND bt.technology = t.technology
        WHERE NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = b.osm_id)$q$;
    END IF;
    IF to_regclass('osm_exchange_operator_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('osm_exchange_operator_tbl'), 'pg_class'), '')
           LIKE '%Built by osm_exchange_operator.py.%' THEN
        q := q || $q$
        UNION
        SELECT o.osm_id, o.provider_id, coalesce(bt.brand_name, 'provider ' || o.provider_id),
               CASE WHEN o.source = 'nominatim tags' THEN 'nominatim tags' ELSE 'llm' END,
               t.technology::smallint
        FROM osm_exchange_operator_tbl o
        CROSS JOIN LATERAL unnest(o.technologies) AS t(technology)
        LEFT JOIN brand_tech_tbl bt ON bt.provider_id = o.provider_id AND bt.technology = t.technology
        WHERE NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = o.osm_id)$q$;
        IF to_regclass('osm_exchange_bdc_attr_tbl') IS NOT NULL THEN
            q := q || $q$
          AND NOT EXISTS (SELECT 1 FROM osm_exchange_bdc_attr_tbl a
                          WHERE a.osm_id = o.osm_id AND a.provider_id IS NOT NULL)$q$;
        END IF;
        IF to_regclass('osm_exchange_bdc_bb_tbl') IS NOT NULL THEN
            q := q || $q$
          AND NOT EXISTS (SELECT 1 FROM osm_exchange_bdc_bb_tbl b WHERE b.osm_id = o.osm_id)$q$;
        END IF;
    END IF;
    DROP TABLE IF EXISTS osm_building_attr_tbl;
    EXECUTE 'CREATE TABLE osm_building_attr_tbl AS ' || q;
    EXECUTE $q$COMMENT ON TABLE osm_building_attr_tbl IS 'Every attributed OSM exchange building: by operator or name tag; else by the single BDC DSL filer around it; else by the current Nominatim tags or an LLM, checked against the carriers filing wireline around it. technology is NULL for osm name. Built by osm_building_attr.sql.'$q$;
END
$build$;

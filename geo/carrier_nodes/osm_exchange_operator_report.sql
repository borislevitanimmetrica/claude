-- ---------------------------------------------------------------------------
-- REPORT for osm_exchange_operator.py. READ ONLY.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

\echo
\echo ===========================================================
\echo EXCHANGE BUILDINGS NEITHER OSM TAGS NOR THE BDC DSL FILER RULE
\echo ATTRIBUTE, by outcome.
\echo ===========================================================
\echo
SELECT outcome, count(*) AS buildings,
       count(*) FILTER (WHERE nominatim_status = 'found') AS nominatim_found,
       count(*) FILTER (WHERE coalesce(nominatim_hints, '') <> '') AS with_tags
FROM osm_exchange_operator_outcome_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo The 25 carriers attributed the most buildings, by source.
\echo
SELECT o.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) FILTER (WHERE o.source = 'nominatim tags') AS by_nominatim,
       count(*) FILTER (WHERE o.source = 'llm, bdc filer checked') AS by_llm,
       count(*) FILTER (WHERE 10 = ANY (o.technologies)) AS with_dsl,
       count(*) FILTER (WHERE o.technologies && '{40,50}') AS with_cable_or_fibre
FROM osm_exchange_operator_tbl o GROUP BY 1 ORDER BY count(*) DESC, 1 LIMIT 25;

\echo
\echo Buildings shared by several carriers.
\echo
SELECT carriers, count(*) AS buildings
FROM (SELECT osm_id, count(*) AS carriers FROM osm_exchange_operator_tbl GROUP BY 1) t
GROUP BY 1 ORDER BY 1;

\echo
\echo The 20 names most often rejected because the carrier files no wireline
\echo service around the building, to judge the check.
\echo
SELECT name, count(*) AS buildings
FROM (SELECT btrim(x) AS name FROM osm_exchange_operator_outcome_tbl,
           unnest(string_to_array(rejected_names, ';')) x
      WHERE coalesce(rejected_names, '') <> '') t
GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 20;

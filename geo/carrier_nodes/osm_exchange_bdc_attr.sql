-- ---------------------------------------------------------------------------
-- BUILD osm_exchange_bdc_attr_tbl from osm_exchange_cell_tbl and
-- carrier_hex_tbl. Run by osm_exchange_bdc_attr.py INSIDE its transaction.
-- The rule is in that file: the single carrier filing technology 10 in the
-- building's cell, else in the six cells around it.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DROP TABLE IF EXISTS osm_exchange_bdc_attr_tbl;
CREATE TABLE osm_exchange_bdc_attr_tbl AS
WITH b AS (SELECT DISTINCT osm_id FROM osm_exchange_cell_tbl),
f AS (
    SELECT c.osm_id, c.ring, h.provider_id
    FROM osm_exchange_cell_tbl c
    JOIN carrier_hex_tbl h ON h.h3_res8_id = c.h3_res8_id AND h.technology = 10
    GROUP BY c.osm_id, c.ring, h.provider_id),
n AS (
    SELECT b.osm_id,
           count(DISTINCT f.provider_id) FILTER (WHERE f.ring = 0) AS filers_cell,
           count(DISTINCT f.provider_id) AS filers_cell_or_ring,
           min(f.provider_id) FILTER (WHERE f.ring = 0) AS only_cell,
           min(f.provider_id) AS only_any
    FROM b LEFT JOIN f ON f.osm_id = b.osm_id
    GROUP BY b.osm_id)
SELECT osm_id, filers_cell::integer, filers_cell_or_ring::integer,
       CASE WHEN filers_cell = 1 THEN only_cell
            WHEN filers_cell = 0 AND filers_cell_or_ring = 1 THEN only_any END AS provider_id,
       CASE WHEN filers_cell = 1 THEN 'a. attributed, one DSL filer in its cell'
            WHEN filers_cell = 0 AND filers_cell_or_ring = 1
            THEN 'b. attributed, one DSL filer in the cells around it'
            WHEN filers_cell > 1 THEN 'c. not attributed, several DSL filers in its cell'
            WHEN filers_cell_or_ring > 1 THEN 'd. not attributed, several DSL filers around it'
            ELSE 'e. not attributed, no DSL filer in or around its cell' END AS outcome
FROM n;

ALTER TABLE osm_exchange_bdc_attr_tbl ADD PRIMARY KEY (osm_id);
COMMENT ON TABLE osm_exchange_bdc_attr_tbl IS
'OSM exchange buildings no name attributes, attributed for DSL to the one carrier filing technology 10 in their H3 cell, else in the six around it; provider_id is NULL where there are several or none. boris 2026-11-30. Built by osm_exchange_bdc_attr.py.';

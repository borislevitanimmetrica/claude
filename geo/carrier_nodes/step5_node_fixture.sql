-- ---------------------------------------------------------------------------
-- FIXTURE for step4_node.sql and step5_node_assign.py. Runs on the database
-- of suite 8, after step5_hex_area_fixture.py, whose layout it reuses:
-- served hexagons in carrier_hex_tract_tbl, tracts A to F of carrier 900001,
-- fibre. Refuses to run outside osm_dedupe_test.
--
-- Nodes are the sites S1 to S4 of that layout, one node each, ids 1 to 4.
-- S5, an OSM building on the corridor, is left out so that each case below
-- has exactly one reason. Distances from the tract centroids:
--   A 08001000000  S1 8.6 km, not connected (a 2 hexagon obstacle); S2
--                  17.3 km, connected, under 3 times 8.6        moves to S2
--   B 08001000003  S4 129.6 km nearest, not connected; S3 is
--                  connected but 172.8 km, beyond 160.9 km      none connected
--   C 08001000005  S1 2.6 km, not connected; S2 connected but
--                  28.5 km, over 3 times 2.6                    beyond the limit
--   D 08001000006  S3 1.7 km, connected                         nearest, connected
--   F 08001000004  S1 1.7 km, connected                         nearest, connected
--   E 08001000007  no node within 160.9 km                      unplaced
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.';
    END IF;
END
$guard$;

DROP TABLE IF EXISTS headend_node_tbl;
CREATE TABLE headend_node_tbl (
    node_id integer PRIMARY KEY, provider_id integer NOT NULL, merge_group text NOT NULL,
    lat double precision NOT NULL, lon double precision NOT NULL, basis text NOT NULL,
    osm_id text, street_line text);
INSERT INTO headend_node_tbl
SELECT site_key::integer, provider_id, 'broadband', lat, lon, 'devices', NULL, NULL
FROM provider_tech_site_osm_tbl WHERE site_key IN (1, 2, 3, 4);
COMMENT ON TABLE headend_node_tbl IS 'fixture. Built by carrier_node_merge.py.';

INSERT INTO carrier_tract_ext_tbl (provider_id, technology, tract_geoid, footprint_source)
SELECT 900001, 50, t, 'native'
FROM unnest(ARRAY['08001000004', '08001000005', '08001000006', '08001000007']) AS t
WHERE NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl e WHERE e.tract_geoid = t);

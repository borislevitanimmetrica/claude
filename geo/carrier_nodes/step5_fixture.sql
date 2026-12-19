-- ---------------------------------------------------------------------------
-- DATA FIXTURE FOR THE STEP 5 COVERAGE CHOICE.
--
-- READ THIS BEFORE RUNNING IT. It TRUNCATES working tables and refuses to run
-- anywhere except a throwaway database named osm_dedupe_test.
--
-- ONE FIXTURE PER DATABASE. The other fixtures in this directory truncate the
-- same tables, so rebuild the database between them.
--
-- THE SHAPE THE TEST NEEDS. The rule only does anything when the nearest site
-- sits across a coverage gap while a second site, under twice the distance, is
-- joined to the tract by continuous footprint. A fixture without that shape
-- could not fail the rule and so would not be a test. Laid out west to east on
-- one latitude, with tracts one tenth of a degree apart:
--
--   T0 at -104.0  the tract being placed, served
--   T1 at -103.9  served          <- continuous corridor east
--   T2 at -103.8  served
--   S2 at -103.8  the SECOND site, 17.3 km east
--   G1 at -104.05 NOT served      <- the gap, west
--   S1 at -104.1  the NEAREST site, 8.6 km west
--
-- So the nearest site is west across one unserved tract, and the second site
-- is twice as far east through served ground. The rule must choose S2.
-- T3 is a control: an identical tract whose nearest path is clean, where the
-- rule must keep the nearest site.
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION
          'REFUSING TO RUN. This fixture truncates working tables and may only run in a throwaway database named osm_dedupe_test. Current database is %. Nothing was changed.',
          current_database();
    END IF;
END
$guard$;

TRUNCATE census_tract_tbl CASCADE;
TRUNCATE carrier_tract_tbl;
TRUNCATE step4_osm_tbl;
TRUNCATE provider_tech_site_osm_tbl;
DELETE FROM bdc_carrier_tbl;
DROP TABLE IF EXISTS carrier_tract_ext_tbl;
DROP TABLE IF EXISTS step5_config_tbl;

INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES
 ('0001', 900001, 'Testco');

-- aland_sqmi 0.284 square miles is 0.737 square km, so the derived sampling
-- step matches an H3 resolution 8 cell width and the fixture exercises the
-- same arithmetic the real run uses.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon) VALUES
 ('08001000000', '08001', 'CO', 0.284, 39.0, -104.00),
 ('08001000001', '08001', 'CO', 0.284, 39.0, -103.90),
 ('08001000002', '08001', 'CO', 0.284, 39.0, -103.80),
 ('08001000099', '08001', 'CO', 0.284, 39.0, -104.05),
 ('08001000003', '08001', 'CO', 0.284, 39.0, -102.00);

-- The carrier serves everything EXCEPT the gap tract 08001000099.
INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (900001, 50, '08001000000'),
 (900001, 50, '08001000001'),
 (900001, 50, '08001000002'),
 (900001, 50, '08001000003');

CREATE TABLE carrier_tract_ext_tbl AS
SELECT provider_id, technology, tract_geoid, 'native'::text AS footprint_source
FROM carrier_tract_tbl;

INSERT INTO provider_tech_site_osm_tbl
       (site_key, provider_id, brand_name, technology, tech_basis, city,
        region, lat, lon, nodes_aggregated, source, osm_id) VALUES
 (1, 900001, 'Testco', 50, 'itdk_node', 'West site', NULL, 39.0, -104.10, 1, 'itdk_node', NULL),
 (2, 900001, 'Testco', 50, 'itdk_node', 'East site', NULL, 39.0, -103.80, 1, 'itdk_node', NULL);

-- THE CASE UNDER TEST. Nearest is site 1 at 8.6 km west across the gap;
-- second is site 2 east through served ground at 15.0 km, which is under
-- twice 8.64 and so qualifies. My first version used 17.29 against a bound of
-- 17.28 and the pair was silently not a candidate at all, which is a fixture
-- that tests the boundary by accident instead of the case on purpose.
INSERT INTO step4_osm_tbl
       (provider_id, technology, tract_geoid, state_usps, footprint_source,
        site_key, site_source, nearest_km, second_site_key, second_km) VALUES
 (900001, 50, '08001000000', 'CO', 'native', 1, 'itdk_node', 8.64, 2, 15.00),
-- THE CONTROL. A tract far east whose nearest site is site 2 with a clean
-- path, and whose second is site 1. The rule must keep the nearest.
 (900001, 50, '08001000003', 'CO', 'native', 2, 'itdk_node', 155.6, 1, 181.0);

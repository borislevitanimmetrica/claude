-- ---------------------------------------------------------------------------
-- DATA FIXTURE FOR THE CONNECTICUT CROSSWALK.
--
-- Refuses to run outside a throwaway database named osm_dedupe_test. One
-- fixture per database; rebuild between them.
--
-- THE SHAPE THE TEST NEEDS. census_tract_tbl must hold Connecticut under the
-- PLANNING REGION codes while the footprint holds the old COUNTY codes, with
-- the six digit tract part identical. Without that mismatch present the
-- crosswalk has nothing to do and the test proves nothing.
--
-- Three tracts, chosen to cover the three outcomes:
--   091101234 pairs with 090011234, a clean one to one match
--   091209999 has NO footprint counterpart, so it must be left alone
--   090039999 is already in the footprint form and must not be touched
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
TRUNCATE provider_brand_tract_tech_tbl;
DROP TABLE IF EXISTS tract_geoid_crosswalk_tbl;

-- the gazetteer side, planning region codes
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon) VALUES
 ('09110001234', '09110', 'CT', 3.0, 41.760, -72.680),
 ('09120009999', '09120', 'CT', 4.0, 41.180, -73.190),
 ('09003009999', '09003', 'CT', 5.0, 41.800, -72.700);

-- the footprint side, old county codes
INSERT INTO provider_brand_tract_tech_tbl
       (provider_id, brand_name, technology, tract_geoid) VALUES
 (130077, 'AT&T', 50, '09001001234'),
 (130077, 'AT&T', 50, '09003009999');

-- ---------------------------------------------------------------------------
-- DATA FIXTURE FOR h3_coverage_build.sql.
--
-- Refuses to run outside a throwaway database named osm_dedupe_test. ONE
-- FIXTURE PER DATABASE: start from a fresh database holding only
-- geo/sessions/validation_schema.sql. This fixture only INSERTs, because the
-- census tracts that schema seeds for the state scope check must survive.
--
-- THE CASES, each one able to fail a specific part of the build:
--
--   a1  AT&T fibre in an AT&T tract                    native AT&T
--   a1  repeated in a second file                      still one row
--   c1  CenturyLink fibre in a CO tract only CL files  native CL, AND
--                                                      extension AT&T
--   c0  CenturyLink fibre in a CO tract AT&T also files native CL, AND
--                                                      extension AT&T
--   v1  CenturyLink fibre in Virginia                  native CL only;
--                                                      VA is not AT&T scope
--   w1  CenturyLink fibre in West Virginia             native CL only
--   k1  CenturyLink copper in CO                       native CL tech 10,
--                                                      never extended
--   z1  a wireless provider, technology 71             in bdc_hex_any_tbl,
--                                                      never a carrier hex
--   NULL hexagon                                       ignored
--   o1  a carrier_key with no bdc_carrier_tbl row      in bdc_hex_any_tbl,
--                                                      never a carrier hex,
--                                                      as version 1 did
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION
          'REFUSING TO RUN. This fixture writes working tables and may only run in a throwaway database named osm_dedupe_test. Current database is %. Nothing was changed.',
          current_database();
    END IF;
END
$guard$;

INSERT INTO bdc_carrier_tbl (carrier_key, frn, provider_id, brand_name) VALUES
 (1, '0001', 130077, 'AT&T'),
 (2, '0002', 130228, 'CenturyLink'),
 (3, '0003', 999001, 'Some Wireless');

INSERT INTO brand_family_key_tbl (provider_id, brand_name, brand_key, family)
VALUES (130077, 'AT&T', 'att', NULL),
       (130228, 'CenturyLink', 'centurylink', NULL);

INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES
 (130077, 'AT&T', 50),
 (130228, 'CenturyLink', 10), (130228, 'CenturyLink', 50);

INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon) VALUES
 ('08001000100', '08001', 'CO', 3.0, 39.010, -104.010),
 ('08001000200', '08001', 'CO', 3.0, 39.020, -104.020),
 ('51001000100', '51001', 'VA', 3.0, 37.500, -77.400),
 ('54001000100', '54001', 'WV', 3.0, 39.000, -80.000);

INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130077, 50, '08001000100'),
 (130228, 50, '08001000100'),
 (130228, 50, '08001000200'),
 (130228, 50, '51001000100'),
 (130228, 50, '54001000100'),
 (130228, 10, '08001000100');

INSERT INTO bdc_source_file_tbl (source_file_id, source_file, row_count) VALUES
 (1, 'bdc_08_FibertothePremises_fixed_broadband_J26_10nov2026.zip', 6),
 (2, 'bdc_51_FibertothePremises_fixed_broadband_J26_10nov2026.zip', 1),
 (3, 'bdc_54_FibertothePremises_fixed_broadband_J26_10nov2026.zip', 1),
 (4, 'bdc_08_Copper_fixed_broadband_J26_10nov2026.zip', 1),
 (5, 'bdc_08_LicensedFixedWireless_fixed_broadband_J26_10nov2026.zip', 2);

INSERT INTO bdc_availability_tbl
       (source_file_id, carrier_key, technology, h3_res8_id, block_geoid) VALUES
 (1, 1, 50, 'a1', '080010001001001'),
 (1, 1, 50, 'a1', '080010001001002'),
 (1, 2, 50, 'c1', '080010002001001'),
 (1, 2, 50, 'c0', '080010001001003'),
 (1, 1, 50, NULL, '080010001001004'),
 (2, 2, 50, 'v1', '510010001001001'),
 (3, 2, 50, 'w1', '540010001001001'),
 (4, 2, 10, 'k1', '080010001001005'),
 (5, 3, 71, 'z1', '080010001001006'),
 (5, 1, 50, 'a1', '080010001001007'),
 (1, 9, 50, 'o1', '080010001001008');

CREATE INDEX IF NOT EXISTS bdc_availability_source_file_idx
    ON bdc_availability_tbl (source_file_id);

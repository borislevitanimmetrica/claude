-- ---------------------------------------------------------------------------
-- DATA FIXTURE FOR THE ALSO-SERVES RULING.
--
-- READ THIS BEFORE RUNNING IT. This file TRUNCATES several working tables.
-- It refuses to execute anywhere except a throwaway database named exactly
-- osm_dedupe_test.
--
--   createdb osm_dedupe_test
--   psql -d osm_dedupe_test -f <schema>
--   psql -d osm_dedupe_test -f geo/carrier_nodes/osm_also_serves_fixture.sql
--   psql -d osm_dedupe_test -f geo/carrier_nodes/osm_fill_holes.sql
--   psql -d osm_dedupe_test -f geo/carrier_nodes/osm_also_serves_assert.sql
--
-- THE QUESTION IT HAS TO ANSWER. Boris ruled that a CenturyLink labelled
-- building should be attributed to BOTH CenturyLink and AT&T rather than
-- moved to AT&T. So the test has to prove two things at once: that AT&T
-- gains the building for fibre, and that CenturyLink does NOT lose it. A
-- fixture that only checked the gain would pass against a move, which is the
-- implementation Boris rejected.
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

TRUNCATE osm_exchange_stage_tbl;
TRUNCATE osm_name_key_tbl;
TRUNCATE brand_family_key_tbl;
TRUNCATE brand_tech_tbl;
TRUNCATE carrier_tract_tbl;
TRUNCATE census_tract_tbl CASCADE;
TRUNCATE carrier_alias_tbl;
DELETE FROM bdc_carrier_tbl;

INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES
 ('0001', 130077, 'AT&T'),
 ('0002', 130228, 'CenturyLink');

INSERT INTO brand_family_key_tbl (provider_id, brand_name, brand_key, family)
VALUES (130077, 'AT&T', 'att', NULL),
       (130228, 'CenturyLink', 'centurylink', NULL);

-- Both carriers file copper and fibre, so the technology restriction in the
-- ruling is doing real work rather than being satisfied by accident.
INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES
 (130077, 'AT&T', 10), (130077, 'AT&T', 50),
 (130228, 'CenturyLink', 10), (130228, 'CenturyLink', 50);

-- w111 is the case under test, labelled CenturyLink.
-- w222 is AT&T's own building, present to prove the no-double-add guard.
INSERT INTO osm_exchange_stage_tbl
       (osm_id, lon, lat, operator, name, ref, telecom, building)
VALUES ('w111', -104.000, 39.000, 'CenturyLink', '', '', 'exchange', 'yes'),
       ('w222', -105.000, 39.500, 'AT&T',        '', '', 'exchange', 'yes');

INSERT INTO osm_name_key_tbl (osm_id, side, raw_text, name_key, family) VALUES
 ('w111', 'operator', 'CenturyLink', 'centurylink', NULL),
 ('w222', 'operator', 'AT&T',        'att',         NULL);

INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('08001000100', '08001', 'CO', 10.0, 39.010, -104.010);

-- Both carriers file fibre in the tract, so both have something to place and
-- the test can tell "both placed" from "one placed".
INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130077, 50, '08001000100'),
 (130228, 50, '08001000100');

-- A tract CenturyLink files fibre in and AT&T does NOT, so the extension has
-- something to append. Paired with 08001000100 above, which both file, the
-- two together separate a correct append from a double count.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('08001000200', '08001', 'CO', 12.0, 39.020, -104.020);

INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130228, 50, '08001000200');

-- CenturyLink copper, which AT&T must NOT inherit.
INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130228, 10, '08001000100');

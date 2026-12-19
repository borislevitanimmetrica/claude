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
--
-- ONE FIXTURE PER DATABASE. This fixture and the other one in this directory
-- both truncate the same tables, so they cannot be loaded together. Rebuild
-- the throwaway database between them, and run only the matching assert file.
-- Running the wrong assert file against the wrong fixture reports every case
-- as MISSING, which is the fixture being absent and not a product failure.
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

-- A CenturyLink fibre tract in MONTANA. This case INVERTED. Boris first gave
-- a 32 state list that omitted Montana, so this was the refusal case. He then
-- corrected it: "Montana, Wyoming, North Dakota, and South Dakota: AT&T
-- Fiber." So Montana must now be APPENDED to AT&T, and the refusal case moved
-- to a state outside both scopes further down. He also said CenturyLink still
-- operates DSL in those four, which is why the rule is technology 50 only.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('30001000100', '30001', 'MT', 50.0, 46.000, -112.000);

INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130228, 50, '30001000100');

-- One census tract in each of Boris's 32 AT&T fibre states, so the
-- transcription guard in carrier_footprint_extension.sql can do its job.
-- That guard requires every scope state to exist in census_tract_tbl,
-- which catches a mistyped code against the real data. The fixture has to
-- satisfy it rather than the guard being weakened to suit the fixture.
-- CO already has tracts above, so it is omitted here.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES
 ('99001999999', '99001', 'AL', 1.0, 38.0, -98.0),
 ('99002999999', '99002', 'AZ', 1.0, 38.0, -98.0),
 ('99003999999', '99003', 'AR', 1.0, 38.0, -98.0),
 ('99004999999', '99004', 'CA', 1.0, 38.0, -98.0),
 ('99005999999', '99005', 'FL', 1.0, 38.0, -98.0),
 ('99006999999', '99006', 'GA', 1.0, 38.0, -98.0),
 ('99007999999', '99007', 'ID', 1.0, 38.0, -98.0),
 ('99008999999', '99008', 'IL', 1.0, 38.0, -98.0),
 ('99009999999', '99009', 'IN', 1.0, 38.0, -98.0),
 ('99010999999', '99010', 'IA', 1.0, 38.0, -98.0),
 ('99011999999', '99011', 'KS', 1.0, 38.0, -98.0),
 ('99012999999', '99012', 'KY', 1.0, 38.0, -98.0),
 ('99013999999', '99013', 'LA', 1.0, 38.0, -98.0),
 ('99014999999', '99014', 'MI', 1.0, 38.0, -98.0),
 ('99015999999', '99015', 'MN', 1.0, 38.0, -98.0),
 ('99016999999', '99016', 'MS', 1.0, 38.0, -98.0),
 ('99017999999', '99017', 'MO', 1.0, 38.0, -98.0),
 ('99018999999', '99018', 'NE', 1.0, 38.0, -98.0),
 ('99019999999', '99019', 'NV', 1.0, 38.0, -98.0),
 ('99020999999', '99020', 'NM', 1.0, 38.0, -98.0),
 ('99021999999', '99021', 'NC', 1.0, 38.0, -98.0),
 ('99022999999', '99022', 'OH', 1.0, 38.0, -98.0),
 ('99023999999', '99023', 'OK', 1.0, 38.0, -98.0),
 ('99024999999', '99024', 'OR', 1.0, 38.0, -98.0),
 ('99025999999', '99025', 'PA', 1.0, 38.0, -98.0),
 ('99026999999', '99026', 'SC', 1.0, 38.0, -98.0),
 ('99027999999', '99027', 'TN', 1.0, 38.0, -98.0),
 ('99028999999', '99028', 'TX', 1.0, 38.0, -98.0),
 ('99029999999', '99029', 'UT', 1.0, 38.0, -98.0),
 ('99030999999', '99030', 'WA', 1.0, 38.0, -98.0),
 ('99031999999', '99031', 'WI', 1.0, 38.0, -98.0);

-- Brightspeed, the operator Boris named for Virginia.
INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES
 ('0003', 470022, 'Brightspeed');
INSERT INTO brand_family_key_tbl (provider_id, brand_name, brand_key, family)
VALUES (470022, 'Brightspeed', 'brightspeed', NULL);
INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES
 (470022, 'Brightspeed', 10), (470022, 'Brightspeed', 50);

-- Remaining scope states, so the transcription guard can check all 36 plus
-- Virginia against census_tract_tbl. Montana already has a tract above.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('56001999999', '56001', 'WY', 1.0, 43.0, -107.0),
       ('38001999999', '38001', 'ND', 1.0, 47.0, -100.0),
       ('46001999999', '46001', 'SD', 1.0, 44.0, -100.0);

-- VIRGINIA. CenturyLink fibre here must go to Brightspeed and NOT to AT&T,
-- since Virginia is outside AT&T's 36 and inside Brightspeed's scope of one.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('51001000100', '51001', 'VA', 8.0, 37.500, -77.400);
INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130228, 50, '51001000100');

-- THE REFUSAL CASE, now that Montana is in scope. A CenturyLink fibre tract
-- in a state that appears in NEITHER scope, so no rule may append it and it
-- must land in the ruling queue instead.
--
-- CONSTRUCTED, not a claim. West Virginia is used because it is absent from
-- both scopes. This fixture asserts nothing about whether CenturyLink really
-- has fibre there; the point is that an unruled state is refused.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('54001000100', '54001', 'WV', 9.0, 39.000, -80.000);
INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130228, 50, '54001000100');

-- CenturyLink DSL in Montana, which Boris says it still operates. No rule
-- covers technology 10, so AT&T must not inherit it.
INSERT INTO carrier_tract_tbl (provider_id, technology, tract_geoid) VALUES
 (130228, 10, '30001000100');

-- Provider 130077 files under a SECOND brand, Quantum Fiber, with no state
-- scope of its own. This is not decoration: on 2026-11-28 it caused safety
-- check zero to report 2,141 out-of-scope appends that did not exist, because
-- the check keyed on any brand of the receiving provider instead of the brand
-- the rule names. Keeping it here keeps that bug from coming back unseen.
INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES
 ('0004', 130077, 'Quantum Fiber');
INSERT INTO brand_family_key_tbl (provider_id, brand_name, brand_key, family)
VALUES (130077, 'Quantum Fiber', 'quantumfiber', NULL);
INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES
 (130077, 'Quantum Fiber', 50);

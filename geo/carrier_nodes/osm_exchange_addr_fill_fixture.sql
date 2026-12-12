-- Fixture for osm_exchange_addr_fill.py with nominatim_mock.py. Refuses to
-- run outside osm_dedupe_test. Seven attributed buildings, on longitude -71:
--   w1  lat 40.01  no address tag    mock: the building itself, full address
--   a4  lat 40.02  no address tag    mock: way 2, which IS area 4, full
--   n3  lat 40.03  street only tag   mock: a house node 33 m away, full
--   w5  lat 40.04  locality only     mock: a road 333 m away, road only
--   w6  lat 40.05  no address tag    mock: no result
--   w7  lat 40.06  no address tag    mock: HTTP 500, an error
--   w8  lat 40.07  full address tag  must NOT be asked
--   w10 lat 40.09  no address tag    mock: a FULL address 3.3 km away, which
--                                    is beyond the 2 km accepted
-- and w9, unattributed, with no address, which must not be asked either.

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.';
    END IF;
END
$guard$;

DROP TABLE IF EXISTS osm_exchange_addr_tbl, osm_carrier_tbl;
TRUNCATE osm_exchange_stage_tbl;

CREATE TABLE osm_carrier_tbl (osm_id text, brand_name text, provider_id integer);
CREATE TABLE osm_exchange_addr_tbl (
    osm_id text PRIMARY KEY, housenumber text, street text, unit text,
    city text, state text, postcode text, full_addr text, place text,
    addr_tags integer NOT NULL);

INSERT INTO osm_exchange_stage_tbl (osm_id, lon, lat, operator, name, ref, telecom, building)
SELECT v.id, -71.0, v.lat, 'Verizon', '', '', 'exchange', 'yes'
FROM (VALUES ('w1', 40.01), ('a4', 40.02), ('n3', 40.03), ('w5', 40.04),
             ('w6', 40.05), ('w7', 40.06), ('w8', 40.07), ('w9', 40.08),
             ('w10', 40.09)) AS v(id, lat);

INSERT INTO osm_carrier_tbl
SELECT id, 'Verizon', 1 FROM unnest(ARRAY['w1', 'a4', 'n3', 'w5', 'w6', 'w7', 'w8', 'w10']) AS id;

-- Empty fields are NULL, as osm_exchange_addr.py actually stores them: its
-- CSV import reads an empty field as NULL. The first version of this fixture
-- used empty strings, so it could not show that the fill skipped every
-- building on boris's database. w1 keeps empty strings, so both forms are
-- tested.
INSERT INTO osm_exchange_addr_tbl VALUES
 ('w1', '', '', '', '', '', '', '', '', 0),
 ('a4', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0),
 ('n3', NULL, 'Gamma Lane', NULL, NULL, NULL, NULL, NULL, NULL, 1),
 ('w5', NULL, NULL, NULL, 'Ayer', NULL, NULL, NULL, NULL, 1),
 ('w6', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0),
 ('w7', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0),
 ('w8', '3', 'Main Street', NULL, 'Newton', 'MA', '02458', NULL, NULL, 5),
 ('w9', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0),
 ('w10', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, 0);

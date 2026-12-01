-- alias_brand_fixture.sql
--
-- Fixture and assertions for alias_brand_exists.sql, kept separate from
-- overlap_fixture.sql so neither test constrains the other.
--
-- It carries one case for every standing that file can report, because a
-- fixture that cannot produce the finding is not a test:
--
--   Grande        in BDC, files wireline            -> wireline
--   Starry Inc    in BDC, files technology 71 only  -> no wireline
--   Mediacom      not in BDC, but Mediacom Cable is -> absent, near miss
--   Xtream        not in BDC, nothing like it       -> absent, no near miss
--   Ghost Brand   named only by a proposed pairing  -> ignored entirely
--
-- The Starry case is the one most easily got wrong: a brand that exists but
-- files no copper, cable or fibre to the premises must NOT be reported as
-- absent, because absent means the string is wrong while no-wireline means
-- the string is right and the brand is simply not in this line of business.
--
-- It builds TEMP tables shadowing the real names, so it cannot touch real
-- data. RUN IT IN A THROWAWAY SESSION, since the shadowing lasts for the
-- whole session.

\timing off
\pset pager off
\set ON_ERROR_STOP on

DROP TABLE IF EXISTS bdc_carrier_tbl;
CREATE TEMP TABLE bdc_carrier_tbl (
    carrier_key integer PRIMARY KEY,
    frn         text,
    provider_id integer,
    brand_name  text);

INSERT INTO bdc_carrier_tbl (carrier_key, frn, provider_id, brand_name) VALUES
    (1, '0001', 100, 'Grande'),
    (2, '0002', 101, 'Starry Inc'),
    (3, '0003', 102, 'Mediacom Cable'),
    -- a NULL brand name must not crash the check or count as a brand
    (4, '0004', 103, NULL);

DROP TABLE IF EXISTS bdc_availability_tbl;
CREATE TEMP TABLE bdc_availability_tbl (
    carrier_key integer,
    technology  integer,
    tract_geoid text);

INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 1, 40, '48001' || lpad(g::text, 6, '0') FROM generate_series(1, 12) g;

-- Starry files fixed wireless only. It exists, so it is not absent, but it
-- has no wireline footprint.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 2, 71, '25025' || lpad(g::text, 6, '0') FROM generate_series(1, 9) g;

INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 3, 40, '19153' || lpad(g::text, 6, '0') FROM generate_series(1, 7) g;

INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 4, 40, '06037' || lpad(g::text, 6, '0') FROM generate_series(1, 3) g;

CREATE INDEX ON bdc_availability_tbl (carrier_key, technology);
ANALYZE bdc_availability_tbl;
ANALYZE bdc_carrier_tbl;

DROP TABLE IF EXISTS carrier_alias_tbl;
CREATE TEMP TABLE carrier_alias_tbl (
    ipapi_side text,
    bdc_side   text,
    status     text);

INSERT INTO carrier_alias_tbl (ipapi_side, bdc_side, status) VALUES
    ('Grande Communications Networks, LLC', 'Grande',      'llm'),
    ('Starry Internet',                     'Starry Inc',  'confirmed'),
    ('Mediacom Communications Corp',        'Mediacom',    'llm'),
    ('Mediacom Communications Corp',        'Xtream',      'llm'),
    ('Some Other ISP, Inc.',                'Ghost Brand', 'proposed');

ANALYZE carrier_alias_tbl;

\echo
\echo Fixture built for alias_brand_exists.sql.
\echo

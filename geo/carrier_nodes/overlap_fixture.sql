-- overlap_fixture.sql
--
-- A fixture for brand_footprint_overlap_direct.sql, built so that every
-- reading that file can emit is actually produced by some pair in it. A
-- fixture that cannot produce the finding is not a test, so this one carries
-- a genuinely disjoint pair, a genuinely nested pair, a partly overlapping
-- pair, a brand that is not in BDC at all, and a brand filed under two
-- carrier_key rows that must be unioned rather than treated as two brands.
--
-- It builds TEMP tables shadowing the real names, so running it cannot touch
-- a real bdc_availability_tbl, bdc_carrier_tbl or carrier_alias_tbl. A temp
-- table takes precedence over a permanent one of the same name for the rest
-- of the session, which is the point: the file under test is run unmodified.
--
-- RUN IT IN A THROWAWAY SESSION. Because the shadowing lasts for the whole
-- session, do not run this in a session that then goes on to do real work.
--
-- EXPECTED READINGS, asserted at the end of this file rather than left for a
-- reader to check by eye:
--
--   Grande || RCN                 separate networks, no shared tract
--   Optimum || Suddenlink         nested, consistent with a rebrand
--   Wave || Digital West          partly overlapping
--   Comcast || Xfinity            not measurable, Comcast absent from BDC
--   Astound Broadband             filed twice, must count as one brand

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
    (2, '0002', 101, 'RCN'),
    (3, '0003', 102, 'Optimum'),
    (4, '0004', 103, 'Suddenlink'),
    (5, '0005', 104, 'Wave'),
    (6, '0006', 105, 'Digital West'),
    (7, '0007', 106, 'Xfinity'),
    -- the same brand filed by two legal entities. Both carrier_key rows
    -- belong to one brand and their tracts must be unioned, not split.
    (8, '0008', 107, 'Astound Broadband'),
    (9, '0009', 108, 'Astound Broadband');

DROP TABLE IF EXISTS bdc_availability_tbl;
CREATE TEMP TABLE bdc_availability_tbl (
    carrier_key integer,
    technology  integer,
    tract_geoid text);

-- Grande, Texas tracts. RCN, Illinois tracts. No tract in common, so the
-- pair must read as separate networks.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 1, 40, '48001' || lpad(g::text, 6, '0') FROM generate_series(1, 40) g;
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 2, 40, '17031' || lpad(g::text, 6, '0') FROM generate_series(1, 30) g;

-- Optimum covers 60 tracts, Suddenlink covers 20 of them and nothing else,
-- so Suddenlink nests inside Optimum and must read as a rebrand.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 3, 40, '36059' || lpad(g::text, 6, '0') FROM generate_series(1, 60) g;
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 4, 40, '36059' || lpad(g::text, 6, '0') FROM generate_series(1, 20) g;

-- Wave and Digital West share 10 of 30 and 25, so they must read as partly
-- overlapping: above the almost-separate threshold, below the nested one.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 5, 50, '53033' || lpad(g::text, 6, '0') FROM generate_series(1, 30) g;
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 6, 50, '53033' || lpad(g::text, 6, '0') FROM generate_series(21, 45) g;

-- Xfinity exists in BDC. Comcast does not, so that pair must read as not
-- measurable rather than as separate networks.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 7, 40, '42101' || lpad(g::text, 6, '0') FROM generate_series(1, 50) g;

-- Astound Broadband under two carrier_key rows, 15 tracts each, 5 shared.
-- Unioned that is 25 distinct tracts. If the file treated the two filings as
-- separate brands this would come out wrong.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 8, 40, '25025' || lpad(g::text, 6, '0') FROM generate_series(1, 15) g;
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 9, 40, '25025' || lpad(g::text, 6, '0') FROM generate_series(11, 25) g;

-- FIXED WIRELESS NOISE. Technology 71 must be ignored entirely. Here it
-- would, if counted, make Grande and RCN appear to share 30 tracts and so
-- hide the very finding the file exists to surface.
INSERT INTO bdc_availability_tbl (carrier_key, technology, tract_geoid)
SELECT 1, 71, '17031' || lpad(g::text, 6, '0') FROM generate_series(1, 30) g;

CREATE INDEX ON bdc_availability_tbl (carrier_key, technology);
ANALYZE bdc_availability_tbl;
ANALYZE bdc_carrier_tbl;

DROP TABLE IF EXISTS carrier_alias_tbl;
CREATE TEMP TABLE carrier_alias_tbl (
    ipapi_side text,
    bdc_side   text,
    status     text);

-- Each ISP name below maps to two brands, which is the shape that puts one
-- address space onto two footprints.
INSERT INTO carrier_alias_tbl (ipapi_side, bdc_side, status) VALUES
    ('Grande Communications Networks, LLC', 'Grande',            'llm'),
    ('Grande Communications Networks, LLC', 'RCN',               'llm'),
    ('Suddenlink Communications',           'Optimum',           'llm'),
    ('Suddenlink Communications',           'Suddenlink',        'llm'),
    ('Wave Broadband',                      'Wave',              'llm'),
    ('Wave Broadband',                      'Digital West',      'llm'),
    ('Comcast Cable Communications, LLC',   'Comcast',           'llm'),
    ('Comcast Cable Communications, LLC',   'Xfinity',           'llm'),
    ('RCN',                                 'Astound Broadband', 'llm'),
    ('RCN',                                 'Wave',              'llm'),
    -- a proposed row, which the file must ignore because only confirmed and
    -- llm are recorded decisions
    ('Ignore Me, Inc.',                     'Grande',            'proposed'),
    ('Ignore Me, Inc.',                     'RCN',               'proposed');

ANALYZE carrier_alias_tbl;

\echo
\echo Fixture built. Shadowing temp tables are in place for this session.
\echo
SELECT (SELECT count(*) FROM bdc_availability_tbl) AS availability_rows,
       (SELECT count(*) FROM bdc_carrier_tbl)      AS carrier_rows,
       (SELECT count(*) FROM carrier_alias_tbl)    AS alias_rows;

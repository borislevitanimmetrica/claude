-- ---------------------------------------------------------------------------
-- DATA FIXTURE FOR THE OSM EXCHANGE DEDUPE.
--
-- READ THIS BEFORE RUNNING IT. This file TRUNCATES osm_exchange_stage_tbl.
-- Running it against the working database would destroy the OSM extract and
-- force a re-run of osm_exchange_csv.py. It therefore refuses to execute
-- anywhere except a throwaway database named exactly osm_dedupe_test.
--
--   createdb osm_dedupe_test
--   psql -d osm_dedupe_test -f <the stub or real schema>
--   psql -d osm_dedupe_test -f geo/carrier_nodes/osm_dedupe_fixture.sql
--   psql -d osm_dedupe_test -f geo/carrier_nodes/osm_fill_holes.sql
--   psql -d osm_dedupe_test -f geo/carrier_nodes/osm_dedupe_assert.sql
--
-- WHY IT EXISTS. osm_fill_holes.sql drops OSM features it judges to be
-- duplicates. A rule that drops too much is silent data loss, so each row
-- below is a case the rule has to decide, and five of the eleven must NOT be
-- dropped. A fixture that cannot fail the rule would not be a test.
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
          'REFUSING TO RUN. This fixture truncates osm_exchange_stage_tbl and may only run in a throwaway database named osm_dedupe_test. Current database is %. Nothing was changed.',
          current_database();
    END IF;
END
$guard$;

TRUNCATE osm_exchange_stage_tbl;

INSERT INTO osm_exchange_stage_tbl
       (osm_id, lon, lat, operator, name, ref, telecom, building)
VALUES
-- CASE 1. A real pair from Boris's run of 2026-11-28. The osmium area id is
-- the way id doubled, 2907988650 = 2 x 1453994325, so the area is provably
-- the same feature. Drop the area, keep the way.
 ('w1453994325', -117.069, 38.537, 'Frontier', '', '', 'exchange', 'yes'),
 ('a2907988650', -117.069, 38.537, 'Frontier', '', '', 'exchange', 'yes'),

-- CASE 2. An area derived from a RELATION rather than a way: the id is the
-- relation id doubled PLUS ONE. Drop the area, keep the relation.
 ('r500000',     -100.100, 40.100, 'AT&T', '', '', 'exchange', 'yes'),
 ('a1000001',    -100.100, 40.100, 'AT&T', '', '', 'exchange', 'yes'),

-- CASE 3. MUST BE KEPT. An area whose own way is absent from the extract.
-- Nothing proves it is a duplicate. This case fails if the rule is written
-- as "drop every area", which is the obvious wrong implementation.
 ('a1999999998', -95.500, 39.500, 'CenturyLink', '', '', 'exchange', 'yes'),

-- CASE 4. A POI node mapped at the same point and carrying the same tags as
-- a building way. Not an osmium artefact, so the id rule misses it and the
-- coordinate rule has to catch it. Lowest id wins.
 ('n700',        -90.250, 35.250, 'Verizon', 'Verizon CO', '', 'exchange', ''),
 ('w800',        -90.250, 35.250, 'Verizon', 'Verizon CO', '', 'exchange', 'yes'),

-- CASE 5. MUST BOTH BE KEPT. Same point, DIFFERENT operators. Two carriers
-- in one building is normal and they are not duplicates of each other.
 ('n900',        -80.100, 25.900, 'AT&T',     '', '', 'exchange', ''),
 ('n901',        -80.100, 25.900, 'Spectrum', '', '', 'exchange', ''),

-- CASE 6. MUST BOTH BE KEPT. Same operator roughly 170 m apart. The rule
-- must not collapse features merely for being close together.
 ('n1000',       -75.000, 41.000, 'Frontier', '', '', 'exchange', ''),
 ('n1001',       -75.002, 41.000, 'Frontier', '', '', 'exchange', ''),

-- CASE 7. Not an exchange. Must not appear in the keep table at all.
 ('n1100',       -70.000, 42.000, 'AT&T', '', '', 'mast', '');

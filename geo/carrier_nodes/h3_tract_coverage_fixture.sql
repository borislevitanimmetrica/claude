-- ---------------------------------------------------------------------------
-- DATA FIXTURE FOR h3_tract_coverage_build.sql. Runs AFTER
-- h3_coverage_fixture.sql in the same fresh database and BEFORE
-- carrier_footprint_extension.sql and either build. Only UPDATEs and INSERTs.
--
-- It gives every availability row of h3_coverage_fixture.sql a location id
-- and adds the cases the tract build must get right:
--
--   d1  AT&T and CenturyLink file the SAME location 555 in one hexagon of
--       an AT&T tract. AT&T gets it natively and by extension, and must
--       count it ONCE, as native.
--   c1  CenturyLink fibre hexagon c1 now holds locations in TWO tracts, so
--       it must give one row per tract, for CenturyLink and for AT&T.
--   n1  an AT&T location with no location_id: a row with 0 locations.
--   a1  already in two files, so its row must record n_files 2 and add the
--       counts, 2 plus 1.
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION
          'REFUSING TO RUN. This fixture may only run in a throwaway database named osm_dedupe_test. Current database is %. Nothing was changed.',
          current_database();
    END IF;
    IF NOT EXISTS (SELECT 1 FROM bdc_availability_tbl WHERE h3_res8_id = 'a1') THEN
        RAISE EXCEPTION 'run h3_coverage_fixture.sql first. Nothing was changed.';
    END IF;
END
$guard$;

UPDATE bdc_availability_tbl
SET location_id = right(block_geoid, 4)::bigint
WHERE location_id IS NULL;

INSERT INTO bdc_availability_tbl
       (source_file_id, carrier_key, location_id, technology, h3_res8_id,
        block_geoid) VALUES
 (1, 1, 555,  50, 'd1', '080010001001009'),
 (1, 2, 555,  50, 'd1', '080010001001010'),
 (1, 2, 777,  50, 'c1', '080010001001011'),
 (1, 1, NULL, 50, 'n1', '080010001001012');

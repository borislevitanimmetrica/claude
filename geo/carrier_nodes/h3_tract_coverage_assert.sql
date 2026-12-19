-- Assertions for h3_tract_coverage_build.sql against h3_coverage_fixture.sql
-- plus h3_tract_coverage_fixture.sql. Read only. RAISES on failure.

\echo
\echo The tract coverage the build produced.
\echo
SELECT provider_id, technology, h3_res8_id, tract_geoid, locations, n_files,
       footprint_source
FROM carrier_hex_tract_tbl
ORDER BY provider_id, technology, h3_res8_id, tract_geoid;

DO $assert$
DECLARE
    n integer := 0;
    r record;
BEGIN
    IF EXISTS (SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl
               EXCEPT
               SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tract_tbl)
       OR EXISTS (SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tract_tbl
                  EXCEPT
                  SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl) THEN
        RAISE EXCEPTION 'the tract build and carrier_hex_tbl hold different hexagons.';
    END IF;
    n := n + 1;

    SELECT * INTO r FROM carrier_hex_tract_tbl
    WHERE provider_id = 130077 AND technology = 50 AND h3_res8_id = 'd1';
    IF r IS NULL OR r.locations <> 1 OR r.footprint_source <> 'native' THEN
        RAISE EXCEPTION 'AT&T d1 should be one native location, filed by both carriers; got %', r;
    END IF;
    n := n + 1;

    IF (SELECT locations FROM carrier_hex_tract_tbl
        WHERE provider_id = 130228 AND technology = 50 AND h3_res8_id = 'd1') <> 1 THEN
        RAISE EXCEPTION 'CenturyLink d1 should be one location.';
    END IF;
    n := n + 1;

    SELECT * INTO r FROM carrier_hex_tract_tbl
    WHERE provider_id = 130077 AND technology = 50 AND h3_res8_id = 'a1';
    IF r IS NULL OR r.locations <> 3 OR r.n_files <> 2 THEN
        RAISE EXCEPTION 'AT&T a1 is in two files with 2 and 1 locations, so 3 locations and n_files 2; got %. A rerun that reprocessed a file would show 6.', r;
    END IF;
    n := n + 1;

    IF (SELECT count(*) FROM carrier_hex_tract_tbl
        WHERE provider_id = 130228 AND technology = 50 AND h3_res8_id = 'c1'
          AND footprint_source = 'native') <> 2 THEN
        RAISE EXCEPTION 'CenturyLink c1 holds locations in two tracts and should give two native rows.';
    END IF;
    n := n + 1;

    IF (SELECT count(*) FROM carrier_hex_tract_tbl
        WHERE provider_id = 130077 AND technology = 50 AND h3_res8_id = 'c1'
          AND footprint_source = 'extension') <> 2 THEN
        RAISE EXCEPTION 'AT&T should gain c1 by extension in both tracts.';
    END IF;
    n := n + 1;

    IF (SELECT locations FROM carrier_hex_tract_tbl
        WHERE provider_id = 130077 AND h3_res8_id = 'n1') IS DISTINCT FROM 0 THEN
        RAISE EXCEPTION 'AT&T n1 has only a location with no id and should be a row with 0 locations.';
    END IF;
    n := n + 1;

    IF EXISTS (SELECT 1 FROM carrier_hex_tract_tbl
               WHERE (provider_id = 130077 AND (h3_res8_id IN ('v1', 'w1') OR technology = 10))
                  OR provider_id = 999001 OR h3_res8_id = 'o1') THEN
        RAISE EXCEPTION 'out of scope, copper extension, wireless or carrierless rows were built.';
    END IF;
    n := n + 1;

    IF (SELECT count(*) FROM h3_tract_done_tbl)
       <> (SELECT count(*) FROM bdc_source_file_tbl) THEN
        RAISE EXCEPTION 'not every source file is recorded as done.';
    END IF;
    n := n + 1;

    RAISE NOTICE 'all % tract coverage assertions pass', n;
END
$assert$;

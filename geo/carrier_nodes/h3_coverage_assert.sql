-- Assertions for h3_coverage_build.sql against h3_coverage_fixture.sql.
-- Read only. RAISES on failure.

\echo
\echo The carrier hexagons the build produced.
\echo
SELECT provider_id, technology, h3_res8_id, footprint_source
FROM carrier_hex_tbl ORDER BY provider_id, technology, h3_res8_id;

DO $assert$
DECLARE n integer;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130077
                   AND technology = 50 AND h3_res8_id = 'a1'
                   AND footprint_source = 'native') THEN
        RAISE EXCEPTION 'AT&T native fibre hexagon a1 is missing.';
    END IF;
    SELECT count(*) INTO n FROM carrier_hex_tbl
    WHERE provider_id = 130077 AND technology = 50 AND h3_res8_id = 'a1';
    IF n <> 1 THEN
        RAISE EXCEPTION 'a1 appears % times for AT&T; it is in two files and must appear once.', n;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130228
                   AND technology = 50 AND h3_res8_id = 'c1'
                   AND footprint_source = 'native') THEN
        RAISE EXCEPTION 'CenturyLink native fibre hexagon c1 is missing. Extension must add, not move.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130077
                   AND technology = 50 AND h3_res8_id = 'c1'
                   AND footprint_source = 'extension') THEN
        RAISE EXCEPTION 'AT&T did not gain CenturyLink fibre hexagon c1 in Colorado, which is in the AT&T state scope.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130077
                   AND technology = 50 AND h3_res8_id = 'c0'
                   AND footprint_source = 'extension') THEN
        RAISE EXCEPTION 'AT&T did not gain CenturyLink fibre hexagon c0, in a Colorado tract AT&T already files.';
    END IF;

    IF EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130077
               AND h3_res8_id IN ('v1', 'w1')) THEN
        RAISE EXCEPTION 'AT&T gained a CenturyLink hexagon in Virginia or West Virginia, neither of which is in the AT&T state scope.';
    END IF;
    IF (SELECT count(*) FROM carrier_hex_tbl WHERE provider_id = 130228
        AND technology = 50 AND h3_res8_id IN ('v1', 'w1')) <> 2 THEN
        RAISE EXCEPTION 'CenturyLink lost its own Virginia or West Virginia fibre hexagon.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130228
                   AND technology = 10 AND h3_res8_id = 'k1') THEN
        RAISE EXCEPTION 'CenturyLink copper hexagon k1 is missing.';
    END IF;
    IF EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 130077
               AND technology = 10) THEN
        RAISE EXCEPTION 'AT&T gained copper hexagons. The extension is fibre only.';
    END IF;

    IF EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE provider_id = 999001) THEN
        RAISE EXCEPTION 'the wireless provider has carrier hexagons; technology 71 is not wireline.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM bdc_hex_any_tbl WHERE h3_res8_id = 'z1') THEN
        RAISE EXCEPTION 'hexagon z1 holds a wireless location but is missing from bdc_hex_any_tbl, so it would be treated as empty land.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM bdc_hex_any_tbl WHERE h3_res8_id = 'o1') THEN
        RAISE EXCEPTION 'hexagon o1, whose carrier_key has no carrier row, is missing from bdc_hex_any_tbl. Version 1 kept it, so the versions would disagree.';
    END IF;
    IF EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE h3_res8_id = 'o1') THEN
        RAISE EXCEPTION 'hexagon o1 became a carrier hexagon although it has no carrier.';
    END IF;

    IF EXISTS (SELECT 1 FROM carrier_hex_tbl WHERE h3_res8_id IS NULL) THEN
        RAISE EXCEPTION 'a NULL hexagon was stored.';
    END IF;

    SELECT count(*) INTO n
    FROM (SELECT DISTINCT h3_res8_id FROM carrier_hex_tbl) h
    WHERE NOT EXISTS (SELECT 1 FROM bdc_hex_any_tbl a
                      WHERE a.h3_res8_id = h.h3_res8_id);
    IF n > 0 THEN
        RAISE EXCEPTION '% carrier hexagons are missing from bdc_hex_any_tbl.', n;
    END IF;

    IF (SELECT count(*) FROM h3_coverage_done_tbl)
       <> (SELECT count(*) FROM bdc_source_file_tbl) THEN
        RAISE EXCEPTION 'not every source file is recorded as done.';
    END IF;

    -- a1, c0 and c1 for AT&T; c0, c1, v1, w1 and copper k1 for CenturyLink
    IF (SELECT count(*) FROM carrier_hex_tbl) <> 8 THEN
        RAISE EXCEPTION 'expected exactly 8 carrier hexagon rows, got %.',
            (SELECT count(*) FROM carrier_hex_tbl);
    END IF;

    RAISE NOTICE 'all 17 h3 coverage assertions pass';
END
$assert$;

-- Assertions for step5_hex_walk.py against step5_hex_fixture.py. Read only,
-- RAISES on failure.

\echo
\echo The hexagon paths the walk produced.
\echo
SELECT tract_geoid, which, interior_cells, served_cells, gap_cells,
       unknown_cells, uninterrupted
FROM step5_hex_path_tbl ORDER BY tract_geoid, which;

DO $assert$
DECLARE n integer;
BEGIN
    IF (SELECT count(*) FROM step5_hex_path_tbl) <> 4 THEN
        RAISE EXCEPTION 'expected 4 hexagon paths, got %',
            (SELECT count(*) FROM step5_hex_path_tbl);
    END IF;

    IF (SELECT uninterrupted FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000000' AND which = 'nearest') THEN
        RAISE EXCEPTION 'the path west across the gap cells was judged continuous.';
    END IF;
    IF (SELECT gap_cells FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000000' AND which = 'nearest') = 0 THEN
        RAISE EXCEPTION 'the path west found no gap cells, so the fixture is not testing the gap.';
    END IF;
    IF NOT (SELECT uninterrupted FROM step5_hex_path_tbl
            WHERE tract_geoid = '08001000000' AND which = 'second') THEN
        RAISE EXCEPTION 'the path east through served cells was judged interrupted.';
    END IF;

    -- boris 2026-11-03: a cell with no locations at all is a gap.
    IF (SELECT uninterrupted FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000003' AND which = 'nearest') THEN
        RAISE EXCEPTION 'the control nearest path was judged continuous, but it crosses cells with no locations, which are gaps under the 2026-11-03 ruling.';
    END IF;
    IF (SELECT gap_cells FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000003' AND which = 'nearest') <> 0 THEN
        RAISE EXCEPTION 'the control nearest path found located gap cells, so it is not testing that an empty cell alone interrupts.';
    END IF;
    IF (SELECT unknown_cells FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000003' AND which = 'nearest') = 0 THEN
        RAISE EXCEPTION 'the control nearest path found no empty cells, so the fixture is not testing the empty cell rule.';
    END IF;
    IF (SELECT uninterrupted FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000003' AND which = 'second') THEN
        RAISE EXCEPTION 'the control second path crosses the gap but was judged continuous.';
    END IF;

    IF (SELECT chosen_site_key FROM step5_hex_choice_tbl
        WHERE tract_geoid = '08001000000') <> 2 THEN
        RAISE EXCEPTION 'the gap tract did not move to the second site.';
    END IF;
    IF (SELECT chosen_site_key FROM step5_hex_choice_tbl
        WHERE tract_geoid = '08001000003') <> 2 THEN
        RAISE EXCEPTION 'the control did not keep its nearest site.';
    END IF;

    -- Only chunks that hold candidates are walked and marked, so the right
    -- count is the number of distinct chunks the candidates fall in, not 50.
    IF (SELECT count(*) FROM step5_hex_chunk_done_tbl)
       <> (SELECT count(DISTINCT mod(abs(('x' || substr(md5(provider_id::text
                  || ':' || technology::text || ':' || tract_geoid), 1, 8))
                  ::bit(32)::int), 50))
           FROM step5_candidate_tbl) THEN
        RAISE EXCEPTION 'chunks recorded done do not match the chunks the candidates fall in.';
    END IF;
    IF (SELECT count(*) FROM step5_hex_path_tbl)
       <> 2 * (SELECT count(*) FROM step5_candidate_tbl) THEN
        RAISE EXCEPTION 'walked paths are not twice the candidates.';
    END IF;

    SELECT count(*) INTO n FROM step5_config_tbl WHERE gap_unit <> 'one_census_tract';
    IF n > 0 THEN
        RAISE EXCEPTION 'the hexagon walk wrote to step5_config_tbl, which would change what the tract files do.';
    END IF;

    RAISE NOTICE 'all 14 step 5 hexagon assertions pass';
END
$assert$;

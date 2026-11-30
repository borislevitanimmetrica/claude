-- Assertions for step5_hex_reach.py against step5_hex_fixture.py. Read only,
-- RAISES on failure.

\echo
\echo The route test paths, beside the straight line verdicts.
\echo
SELECT r.tract_geoid, r.which, r.how, r.component_cells,
       a.uninterrupted AS straight_line
FROM step5_hex_reach_tbl r
JOIN step5_hex_path_tbl a
  ON a.provider_id = r.provider_id AND a.technology = r.technology
 AND a.tract_geoid = r.tract_geoid AND a.which = r.which
ORDER BY r.tract_geoid, r.which;

DO $assert$
DECLARE n integer := 0;
BEGIN
    IF (SELECT count(*) FROM step5_hex_reach_tbl) <> 4 THEN
        RAISE EXCEPTION 'expected 4 route test paths, got %',
            (SELECT count(*) FROM step5_hex_reach_tbl);
    END IF;
    n := n + 1;

    IF (SELECT reachable FROM step5_hex_reach_tbl
        WHERE tract_geoid = '08001000000' AND which = 'nearest') THEN
        RAISE EXCEPTION 'the path west across the gap band found a route, but there is no loop round that band. The route test stepped on unserved cells.';
    END IF;
    n := n + 1;

    IF (SELECT how FROM step5_hex_reach_tbl
        WHERE tract_geoid = '08001000000' AND which = 'second') <> 'served route' THEN
        RAISE EXCEPTION 'the path east through served cells was not found as a served route.';
    END IF;
    n := n + 1;

    IF (SELECT how FROM step5_hex_reach_tbl
        WHERE tract_geoid = '08001000003' AND which = 'nearest') <> 'served route' THEN
        RAISE EXCEPTION 'the control nearest path did not go round the empty band by the loop.';
    END IF;
    n := n + 1;

    IF (SELECT uninterrupted FROM step5_hex_path_tbl
        WHERE tract_geoid = '08001000003' AND which = 'nearest') THEN
        RAISE EXCEPTION 'the straight line also finds the control nearest path continuous, so the fixture does not show the two tests disagreeing.';
    END IF;
    n := n + 1;

    IF (SELECT reachable FROM step5_hex_reach_tbl
        WHERE tract_geoid = '08001000003' AND which = 'second') THEN
        RAISE EXCEPTION 'the control second path crosses the gap band, which has no loop, but found a route.';
    END IF;
    n := n + 1;

    IF (SELECT chosen_site_key FROM step5_hex_reach_choice_tbl
        WHERE tract_geoid = '08001000000') <> 2 THEN
        RAISE EXCEPTION 'the gap tract did not move to the second site under the route test.';
    END IF;
    n := n + 1;

    IF (SELECT reason FROM step5_hex_reach_choice_tbl
        WHERE tract_geoid = '08001000003') <> 'nearest, it has a served route' THEN
        RAISE EXCEPTION 'the control did not keep its nearest site for having a served route.';
    END IF;
    n := n + 1;

    IF (SELECT count(*) FROM step5_hex_reach_meta_tbl) <> 1 THEN
        RAISE EXCEPTION 'expected one route test meta row, got %',
            (SELECT count(*) FROM step5_hex_reach_meta_tbl);
    END IF;
    n := n + 1;

    RAISE NOTICE 'all % step 5 route test assertions pass', n;
END
$assert$;

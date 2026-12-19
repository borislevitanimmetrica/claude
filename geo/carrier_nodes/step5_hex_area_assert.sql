-- Assertions for step5_hex_area.py against step5_hex_area_fixture.py. Read
-- only, RAISES on failure.

\echo
\echo The area test paths, beside option B.
\echo
SELECT a.tract_geoid, a.which, a.reachable, a.tract_hexes, a.tract_locations,
       a.connected_hexes, a.connected_locations, a.obstacle_band,
       r.how AS option_b
FROM step5_hex_area_tbl a
JOIN step5_hex_reach_tbl r
  ON r.provider_id = a.provider_id AND r.technology = a.technology
 AND r.tract_geoid = a.tract_geoid AND r.which = a.which
ORDER BY a.tract_geoid, a.which;

SELECT tract_geoid, chosen_site_key, reason, any_node_site_key,
       round(any_node_km::numeric, 1) AS any_node_km, any_node_basis,
       connected_nodes
FROM step5_hex_area_choice_tbl ORDER BY tract_geoid;

DO $assert$
DECLARE
    n integer := 0;
    r record;
BEGIN
    IF (SELECT count(*) FROM step5_hex_area_tbl) <> 4 THEN
        RAISE EXCEPTION 'expected 4 area paths, got %', (SELECT count(*) FROM step5_hex_area_tbl);
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_tbl
    WHERE tract_geoid = '08001000000' AND which = 'nearest';
    IF r.reachable OR r.obstacle_band <> '2' OR r.tract_hexes <> 8 OR r.tract_locations <> 38 THEN
        RAISE EXCEPTION 'tract A nearest should be unconnected behind an obstacle of exactly 2, over 8 hexagons and 38 locations; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_tbl
    WHERE tract_geoid = '08001000000' AND which = 'second';
    IF NOT r.reachable OR r.connected_hexes <> 7 OR r.connected_locations <> 35 THEN
        RAISE EXCEPTION 'tract A second should connect by its blob, 7 hexagons and 35 locations; got %', r;
    END IF;
    n := n + 1;

    IF (SELECT reachable FROM step5_hex_reach_tbl
        WHERE tract_geoid = '08001000000' AND which = 'second') THEN
        RAISE EXCEPTION 'option B found a route from the tract A centroid, so the fixture does not show the case C exists for.';
    END IF;
    n := n + 1;

    IF (SELECT obstacle_band FROM step5_hex_area_tbl
        WHERE tract_geoid = '08001000003' AND which = 'nearest') <> 'more than 10'
       OR (SELECT obstacle_band FROM step5_hex_area_tbl
           WHERE tract_geoid = '08001000003' AND which = 'second') <> 'more than 10' THEN
        RAISE EXCEPTION 'both tract B paths should be unconnected behind more than 10 hexagons.';
    END IF;
    n := n + 1;

    IF (SELECT chosen_site_key FROM step5_hex_area_choice_tbl
        WHERE tract_geoid = '08001000000') <> 2 THEN
        RAISE EXCEPTION 'tract A did not move to its second site S2.';
    END IF;
    n := n + 1;

    IF (SELECT reason FROM step5_hex_area_choice_tbl
        WHERE tract_geoid = '08001000003') <> 'nearest, the tract connects to neither' THEN
        RAISE EXCEPTION 'tract B should keep its nearest site for want of either.';
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_choice_tbl WHERE tract_geoid = '08001000000';
    IF r.any_node_site_key <> 2 OR r.any_node_basis <> 'nearest connected node' OR r.connected_nodes <> 2 THEN
        RAISE EXCEPTION 'tract A connects to S2 and the further S4, and the any node choice should be the nearer S2; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_choice_tbl WHERE tract_geoid = '08001000003';
    IF r.any_node_site_key <> 2 OR r.any_node_basis <> 'nearest node, none connected'
       OR r.connected_nodes <> 0 THEN
        RAISE EXCEPTION 'tract B connects only to S3, beyond the step 4 range, so it should fall back to its nearest node S2 with no connected node; got %', r;
    END IF;
    n := n + 1;

    IF EXISTS (SELECT 1 FROM step5_hex_area_all_tbl WHERE site_key = 5) THEN
        RAISE EXCEPTION 'the any node choice took S5, an OSM exchange building, for a pair step 4 placed on ITDK nodes.';
    END IF;
    n := n + 1;

    IF (SELECT count(*) FROM step5_hex_area_meta_tbl) <> 1 THEN
        RAISE EXCEPTION 'expected one meta row.';
    END IF;
    n := n + 1;

    RAISE NOTICE 'all % step 5 area assertions pass', n;
END
$assert$;

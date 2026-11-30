-- Assertions for step5_promote.sql and step5_hex_area_noncand.py against
-- step5_hex_area_fixture.py. Read only, RAISES on failure.

\echo
\echo The step 5 result.
\echo
SELECT tract_geoid, site_key, round(site_km::numeric, 2) AS site_km, reason,
       step5_rule
FROM step5_site_tbl ORDER BY tract_geoid;

\echo
\echo The measurement of the pairs that were never candidates.
\echo
SELECT tract_geoid, nearest_site_key, nearest_connected, any_node_site_key,
       round(any_node_km::numeric, 2) AS any_node_km, basis, connected_nodes
FROM step5_hex_area_noncand_tbl ORDER BY tract_geoid;

DO $assert$
DECLARE
    n integer := 0;
    r record;
BEGIN
    IF (SELECT count(*) FROM step5_site_tbl) <> (SELECT count(*) FROM step4_osm_tbl)
       OR (SELECT count(*) FROM step5_site_tbl) <> 6 THEN
        RAISE EXCEPTION 'step5_site_tbl should hold the 6 step 4 pairs, got %', (SELECT count(*) FROM step5_site_tbl);
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_site_tbl WHERE tract_geoid = '08001000000';
    IF r.site_key <> 2 OR r.reason <> 'the step 4 second site, the nearest node it connects to' THEN
        RAISE EXCEPTION 'tract A should take S2 as its nearest connected node; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_site_tbl WHERE tract_geoid = '08001000003';
    IF r.site_key <> 2 OR r.reason <> 'nearest, the tract connects to no node'
       OR abs(r.site_km - 155.6) > 0.01 THEN
        RAISE EXCEPTION 'tract B connects to no node in range and should keep its nearest node S2 at 155.6 km; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_site_tbl WHERE tract_geoid = '08001000005';
    IF r.site_key <> 1 OR r.reason <> 'nearest, never a candidate' THEN
        RAISE EXCEPTION 'tract C was never a candidate and must keep its step 4 nearest node S1 until boris rules; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_site_tbl WHERE tract_geoid = '08001000007';
    IF r.site_key IS NOT NULL OR r.reason <> 'unplaced, no site in range' THEN
        RAISE EXCEPTION 'tract E is unplaced and must stay so; got %', r;
    END IF;
    n := n + 1;

    IF to_regclass('step5_site_tract_tbl') IS NULL THEN
        RAISE EXCEPTION 'the tract walk result is gone; it must be kept in step5_site_tract_tbl.';
    END IF;
    IF (SELECT site_key FROM step5_site_tract_tbl WHERE tract_geoid = '08001000000') <> 2
       OR EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_name = 'step5_site_tract_tbl' AND column_name = 'step5_rule') THEN
        RAISE EXCEPTION 'step5_site_tract_tbl does not hold the tract walk result.';
    END IF;
    n := n + 1;

    IF (SELECT count(*) FROM step5_hex_area_noncand_tbl) <> 3 THEN
        RAISE EXCEPTION 'the measurement should hold the 3 placed pairs that are not candidates, got %',
          (SELECT count(*) FROM step5_hex_area_noncand_tbl);
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_noncand_tbl WHERE tract_geoid = '08001000005';
    IF r.nearest_connected OR r.any_node_site_key <> 2 OR r.connected_nodes <> 2 THEN
        RAISE EXCEPTION 'tract C connects to S2 and S4 and not to its nearest S1, and should measure as moving to S2; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_noncand_tbl WHERE tract_geoid = '08001000006';
    IF NOT r.nearest_connected OR r.any_node_site_key <> 3 THEN
        RAISE EXCEPTION 'tract D connects to its nearest node S3 and should keep it; got %', r;
    END IF;
    n := n + 1;

    SELECT * INTO r FROM step5_hex_area_noncand_tbl WHERE tract_geoid = '08001000004';
    IF NOT r.nearest_connected OR r.any_node_site_key <> 1 OR r.connected_nodes <> 3 THEN
        RAISE EXCEPTION 'tract F connects to S1, S2 and S4 and should keep its nearest S1; got %', r;
    END IF;
    n := n + 1;

    RAISE NOTICE 'all % step 5 promotion assertions pass', n;
END
$assert$;

-- Assertions for step4_node.sql and step5_node_assign.py against
-- step5_node_fixture.sql. Read only, RAISES on failure.

DO $assert$
DECLARE got text;
BEGIN
    SELECT string_agg(tract_geoid || ':' || coalesce(node_id::text, '-') || ':' || basis, ',' ORDER BY tract_geoid)
      INTO got FROM step5_node_site_tbl
    WHERE tract_geoid IN ('08001000000', '08001000003', '08001000004', '08001000005', '08001000006', '08001000007');
    IF got IS DISTINCT FROM '08001000000:2:nearest connected node,08001000003:4:nearest node, none connected,08001000004:1:nearest connected node,08001000005:1:nearest node, connected only beyond the limit,08001000006:3:nearest connected node,08001000007:-:unplaced, no node in range' THEN
        RAISE EXCEPTION 'step 5 on nodes gave %', got;
    END IF;
    SELECT string_agg(tract_geoid || ':' || coalesce(node_id::text, '-') || ':' || coalesce(second_node_id::text, '-'), ',' ORDER BY tract_geoid)
      INTO got FROM step4_node_tbl
    WHERE tract_geoid IN ('08001000000', '08001000003', '08001000006', '08001000007');
    IF got IS DISTINCT FROM '08001000000:1:2,08001000003:4:2,08001000006:3:-,08001000007:-:-' THEN
        RAISE EXCEPTION 'step 4 on nodes gave %', got;
    END IF;
    RAISE NOTICE 'all step 5 node assertions pass';
END
$assert$;

-- Assertions for step6_ip_node.sql against step6_ip_node_fixture.sql.
-- Read only, RAISES on failure.

DO $assert$
DECLARE got text;
BEGIN
    SELECT string_agg(network || ':' || outcome || ':' || array_to_string(carriers, '/') || ':' || coalesce(provider_id::text, '-'),
                      ',' ORDER BY network)
      INTO got FROM ip_node_range_tbl;
    IF got IS DISTINCT FROM '10.1.0.0/24:placed:900001:900001,'
        '10.1.1.0/24:placed:900001:900001,'
        '10.1.2.0/24:no node of the carrier within building_max_km():900001:-,'
        '10.1.6.0/24:nodes of several carriers within building_max_km():900001/900002:-,'
        '10.1.7.0/24:placed:900001:900001,'
        '10.1.10.0/24:no node of the carrier within 25 km:900001:-,'
        '10.1.13.0/24:not placed, its ip-api ZIP has no ZCTA:900001:-,'
        '10.1.14.0/24:not placed, its ip-api ZIP has no ZCTA:900001:-,'
        '10.1.15.0/24:not placed, its ip-api ZIP has no ZCTA:900001:-' THEN
        RAISE EXCEPTION 'step 6 outcomes gave %', got;
    END IF;
    SELECT string_agg(network || ':' || merge_group || ':' || node_id || ':' || round(km::numeric, 1),
                      ',' ORDER BY network, merge_group)
      INTO got FROM ip_node_tbl;
    IF got IS DISTINCT FROM '10.1.0.0/24:broadband:2:0.5,10.1.1.0/24:broadband:1:0.3,'
        '10.1.1.0/24:dsl:5:0.5,10.1.7.0/24:broadband:4:0.0' THEN
        RAISE EXCEPTION 'step 6 nodes gave %', got;
    END IF;
    SELECT round(nearest_km::numeric, 1)::text INTO got
    FROM ip_node_range_tbl WHERE network = '10.1.2.0/24';
    IF got IS DISTINCT FROM '3.0' THEN
        RAISE EXCEPTION 'step 6 nearest distance beyond the limit gave %', got;
    END IF;
    SELECT string_agg(node_id || ':' || role || ':' || ranges_zcta || '/' || ranges_no_zcta || '/' || ranges_no_zip, ',' ORDER BY node_id)
      INTO got FROM node_role_tbl;
    IF got IS DISTINCT FROM '1:customer proximate:1/0/0,2:customer proximate:1/1/0,3:infrastructure:0/1/0,'
        '4:infrastructure:0/1/1,5:customer proximate:1/0/0,6:no evidence:0/0/0' THEN
        RAISE EXCEPTION 'node roles gave %', got;
    END IF;
    RAISE NOTICE 'all step 6 assertions pass';
END
$assert$;

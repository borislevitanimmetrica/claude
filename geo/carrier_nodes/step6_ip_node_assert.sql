-- Assertions for step6_ip_node.sql against step6_ip_node_fixture.sql.
-- Read only, RAISES on failure.

DO $assert$
DECLARE got text;
BEGIN
    SELECT string_agg(network || ':' || outcome || ':' || id_source || ':' || coalesce(provider_id::text, '-'),
                      ',' ORDER BY network)
      INTO got FROM ip_node_range_tbl;
    IF got IS DISTINCT FROM '10.1.0.0/24:placed:isp name and ASN:900001,'
        '10.1.1.0/24:placed:isp name:900001,'
        '10.1.2.0/24:no node of the carrier within building_max_km():isp name:-,'
        '10.1.4.0/24:placed:ASN:900001,'
        '10.1.5.0/24:isp name and ASN name different carriers:isp name and ASN name different carriers:-,'
        '10.1.6.0/24:nodes of several carriers within building_max_km():ASN, several carriers:-,'
        '10.1.7.0/24:placed:ASN, several carriers:900001,'
        '10.1.9.0/24:no carrier identified:no carrier identified:-,'
        '10.1.10.0/24:no node of the carrier within 25 km:isp name:-' THEN
        RAISE EXCEPTION 'step 6 outcomes gave %', got;
    END IF;
    SELECT string_agg(network || ':' || merge_group || ':' || node_id || ':' || round(km::numeric, 1),
                      ',' ORDER BY network, merge_group)
      INTO got FROM ip_node_tbl;
    IF got IS DISTINCT FROM '10.1.0.0/24:broadband:2:0.5,10.1.1.0/24:broadband:1:0.3,'
        '10.1.1.0/24:dsl:5:0.5,10.1.4.0/24:broadband:4:1.0,10.1.7.0/24:broadband:4:0.0' THEN
        RAISE EXCEPTION 'step 6 nodes gave %', got;
    END IF;
    SELECT round(nearest_km::numeric, 1)::text INTO got
    FROM ip_node_range_tbl WHERE network = '10.1.2.0/24';
    IF got IS DISTINCT FROM '3.0' THEN
        RAISE EXCEPTION 'step 6 nearest distance beyond the limit gave %', got;
    END IF;
    RAISE NOTICE 'all step 6 assertions pass';
END
$assert$;

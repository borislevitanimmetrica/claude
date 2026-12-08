-- Assertions for step6_ip_node.sql against step6_ip_node_fixture.sql.
-- Read only, RAISES on failure.

DO $assert$
DECLARE got text;
BEGIN
    SELECT string_agg(network || ':' || outcome || ':' || array_to_string(carriers, '/') || ':' || coalesce(provider_id::text, '-')
                      || ':' || zip_class || ':' || coalesce(zip_basis, '-'),
                      ',' ORDER BY network)
      INTO got FROM ip_node_range_tbl;
    IF got IS DISTINCT FROM '10.1.0.0/24:placed:900001:900001:street ZIP:ZCTA,'
        '10.1.1.0/24:placed:900001:900001:street ZIP:ZCTA,'
        '10.1.2.0/24:no node of the carrier within building_max_km():900001:-:street ZIP:ZCTA,'
        '10.1.6.0/24:nodes of several carriers within building_max_km():900001/900002:-:no ZIP:-,'
        '10.1.7.0/24:placed:900001:900001:no ZIP:-,'
        '10.1.10.0/24:no node of the carrier within 25 km:900001:-:no ZIP:-,'
        '10.1.13.0/24:not placed, its ip-api ZIP is a P.O. box ZIP, transit:900001:-:P.O. box ZIP:-,'
        '10.1.14.0/24:not placed, its ip-api ZIP is a P.O. box ZIP, transit:900001:-:P.O. box ZIP:-,'
        '10.1.15.0/24:not placed, its ip-api ZIP is a P.O. box ZIP, transit:900001:-:P.O. box ZIP:-,'
        '10.1.16.0/24:placed:900001:900001:street ZIP:TIGER address ranges,'
        '10.1.17.0/24:placed:900001:900001:street ZIP:Kiro knowledge,'
        '10.1.18.0/24:not placed, its single-building ZIP is an ip-api fallback:900001:-:fallback ZIP:ip-api fallback,'
        '10.1.19.0/24:placed:900001:900001:street ZIP:TIGER address ranges,'
        '10.1.20.0/24:not placed, its ip-api ZIP is a P.O. box ZIP, transit:900001:-:P.O. box ZIP:-,'
        '10.1.21.0/24:no node of the carrier within building_max_km():900001:-:street ZIP:ZCTA,'
        '10.1.22.0/24:no node of the carrier within building_max_km():900001:-:street ZIP:ZCTA,'
        '10.1.23.0/24:not placed, its single-building ZIP is an ip-api fallback:900001:-:fallback ZIP:ip-api fallback,'
        '10.1.24.0/24:no node of the carrier within 25 km:900001:-:street ZIP:ZCTA' THEN
        RAISE EXCEPTION 'step 6 outcomes gave %', got;
    END IF;
    SELECT string_agg(network || ':' || merge_group || ':' || node_id || ':' || round(km::numeric, 1),
                      ',' ORDER BY network, merge_group)
      INTO got FROM ip_node_tbl;
    IF got IS DISTINCT FROM '10.1.0.0/24:broadband:2:0.5,10.1.1.0/24:broadband:1:0.3,'
        '10.1.1.0/24:dsl:5:0.5,10.1.7.0/24:broadband:4:0.0,'
        '10.1.16.0/24:broadband:20:0.0,10.1.17.0/24:broadband:2:0.3,10.1.19.0/24:broadband:20:0.0' THEN
        RAISE EXCEPTION 'step 6 nodes gave %', got;
    END IF;
    SELECT round(nearest_km::numeric, 1)::text INTO got
    FROM ip_node_range_tbl WHERE network = '10.1.2.0/24';
    IF got IS DISTINCT FROM '3.0' THEN
        RAISE EXCEPTION 'step 6 nearest distance beyond the limit gave %', got;
    END IF;
    SELECT string_agg(node_id || ':' || role || ':' || ranges_street_zip || '/' || ranges_po_box_zip || '/' || ranges_fallback_zip || '/' || ranges_no_zip, ',' ORDER BY node_id)
      INTO got FROM node_role_tbl;
    IF got IS DISTINCT FROM '1:customer proximate:1/0/0/0,2:customer proximate:2/1/1/0,3:infrastructure:0/1/0/0,'
        '4:infrastructure:0/1/0/1,5:customer proximate:1/0/0/0,6:no evidence:0/0/0/0,20:customer proximate:2/0/0/0,21:no evidence:0/0/0/0,22:no evidence:0/0/1/0,23:no evidence:0/0/0/0' THEN
        RAISE EXCEPTION 'node roles gave %', got;
    END IF;
    SELECT string_agg(node_id || ':' || coalesce(interconnect::text, '-'), ',' ORDER BY node_id)
           || '|' || (SELECT string_agg(node_id || '=' || dropped_devices_read, ',' ORDER BY node_id) FROM node_role_tbl WHERE dropped_devices_read > 0)
      INTO got FROM node_role_tbl;
    IF got IS DISTINCT FROM '1:-,2:true,3:-,4:true,5:false,6:true,20:-,21:-,22:-,23:-|4=1' THEN
        RAISE EXCEPTION 'interconnect marks gave %', got;
    END IF;
    SELECT string_agg(network || ':' || location || ':' || coalesce(street_address, '-') || ':' || round(lat::numeric, 4) || ':' || round(ipapi_lat::numeric, 4), ',' ORDER BY network)
      INTO got FROM ip_node_range_tbl WHERE network IN ('10.1.16.0/24', '10.1.17.0/24', '10.1.18.0/24', '10.1.19.0/24');
    IF got IS DISTINCT FROM '10.1.16.0/24:moved to its single-building ZIP:1600-1698 Pennsylvania Ave NW:38.8986:38.8986,'
        '10.1.17.0/24:ip-api:-:39.0000:39.0000,10.1.18.0/24:ip-api, a fallback single-building ZIP:350-356 5th Ave:39.0000:39.0000,'
        '10.1.19.0/24:moved to its single-building ZIP:1600-1698 Pennsylvania Ave NW:38.8986:39.0000' THEN
        RAISE EXCEPTION 'moves to the building gave %', got;
    END IF;
    RAISE NOTICE 'all step 6 assertions pass';
END
$assert$;

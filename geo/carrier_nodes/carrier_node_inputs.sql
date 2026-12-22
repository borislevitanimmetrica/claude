-- ---------------------------------------------------------------------------
-- INPUTS TO THE NODE MERGE. Run by carrier_node_merge.py, safe to run by
-- hand. Builds two derived tables and changes nothing else:
--
--   headend_node_device_tbl    one row per ITDK device, carrier and
--                              technology. The devices are selected EXACTLY
--                              as tech_serves_gated.sql selects them for the
--                              current sites, but are NOT averaged by city:
--                              boris, merge devices, city averages are not
--                              useful.
--   headend_node_building_tbl  one row per OSM exchange building, carrier and
--                              technology, as step 4 already uses them in
--                              provider_tech_site_osm_tbl, with the address
--                              from osm_building_addr_tbl.
--
-- Only technologies 10, 40 and 50 are kept, the wireline technologies the
-- footprint and step 4 use. Devices of other technologies are counted, not
-- kept.
--
-- LAST CARRIER HOP. Each device row carries how many traceroutes ended at
-- it, so the merge can keep only customer-proximate devices (boris ruling
-- c, 2026-12-01, reversible: carrier_node_merge.py --devices all). A trace
-- counts when geo/main.go classified it 'reached': last_hop_ip is then the
-- responding hop nearest the destination after skipping the destination
-- itself, customer equipment and hops in the destination's own domain, and
-- it has a hostname. Two sources:
--   ovt_places_usa_ip_trace         landmark traces, required; a row whose
--                                   last hop is the traced address itself
--                                   (written before that was fixed) is not
--                                   counted
--   ip2city_dbiplite_traceroute_tbl range traces, probe_method mtr-icmp or
--                                   mtr-udp only (ip-api rows carry no
--                                   router), and not a last hop inside the
--                                   traced range; used only where its
--                                   columns exist, else a NOTICE says so
-- 'reached-unnamed' traces are counted separately and do not make a device
-- a last hop: main.go notes an unnamed hop cannot be tested for customer
-- ownership. The report counts what including them would add.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql
\ir osm_building_attr.sql

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(v.t || '.' || v.c, ', ') INTO missing
    FROM (VALUES ('node_asn_wide_tbl', 'node_ip'), ('node_asn_wide_tbl', 'lat'),
                 ('node_asn_wide_tbl', 'lon'), ('node_asn_wide_tbl', 'city'),
                 ('node_asn_wide_tbl', 'region_eff'), ('node_asn_wide_tbl', 'grade'),
                 ('node_asn_wide_tbl', 'origin_asn'),
                 ('node_out_of_scope_tbl', 'node_ip'),
                 ('asn_bdc_brand_map_tbl', 'asn'), ('asn_bdc_brand_map_tbl', 'decision'),
                 ('asn_bdc_brand_map_tbl', 'bdc_provider_id'),
                 ('asn_bdc_brand_map_tbl', 'bdc_brand_name'),
                 ('asn_technology_tbl', 'asn'), ('asn_technology_tbl', 'technology'),
                 ('brand_discriminable_tbl', 'provider_id'),
                 ('brand_discriminable_tbl', 'brand_name'),
                 ('brand_discriminable_tbl', 'apply_serving_rule'),
                 ('brand_tech_tbl', 'provider_id'), ('brand_tech_tbl', 'brand_name'),
                 ('brand_tech_tbl', 'technology'),
                 ('tech_serves_tbl', 'verdict'), ('tech_serves_tbl', 'serves'),
                 ('carrier_brand_scope_tbl', 'brand_name'),
                 ('carrier_brand_scope_tbl', 'in_scope'),
                 ('provider_tech_site_osm_tbl', 'osm_id'),
                 ('provider_tech_site_osm_tbl', 'source'),
                 ('provider_tech_site_osm_tbl', 'provider_id'),
                 ('provider_tech_site_osm_tbl', 'brand_name'),
                 ('provider_tech_site_osm_tbl', 'technology'),
                 ('provider_tech_site_osm_tbl', 'lat'),
                 ('provider_tech_site_osm_tbl', 'lon'),
                 ('osm_building_addr_tbl', 'osm_id'), ('osm_building_addr_tbl', 'source'),
                 ('osm_building_addr_tbl', 'street_line'),
                 ('osm_building_addr_tbl', 'locality'), ('osm_building_addr_tbl', 'state'),
                 ('osm_building_addr_tbl', 'postcode'),
                 ('osm_exchange_addr_fill_tbl', 'osm_id'),
                 ('osm_exchange_addr_fill_tbl', 'status'),
                 ('osm_exchange_addr_fill_tbl', 'locality'), ('osm_exchange_addr_fill_tbl', 'state'),
                 ('osm_exchange_stage_tbl', 'osm_id'),
                 ('osm_building_attr_tbl', 'attribution'),
                 ('ovt_places_usa_ip_trace', 'ip'), ('ovt_places_usa_ip_trace', 'last_hop_ip'),
                 ('ovt_places_usa_ip_trace', 'status')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = v.t AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was built.', missing;
    END IF;
    SELECT string_agg(v.t, ', ') INTO missing
    FROM (VALUES ('fcc_earth_station_site_tbl'), ('fcc_earth_station_attr_tbl')) AS v(t)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by fcc_earth_station_attr.py.%';
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by fcc_earth_station_attr.py: %. Run python3 /home/boris/geo/src/claude/geo/carrier_nodes/fcc_earth_station_attr.py first. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

-- NEVER REPLACE A TABLE THIS FILE DID NOT BUILD. The first version of the
-- merge tried to drop carrier_node_tbl, which already existed on boris's
-- database as the ITDK hostname table with two views on it; only the
-- dependent views stopped it. So each table below is replaced only when it
-- is absent or carries this file's own comment.
DO $own$
DECLARE clash text;
BEGIN
    SELECT string_agg(c.relname, ', ') INTO clash
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = current_schema()
    WHERE c.relname IN ('headend_node_device_tbl', 'headend_node_building_tbl')
      AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE '%Built by carrier_node_inputs.sql.%';
    IF clash IS NOT NULL THEN
        RAISE EXCEPTION 'these tables already exist and were not built by carrier_node_inputs.sql: %. NOTHING WAS DROPPED. Tell me what they are before anything replaces them.', clash;
    END IF;
END
$own$;

DROP TABLE IF EXISTS headend_last_hop_tmp;
CREATE TEMP TABLE headend_last_hop_tmp (
    ip inet NOT NULL, landmark_traces integer NOT NULL, range_traces integer NOT NULL,
    unnamed_traces integer NOT NULL);
DO $lasthop$
DECLARE n_cols integer;
BEGIN
    SELECT count(*) INTO n_cols FROM information_schema.columns
    WHERE table_schema = current_schema() AND table_name = 'ip2city_dbiplite_traceroute_tbl'
      AND column_name IN ('network', 'last_hop_ip', 'status', 'probe_method');
    IF n_cols = 4 THEN
        EXECUTE $q$
        INSERT INTO headend_last_hop_tmp
        SELECT ip, sum(l)::integer, sum(r)::integer, sum(u)::integer FROM (
            SELECT last_hop_ip AS ip, count(*) FILTER (WHERE status = 'reached') AS l, 0 AS r,
                   count(*) FILTER (WHERE status = 'reached-unnamed') AS u
            FROM ovt_places_usa_ip_trace
            WHERE last_hop_ip IS NOT NULL AND last_hop_ip IS DISTINCT FROM ip
              AND status IN ('reached', 'reached-unnamed')
            GROUP BY last_hop_ip
            UNION ALL
            SELECT last_hop_ip, 0, count(*) FILTER (WHERE status = 'reached'),
                   count(*) FILTER (WHERE status = 'reached-unnamed')
            FROM ip2city_dbiplite_traceroute_tbl
            WHERE last_hop_ip IS NOT NULL AND NOT (last_hop_ip <<= network)
              AND probe_method IN ('mtr-icmp', 'mtr-udp')
              AND status IN ('reached', 'reached-unnamed')
            GROUP BY last_hop_ip) x
        GROUP BY ip $q$;
        RAISE NOTICE 'last carrier hops taken from the landmark traces and the range traces';
    ELSE
        INSERT INTO headend_last_hop_tmp
        SELECT last_hop_ip, count(*) FILTER (WHERE status = 'reached'), 0,
               count(*) FILTER (WHERE status = 'reached-unnamed')
        FROM ovt_places_usa_ip_trace
        WHERE last_hop_ip IS NOT NULL AND last_hop_ip IS DISTINCT FROM ip
          AND status IN ('reached', 'reached-unnamed')
        GROUP BY last_hop_ip;
        RAISE NOTICE 'last carrier hops taken from the landmark traces ONLY: ip2city_dbiplite_traceroute_tbl lacks one of network, last_hop_ip, status, probe_method, so range traces were not used';
    END IF;
END
$lasthop$;
CREATE INDEX ON headend_last_hop_tmp (ip);
ANALYZE headend_last_hop_tmp;

-- THE SITES STEP D ACCEPTED, headend_llm_find.py, when it has run. A table of
-- that name it did not build stops the run; an absent one adds no buildings
-- and says so.
DROP TABLE IF EXISTS headend_llm_site_tmp;
CREATE TEMP TABLE headend_llm_site_tmp (
    site_id text, provider_id integer, technology smallint, lat double precision, lon double precision,
    street_line text, locality text, state text, postcode text);
DO $llm$
BEGIN
    IF to_regclass('headend_llm_site_tbl') IS NULL THEN
        RAISE NOTICE 'headend_llm_site_tbl is absent, so no LLM headend sites are added; headend_llm_find.py builds it';
    ELSIF coalesce(obj_description(to_regclass('headend_llm_site_tbl'), 'pg_class'), '') NOT LIKE '%Built by headend_llm_find.py.%' THEN
        RAISE EXCEPTION 'headend_llm_site_tbl exists and was not built by headend_llm_find.py. Nothing was built.';
    ELSE
        EXECUTE $q$
        INSERT INTO headend_llm_site_tmp
        SELECT site_id, provider_id, technology, lat, lon, street_line, locality, state, postcode
        FROM headend_llm_site_tbl$q$;
        RAISE NOTICE 'LLM headend sites added from headend_llm_site_tbl';
    END IF;
END
$llm$;

BEGIN;
DROP TABLE IF EXISTS headend_node_device_all_tmp;
CREATE TEMP TABLE headend_node_device_all_tmp AS
WITH in_scope AS (
    SELECT n.node_ip, n.lat, n.lon, n.city, n.region_eff, n.grade, n.origin_asn
    FROM node_asn_wide_tbl n
    WHERE n.origin_asn IS NOT NULL
      AND n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.grade <> 'facility'
      AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                      WHERE x.node_ip = n.node_ip)
), node_brand AS (
    SELECT s.node_ip, s.lat, s.lon, s.city, s.region_eff, s.grade,
           m.bdc_provider_id, m.bdc_brand_name, t.technology AS verdict
    FROM in_scope s
    JOIN asn_bdc_brand_map_tbl m ON m.asn = s.origin_asn
    LEFT JOIN asn_technology_tbl t ON t.asn = s.origin_asn
    WHERE m.decision = 'brand'
      AND m.bdc_provider_id IS NOT NULL
      AND m.bdc_brand_name IS NOT NULL
)
SELECT DISTINCT nb.node_ip, nb.lat, nb.lon, nb.city, nb.region_eff, nb.grade,
       nb.bdc_provider_id AS provider_id, nb.bdc_brand_name AS brand_name,
       bt.technology
FROM node_brand nb
JOIN brand_discriminable_tbl d
  ON d.provider_id = nb.bdc_provider_id
 AND d.brand_name  = nb.bdc_brand_name
JOIN brand_tech_tbl bt
  ON bt.provider_id = nb.bdc_provider_id
 AND bt.brand_name  = nb.bdc_brand_name
WHERE (NOT d.apply_serving_rule
    OR nb.verdict IS NULL
    OR EXISTS (SELECT 1 FROM tech_serves_tbl sv
               WHERE sv.verdict = nb.verdict
                 AND sv.serves  = bt.technology))
  AND NOT EXISTS (SELECT 1 FROM carrier_brand_scope_tbl k
                  WHERE k.brand_name = nb.bdc_brand_name
                    AND k.in_scope IS FALSE);

DROP TABLE IF EXISTS headend_node_device_tbl;
CREATE TABLE headend_node_device_tbl AS
SELECT d.node_ip, d.provider_id, d.brand_name, d.technology::smallint AS technology,
       d.lat, d.lon, d.city, d.region_eff, d.grade,
       coalesce(h.landmark_traces, 0) AS landmark_last_hop_traces,
       coalesce(h.range_traces, 0) AS range_last_hop_traces,
       coalesce(h.unnamed_traces, 0) AS unnamed_last_hop_traces,
       coalesce(h.landmark_traces + h.range_traces, 0) > 0 AS last_hop,
       'no topology'::text AS edge,
       NULL::boolean AS other_carrier_neighbour
FROM headend_node_device_all_tmp d
LEFT JOIN headend_last_hop_tmp h ON h.ip = d.node_ip
WHERE d.technology IN (10, 40, 50);

-- WHERE A DEVICE SITS ABOVE THE CUSTOMERS, from the ITDK topology.
-- boris 2026-12-04, option a: drop devices that are several links above
-- the routers next to the customers. The router next to the customers is
-- an ITDK lasthop router: its node has the bdrmapIT heuristic 'lasthop' in
-- itdk_node_as_tbl, meaning ITDK took its AS from destinations traced
-- through it. NOT the last named hop of our own traceroutes, last_hop
-- above, which boris ruled worthless on 2026-12-01. edge is:
--   lasthop router           the device's own ITDK node is one
--   beside a lasthop router  a node on a link with it is one, in an AS of
--                            the same carrier
--   above the edge           it is on links and neither holds: two or more
--                            links above the customers. carrier_node_merge.py
--                            leaves these out by default
--   no topology              no ITDK node, on no link, or the topology is
--                            not loaded: nothing to judge, so kept
-- The loaded links are only those touching our nodes, so one link is as far
-- as can be seen; "several" is read as two or more.
-- other_carrier_neighbour, boris option c as revised 2026-12-04: a device
-- has a known ITDK neighbour whose AS is mapped to ANOTHER carrier and not
-- to its own. "All neighbours in another AS" was the first definition and
-- boris rejected it: an interconnect such as Verizon at 250 Bent Street
-- also links to Verizon nodes in Boston, the Boston DMA and other DMAs.
-- Only ASes mapped to a carrier count, so a business customer's own AS
-- does not make its CO an interconnect. NULL when the device has no known
-- neighbour.
--
-- SET BASED. The first version set both columns with correlated EXISTS
-- subqueries over unindexed temporary tables, which run once per device
-- row over the whole table. On boris's data the merge then ran over 15
-- minutes with no output; in the sandbox, 225,000 device rows and 1.44
-- million link member rows did not finish in 5 minutes. Now each fact is
-- one grouped pass, and a NOTICE with the clock follows each pass.
DO $edge$
DECLARE ok boolean;
DECLARE n bigint;
BEGIN
    ok := to_regclass('itdk_iface_tbl') IS NOT NULL
          AND coalesce(obj_description(to_regclass('itdk_link_member_tbl'), 'pg_class'), '') LIKE '%Built by itdk_topology_load.py.%'
          AND coalesce(obj_description(to_regclass('itdk_node_as_tbl'), 'pg_class'), '') LIKE '%Built by itdk_topology_load.py.%'
          AND coalesce(obj_description(to_regclass('itdk_link_member_tbl'), 'pg_class'), '') NOT LIKE '%INCOMPLETE%'
          AND coalesce(obj_description(to_regclass('itdk_node_as_tbl'), 'pg_class'), '') NOT LIKE '%INCOMPLETE%';
    IF NOT ok THEN
        RAISE NOTICE 'the ITDK topology is not loaded, so every device has edge no topology and is kept; run itdk_topology_load.py load to use rulings a and c';
        RETURN;
    END IF;
    RAISE NOTICE 'topology 1 of 4, devices to ITDK nodes, %', clock_timestamp()::time(0);
    EXECUTE $q$
    CREATE TEMP TABLE edge_dev_tmp ON COMMIT DROP AS
    SELECT DISTINCT d.node_ip, d.provider_id, i.node_id
    FROM (SELECT DISTINCT node_ip, provider_id FROM headend_node_device_tbl) d
    JOIN itdk_iface_tbl i ON i.address = d.node_ip$q$;
    EXECUTE 'CREATE INDEX ON edge_dev_tmp (node_id)';
    EXECUTE 'ANALYZE edge_dev_tmp';
    EXECUTE $q$
    CREATE TEMP TABLE edge_asn_tmp ON COMMIT DROP AS
    SELECT DISTINCT asn, bdc_provider_id AS provider_id FROM asn_bdc_brand_map_tbl
    WHERE decision = 'brand' AND bdc_provider_id IS NOT NULL$q$;
    EXECUTE 'ANALYZE edge_asn_tmp';
    RAISE NOTICE 'topology 2 of 4, the neighbours of each device, %', clock_timestamp()::time(0);
    EXECUTE $q$
    CREATE TEMP TABLE edge_nbr_tmp ON COMMIT DROP AS
    SELECT DISTINCT e.node_ip, e.provider_id, b.node_id AS nbr, (b.address IS NOT NULL) AS known,
           t.asn, t.heuristic
    FROM edge_dev_tmp e
    JOIN itdk_link_member_tbl a ON a.node_id = e.node_id
    JOIN itdk_link_member_tbl b ON b.link_id = a.link_id AND b.node_id <> a.node_id
    LEFT JOIN itdk_node_as_tbl t ON t.node_id = b.node_id$q$;
    EXECUTE 'ANALYZE edge_nbr_tmp';
    RAISE NOTICE 'topology 3 of 4, one row of facts per device, %', clock_timestamp()::time(0);
    EXECUTE $q$
    CREATE TEMP TABLE edge_flag_tmp ON COMMIT DROP AS
    WITH own AS (
        SELECT e.node_ip, e.provider_id, bool_or(t.heuristic = 'lasthop') AS own_lasthop
        FROM edge_dev_tmp e LEFT JOIN itdk_node_as_tbl t ON t.node_id = e.node_id
        GROUP BY 1, 2),
    nb AS (
        SELECT x.node_ip, x.provider_id,
               bool_or(x.heuristic = 'lasthop' AND m.provider_id IS NOT NULL) AS beside,
               bool_or(x.known) AS any_known,
               bool_or(x.known AND m.provider_id IS NULL AND o.provider_id IS NOT NULL) AS other_carrier
        FROM edge_nbr_tmp x
        LEFT JOIN edge_asn_tmp m ON m.asn = x.asn AND m.provider_id = x.provider_id
        LEFT JOIN edge_asn_tmp o ON o.asn = x.asn AND o.provider_id <> x.provider_id
        GROUP BY 1, 2)
    SELECT own.node_ip, own.provider_id,
           CASE WHEN own.own_lasthop THEN 'lasthop router'
                WHEN nb.beside THEN 'beside a lasthop router'
                WHEN nb.node_ip IS NOT NULL THEN 'above the edge'
                ELSE 'no topology' END AS edge,
           CASE WHEN coalesce(nb.any_known, false) THEN coalesce(nb.other_carrier, false) END AS other_carrier_neighbour
    FROM own LEFT JOIN nb ON nb.node_ip = own.node_ip AND nb.provider_id = own.provider_id$q$;
    EXECUTE 'CREATE INDEX ON edge_flag_tmp (node_ip, provider_id)';
    EXECUTE 'ANALYZE edge_flag_tmp';
    RAISE NOTICE 'topology 4 of 4, writing the device rows, %', clock_timestamp()::time(0);
    EXECUTE $q$
    UPDATE headend_node_device_tbl d
    SET edge = f.edge, other_carrier_neighbour = f.other_carrier_neighbour
    FROM edge_flag_tmp f
    WHERE f.node_ip = d.node_ip AND f.provider_id = d.provider_id$q$;
    GET DIAGNOSTICS n = ROW_COUNT;
    RAISE NOTICE 'device positions taken from the ITDK topology, % device rows, %', n, clock_timestamp()::time(0);
END
$edge$;

COMMENT ON TABLE headend_node_device_tbl IS
'One row per ITDK device, carrier, brand and wireline technology, selected as tech_serves_gated.sql selects them, not averaged by city. last_hop: the last carrier hop of at least one reached landmark or range traceroute. edge: lasthop router, beside a lasthop router, above the edge or no topology, from the ITDK topology (boris ruling a). other_carrier_neighbour: a known ITDK neighbour is in an AS of another carrier and not of its own (ruling c as revised). Built by carrier_node_inputs.sql.';

DROP TABLE IF EXISTS headend_node_building_tbl;
-- match_city is the city used to match city-centroid devices: the address
-- locality, else the locality Nominatim's reverse lookup gave for the
-- building's own point; match_state is the address state, else the state
-- Nominatim gave for that point, so the merge matches city AND state (boris
-- 2026-12-08). boris 2026-11-30, fix 1: a building with no street
-- address still has a city; before this, Omaha's three CenturyLink
-- buildings had none, so the city looked empty.
-- The second branch adds the buildings attributed by the single BDC DSL
-- filer around them, for technology 10 only (fix 2). The third adds those
-- osm_exchange_operator.py attributed from Nominatim tags or an LLM, with
-- the technologies the carrier files around them. The fourth adds the FCC
-- C-band earth station sites fcc_earth_station_attr.py attributed: a cable
-- headend's satellite dishes, at their registered coordinates, under the
-- site id es:CALLSIGN@LAT,LON, with no street address. The fifth adds the
-- sites step d accepted, headend_llm_find.py, under the site id
-- llm:PROVIDER@LAT,LON, with the address the Census geocoder matched.
CREATE TABLE headend_node_building_tbl AS
WITH f AS (
    SELECT osm_id, min(nullif(btrim(locality), '')) AS locality, min(nullif(btrim(state), '')) AS state
    FROM osm_exchange_addr_fill_tbl WHERE status = 'ok' GROUP BY osm_id),
named AS (
    SELECT DISTINCT s.osm_id, s.provider_id, s.brand_name, s.technology::smallint AS technology,
           s.lat, s.lon, 'osm name'::text AS attribution
    FROM provider_tech_site_osm_tbl s
    WHERE s.source = 'osm_exchange'
      AND s.technology IN (10, 40, 50)
      AND s.lat IS NOT NULL AND s.lon IS NOT NULL),
bdc AS (
    SELECT DISTINCT t.osm_id, t.provider_id, t.brand_name, 10::smallint AS technology,
           st.lat, st.lon, 'bdc dsl filer'::text AS attribution
    FROM osm_building_attr_tbl t
    JOIN (SELECT osm_id, min(lat) AS lat, min(lon) AS lon FROM osm_exchange_stage_tbl
          WHERE lat IS NOT NULL AND lon IS NOT NULL GROUP BY osm_id) st ON st.osm_id = t.osm_id
    WHERE t.attribution = 'bdc dsl filer'
      AND NOT EXISTS (SELECT 1 FROM named n WHERE n.osm_id = t.osm_id
                                              AND n.provider_id = t.provider_id
                                              AND n.technology = 10)),
op AS (
    SELECT DISTINCT t.osm_id, t.provider_id, t.brand_name, t.technology,
           st.lat, st.lon, t.attribution
    FROM osm_building_attr_tbl t
    JOIN (SELECT osm_id, min(lat) AS lat, min(lon) AS lon FROM osm_exchange_stage_tbl
          WHERE lat IS NOT NULL AND lon IS NOT NULL GROUP BY osm_id) st ON st.osm_id = t.osm_id
    WHERE t.attribution IN ('bdc broadband filer', 'nominatim tags', 'llm') AND t.technology IN (10, 40, 50)
      AND NOT EXISTS (SELECT 1 FROM named n WHERE n.osm_id = t.osm_id
                                              AND n.provider_id = t.provider_id
                                              AND n.technology = t.technology)),
es AS (
    SELECT a.site_id AS osm_id, a.provider_id,
           coalesce((SELECT min(b.brand_name) FROM brand_tech_tbl b WHERE b.provider_id = a.provider_id
                     AND b.technology = a.technology), 'provider ' || a.provider_id) AS brand_name,
           a.technology, s.lat, s.lon, 'fcc earth station'::text AS attribution
    FROM fcc_earth_station_attr_tbl a
    JOIN fcc_earth_station_site_tbl s ON s.site_id = a.site_id),
llm AS (
    SELECT h.site_id AS osm_id, h.provider_id,
           coalesce(b.brand_name, 'provider ' || h.provider_id) AS brand_name,
           h.technology, h.lat, h.lon, 'llm headend'::text AS attribution
    FROM headend_llm_site_tmp h
    LEFT JOIN (SELECT provider_id, technology, min(brand_name) AS brand_name FROM brand_tech_tbl
               GROUP BY 1, 2) b ON b.provider_id = h.provider_id AND b.technology = h.technology),
llm_addr AS (
    SELECT DISTINCT site_id, street_line, locality, state, postcode FROM headend_llm_site_tmp)
SELECT u.osm_id, u.provider_id, u.brand_name, u.technology, u.lat, u.lon, u.attribution,
       coalesce(a.source, CASE WHEN la.site_id IS NOT NULL THEN 'geocoded llm address' END) AS addr_source,
       coalesce(a.street_line, la.street_line) AS street_line, coalesce(a.locality, la.locality) AS locality,
       coalesce(a.state, la.state) AS state, coalesce(a.postcode, la.postcode) AS postcode,
       coalesce(nullif(btrim(a.locality), ''), f.locality, la.locality) AS match_city,
       coalesce(nullif(btrim(a.state), ''), f.state, la.state) AS match_state
FROM (SELECT * FROM named UNION ALL SELECT * FROM bdc UNION ALL SELECT * FROM op UNION ALL SELECT * FROM es
      UNION ALL SELECT * FROM llm) u
LEFT JOIN osm_building_addr_tbl a ON a.osm_id = u.osm_id
LEFT JOIN f ON f.osm_id = u.osm_id
LEFT JOIN llm_addr la ON la.site_id = u.osm_id;

COMMENT ON TABLE headend_node_building_tbl IS
'One row per OSM exchange building, carrier, brand and wireline technology: as provider_tech_site_osm_tbl holds them, plus those attributed for DSL by the single BDC DSL filer around them, by the BDC broadband filers, Nominatim tags or an LLM, FCC C-band earth station sites of the carriers, and the sites step d accepted (headend_llm_find.py, attribution llm headend); with the street address from osm_building_addr_tbl and match_city and match_state for city-centroid matching. Built by carrier_node_inputs.sql.';
COMMIT;

\echo
\echo ===========================================================
\echo THE MERGE INPUTS.
\echo ===========================================================
\echo
SELECT 'devices' AS input, CASE WHEN technology = 10 THEN 'dsl' ELSE 'broadband' END AS merge_group,
       count(DISTINCT (provider_id, node_ip)) AS items,
       count(DISTINCT provider_id) AS carriers
FROM headend_node_device_tbl GROUP BY 1, 2
UNION ALL
SELECT 'buildings, ' || attribution, CASE WHEN technology = 10 THEN 'dsl' ELSE 'broadband' END,
       count(DISTINCT (provider_id, osm_id)), count(DISTINCT provider_id)
FROM headend_node_building_tbl GROUP BY 1, 2
ORDER BY 1, 2;

\echo
\echo Buildings with no city to match city-centroid devices against.
\echo
SELECT attribution, count(DISTINCT osm_id) AS buildings,
       count(DISTINCT osm_id) FILTER (WHERE coalesce(match_city, '') = ''
                                        AND coalesce(street_line, '') = '') AS no_city
FROM headend_node_building_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo Devices by location grade, distinct carrier and device.
\echo
SELECT coalesce(grade, 'none') AS grade, count(DISTINCT (provider_id, node_ip)) AS devices
FROM headend_node_device_tbl GROUP BY 1 ORDER BY 2 DESC;

\echo
\echo LAST CARRIER HOP, by location grade, distinct carrier and device. Under
\echo the default device rule only last_hop devices form nodes. with_unnamed
\echo counts the devices that reached-unnamed traces alone would add.
\echo
SELECT coalesce(grade, 'none') AS grade,
       count(DISTINCT (provider_id, node_ip)) AS devices,
       count(DISTINCT (provider_id, node_ip)) FILTER (WHERE last_hop) AS last_hop,
       count(DISTINCT (provider_id, node_ip)) FILTER (WHERE landmark_last_hop_traces > 0) AS by_landmark_trace,
       count(DISTINCT (provider_id, node_ip)) FILTER (WHERE range_last_hop_traces > 0) AS by_range_trace,
       count(DISTINCT (provider_id, node_ip)) FILTER (WHERE NOT last_hop AND unnamed_last_hop_traces > 0) AS with_unnamed
FROM headend_node_device_tbl GROUP BY 1 ORDER BY 2 DESC;

\echo
\echo Device rows of technologies other than 10, 40 and 50, not kept.
\echo
SELECT technology, count(*) AS device_rows
FROM headend_node_device_all_tmp
WHERE technology NOT IN (10, 40, 50) OR technology IS NULL
GROUP BY 1 ORDER BY 1;

\echo
\echo CHECK. The same devices grouped by city, as the current site build does,
\echo against provider_tech_site_tbl. Equal counts mean the merge starts from
\echo the devices the current sites were built from.
\echo
SELECT (SELECT count(*) FROM (SELECT DISTINCT provider_id, brand_name, technology, city, region_eff
                              FROM headend_node_device_all_tmp) g) AS city_groups_from_devices,
       (SELECT count(*) FROM provider_tech_site_tbl) AS rows_in_provider_tech_site_tbl;

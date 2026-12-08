-- ---------------------------------------------------------------------------
-- STEP 6: ascribe the IP ranges ip-api.com locates at or near a headend or
-- CO node to that node. With step 7, a range then targets every ZIP code its
-- node serves (boris: no shares, the IPs at a node target all its ZIPs).
--
-- WHICH RANGES. Rows of ip2city_dbiplite_probe_tbl with mobile_transit 'f',
-- the only tier that may carry a ZIP, and a latitude and longitude. The
-- prober, geo/check_geo_ip-api/cmd/main.go, writes 'f' and the coordinates
-- only on an ip-api success, and identifies a row by network, so one row is
-- one range. The precheck stops if a network appears twice.
--
-- SCOPE, boris 2026-12-01, said three times: for the ITDK-BDC integration,
-- ANY non-carrier registrant takes the range out of consideration, even
-- when another registrant of it is a carrier. ip-api gives three: the AS
-- in "as", the isp and the org. A range is kept only when all three are
-- carriers:
--   the AS     is approved as a brand in asn_bdc_brand_map_tbl, which gives
--              the carrier, or several carriers for one AS
--   isp, org   each shares a distinctive word with a name of THAT carrier:
--              its BDC brand names (bdc_carrier_tbl), its brands in the ASN
--              map, and the AS names ip-api gives for its approved ASes.
--              Generic words such as communications, inc, cable, fiber do
--              not count. An empty isp or org is no registrant and passes.
-- Where the AS names several carriers, only those the isp and org name are
-- kept. Ranges out of scope are counted in one line and kept nowhere.
-- The word test is my construction, not a ruling; its known weak point is
-- a non-carrier sharing a carrier's word, such as Google Cloud and Google
-- Fiber, and the report lists the in-scope names to check it.
--
-- Where several carriers remain, each is tried, and the range is placed
-- only if exactly one of them has a node within the limit (my choice).
--
-- ZIPs THAT ARE NOT BUILDINGS, boris ruling 2 as revised 2026-12-04: "Do
-- not use a ZCTA presence test as it would omit single buildings in
-- scope. Use your own knowledge or USPS or Census Bureau information to
-- identify ZIPs for single buildings and include them. Exclude ZIPs that
-- do not correspond to buildings." CLASSES, boris 2026-12-05: a ZIP with
-- street addresses is a 'street ZIP'; one without is a 'P.O. box ZIP', a
-- transit node and out of scope for ITDK-BDC. A range at a P.O. box ZIP is
-- NOT placed. A ZIP is a street ZIP, column zip_basis, when any of these
-- holds, tried in this order:
--   ZCTA                  it has a 2020 ZCTA in tract_zcta_tbl: the Census
--                         found addresses with it in census blocks
--   TIGER address ranges  the Census assigns it to a street address range
--                         in TIGER/Line 2025, zip_tiger_addr_2025.sql. This
--                         is what finds single-building ZIPs: 10118, 10123,
--                         10166, 10281 and others have no ZCTA but are on
--                         the ranges of their building
--   Kiro knowledge        zip_building_knowledge.sql, a short list of
--                         single-building ZIPs on neither, each with its
--                         evidence
-- Anything else is a 'P.O. box ZIP': P.O. box and military ZIPs above all,
-- and the few non-US postal codes ip-api gives (M5A, Toronto). No free USPS list of ZIP types exists: the USPS classification is
-- licensed, and the USPS lookup site refuses scripts. MEASURED LIMIT: of
-- 54 P.O. box ZIPs named from memory, 9 are on 1 to 16 TIGER ranges, so a
-- P.O. box ZIP whose post office has a street address can pass as a
-- street ZIP; 02238, 02112, 10008 and most others do not. A range with
-- no ZIP at all is not covered by the ruling and is placed as before.
--
-- A RANGE AT A SINGLE-BUILDING ZIP IS MOVED TO THE BUILDING FIRST. boris
-- 2026-12-04: "change the address of a building ZIP in ip-api.com output to
-- the street address of the building before doing anything else." ip-api
-- gives such ZIPs at city default points: boris's run of 2026-12-04 had
-- 83,902 ranges at 10123, 450 7th Avenue, at points averaging 40.7157,
-- -74.0046, by City Hall, 4 km away. So when the ip-api ZIP is in
-- zip_building_address_2025.sql (a no-ZCTA ZIP on compact TIGER ranges, a
-- ZCTA under 10 ha, or 10179), the range's point becomes the building's and
-- its street address is recorded, before scope, placement or role. The
-- ip-api point is kept in ipapi_lat and ipapi_lon; location says which.
--
-- NODE ROLE, boris 2026-12-03, the 100 pct rule: a node is infrastructure
-- when EVERY range of its carrier that ip-api puts within building_max_km()
-- of it, and that it would hold were the ZIP ignored, is at a P.O. box ZIP.
-- Ranges with no ZIP, and ranges at a fallback single-building ZIP (boris
-- 2026-12-05), count neither way; a node with none at all has no evidence.
-- Device addresses do not count (ruling 1, boris 2026-12-04). Written to
-- node_role_tbl; node_infra_decision.sql acts on it.
--
-- INTERCONNECT, boris option c, revised 2026-12-04: a carrier node that
-- links to other carriers also links to its own nodes elsewhere, as
-- Verizon at 250 Bent Street links to Boston, the Boston DMA and other
-- DMAs, so "every neighbour in another AS" is wrong. interconnect is true
-- when a device of the node has a known ITDK neighbour in an AS mapped to
-- another carrier and not to its own (headend_node_device_tbl
-- .other_carrier_neighbour); false when its devices have known neighbours
-- and none is; NULL when none has a known neighbour. The proviso is ruling 2 above: its ranges at a
-- P.O. box ZIP are not placed.
-- A mark only; nothing is removed for it.
-- DROPPED DEVICES ARE READ TOO, boris 2026-12-04: ruling a leaves out
-- devices two or more links above the lasthop routers, so a building whose
-- only link to another carrier runs through one of them would miss the
-- mark. Each such device of a measured grade (operator_named, site_subcity,
-- site_subcity_unmeasured; never a city centroid, boris: avoid city
-- centroids) counts for the nearest node of its carrier and merge group
-- with a measured location, basis building or devices, within
-- building_max_km(). It counts for the mark only, and joins no node.
--
-- WHICH NODE. In each merge group, broadband and dsl, the nearest node of
-- the carrier within building_max_km(), 2 km (boris: 2 km throughout). A
-- range within the limit of a node in BOTH groups goes to both (boris
-- 2026-12-01, both groups). Nearest nodes out to 25 km are measured for
-- the report only, so the cost of the limit can be seen.
--
-- WHAT IT WRITES, both derived, replaced in one transaction:
--   ip_node_range_tbl  one row per range in scope: the carriers, the
--                      outcome, the nearest node distance
--   ip_node_tbl        one row per placed range and merge group: its node
--   node_role_tbl      one row per node: the ranges near it by kind of ZIP,
--                      and its role
-- Nothing else is changed. An index on headend_node_tbl, the one
-- step4_node.sql creates, is created if absent.
--
-- Usage:
--   psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/step6_ip_node.sql
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on
\ir carrier_node_limits.sql
\ir zip_tiger_addr_2025.sql
\ir zip_building_knowledge.sql
\ir zip_building_address_2025.sql

DO $precheck$
DECLARE
    missing text;
    n_dup   bigint;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('ip2city_dbiplite_probe_tbl'), ('bdc_carrier_tbl'),
                 ('asn_bdc_brand_map_tbl'), ('headend_node_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was built.', missing;
    END IF;
    SELECT string_agg(v.t || '.' || v.c, ', ') INTO missing
    FROM (VALUES ('ip2city_dbiplite_probe_tbl', 'network'), ('ip2city_dbiplite_probe_tbl', 'lat'),
                 ('ip2city_dbiplite_probe_tbl', 'lon'), ('ip2city_dbiplite_probe_tbl', 'isp'),
                 ('ip2city_dbiplite_probe_tbl', 'as'), ('ip2city_dbiplite_probe_tbl', 'mobile_transit'),
                 ('ip2city_dbiplite_probe_tbl', 'status'), ('ip2city_dbiplite_probe_tbl', 'zip'),
                 ('ip2city_dbiplite_probe_tbl', 'org'),
                 ('bdc_carrier_tbl', 'provider_id'), ('bdc_carrier_tbl', 'brand_name'),
                 ('asn_bdc_brand_map_tbl', 'asn'), ('asn_bdc_brand_map_tbl', 'decision'),
                 ('asn_bdc_brand_map_tbl', 'bdc_provider_id'),
                 ('asn_bdc_brand_map_tbl', 'bdc_brand_name'),
                 ('headend_node_member_tbl', 'member_id'), ('headend_node_member_tbl', 'member_kind'),
                 ('headend_node_device_tbl', 'node_ip'), ('headend_node_device_tbl', 'other_carrier_neighbour'),
                 ('headend_node_excluded_tbl', 'node_ip'), ('headend_node_excluded_tbl', 'reason'),
                 ('headend_node_excluded_tbl', 'grade'), ('headend_node_excluded_tbl', 'lat')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = v.t AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was built.', missing;
    END IF;
    IF coalesce(obj_description(to_regclass('headend_node_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by carrier_node_merge.py.%' THEN
        RAISE EXCEPTION 'headend_node_tbl was not built by carrier_node_merge.py. Nothing was built.';
    END IF;
    SELECT string_agg(c.relname, ', ') INTO missing
    FROM pg_class c JOIN pg_namespace s ON s.oid = c.relnamespace AND s.nspname = current_schema()
    WHERE c.relname IN ('ip_node_tbl', 'ip_node_range_tbl', 'node_role_tbl')
      AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE '%Built by step6_ip_node.sql.%';
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables exist and were not built by step6_ip_node.sql: %. NOTHING WAS DROPPED.', missing;
    END IF;
    IF coalesce(obj_description(to_regclass('tract_zcta_tbl'), 'pg_class'), '')
       NOT LIKE '%Built by step7_tract_zcta.sql.%' THEN
        RAISE EXCEPTION 'tract_zcta_tbl, the list of ZCTAs, is missing or was not built by step7_tract_zcta.sql. Nothing was built.';
    END IF;
    SELECT count(*) INTO n_dup FROM (
        SELECT network FROM ip2city_dbiplite_probe_tbl
        WHERE mobile_transit = 'f' AND lat IS NOT NULL AND lon IS NOT NULL
        GROUP BY network HAVING count(*) > 1) d;
    IF n_dup > 0 THEN
        RAISE EXCEPTION '% networks appear more than once among the fixed ranges with a location, so a row is not one range. Nothing was built; report this line.', n_dup;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

\echo
\echo ===========================================================
\echo THE PROBE TABLE, every row, by status and tier. Only mobile_transit f
\echo with a location is used.
\echo ===========================================================
\echo
SELECT coalesce(status, '(null)') AS status, coalesce(mobile_transit, '(null)') AS mobile_transit,
       count(*) AS ranges,
       count(*) FILTER (WHERE lat IS NOT NULL AND lon IS NOT NULL) AS with_location
FROM ip2city_dbiplite_probe_tbl GROUP BY 1, 2 ORDER BY 1, 2;

CREATE INDEX IF NOT EXISTS headend_node_pgl_ix ON headend_node_tbl (provider_id, merge_group, lat);

CREATE OR REPLACE FUNCTION step6_name_tokens(raw text) RETURNS text[]
LANGUAGE sql IMMUTABLE AS $f$
SELECT ARRAY(SELECT DISTINCT x
             FROM unnest(regexp_split_to_array(lower(coalesce(raw, '')), '[^a-z0-9]+')) AS x
             WHERE x <> '' AND x <> ALL (ARRAY[
                 'inc','llc','l','c','corp','corporation','company','co',
                 'communications','communication','comm','telecom',
                 'telecommunications','telephone','tel','networks',
                 'network','broadband','fiber','fibre','cable','internet',
                 'services','service','solutions','solution','holdings',
                 'holding','group','the','of','and','a','an','lp','llp',
                 'ltd','plc','technologies','technology','tech','systems',
                 'system','digital','online','media','enterprises',
                 'enterprise','partners','associates','cooperative',
                 'coop','utilities','utility','wireless','telephony',
                 'data','access','link','net','web','global','america',
                 'american','national','usa','us','incorporated','d','b']))
$f$;
COMMENT ON FUNCTION step6_name_tokens(text) IS
'The distinctive words of a name, for the step 6 test that a registrant is a carrier. Built by step6_ip_node.sql.';

-- THE KIND OF EACH ZIP, once, as a keyed table. The first version tested
-- each range with three EXISTS in its select list, which run once per range;
-- tract_zcta_tbl is keyed on (tract_geoid, zcta), so a search by zcta alone
-- read the whole table for every range.
CREATE TEMP TABLE s6_zipkind_tmp AS
SELECT u.zip, min(u.basis) AS basis_rank, min(b.lat) AS building_lat, min(b.lon) AS building_lon,
       min(b.street_address) AS street_address FROM (
    SELECT DISTINCT zcta AS zip, 1 AS basis FROM tract_zcta_tbl WHERE zcta IS NOT NULL
    UNION ALL SELECT zip, 2 FROM zip_tiger_addr_tmp
    UNION ALL SELECT zip, 3 FROM zip_building_knowledge_tmp) u
LEFT JOIN zip_building_address_tmp b ON b.zip = u.zip
GROUP BY u.zip;
ALTER TABLE s6_zipkind_tmp ADD PRIMARY KEY (zip);
ANALYZE s6_zipkind_tmp;

-- FALLBACK BUILDING ZIPS, boris 2026-12-05. ip-api gives some single-building
-- ZIPs to ranges it can place only to the city: 83,902 ranges at 10123, an
-- office tower at 450 7th Ave, at points averaging 4.5 km away near City
-- Hall. Such a ZIP says nothing about the building. A single-building ZIP is
-- a FALLBACK when more than half of the fixed ranges ip-api gives it lie over
-- building_max_km() from the building (the majority test is my choice). Its
-- ranges keep their ip-api point, zip_class 'fallback ZIP': not placed,
-- and no evidence either way for the node role (boris 2026-12-05). Every other
-- single-building ZIP moves all its ranges to the building, the far ones too.
CREATE TEMP TABLE s6_fallback_tmp AS
SELECT k.zip, count(*) AS ranges,
       count(*) FILTER (WHERE 6371 * sqrt(pow(radians(p.lat - k.building_lat), 2) +
             pow(radians(((p.lon - k.building_lon + 540) - floor((p.lon - k.building_lon + 540) / 360) * 360) - 180)
                 * cos(radians((p.lat + k.building_lat) / 2)), 2)) > building_max_km()) AS far_ranges
FROM ip2city_dbiplite_probe_tbl p
JOIN s6_zipkind_tmp k ON k.zip = left(btrim(p.zip), 5) AND k.building_lat IS NOT NULL
WHERE p.mobile_transit = 'f' AND p.lat IS NOT NULL AND p.lon IS NOT NULL
GROUP BY k.zip
HAVING 2 * count(*) FILTER (WHERE 6371 * sqrt(pow(radians(p.lat - k.building_lat), 2) +
             pow(radians(((p.lon - k.building_lon + 540) - floor((p.lon - k.building_lon + 540) / 360) * 360) - 180)
                 * cos(radians((p.lat + k.building_lat) / 2)), 2)) > building_max_km()) > count(*);
ALTER TABLE s6_fallback_tmp ADD PRIMARY KEY (zip);
ANALYZE s6_fallback_tmp;

CREATE TEMP TABLE s6_range_tmp AS
SELECT p.network,
       CASE WHEN f.zip IS NULL THEN coalesce(k.building_lat, p.lat::double precision) ELSE p.lat::double precision END AS lat,
       CASE WHEN f.zip IS NULL THEN coalesce(k.building_lon, p.lon::double precision) ELSE p.lon::double precision END AS lon,
       p.lat::double precision AS ipapi_lat, p.lon::double precision AS ipapi_lon,
       CASE WHEN f.zip IS NOT NULL THEN 'ip-api, a fallback single-building ZIP'
            WHEN k.building_lat IS NOT NULL THEN 'moved to its single-building ZIP' ELSE 'ip-api' END AS location,
       k.street_address,
       p.isp, p.org, p.zip,
       CASE WHEN p."as" ~ '^AS[0-9]+' THEN substring(p."as" FROM '^AS([0-9]+)')::bigint END AS asn,
       btrim(regexp_replace(coalesce(p."as", ''), '^AS[0-9]+', '')) AS as_name,
       CASE WHEN coalesce(left(btrim(p.zip), 5), '') = '' THEN 'no ZIP'
            WHEN f.zip IS NOT NULL THEN 'fallback ZIP'
            WHEN k.zip IS NULL THEN 'P.O. box ZIP'
            ELSE 'street ZIP' END AS zip_class,
       CASE WHEN coalesce(left(btrim(p.zip), 5), '') = '' THEN NULL
            WHEN f.zip IS NOT NULL THEN 'ip-api fallback'
            WHEN k.basis_rank = 1 THEN 'ZCTA'
            WHEN k.basis_rank = 2 THEN 'TIGER address ranges'
            WHEN k.basis_rank = 3 THEN 'Kiro knowledge' END AS zip_basis
FROM ip2city_dbiplite_probe_tbl p
LEFT JOIN s6_zipkind_tmp k ON k.zip = left(btrim(p.zip), 5)
LEFT JOIN s6_fallback_tmp f ON f.zip = left(btrim(p.zip), 5)
WHERE p.mobile_transit = 'f' AND p.lat IS NOT NULL AND p.lon IS NOT NULL;
CREATE INDEX ON s6_range_tmp (network);
ANALYZE s6_range_tmp;

CREATE TEMP TABLE s6_asn_tmp AS
SELECT DISTINCT asn, bdc_provider_id AS provider_id FROM asn_bdc_brand_map_tbl
WHERE decision = 'brand' AND bdc_provider_id IS NOT NULL;
CREATE INDEX ON s6_asn_tmp (asn);
ANALYZE s6_asn_tmp;

CREATE TEMP TABLE s6_word_tmp AS
SELECT DISTINCT provider_id, unnest(step6_name_tokens(name)) AS word FROM (
    SELECT b.provider_id, b.brand_name AS name FROM bdc_carrier_tbl b
    WHERE b.provider_id IN (SELECT provider_id FROM s6_asn_tmp)
    UNION
    SELECT bdc_provider_id, bdc_brand_name FROM asn_bdc_brand_map_tbl
    WHERE decision = 'brand' AND bdc_provider_id IS NOT NULL
    UNION
    SELECT a.provider_id, r.as_name FROM (SELECT DISTINCT asn, as_name FROM s6_range_tmp) r
    JOIN s6_asn_tmp a ON a.asn = r.asn) n;
CREATE INDEX ON s6_word_tmp (provider_id, word);
ANALYZE s6_word_tmp;

CREATE TEMP TABLE s6_name_tmp AS
SELECT name, step6_name_tokens(name) AS words
FROM (SELECT isp AS name FROM s6_range_tmp UNION SELECT org FROM s6_range_tmp) n
WHERE coalesce(btrim(name), '') <> '';
CREATE INDEX ON s6_name_tmp (name);
ANALYZE s6_name_tmp;

CREATE TEMP TABLE s6_cand_tmp AS
SELECT r.network, a.provider_id
FROM s6_range_tmp r
JOIN s6_asn_tmp a ON a.asn = r.asn
WHERE (coalesce(btrim(r.isp), '') = '' OR EXISTS (
          SELECT 1 FROM s6_name_tmp n, unnest(n.words) w
          JOIN s6_word_tmp k ON k.word = w
          WHERE n.name = r.isp AND k.provider_id = a.provider_id))
  AND (coalesce(btrim(r.org), '') = '' OR EXISTS (
          SELECT 1 FROM s6_name_tmp n, unnest(n.words) w
          JOIN s6_word_tmp k ON k.word = w
          WHERE n.name = r.org AND k.provider_id = a.provider_id));
CREATE INDEX ON s6_cand_tmp (network);
ANALYZE s6_cand_tmp;

\echo
\echo ===========================================================
\echo SCOPE. A range is kept only when its AS, isp and org are all carriers.
\echo ===========================================================
\echo
SELECT count(*) AS fixed_ranges_with_a_location,
       count(*) FILTER (WHERE NOT EXISTS (SELECT 1 FROM s6_asn_tmp a WHERE a.asn = r.asn)) AS out_as_not_a_carrier,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM s6_asn_tmp a WHERE a.asn = r.asn)
                          AND NOT EXISTS (SELECT 1 FROM s6_cand_tmp c WHERE c.network = r.network)) AS out_isp_or_org_not_a_carrier,
       count(*) FILTER (WHERE EXISTS (SELECT 1 FROM s6_cand_tmp c WHERE c.network = r.network)) AS in_scope
FROM s6_range_tmp r;

\echo
\echo The nearest node of each carrier found, in each merge group, out to 25 km.
\echo
CREATE TEMP TABLE s6_near_tmp AS
SELECT c.network, c.provider_id, g.merge_group, q.node_id, q.km
FROM s6_cand_tmp c
JOIN s6_range_tmp r ON r.network = c.network
CROSS JOIN (VALUES ('broadband'), ('dsl')) AS g(merge_group)
JOIN LATERAL (
    SELECT x.node_id, x.km FROM (
        SELECT n.node_id,
               6371 * sqrt(pow(radians(n.lat - r.lat), 2) +
                 pow(radians(((n.lon - r.lon + 540) -
                   floor((n.lon - r.lon + 540) / 360) * 360) - 180)
                 * cos(radians((n.lat + r.lat) / 2)), 2)) AS km
        FROM headend_node_tbl n
        WHERE n.provider_id = c.provider_id AND n.merge_group = g.merge_group
          AND n.lat BETWEEN r.lat - 0.2249 AND r.lat + 0.2249) x
    ORDER BY x.km, x.node_id LIMIT 1) q ON q.km <= 25;

CREATE TEMP TABLE s6_result_tmp AS
WITH nr AS (
    SELECT network,
           array_agg(DISTINCT provider_id ORDER BY provider_id)
               FILTER (WHERE km <= building_max_km()) AS placed_pids,
           min(km) AS nearest_km
    FROM s6_near_tmp GROUP BY network),
cr AS (
    SELECT network, array_agg(provider_id ORDER BY provider_id) AS carriers
    FROM s6_cand_tmp GROUP BY network)
SELECT r.network, r.isp, r.org, r.asn, r.zip, r.zip_class, r.zip_basis, r.lat, r.lon,
       r.ipapi_lat, r.ipapi_lon, r.location, r.street_address, cr.carriers, nr.nearest_km,
       -- The ZIP kind is decided first: a P.O. box ZIP is out of scope and a
       -- fallback single-building ZIP says only the city, whatever node is
       -- near. Until 2026-12-05 the distance came first, so such ranges far
       -- from a node were counted as having no node within the limit.
       CASE WHEN r.zip_class = 'P.O. box ZIP' THEN 'not placed, its ip-api ZIP is a P.O. box ZIP, transit'
            WHEN r.zip_class = 'fallback ZIP' THEN 'not placed, its single-building ZIP is an ip-api fallback'
            WHEN nr.network IS NULL THEN 'no node of the carrier within 25 km'
            WHEN nr.placed_pids IS NULL THEN 'no node of the carrier within building_max_km()'
            WHEN cardinality(nr.placed_pids) > 1 THEN 'nodes of several carriers within building_max_km()'
            ELSE 'placed' END AS outcome,
       CASE WHEN cardinality(nr.placed_pids) = 1 AND r.zip_class IN ('street ZIP', 'no ZIP') THEN nr.placed_pids[1] END AS provider_id,
       CASE WHEN cardinality(nr.placed_pids) = 1 THEN nr.placed_pids[1] END AS near_provider_id
FROM s6_range_tmp r
JOIN cr ON cr.network = r.network
LEFT JOIN nr ON nr.network = r.network;

BEGIN;
DROP TABLE IF EXISTS ip_node_tbl;
DROP TABLE IF EXISTS ip_node_range_tbl;
DROP TABLE IF EXISTS node_role_tbl;
CREATE TABLE ip_node_range_tbl AS
SELECT network, isp, org, asn, zip, zip_class, zip_basis, lat, lon, ipapi_lat, ipapi_lon, location,
       street_address, carriers, outcome, provider_id, nearest_km
FROM s6_result_tmp;
ALTER TABLE ip_node_range_tbl ADD PRIMARY KEY (network);
ALTER TABLE ip_node_range_tbl ADD CHECK ((outcome = 'placed') = (provider_id IS NOT NULL));
COMMENT ON TABLE ip_node_range_tbl IS
'Step 6: every fixed ip-api range with a location whose AS, isp and org are all carriers, the carriers it may belong to, the outcome, and the distance to the nearest node of those carriers out to 25 km. Built by step6_ip_node.sql.';
CREATE TABLE ip_node_tbl AS
SELECT s.network, s.provider_id, n.merge_group, n.node_id, n.km
FROM s6_result_tmp s
JOIN s6_near_tmp n ON n.network = s.network AND n.provider_id = s.provider_id
WHERE s.outcome = 'placed' AND n.km <= building_max_km();
ALTER TABLE ip_node_tbl ADD PRIMARY KEY (network, merge_group);
CREATE INDEX ip_node_node_ix ON ip_node_tbl (node_id);
COMMENT ON TABLE ip_node_tbl IS
'Step 6: each placed range and the nearest node of its carrier within building_max_km() in each merge group; a range near nodes of both groups has both rows (boris 2026-12-01). Built by step6_ip_node.sql.';
-- headend_node_excluded_tbl.node_ip is text, written by carrier_node_merge.py
-- in host() form; headend_node_device_tbl.node_ip is inet, so the device
-- side is compared through host(), as the member join does.
-- The interconnect mark per node, in one grouped pass; the first version
-- searched the member table once per node, and that table is not keyed on
-- node_id.
CREATE TEMP TABLE s6_dropped_tmp AS
SELECT DISTINCT ON (x.provider_id, x.merge_group, x.node_ip)
       x.provider_id, x.merge_group, x.node_ip, q.node_id, q.km
FROM headend_node_excluded_tbl x
JOIN LATERAL (
    SELECT n.node_id,
           6371 * sqrt(pow(radians(n.lat - x.lat), 2) +
             pow(radians(((n.lon - x.lon + 540) - floor((n.lon - x.lon + 540) / 360) * 360) - 180)
                 * cos(radians((n.lat + x.lat) / 2)), 2)) AS km
    FROM headend_node_tbl n
    WHERE n.provider_id = x.provider_id AND n.merge_group = x.merge_group
      AND n.basis IN ('building', 'devices')
      AND n.lat BETWEEN x.lat - building_max_km() / 110.0 AND x.lat + building_max_km() / 110.0) q ON q.km <= building_max_km()
WHERE x.reason = 'two or more links above the ITDK lasthop routers'
  AND x.grade IN ('operator_named', 'site_subcity', 'site_subcity_unmeasured')
ORDER BY x.provider_id, x.merge_group, x.node_ip, q.km, q.node_id;
CREATE TEMP TABLE s6_icx_tmp AS
SELECT node_id, bool_or(other_carrier_neighbour) AS interconnect,
       count(*) FILTER (WHERE dropped) AS dropped_devices_read
FROM (SELECT m.node_id, d.other_carrier_neighbour, false AS dropped
      FROM headend_node_member_tbl m
      JOIN headend_node_tbl h ON h.node_id = m.node_id
      JOIN headend_node_device_tbl d ON host(d.node_ip) = m.member_id AND d.provider_id = h.provider_id
      WHERE m.member_kind = 'device' AND d.other_carrier_neighbour IS NOT NULL
      UNION ALL
      SELECT r.node_id, d.other_carrier_neighbour, true
      FROM s6_dropped_tmp r
      JOIN (SELECT DISTINCT node_ip, provider_id, other_carrier_neighbour FROM headend_node_device_tbl) d
        ON host(d.node_ip) = r.node_ip AND d.provider_id = r.provider_id
      WHERE d.other_carrier_neighbour IS NOT NULL) u
GROUP BY node_id;
ALTER TABLE s6_icx_tmp ADD PRIMARY KEY (node_id);
ANALYZE s6_icx_tmp;
CREATE TABLE node_role_tbl AS
WITH near AS (
    SELECT n.node_id, s.zip_class
    FROM s6_result_tmp s
    JOIN s6_near_tmp n ON n.network = s.network AND n.provider_id = s.near_provider_id
    WHERE n.km <= building_max_km())
SELECT h.node_id, h.provider_id, h.merge_group,
       count(*) FILTER (WHERE x.zip_class = 'street ZIP')::integer AS ranges_street_zip,
       count(*) FILTER (WHERE x.zip_class = 'P.O. box ZIP')::integer AS ranges_po_box_zip,
       count(*) FILTER (WHERE x.zip_class = 'fallback ZIP')::integer AS ranges_fallback_zip,
       count(*) FILTER (WHERE x.zip_class = 'no ZIP')::integer AS ranges_no_zip,
       CASE WHEN count(*) FILTER (WHERE x.zip_class = 'street ZIP') > 0 THEN 'customer proximate'
            WHEN count(*) FILTER (WHERE x.zip_class = 'P.O. box ZIP') > 0 THEN 'infrastructure'
            ELSE 'no evidence' END AS role,
       c.interconnect, coalesce(c.dropped_devices_read, 0)::integer AS dropped_devices_read
FROM headend_node_tbl h
LEFT JOIN near x ON x.node_id = h.node_id
LEFT JOIN s6_icx_tmp c ON c.node_id = h.node_id
GROUP BY h.node_id, h.provider_id, h.merge_group, c.interconnect, c.dropped_devices_read;
ALTER TABLE node_role_tbl ADD PRIMARY KEY (node_id);
COMMENT ON TABLE node_role_tbl IS
'Each node and the ranges of its carrier that ip-api puts within building_max_km() of it, by the kind of their ip-api ZIP: a street ZIP (a ZCTA, on a TIGER address range, or a known single building), a P.O. box ZIP, or a fallback single-building ZIP. infrastructure: every such range with a ZIP is at a P.O. box ZIP (boris 2026-12-03, only at 100 pct). Ranges with no ZIP or at a fallback ZIP count neither way (boris 2026-12-05). interconnect (boris option c, revised): a device of the node has a known ITDK neighbour in an AS of another carrier and not of its own; NULL when none has a known neighbour. Devices left out by ruling a, of a measured grade, count for the nearest measured node of their carrier within building_max_km() (dropped_devices_read). Built by step6_ip_node.sql.';
COMMIT;
ANALYZE ip_node_range_tbl;
ANALYZE ip_node_tbl;
ANALYZE node_role_tbl;

\echo
\echo ===========================================================
\echo STEP 6 OUTCOMES, the ranges in scope.
\echo ===========================================================
\echo
SELECT outcome, count(*) AS ranges
FROM ip_node_range_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo NODE ROLES, boris 2026-12-03: infrastructure when every range near it
\echo with a ZIP is at a P.O. box ZIP. Fallback ZIPs count neither way.
\echo
SELECT merge_group, role, count(*) AS nodes, sum(ranges_street_zip) AS ranges_street_zip,
       sum(ranges_po_box_zip) AS ranges_po_box_zip, sum(ranges_fallback_zip) AS ranges_fallback_zip,
       sum(ranges_no_zip) AS ranges_no_zip,
       count(*) FILTER (WHERE interconnect) AS interconnect,
       count(*) FILTER (WHERE interconnect IS FALSE) AS not_interconnect,
       count(*) FILTER (WHERE interconnect IS NULL) AS interconnect_unknown,
       count(*) FILTER (WHERE dropped_devices_read > 0) AS nodes_reading_dropped_devices
FROM node_role_tbl GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The kind of ZIP ip-api gave, over every range in scope.
\echo
SELECT zip_class, coalesce(zip_basis, '') AS zip_basis, location, count(*) AS ranges, count(DISTINCT zip) AS zips
FROM ip_node_range_tbl GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

\echo
\echo The 30 P.O. box and fallback ZIPs holding the most ranges. Their ranges
\echo are not placed. Check for single buildings the Census misses.
\echo
SELECT left(btrim(zip), 5) AS zip, count(*) AS ranges,
       count(DISTINCT (round(lat::numeric, 3), round(lon::numeric, 3))) AS distinct_points,
       round(avg(lat)::numeric, 4) AS lat, round(avg(lon)::numeric, 4) AS lon,
       coalesce(min(zip_basis), '') AS kind
FROM ip_node_range_tbl WHERE zip_class IN ('P.O. box ZIP', 'fallback ZIP')
GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 30;

\echo
\echo The 30 single-building ZIPs holding the most ranges. verdict: moved, every
\echo range moved to the building; fallback, more than half of them ip-api puts
\echo over building_max_km() from it, so none is moved or placed (boris
\echo 2026-12-05). pct_far is that share; ipapi_km the mean distance;
\echo isps and commonest_isp say whose ranges they are.
\echo
WITH m AS (
    SELECT left(btrim(r.zip), 5) AS z, r.isp, r.outcome, r.location,
           6371 * sqrt(pow(radians(r.ipapi_lat - b.lat), 2) +
             pow(radians(((r.ipapi_lon - b.lon + 540) - floor((r.ipapi_lon - b.lon + 540) / 360) * 360) - 180)
                 * cos(radians((r.ipapi_lat + b.lat) / 2)), 2)) AS km,
           b.street_address
    FROM ip_node_range_tbl r
    JOIN zip_building_address_tmp b ON b.zip = left(btrim(r.zip), 5)
    WHERE r.location IN ('moved to its single-building ZIP', 'ip-api, a fallback single-building ZIP')),
per_isp AS (
    SELECT DISTINCT ON (z) z, isp, count(*) OVER (PARTITION BY z, isp) AS n
    FROM m ORDER BY z, count(*) OVER (PARTITION BY z, isp) DESC, isp),
per_zip AS (
    SELECT z, min(street_address) AS street_address,
           CASE WHEN min(location) = 'moved to its single-building ZIP' THEN 'moved' ELSE 'fallback' END AS verdict,
           count(*) AS ranges,
           round(100.0 * count(*) FILTER (WHERE km > building_max_km()) / count(*), 0) AS pct_far,
           round(avg(km)::numeric, 1) AS ipapi_km,
           count(*) FILTER (WHERE outcome = 'placed') AS placed,
           count(DISTINCT isp) AS isps
    FROM m GROUP BY z)
SELECT g.z AS zip, g.street_address, g.verdict, g.ranges, g.pct_far, g.ipapi_km, g.placed,
       g.isps, i.isp AS commonest_isp, i.n AS commonest_isp_ranges
FROM per_zip g LEFT JOIN per_isp i ON i.z = g.z
ORDER BY g.ranges DESC, g.z LIMIT 30;

\echo
\echo Single-building ZIPs by verdict, over the ranges in scope.
\echo
SELECT CASE WHEN location = 'moved to its single-building ZIP' THEN 'moved' ELSE 'fallback' END AS verdict,
       count(DISTINCT left(btrim(zip), 5)) AS zips, count(*) AS ranges,
       count(*) FILTER (WHERE outcome = 'placed') AS placed
FROM ip_node_range_tbl
WHERE location IN ('moved to its single-building ZIP', 'ip-api, a fallback single-building ZIP')
GROUP BY 1 ORDER BY 1;

\echo
\echo Ranges with no node of their carrier within building_max_km(), by how
\echo many ranges of the same carriers ip-api puts at the same point, to 4
\echo decimals. A point holding many ranges is a city default, not a site.
\echo
WITH pt AS (
    SELECT carriers, round(lat::numeric, 4) AS la, round(lon::numeric, 4) AS lo, count(*) AS n
    FROM ip_node_range_tbl GROUP BY 1, 2, 3)
SELECT CASE WHEN p.n = 1 THEN 'a. alone' WHEN p.n < 10 THEN 'b. 2 to 9'
            WHEN p.n < 100 THEN 'c. 10 to 99' ELSE 'd. 100 or more' END AS ranges_at_the_point,
       count(*) AS ranges, count(DISTINCT (p.carriers, p.la, p.lo)) AS points
FROM ip_node_range_tbl r
JOIN pt p ON p.carriers = r.carriers AND p.la = round(r.lat::numeric, 4) AND p.lo = round(r.lon::numeric, 4)
WHERE r.outcome = 'no node of the carrier within building_max_km()'
GROUP BY 1 ORDER BY 1;

\echo
\echo Distance to the nearest node of the carrier, any group. The limit is
\echo building_max_km().
\echo
SELECT CASE WHEN nearest_km IS NULL THEN 'h. none within 25 km'
            WHEN nearest_km <= 0.5 THEN 'a. 0 to 0.5 km'
            WHEN nearest_km <= 1 THEN 'b. 0.5 to 1 km'
            WHEN nearest_km <= building_max_km() THEN 'c. 1 km to the limit'
            WHEN nearest_km <= 5 THEN 'd. the limit to 5 km'
            WHEN nearest_km <= 10 THEN 'e. 5 to 10 km'
            ELSE 'f. 10 to 25 km' END AS nearest_node,
       count(*) AS ranges
FROM ip_node_range_tbl
GROUP BY 1 ORDER BY 1;

\echo
\echo Placed ranges by the merge groups of their nodes (boris 2026-12-01: both).
\echo
SELECT groups, count(*) AS ranges
FROM (SELECT network, string_agg(merge_group, ' and ' ORDER BY merge_group) AS groups
      FROM ip_node_tbl GROUP BY network) t
GROUP BY 1 ORDER BY 1;

\echo
\echo The 20 carriers with the most ranges in scope.
\echo
SELECT r.provider_id_found,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = r.provider_id_found) AS a_brand,
       count(*) AS ranges, count(*) FILTER (WHERE r.outcome = 'placed') AS placed,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY r.nearest_km))::numeric, 2) AS median_nearest_km
FROM (SELECT x.*, coalesce(x.provider_id, x.carriers[1]) AS provider_id_found FROM ip_node_range_tbl x) r
GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 20;

\echo
\echo To check the word test: the 20 commonest isp and org pairs kept, with
\echo their carrier. A non-carrier here means the test let it through.
\echo
SELECT k.isp, k.org, k.pid AS provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = k.pid) AS a_brand,
       k.ranges
FROM (SELECT isp, org, coalesce(provider_id, carriers[1]) AS pid, count(*) AS ranges
      FROM ip_node_range_tbl GROUP BY 1, 2, 3) k
ORDER BY k.ranges DESC, k.isp, k.org LIMIT 20;

SELECT to_regclass('node_zip_tbl') IS NOT NULL AS has_zctas \gset
\if :has_zctas
\echo
\echo ===========================================================
\echo PLACED RANGES AND THE ZIP CODES THEIR NODES SERVE, from step 7.
\echo ===========================================================
\echo
\echo How many ZIPs, ZCTAs and single-building ZIPs, a placed range targets, over
\echo all its nodes.
\echo
WITH t AS (
    SELECT i.network, count(DISTINCT z.zip) AS zctas
    FROM ip_node_tbl i LEFT JOIN node_zip_tbl z ON z.node_id = i.node_id
    GROUP BY i.network)
SELECT CASE WHEN zctas = 0 THEN 'a. none, its nodes serve no tract'
            WHEN zctas = 1 THEN 'b. 1' WHEN zctas <= 3 THEN 'c. 2 to 3'
            WHEN zctas <= 10 THEN 'd. 4 to 10' WHEN zctas <= 30 THEN 'e. 11 to 30'
            ELSE 'f. over 30' END AS zctas_per_range,
       count(*) AS ranges
FROM t GROUP BY 1 ORDER BY 1;

\echo
\echo Whether the ZIP ip-api gave is among them. A ZCTA approximates a ZIP,
\echo so this is a comparison, not a test of either.
\echo
WITH t AS (
    SELECT r.network, r.zip,
           bool_or(z.zip = left(r.zip, 5)) AS hit, count(z.zip) AS zctas
    FROM ip_node_range_tbl r
    JOIN ip_node_tbl i ON i.network = r.network
    LEFT JOIN node_zip_tbl z ON z.node_id = i.node_id
    WHERE r.outcome = 'placed'
    GROUP BY r.network, r.zip)
SELECT CASE WHEN zctas = 0 THEN 'd. its nodes serve no ZCTA'
            WHEN coalesce(zip, '') = '' THEN 'c. ip-api gave no ZIP'
            WHEN hit THEN 'a. ip-api ZIP among them'
            ELSE 'b. ip-api ZIP not among them' END AS comparison,
       count(*) AS ranges
FROM t GROUP BY 1 ORDER BY 1;
\else
\echo
\echo node_zip_tbl is absent, so the ZIP codes are not reported. Run step 7.
\endif

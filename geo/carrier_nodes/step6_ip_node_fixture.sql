-- ---------------------------------------------------------------------------
-- FIXTURE for step6_ip_node.sql. Runs on the database of suite 8, after
-- step 7, whose nodes it reuses: nodes 1 to 4 of carrier 900001, broadband,
-- on latitude 39.0 at longitudes -104.10, -103.80, -100.00 and -103.50.
-- Refuses to run outside osm_dedupe_test. On latitude 39, 1 km of longitude
-- is 0.011572 degrees.
--
-- Added here:
--   node 5   carrier 900001, dsl, 0.8 km east of node 1
--   node 6   carrier 900002, broadband, 0.5 km east of node 3
--   ASNs       64501 to 900001, 64502 to 900002, 64503 to both
--
-- RANGES, one per outcome. Every isp is checked against the words of its
-- AS's carriers: Testco and Otherco, from bdc_carrier_tbl, the ASN map and
-- the AS names.
--   10.1.0.0/24  Testco Fiber, AS64501, 0.5 km from node 2     placed, node 2
--   10.1.1.0/24  Testco Fiber, AS64501, 0.3 km from node 1 and
--                0.5 km from dsl node 5                         placed, BOTH
--   10.1.2.0/24  Testco Fiber, AS64501, 3 km from node 2        beyond the limit
--   10.1.3.0/24  Testco Fiber, mobile                           not eligible
--   10.1.4.0/24  Unmapped ISP, AS64501                          OUT: isp not a carrier
--   10.1.5.0/24  Testco Fiber, AS64502 (Otherco)                OUT: isp not that carrier
--   10.1.6.0/24  Testco Otherco Joint, AS64503, near nodes 3
--                and 6                                          several carriers
--   10.1.7.0/24  Testco, AS64503 (both), at node 4              placed, Testco only
--   10.1.8.0/24  an ip-api fail, no location                    not eligible
--   10.1.9.0/24  Some Host, no AS                               OUT: AS not a carrier
--   10.1.10.0/24 Testco Fiber, AS64501, far west                none in 25 km
--   10.1.11.0/24 Testco Fiber, org Some University, AS64501,
--                at node 2                                      OUT: org not a carrier
--   10.1.12.0/24 Acme Fiber Communications, AS64501, whose AS
--                name is Testco Fiber Communications             OUT: only generic words shared
--   10.1.13.0/24 Testco Fiber at node 4, ZIP 02238, a P.O. box  not placed; node 4,
--                ZIP with no ZCTA, on no TIGER range, not known whose only other range has
--                                                               no ZIP, is infrastructure
--   10.1.14.0/24 Testco Fiber near node 2, ZIP 02238            not placed; node 2
--                keeps 10.1.0.0/24 at a ZCTA, so is customer proximate
--   10.1.15.0/24 Testco Fiber at node 3, ZIP 02238              not placed; node 3
--                is infrastructure, and its tract has no other node in range
--   10.1.16.0/24 Testco Fiber at node 20, at the White House,   placed, node 20, basis
--                ZIP 20500, no ZCTA but on TIGER ranges         TIGER address ranges
--   10.1.18.0/24 Testco Fiber, ip-api in Colorado near node 2,  not placed: the only range
--                ZIP 10118, the Empire State Building           of 10118 is far from it, so
--                                                               10118 is an ip-api fallback;
--                                                               counts neither way
--                                                               for node 2 (ruling 3)
--   10.1.20.0/24 Testco Fiber, far west, ZIP 02238             not placed, P.O. box: the ZIP
--                                                               kind is decided before the
--                                                               distance to a node
--   10.1.21.0/24 and 10.1.22.0/24, Testco Fiber, one point     no node within the limit;
--                5.2 km from node 2                             city_point_verify.sql
--                                                               counts 2 at one point
--   10.1.23.0/24 Testco Fiber at City Hall, node 22, ZIP 10123 10123 a fallback, 4 km from
--                                                               450 7th Ave; node 22 has no
--                                                               other range, so no evidence
--   10.1.24.0/24 Testco Fiber at node 23, a city centroid node   no node within 25 km: city
--                                                               centroid nodes are not searched
--   10.1.19.0/24 Testco Fiber, ip-api in Colorado, ZIP 20500    moved to the White House and
--                                                               placed at node 20: 1 of the 2
--                                                               ranges of 20500 is far, not
--                                                               more than half
--   10.1.17.0/24 Testco Fiber near node 2, ZIP 10151-0001, on   placed, node 2, basis
--                neither, in zip_building_knowledge.sql, and    Kiro knowledge, not moved
--                with no address, so not moved
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.';
    END IF;
END
$guard$;

INSERT INTO headend_node_tbl (node_id, provider_id, merge_group, lat, lon, basis) VALUES
 (20, 900001, 'broadband', 38.89864, -77.03653, 'devices'),
 (21, 900001, 'broadband', 40.748554, -73.98588, 'devices'),
 (22, 900001, 'broadband', 40.7128, -74.0060, 'devices'),
 (23, 900001, 'broadband', 39.0, -108.0, 'city centroid'),
 (5, 900001, 'dsl', 39.0, -104.0907, 'devices'),
 (6, 900002, 'broadband', 39.0, -99.9942, 'devices');
INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES ('0002', 900002, 'Otherco');

INSERT INTO asn_bdc_brand_map_tbl (asn, decision, bdc_provider_id, bdc_brand_name) VALUES
 (64501, 'brand', 900001, 'Testco'), (64502, 'brand', 900002, 'Otherco'),
 (64503, 'brand', 900001, 'Testco'), (64503, 'brand', 900002, 'Otherco');

ALTER TABLE ip2city_dbiplite_probe_tbl
    ADD COLUMN IF NOT EXISTS lat double precision,
    ADD COLUMN IF NOT EXISTS lon double precision,
    ADD COLUMN IF NOT EXISTS mobile_transit varchar(1),
    ADD COLUMN IF NOT EXISTS status text,
    ADD COLUMN IF NOT EXISTS zip text;
ALTER TABLE ip2city_dbiplite_probe_tbl ADD COLUMN IF NOT EXISTS org text;
INSERT INTO ip2city_dbiplite_probe_tbl (network, isp, org, "as", status, mobile_transit, lat, lon, zip) VALUES
 ('10.1.0.0/24',  'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7942, '80001'),
 ('10.1.1.0/24',  'Testco Fiber', 'Testco Holdings', 'AS64501 Testco', 'success', 'f', 39.0, -104.0965, '80009-0001'),
 ('10.1.2.0/24',  'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7653, '80001'),
 ('10.1.3.0/24',  'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'm', 39.0, -103.8000, '80001'),
 ('10.1.4.0/24',  'Unmapped ISP', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.4884, NULL),
 ('10.1.5.0/24',  'Testco Fiber', NULL, 'AS64502 Other',  'success', 'f', 39.0, -103.8000, NULL),
 ('10.1.6.0/24',  'Testco Otherco Joint', NULL, 'AS64503 Both', 'success', 'f', 39.0, -99.9977, NULL),
 ('10.1.7.0/24',  'Testco', NULL, 'AS64503 Both',   'success', 'f', 39.0, -103.5000, NULL),
 ('10.1.8.0/24',  NULL,           NULL, NULL,             'fail',    NULL, NULL, NULL, NULL),
 ('10.1.9.0/24',  'Some Host',    NULL, NULL,             'success', 'f', 39.0, -103.8000, NULL),
 ('10.1.10.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -110.0000, NULL),
 ('10.1.11.0/24', 'Testco Fiber', 'Some University', 'AS64501 Testco', 'success', 'f', 39.0, -103.7942, '80001'),
 ('10.1.12.0/24', 'Acme Fiber Communications', NULL, 'AS64501 Testco Fiber Communications', 'success', 'f', 39.0, -103.7942, NULL),
 ('10.1.13.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.5000, '02238'),
 ('10.1.14.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.8000, '02238-1234'),
 ('10.1.15.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -100.0000, '02238'),
 ('10.1.16.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 38.8986, -77.0366, '20500'),
 ('10.1.18.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7971, '10118'),
('10.1.19.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7971, '20500'),
('10.1.20.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -110.0000, '02238'),
('10.1.21.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7400, '80001'),
('10.1.22.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7400, '80001'),
('10.1.23.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 40.7128, -74.0060, '10123'),
('10.1.24.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -108.0, '80001'),
 ('10.1.17.0/24', 'Testco Fiber', NULL, 'AS64501 Testco', 'success', 'f', 39.0, -103.7971, '10151-0001');

-- INTERCONNECT, option c as revised: node 6 has one device with a known
-- neighbour of another carrier, so it is marked; node 2 has one such device
-- and one with only its own carrier's neighbours, so it is marked too (one
-- is enough, as at 250 Bent Street); node 5 has a device whose neighbours
-- are only its own carrier's, so it is not; node 3 has a device with no
-- known neighbour, so it stays unknown.
CREATE TABLE headend_node_member_tbl (node_id integer, provider_id integer, merge_group text,
                                      member_kind text, member_id text);
COMMENT ON TABLE headend_node_member_tbl IS 'fixture. Built by carrier_node_merge.py.';
CREATE TABLE headend_node_device_tbl (node_ip inet, provider_id integer, other_carrier_neighbour boolean);
INSERT INTO headend_node_member_tbl VALUES
 (6, 900002, 'broadband', 'device', '10.0.9.1'),
 (2, 900001, 'broadband', 'device', '10.0.9.2'), (2, 900001, 'broadband', 'device', '10.0.9.3'),
 (3, 900001, 'broadband', 'device', '10.0.9.4'), (3, 900001, 'broadband', 'building', 'w9'),
 (5, 900001, 'dsl', 'device', '10.0.9.5');
INSERT INTO headend_node_device_tbl VALUES
 ('10.0.9.1', 900002, true), ('10.0.9.2', 900001, true), ('10.0.9.3', 900001, false),
 ('10.0.9.4', 900001, NULL), ('10.0.9.5', 900001, false),
 ('10.0.9.6', 900001, true), ('10.0.9.7', 900001, true), ('10.0.9.8', 900001, true);

-- DROPPED DEVICES for the mark: 10.0.9.6, left out by ruling a with a
-- measured grade 0.5 km from node 4, marks node 4; 10.0.9.7 the same but a
-- city centroid, so it does not mark node 1; 10.0.9.8 measured but 3 km
-- from any node, so it marks nothing.
-- node_ip is text, as carrier_node_merge.py declares it; inet here hid a
-- type mismatch that stopped boris's run of 2026-12-05.
CREATE TABLE headend_node_excluded_tbl (provider_id integer, merge_group text, node_ip text,
    lat double precision, lon double precision, city text, grade text, reason text, technologies smallint[]);
INSERT INTO headend_node_excluded_tbl VALUES
 (900001, 'broadband', '10.0.9.6', 39.0, -103.4942, '', 'site_subcity', 'two or more links above the ITDK lasthop routers', '{50}'),
 (900001, 'broadband', '10.0.9.7', 39.0, -104.1000, '', 'city_fallback', 'two or more links above the ITDK lasthop routers', '{50}'),
 (900001, 'broadband', '10.0.9.8', 39.0, -103.6500, '', 'site_subcity', 'two or more links above the ITDK lasthop routers', '{50}');

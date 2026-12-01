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
--   isp names  Testco Fiber to 900001, Otherco to 900002, Some Host not a
--              carrier
--   ASNs       64501 to 900001, 64502 to 900002, 64503 to both
--
-- RANGES, one per outcome:
--   10.1.0.0/24  Testco Fiber, AS64501, 0.5 km from node 2     placed, node 2
--   10.1.1.0/24  Testco Fiber, 0.3 km from node 1, 0.5 km from
--                dsl node 5                                     placed, BOTH
--   10.1.2.0/24  Testco Fiber, 3 km from node 2                 beyond the limit
--   10.1.3.0/24  Testco Fiber, mobile                           not eligible
--   10.1.4.0/24  unmapped name, AS64501, 1 km from node 4       placed by ASN
--   10.1.5.0/24  Testco Fiber, AS64502                          disagree
--   10.1.6.0/24  unmapped name, AS64503, near nodes 3 and 6     several carriers
--   10.1.7.0/24  unmapped name, AS64503, at node 4              placed, 900001
--   10.1.8.0/24  an ip-api fail, no location                    not eligible
--   10.1.9.0/24  Some Host, at node 2                           no carrier
--   10.1.10.0/24 Testco Fiber, far west                         none in 25 km
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.';
    END IF;
END
$guard$;

INSERT INTO headend_node_tbl (node_id, provider_id, merge_group, lat, lon, basis) VALUES
 (5, 900001, 'dsl', 39.0, -104.0907, 'devices'),
 (6, 900002, 'broadband', 39.0, -99.9942, 'devices');
INSERT INTO bdc_carrier_tbl (frn, provider_id, brand_name) VALUES ('0002', 900002, 'Otherco');

CREATE TABLE IF NOT EXISTS ipapi_bdc_name_map_tbl (
    ipapi_name text PRIMARY KEY, ipapi_name_norm text NOT NULL, decision text NOT NULL,
    bdc_brand_name text, bdc_provider_id integer, note text,
    approved_at timestamptz NOT NULL DEFAULT now());
INSERT INTO ipapi_bdc_name_map_tbl (ipapi_name, ipapi_name_norm, decision, bdc_brand_name, bdc_provider_id) VALUES
 ('Testco Fiber', 'testco fiber', 'brand', 'Testco', 900001),
 ('Otherco', 'otherco', 'brand', 'Otherco', 900002),
 ('Some Host', 'some host', 'not_a_carrier', NULL, NULL);
INSERT INTO asn_bdc_brand_map_tbl (asn, decision, bdc_provider_id, bdc_brand_name) VALUES
 (64501, 'brand', 900001, 'Testco'), (64502, 'brand', 900002, 'Otherco'),
 (64503, 'brand', 900001, 'Testco'), (64503, 'brand', 900002, 'Otherco');

ALTER TABLE ip2city_dbiplite_probe_tbl
    ADD COLUMN IF NOT EXISTS lat double precision,
    ADD COLUMN IF NOT EXISTS lon double precision,
    ADD COLUMN IF NOT EXISTS mobile_transit varchar(1),
    ADD COLUMN IF NOT EXISTS status text,
    ADD COLUMN IF NOT EXISTS zip text;
INSERT INTO ip2city_dbiplite_probe_tbl (network, isp, "as", status, mobile_transit, lat, lon, zip) VALUES
 ('10.1.0.0/24',  'Testco Fiber', 'AS64501 Testco', 'success', 'f', 39.0, -103.7942, '80001'),
 ('10.1.1.0/24',  'Testco Fiber', NULL,             'success', 'f', 39.0, -104.0965, '80777'),
 ('10.1.2.0/24',  'Testco Fiber', NULL,             'success', 'f', 39.0, -103.7653, '80001'),
 ('10.1.3.0/24',  'Testco Fiber', NULL,             'success', 'm', 39.0, -103.8000, '80001'),
 ('10.1.4.0/24',  'Unmapped ISP', 'AS64501 Testco', 'success', 'f', 39.0, -103.4884, NULL),
 ('10.1.5.0/24',  'Testco Fiber', 'AS64502 Other',  'success', 'f', 39.0, -103.8000, NULL),
 ('10.1.6.0/24',  'Unmapped ISP', 'AS64503 Both',   'success', 'f', 39.0, -99.9977, NULL),
 ('10.1.7.0/24',  'Unmapped ISP', 'AS64503 Both',   'success', 'f', 39.0, -103.5000, NULL),
 ('10.1.8.0/24',  NULL,           NULL,             'fail',    NULL, NULL, NULL, NULL),
 ('10.1.9.0/24',  'Some Host',    NULL,             'success', 'f', 39.0, -103.8000, NULL),
 ('10.1.10.0/24', 'Testco Fiber', NULL,             'success', 'f', 39.0, -110.0000, NULL);

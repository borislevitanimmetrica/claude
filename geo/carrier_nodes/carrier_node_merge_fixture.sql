-- ---------------------------------------------------------------------------
-- FIXTURE for carrier_node_merge.py. Refuses to run outside osm_dedupe_test.
-- Run on a fresh validation schema. Distances are along latitude 42.34, where
-- 1 km of longitude is 0.01215 degrees and 1 km of latitude 0.00899.
--
-- Carrier 1, brands P1 Fiber (50), P1 Cable (40), P1 DSL (10). Carrier 2,
-- brand P2 (40).
--
-- BUILDINGS
--   B1 w1  Newton, tags address   tech 50 and 10, so in BOTH groups
--   B2 w2  0.4 km north of B1     tech 50, no address: joins B1 in broadband,
--                                 B1 stays the primary building
--   B5 w5  1.5 km east of B1      tech 50, Newton: a SECOND Newton building,
--                                 which must stay its own node
--   B4 w4  3.0 km east of B1      tech 10, Newton: a second Newton DSL CO
--   B3 w3  Brookline              tech 10 only, Nominatim address
--   C1 c1, C2 c2, C3 c3           tech 50, far north, in a line 0.6 km and
--                                 0.7 km apart; C2 has the address. C1 joins
--                                 C2; C3 is 0.7 km from that node but 1.3 km
--                                 from C1, so it must be KEPT APART
--   P2 w9  at B1                  carrier 2, tech 40: never joins carrier 1
--
-- DEVICES, carrier 1 unless stated
--   d1  1.5 km south of B1, fibre, measured    joins B1, within 2 km
--   d11 0.6 km east of B1, fibre, measured     joins B1, the NEARER of B1 and
--                                              B5, not both
--   d2, d3, d4  far west, cable, 0, 0.3 and 1.0 km along a line: one devices
--                                              node, centroid recomputed
--   d5  5 km beyond d2, cable                  its own devices node
--   d10 0.48 km from B3, fibre                 B3 is DSL only, so no
--                                              broadband building: own node
--   d6  Brookline centroid, DSL                joins B3, the sole Brookline
--                                              DSL building
--   d7  Newton centroid, DSL                   left out: two Newton DSL
--                                              buildings, B1 and B4
--   d8  Springfield centroid, fibre            no building there, so a
--                                              city centroid node (ruling 2 b)
--   d18 Springfield centroid, cable, at d8     joins the same centroid node
--   d19 Waltham centroid, cable, 0.33 km north of the {d2, d3, d4} node, no
--             Waltham building: joins that node, which does NOT move
--   d20 city centroid grade with no city, fibre  left out: no city to test
--   d21 Lexington centroid, cable, 1.5 km north of the {d2, d3, d4} node, no
--             Lexington building: beyond the minimum separation, so its own
--             city centroid node
--   d9  region grade, fibre                    left out: no building info
--   e1  carrier 2, 0.5 km from P2, cable       joins P2
--   d15 Andover centroid, fibre, 5 km from C2, the sole Andover building:
--             left out, because it is over 2 km away
--   w20 Lowell DSL building with NO address; only Nominatim gave its city.
--       d16, a Lowell centroid DSL device 1 km away, must join it (fix 1)
--   w24 0.1 km east of B5, no tag, attributed to carrier 1 for fibre by
--       the BDC cable and fibre rule: joins the B5 node
--   w23 0.2 km south of B1, no tag, attributed to carrier 1 for fibre by
--       osm_exchange_operator.py: joins the B1 broadband node
--   w21 a DSL building no name attributes, attributed to carrier 1 by the
--       BDC DSL filer rule; d17, a measured DSL device 0.49 km away, must
--       join it (fix 2)
--   d12, d13  cable, 0.756 km apart near 45.66 N, 78.69 W: the pair the
--             first grid missed, which must become ONE node
--
-- THE DEVICE RULE, last carrier hop. Every device above is the last hop
-- of one reached landmark trace. Seven more cable devices, 4 km or more
-- from everything, test what counts:
--   10.0.0.30  no trace at all                          not a last hop
--   10.0.0.31  only an excluded-internal trace          not a last hop
--   10.0.0.32  only a reached-unnamed trace             not, counted as unnamed
--   10.0.0.33  only a trace of itself                   not a last hop
--   10.0.0.34  only a reached mtr-icmp RANGE trace      a last hop
--   10.0.0.35  only an ip-api range row                 not a last hop
--   10.0.0.36  a range trace ending inside the range    not a last hop
-- With --devices all, each forms its own devices node: 23 nodes, 4 left out.
-- With the default rule, only 10.0.0.34 does: 17 nodes, 10 left out.
--
-- EXPECTED, every device: broadband carrier 1, 10 nodes: {B1, B2, d1, d11}, {B5},
-- {d2, d3, d4, d19}, {d5}, {d10}, {d12, d13}, {C1, C2}, {C3}, {d8, d18},
-- {d21}.
-- dsl carrier 1, 5 nodes: {B1}, {B3, d6}, {B4}, {w20, d16}, {w21, d17}.
-- carrier 2, 1 node: {P2, e1}. 16 in all,
-- 1 pair kept apart, 4 devices left out: d7, d9, d15, d20.
-- ---------------------------------------------------------------------------

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION 'REFUSING TO RUN outside osm_dedupe_test. Nothing was changed.';
    END IF;
END
$guard$;

CREATE TABLE IF NOT EXISTS step5_config_tbl (
    config_id serial PRIMARY KEY, gap_unit text NOT NULL,
    distance_multiple numeric NOT NULL, step_pctile numeric NOT NULL,
    step_km numeric, min_separation_km numeric NOT NULL, note text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now());
INSERT INTO step5_config_tbl (gap_unit, distance_multiple, step_pctile, step_km,
                              min_separation_km, note)
VALUES ('one_census_tract', 2.0, 0.10, 0.867, 0.867, 'fixture');

CREATE TABLE IF NOT EXISTS node_out_of_scope_tbl (node_ip inet);
CREATE TABLE IF NOT EXISTS asn_technology_tbl (asn bigint, technology text);
CREATE TABLE IF NOT EXISTS brand_discriminable_tbl (
    provider_id integer, brand_name text, apply_serving_rule boolean);
CREATE TABLE IF NOT EXISTS tech_serves_tbl (verdict text, serves smallint);
CREATE TABLE IF NOT EXISTS osm_carrier_tbl (osm_id text, provider_id integer, brand_name text);
CREATE TABLE IF NOT EXISTS osm_exchange_bdc_attr_tbl (osm_id text, provider_id integer);
CREATE TABLE IF NOT EXISTS osm_exchange_addr_fill_tbl (osm_id text, status text, locality text);
INSERT INTO osm_carrier_tbl VALUES ('w1', 1, 'P1 Fiber'), ('w2', 1, 'P1 Fiber'), ('w5', 1, 'P1 Fiber'),
 ('w4', 1, 'P1 DSL'), ('w3', 1, 'P1 DSL'), ('c1', 1, 'P1 Fiber'), ('c2', 1, 'P1 Fiber'),
 ('c3', 1, 'P1 Fiber'), ('w9', 2, 'P2'), ('w20', 1, 'P1 DSL');
INSERT INTO osm_exchange_bdc_attr_tbl VALUES ('w21', 1), ('w22', NULL);
CREATE TABLE IF NOT EXISTS osm_exchange_operator_tbl (osm_id text, provider_id integer,
    technologies smallint[], source text, evidence text);
COMMENT ON TABLE osm_exchange_operator_tbl IS 'fixture. Built by osm_exchange_operator.py.';
INSERT INTO osm_exchange_operator_tbl VALUES ('w23', 1, '{50}', 'llm, bdc filer checked', 'P1 Fiber'),
 ('w21', 1, '{50}', 'llm, bdc filer checked', 'stale: the BDC rule attributes w21, so this row must be ignored');
CREATE TABLE IF NOT EXISTS osm_exchange_bdc_bb_tbl (osm_id text, provider_id integer,
    technologies smallint[], ring smallint);
COMMENT ON TABLE osm_exchange_bdc_bb_tbl IS 'fixture. Built by osm_exchange_bdc_attr.py.';
INSERT INTO osm_exchange_bdc_bb_tbl VALUES ('w24', 1, '{50}', 0);
INSERT INTO osm_exchange_stage_tbl (osm_id, lon, lat, operator, name, ref, telecom, building) VALUES
 ('w24', -71.18975, 42.3370, '', '', '', 'exchange', 'yes'),
 ('w23', -71.2092, 42.3352, '', '', '', 'exchange', 'yes'),
 ('w21', -71.5000, 43.0000, '', '', '', 'exchange', 'yes'),
 ('w22', -72.0000, 43.5000, '', '', '', 'exchange', 'yes');
ALTER TABLE osm_exchange_addr_fill_tbl ADD COLUMN IF NOT EXISTS state text;
INSERT INTO osm_exchange_addr_fill_tbl (osm_id, status, locality, state) VALUES ('w20', 'ok', 'Lowell', 'Massachusetts'), ('w2', 'ok', 'Newton', 'Massachusetts');
CREATE TABLE IF NOT EXISTS osm_building_addr_tbl (
    osm_id text PRIMARY KEY, source text, street_line text, locality text,
    state text, postcode text, km_from_building double precision);

INSERT INTO asn_bdc_brand_map_tbl (asn, decision, bdc_provider_id, bdc_brand_name) VALUES
 (101, 'brand', 1, 'P1 Fiber'), (102, 'brand', 1, 'P1 Cable'),
 (103, 'brand', 1, 'P1 DSL'), (201, 'brand', 2, 'P2');
INSERT INTO brand_tech_tbl (provider_id, brand_name, technology) VALUES
 (1, 'P1 Fiber', 50), (1, 'P1 Cable', 40), (1, 'P1 DSL', 10), (2, 'P2', 40);
INSERT INTO brand_discriminable_tbl VALUES
 (1, 'P1 Fiber', false), (1, 'P1 Cable', false), (1, 'P1 DSL', false), (2, 'P2', false);

INSERT INTO provider_tech_site_osm_tbl
       (site_key, provider_id, brand_name, technology, tech_basis, source, osm_id,
        city, region, lat, lon, nodes_aggregated) VALUES
 (1, 1, 'P1 Fiber', 50, 'osm_building', 'osm_exchange', 'w1', 'Newton CO', NULL, 42.3370, -71.2092, 1),
 (2, 1, 'P1 DSL',   10, 'osm_building', 'osm_exchange', 'w1', 'Newton CO', NULL, 42.3370, -71.2092, 1),
 (3, 1, 'P1 Fiber', 50, 'osm_building', 'osm_exchange', 'w2', '', NULL, 42.3406, -71.2092, 1),
 (4, 1, 'P1 Fiber', 50, 'osm_building', 'osm_exchange', 'w5', '', NULL, 42.3370, -71.19097, 1),
 (5, 1, 'P1 DSL',   10, 'osm_building', 'osm_exchange', 'w4', '', NULL, 42.3370, -71.1727, 1),
 (6, 1, 'P1 DSL',   10, 'osm_building', 'osm_exchange', 'w3', 'Brookline CO', NULL, 42.3318, -71.1212, 1),
 (7, 1, 'P1 Fiber', 50, 'osm_building', 'osm_exchange', 'c1', '', NULL, 42.5000, -71.00000, 1),
 (8, 1, 'P1 Fiber', 50, 'osm_building', 'osm_exchange', 'c2', '', NULL, 42.5000, -70.99269, 1),
 (9, 1, 'P1 Fiber', 50, 'osm_building', 'osm_exchange', 'c3', '', NULL, 42.5000, -70.98416, 1),
 (10, 2, 'P2',      40, 'osm_building', 'osm_exchange', 'w9', '', NULL, 42.3370, -71.2092, 1),
 (11, 1, 'P1 Fiber', 50, 'itdk', 'itdk_node', NULL, 'Newton', 'MA', 42.3370, -71.2092, 3),
 (12, 1, 'P1 DSL',   10, 'osm_building', 'osm_exchange', 'w20', '', NULL, 42.6334, -71.3162, 1);

INSERT INTO osm_building_addr_tbl VALUES
 ('w1', 'a. osm tags', '1 Washington Street', 'Newton', 'MA', '02458', 0),
 ('w2', 'd. none', NULL, NULL, NULL, NULL, NULL),
 ('w5', 'a. osm tags', '50 Elm Street', 'City of Newton', 'MA', '02458', 0),
 ('w4', 'c. llm, verified', '9 Oak Road, Newton, MA 02459', NULL, NULL, NULL, 0.3),
 ('w3', 'b. nominatim', '7 Beta Road', 'Brookline', 'Massachusetts', '02445', 0.01),
 ('c1', 'd. none', NULL, NULL, NULL, NULL, NULL),
 ('c2', 'a. osm tags', '2 North Road', 'Andover', 'MA', '01810', 0),
 ('c3', 'd. none', NULL, NULL, NULL, NULL, NULL),
 ('w9', 'a. osm tags', '1 Washington Street', 'Newton', 'MA', '02458', 0),
 ('w20', 'd. none', NULL, NULL, NULL, NULL, NULL);

INSERT INTO node_asn_wide_tbl (node_ip, lat, lon, city, region_eff, grade, precision_band, origin_asn) VALUES
 ('10.0.0.1',  42.3235, -71.2092,  'Newton',      'MA', 'site_subcity', NULL, 101),
 ('10.0.0.11', 42.3370, -71.20191, 'Newton',      'MA', 'operator_named', NULL, 101),
 ('10.0.0.2',  42.4000, -71.30000, 'Waltham',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.3',  42.4000, -71.29635, 'Waltham',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.4',  42.4000, -71.28783, 'Waltham',     'MA', 'site_subcity', NULL, 102),
 ('10.0.0.5',  42.4000, -71.23920, 'Waltham',     'MA', 'site_subcity', NULL, 102),
 ('10.0.0.10', 42.3318, -71.12700, 'Brookline',   'MA', 'site_subcity', NULL, 101),
 ('10.0.0.6',  42.3300, -71.12000, 'Brookline',   'MA', 'city_fallback', NULL, 103),
 ('10.0.0.7',  42.3370, -71.20000, 'Newton',      'MA', 'city_fallback', NULL, 103),
 ('10.0.0.8',  42.1015, -72.58980, 'Springfield', 'MA', 'city_unchecked', NULL, 101),
 ('10.0.0.18', 42.1015, -72.58980, 'Springfield', 'MA', 'city_fallback', NULL, 102),
 ('10.0.0.19', 42.4030, -71.29470, 'Waltham',     'MA', 'city_fallback', NULL, 102),
 ('10.0.0.20', 42.2500, -71.50000, NULL,          'MA', 'city_fallback', NULL, 101),
 ('10.0.0.21', 42.4135, -71.29470, 'Lexington',   'MA', 'city_fallback', NULL, 102),
 ('10.0.0.9',  42.3000, -71.80000, NULL,          'MA', 'region', NULL, 101),
 ('10.0.0.12', 42.2000, -71.00000, 'Quincy',      'MA', 'facility', NULL, 101),
 ('10.9.0.1',  42.3370, -71.20312, 'Newton',      'MA', 'site_subcity', NULL, 201),
 ('10.0.0.15', 42.5000, -70.93147, 'Andover', 'MA', 'city_fallback', NULL, 101),
 ('10.0.0.16', 42.6334, -71.30400, 'Lowell',  'MA', 'city_fallback', NULL, 103),
 ('10.0.0.17', 43.0000, -71.49400, 'Concord', 'NH', 'site_subcity', NULL, 103),
 ('10.0.0.30', 42.4500, -71.40000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.31', 42.4700, -71.45000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.32', 42.4900, -71.50000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.33', 42.5100, -71.55000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.34', 42.5300, -71.60000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.35', 42.5500, -71.65000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.36', 42.5700, -71.70000, 'Bedford',     'MA', 'operator_named', NULL, 102),
 ('10.0.0.13', 45.6642126604798, -78.69054144650929, 'Huntsville', 'ON', 'site_subcity', NULL, 102),
 ('10.0.0.14', 45.668966221481966, -78.68357982435695, 'Huntsville', 'ON', 'site_subcity', NULL, 102);

CREATE TABLE IF NOT EXISTS ovt_places_usa_ip_trace (
    ip inet PRIMARY KEY, last_hop_ip inet, last_hop_hostname text, status text);
INSERT INTO ovt_places_usa_ip_trace (ip, last_hop_ip, status)
SELECT '198.18.0.0'::inet + row_number() OVER (ORDER BY node_ip), node_ip, 'reached'
FROM node_asn_wide_tbl WHERE NOT node_ip <<= '10.0.0.30/31'::inet AND NOT node_ip <<= '10.0.0.32/30'::inet
                         AND node_ip <> '10.0.0.36'::inet;
INSERT INTO ovt_places_usa_ip_trace (ip, last_hop_ip, status) VALUES
 ('198.19.0.1', '10.0.0.31', 'excluded-internal'),
 ('198.19.0.2', '10.0.0.32', 'reached-unnamed'),
 ('10.0.0.33', '10.0.0.33', 'reached'),
 ('198.19.0.3', NULL, 'incomplete');
ALTER TABLE ip2city_dbiplite_traceroute_tbl ADD COLUMN IF NOT EXISTS status text;
INSERT INTO ip2city_dbiplite_traceroute_tbl (network, probe_method, last_hop_ip, status) VALUES
 ('203.0.113.0/24', 'mtr-icmp', '10.0.0.34', 'reached'),
 ('203.0.114.0/24', 'ip-api', '10.0.0.35', 'reached'),
 ('10.0.0.36/32', 'mtr-udp', '10.0.0.36', 'reached');

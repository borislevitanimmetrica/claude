-- Fixture for node_proximity_measure.sql. Refuses to run outside the
-- throwaway database osm_dedupe_test. Run on a fresh validation schema.
--
-- PART 1 cases, provider 1 technology 50 unless stated, on latitude 40:
--   sites 1 and 2   ITDK, 0.43 km apart            close, different points
--   sites 3 and 4   ITDK, same point               close, same point
--   sites 5 and 6   ITDK and OSM, 0.26 km apart    close, different points
--   sites 7 and 8   ITDK, 1.7 km apart             NOT close
--   site 9          technology 40 at site 1        NOT a pair, other technology
--   site 10         provider 2 at site 1           NOT a pair, other provider
-- So 3 close pairs: 2 ITDK and ITDK, of which 1 at the same point, and 1
-- ITDK and OSM.
--
-- PART 2 cases, node_asn_wide_tbl:
--   ASN 100 Denver: 3 devices, at 0, 0.3 and 6 km    spread up to 5 km:
--                   the mean is 2.1 km from the first, so the furthest
--                   device is 3.9 km from the mean
--   ASN 100 Boulder: 2 devices at one point           one point
--   ASN 200 Denver: 2 devices 0.2 km apart            within min separation
--   a facility grade device, which is excluded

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

INSERT INTO provider_tech_site_osm_tbl
       (site_key, provider_id, brand_name, technology, tech_basis, source,
        osm_id, city, region, lat, lon, nodes_aggregated) VALUES
 (1, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -105.000, 1),
 (2, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -104.995, 1),
 (3, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -104.900, 1),
 (4, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -104.900, 1),
 (5, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -104.800, 1),
 (6, 1, 'A', 50, 'x', 'osm_exchange', 'w1', 'b', NULL, 40.0, -104.797, 1),
 (7, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -104.700, 1),
 (8, 1, 'A', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -104.680, 1),
 (9, 1, 'A', 40, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -105.000, 1),
 (10, 2, 'B', 50, 'x', 'itdk_node', NULL, 'c', 'CO', 40.0, -105.000, 1);

INSERT INTO node_asn_wide_tbl (node_ip, lat, lon, city, region_eff, grade,
                               precision_band, origin_asn) VALUES
 ('10.0.0.1', 39.700, -105.000, 'Denver', 'CO', 'site_subcity', NULL, 100),
 ('10.0.0.2', 39.700, -104.9965, 'Denver', 'CO', 'site_subcity', NULL, 100),
 ('10.0.0.3', 39.700, -104.930, 'Denver', 'CO', 'city_fallback', NULL, 100),
 ('10.0.0.4', 40.015, -105.270, 'Boulder', 'CO', 'city_fallback', NULL, 100),
 ('10.0.0.5', 40.015, -105.270, 'Boulder', 'CO', 'city_fallback', NULL, 100),
 ('10.0.0.6', 39.700, -105.000, 'Denver', 'CO', 'site_subcity', NULL, 200),
 ('10.0.0.7', 39.700, -104.9977, 'Denver', 'CO', 'site_subcity', NULL, 200),
 ('10.0.0.8', 39.900, -104.000, 'Denver', 'CO', 'facility', NULL, 200);

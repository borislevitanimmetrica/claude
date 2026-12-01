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
-- WHICH CARRIER. Both of boris's approved maps are read:
--   ipapi_bdc_name_map_tbl  the ip-api isp name, decision 'brand'
--   asn_bdc_brand_map_tbl   the ASN in the ip-api "as" field, decision
--                           'brand'; it is the map the ITDK devices of the
--                           nodes were attributed by, and one ASN can map to
--                           several carriers
-- Where both name a carrier and the isp name's carrier is not among the
-- ASN's, the range is not placed and is counted. Where only the ASN names
-- carriers and it names several, each is tried, and the range is placed
-- only if exactly one of them has a node within the limit. Both are my
-- choices, not rulings, and the report counts each.
--
-- WHICH NODE. In each merge group, broadband and dsl, the nearest node of
-- the carrier within building_max_km(), 2 km (boris: 2 km throughout). A
-- range within the limit of a node in BOTH groups goes to both (boris
-- ruling 3, 2026-12-01: both). Nearest nodes out to 25 km are measured for
-- the report only, so the cost of the limit can be seen.
--
-- WHAT IT WRITES, both derived, replaced in one transaction:
--   ip_node_range_tbl  one row per eligible range: the carrier found, the
--                      outcome, the nearest node distance
--   ip_node_tbl        one row per placed range and merge group: its node
-- Nothing else is changed. An index on headend_node_tbl, the one
-- step4_node.sql creates, is created if absent.
--
-- Usage:
--   psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/step6_ip_node.sql
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on
\ir carrier_node_limits.sql

DO $precheck$
DECLARE
    missing text;
    n_dup   bigint;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('ip2city_dbiplite_probe_tbl'), ('ipapi_bdc_name_map_tbl'),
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
                 ('ipapi_bdc_name_map_tbl', 'ipapi_name'), ('ipapi_bdc_name_map_tbl', 'decision'),
                 ('ipapi_bdc_name_map_tbl', 'bdc_provider_id'),
                 ('asn_bdc_brand_map_tbl', 'asn'), ('asn_bdc_brand_map_tbl', 'decision'),
                 ('asn_bdc_brand_map_tbl', 'bdc_provider_id')) AS v(t, c)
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
    WHERE c.relname IN ('ip_node_tbl', 'ip_node_range_tbl')
      AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE '%Built by step6_ip_node.sql.%';
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables exist and were not built by step6_ip_node.sql: %. NOTHING WAS DROPPED.', missing;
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

CREATE TEMP TABLE s6_range_tmp AS
SELECT p.network, p.lat::double precision AS lat, p.lon::double precision AS lon,
       p.isp, p.zip,
       CASE WHEN p."as" ~ '^AS[0-9]+' THEN substring(p."as" FROM '^AS([0-9]+)')::bigint END AS asn
FROM ip2city_dbiplite_probe_tbl p
WHERE p.mobile_transit = 'f' AND p.lat IS NOT NULL AND p.lon IS NOT NULL;
CREATE INDEX ON s6_range_tmp (network);
ANALYZE s6_range_tmp;

CREATE TEMP TABLE s6_id_tmp AS
WITH ids AS (
    SELECT r.network,
           (SELECT m.bdc_provider_id FROM ipapi_bdc_name_map_tbl m
            WHERE m.ipapi_name = r.isp AND m.decision = 'brand'
              AND m.bdc_provider_id IS NOT NULL) AS name_pid,
           (SELECT array_agg(DISTINCT m.bdc_provider_id ORDER BY m.bdc_provider_id)
            FROM asn_bdc_brand_map_tbl m
            WHERE m.asn = r.asn AND m.decision = 'brand'
              AND m.bdc_provider_id IS NOT NULL) AS asn_pids
    FROM s6_range_tmp r)
SELECT network, name_pid, asn_pids,
       CASE WHEN name_pid IS NULL AND asn_pids IS NULL THEN 'no carrier identified'
            WHEN name_pid IS NOT NULL AND asn_pids IS NOT NULL
                 AND NOT name_pid = ANY (asn_pids) THEN 'isp name and ASN name different carriers'
            WHEN name_pid IS NOT NULL AND asn_pids IS NOT NULL THEN 'isp name and ASN'
            WHEN name_pid IS NOT NULL THEN 'isp name'
            WHEN cardinality(asn_pids) = 1 THEN 'ASN'
            ELSE 'ASN, several carriers' END AS id_source
FROM ids;

CREATE TEMP TABLE s6_cand_tmp AS
SELECT network, name_pid AS provider_id FROM s6_id_tmp
WHERE id_source IN ('isp name and ASN', 'isp name')
UNION
SELECT network, unnest(asn_pids) FROM s6_id_tmp
WHERE id_source IN ('ASN', 'ASN, several carriers');
ANALYZE s6_cand_tmp;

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
    FROM s6_near_tmp GROUP BY network)
SELECT r.network, r.isp, r.asn, r.zip, r.lat, r.lon, i.id_source, nr.nearest_km,
       CASE WHEN i.id_source IN ('no carrier identified', 'isp name and ASN name different carriers')
                 THEN i.id_source
            WHEN nr.network IS NULL THEN 'no node of the carrier within 25 km'
            WHEN nr.placed_pids IS NULL THEN 'no node of the carrier within building_max_km()'
            WHEN cardinality(nr.placed_pids) > 1 THEN 'nodes of several carriers within building_max_km()'
            ELSE 'placed' END AS outcome,
       CASE WHEN cardinality(nr.placed_pids) = 1 THEN nr.placed_pids[1] END AS provider_id
FROM s6_range_tmp r
JOIN s6_id_tmp i ON i.network = r.network
LEFT JOIN nr ON nr.network = r.network;

BEGIN;
DROP TABLE IF EXISTS ip_node_tbl;
DROP TABLE IF EXISTS ip_node_range_tbl;
CREATE TABLE ip_node_range_tbl AS
SELECT network, isp, asn, zip, lat, lon, id_source, outcome, provider_id, nearest_km
FROM s6_result_tmp;
ALTER TABLE ip_node_range_tbl ADD PRIMARY KEY (network);
ALTER TABLE ip_node_range_tbl ADD CHECK ((outcome = 'placed') = (provider_id IS NOT NULL));
COMMENT ON TABLE ip_node_range_tbl IS
'Step 6: every fixed ip-api range with a location, the carrier found for it by the approved isp name and ASN maps, the outcome, and the distance to the nearest node of that carrier out to 25 km. Built by step6_ip_node.sql.';
CREATE TABLE ip_node_tbl AS
SELECT s.network, s.provider_id, n.merge_group, n.node_id, n.km
FROM s6_result_tmp s
JOIN s6_near_tmp n ON n.network = s.network AND n.provider_id = s.provider_id
WHERE s.outcome = 'placed' AND n.km <= building_max_km();
ALTER TABLE ip_node_tbl ADD PRIMARY KEY (network, merge_group);
CREATE INDEX ip_node_node_ix ON ip_node_tbl (node_id);
COMMENT ON TABLE ip_node_tbl IS
'Step 6: each placed range and the nearest node of its carrier within building_max_km() in each merge group; a range near nodes of both groups has both rows (boris ruling 3). Built by step6_ip_node.sql.';
COMMIT;
ANALYZE ip_node_range_tbl;
ANALYZE ip_node_tbl;

\echo
\echo ===========================================================
\echo STEP 6 OUTCOMES, every fixed range with a location.
\echo ===========================================================
\echo
SELECT outcome, id_source, count(*) AS ranges
FROM ip_node_range_tbl GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo Distance to the nearest node of the carrier found, any group, for the
\echo ranges whose carrier was found. The limit is building_max_km().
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
WHERE id_source NOT IN ('no carrier identified', 'isp name and ASN name different carriers')
GROUP BY 1 ORDER BY 1;

\echo
\echo Placed ranges by the merge groups of their nodes (ruling 3: both).
\echo
SELECT groups, count(*) AS ranges
FROM (SELECT network, string_agg(merge_group, ' and ' ORDER BY merge_group) AS groups
      FROM ip_node_tbl GROUP BY network) t
GROUP BY 1 ORDER BY 1;

\echo
\echo The 20 carriers with the most fixed ranges found.
\echo
SELECT r.provider_id_found,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b WHERE b.provider_id = r.provider_id_found) AS a_brand,
       count(*) AS ranges, count(*) FILTER (WHERE r.outcome = 'placed') AS placed,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY r.nearest_km))::numeric, 2) AS median_nearest_km
FROM (SELECT x.*, coalesce(x.provider_id, i.name_pid, i.asn_pids[1]) AS provider_id_found
      FROM ip_node_range_tbl x JOIN s6_id_tmp i ON i.network = x.network
      WHERE x.id_source NOT IN ('no carrier identified', 'isp name and ASN name different carriers')) r
GROUP BY 1 ORDER BY 3 DESC, 1 LIMIT 20;

SELECT to_regclass('node_zcta_tbl') IS NOT NULL AS has_zctas \gset
\if :has_zctas
\echo
\echo ===========================================================
\echo PLACED RANGES AND THE ZIP CODES THEIR NODES SERVE, from step 7.
\echo ===========================================================
\echo
\echo How many ZCTAs a placed range targets, over all its nodes.
\echo
WITH t AS (
    SELECT i.network, count(DISTINCT z.zcta) AS zctas
    FROM ip_node_tbl i LEFT JOIN node_zcta_tbl z ON z.node_id = i.node_id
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
           bool_or(z.zcta = left(r.zip, 5)) AS hit, count(z.zcta) AS zctas
    FROM ip_node_range_tbl r
    JOIN ip_node_tbl i ON i.network = r.network
    LEFT JOIN node_zcta_tbl z ON z.node_id = i.node_id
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
\echo node_zcta_tbl is absent, so the ZIP codes are not reported. Run step 7.
\endif

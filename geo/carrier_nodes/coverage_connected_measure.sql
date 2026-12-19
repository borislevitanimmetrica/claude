-- ---------------------------------------------------------------------------
-- WHAT IS LOST IF ONLY CONNECTED TRACTS ARE SERVED. boris 2026-12-08, answer 2,
-- tentative: a tract is served by a node only when the carrier's BDC coverage
-- is continuous between them, up to 160.9344 km. Today step 5 gives a tract
-- that connects to no node its nearest node anyway. boris: "Test both the
-- current assignment and my decision in answer 2 ... and report ZIPs or
-- census tracts that lose coverage if answer 2 is applied. I will then
-- decide."
--
-- From step5_node_site_tbl, read only. Each carrier, technology and tract
-- pair is, under each rule:
--   current     served by node_id whenever step 5 placed it
--   connected   served by node_id when its basis is 'nearest connected
--               node'; by nearest_connected_node (within 160.9344 km, the
--               step 5 search) when the basis is 'connected only beyond the
--               limit'; NOT served when 'nearest node, none connected'
-- A carrier ZCTA (carrier, merge group, ZCTA) is lost when every pair of the
-- carrier and group with land in it is served under current and none under
-- connected. A ZCTA is lost outright when it has carrier pairs, some carrier
-- serves it under current, and no carrier serves it under connected.
-- Rural signal: the land area of the tract (census_tract_tbl.aland_sqmi).
--
-- READ ONLY. Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/coverage_connected_measure.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('step5_node_site_tbl', 'step5_node_assign.py'), ('tract_zcta_tbl', 'step7_tract_zcta.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was measured.', bad;
    END IF;
    SELECT string_agg(v.c, ', ') INTO bad
    FROM (VALUES ('tract_geoid'), ('state_usps'), ('aland_sqmi')) AS v(c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns
                      WHERE table_schema = 'public' AND table_name = 'census_tract_tbl' AND column_name = v.c);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'census_tract_tbl has no column %. Nothing was measured.', bad;
    END IF;
    IF to_regclass('bdc_carrier_tbl') IS NULL THEN
        RAISE EXCEPTION 'bdc_carrier_tbl is missing. Nothing was measured.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE cc_pair_tmp AS
SELECT s.provider_id, s.technology, s.tract_geoid, s.merge_group, s.basis, s.km,
       s.node_id AS current_node,
       CASE WHEN s.basis = 'nearest connected node' THEN s.node_id
            WHEN s.basis = 'nearest node, connected only beyond the limit' THEN s.nearest_connected_node END AS connected_node,
       t.state_usps, t.aland_sqmi
FROM step5_node_site_tbl s
LEFT JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid;
ANALYZE cc_pair_tmp;

CREATE TEMP TABLE cc_zpair_tmp AS
SELECT p.provider_id, p.merge_group, z.zcta, p.tract_geoid, p.current_node, p.connected_node
FROM cc_pair_tmp p JOIN tract_zcta_tbl z ON z.tract_geoid = p.tract_geoid AND z.arealand_part > 0;
ANALYZE cc_zpair_tmp;

CREATE TEMP TABLE cc_czcta_tmp AS
SELECT provider_id, merge_group, zcta,
       bool_or(current_node IS NOT NULL) AS current_served,
       bool_or(connected_node IS NOT NULL) AS connected_served
FROM cc_zpair_tmp GROUP BY 1, 2, 3;

CREATE TEMP TABLE cc_zcta_tmp AS
SELECT zcta, bool_or(current_served) AS current_served, bool_or(connected_served) AS connected_served,
       count(*) FILTER (WHERE current_served AND NOT connected_served) AS carriers_lost
FROM cc_czcta_tmp GROUP BY 1;

\echo
\echo ===========================================================
\echo 1. TRACT PAIRS under each rule.
\echo ===========================================================
\echo
SELECT CASE basis WHEN 'nearest connected node' THEN 'a. connected, the same node either way'
                  WHEN 'nearest node, connected only beyond the limit' THEN 'b. connected only beyond the limit: moves to its nearest connected node'
                  WHEN 'nearest node, none connected' THEN 'c. connects to no node: served now, unserved under connected'
                  ELSE 'd. unplaced either way' END AS pairs_kind,
       count(*) AS pairs, count(DISTINCT tract_geoid) AS tracts,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY km))::numeric, 1) AS median_km_to_current_node
FROM cc_pair_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo The pairs that would be unserved, by tract land area, the rural signal.
\echo
SELECT CASE WHEN aland_sqmi IS NULL THEN 'f. tract area unknown'
            WHEN aland_sqmi < 1 THEN 'a. under 1 sq mi' WHEN aland_sqmi < 10 THEN 'b. 1 to 10'
            WHEN aland_sqmi < 100 THEN 'c. 10 to 100' WHEN aland_sqmi < 1000 THEN 'd. 100 to 1000'
            ELSE 'e. 1000 or more' END AS tract_land_area,
       count(*) FILTER (WHERE basis = 'nearest node, none connected') AS pairs_lost,
       count(*) FILTER (WHERE current_node IS NOT NULL) AS pairs_served_now,
       round(100.0 * count(*) FILTER (WHERE basis = 'nearest node, none connected')
             / nullif(count(*) FILTER (WHERE current_node IS NOT NULL), 0), 1) AS pct_lost
FROM cc_pair_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo 2. ZIP CODES (ZCTAs) that lose coverage under connected.
\echo ===========================================================
\echo
SELECT 'carrier ZCTAs' AS unit, count(*) FILTER (WHERE current_served) AS served_now,
       count(*) FILTER (WHERE connected_served) AS served_under_connected,
       count(*) FILTER (WHERE current_served AND NOT connected_served) AS lost
FROM cc_czcta_tmp
UNION ALL
SELECT 'ZCTAs, any carrier', count(*) FILTER (WHERE current_served), count(*) FILTER (WHERE connected_served),
       count(*) FILTER (WHERE current_served AND NOT connected_served)
FROM cc_zcta_tmp;

\echo
\echo Carrier ZCTAs lost, by merge group and state.
\echo
SELECT c.merge_group, coalesce(s.state_usps, '?') AS state, count(*) AS carrier_zctas_lost
FROM cc_czcta_tmp c
LEFT JOIN (SELECT DISTINCT ON (zcta) zcta, state_usps FROM cc_pair_tmp p
           JOIN tract_zcta_tbl z ON z.tract_geoid = p.tract_geoid AND z.arealand_part > 0
           ORDER BY zcta, z.arealand_part DESC, state_usps) s ON s.zcta = c.zcta
WHERE c.current_served AND NOT c.connected_served
GROUP BY 1, 2 ORDER BY 3 DESC, 1, 2 LIMIT 30;

\echo
\echo The 30 ZCTAs that would lose every carrier, with how many carriers serve
\echo them now and the nearest node distance of their pairs now.
\echo
SELECT z.zcta, z.carriers_lost AS carriers_now, round(min(p.km)::numeric, 1) AS nearest_km_now,
       round(max(p.km)::numeric, 1) AS furthest_km_now, min(p.state_usps) AS state
FROM cc_zcta_tmp z
JOIN cc_zpair_tmp q ON q.zcta = z.zcta
JOIN cc_pair_tmp p ON p.provider_id = q.provider_id AND p.tract_geoid = q.tract_geoid AND p.merge_group = q.merge_group
WHERE z.current_served AND NOT z.connected_served
GROUP BY z.zcta, z.carriers_lost ORDER BY z.carriers_lost DESC, min(p.km), z.zcta LIMIT 30;

\echo
\echo The 30 carriers losing the most carrier ZCTAs.
\echo
SELECT c.provider_id, coalesce(b.brand, '') AS brand, c.merge_group,
       count(*) FILTER (WHERE NOT c.connected_served) AS carrier_zctas_lost, count(*) AS carrier_zctas_now
FROM cc_czcta_tmp c
LEFT JOIN (SELECT provider_id, min(brand_name) AS brand FROM bdc_carrier_tbl GROUP BY 1) b ON b.provider_id = c.provider_id
WHERE c.current_served
GROUP BY c.provider_id, b.brand, c.merge_group
HAVING count(*) FILTER (WHERE NOT c.connected_served) > 0
ORDER BY 4 DESC, 1, 3 LIMIT 30;

\echo
\echo COVERAGE CONNECTED MEASURE DONE

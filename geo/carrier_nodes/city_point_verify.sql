-- ---------------------------------------------------------------------------
-- ARE THE POINTS HOLDING MANY RANGES ip-api CITY DEFAULTS? boris 2026-12-05:
-- "verify. And test 5 and 20."
--
-- The ranges step 6 finds no node of their carrier within building_max_km()
-- for are banded by how many ranges of the same carriers ip-api puts at their
-- point, to 4 decimals, as step 6 reports. For the points of each band, three
-- tests that do not depend on our nodes:
--   other_carriers  the point also holds ranges of other carriers. A city
--                   default serves every carrier's ranges in the city; a
--                   carrier's own site serves that carrier only.
--   one_city        every range at the point has the same ip-api city name.
--   geonames_km     the distance to the GeoNames point of the place of that
--                   name in that state (geonames_us_cities500.sql, places of
--                   500 people or more). A city default sits at or near it.
--                   no_place counts points whose city GeoNames does not list.
-- The same table for the placed ranges is a control: their points are within
-- building_max_km() of a node of their carrier.
-- Then the three thresholds 5, 10 and 20: the ranges each would report as
-- city only, and the ranges left as missing node sources.
--
-- READ ONLY: it writes temp tables and nothing else.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/city_point_verify.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    IF coalesce(obj_description(to_regclass('ip_node_range_tbl'), 'pg_class'), '') NOT LIKE '%Built by step6_ip_node.sql.%' THEN
        RAISE EXCEPTION 'ip_node_range_tbl is missing or was not built by step6_ip_node.sql. Run rerun_from_operator.sh first.';
    END IF;
    SELECT string_agg(v.c, ', ') INTO bad
    FROM (VALUES ('network'), ('city'), ('state_code')) AS v(c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns
                      WHERE table_schema = 'public' AND table_name = 'ip2city_dbiplite_probe_tbl' AND column_name = v.c);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'ip2city_dbiplite_probe_tbl has no column %. Nothing was measured.', bad;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

\ir geonames_us_cities500.sql

CREATE TEMP TABLE cv_name_tmp AS
SELECT DISTINCT state_code, k AS name_key, lat, lon FROM (
    SELECT state_code, lower(name) AS k, lat, lon FROM geonames_us_tmp
    UNION ALL SELECT state_code, lower(asciiname), lat, lon FROM geonames_us_tmp
    UNION ALL SELECT state_code, regexp_replace(lower(name), ' city$', ''), lat, lon FROM geonames_us_tmp) u;
CREATE INDEX ON cv_name_tmp (state_code, name_key);
ANALYZE cv_name_tmp;

CREATE TEMP TABLE cv_range_tmp AS
SELECT r.network, r.carriers, r.outcome, r.lat, r.lon,
       round(r.lat::numeric, 4) AS la, round(r.lon::numeric, 4) AS lo,
       lower(btrim(p.city)) AS city, upper(btrim(p.state_code)) AS state_code
FROM ip_node_range_tbl r
JOIN ip2city_dbiplite_probe_tbl p ON p.network = r.network;
ANALYZE cv_range_tmp;

CREATE TEMP TABLE cv_point_tmp AS
SELECT la, lo, min(lat) AS lat, min(lon) AS lon, count(DISTINCT carriers) AS carrier_sets,
       count(DISTINCT city) AS cities, min(city) AS city, min(state_code) AS state_code
FROM cv_range_tmp GROUP BY la, lo;
ALTER TABLE cv_point_tmp ADD PRIMARY KEY (la, lo);

CREATE TEMP TABLE cv_gn_tmp AS
SELECT p.la, p.lo,
       min(6371 * sqrt(pow(radians(g.lat - p.lat), 2) +
           pow(radians(((g.lon - p.lon + 540) - floor((g.lon - p.lon + 540) / 360) * 360) - 180)
               * cos(radians((g.lat + p.lat) / 2)), 2))) AS km
FROM cv_point_tmp p
JOIN cv_name_tmp g ON g.state_code = p.state_code AND g.name_key = p.city
WHERE p.cities = 1
GROUP BY p.la, p.lo;
ALTER TABLE cv_gn_tmp ADD PRIMARY KEY (la, lo);

CREATE TEMP TABLE cv_group_tmp AS
SELECT carriers, la, lo, count(*) AS n FROM cv_range_tmp GROUP BY 1, 2, 3;

CREATE TEMP TABLE cv_banded_tmp AS
SELECT r.outcome, r.la, r.lo, g.n,
       CASE WHEN g.n = 1 THEN 'a. alone' WHEN g.n < 5 THEN 'b. 2 to 4' WHEN g.n < 10 THEN 'c. 5 to 9'
            WHEN g.n < 20 THEN 'd. 10 to 19' WHEN g.n < 100 THEN 'e. 20 to 99' ELSE 'f. 100 or more' END AS band
FROM cv_range_tmp r
JOIN cv_group_tmp g ON g.carriers = r.carriers AND g.la = r.la AND g.lo = r.lo
WHERE r.outcome IN ('no node of the carrier within building_max_km()', 'placed');
ANALYZE cv_banded_tmp;

\echo
\echo ===========================================================
\echo 1. RANGES WITH NO NODE OF THEIR CARRIER WITHIN building_max_km(), by
\echo how many ranges of the same carriers share their point. Percentages
\echo are of the points in the band.
\echo ===========================================================
\echo
SELECT b.band, count(*) AS ranges, count(DISTINCT (b.la, b.lo)) AS points,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE p.carrier_sets > 1) / count(DISTINCT (b.la, b.lo)), 1) AS pct_other_carriers,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE p.cities = 1) / count(DISTINCT (b.la, b.lo)), 1) AS pct_one_city,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE x.km <= 1) / count(DISTINCT (b.la, b.lo)), 1) AS pct_geonames_1_km,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE x.km <= 2) / count(DISTINCT (b.la, b.lo)), 1) AS pct_geonames_2_km,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE x.km IS NULL) / count(DISTINCT (b.la, b.lo)), 1) AS pct_no_place,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY x.km))::numeric, 2) AS median_km_by_range
FROM cv_banded_tmp b
JOIN cv_point_tmp p ON p.la = b.la AND p.lo = b.lo
LEFT JOIN cv_gn_tmp x ON x.la = b.la AND x.lo = b.lo
WHERE b.outcome = 'no node of the carrier within building_max_km()'
GROUP BY 1 ORDER BY 1;

\echo
\echo The control: the placed ranges, banded the same way.
\echo
SELECT b.band, count(*) AS ranges, count(DISTINCT (b.la, b.lo)) AS points,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE p.carrier_sets > 1) / count(DISTINCT (b.la, b.lo)), 1) AS pct_other_carriers,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE p.cities = 1) / count(DISTINCT (b.la, b.lo)), 1) AS pct_one_city,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE x.km <= 1) / count(DISTINCT (b.la, b.lo)), 1) AS pct_geonames_1_km,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE x.km <= 2) / count(DISTINCT (b.la, b.lo)), 1) AS pct_geonames_2_km,
       round(100.0 * count(DISTINCT (b.la, b.lo)) FILTER (WHERE x.km IS NULL) / count(DISTINCT (b.la, b.lo)), 1) AS pct_no_place,
       round((percentile_cont(0.5) WITHIN GROUP (ORDER BY x.km))::numeric, 2) AS median_km_by_range
FROM cv_banded_tmp b
JOIN cv_point_tmp p ON p.la = b.la AND p.lo = b.lo
LEFT JOIN cv_gn_tmp x ON x.la = b.la AND x.lo = b.lo
WHERE b.outcome = 'placed'
GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo 2. THE THRESHOLDS. city_only: ranges at a point holding at least that
\echo many ranges of the same carriers; missing_node_sources: the rest.
\echo ===========================================================
\echo
SELECT t.threshold,
       count(*) FILTER (WHERE b.n >= t.threshold) AS city_only,
       count(*) FILTER (WHERE b.n < t.threshold) AS missing_node_sources
FROM cv_banded_tmp b
CROSS JOIN (VALUES (5), (10), (20)) AS t(threshold)
WHERE b.outcome = 'no node of the carrier within building_max_km()'
GROUP BY 1 ORDER BY 1;

\echo
\echo ===========================================================
\echo 3. THE 15 POINTS holding the most ranges with no node within the limit.
\echo ===========================================================
\echo
SELECT b.la AS lat, b.lo AS lon, count(*) AS ranges, p.carrier_sets AS carriers_at_point,
       coalesce(p.city, '') AS ip_api_city, coalesce(p.state_code, '') AS state, p.cities,
       round(x.km::numeric, 2) AS geonames_km
FROM cv_banded_tmp b
JOIN cv_point_tmp p ON p.la = b.la AND p.lo = b.lo
LEFT JOIN cv_gn_tmp x ON x.la = b.la AND x.lo = b.lo
WHERE b.outcome = 'no node of the carrier within building_max_km()'
GROUP BY b.la, b.lo, p.carrier_sets, p.city, p.state_code, p.cities, x.km
ORDER BY 3 DESC, 1, 2 LIMIT 15;

\echo
\echo CITY POINT VERIFY DONE

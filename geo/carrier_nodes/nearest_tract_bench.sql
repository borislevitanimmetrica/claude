-- ---------------------------------------------------------------------------
-- BENCHMARK AND EQUIVALENCE TEST FOR THE NEAREST TRACT LOOKUP.
--
-- WHY. Statement 3 of step5_coverage_choice.sql costs 0.768 ms per sample,
-- measured, and the uncapped walk needs 10,858,428 samples, so a run is about
-- 139 minutes. The entire cost is one nearest centroid lookup per sample,
-- which scans a box of plus or minus 0.25 degrees of latitude by 0.35 of
-- longitude around the sample point. In a city that box holds a great many
-- tract centroids and all of them are examined to find the closest.
--
-- THE OPTIMISATION, which is exact and not an approximation. Search a SMALL
-- box first. Accept its winner only if the winner is closer than the box half
-- width, because every tract outside the box is necessarily farther than that
-- half width, so no tract outside can beat it. Fall back to the wide box only
-- when the tight box fails that test. The answer is identical by
-- construction; only the work differs.
--
--   tight box: lat plus or minus 0.03, lon plus or minus 0.04
--   accept if squared degree distance <= 0.03 squared, which is 0.0009
--
-- Anything outside that box has either a latitude difference above 0.03 or a
-- longitude difference above 0.04, so its distance exceeds 0.03. A winner
-- inside at distance 0.03 or less therefore cannot be beaten from outside.
--
-- WHAT THIS FILE PROVES, OR FAILS TO. It builds a synthetic tract set and a
-- synthetic set of sample points, runs both lookups over the same points, and
--   1. asserts the two return the SAME tract for every single point, and
--   2. times both so the speedup is measured rather than claimed.
--
-- The synthetic tracts are CLUSTERED, because real tracts are drawn to hold
-- roughly equal population and so crowd into cities. A uniform scatter would
-- make the tight box look better than it is, since the whole point is the
-- dense case. Cluster sizes vary so the set contains both city and country.
--
-- IT IS SYNTHETIC, so the timing is indicative of shape, not a prediction of
-- Boris's run. The equivalence assertion is not indicative; it is exact.
--
-- Refuses to run outside a throwaway database named osm_dedupe_test.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $guard$
BEGIN
    IF current_database() <> 'osm_dedupe_test' THEN
        RAISE EXCEPTION
          'REFUSING TO RUN. This benchmark truncates census_tract_tbl and may only run in a throwaway database named osm_dedupe_test. Current database is %. Nothing was changed.',
          current_database();
    END IF;
END
$guard$;

\echo
\echo ===========================================================
\echo STATEMENT 1 of 4. Build a clustered synthetic tract set.
\echo ===========================================================
\echo
TRUNCATE census_tract_tbl CASCADE;

-- MY FIRST GENERATOR WAS USELESS AND THE BENCHMARK SAID SO. It spread 85,396
-- tracts over 600 clusters, which put an average of 30 tract centroids in the
-- wide box and a worst case of 34. Scanning 30 rows is already cheap, so
-- there was nothing for the tight box to save and the measured gain was 9 per
-- cent. That is not evidence the optimisation is weak; it is evidence the
-- benchmark could not see it, which is the same rule as a fixture that cannot
-- produce the failure.
--
-- Real tracts hold roughly equal population, so a metropolitan area packs
-- thousands of centroids into half a degree while a rural county holds a
-- handful. 150 clusters with most tracts inside a tight radius reproduces
-- that. The crowding is REPORTED below rather than assumed, so the benchmark
-- states its own realism and can be judged.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
SELECT lpad(g::text, 11, '0'),
       lpad((g % 3000)::text, 5, '0'),
       'XX',
       0.3 + 40 * random(),
       c.clat + (random() - 0.5) * c.spread,
       c.clon + (random() - 0.5) * c.spread * 1.3
FROM generate_series(1, 85396) g
CROSS JOIN LATERAL (
    SELECT 25.0 + 24.0 * ((g::bigint * 7919 % 150) / 150.0)     AS clat,
           -124.0 + 56.0 * ((g::bigint * 104729 % 150) / 150.0) AS clon,
           CASE WHEN (g % 10) < 8 THEN 0.15 ELSE 3.00 END  AS spread
) c;

CREATE INDEX IF NOT EXISTS census_tract_latlon_ix
    ON census_tract_tbl (lat, lon);
ANALYZE census_tract_tbl;

SELECT count(*) AS tracts,
       round(min(lat)::numeric, 2) AS min_lat,
       round(max(lat)::numeric, 2) AS max_lat
FROM census_tract_tbl;

\echo
\echo How crowded the wide box is, which is what the current lookup scans for
\echo every single sample, against the tight box the new one tries first.
\echo
-- TWO KINDS OF SAMPLE POINT, because the equivalence proof is only worth
-- anything for cases that actually occur. The first version drew every point
-- near a tract centroid, so the tight box always found a provable winner,
-- tight_found_nothing was 0, and the WIDE FALLBACK WAS NEVER EXERCISED AT
-- ALL. The two lookups were declared identical on the strength of 20,000
-- points that all took the same branch.
--
-- 16,000 points sit near a centroid, which is the common case along a path
-- through served territory. 4,000 sit in the empty ground between clusters,
-- where the tight box is empty and the wide arm has to answer. Both branches
-- are now compared.
DROP TABLE IF EXISTS bench_point_tbl;
CREATE TABLE bench_point_tbl AS
SELECT g AS pt,
       t.lat + (random() - 0.5) * 0.2 AS p_lat,
       t.lon + (random() - 0.5) * 0.2 AS p_lon
FROM generate_series(1, 16000) g
CROSS JOIN LATERAL (
    SELECT lat, lon FROM census_tract_tbl
    OFFSET floor(random() * 85396) LIMIT 1) t
UNION ALL
SELECT 100000 + g AS pt,
       25.0 + random() * 24.0   AS p_lat,
       -124.0 + random() * 56.0 AS p_lon
FROM generate_series(1, 4000) g;
ANALYZE bench_point_tbl;

\echo
\echo How many sample points fall outside any tight box, so the wide
\echo fallback must answer them. If this is 0 the benchmark is only testing
\echo one of the two branches, which is how the first version of this file
\echo proved nothing.
\echo
SELECT count(*) AS points,
       count(*) FILTER (WHERE NOT EXISTS (
           SELECT 1 FROM census_tract_tbl ct
           WHERE ct.lat BETWEEN b.p_lat - 0.03 AND b.p_lat + 0.03
             AND ct.lon BETWEEN b.p_lon - 0.04 AND b.p_lon + 0.04))
         AS tight_box_empty
FROM bench_point_tbl b;

SELECT round(avg(wide)::numeric, 1)  AS avg_in_wide_box,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY wide)::numeric, 0)
         AS median_in_wide_box,
       round(percentile_cont(0.9) WITHIN GROUP (ORDER BY wide)::numeric, 0)
         AS p90_in_wide_box,
       max(wide) AS worst_wide,
       round(avg(tight)::numeric, 1) AS avg_in_tight_box
FROM (
    SELECT (SELECT count(*) FROM census_tract_tbl ct
            WHERE ct.lat BETWEEN b.p_lat - 0.25 AND b.p_lat + 0.25
              AND ct.lon BETWEEN b.p_lon - 0.35 AND b.p_lon + 0.35) AS wide,
           (SELECT count(*) FROM census_tract_tbl ct
            WHERE ct.lat BETWEEN b.p_lat - 0.03 AND b.p_lat + 0.03
              AND ct.lon BETWEEN b.p_lon - 0.04 AND b.p_lon + 0.04) AS tight
    FROM bench_point_tbl b LIMIT 2000) q;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. The CURRENT lookup, wide box only. Timed.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS bench_wide_tbl;
CREATE TABLE bench_wide_tbl AS
SELECT b.pt, nt.tract_geoid
FROM bench_point_tbl b
LEFT JOIN LATERAL (
    SELECT ct.tract_geoid
    FROM census_tract_tbl ct
    WHERE ct.lat BETWEEN b.p_lat - 0.25 AND b.p_lat + 0.25
      AND ct.lon BETWEEN b.p_lon - 0.35 AND b.p_lon + 0.35
    ORDER BY (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
           + (ct.lon - b.p_lon) * (ct.lon - b.p_lon)
    LIMIT 1) nt ON true;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. The TIGHT THEN WIDE lookup. Timed.
\echo
\echo The gate on the wide arm is a reference to the tight arm only, with no
\echo column from census_tract_tbl in it, which lets PostgreSQL treat it as a
\echo one time filter and skip the wide scan entirely when the tight arm
\echo already has a provable winner. Whether it really does that is checked by
\echo the EXPLAIN in statement 4 rather than assumed.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS bench_tight_tbl;
CREATE TABLE bench_tight_tbl AS
SELECT b.pt, coalesce(t.tract_geoid, w.tract_geoid) AS tract_geoid
FROM bench_point_tbl b
LEFT JOIN LATERAL (
    SELECT ct.tract_geoid,
           (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
         + (ct.lon - b.p_lon) * (ct.lon - b.p_lon) AS d2
    FROM census_tract_tbl ct
    WHERE ct.lat BETWEEN b.p_lat - 0.03 AND b.p_lat + 0.03
      AND ct.lon BETWEEN b.p_lon - 0.04 AND b.p_lon + 0.04
    ORDER BY 2
    LIMIT 1) t ON t.d2 <= 0.0009
LEFT JOIN LATERAL (
    SELECT ct.tract_geoid
    FROM census_tract_tbl ct
    WHERE t.tract_geoid IS NULL
      AND ct.lat BETWEEN b.p_lat - 0.25 AND b.p_lat + 0.25
      AND ct.lon BETWEEN b.p_lon - 0.35 AND b.p_lon + 0.35
    ORDER BY (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
           + (ct.lon - b.p_lon) * (ct.lon - b.p_lon)
    LIMIT 1) w ON true;


\echo
\echo ===========================================================
\echo STATEMENT 3b. TIGHT THEN LAZY WIDE. Timed.
\echo
\echo The plan for statement 3 showed the wide arm still running 20,000 times
\echo and returning nothing each time, because a LEFT JOIN LATERAL gated on
\echo an outer column is evaluated and then filtered, not skipped. That wasted
\echo most of the remaining time.
\echo
\echo A correlated scalar subquery inside a CASE is evaluated only when the
\echo CASE reaches it, so the wide search genuinely does not run when the
\echo tight box already has a provable winner.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS bench_lazy_tbl;
CREATE TABLE bench_lazy_tbl AS
SELECT b.pt,
       CASE WHEN t.tract_geoid IS NOT NULL THEN t.tract_geoid
            ELSE (SELECT ct.tract_geoid
                  FROM census_tract_tbl ct
                  WHERE ct.lat BETWEEN b.p_lat - 0.25 AND b.p_lat + 0.25
                    AND ct.lon BETWEEN b.p_lon - 0.35 AND b.p_lon + 0.35
                  ORDER BY (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
                         + (ct.lon - b.p_lon) * (ct.lon - b.p_lon)
                  LIMIT 1)
       END AS tract_geoid
FROM bench_point_tbl b
LEFT JOIN LATERAL (
    SELECT ct.tract_geoid,
           (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
         + (ct.lon - b.p_lon) * (ct.lon - b.p_lon) AS d2
    FROM census_tract_tbl ct
    WHERE ct.lat BETWEEN b.p_lat - 0.03 AND b.p_lat + 0.03
      AND ct.lon BETWEEN b.p_lon - 0.04 AND b.p_lon + 0.04
    ORDER BY 2
    LIMIT 1) t ON t.d2 <= 0.0009;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. EQUIVALENCE, which is the part that must be exact.
\echo ===========================================================
\echo
SELECT (SELECT count(*) FROM bench_wide_tbl)  AS wide_rows,
       (SELECT count(*) FROM bench_wide_tbl a
        JOIN bench_tight_tbl b USING (pt)
        WHERE a.tract_geoid IS DISTINCT FROM b.tract_geoid)
         AS tight_disagreements,
       (SELECT count(*) FROM bench_wide_tbl a
        JOIN bench_lazy_tbl b USING (pt)
        WHERE a.tract_geoid IS DISTINCT FROM b.tract_geoid)
         AS lazy_disagreements,
       (SELECT count(*) FROM bench_tight_tbl WHERE tract_geoid IS NULL)
         AS tight_found_nothing;

DO $equiv$
DECLARE n integer;
BEGIN
    SELECT count(*) INTO n
    FROM bench_wide_tbl a JOIN bench_tight_tbl b USING (pt)
    WHERE a.tract_geoid IS DISTINCT FROM b.tract_geoid;
    IF n > 0 THEN
        RAISE EXCEPTION
          'tight then wide disagreed with the wide lookup on % of % points. It is supposed to be EXACT, so it must not be adopted.',
          n, (SELECT count(*) FROM bench_point_tbl);
    END IF;

    SELECT count(*) INTO n
    FROM bench_wide_tbl a JOIN bench_lazy_tbl b USING (pt)
    WHERE a.tract_geoid IS DISTINCT FROM b.tract_geoid;
    IF n > 0 THEN
        RAISE EXCEPTION
          'tight then LAZY wide disagreed with the wide lookup on % of % points. It must not be adopted.',
          n, (SELECT count(*) FROM bench_point_tbl);
    END IF;

    RAISE NOTICE 'all three lookups agree on every one of % points',
                 (SELECT count(*) FROM bench_point_tbl);
END
$equiv$;

\echo
\echo And the plan, to confirm the wide arm is really skipped rather than run
\echo and discarded. A One-Time Filter on the wide arm is the thing to look
\echo for; loops far below the row count is the same news.
\echo
EXPLAIN (ANALYZE, BUFFERS, COSTS OFF)
SELECT b.pt, coalesce(t.tract_geoid, w.tract_geoid) AS tract_geoid
FROM bench_point_tbl b
LEFT JOIN LATERAL (
    SELECT ct.tract_geoid,
           (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
         + (ct.lon - b.p_lon) * (ct.lon - b.p_lon) AS d2
    FROM census_tract_tbl ct
    WHERE ct.lat BETWEEN b.p_lat - 0.03 AND b.p_lat + 0.03
      AND ct.lon BETWEEN b.p_lon - 0.04 AND b.p_lon + 0.04
    ORDER BY 2
    LIMIT 1) t ON t.d2 <= 0.0009
LEFT JOIN LATERAL (
    SELECT ct.tract_geoid
    FROM census_tract_tbl ct
    WHERE t.tract_geoid IS NULL
      AND ct.lat BETWEEN b.p_lat - 0.25 AND b.p_lat + 0.25
      AND ct.lon BETWEEN b.p_lon - 0.35 AND b.p_lon + 0.35
    ORDER BY (ct.lat - b.p_lat) * (ct.lat - b.p_lat)
           + (ct.lon - b.p_lon) * (ct.lon - b.p_lon)
    LIMIT 1) w ON true;

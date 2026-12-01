\timing on
\pset pager off
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('carrier_tract_tbl'), ('census_tract_tbl'),
                 ('provider_tech_site_tbl'), ('carrier_brand_scope_tbl'),
                 ('step4_carrier_tract_site_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was built.', missing;
    END IF;
    SELECT string_agg(t || '.' || c, ', ') INTO missing
    FROM (VALUES ('provider_tech_site_tbl','provider_id'),
                 ('provider_tech_site_tbl','technology'),
                 ('provider_tech_site_tbl','site_key'),
                 ('provider_tech_site_tbl','brand_name'),
                 ('provider_tech_site_tbl','city'),
                 ('provider_tech_site_tbl','lat'),
                 ('provider_tech_site_tbl','lon'),
                 ('provider_tech_site_tbl','nodes_aggregated'),
                 ('carrier_tract_tbl','provider_id'),
                 ('carrier_tract_tbl','technology'),
                 ('carrier_tract_tbl','tract_geoid'),
                 ('census_tract_tbl','tract_geoid'),
                 ('census_tract_tbl','lat'),
                 ('census_tract_tbl','lon'),
                 ('census_tract_tbl','state_usps')) AS v(t,c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns
                      WHERE table_schema = 'public'
                        AND table_name = v.t AND column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

\echo
\echo STATEMENT 1 of 6. Preserve the domain-keyed result so the comparison
\echo survives. EXPECT UNDER FIVE SECONDS.
\echo
DROP TABLE IF EXISTS step4_domain_keyed_tbl;
CREATE TABLE step4_domain_keyed_tbl AS
SELECT * FROM step4_carrier_tract_site_tbl;

SELECT count(*) AS rows_preserved,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced
FROM step4_domain_keyed_tbl;

\echo
\echo STATEMENT 2 of 6. Rebuild step 4 against provider_tech_site_tbl, joined
\echo on provider_id AND TECHNOLOGY. EXPECT ONE TO THREE MINUTES. There is no
\echo progress output inside a single statement, so the completion signal is
\echo the row count printed immediately after it.
\echo
\echo The 100 mile bound, the latitude prefilter and the antimeridian safe
\echo longitude wrap are carried over unchanged from your step4_bounded.sql.
\echo A brand your scope rulings exclude cannot supply a site.
\echo
DROP TABLE IF EXISTS step4_tech_tbl;
CREATE TABLE step4_tech_tbl AS
SELECT ct.provider_id, ct.technology, ct.tract_geoid, t.state_usps,
       n.site_key, n.brand_name, n.city AS site_city,
       n.nodes_aggregated AS site_nodes,
       n.km AS nearest_km,
       n2.site_key AS second_site_key, n2.km AS second_km
FROM carrier_tract_tbl ct
JOIN census_tract_tbl t ON t.tract_geoid = ct.tract_geoid
LEFT JOIN LATERAL (
    SELECT q.site_key, q.brand_name, q.city, q.nodes_aggregated, q.km
    FROM (SELECT s.site_key, s.brand_name, s.city, s.nodes_aggregated,
                 6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
                   pow(radians(((s.lon - t.lon + 540) -
                     floor((s.lon - t.lon + 540) / 360) * 360) - 180)
                   * cos(radians(t.lat)), 2)) AS km
          FROM provider_tech_site_tbl s
          WHERE s.provider_id = ct.provider_id
            AND s.technology  = ct.technology
            AND s.lat BETWEEN t.lat - 1.4474 AND t.lat + 1.4474
            AND NOT EXISTS (SELECT 1 FROM carrier_brand_scope_tbl k
                            WHERE k.brand_name = s.brand_name
                              AND k.in_scope IS FALSE)) q
    WHERE q.km <= 160.9344
    ORDER BY q.km LIMIT 1) n ON true
LEFT JOIN LATERAL (
    SELECT q.site_key, q.km
    FROM (SELECT s.site_key,
                 6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
                   pow(radians(((s.lon - t.lon + 540) -
                     floor((s.lon - t.lon + 540) / 360) * 360) - 180)
                   * cos(radians(t.lat)), 2)) AS km
          FROM provider_tech_site_tbl s
          WHERE s.provider_id = ct.provider_id
            AND s.technology  = ct.technology
            AND s.site_key <> n.site_key
            AND s.lat BETWEEN t.lat - 1.4474 AND t.lat + 1.4474
            AND NOT EXISTS (SELECT 1 FROM carrier_brand_scope_tbl k
                            WHERE k.brand_name = s.brand_name
                              AND k.in_scope IS FALSE)) q
    WHERE q.km <= 160.9344
    ORDER BY q.km LIMIT 1) n2 ON true
WHERE t.lat IS NOT NULL AND t.lon IS NOT NULL;

SELECT count(*) AS pairs_built FROM step4_tech_tbl;

CREATE INDEX step4_tech_provider_tech_ix ON step4_tech_tbl (provider_id, technology);
CREATE INDEX step4_tech_tract_ix ON step4_tech_tbl (tract_geoid);
ANALYZE step4_tech_tbl;

COMMENT ON TABLE step4_tech_tbl IS
'Step 4 keyed on (provider_id, technology), per boris: the headend or CO for that carrier AND that technology. The previous step4_bounded.sql joined provider_site_tbl on provider_id alone, so it ignored technology entirely and never saw provider_tech_site_tbl. Bound is 100 miles. A pair with no site of its own carrier and technology inside the bound carries NULL and is counted as unplaced, because a nearest-neighbour search cannot answer none.';

\echo
\echo STATEMENT 3 of 6. The distance distribution, against the 98.5 percent
\echo ceiling. EXPECT UNDER THIRTY SECONDS.
\echo
SELECT CASE WHEN nearest_km IS NULL THEN 'z. no site within 100 miles'
            WHEN nearest_km <= 2  THEN 'a. within 2 km'
            WHEN nearest_km <= 10 THEN 'b. 2 to 10 km'
            WHEN nearest_km <= 25 THEN 'c. 10 to 25 km'
            WHEN nearest_km <= 50 THEN 'd. 25 to 50 km'
            ELSE                      'e. 50 to 161 km' END AS band,
       count(*) AS pairs,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct
FROM step4_tech_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo The headline, old against new.
\echo
SELECT 'domain keyed, provider only' AS build,
       count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       count(*) FILTER (WHERE nearest_km > 50) AS over_50km,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_domain_keyed_tbl
UNION ALL
SELECT 'per carrier and technology',
       count(*),
       count(*) FILTER (WHERE nearest_km IS NULL),
       count(*) FILTER (WHERE nearest_km > 50),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
FROM step4_tech_tbl;

\echo
\echo STATEMENT 4 of 6. Step 5 readiness, the twice-the-distance test.
\echo EXPECT UNDER THIRTY SECONDS.
\echo
SELECT CASE WHEN nearest_km IS NULL THEN 'z. not placed'
            WHEN second_km IS NULL THEN 'a. only one site in range, nearest wins'
            WHEN second_km / nullif(nearest_km, 0) < 2.0
                 THEN 'b. second is under twice, coverage test decides'
            ELSE 'c. second is over twice, nearest wins' END AS state,
       count(*) AS pairs
FROM step4_tech_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo STATEMENT 5 of 6. The carriers still unplaced, worst first, so the
\echo remaining gap has names on it. EXPECT UNDER THIRTY SECONDS.
\echo
SELECT s.provider_id, s.technology,
       count(*) AS pairs,
       count(*) FILTER (WHERE s.nearest_km IS NULL) AS unplaced,
       round(100.0 * count(*) FILTER (WHERE s.nearest_km IS NULL)
             / nullif(count(*), 0), 1) AS pct_unplaced,
       (SELECT count(*) FROM provider_tech_site_tbl p
        WHERE p.provider_id = s.provider_id
          AND p.technology = s.technology) AS sites_it_has
FROM step4_tech_tbl s
GROUP BY s.provider_id, s.technology
HAVING count(*) FILTER (WHERE s.nearest_km IS NULL) > 0
ORDER BY unplaced DESC
LIMIT 30;

\echo
\echo STATEMENT 6 of 6. The columns of the DMA crosswalk tables, so your
\echo rule that a major carrier has multiple sites per DMA can be tested
\echo next without my guessing a column name. EXPECT UNDER ONE SECOND.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo
SELECT c.relname AS table_name, c.reltuples::bigint AS est_rows,
       string_agg(a.attname, ', ' ORDER BY a.attnum) AS columns
FROM pg_class c
JOIN pg_namespace ns ON ns.oid = c.relnamespace AND ns.nspname = 'public'
JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0
                   AND NOT a.attisdropped
WHERE c.relkind = 'r'
  AND c.relname IN ('tract2zip_tbl', 'dma2zip_tbl', 'zip_urban_tbl',
                    'census_tract_tbl')
GROUP BY c.relname, c.reltuples
ORDER BY c.relname;

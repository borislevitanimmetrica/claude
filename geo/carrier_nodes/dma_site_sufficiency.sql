\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- BORIS'S ACCEPTANCE CRITERION, 2026-11-27:
--   "All major carriers have sites in the DMAs they serve, usually multiple
--    sites in each DMA, except for wireless (one per DMA) which is out of
--    scope."
--
-- This is a statement about the real world, so it is a test of our INVENTORY
-- rather than of our arithmetic. Where a carrier serves tracts in a DMA and
-- our data reaches no site there, the fault is upstream in the ASN to brand
-- map or in node geolocation, not in the distance query.
--
-- HOW A SITE IS ATTRIBUTED TO A DMA, AND WHY NOT BY ITS OWN COORDINATES.
-- provider_tech_site_tbl carries lat, lon, city and region but no tract or
-- ZIP, so placing a site in a DMA would mean imputing a containing geography
-- from a point. Nearest-centroid is not a membership test, which is the
-- mistake that once put Alaska in Chennai. Instead this measures what we
-- actually care about: for each (provider, technology, DMA) the carrier
-- serves, HOW MANY DISTINCT SITES ITS TRACTS REACH. That needs only
-- tract to DMA, which is a real crosswalk, and it answers the question
-- directly. Zero sites reached means no usable site in that DMA.
--
-- THE ZIP JOIN IS NORMALISED ON BOTH SIDES. tract2zip_tbl.zip and
-- dma2zip_tbl.zip are independent loads and may differ in type or in leading
-- zero handling, so both are reduced to digits and padded to five. Statement
-- 1 prints the declared types so the normalisation is visible rather than
-- assumed.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step4_tech_tbl'), ('provider_tech_site_tbl'),
                 ('tract2zip_tbl'), ('dma2zip_tbl'),
                 ('bdc_carrier_tbl'), ('carrier_tract_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these tables are missing: %. Run step4_tech.sql first. Nothing was reported.',
          missing;
    END IF;

    SELECT string_agg(t || '.' || c, ', ') INTO missing
    FROM (VALUES ('tract2zip_tbl','tract_geoid'), ('tract2zip_tbl','zip'),
                 ('tract2zip_tbl','shared_land_m2'),
                 ('dma2zip_tbl','zip'), ('dma2zip_tbl','dma'),
                 ('dma2zip_tbl','dma_code'),
                 ('step4_tech_tbl','site_key'),
                 ('step4_tech_tbl','nearest_km'),
                 ('step4_tech_tbl','tract_geoid')) AS v(t,c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns
                      WHERE table_schema = 'public'
                        AND table_name = v.t AND column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was reported.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 7. The declared types of the two zip columns, so the
\echo normalised join below is visible rather than assumed. EXPECT UNDER ONE
\echo SECOND.
\echo ===========================================================
\echo
SELECT table_name, column_name, data_type, character_maximum_length
FROM information_schema.columns
WHERE table_schema = 'public'
  AND table_name IN ('tract2zip_tbl', 'dma2zip_tbl', 'zip_urban_tbl')
  AND column_name = 'zip'
ORDER BY table_name;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 7. One DMA per tract, taking the DMA of the ZIP that
\echo shares the most land with that tract. EXPECT UNDER THIRTY SECONDS.
\echo Read tracts_without_a_dma: those tracts cannot be tested at all.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS tract_dma_tbl;
CREATE TABLE tract_dma_tbl AS
SELECT DISTINCT ON (t.tract_geoid)
       t.tract_geoid, d.dma, d.dma_code, t.shared_land_m2
FROM tract2zip_tbl t
JOIN dma2zip_tbl d
  ON lpad(regexp_replace(d.zip::text, '[^0-9]', '', 'g'), 5, '0')
   = lpad(regexp_replace(t.zip::text, '[^0-9]', '', 'g'), 5, '0')
ORDER BY t.tract_geoid, t.shared_land_m2 DESC, d.dma;

CREATE INDEX tract_dma_tract_ix ON tract_dma_tbl (tract_geoid);
CREATE INDEX tract_dma_dma_ix ON tract_dma_tbl (dma);
ANALYZE tract_dma_tbl;

SELECT count(*) AS tracts_with_a_dma,
       count(DISTINCT dma) AS distinct_dmas,
       (SELECT count(DISTINCT tract_geoid) FROM step4_tech_tbl)
       - count(*) AS tracts_without_a_dma
FROM tract_dma_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 7. YOUR CRITERION, MEASURED. For each (provider,
\echo technology, DMA) the carrier serves, how many distinct sites its tracts
\echo reach. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS dma_site_reach_tbl;
CREATE TABLE dma_site_reach_tbl AS
SELECT s.provider_id, s.technology, m.dma, m.dma_code,
       count(*) AS tracts,
       count(*) FILTER (WHERE s.nearest_km IS NOT NULL) AS tracts_placed,
       count(*) FILTER (WHERE s.nearest_km IS NULL) AS tracts_unplaced,
       count(DISTINCT s.site_key) AS sites_reached,
       round(min(s.nearest_km)::numeric, 1) AS nearest_km_in_dma,
       round(avg(s.nearest_km)::numeric, 1) AS avg_km_in_dma
FROM step4_tech_tbl s
JOIN tract_dma_tbl m ON m.tract_geoid = s.tract_geoid
GROUP BY s.provider_id, s.technology, m.dma, m.dma_code;

CREATE INDEX dsr_provider_ix ON dma_site_reach_tbl (provider_id, technology);
ANALYZE dma_site_reach_tbl;

SELECT CASE WHEN sites_reached = 0 THEN 'a. NO site in this DMA, your rule broken'
            WHEN sites_reached = 1 THEN 'b. one site only, your rule says usually several'
            WHEN sites_reached <= 3 THEN 'c. two or three sites'
            ELSE 'd. four or more sites' END AS verdict,
       count(*) AS provider_tech_dma_combos,
       sum(tracts) AS tracts,
       sum(tracts_unplaced) AS tracts_unplaced
FROM dma_site_reach_tbl
GROUP BY 1 ORDER BY 1;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 7. The worst violations by tract count, with the carrier
\echo named. These are inventory failures, not distance failures. EXPECT
\echo UNDER TEN SECONDS.
\echo ===========================================================
\echo
SELECT r.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = r.provider_id) AS a_brand,
       r.technology, r.dma, r.tracts, r.tracts_unplaced, r.sites_reached,
       (SELECT count(*) FROM provider_tech_site_tbl p
        WHERE p.provider_id = r.provider_id
          AND p.technology = r.technology) AS sites_nationwide
FROM dma_site_reach_tbl r
WHERE r.sites_reached = 0
ORDER BY r.tracts DESC
LIMIT 30;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 7. The (provider, technology) combinations with NO site
\echo anywhere, named. EXPECT UNDER TEN SECONDS. Every one of these is an ASN
\echo to brand gap, because the carrier serves tracts and we know of no node
\echo for it at all.
\echo ===========================================================
\echo
SELECT c.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = c.provider_id) AS a_brand,
       c.technology,
       count(*) AS pairs,
       count(DISTINCT c.tract_geoid) AS tracts
FROM carrier_tract_tbl c
WHERE NOT EXISTS (SELECT 1 FROM provider_tech_site_tbl p
                  WHERE p.provider_id = c.provider_id
                    AND p.technology = c.technology)
GROUP BY c.provider_id, c.technology
ORDER BY pairs DESC
LIMIT 30;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 7. The large carriers that DO have sites but still miss
\echo DMAs, worst first. This separates a thin inventory from a wrong one.
\echo EXPECT UNDER TEN SECONDS.
\echo ===========================================================
\echo
SELECT r.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = r.provider_id) AS a_brand,
       r.technology,
       count(*) AS dmas_served,
       count(*) FILTER (WHERE r.sites_reached = 0) AS dmas_with_no_site,
       count(*) FILTER (WHERE r.sites_reached = 1) AS dmas_with_one_site,
       sum(r.tracts) AS tracts,
       sum(r.tracts_unplaced) AS tracts_unplaced
FROM dma_site_reach_tbl r
GROUP BY r.provider_id, r.technology
HAVING sum(r.tracts_unplaced) > 0
ORDER BY sum(r.tracts_unplaced) DESC
LIMIT 25;


\echo
\echo ===========================================================
\echo STATEMENT 7 of 7. Sanity: the DMAs where the biggest carriers reach
\echo only one site, which your rule says should usually be several. EXPECT
\echo UNDER TEN SECONDS.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
SELECT r.provider_id,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = r.provider_id) AS a_brand,
       r.technology, r.dma, r.tracts, r.sites_reached, r.nearest_km_in_dma
FROM dma_site_reach_tbl r
WHERE r.sites_reached = 1
  AND r.tracts >= 50
ORDER BY r.tracts DESC
LIMIT 30;

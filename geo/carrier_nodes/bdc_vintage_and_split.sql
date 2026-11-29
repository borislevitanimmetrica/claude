-- ---------------------------------------------------------------------------
-- WHEN WERE OUR BDC FILINGS MADE, AND WHAT FOLLOWS FOR THE EXTENSION?
--
-- boris: "The AT&T acquisition of CenturyLink's residential fiber network
-- closed in February this year. The ITDK data predate that. When were the
-- filings in our BDC data made?"
--
-- WHAT IS VERIFIED, from bdc_source_file_tbl: every file we loaded is named
-- bdc_<fips>_<technology>_fixed_broadband_J26_10nov2026.zip and all were
-- loaded on 2026-11-17.
--
-- WHAT IS DOCUMENTED IN OUR OWN FETCHER, geo/fcc_bdc/bdc_fetch.py, in the
-- docstring of latest_filing: the FCC field filing_subtype "reads like
-- 'June 30, 2026'". The FCC publishes BDC against as-of dates of 30 June and
-- 31 December.
--
-- WHAT IS THEREFORE INFERRED, and it is an inference, not a reading: J26 is
-- the as-of date of 30 June 2026 and 10nov2026 is the publication date. I
-- have NOT confirmed this against the FCC itself. One command does confirm
-- it, and it asks the FCC rather than me:
--     python3 /home/boris/geo/src/claude/geo/fcc_bdc/bdc_fetch.py filings
-- It prints each published vintage as filing_subtype, which is the as-of
-- date in words. Run it if the four months below matter to a decision.
--
-- IF THAT INFERENCE HOLDS, the answer to boris's question is that our BDC
-- filings are as of 30 June 2026, which is about four months AFTER the
-- February close, and published 10 November 2026. So BDC post-dates the
-- acquisition, while ITDK predates it. The two sources sit on opposite sides
-- of the transaction, which is why they disagree.
--
-- AND THAT SHARPENS THE EXTENSION INTO TWO CASES RATHER THAN ONE.
--
-- If the snapshot post-dates the close, then where Quantum Fiber already
-- appears under AT&T provider id the residential transfer IS represented,
-- and CenturyLink's remaining fibre in those states should be the business,
-- enterprise and wholesale plant boris said it retained. Appending that to
-- AT&T adds business territory to a residential footprint.
--
-- Where Quantum Fiber does NOT appear, nothing is filed under either AT&T
-- name, yet boris states AT&T sells retail fibre there. The only fibre filer
-- is CenturyLink, so the extension is the only way that territory can be
-- represented at all.
--
-- This file measures the split. It does NOT change the rule. The decision is
-- boris's, and the refinement available to him is one predicate: restrict the
-- extension to states where the receiving brand has no other filing presence.
--
-- READ ONLY.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_source_file_tbl'), ('bdc_carrier_tbl'),
                 ('provider_brand_tract_tech_tbl'), ('census_tract_tbl'),
                 ('carrier_tract_ext_tbl'), ('step4_osm_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was read.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 3. The vintage of every BDC file we hold. EXPECT UNDER
\echo FIVE SECONDS.
\echo
\echo The vintage token is whatever sits between fixed_broadband_ and .zip.
\echo If one vintage covers every file, our snapshot is internally
\echo consistent. More than one would mean we have mixed vintages, which
\echo would matter far more than the date itself.
\echo ===========================================================
\echo
SELECT regexp_replace(source_file,
         '^bdc_[0-9]+_.*_fixed_broadband_(.*)\.zip$', '\1') AS vintage_token,
       count(*)      AS files,
       sum(row_count) AS rows_loaded,
       min(loaded_at)::date AS first_loaded,
       max(loaded_at)::date AS last_loaded
FROM bdc_source_file_tbl
GROUP BY 1
ORDER BY files DESC;

\echo
\echo ===========================================================
\echo STATEMENT 2 of 3. The two cases the vintage splits the extension into.
\echo EXPECT UNDER A MINUTE.
\echo
\echo quantum_present says whether AT&T already files residential fibre in
\echo that state under the Quantum Fiber name. Where it is true, the transfer
\echo is already represented and the CenturyLink remainder should be business
\echo plant. Where it is false, the extension is the only representation of a
\echo network boris says AT&T now sells.
\echo ===========================================================
\echo
WITH qf_state AS (
    SELECT DISTINCT t.state_usps
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'quantumfiber'
), att_state AS (
    SELECT DISTINCT t.state_usps
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'att'
)
SELECT t.state_usps,
       (t.state_usps IN (SELECT state_usps FROM qf_state))  AS quantum_present,
       (t.state_usps IN (SELECT state_usps FROM att_state)) AS att_brand_present,
       count(*) AS appended_tracts,
       count(*) FILTER (WHERE s.nearest_km IS NULL) AS unplaced,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY s.nearest_km)::numeric, 1)
         AS median_km
FROM carrier_tract_ext_tbl e
JOIN census_tract_tbl t ON t.tract_geoid = e.tract_geoid
LEFT JOIN step4_osm_tbl s
  ON s.provider_id = e.provider_id AND s.technology = e.technology
 AND s.tract_geoid = e.tract_geoid
WHERE e.footprint_source = 'extension'
GROUP BY t.state_usps, 2, 3
ORDER BY quantum_present, appended_tracts DESC;

\echo
\echo THE TOTALS, which is the number the decision rests on.
\echo
WITH qf_state AS (
    SELECT DISTINCT t.state_usps
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'quantumfiber'
)
-- THREE CASES, NOT TWO. My first version of this grouped only on whether
-- Quantum Fiber was present and labelled the remainder "no AT&T filing of any
-- kind". That label was WRONG: New Mexico and Wisconsin have no Quantum Fiber
-- but do file under the AT&T name, 48 and 773 fibre tracts, so they are a
-- third case and not part of the first. Only Montana, Wyoming, North Dakota
-- and South Dakota have neither, and those are exactly the four states boris
-- added when correcting his list.
WITH qf_state AS (
    SELECT DISTINCT t.state_usps
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'quantumfiber'
), att_state AS (
    SELECT DISTINCT t.state_usps
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'att'
)
SELECT CASE
         WHEN t.state_usps IN (SELECT state_usps FROM qf_state)
           THEN 'a. Quantum Fiber filed, residential transfer already represented'
         WHEN t.state_usps IN (SELECT state_usps FROM att_state)
           THEN 'b. no Quantum Fiber but AT&T files under its own name, ambiguous'
         ELSE 'c. neither AT&T nor Quantum Fiber files any fibre, extension is the only route'
       END AS case_of,
       count(*) AS appended_tracts,
       count(DISTINCT t.state_usps) AS states,
       string_agg(DISTINCT t.state_usps, ', ' ORDER BY t.state_usps) AS which
FROM carrier_tract_ext_tbl e
JOIN census_tract_tbl t ON t.tract_geoid = e.tract_geoid
WHERE e.footprint_source = 'extension'
GROUP BY 1
ORDER BY 1;

\echo
\echo ===========================================================
\echo STATEMENT 3 of 3. Why no node-side rule can help in that territory.
\echo EXPECT UNDER A MINUTE.
\echo
\echo boris says the ITDK data predate the February close, so ITDK cannot
\echo show AT&T in the acquired territory even in principle. This counts what
\echo the node layer actually offers there, to confirm that the OSM buildings
\echo are not merely the best source but the only one.
\echo ===========================================================
\echo
SELECT s.site_source, count(*) AS extension_pairs,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY s.nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl s
WHERE s.footprint_source = 'extension'
GROUP BY s.site_source
ORDER BY s.site_source NULLS LAST;

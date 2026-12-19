-- ===========================================================================
-- RETRACTED 2026-11-28, BY THE OUTPUT OF THIS VERY FILE. The theory set out
-- below is WRONG. It is kept rather than deleted because the refutation is
-- more useful than a clean file, and because the error was mine.
--
-- THE THEORY WAS: Quantum Fiber sits under AT&T provider id, therefore the
-- acquired residential fibre is already inside AT&T footprint, therefore the
-- extension appends CenturyLink RETAINED BUSINESS fibre and is a mistake.
--
-- WHAT REFUTES IT, all three from the run of this file:
--
-- 1. THE DECISIVE ONE. AT&T and Quantum Fiber together cover 32 states, not
--    36. In Montana, Wyoming, North Dakota and South Dakota BOTH file ZERO
--    fibre tracts, and only CenturyLink files any: 127, 59, 52 and 77. Those
--    are exactly the four states boris added when correcting his own list to
--    36. So in the four states where AT&T demonstrably sells fibre, the only
--    carrier filing it is CenturyLink. The acquired network is still under
--    the CenturyLink name in BDC, which is what boris said, and the
--    extension is the mechanism that makes those four states appear at all.
--    32 filed plus 4 reached only through the extension is 36, his number.
--
-- 2. MY URBAN PROXY POINTED THE OTHER WAY and I had it backwards. Median
--    land area is CenturyLink 10.25 square miles against Quantum Fiber 1.04.
--    Business and metro ring fibre lives in SMALL dense urban tracts, so on
--    my own stated proxy the small-tract carrier is the business-like one,
--    and that is Quantum Fiber, which is certainly residential. The proxy
--    measures population density, not land use, so it cannot separate
--    business from residential at all. What it does show is that
--    CenturyLink named fibre is RURAL and Quantum Fiber is urban, consistent
--    with one being ILEC territory and the other a greenfield city build.
--    Statement 3 was a badly conceived test and is marked as such below.
--
-- 3. THE 65.2 km MEDIAN IS NOT EVIDENCE OF ERROR. I offered it as a sign the
--    appended tracts were wrong. Given point 2, those tracts are rural, with
--    a median land area ten times the Quantum Fiber figure, so a long
--    distance to the nearest exchange is what rural territory looks like.
--
-- AND THE ARGUMENT I SHOULD HAVE TESTED THE THEORY AGAINST BEFORE RAISING
-- IT, which boris supplied: the Quantum Fiber and CenturyLink residential
-- acquisitions are DIFFERENT TRANSACTIONS and need not be handled alike as
-- to naming, and an immediate re-registration of CenturyLink assets to AT&T
-- in ARIN and the FCC would be both unexpected and technically demanding.
-- My theory silently required exactly that re-registration to have already
-- happened. I treated one brand appearing under one provider id as proof of
-- a general renaming, which it is not.
--
-- CONSEQUENCE: the footprint extension and the also-serves rule both STAND.
-- Nothing is reverted.
-- ===========================================================================

-- ---------------------------------------------------------------------------
-- QUANTUM FIBER IS ALREADY FILED UNDER AT&T, WHICH MAY MAKE THE FOOTPRINT
-- EXTENSION A MISTAKE.
--
-- WHAT THE RUN OF 2026-11-28 TURNED UP. Statement 4 of
-- centurylink_fibre_territory.sql was written to resolve a contradiction
-- between two of my own queries. It resolved it, and in doing so produced
-- something neither of us expected:
--
--   provider_id | brand_name    | fibre_tracts | copper_tracts
--         130077 | AT&T          |        31114 |         37813
--         130077 | Quantum Fiber |         5497 |             0
--         130228 | CenturyLink   |         2281 |         11357
--
-- Quantum Fiber is Lumen's residential fibre brand, and it is filed under
-- AT&T's provider id, with 5,497 fibre tracts and NO copper. The Utah puzzle
-- resolved the same way: the 511 fibre tracts I could not see were Quantum
-- Fiber, not AT&T.
--
-- WHY THIS MATTERS. The extension rests on boris's statement that "the
-- CenturyLink residential fiber business of course kept its naming, which
-- will change slowly if at all". On the evidence above it did NOT keep the
-- CenturyLink naming in the FCC filings. It kept the Quantum Fiber naming,
-- and it has already moved to AT&T's provider id. If that is right then the
-- acquired residential footprint is already inside AT&T's footprint, the gap
-- the extension was built to fill does not exist, and what the extension
-- actually appended is CenturyLink's RETAINED BUSINESS fibre, which boris
-- separately described as "business, enterprise, wholesale, backbones and
-- metro rings". That is the opposite of what a household targeting product
-- wants.
--
-- CIRCUMSTANTIAL SUPPORT, not proof. Of CenturyLink's 2,281 fibre tracts the
-- extension appended 2,151, meaning only about 130 were already AT&T's. If
-- Quantum Fiber's 5,497 tracts were the same places as CenturyLink's 2,281,
-- the overlap would have been large and almost nothing would have been
-- appended. The two footprints being nearly disjoint is what you would
-- expect if one is residential and the other is business districts and metro
-- rings.
--
-- The placement quality points the same way. The appended tracts came out at
-- a median 65.2 km with 1,079 of 2,151 beyond 50 km, against 13.5 km for the
-- native footprint. Business fibre in a city centre being matched to a
-- distant exchange looks exactly like that.
--
-- I AM NOT ACTING ON THIS. The extension is boris's ruling, it is live, and
-- the case against it is inference from three observations rather than a
-- measurement. This file measures it properly. READ ONLY.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_carrier_tbl'), ('provider_brand_tract_tech_tbl'),
                 ('census_tract_tbl'), ('carrier_tract_tbl'),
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
\echo STATEMENT 1 of 4. Does Quantum Fiber cover the eight states where the
\echo brand AT&T files no fibre. EXPECT UNDER A MINUTE.
\echo
\echo Those eight were MT, ND, NE, OR, SD, UT, WA and WY. If Quantum Fiber
\echo covers them, AT&T fibre reaches 36 states exactly as you said, the
\echo acquisition is fully in our snapshot, and the extension is filling a
\echo gap that is not there.
\echo ===========================================================
\echo
WITH fib AS (
    SELECT carrier_name_compact(b.brand_name) AS brand_key, t.state_usps,
           count(DISTINCT f.tract_geoid) AS fibre_tracts
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name)
          IN ('att', 'quantumfiber', 'centurylink')
    GROUP BY 1, 2
)
SELECT state_usps,
       coalesce(max(fibre_tracts) FILTER (WHERE brand_key = 'att'), 0)
         AS att_brand,
       coalesce(max(fibre_tracts) FILTER (WHERE brand_key = 'quantumfiber'), 0)
         AS quantum_fiber,
       coalesce(max(fibre_tracts) FILTER (WHERE brand_key = 'centurylink'), 0)
         AS centurylink
FROM fib
GROUP BY state_usps
ORDER BY quantum_fiber DESC, state_usps;

\echo
\echo The state counts, which is the number to compare with your 36.
\echo
SELECT count(DISTINCT t.state_usps) AS states_att_or_quantum
FROM provider_brand_tract_tech_tbl f
JOIN bdc_carrier_tbl b
  ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
WHERE f.technology = 50
  AND carrier_name_compact(b.brand_name) IN ('att', 'quantumfiber');

\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. Are Quantum Fiber and CenturyLink fibre in the same
\echo tracts or different ones. EXPECT UNDER A MINUTE.
\echo
\echo Nearly disjoint means CenturyLink retained business fibre in different
\echo places from the residential fibre that left, which is the account he gave
\echo and makes the extension an appending of business territory.
\echo ===========================================================
\echo
WITH qf AS (
    SELECT DISTINCT f.tract_geoid
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'quantumfiber'
), cl AS (
    SELECT DISTINCT f.tract_geoid
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) = 'centurylink'
)
SELECT (SELECT count(*) FROM qf) AS quantum_fiber_tracts,
       (SELECT count(*) FROM cl) AS centurylink_fibre_tracts,
       (SELECT count(*) FROM qf JOIN cl USING (tract_geoid)) AS in_both,
       round(100.0 * (SELECT count(*) FROM qf JOIN cl USING (tract_geoid))
             / nullif((SELECT count(*) FROM cl), 0), 1) AS pct_of_centurylink;

\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. How urban the two footprints are, as a second line of
\echo evidence on business against residential. EXPECT UNDER A MINUTE.
\echo
\echo THIS TEST WAS BADLY CONCEIVED AND ITS RESULT REFUTED MY OWN THEORY.
\echo I claimed small dense tracts indicate business and metro ring fibre.
\echo The result was CenturyLink 10.25 square miles against Quantum Fiber
\echo 1.04, so by my own proxy the business-like carrier is Quantum Fiber,
\echo which is plainly a residential brand. Tract area measures POPULATION
\echo DENSITY, not land use, and cannot separate business from residential.
\echo What it does show is that CenturyLink named fibre is RURAL and Quantum
\echo Fiber is urban, which fits ILEC territory against a city build.
\echo ===========================================================
\echo
WITH tagged AS (
    SELECT carrier_name_compact(b.brand_name) AS brand_key,
           f.tract_geoid, t.aland_sqmi
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE f.technology = 50
      AND carrier_name_compact(b.brand_name) IN ('quantumfiber', 'centurylink')
      AND t.aland_sqmi IS NOT NULL
)
SELECT brand_key,
       count(DISTINCT tract_geoid) AS tracts,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY aland_sqmi)::numeric, 2)
         AS median_land_sqmi
FROM tagged
GROUP BY brand_key
ORDER BY brand_key;

\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. What reverting the extension would cost. EXPECT
\echo UNDER A MINUTE.
\echo
\echo If the extension is wrong it should go, and this is the size of that.
\echo Reverting is two DELETEs from carrier_tract_extension_tbl followed by a
\echo re-run, because the ruling is data rather than code. Nothing is deleted
\echo by this file.
\echo ===========================================================
\echo
SELECT footprint_source,
       count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       count(*) FILTER (WHERE nearest_km > 50)    AS over_50km,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl
GROUP BY footprint_source
ORDER BY footprint_source;

\echo
\echo And how much of the NATIVE improvement came from the also-serves
\echo buildings rather than the appended tracts, since the two rulings are
\echo separable and only the footprint append is in question here.
\echo
SELECT tech_basis, count(*) AS sites
FROM provider_tech_site_osm_tbl
WHERE source = 'osm_exchange'
GROUP BY tech_basis
ORDER BY tech_basis;

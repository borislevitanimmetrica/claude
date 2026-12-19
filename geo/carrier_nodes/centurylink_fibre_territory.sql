-- ---------------------------------------------------------------------------
-- WHOSE TERRITORY ARE THE UNPLACED AT&T FIBRE TRACTS IN?
--
-- WHY THIS EXISTS, AND A CORRECTION TO WHAT I TOLD BORIS. I said the overlap
-- of the two fibre footprints would settle whether our BDC snapshot sits
-- after the Lumen to AT&T retail fibre sale. It does not, and I was wrong to
-- present it that way. The measured overlap is 90 tracts, 3.9% of
-- CenturyLink's fibre, and only 30 of the 2,824 unplaced AT&T fibre tracts
-- are tracts CenturyLink also files fibre in. That single number is
-- consistent with TWO opposite readings:
--
--   READING A, the sale is not in this snapshot. AT&T's fibre is its own
--   historic territory, CenturyLink's buildings are in a different part of
--   the country, and the 1,910 figure is an artefact of a 100 mile radius
--   reaching across a boundary. Acting on the ruling would attach AT&T
--   tracts to buildings in territory AT&T does not serve.
--
--   READING B, the sale IS in this snapshot. The acquired mass market fibre
--   has already moved wholly to AT&T's provider id and LEFT CenturyLink's,
--   so the two footprints SHOULD barely overlap, and what remains under the
--   CenturyLink name is the enterprise fibre Lumen kept. On this reading the
--   CenturyLink labelled buildings are exactly the right sites for AT&T in
--   the acquired territory, and the 1,910 is real.
--
-- Low overlap is predicted by both, so it discriminates nothing. The test
-- that does discriminate is GEOGRAPHIC: if AT&T files fibre in the states
-- where CenturyLink is the incumbent, the acquisition is in the data. If
-- AT&T's fibre stops at the edge of CenturyLink's incumbent territory, it is
-- not.
--
-- HOW INCUMBENCY IS DETERMINED WITHOUT ME NAMING STATES. The incumbent owns
-- the copper. So CenturyLink's technology 10 footprint by state IS its
-- incumbent territory, read from the data rather than from a list of states
-- I remember. No state is hardcoded anywhere in this file.
--
-- READ ONLY. Nothing is built or changed. The slow statement 3 of
-- centurylink_fibre_evidence.sql does NOT need re-running for this.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_carrier_tbl'), ('provider_brand_tract_tech_tbl'),
                 ('census_tract_tbl'), ('step4_osm_tbl'),
                 ('osm_carrier_tbl'), ('osm_exchange_stage_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run osm_fill_holes.sql first. Nothing was read.',
          missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 4. THE DECISIVE TEST. Does AT&T file fibre inside
\echo CenturyLink incumbent territory. EXPECT UNDER A MINUTE.
\echo
\echo Incumbency is taken as the copper footprint, because the incumbent owns
\echo the copper. One row per state where CenturyLink has copper, which is to
\echo say the old Qwest and CenturyTel territory, with what AT&T files there.
\echo
\echo IF att_fibre_tracts IS LARGE in these states, the acquisition is in our
\echo snapshot and the ruling is sound. IF IT IS NEAR ZERO, AT&T fibre stops
\echo at the territory boundary, the snapshot predates the sale, and a
\echo CenturyLink building is not evidence about AT&T.
\echo ===========================================================
\echo
WITH cl_copper AS (
    SELECT t.state_usps, count(DISTINCT f.tract_geoid) AS cl_copper_tracts
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE carrier_name_compact(b.brand_name) = 'centurylink'
      AND f.technology = 10
    GROUP BY t.state_usps
), cl_fibre AS (
    SELECT t.state_usps, count(DISTINCT f.tract_geoid) AS cl_fibre_tracts
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE carrier_name_compact(b.brand_name) = 'centurylink'
      AND f.technology = 50
    GROUP BY t.state_usps
), att_fibre AS (
    SELECT t.state_usps, count(DISTINCT f.tract_geoid) AS att_fibre_tracts
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE carrier_name_compact(b.brand_name) = 'att'
      AND f.technology = 50
    GROUP BY t.state_usps
), att_copper AS (
    SELECT t.state_usps, count(DISTINCT f.tract_geoid) AS att_copper_tracts
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE carrier_name_compact(b.brand_name) = 'att'
      AND f.technology = 10
    GROUP BY t.state_usps
)
SELECT c.state_usps,
       c.cl_copper_tracts,
       coalesce(cf.cl_fibre_tracts, 0)   AS cl_fibre_tracts,
       coalesce(ac.att_copper_tracts, 0) AS att_copper_tracts,
       coalesce(af.att_fibre_tracts, 0)  AS att_fibre_tracts,
       CASE WHEN coalesce(ac.att_copper_tracts, 0) > 0
                 THEN 'both are incumbents here'
            WHEN coalesce(af.att_fibre_tracts, 0) = 0
                 THEN 'AT&T absent, snapshot predates the sale'
            ELSE 'AT&T fibre with NO AT&T copper, consistent with acquisition'
       END AS reading
FROM cl_copper c
LEFT JOIN cl_fibre  cf ON cf.state_usps = c.state_usps
LEFT JOIN att_fibre af ON af.state_usps = c.state_usps
LEFT JOIN att_copper ac ON ac.state_usps = c.state_usps
ORDER BY c.cl_copper_tracts DESC;

\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. Where the 2,824 unplaced AT&T fibre tracts actually
\echo are, against where the CenturyLink buildings actually are. EXPECT
\echo UNDER A MINUTE.
\echo
\echo A state with unplaced AT&T fibre AND CenturyLink buildings is where the
\echo ruling would do its work. A state with unplaced AT&T fibre and NO
\echo CenturyLink buildings cannot be helped by it at all, whatever the
\echo 100 mile radius suggested.
\echo ===========================================================
\echo
WITH unplaced AS (
    SELECT s.state_usps, count(*) AS att_fibre_unplaced
    FROM step4_osm_tbl s
    WHERE s.technology = 50 AND s.nearest_km IS NULL
      AND s.provider_id IN (SELECT DISTINCT b.provider_id FROM bdc_carrier_tbl b
                            WHERE carrier_name_compact(b.brand_name) = 'att'
                              AND b.provider_id IS NOT NULL)
    GROUP BY s.state_usps
), cl_bldg AS (
    SELECT t.state_usps, count(DISTINCT c.osm_id) AS cl_buildings
    FROM osm_carrier_tbl c
    JOIN osm_exchange_stage_tbl g ON g.osm_id = c.osm_id
    JOIN LATERAL (
        SELECT ct.state_usps
        FROM census_tract_tbl ct
        WHERE ct.lat BETWEEN g.lat - 0.5 AND g.lat + 0.5
          AND ct.lon BETWEEN g.lon - 0.5 AND g.lon + 0.5
        ORDER BY (ct.lat - g.lat) * (ct.lat - g.lat)
               + (ct.lon - g.lon) * (ct.lon - g.lon)
        LIMIT 1) t ON true
    WHERE carrier_name_compact(c.brand_name) = 'centurylink'
    GROUP BY t.state_usps
)
SELECT coalesce(u.state_usps, b.state_usps) AS state_usps,
       coalesce(u.att_fibre_unplaced, 0) AS att_fibre_unplaced,
       coalesce(b.cl_buildings, 0)       AS centurylink_buildings
FROM unplaced u
FULL JOIN cl_bldg b ON b.state_usps = u.state_usps
WHERE coalesce(u.att_fibre_unplaced, 0) > 0
   OR coalesce(b.cl_buildings, 0) > 0
ORDER BY coalesce(u.att_fibre_unplaced, 0) DESC,
         coalesce(b.cl_buildings, 0) DESC;

\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. The business and residential code, which turned out
\echo to carry no signal at all. EXPECT UNDER FIVE SECONDS.
\echo
\echo Every fibre row for both carriers came back as X, both business and
\echo residential, 150,716 rows for CenturyLink and 20,807,180 for AT&T with
\echo no other code present. So the column cannot separate retained
\echo enterprise fibre from mass market fibre and that whole approach is
\echo dead. This counts the distinct codes present across the table to show
\echo whether the column has any variance anywhere, which distinguishes
\echo "BDC files it this way" from "our loader flattened it".
\echo
\echo ANSWERED, 2026-11-28. The column is NOT flattened. The loader is fine,
\echo so CenturyLink fibre being wholly X is real and BDC does assert
\echo residential availability on it.
\echo
\echo MY SAMPLING WAS SLOPPY AND IS NOW FIXED. A bare LIMIT with no ORDER BY
\echo returns whatever rows the scan reaches first, so two runs gave two
\echo different answers: X 4,361,197 R 516,793 B 122,010, then R 2,552,564
\echo X 1,881,904 B 565,532. The conclusion held either way, but a figure
\echo that changes between runs should not be quoted as a measurement. This
\echo now counts the whole column, which costs more and means something.
\echo ===========================================================
\echo
SELECT business_residential_code, count(*) AS rows_total
FROM bdc_availability_tbl
GROUP BY business_residential_code
ORDER BY rows_total DESC;


-- ---------------------------------------------------------------------------
-- STATEMENT 4. RECONCILING A CONTRADICTION BETWEEN MY OWN TWO QUERIES.
--
-- In the run of 2026-11-28 statement 1 reported AT&T filing ZERO fibre tracts
-- in Utah, while statement 2 reported 511 UNPLACED AT&T fibre tracts in Utah.
-- Both cannot be true, so at least one of those queries is measuring
-- something other than what its heading claims. The same disagreement shows
-- in Washington, Oregon and Nebraska.
--
-- THE LIKELY CAUSE, and it is a hypothesis until this statement runs.
-- Statement 1 selects on BRAND, by carrier_name_compact(brand_name) = 'att'.
-- Statement 2 selects on PROVIDER id, because step4_osm_tbl inherits
-- carrier_tract_tbl, which is built per provider. If AT&T's provider files
-- some of its fibre under a brand string whose compact key is not exactly
-- 'att', then the brand query misses it and the provider query does not.
--
-- WHY IT MATTERS RATHER THAN BEING A CURIOSITY. Three things rest on it.
-- The reading column in statement 1 may be wrong: a state marked "AT&T
-- absent, snapshot predates the sale" could simply be a state where AT&T
-- files under another brand name, which would reverse the conclusion.
-- The extension rules are written on brand keys but resolve to provider ids,
-- so the same gap decides what they actually reach.
-- And it bears on the 18 providers already known to file two brand spellings
-- for one compact key, which boris asked to have collapsed.
--
-- READ ONLY.
-- ---------------------------------------------------------------------------

\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. Every brand name AT&T and CenturyLink file under,
\echo with the fibre tracts behind each. EXPECT UNDER A MINUTE.
\echo
\echo If a provider shows several brand names, the brand level queries above
\echo undercount it and their state readings cannot be trusted as they stand.
\echo ===========================================================
\echo
WITH prov AS (
    SELECT DISTINCT b.provider_id
    FROM bdc_carrier_tbl b
    WHERE carrier_name_compact(b.brand_name) IN ('att', 'centurylink')
      AND b.provider_id IS NOT NULL
)
SELECT b.provider_id, b.brand_name,
       carrier_name_compact(b.brand_name) AS brand_key,
       count(DISTINCT f.tract_geoid) FILTER (WHERE f.technology = 50)
         AS fibre_tracts,
       count(DISTINCT f.tract_geoid) FILTER (WHERE f.technology = 10)
         AS copper_tracts
FROM prov p
JOIN bdc_carrier_tbl b ON b.provider_id = p.provider_id
LEFT JOIN provider_brand_tract_tech_tbl f
  ON f.provider_id = b.provider_id AND f.brand_name = b.brand_name
WHERE b.brand_name IS NOT NULL
GROUP BY b.provider_id, b.brand_name
ORDER BY b.provider_id, fibre_tracts DESC;

\echo
\echo THE UTAH CASE DIRECTLY. Fibre tracts in Utah for every brand of every
\echo provider that files any fibre there, so the 0 against 511 disagreement
\echo resolves to a named brand rather than staying a puzzle.
\echo
SELECT b.provider_id, b.brand_name,
       carrier_name_compact(b.brand_name) AS brand_key,
       count(DISTINCT f.tract_geoid) AS utah_fibre_tracts
FROM provider_brand_tract_tech_tbl f
JOIN bdc_carrier_tbl b
  ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
WHERE f.technology = 50 AND t.state_usps = 'UT'
GROUP BY b.provider_id, b.brand_name
ORDER BY utah_fibre_tracts DESC
LIMIT 20;

\echo
\echo AND THE PROVIDER LEVEL COUNT FOR THE SAME STATE, which is what step 4
\echo actually used. If this exceeds the sum above, the gap is brands that
\echo carrier_tract_tbl includes and the brand level queries dropped.
\echo
SELECT ct.provider_id, count(DISTINCT ct.tract_geoid) AS utah_fibre_tracts
FROM carrier_tract_tbl ct
JOIN census_tract_tbl t ON t.tract_geoid = ct.tract_geoid
WHERE ct.technology = 50 AND t.state_usps = 'UT'
  AND ct.provider_id IN (SELECT DISTINCT b.provider_id FROM bdc_carrier_tbl b
                         WHERE carrier_name_compact(b.brand_name) = 'att'
                           AND b.provider_id IS NOT NULL)
GROUP BY ct.provider_id;

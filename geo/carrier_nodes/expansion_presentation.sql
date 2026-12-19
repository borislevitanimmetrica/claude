-- ---------------------------------------------------------------------------
-- HOW IS AT&T EXPANSION INTO CENTURYLINK RESIDENTIAL TERRITORY PRESENTED IN
-- ITDK AND IN BDC?
--
-- boris asked this directly, after refuting my theory that the acquisition
-- had already been re-registered to AT&T. His point was that renaming assets
-- in ARIN and at the FCC is slow and technically demanding, so the expansion
-- will not announce itself; it will sit under the old names. This file
-- establishes what the two datasets actually say, because the answer decides
-- whether our two rules are the right mechanism or a workaround.
--
-- WHAT IS ALREADY SETTLED, from quantum_fibre_evidence.sql:
--   In BDC, the four states where AT&T sells fibre but files none, Montana,
--   Wyoming, North Dakota and South Dakota, have fibre filed ONLY by
--   CenturyLink: 127, 59, 52 and 77 tracts. AT&T and Quantum Fiber are both
--   at zero. So BDC presents the expansion under the CENTURYLINK name.
--
-- WHAT THIS FILE ADDS: the ITDK side, which is a different question, because
-- ITDK carrier attribution comes from ASN and registrant rather than from an
-- FCC filing. If the routers in that territory still answer to Lumen or
-- CenturyLink ASNs, then ITDK presents the expansion under the old name too,
-- by a second and independent route.
--
-- WHY IT MATTERS RATHER THAN BEING TIDINESS. If both datasets name the old
-- operator, then appending the footprint and sharing the buildings is the
-- correct and only available mechanism, and it will stay correct for as long
-- as the re-registration takes. If ITDK already shows AT&T in that
-- territory, the two sources disagree and the node side needs its own rule.
--
-- READ ONLY.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('node_asn_wide_tbl'), ('asn_bdc_brand_map_tbl'),
                 ('census_tract_tbl'), ('bdc_carrier_tbl'),
                 ('provider_brand_tract_tech_tbl'),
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
\echo STATEMENT 1 of 4. THE ITDK SIDE. Which carrier do the routers in the
\echo four expansion states answer to. EXPECT UNDER A MINUTE.
\echo
\echo One row per brand that ITDK nodes in Montana, Wyoming, North Dakota and
\echo South Dakota map to, by ASN. If CenturyLink or Lumen dominates and AT&T
\echo is absent, then ITDK names the old operator too, and it does so through
\echo ARIN and routing rather than through the FCC, which is independent
\echo evidence for the same conclusion.
\echo
\echo The state of a node is taken as the state of the nearest census tract
\echo centroid, since nodes carry coordinates rather than a state.
\echo ===========================================================
\echo
WITH node_state AS (
    SELECT n.node_ip, n.origin_asn, t.state_usps
    FROM node_asn_wide_tbl n
    JOIN LATERAL (
        SELECT ct.state_usps
        FROM census_tract_tbl ct
        WHERE ct.lat BETWEEN n.lat - 0.4 AND n.lat + 0.4
          AND ct.lon BETWEEN n.lon - 0.5 AND n.lon + 0.5
        ORDER BY (ct.lat - n.lat) * (ct.lat - n.lat)
               + (ct.lon - n.lon) * (ct.lon - n.lon)
        LIMIT 1) t ON true
    WHERE n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.origin_asn IS NOT NULL
      AND n.grade <> 'facility'
)
SELECT s.state_usps,
       coalesce(m.bdc_brand_name, '(no brand mapped)') AS itdk_says,
       count(DISTINCT s.node_ip) AS nodes
FROM node_state s
LEFT JOIN asn_bdc_brand_map_tbl m
  ON m.asn = s.origin_asn AND m.decision = 'brand'
WHERE s.state_usps IN ('MT', 'WY', 'ND', 'SD')
GROUP BY s.state_usps, 2
HAVING count(DISTINCT s.node_ip) >= 2
ORDER BY s.state_usps, nodes DESC;

\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. The same question across the whole appended
\echo footprint rather than just the four states. EXPECT UNDER A MINUTE.
\echo
\echo Every tract the extension appended to AT&T, and which carrier the ITDK
\echo nodes inside those tracts answer to. A large CenturyLink or Lumen share
\echo with little AT&T is the expansion sitting under the old name.
\echo ===========================================================
\echo
WITH ext_tract AS (
    SELECT DISTINCT e.tract_geoid
    FROM carrier_tract_ext_tbl e
    WHERE e.footprint_source = 'extension' AND e.technology = 50
), node_tract AS (
    SELECT n.node_ip, n.origin_asn, t.tract_geoid
    FROM node_asn_wide_tbl n
    JOIN LATERAL (
        SELECT ct.tract_geoid
        FROM census_tract_tbl ct
        WHERE ct.lat BETWEEN n.lat - 0.2 AND n.lat + 0.2
          AND ct.lon BETWEEN n.lon - 0.25 AND n.lon + 0.25
        ORDER BY (ct.lat - n.lat) * (ct.lat - n.lat)
               + (ct.lon - n.lon) * (ct.lon - n.lon)
        LIMIT 1) t ON true
    WHERE n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.origin_asn IS NOT NULL
      AND n.grade <> 'facility'
)
SELECT coalesce(m.bdc_brand_name, '(no brand mapped)') AS itdk_says,
       count(DISTINCT nt.node_ip) AS nodes_in_appended_tracts
FROM node_tract nt
JOIN ext_tract x ON x.tract_geoid = nt.tract_geoid
LEFT JOIN asn_bdc_brand_map_tbl m
  ON m.asn = nt.origin_asn AND m.decision = 'brand'
GROUP BY 1
ORDER BY nodes_in_appended_tracts DESC
LIMIT 20;

\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. THE BDC SIDE RESTATED AS A DIRECT ANSWER. EXPECT
\echo UNDER A MINUTE.
\echo
\echo For each of the 36 states where AT&T sells retail fibre, who files
\echo fibre there. The reading column is the answer to your question, stated
\echo per state rather than as a generalisation.
\echo ===========================================================
\echo
WITH sc AS (
    SELECT state_usps FROM carrier_tech_state_scope_tbl
    WHERE brand_key = 'att' AND technology = 50
), f AS (
    SELECT carrier_name_compact(b.brand_name) AS brand_key, t.state_usps,
           count(DISTINCT x.tract_geoid) AS tracts
    FROM provider_brand_tract_tech_tbl x
    JOIN bdc_carrier_tbl b
      ON b.provider_id = x.provider_id AND b.brand_name = x.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = x.tract_geoid
    WHERE x.technology = 50
      AND carrier_name_compact(b.brand_name)
          IN ('att', 'quantumfiber', 'centurylink')
    GROUP BY 1, 2
)
SELECT sc.state_usps,
       coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'att'), 0) AS att,
       coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'quantumfiber'), 0)
         AS quantum,
       coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'centurylink'), 0)
         AS centurylink,
       CASE
         WHEN coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'att'), 0)
            + coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'quantumfiber'), 0) = 0
           AND coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'centurylink'), 0) > 0
           THEN 'ONLY under the CenturyLink name, reachable only by the extension'
         WHEN coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'quantumfiber'), 0) > 0
           THEN 'present as Quantum Fiber, already AT&T'
         WHEN coalesce(max(f.tracts) FILTER (WHERE f.brand_key = 'att'), 0) > 0
           THEN 'present under the AT&T name'
         ELSE 'no fibre filed by any of the three'
       END AS reading
FROM sc
LEFT JOIN f ON f.state_usps = sc.state_usps
GROUP BY sc.state_usps
ORDER BY sc.state_usps;

\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. What the two rules are carrying, so the size of the
\echo mechanism is on the record. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
SELECT 'tracts appended to AT&T by the extension' AS mechanism,
       count(*) AS pairs
FROM carrier_tract_ext_tbl
WHERE footprint_source = 'extension'
UNION ALL
SELECT 'of those, placed by an OSM building',
       count(*) FROM step4_osm_tbl
WHERE footprint_source = 'extension' AND site_source = 'osm_exchange'
UNION ALL
SELECT 'of those, still unplaced',
       count(*) FROM step4_osm_tbl
WHERE footprint_source = 'extension' AND nearest_km IS NULL
UNION ALL
SELECT 'CenturyLink buildings also serving AT&T fibre',
       count(*) FROM provider_tech_site_osm_tbl
WHERE tech_basis = 'osm_building_also_serves';

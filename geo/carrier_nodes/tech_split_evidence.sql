\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- WHEN DOES AN ASN VERDICT JUSTIFY SPLITTING A CARRIER'S PLANT. 2026-11-28.
--
-- Boris 2026-11-28: "Separate fiber from DSL. This is the usual situation
-- with major ILECs such as Verizon and AT&T. If it is easier, keep cable
-- coaxial/fiber/hybrid networks unified; they serve customers through
-- whatever technology has been built out to them through the same
-- facilities."
--
-- THE COMPLICATION. The ASN does not reliably mark that split.
--   Verizon   AS701 is FIOS and other ASNs carry copper. Split is visible.
--   Lumen     AS209 carries BOTH DSL and fibre. The model answered 10, which
--             is right about its dominant plant, and restricting on it would
--             strip CenturyLink off its own fibre footprint. That is the
--             Xfinity failure in different clothing.
--   AT&T      AS7018 is the mixed-but-co-located case Boris already ruled.
--
-- SO THE RULE IS KEYED ON EVIDENCE, NOT ON CARRIER TYPE. A node is
-- restricted to its ASN's technology only when its BRAND has nodes on at
-- least two ASNs carrying DIFFERENT verdicts. That is direct evidence the
-- carrier routes its technologies separately. Verizon qualifies. Lumen, with
-- everything on one verdict, does not, and stays unified. No hand-built list
-- of ILECs is required, and the rule cannot strip a carrier of a technology
-- unless that carrier itself demonstrates the separation.
--
-- Cable operators fall out of this for free: a brand whose nodes all sit on
-- DOCSIS ASNs has one verdict and is never split, so 40 and 50 stay unified
-- exactly as Boris asked.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('asn_technology_tbl'), ('asn_bdc_brand_map_tbl'),
                 ('node_asn_wide_tbl'), ('node_out_of_scope_tbl'),
                 ('provider_brand_tract_tech_tbl'), ('provider_tech_site_tbl'),
                 ('carrier_brand_scope_tbl'), ('bdc_carrier_tbl'),
                 ('carrier_alias_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. VERIFY THE LARGEST RECOVERY. Simple Network
\echo Communications is 159 of the 333 nodes step 3 just bought, so the
\echo pairing behind it deserves to be read rather than trusted.
\echo EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
SELECT x.ipapi_side, x.bdc_side, x.status, left(x.note, 220) AS note
FROM carrier_alias_tbl x
WHERE x.ipapi_side IN ('Simple Network Communications, Inc',
                       'Aureon Network Services', 'Watch Communications',
                       'Alaska Communications Systems Group, Inc.',
                       'Limestone Networks, Inc.', 'Arrowhead AEA5',
                       'Southern Light Rail, Inc.')
ORDER BY x.ipapi_side;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. The ASN verdict spread per brand. EXPECT UNDER THIRTY
\echo SECONDS. distinct_verdicts above 1 is the evidence that this carrier
\echo routes its technologies on separate autonomous systems.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS brand_tech_split_tbl;
CREATE TABLE brand_tech_split_tbl AS
WITH in_scope AS (
    SELECT n.node_ip, n.origin_asn
    FROM node_asn_wide_tbl n
    WHERE n.origin_asn IS NOT NULL
      AND n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.grade <> 'facility'
      AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                      WHERE x.node_ip = n.node_ip)
), node_brand AS (
    SELECT s.node_ip, s.origin_asn, m.bdc_provider_id, m.bdc_brand_name
    FROM in_scope s
    JOIN asn_bdc_brand_map_tbl m ON m.asn = s.origin_asn
    WHERE m.decision = 'brand'
      AND m.bdc_provider_id IS NOT NULL
      AND m.bdc_brand_name IS NOT NULL
)
SELECT nb.bdc_provider_id AS provider_id,
       nb.bdc_brand_name  AS brand_name,
       count(DISTINCT nb.origin_asn) AS asns,
       count(DISTINCT t.technology) AS distinct_verdicts,
       count(DISTINCT nb.node_ip) AS nodes,
       count(DISTINCT nb.node_ip) FILTER (WHERE t.technology IS NULL)
         AS nodes_with_no_verdict,
       string_agg(DISTINCT t.technology::text, ',' ORDER BY t.technology::text)
         AS verdicts
FROM node_brand nb
LEFT JOIN asn_technology_tbl t ON t.asn = nb.origin_asn
GROUP BY nb.bdc_provider_id, nb.bdc_brand_name;

CREATE INDEX bts_provider_ix ON brand_tech_split_tbl (provider_id, brand_name);
ANALYZE brand_tech_split_tbl;

SELECT distinct_verdicts,
       count(*) AS brands,
       sum(nodes) AS nodes,
       CASE WHEN distinct_verdicts > 1 THEN 'SPLIT, restrict by verdict'
            ELSE 'unified, fan out as now' END AS treatment
FROM brand_tech_split_tbl
GROUP BY distinct_verdicts ORDER BY distinct_verdicts;

\echo
\echo The brands that WOULD be split, largest first. These should look like
\echo ILECs with genuinely separate fibre and copper plant. A cable operator
\echo appearing here means the rule is still wrong.
\echo
SELECT provider_id, brand_name, asns, verdicts, nodes
FROM brand_tech_split_tbl
WHERE distinct_verdicts > 1
ORDER BY nodes DESC
LIMIT 30;

\echo
\echo And the biggest brands that stay unified, as the control on the other
\echo side. Comcast, Charter and Lumen should all be here.
\echo
SELECT provider_id, brand_name, asns, verdicts, nodes
FROM brand_tech_split_tbl
WHERE distinct_verdicts <= 1
ORDER BY nodes DESC
LIMIT 20;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. Rebuild the sites with the evidence-based rule, under
\echo a new name. EXPECT TWO TO FOUR MINUTES.
\echo
\echo A node is restricted to its ASN's technology ONLY where its brand shows
\echo more than one verdict. Everywhere else the brand fan-out is unchanged.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS provider_tech_site_split_tbl;
CREATE TABLE provider_tech_site_split_tbl AS
WITH in_scope AS (
    SELECT n.* FROM node_asn_wide_tbl n
    WHERE n.origin_asn IS NOT NULL
      AND n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.grade <> 'facility'
      AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                      WHERE x.node_ip = n.node_ip)
), node_brand AS (
    SELECT s.node_ip, s.lat, s.lon, s.city, s.region_eff, s.origin_asn,
           m.bdc_provider_id, m.bdc_brand_name
    FROM in_scope s
    JOIN asn_bdc_brand_map_tbl m ON m.asn = s.origin_asn
    WHERE m.decision = 'brand'
      AND m.bdc_provider_id IS NOT NULL
      AND m.bdc_brand_name IS NOT NULL
), node_tech AS (
    SELECT DISTINCT nb.node_ip, nb.lat, nb.lon, nb.city, nb.region_eff,
           nb.bdc_provider_id, nb.bdc_brand_name, f.technology,
           CASE WHEN sp.distinct_verdicts > 1 AND t.technology IS NOT NULL
                THEN 'asn_verdict_split' ELSE 'brand_fanout' END AS tech_basis
    FROM node_brand nb
    JOIN brand_tech_split_tbl sp
      ON sp.provider_id = nb.bdc_provider_id
     AND sp.brand_name  = nb.bdc_brand_name
    LEFT JOIN asn_technology_tbl t ON t.asn = nb.origin_asn
    JOIN provider_brand_tract_tech_tbl f
      ON f.provider_id = nb.bdc_provider_id
     AND f.brand_name  = nb.bdc_brand_name
     AND f.technology IN (10, 40, 50)
     AND (sp.distinct_verdicts <= 1
       OR t.technology IS NULL
       OR f.technology = t.technology)
    WHERE NOT EXISTS (SELECT 1 FROM carrier_brand_scope_tbl k
                      WHERE k.brand_name = nb.bdc_brand_name
                        AND k.in_scope IS FALSE)
)
SELECT row_number() OVER (ORDER BY bdc_provider_id, technology, city) AS site_key,
       bdc_provider_id AS provider_id,
       bdc_brand_name  AS brand_name,
       technology,
       min(tech_basis) AS tech_basis,
       city, region_eff AS region,
       avg(lat) AS lat, avg(lon) AS lon,
       count(DISTINCT node_ip) AS nodes_aggregated
FROM node_tech
GROUP BY bdc_provider_id, bdc_brand_name, technology, city, region_eff;

CREATE INDEX ptss_provider_tech_ix
  ON provider_tech_site_split_tbl (provider_id, technology);
ANALYZE provider_tech_site_split_tbl;

SELECT tech_basis, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_split_tbl GROUP BY tech_basis ORDER BY sites DESC;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. THE THREE BUILDS SIDE BY SIDE. EXPECT UNDER THIRTY
\echo SECONDS.
\echo ===========================================================
\echo
SELECT 'current, all fan-out' AS which, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       count(DISTINCT (provider_id, technology)) AS provider_tech_combos,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_tbl
UNION ALL
SELECT 'rejected, restrict everything', count(*), count(DISTINCT provider_id),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_next_tbl
UNION ALL
SELECT 'new, restrict only where split', count(*), count(DISTINCT provider_id),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_split_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. THE SAFETY TEST. Any (provider, technology) that has a
\echo site now and would have none. EXPECT UNDER THIRTY SECONDS.
\echo
\echo Empty makes the swap safe. Any row that IS here should be a carrier
\echo whose own ASNs prove it separates that technology, in which case the
\echo loss is a real gap being revealed rather than one I created.
\echo ===========================================================
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS sites_lost,
       sum(o.nodes_aggregated) AS nodes_lost,
       (SELECT max(s.verdicts) FROM brand_tech_split_tbl s
        WHERE s.provider_id = o.provider_id) AS its_asn_verdicts
FROM provider_tech_site_tbl o
WHERE NOT EXISTS (SELECT 1 FROM provider_tech_site_split_tbl n
                  WHERE n.provider_id = o.provider_id
                    AND n.technology = o.technology)
GROUP BY o.provider_id, o.technology
ORDER BY nodes_lost DESC
LIMIT 30;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. What changed for the carriers that DO split, so the
\echo benefit is visible and not just the absence of harm. EXPECT UNDER
\echo THIRTY SECONDS.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
SELECT coalesce(n.brand_name, o.brand_name) AS brand_name,
       coalesce(n.technology, o.technology) AS technology,
       coalesce(o.sites, 0) AS sites_before,
       coalesce(n.sites, 0) AS sites_after,
       coalesce(o.nodes, 0) AS nodes_before,
       coalesce(n.nodes, 0) AS nodes_after
FROM (SELECT brand_name, technology, count(*) AS sites,
             sum(nodes_aggregated) AS nodes
      FROM provider_tech_site_split_tbl
      WHERE tech_basis = 'asn_verdict_split'
      GROUP BY 1, 2) n
FULL JOIN (SELECT brand_name, technology, count(*) AS sites,
                  sum(nodes_aggregated) AS nodes
           FROM provider_tech_site_tbl GROUP BY 1, 2) o
  ON o.brand_name = n.brand_name AND o.technology = n.technology
WHERE n.brand_name IS NOT NULL
ORDER BY nodes_before DESC, brand_name
LIMIT 25;

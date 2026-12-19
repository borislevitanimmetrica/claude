\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- THE SERVING RULE, GATED ON BEING ABLE TO TELL THE TECHNOLOGIES APART.
-- 2026-11-28.
--
-- tech_serves.sql applied the Newton and Brookline rule to every carrier with
-- any verdict. Statement 5 then lost 19 provider and technology combinations,
-- and every one of them was a carrier whose verdicts cannot discriminate:
--
--   CenturyLink  8 ASNs, all 10. Its fibre died.
--   Cox          1 ASN, 40. Its DSL died.
--   Windstream   1 ASN, 10. Its cable and fibre died.
--   TDS, Astound the same shape.
--
-- A single verdict across a carrier is NOT evidence that its technologies sit
-- in different buildings. It is evidence that we cannot tell them apart,
-- because the carrier routes everything through one autonomous system. AS209
-- carries both Lumen DSL and Lumen fibre; the model answered 10 about its
-- dominant plant and was right to.
--
-- So the two rules I wrote each held half the answer, and the correct rule is
-- their conjunction: apply tech_serves_tbl only where a brand shows TWO OR
-- MORE distinct verdicts, and fan out otherwise. Today that is AT&T alone,
-- with 10 and 50 across five ASNs, which is exactly the case Boris described.
--
-- A CORRECTION I OWE. I called Verizon's missing verdicts the real gap. They
-- are not. Verizon's BDC brand files only ONE technology, so there is nothing
-- to split and a verdict would change nothing. The single ASN the queue did
-- find, AS20055 Ziply, is on a one-ASN brand, which can never reach two
-- distinct verdicts, so asking about it is pointless as well. No further ASN
-- adjudication is worth running for siting purposes.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('asn_technology_tbl'), ('asn_bdc_brand_map_tbl'),
                 ('node_asn_wide_tbl'), ('node_out_of_scope_tbl'),
                 ('brand_tech_tbl'), ('tech_serves_tbl'),
                 ('provider_tech_site_tbl'), ('carrier_brand_scope_tbl'),
                 ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run tech_serves.sql first, which builds brand_tech_tbl and tech_serves_tbl. Nothing was built.',
          missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 5. Which brands can tell their technologies apart.
\echo EXPECT UNDER THIRTY SECONDS. Two or more distinct verdicts is the
\echo evidence; anything less and the serving rule is not applied.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS brand_discriminable_tbl;
CREATE TABLE brand_discriminable_tbl AS
WITH in_scope AS (
    SELECT n.node_ip, n.origin_asn
    FROM node_asn_wide_tbl n
    WHERE n.origin_asn IS NOT NULL
      AND n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.grade <> 'facility'
      AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                      WHERE x.node_ip = n.node_ip))
SELECT m.bdc_provider_id AS provider_id,
       m.bdc_brand_name  AS brand_name,
       count(DISTINCT s.origin_asn) AS asns,
       count(DISTINCT t.technology) AS distinct_verdicts,
       count(DISTINCT s.node_ip) AS nodes,
       string_agg(DISTINCT t.technology::text, ',' ORDER BY t.technology::text)
         AS verdicts,
       (count(DISTINCT t.technology) > 1) AS apply_serving_rule
FROM in_scope s
JOIN asn_bdc_brand_map_tbl m ON m.asn = s.origin_asn
LEFT JOIN asn_technology_tbl t ON t.asn = s.origin_asn
WHERE m.decision = 'brand'
  AND m.bdc_provider_id IS NOT NULL
  AND m.bdc_brand_name IS NOT NULL
GROUP BY m.bdc_provider_id, m.bdc_brand_name;

ALTER TABLE brand_discriminable_tbl
  ADD PRIMARY KEY (provider_id, brand_name);
ANALYZE brand_discriminable_tbl;

SELECT apply_serving_rule, count(*) AS brands, sum(nodes) AS nodes
FROM brand_discriminable_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo The brands the serving rule applies to, with how many technologies BDC
\echo says they actually offer. A brand offering only one technology cannot
\echo be split no matter what its ASNs say.
\echo
SELECT d.provider_id, d.brand_name, d.asns, d.verdicts, d.nodes,
       (SELECT count(*) FROM brand_tech_tbl b
        WHERE b.provider_id = d.provider_id
          AND b.brand_name = d.brand_name) AS technologies_filed
FROM brand_discriminable_tbl d
WHERE d.apply_serving_rule
ORDER BY d.nodes DESC;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 5. Rebuild the sites with the gated rule. EXPECT UNDER A
\echo MINUTE.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS provider_tech_site_gated_tbl;
CREATE TABLE provider_tech_site_gated_tbl AS
WITH in_scope AS (
    SELECT n.node_ip, n.lat, n.lon, n.city, n.region_eff, n.origin_asn
    FROM node_asn_wide_tbl n
    WHERE n.origin_asn IS NOT NULL
      AND n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.grade <> 'facility'
      AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                      WHERE x.node_ip = n.node_ip)
), node_brand AS (
    SELECT s.node_ip, s.lat, s.lon, s.city, s.region_eff,
           m.bdc_provider_id, m.bdc_brand_name, t.technology AS verdict
    FROM in_scope s
    JOIN asn_bdc_brand_map_tbl m ON m.asn = s.origin_asn
    LEFT JOIN asn_technology_tbl t ON t.asn = s.origin_asn
    WHERE m.decision = 'brand'
      AND m.bdc_provider_id IS NOT NULL
      AND m.bdc_brand_name IS NOT NULL
), node_tech AS (
    SELECT DISTINCT nb.node_ip, nb.lat, nb.lon, nb.city, nb.region_eff,
           nb.bdc_provider_id, nb.bdc_brand_name, bt.technology,
           CASE WHEN d.apply_serving_rule AND nb.verdict IS NOT NULL
                THEN 'asn_serves' ELSE 'brand_fanout' END AS tech_basis
    FROM node_brand nb
    JOIN brand_discriminable_tbl d
      ON d.provider_id = nb.bdc_provider_id
     AND d.brand_name  = nb.bdc_brand_name
    JOIN brand_tech_tbl bt
      ON bt.provider_id = nb.bdc_provider_id
     AND bt.brand_name  = nb.bdc_brand_name
    WHERE (NOT d.apply_serving_rule
        OR nb.verdict IS NULL
        OR EXISTS (SELECT 1 FROM tech_serves_tbl sv
                   WHERE sv.verdict = nb.verdict
                     AND sv.serves  = bt.technology))
      AND NOT EXISTS (SELECT 1 FROM carrier_brand_scope_tbl k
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

CREATE INDEX ptsg_provider_tech_ix
  ON provider_tech_site_gated_tbl (provider_id, technology);
ANALYZE provider_tech_site_gated_tbl;

SELECT tech_basis, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_gated_tbl GROUP BY tech_basis ORDER BY sites DESC;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 5. All builds side by side. EXPECT UNDER THIRTY SECONDS.
\echo ===========================================================
\echo
SELECT 'current, all fan-out' AS which, count(*) AS sites,
       count(DISTINCT (provider_id, technology)) AS provider_tech_combos,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_tbl
UNION ALL
SELECT 'rejected, restrict everything', count(*),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_next_tbl
UNION ALL
SELECT 'rejected, serving rule ungated', count(*),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_serves_tbl
UNION ALL
SELECT 'new, serving rule gated', count(*),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_gated_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 5. THE SAFETY TEST. This one should be EMPTY. EXPECT
\echo UNDER THIRTY SECONDS.
\echo ===========================================================
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS sites_lost,
       sum(o.nodes_aggregated) AS nodes_lost
FROM provider_tech_site_tbl o
WHERE NOT EXISTS (SELECT 1 FROM provider_tech_site_gated_tbl n
                  WHERE n.provider_id = o.provider_id
                    AND n.technology = o.technology)
GROUP BY o.provider_id, o.technology
ORDER BY nodes_lost DESC
LIMIT 30;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 5. What the rule actually did, which is the benefit side
\echo of the ledger. EXPECT UNDER THIRTY SECONDS.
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
      FROM provider_tech_site_gated_tbl
      GROUP BY 1, 2) n
FULL JOIN (SELECT brand_name, technology, count(*) AS sites,
                  sum(nodes_aggregated) AS nodes
           FROM provider_tech_site_tbl GROUP BY 1, 2) o
  ON o.brand_name = n.brand_name AND o.technology = n.technology
WHERE coalesce(n.sites, 0) <> coalesce(o.sites, 0)
   OR coalesce(n.nodes, 0) <> coalesce(o.nodes, 0)
ORDER BY abs(coalesce(o.nodes, 0) - coalesce(n.nodes, 0)) DESC
LIMIT 25;

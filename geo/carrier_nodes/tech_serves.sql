\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- WHICH TECHNOLOGIES A BUILDING SERVES, GIVEN WHAT ITS NODE ROUTES.
-- 2026-11-28.
--
-- Boris 2026-11-28, which is the fact this is built on:
--   "Verizon FIOS is routed through a SUBSET of Verizon COs, whereas Verizon
--    DSL is routed through all of them. Thus, the Newton CO serves both
--    (including me on FIOS) but the Brookline CO (very near me) serves only
--    DSL."
--   "For AT&T ... For DSL, it uses its own and merged baby-Bell companies'
--    COs. For Fiber, it uses some of these buildings, Lumen buildings,
--    purpose-built/leased buildings, and neighborhood-scale unattended wire
--    cabinets."
--   "keep cable coaxial/fiber/hybrid networks unified; they serve customers
--    through whatever technology has been built out to them through the same
--    facilities."
--
-- So the relation is CONTAINMENT, not disjointness, and it has a direction:
-- a fibre-enabled CO also carries DSL, while a DSL-only CO carries no fibre.
-- That is recorded as DATA in tech_serves_tbl rather than compiled into a
-- query, so it can be changed without editing SQL.
--
-- THIS REPLACES the distinct_verdicts heuristic in tech_split_evidence.sql.
-- That rule found exactly one split brand, AT&T, and it was keyed on whether
-- a carrier happened to route two verdicts rather than on what a building
-- actually serves. It also could not express the Newton case at all.
--
-- TWO BUGS FIXED HERE, both mine.
--   1. An apostrophe inside a psql \echo opens a quoted string and truncates
--      the line. tech_split_evidence.sql line 147 said "its ASN's technology"
--      and died with "unterminated quoted string". No \echo below contains
--      an apostrophe. Why block_zip_load.sql line 138 survived the same
--      construction is NOT explained, so the rule here is simply to avoid it.
--   2. The site build joined provider_brand_tract_tech_tbl, 794,708 rows at
--      TRACT level, once per node, fanning every node across every tract its
--      brand serves and then discarding that with DISTINCT. All that was ever
--      needed is DISTINCT (provider_id, brand_name, technology). That is why
--      every site build so far has taken two to three minutes.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('asn_technology_tbl'), ('asn_bdc_brand_map_tbl'),
                 ('node_asn_wide_tbl'), ('node_out_of_scope_tbl'),
                 ('provider_brand_tract_tech_tbl'), ('provider_tech_site_tbl'),
                 ('carrier_brand_scope_tbl'), ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. The serving rule, as data. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS tech_serves_tbl (
    verdict smallint NOT NULL,
    serves  smallint NOT NULL,
    note    text NOT NULL,
    PRIMARY KEY (verdict, serves));

INSERT INTO tech_serves_tbl (verdict, serves, note)
SELECT v.verdict, v.serves, v.note
FROM (VALUES
 (50, 50, 'a fibre node marks a fibre-enabled building'),
 (50, 10, 'boris 2026-11-28: a FIOS-enabled CO also carries DSL. The Newton CO serves both.'),
 (10, 10, 'boris 2026-11-28: a DSL-only CO carries no fibre. The Brookline CO serves only DSL.'),
 (40, 40, 'a cable node marks a cable headend'),
 (40, 50, 'boris 2026-11-28: keep cable coaxial, fibre and hybrid unified, one set of facilities')
) AS v(verdict, serves, note)
WHERE NOT EXISTS (SELECT 1 FROM tech_serves_tbl k
                  WHERE k.verdict = v.verdict AND k.serves = v.serves);

COMMENT ON TABLE tech_serves_tbl IS
'Given the technology an ASN routes, which BDC technologies the building it sits in can serve. Containment with a direction, per boris: a fibre CO also carries DSL, a DSL-only CO carries no fibre, and cable plant is unified with its fibre. A node whose ASN has no verdict is not constrained by this table at all and falls back to the full set its brand files.';

SELECT verdict, serves, note FROM tech_serves_tbl ORDER BY verdict, serves;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. THE FIX FOR THE SLOW BUILD. Collapse the tract-level
\echo footprint to the distinct technology set per brand. EXPECT UNDER THIRTY
\echo SECONDS, replacing a per-node join against 794,708 rows.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS brand_tech_tbl;
CREATE TABLE brand_tech_tbl AS
SELECT DISTINCT provider_id, brand_name, technology
FROM provider_brand_tract_tech_tbl
WHERE technology IN (10, 40, 50);

ALTER TABLE brand_tech_tbl ADD PRIMARY KEY (provider_id, brand_name, technology);
ANALYZE brand_tech_tbl;

SELECT count(*) AS brand_technology_rows,
       (SELECT count(*) FROM provider_brand_tract_tech_tbl) AS tract_level_rows
FROM brand_tech_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. Rebuild the sites under a new name. EXPECT WELL UNDER
\echo A MINUTE now that the tract fan-out is gone.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS provider_tech_site_serves_tbl;
CREATE TABLE provider_tech_site_serves_tbl AS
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
           CASE WHEN nb.verdict IS NULL THEN 'brand_fanout'
                ELSE 'asn_serves' END AS tech_basis
    FROM node_brand nb
    JOIN brand_tech_tbl bt
      ON bt.provider_id = nb.bdc_provider_id
     AND bt.brand_name  = nb.bdc_brand_name
    WHERE (nb.verdict IS NULL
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

CREATE INDEX ptsv_provider_tech_ix
  ON provider_tech_site_serves_tbl (provider_id, technology);
ANALYZE provider_tech_site_serves_tbl;

SELECT tech_basis, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_serves_tbl GROUP BY tech_basis ORDER BY sites DESC;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. All four builds side by side. EXPECT UNDER THIRTY
\echo SECONDS.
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
SELECT 'new, serving rule', count(*),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_serves_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. THE SAFETY TEST. Any provider and technology that has
\echo a site now and would have none. EXPECT UNDER THIRTY SECONDS.
\echo
\echo Empty makes the swap safe. A row here should only be a carrier whose
\echo nodes are all on DSL-verdict ASNs, where we therefore have no evidence
\echo which of its buildings are fibre-enabled. That is a real gap being
\echo revealed, not one I created, and it belongs on the list with Hotwire.
\echo ===========================================================
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS sites_lost,
       sum(o.nodes_aggregated) AS nodes_lost
FROM provider_tech_site_tbl o
WHERE NOT EXISTS (SELECT 1 FROM provider_tech_site_serves_tbl n
                  WHERE n.provider_id = o.provider_id
                    AND n.technology = o.technology)
GROUP BY o.provider_id, o.technology
ORDER BY nodes_lost DESC
LIMIT 30;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. THE REAL GAP: brands with nodes and NO ASN verdict at
\echo all. Verizon is the largest, with 8 ASNs and none of them queued, which
\echo is why AS701 is absent from the verdict file. EXPECT UNDER THIRTY
\echo SECONDS.
\echo
\echo This is the next adjudication queue, and it is small.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS asn_tech_queue2_tbl;
CREATE TABLE asn_tech_queue2_tbl AS
WITH in_scope AS (
    SELECT n.node_ip, n.origin_asn
    FROM node_asn_wide_tbl n
    WHERE n.origin_asn IS NOT NULL
      AND n.lat IS NOT NULL AND n.lon IS NOT NULL
      AND n.grade <> 'facility'
      AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                      WHERE x.node_ip = n.node_ip))
SELECT s.origin_asn AS asn,
       coalesce(m.note, m.bdc_brand_name) AS as_operator,
       m.bdc_brand_name AS brand,
       string_agg(DISTINCT bt.technology::text, ',' ORDER BY bt.technology::text)
         AS allowed,
       count(DISTINCT s.node_ip) AS nodes
FROM in_scope s
JOIN asn_bdc_brand_map_tbl m ON m.asn = s.origin_asn
JOIN brand_tech_tbl bt
  ON bt.provider_id = m.bdc_provider_id AND bt.brand_name = m.bdc_brand_name
WHERE m.decision = 'brand'
  AND NOT EXISTS (SELECT 1 FROM asn_technology_tbl t WHERE t.asn = s.origin_asn)
GROUP BY s.origin_asn, coalesce(m.note, m.bdc_brand_name), m.bdc_brand_name
HAVING count(DISTINCT bt.technology) > 1;

ANALYZE asn_tech_queue2_tbl;

SELECT count(*) AS asns_to_ask,
       sum(nodes) AS nodes_behind_them,
       count(DISTINCT brand) AS brands
FROM asn_tech_queue2_tbl;

SELECT asn, brand, allowed, nodes
FROM asn_tech_queue2_tbl
ORDER BY nodes DESC
LIMIT 30;

\copy (SELECT asn, as_operator, brand, allowed FROM asn_tech_queue2_tbl ORDER BY asn) TO '/home/boris/geo/asn_tech_queue2.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true)

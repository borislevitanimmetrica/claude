\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- INGEST THE ASN TECHNOLOGY VERDICTS, AND MEASURE WHAT THEY CHANGE.
-- 2026-11-28.
--
-- WHY THIS EXISTS. provider_tech_site.sql gives a node EVERY technology its
-- brand files with the FCC. A Comcast node therefore becomes both a cable
-- site and a fibre site, which blurs the per-(carrier, technology) design
-- Boris specified and inflates the site count. 610 of 1,086 ASNs were on that
-- fan-out, covering 42 percent of ZIP-capable address space.
--
-- WHAT THIS DOES NOT DO, DELIBERATELY. It does not replace the fan-out. An
-- ASN verdict RESTRICTS a node to one technology where we have a verdict, and
-- the fan-out remains the fallback where we do not. Replacing it wholesale
-- would sharpen the sites we have and silently delete sites for every
-- (provider, technology) whose only nodes sit on an undecided ASN, which
-- would show up as more unplaced pairs in step 4 and look like a distance
-- problem. Every site row records tech_basis so the two are never confused.
--
-- NOR DOES IT SWAP THE CANONICAL TABLE. It builds provider_tech_site_next_tbl
-- and reports the difference against provider_tech_site_tbl. The swap is a
-- separate decision, taken after reading statement 6.
--
-- A verdict of mixed, unknown or flag is NOT a technology. mixed means the
-- ASN genuinely carries more than one on the same routers, which is the one
-- case where fan-out is right. flag means the three voting runs disagreed or
-- the request failed, and needs Boris.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('asn_bdc_brand_map_tbl'), ('provider_brand_tract_tech_tbl'),
                 ('node_asn_wide_tbl'), ('node_out_of_scope_tbl'),
                 ('provider_tech_site_tbl'), ('carrier_brand_scope_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. Stage the verdict file. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS asn_tech_stage_tbl;
CREATE TABLE asn_tech_stage_tbl (
    asn        text,
    technology text,
    reason     text);

\copy asn_tech_stage_tbl FROM '/home/boris/geo/asn_tech_verdicts.tsv' WITH (FORMAT csv, DELIMITER E'\t', HEADER true)

ANALYZE asn_tech_stage_tbl;

SELECT lower(btrim(technology)) AS verdict, count(*) AS asns
FROM asn_tech_stage_tbl GROUP BY 1 ORDER BY 2 DESC;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. BLOCKING VALIDATION. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
DO $check$
DECLARE bad bigint; detail text;
BEGIN
    SELECT count(*), string_agg(format('AS%s had %L', asn, technology), '; ')
      INTO bad, detail
    FROM asn_tech_stage_tbl
    WHERE lower(btrim(coalesce(technology, '')))
          NOT IN ('10', '40', '50', 'mixed', 'unknown', 'flag');
    IF bad > 0 THEN
        RAISE EXCEPTION
          '% verdict(s) are none of 10, 40, 50, mixed, unknown or flag: %. Nothing was written.',
          bad, left(detail, 400);
    END IF;

    SELECT count(*), string_agg('AS' || asn, '; ') INTO bad, detail
    FROM asn_tech_stage_tbl WHERE btrim(coalesce(reason, '')) = '';
    IF bad > 0 THEN
        RAISE EXCEPTION
          '% verdict(s) carry no reason: %. A verdict without a stated basis cannot be audited. Nothing was written.',
          bad, left(detail, 300);
    END IF;

    SELECT count(*), string_agg('AS' || asn, '; ') INTO bad, detail
    FROM asn_tech_stage_tbl WHERE asn !~ '^[0-9]+$';
    IF bad > 0 THEN
        RAISE EXCEPTION '% asn value(s) are not numeric: %. Nothing was written.',
          bad, left(detail, 300);
    END IF;

    RAISE NOTICE 'validation passed';
END
$check$;

\echo
\echo THE CONTROLS. These four were put in the queue with known answers. If
\echo AS7922 is not 40 and AS701 is not 50, the run is unsound whatever else
\echo it produced, and nothing below should be trusted.
\echo
SELECT s.asn, lower(btrim(s.technology)) AS got,
       v.expected,
       CASE WHEN lower(btrim(s.technology)) = v.expected THEN 'pass'
            ELSE 'FAIL' END AS result,
       left(s.reason, 80) AS reason
FROM asn_tech_stage_tbl s
JOIN (VALUES ('7922', '40'), ('701', '50'), ('209', '10'), ('22773', '40'))
       AS v(asn, expected) ON v.asn = s.asn
ORDER BY s.asn;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. The decided table. Only a real code becomes a
\echo technology; mixed, unknown and flag are kept with a NULL technology so
\echo the reason survives and the ASN is not asked again by accident.
\echo EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS asn_technology_tbl;
CREATE TABLE asn_technology_tbl (
    asn        bigint PRIMARY KEY,
    technology smallint,
    verdict    text NOT NULL,
    reason     text NOT NULL,
    decided_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT asn_technology_code_ck CHECK (
        (verdict IN ('10','40','50') AND technology IS NOT NULL)
     OR (verdict IN ('mixed','unknown','flag') AND technology IS NULL)));

INSERT INTO asn_technology_tbl (asn, technology, verdict, reason)
SELECT DISTINCT ON (s.asn::bigint)
       s.asn::bigint,
       CASE WHEN lower(btrim(s.technology)) IN ('10','40','50')
            THEN lower(btrim(s.technology))::smallint END,
       lower(btrim(s.technology)),
       btrim(s.reason)
FROM asn_tech_stage_tbl s
ORDER BY s.asn::bigint;

CREATE INDEX asn_tech_tech_ix ON asn_technology_tbl (technology);
ANALYZE asn_technology_tbl;

COMMENT ON TABLE asn_technology_tbl IS
'Which single wireline technology an ASN carries, decided by the step 3 LLM over three agreeing runs. A verdict of mixed, unknown or flag leaves technology NULL and the node falls back to brand fan-out. Consumed by the site builder to restrict a node to one technology rather than giving it every technology its brand files.';

SELECT verdict, count(*) AS asns,
       count(technology) AS with_a_usable_code
FROM asn_technology_tbl GROUP BY verdict ORDER BY asns DESC;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. How far the verdicts reach into the nodes we actually
\echo have. EXPECT UNDER THIRTY SECONDS.
\echo ===========================================================
\echo
WITH n AS (
  SELECT w.node_ip, w.origin_asn
  FROM node_asn_wide_tbl w
  WHERE w.origin_asn IS NOT NULL
    AND w.lat IS NOT NULL AND w.lon IS NOT NULL
    AND w.grade <> 'facility'
    AND NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl x
                    WHERE x.node_ip = w.node_ip))
SELECT count(*) AS in_scope_nodes,
       count(*) FILTER (WHERE t.technology IS NOT NULL) AS nodes_with_one_technology,
       count(*) FILTER (WHERE t.asn IS NOT NULL AND t.technology IS NULL)
         AS nodes_whose_asn_was_undecidable,
       count(*) FILTER (WHERE t.asn IS NULL) AS nodes_whose_asn_was_never_asked
FROM n
LEFT JOIN asn_technology_tbl t ON t.asn = n.origin_asn;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. Rebuild the sites under a NEW name, restricting by the
\echo ASN verdict where there is one and falling back to brand fan-out where
\echo there is not. EXPECT ONE TO FOUR MINUTES.
\echo
\echo tech_basis records which route each site came from, so a verdict-based
\echo site and a fanned-out site can never be mistaken for each other.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS provider_tech_site_next_tbl;
CREATE TABLE provider_tech_site_next_tbl AS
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
           CASE WHEN t.technology IS NOT NULL THEN 'asn_verdict'
                ELSE 'brand_fanout' END AS tech_basis
    FROM node_brand nb
    LEFT JOIN asn_technology_tbl t ON t.asn = nb.origin_asn
    JOIN provider_brand_tract_tech_tbl f
      ON f.provider_id = nb.bdc_provider_id
     AND f.brand_name  = nb.bdc_brand_name
     AND f.technology IN (10, 40, 50)
     AND (t.technology IS NULL OR f.technology = t.technology)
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

CREATE INDEX ptsn_provider_tech_ix
  ON provider_tech_site_next_tbl (provider_id, technology);
ANALYZE provider_tech_site_next_tbl;

SELECT tech_basis, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_next_tbl GROUP BY tech_basis ORDER BY sites DESC;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. THE DECISION. Old against new, and any (provider,
\echo technology) that would LOSE every site. EXPECT UNDER THIRTY SECONDS.
\echo
\echo THE COMPLETION SIGNAL is the loss list followed by your shell prompt.
\echo ===========================================================
\echo
SELECT 'current provider_tech_site_tbl' AS which, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       count(DISTINCT (provider_id, technology)) AS provider_tech_combos,
       sum(nodes_aggregated) AS nodes
FROM provider_tech_site_tbl
UNION ALL
SELECT 'new, ASN restricted', count(*), count(DISTINCT provider_id),
       count(DISTINCT (provider_id, technology)), sum(nodes_aggregated)
FROM provider_tech_site_next_tbl;

\echo
\echo Any (provider, technology) that HAS a site now and would have NONE.
\echo Every row here is a step 4 regression waiting to happen. Empty is the
\echo result that makes the swap safe.
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS sites_lost,
       sum(o.nodes_aggregated) AS nodes_lost
FROM provider_tech_site_tbl o
WHERE NOT EXISTS (SELECT 1 FROM provider_tech_site_next_tbl n
                  WHERE n.provider_id = o.provider_id
                    AND n.technology = o.technology)
GROUP BY o.provider_id, o.technology
ORDER BY nodes_lost DESC
LIMIT 30;

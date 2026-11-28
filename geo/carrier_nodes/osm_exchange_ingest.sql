\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- INGEST THE OSM telecom=exchange LAYER AND ATTRIBUTE IT TO CARRIERS.
-- 2026-11-28. This is plan step 3, exact street locations of headends and COs
-- from public sources.
--
-- WHY IT IS THE HIGHEST VALUE REMAINING WORK. After the matcher and
-- technology work, step 4 leaves 35,927 of 274,306 pairs unplaced against a
-- 98.5 percent ceiling, and the residue is no longer identity or technology.
-- It is buildings. AT&T alone is 11,806 of those unplaced pairs and has 156
-- node-derived sites for a 35,601-tract footprint. The OSM extract holds
-- about 1,273 AT&T exchange buildings.
--
-- MATCHING IS DONE BY KEY JOINS, NOT BY carrier_name_tier OVER A CROSS
-- PRODUCT. 8,300 features against 2,537 brands is 21 million tier calls, and
-- this project has already been burned twice by exactly that shape. Three
-- equi-join arms instead, about eleven thousand function calls in total:
--   1. compact key equality against brand_key_tbl
--   2. a pairing recorded in carrier_alias_tbl
--   3. the same brand family, keyed on carrier_family_of
--
-- BOTH operator AND name ARE READ. The first rows of the extract show why:
--   n2983543840 ... ,,Verizon,,exchange,
-- an exchange whose operator tag is EMPTY and whose carrier is in name. The
-- count of 3,584 features with an operator therefore understates attribution.
--
-- telecom IS FILTERED RATHER THAN TRUSTED. The file holds 8,417 features and
-- about 8,313 exchanges; the extract picked up strays, the first being a
-- florist called Flower Power.
--
-- TECHNOLOGY. An OSM exchange carries no technology tag. Boris did not answer
-- whether to admit them as DSL only, so this fans them out across every
-- technology the brand files, and records that choice in
-- osm_site_config_tbl so it can be reversed with one UPDATE. The reasoning:
-- AT&T fibre is the largest single gap and Boris says AT&T serves fibre from
-- some of these same legacy CO buildings, so DSL-only would make this layer
-- useless for the gap it exists to close. The cost of over-admitting is a
-- fibre tract sited at a real AT&T building that may lack fibre, which is a
-- small distance error rather than a wrong carrier.
--
-- NOTHING CANONICAL IS OVERWRITTEN. The combined inventory is built as
-- provider_tech_site_osm_tbl and compared. The swap is a separate decision.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('brand_key_tbl'), ('brand_tech_tbl'), ('carrier_alias_tbl'),
                 ('bdc_carrier_tbl'), ('provider_tech_site_tbl'),
                 ('carrier_brand_scope_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was built.', missing;
    END IF;
    SELECT string_agg(f, ', ') INTO missing
    FROM (VALUES ('carrier_name_compact(text)'),
                 ('carrier_family_of(text)')) AS v(f)
    WHERE to_regprocedure(v.f) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these functions are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TABLE IF NOT EXISTS osm_site_config_tbl (
    setting text PRIMARY KEY,
    value   text NOT NULL,
    note    text NOT NULL);

INSERT INTO osm_site_config_tbl (setting, value, note)
SELECT 'technology_rule', 'fan_out',
       'An OSM exchange has no technology tag. fan_out admits it for every technology its brand files. Set to dsl_only to admit it only for technology 10. Chosen 2026-11-28 because AT&T fibre is the largest single gap and AT&T serves fibre from some legacy CO buildings, so dsl_only would make this layer useless for the gap it exists to close.'
WHERE NOT EXISTS (SELECT 1 FROM osm_site_config_tbl
                  WHERE setting = 'technology_rule');

SELECT setting, value FROM osm_site_config_tbl ORDER BY setting;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. Stage the extract. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS osm_exchange_stage_tbl;
CREATE TABLE osm_exchange_stage_tbl (
    osm_id   text,
    lon      double precision,
    lat      double precision,
    operator text,
    name     text,
    ref      text,
    telecom  text,
    building text);

\copy osm_exchange_stage_tbl FROM '/home/boris/geo/osm_exchange.csv' WITH (FORMAT csv, HEADER true)

ANALYZE osm_exchange_stage_tbl;

SELECT coalesce(nullif(btrim(telecom), ''), 'no telecom tag') AS telecom,
       count(*) AS features,
       count(*) FILTER (WHERE btrim(coalesce(operator, '')) <> '') AS with_operator,
       count(*) FILTER (WHERE btrim(coalesce(name, '')) <> '') AS with_name
FROM osm_exchange_stage_tbl
GROUP BY 1 ORDER BY features DESC;

\echo
\echo How many exchanges carry a usable carrier string in EITHER field, which
\echo is the real attribution ceiling.
\echo
SELECT count(*) AS exchanges,
       count(*) FILTER (WHERE btrim(coalesce(operator, '')) <> ''
                           OR btrim(coalesce(name, '')) <> '') AS with_some_name,
       count(*) FILTER (WHERE btrim(coalesce(operator, '')) = ''
                          AND btrim(coalesce(name, '')) <> '') AS name_only
FROM osm_exchange_stage_tbl
WHERE btrim(coalesce(telecom, '')) = 'exchange';


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. One key per candidate carrier string. EXPECT UNDER
\echo THIRTY SECONDS. Roughly 11,000 function calls, not 21 million.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS osm_name_key_tbl;
CREATE TABLE osm_name_key_tbl AS
SELECT s.osm_id, 'operator' AS side, btrim(s.operator) AS raw_text,
       carrier_name_compact(s.operator) AS name_key,
       carrier_family_of(s.operator) AS family
FROM osm_exchange_stage_tbl s
WHERE btrim(coalesce(s.telecom, '')) = 'exchange'
  AND btrim(coalesce(s.operator, '')) <> ''
  AND s.lat IS NOT NULL AND s.lon IS NOT NULL
UNION ALL
SELECT s.osm_id, 'name', btrim(s.name),
       carrier_name_compact(s.name),
       carrier_family_of(s.name)
FROM osm_exchange_stage_tbl s
WHERE btrim(coalesce(s.telecom, '')) = 'exchange'
  AND btrim(coalesce(s.name, '')) <> ''
  AND s.lat IS NOT NULL AND s.lon IS NOT NULL;

CREATE INDEX onk_key_ix ON osm_name_key_tbl (name_key);
CREATE INDEX onk_family_ix ON osm_name_key_tbl (family);
CREATE INDEX onk_osm_ix ON osm_name_key_tbl (osm_id);
ANALYZE osm_name_key_tbl;

DROP TABLE IF EXISTS brand_family_key_tbl;
CREATE TABLE brand_family_key_tbl AS
SELECT DISTINCT b.provider_id, b.brand_name,
       carrier_name_compact(b.brand_name) AS brand_key,
       carrier_family_of(b.brand_name) AS family
FROM bdc_carrier_tbl b
WHERE b.brand_name IS NOT NULL
  AND carrier_name_compact(b.brand_name) IS NOT NULL;

CREATE INDEX bfk_key_ix ON brand_family_key_tbl (brand_key);
CREATE INDEX bfk_family_ix ON brand_family_key_tbl (family);
ANALYZE brand_family_key_tbl;

SELECT (SELECT count(*) FROM osm_name_key_tbl) AS osm_name_rows,
       (SELECT count(DISTINCT osm_id) FROM osm_name_key_tbl) AS osm_features,
       (SELECT count(*) FROM brand_family_key_tbl) AS brand_rows;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. Attribute each building, three arms. EXPECT UNDER
\echo THIRTY SECONDS.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS osm_carrier_tbl;
CREATE TABLE osm_carrier_tbl AS
WITH hit AS (
    SELECT k.osm_id, k.side, k.raw_text, b.provider_id, b.brand_name,
           'a. complete key match' AS basis
    FROM osm_name_key_tbl k
    JOIN brand_family_key_tbl b ON b.brand_key = k.name_key
    UNION
    SELECT k.osm_id, k.side, k.raw_text, b.provider_id, b.brand_name,
           'b. a pairing you recorded'
    FROM osm_name_key_tbl k
    JOIN carrier_alias_tbl al
      ON al.ipapi_key = k.name_key AND al.status IN ('confirmed', 'llm')
    JOIN brand_family_key_tbl b ON b.brand_key = al.bdc_key
    UNION
    SELECT k.osm_id, k.side, k.raw_text, b.provider_id, b.brand_name,
           'c. same brand family'
    FROM osm_name_key_tbl k
    JOIN brand_family_key_tbl b ON b.family = k.family
    WHERE k.family IS NOT NULL
), ranked AS (
    SELECT h.*, row_number() OVER (PARTITION BY h.osm_id, h.provider_id,
                                                h.brand_name
                                   ORDER BY h.basis, h.side) AS rn
    FROM hit h
)
SELECT osm_id, side, raw_text, provider_id, brand_name, basis
FROM ranked
WHERE rn = 1
  AND NOT EXISTS (SELECT 1 FROM carrier_brand_scope_tbl sc
                  WHERE sc.brand_name = ranked.brand_name
                    AND sc.in_scope IS FALSE);

CREATE INDEX oct_osm_ix ON osm_carrier_tbl (osm_id);
CREATE INDEX oct_provider_ix ON osm_carrier_tbl (provider_id, brand_name);
ANALYZE osm_carrier_tbl;

SELECT basis, count(*) AS rows,
       count(DISTINCT osm_id) AS buildings,
       count(DISTINCT brand_name) AS brands
FROM osm_carrier_tbl GROUP BY basis ORDER BY basis;

\echo
\echo The attribution, by carrier, against the sites we already have. This is
\echo the payoff estimate. Read it sceptically: a brand gaining hundreds of
\echo buildings from a generic operator string is a false positive.
\echo
SELECT c.brand_name, c.provider_id,
       count(DISTINCT c.osm_id) AS osm_buildings,
       (SELECT count(*) FROM provider_tech_site_tbl p
        WHERE p.provider_id = c.provider_id
          AND p.brand_name = c.brand_name) AS sites_we_have,
       string_agg(DISTINCT c.basis, ' + ') AS by
FROM osm_carrier_tbl c
GROUP BY c.brand_name, c.provider_id
ORDER BY osm_buildings DESC
LIMIT 30;

\echo
\echo Buildings matched to MORE THAN ONE provider, which cannot all be right.
\echo
SELECT count(*) AS buildings_with_several_providers
FROM (SELECT osm_id FROM osm_carrier_tbl
      GROUP BY osm_id HAVING count(DISTINCT provider_id) > 1) q;

\echo
\echo And the exchange operator strings that matched NOTHING, biggest first.
\echo Each is a carrier we hold a building for and cannot name.
\echo
SELECT k.raw_text, k.side, count(DISTINCT k.osm_id) AS buildings
FROM osm_name_key_tbl k
WHERE NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c WHERE c.osm_id = k.osm_id)
GROUP BY k.raw_text, k.side
ORDER BY buildings DESC
LIMIT 25;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. Build the combined inventory under a new name. EXPECT
\echo UNDER A MINUTE. Every row carries a source, so either layer can be
\echo withdrawn on its own.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS provider_tech_site_osm_tbl;
CREATE TABLE provider_tech_site_osm_tbl AS
WITH osm_site AS (
    SELECT c.provider_id, c.brand_name, bt.technology,
           s.lat, s.lon, c.osm_id,
           coalesce(nullif(btrim(s.name), ''), c.raw_text) AS label
    FROM osm_carrier_tbl c
    JOIN osm_exchange_stage_tbl s ON s.osm_id = c.osm_id
    JOIN brand_tech_tbl bt
      ON bt.provider_id = c.provider_id AND bt.brand_name = c.brand_name
    WHERE (SELECT value FROM osm_site_config_tbl
           WHERE setting = 'technology_rule') = 'fan_out'
       OR bt.technology = 10
), combined AS (
    SELECT provider_id, brand_name, technology, tech_basis,
           city, region, lat, lon, nodes_aggregated,
           'itdk_node' AS source, NULL::text AS osm_id
    FROM provider_tech_site_tbl
    UNION ALL
    SELECT provider_id, brand_name, technology, 'osm_building',
           label, NULL, lat, lon, 1, 'osm_exchange', osm_id
    FROM osm_site
)
SELECT row_number() OVER (ORDER BY provider_id, technology, source, city,
                                   osm_id) AS site_key,
       provider_id, brand_name, technology, tech_basis, source, osm_id,
       city, region, lat, lon, nodes_aggregated
FROM combined;

CREATE INDEX ptso_provider_tech_ix
  ON provider_tech_site_osm_tbl (provider_id, technology);
ANALYZE provider_tech_site_osm_tbl;

SELECT source, count(*) AS sites,
       count(DISTINCT provider_id) AS providers,
       count(DISTINCT (provider_id, technology)) AS provider_tech_combos
FROM provider_tech_site_osm_tbl GROUP BY source ORDER BY sites DESC;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. What the OSM layer adds, per carrier. EXPECT UNDER
\echo THIRTY SECONDS.
\echo ===========================================================
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) FILTER (WHERE o.source = 'itdk_node') AS node_sites,
       count(*) FILTER (WHERE o.source = 'osm_exchange') AS osm_sites
FROM provider_tech_site_osm_tbl o
GROUP BY o.provider_id, o.technology
HAVING count(*) FILTER (WHERE o.source = 'osm_exchange') > 0
ORDER BY osm_sites DESC
LIMIT 30;

\echo
\echo And the provider and technology pairs that had NO site and now have one.
\echo
SELECT n.provider_id, n.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = n.provider_id) AS a_brand,
       count(*) AS sites_gained
FROM provider_tech_site_osm_tbl n
WHERE n.source = 'osm_exchange'
  AND NOT EXISTS (SELECT 1 FROM provider_tech_site_tbl p
                  WHERE p.provider_id = n.provider_id
                    AND p.technology = n.technology)
GROUP BY n.provider_id, n.technology
ORDER BY sites_gained DESC
LIMIT 25;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. THE SAFETY TEST. The combined table is a superset of
\echo the current one, so this must be EMPTY by construction. If it is not,
\echo the UNION ALL dropped something and nothing below should be swapped.
\echo EXPECT UNDER THIRTY SECONDS.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
SELECT o.provider_id, o.technology, count(*) AS combos_lost
FROM provider_tech_site_tbl o
WHERE NOT EXISTS (SELECT 1 FROM provider_tech_site_osm_tbl n
                  WHERE n.provider_id = o.provider_id
                    AND n.technology = o.technology)
GROUP BY o.provider_id, o.technology
ORDER BY combos_lost DESC
LIMIT 20;

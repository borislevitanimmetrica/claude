-- brand_footprint_overlap_direct.sql
--
-- The same measurement as brand_footprint_overlap.sql, but it does not need
-- provider_brand_tract_tech_tbl and so does not need the several-minute
-- rebuild that produces it.
--
-- WHY THIS EXISTS. On 2026-11-25 I told boris to run provider_brand_footprint
-- .sql before the overlap report. That was wrong twice over. The report only
-- needs provider_brand_tract_tech_tbl to EXIST, and its own precheck already
-- says so if it is absent, so the rebuild was unnecessary. And the rebuild
-- groups bdc_availability_tbl, 519,469,683 rows, with a text column in the
-- group key, which my own file header called "several minutes" without ever
-- having measured it. It ran for over ten minutes with nothing printed.
--
-- The measurement does not need the whole country. It needs the tract sets
-- of the brands that appear in recorded pairings, which is of the order of
-- thirty brands. bdc_availability_tbl carries an index on
-- (carrier_key, technology), so those brands can be read with index scans
-- instead of a full aggregate. That is the whole idea here.
--
-- WHAT IT CANNOT TELL YOU, WHICH MATTERS BEFORE READING ANY OF IT.
-- Disjoint footprints have two completely different causes and this report
-- cannot separate them, because they look identical in tract overlap:
--
--   (a) DISTINCT RETAIL BRANDS under one owner. Grande, RCN, Wave and
--       Digital West under Astound. The union is WRONG: a subscriber buys
--       one of them, and merging them puts an ISP's address space on ground
--       it does not serve. These are the pairings to reject.
--
--   (b) ONE RETAIL BRAND split into legal subdivisions. boris's own data
--       shows provider 131413 carrying about forty-five Windstream
--       entities, Windstream Georgia Communications LLC, Windstream Iowa
--       Communications Inc, Georgia Windstream LLC and so on. Those
--       footprints are disjoint by construction, one per state, and the
--       union is exactly RIGHT, because every one of them is Windstream to
--       a subscriber. These pairings must be kept.
--
-- So a long list of separate-network readings is expected and is not by
-- itself a finding. The signal that tells the two apart is whether the brand
-- names are variants of one retail name or genuinely different names, which
-- is a judgement, not a measurement. Checked against gemini-3.6-flash on
-- 2026-11-25, the step 3 prompt does make this distinction correctly:
-- Windstream Communications LLC to each state entity answered y, while
-- Grande to RCN and Wave to Digital West answered n. Read this report as a
-- screen over the LLM's work, never as a verdict over it.
--
-- WHAT IT ANSWERS. boris 2026-11-25: "keep the sister brands separate".
-- Shared ownership is not shared plant. For every ISP name that recorded
-- pairings map to two or more BDC brands, this reports how much of their
-- wireline tract footprints coincide:
--
--   shared_tracts 0       separate networks. The pairing would attach one
--                         address space to ground it does not serve.
--   nested, high ratio    one brand's footprint sits inside the other's,
--                         which is what a rebrand or a legal-entity split
--                         looks like, and is safe.
--   partly overlapping    needs a look.
--
-- It reports and writes nothing. No pairing is created, deleted or altered.
--
-- INPUT   bdc_availability_tbl, bdc_carrier_tbl, carrier_alias_tbl
-- OUTPUT  reports only

\timing on
\pset pager off

-- Without this the precheck below raises and psql carries on, so the report
-- headings print and the output reads as a report that found nothing.
\set ON_ERROR_STOP on

SET work_mem = '256MB';

DO $precheck$
DECLARE
    missing text;
BEGIN
    SELECT string_agg(needed, ', ')
      INTO missing
    FROM (VALUES ('bdc_availability_tbl'), ('bdc_carrier_tbl'),
                 ('carrier_alias_tbl')) AS v(needed)
    WHERE to_regclass(v.needed) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was reported.', missing;
    END IF;

    SELECT string_agg(t || '.' || c, ', ')
      INTO missing
    FROM (VALUES ('bdc_availability_tbl', 'carrier_key'),
                 ('bdc_availability_tbl', 'technology'),
                 ('bdc_availability_tbl', 'tract_geoid'),
                 ('bdc_carrier_tbl', 'carrier_key'),
                 ('bdc_carrier_tbl', 'brand_name'),
                 ('carrier_alias_tbl', 'ipapi_side'),
                 ('carrier_alias_tbl', 'bdc_side'),
                 ('carrier_alias_tbl', 'status')) AS v(t, c)
    WHERE NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_name = v.t AND column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was reported.', missing;
    END IF;

    RAISE NOTICE 'precheck passed';
END
$precheck$;

-- The brands worth measuring: those named by a recorded pairing whose ISP
-- side maps to more than one brand. Only these have a merge to examine.
DROP TABLE IF EXISTS overlap_brand_tmp_tbl;
CREATE TEMP TABLE overlap_brand_tmp_tbl AS
WITH multi AS (
    SELECT ipapi_side
    FROM carrier_alias_tbl
    WHERE status IN ('confirmed', 'llm')
    GROUP BY 1
    HAVING count(DISTINCT bdc_side) > 1
)
SELECT DISTINCT a.bdc_side AS brand_name
FROM carrier_alias_tbl a
JOIN multi m ON m.ipapi_side = a.ipapi_side
WHERE a.status IN ('confirmed', 'llm');

ANALYZE overlap_brand_tmp_tbl;

\echo
\echo Brands named by a pairing whose ISP side maps to several brands.
\echo These are the only ones that need measuring.
\echo
SELECT count(*) AS brands_to_measure FROM overlap_brand_tmp_tbl;

-- The carrier_key values behind those brands. One brand can be filed by
-- several carrier_key rows, because the key is unique on
-- (frn, provider_id, brand_name) and a brand can be filed by more than one
-- legal entity. All of them belong to the brand.
DROP TABLE IF EXISTS overlap_key_tmp_tbl;
CREATE TEMP TABLE overlap_key_tmp_tbl AS
SELECT c.brand_name, c.carrier_key
FROM bdc_carrier_tbl c
JOIN overlap_brand_tmp_tbl b ON b.brand_name = c.brand_name;

CREATE INDEX overlap_key_tmp_ix ON overlap_key_tmp_tbl (carrier_key);
ANALYZE overlap_key_tmp_tbl;

\echo
\echo How many BDC filer rows those brands cover. A brand with zero is not a
\echo BDC brand name and will be reported as not measurable, not as disjoint.
\echo
SELECT count(DISTINCT brand_name) AS brands_found,
       count(*)                   AS carrier_key_rows
FROM overlap_key_tmp_tbl;

-- The tract set per brand, read through the (carrier_key, technology) index
-- rather than by aggregating the whole availability table.
-- Technologies 10, 40 and 50 are copper, cable and fibre to the premises.
-- Fixed wireless and satellite are excluded: a tract they cover says nothing
-- about where the brand has plant on the ground.
DROP TABLE IF EXISTS overlap_tract_tmp_tbl;
CREATE TEMP TABLE overlap_tract_tmp_tbl AS
SELECT k.brand_name, a.tract_geoid
FROM overlap_key_tmp_tbl k
JOIN bdc_availability_tbl a ON a.carrier_key = k.carrier_key
                           AND a.technology IN (10, 40, 50)
GROUP BY 1, 2;

CREATE INDEX overlap_tract_brand_ix ON overlap_tract_tmp_tbl (brand_name);
CREATE INDEX overlap_tract_geoid_ix ON overlap_tract_tmp_tbl (tract_geoid);
ANALYZE overlap_tract_tmp_tbl;

DROP TABLE IF EXISTS overlap_size_tmp_tbl;
CREATE TEMP TABLE overlap_size_tmp_tbl AS
SELECT brand_name, count(*) AS tracts
FROM overlap_tract_tmp_tbl
GROUP BY 1;

CREATE UNIQUE INDEX overlap_size_tmp_ix ON overlap_size_tmp_tbl (brand_name);
ANALYZE overlap_size_tmp_tbl;

\echo
\echo Wireline tract count per brand, largest first.
\echo
SELECT brand_name, tracts
FROM overlap_size_tmp_tbl
ORDER BY tracts DESC, brand_name;

\echo
\echo Every pair of brands that a recorded pairing joins through one ISP
\echo name, with the overlap of their wireline footprints. Worst first.
\echo A pair with shared_tracts 0 joins two networks that serve no common
\echo ground, which is the case to rule on.
\echo
DROP TABLE IF EXISTS overlap_pair_tmp_tbl;
CREATE TEMP TABLE overlap_pair_tmp_tbl AS
SELECT DISTINCT
       x.ipapi_side,
       least(x.bdc_side, y.bdc_side)    AS brand_a,
       greatest(x.bdc_side, y.bdc_side) AS brand_b
FROM carrier_alias_tbl x
JOIN carrier_alias_tbl y ON y.ipapi_side = x.ipapi_side
                        AND y.bdc_side <> x.bdc_side
                        AND y.status IN ('confirmed', 'llm')
WHERE x.status IN ('confirmed', 'llm');

ANALYZE overlap_pair_tmp_tbl;

SELECT p.ipapi_side,
       p.brand_a,
       p.brand_b,
       sa.tracts AS tracts_a,
       sb.tracts AS tracts_b,
       coalesce(ov.shared, 0) AS shared_tracts,
       CASE WHEN sa.tracts IS NULL OR sb.tracts IS NULL THEN NULL
            WHEN sa.tracts + sb.tracts - coalesce(ov.shared, 0) = 0 THEN NULL
            ELSE round(coalesce(ov.shared, 0)::numeric
                 / (sa.tracts + sb.tracts - coalesce(ov.shared, 0)), 4)
       END AS jaccard,
       CASE WHEN sa.tracts IS NULL OR sb.tracts IS NULL
                 THEN 'not measurable, one side is not a BDC wireline brand'
            WHEN coalesce(ov.shared, 0) = 0
                 THEN 'SEPARATE NETWORKS, no shared tract'
            WHEN coalesce(ov.shared, 0)::numeric / least(sa.tracts, sb.tracts) < 0.1
                 THEN 'almost separate'
            WHEN coalesce(ov.shared, 0)::numeric / least(sa.tracts, sb.tracts) > 0.9
                 THEN 'nested, consistent with a rebrand'
            ELSE 'partly overlapping'
       END AS reading
FROM overlap_pair_tmp_tbl p
LEFT JOIN overlap_size_tmp_tbl sa ON sa.brand_name = p.brand_a
LEFT JOIN overlap_size_tmp_tbl sb ON sb.brand_name = p.brand_b
LEFT JOIN LATERAL (
    SELECT count(*) AS shared
    FROM overlap_tract_tmp_tbl ta
    JOIN overlap_tract_tmp_tbl tb ON tb.tract_geoid = ta.tract_geoid
                                 AND tb.brand_name = p.brand_b
    WHERE ta.brand_name = p.brand_a
) ov ON true
ORDER BY coalesce(ov.shared, 0) ASC,
         coalesce(sa.tracts, 0) + coalesce(sb.tracts, 0) DESC;

\echo
\echo Tally of those readings.
\echo
SELECT CASE WHEN sa.tracts IS NULL OR sb.tracts IS NULL THEN 'not measurable'
            WHEN coalesce(ov.shared, 0) = 0 THEN 'separate networks'
            WHEN coalesce(ov.shared, 0)::numeric / least(sa.tracts, sb.tracts) < 0.1
                 THEN 'almost separate'
            WHEN coalesce(ov.shared, 0)::numeric / least(sa.tracts, sb.tracts) > 0.9
                 THEN 'nested, looks like a rebrand'
            ELSE 'partly overlapping'
       END AS reading,
       count(*) AS brand_pairs
FROM overlap_pair_tmp_tbl p
LEFT JOIN overlap_size_tmp_tbl sa ON sa.brand_name = p.brand_a
LEFT JOIN overlap_size_tmp_tbl sb ON sb.brand_name = p.brand_b
LEFT JOIN LATERAL (
    SELECT count(*) AS shared
    FROM overlap_tract_tmp_tbl ta
    JOIN overlap_tract_tmp_tbl tb ON tb.tract_geoid = ta.tract_geoid
                                 AND tb.brand_name = p.brand_b
    WHERE ta.brand_name = p.brand_a
) ov ON true
GROUP BY 1
ORDER BY 2 DESC;

\echo
\echo Nothing was written. Every pairing is recorded exactly as it was.
\echo

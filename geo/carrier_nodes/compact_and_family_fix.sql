\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- TWO MATCHER CHANGES THAT MUST LAND TOGETHER. 2026-11-28.
--
-- CHANGE ONE: the dotted legal suffix. carrier_name_compact drops a legal
-- suffix only when the suffix is ONE WORD. carrier_name_words splits on every
-- run of non-alphanumerics, so 'L.L.C.' becomes the three words l, l, c, none
-- of which is in the exclusion list, and they are concatenated straight back
-- into the key as llc. Two spellings of one company therefore produce two
-- keys, and both tier 1 and carrier_alias_tbl are keyed on that value.
--
-- The fix removes periods BEFORE the words are split. This is narrower than
-- it looks: compact joins the surviving words with no separator, so for any
-- word that is not a legal suffix the result is byte identical. The only rows
-- that can change are those where period-separated pieces glue together into
-- a word that IS in the exclusion list. Statement 3 PRINTS every such change
-- across all four key tables so the collateral is on the screen, including
-- the awkward case where something like 'C.O.' collapses to the excluded
-- word co.
--
-- CHANGE TWO: carrier_name_tier cannot see brand families. Boris asked
-- whether the ASN matcher needs to. It does. Comcast reaches Xfinity today
-- only through a hand-recorded carrier_alias_tbl row; when a BDC refresh
-- introduces a spelling nobody recorded, tier 1 fails on key equality and
-- tier 2 finds no row, so the ASN gets no candidate at all. That is his
-- "fails with each update". A family arm resolves it without a new row.
--
-- WHY TOGETHER. Every key in carrier_alias_tbl, carrier_universe_tbl,
-- registrant_key_tbl and brand_key_tbl is computed by carrier_name_compact.
-- Changing the function strands those keys until they are recomputed, and
-- the regression gate reads the alias table through tier 2. So the function
-- change, the key recomputation, the family arm and ONE gate run belong in a
-- single transaction of thought. Doing the LLM pairing work first would write
-- new rows in the old key shape.
--
-- WHAT PROTECTS THIS. Three gates, all pre-existing, all run at the end and
-- all BLOCKING: carrier_name_regression_tbl (Boris's 54 accept and reject
-- cases), carrier_family_gate_tbl (14 cases) and carrier_exclusion_gate_tbl
-- (10 cases). If a family arm would readmit a pair he has rejected, the run
-- raises and nothing is left half changed, because every write below is
-- inside an explicit transaction.
-- ---------------------------------------------------------------------------

BEGIN;

\echo
\echo ===========================================================
\echo STATEMENT 1 of 7. BLOCKING PRECHECK. EXPECT UNDER ONE SECOND.
\echo
\echo The last check is the one that matters most: carrier_name_compact is
\echo declared IMMUTABLE, so if any index were built on an expression using
\echo it, replacing the function would silently leave that index wrong. This
\echo refuses to proceed in that case rather than discovering it later.
\echo ===========================================================
\echo
DO $precheck$
DECLARE missing text; bad_idx text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('carrier_alias_tbl'), ('carrier_universe_tbl'),
                 ('registrant_key_tbl'), ('brand_key_tbl'),
                 ('carrier_name_regression_tbl'), ('carrier_family_gate_tbl'),
                 ('carrier_exclusion_gate_tbl'), ('carrier_family_name_tbl'),
                 ('carrier_family_exclusion_tbl'), ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these tables are missing: %. Nothing was changed.', missing;
    END IF;

    SELECT string_agg(f, ', ') INTO missing
    FROM (VALUES ('carrier_name_compact(text)'), ('carrier_name_words(text)'),
                 ('carrier_name_tier(text,text)'),
                 ('carrier_keys_are_recorded(text,text)'),
                 ('carrier_keys_are_unrelated(text,text)'),
                 ('carrier_name_is_state_government(text)'),
                 ('carrier_name_tokens_strict(text)'),
                 ('carrier_same_family(text,text)'),
                 ('carrier_family_of(text)')) AS v(f)
    WHERE to_regprocedure(v.f) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these functions are missing: %. Nothing was changed.', missing;
    END IF;

    SELECT string_agg(indexname || ' on ' || tablename, ', ') INTO bad_idx
    FROM pg_indexes
    WHERE schemaname = 'public'
      AND indexdef LIKE '%carrier_name_compact%';
    IF bad_idx IS NOT NULL THEN
        RAISE EXCEPTION
          'these indexes are built on carrier_name_compact and would be silently corrupted by replacing it: %. Nothing was changed. Drop them, rerun this file, then recreate them.',
          bad_idx;
    END IF;

    RAISE NOTICE 'precheck passed, no expression index depends on the function';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 7. Back up the four key tables. EXPECT UNDER FIVE
\echo SECONDS. Nothing is dropped; each backup is a fresh copy.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS carrier_alias_before_compact_tbl;
CREATE TABLE carrier_alias_before_compact_tbl AS
SELECT * FROM carrier_alias_tbl;

DROP TABLE IF EXISTS carrier_universe_before_compact_tbl;
CREATE TABLE carrier_universe_before_compact_tbl AS
SELECT * FROM carrier_universe_tbl;

DROP TABLE IF EXISTS registrant_key_before_compact_tbl;
CREATE TABLE registrant_key_before_compact_tbl AS
SELECT * FROM registrant_key_tbl;

DROP TABLE IF EXISTS brand_key_before_compact_tbl;
CREATE TABLE brand_key_before_compact_tbl AS
SELECT * FROM brand_key_tbl;

SELECT 'carrier_alias_tbl' AS t, count(*) AS rows FROM carrier_alias_tbl
UNION ALL SELECT 'carrier_universe_tbl', count(*) FROM carrier_universe_tbl
UNION ALL SELECT 'registrant_key_tbl', count(*) FROM registrant_key_tbl
UNION ALL SELECT 'brand_key_tbl', count(*) FROM brand_key_tbl
ORDER BY t;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 7. Replace the function, then PRINT THE BLAST RADIUS:
\echo every stored name whose key changes. EXPECT UNDER TEN SECONDS.
\echo
\echo Read the collateral table. A row where new_key lost a real word rather
\echo than a legal suffix is a regression and I will narrow the fix.
\echo ===========================================================
\echo
CREATE OR REPLACE FUNCTION carrier_name_compact(raw text)
RETURNS text AS $fn$
SELECT nullif(
  (SELECT coalesce(string_agg(w, '' ORDER BY ord), '')
   FROM unnest(carrier_name_words(replace(coalesce(raw, ''), '.', '')))
        WITH ORDINALITY AS t(w, ord)
   WHERE w <> ALL (ARRAY['inc','llc','lllp','llp','lp','ltd','limited',
                         'corp','corporation','co','company','plc','pllc',
                         'incorporated'])),
  '');
$fn$ LANGUAGE sql IMMUTABLE;

\echo
\echo How many stored keys change, per table.
\echo
SELECT 'carrier_alias_tbl.ipapi_key' AS which,
       count(*) FILTER (WHERE carrier_name_compact(ipapi_side)
                            IS DISTINCT FROM ipapi_key) AS keys_changing,
       count(*) AS rows
FROM carrier_alias_before_compact_tbl
UNION ALL
SELECT 'carrier_alias_tbl.bdc_key',
       count(*) FILTER (WHERE carrier_name_compact(bdc_side)
                            IS DISTINCT FROM bdc_key), count(*)
FROM carrier_alias_before_compact_tbl
UNION ALL
SELECT 'carrier_universe_tbl.name_key',
       count(*) FILTER (WHERE carrier_name_compact(name)
                            IS DISTINCT FROM name_key), count(*)
FROM carrier_universe_before_compact_tbl
UNION ALL
SELECT 'registrant_key_tbl.reg_key',
       count(*) FILTER (WHERE carrier_name_compact(registrant)
                            IS DISTINCT FROM reg_key), count(*)
FROM registrant_key_before_compact_tbl
UNION ALL
SELECT 'brand_key_tbl.brand_key',
       count(*) FILTER (WHERE carrier_name_compact(brand_name)
                            IS DISTINCT FROM brand_key), count(*)
FROM brand_key_before_compact_tbl
ORDER BY which;

\echo
\echo THE COLLATERAL. Every changing name, old key against new.
\echo
SELECT 'registrant' AS side, registrant AS name, reg_key AS old_key,
       carrier_name_compact(registrant) AS new_key
FROM registrant_key_before_compact_tbl
WHERE carrier_name_compact(registrant) IS DISTINCT FROM reg_key
UNION ALL
SELECT 'bdc brand', brand_name, brand_key, carrier_name_compact(brand_name)
FROM brand_key_before_compact_tbl
WHERE carrier_name_compact(brand_name) IS DISTINCT FROM brand_key
UNION ALL
SELECT 'universe', name, name_key, carrier_name_compact(name)
FROM carrier_universe_before_compact_tbl
WHERE carrier_name_compact(name) IS DISTINCT FROM name_key
UNION ALL
SELECT 'alias ipapi side', ipapi_side, ipapi_key,
       carrier_name_compact(ipapi_side)
FROM carrier_alias_before_compact_tbl
WHERE carrier_name_compact(ipapi_side) IS DISTINCT FROM ipapi_key
UNION ALL
SELECT 'alias bdc side', bdc_side, bdc_key, carrier_name_compact(bdc_side)
FROM carrier_alias_before_compact_tbl
WHERE carrier_name_compact(bdc_side) IS DISTINCT FROM bdc_key
ORDER BY side, name
LIMIT 60;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 7. Recompute every stored key from its stored name.
\echo EXPECT UNDER TEN SECONDS.
\echo ===========================================================
\echo
UPDATE carrier_alias_tbl
SET ipapi_key = carrier_name_compact(ipapi_side),
    bdc_key   = carrier_name_compact(bdc_side)
WHERE carrier_name_compact(ipapi_side) IS DISTINCT FROM ipapi_key
   OR carrier_name_compact(bdc_side)   IS DISTINCT FROM bdc_key;

UPDATE carrier_universe_tbl
SET name_key = carrier_name_compact(name)
WHERE carrier_name_compact(name) IS DISTINCT FROM name_key;

UPDATE registrant_key_tbl
SET reg_key = carrier_name_compact(registrant)
WHERE carrier_name_compact(registrant) IS DISTINCT FROM reg_key;

UPDATE brand_key_tbl
SET brand_key = carrier_name_compact(brand_name)
WHERE carrier_name_compact(brand_name) IS DISTINCT FROM brand_key;

ANALYZE carrier_alias_tbl;
ANALYZE carrier_universe_tbl;
ANALYZE registrant_key_tbl;
ANALYZE brand_key_tbl;

\echo
\echo Any stored key still disagreeing with its name. MUST be zero.
\echo
SELECT (SELECT count(*) FROM carrier_alias_tbl
        WHERE carrier_name_compact(ipapi_side) IS DISTINCT FROM ipapi_key
           OR carrier_name_compact(bdc_side) IS DISTINCT FROM bdc_key)
         AS alias_stale,
       (SELECT count(*) FROM carrier_universe_tbl
        WHERE carrier_name_compact(name) IS DISTINCT FROM name_key)
         AS universe_stale,
       (SELECT count(*) FROM registrant_key_tbl
        WHERE carrier_name_compact(registrant) IS DISTINCT FROM reg_key)
         AS registrant_stale,
       (SELECT count(*) FROM brand_key_tbl
        WHERE carrier_name_compact(brand_name) IS DISTINCT FROM brand_key)
         AS brand_stale;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 7. Give carrier_name_tier a family arm, so the ASN
\echo matcher resolves a new spelling without a hand-recorded row. EXPECT
\echo UNDER ONE SECOND.
\echo
\echo The arm sits AFTER the unrelated ruling, the state government test and
\echo complete key equality, and it scores 2, the same as a pairing you
\echo recorded, because a family IS a pairing you recorded. A shared token
\echo stays tier 3 and stays unoffered.
\echo ===========================================================
\echo
CREATE OR REPLACE FUNCTION carrier_name_tier(a text, b text)
RETURNS integer AS $fn$
SELECT CASE
  WHEN t.ca IS NULL OR t.cb IS NULL                                 THEN 0
  WHEN carrier_keys_are_unrelated(t.ca, t.cb)                       THEN 0
  WHEN carrier_name_is_state_government(a)
    OR carrier_name_is_state_government(b)                          THEN 0
  WHEN t.ca = t.cb                                                  THEN 1
  WHEN carrier_keys_are_recorded(t.ca, t.cb)                        THEN 2
  WHEN carrier_same_family(a, b)                                    THEN 2
  WHEN cardinality(ARRAY(SELECT unnest(t.ta)
                         INTERSECT SELECT unnest(t.tb))) > 0        THEN 3
  ELSE 0 END
FROM (SELECT carrier_name_tokens_strict(a) AS ta,
             carrier_name_tokens_strict(b) AS tb,
             carrier_name_compact(a)       AS ca,
             carrier_name_compact(b)       AS cb) t;
$fn$ LANGUAGE sql STABLE;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 7. Record the four carriers you named, with the keys the
\echo NEW function produces. EXPECT UNDER ONE SECOND.
\echo
\echo The BDC brand on each right hand side is taken from your own run output,
\echo not from my recollection: provider 130623 Hotwire Communications,
\echo 131060 Blue Stream, 300171 Visionary Broadband, 220031 GigabitNow.
\echo ===========================================================
\echo
INSERT INTO carrier_alias_tbl
       (ipapi_side, bdc_side, ipapi_key, bdc_key, status, note)
SELECT v.ipapi_side, v.bdc_side,
       carrier_name_compact(v.ipapi_side), carrier_name_compact(v.bdc_side),
       'confirmed', v.note
FROM (VALUES
 ('Hotwire Communications, Ltd.',          'Hotwire Communications',
  'boris 2026-11-28: FCC filing name, provider 130623. Often filed as the limited partnership rather than Hotwire.'),
 ('Hotwire Communications, LLC',           'Hotwire Communications',
  'boris 2026-11-28: FCC filing name, provider 130623.'),
 ('ITS Telecommunications Systems, LLC',   'Blue Stream',
  'boris 2026-11-28: regulated telecom subsidiary d/b/a Blue Stream Fiber, FRN 0018528893.'),
 ('Advanced Cable Communications',         'Blue Stream',
  'boris 2026-11-28: former corporate name of Blue Stream Fiber.'),
 ('Visionary Communications, Inc.',        'Visionary Broadband',
  'boris 2026-11-28: FCC filing name, provider 300171, FRNs 0018092593, 0007216682, 0023083553.'),
 ('Visionary Communications, LLC',         'Visionary Broadband',
  'boris 2026-11-28: FCC filing name, provider 300171.'),
 ('IsoFusion, Inc.',                       'GigabitNow',
  'boris 2026-11-28: GigabitNow is a wholly owned subsidiary and consumer brand of IsoFusion, Inc., provider 220031.')
) AS v(ipapi_side, bdc_side, note)
WHERE carrier_name_compact(v.ipapi_side) IS NOT NULL
  AND carrier_name_compact(v.bdc_side) IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM carrier_alias_tbl x
                  WHERE x.ipapi_key = carrier_name_compact(v.ipapi_side)
                    AND x.bdc_key   = carrier_name_compact(v.bdc_side));

SELECT ipapi_side, bdc_side, ipapi_key, bdc_key, status
FROM carrier_alias_tbl
WHERE note LIKE 'boris 2026-11-28%'
ORDER BY bdc_side, ipapi_side;

\echo
\echo Does each of those BDC side names actually exist as a brand. A false
\echo here means the pairing points at nothing and the ASN still will not map.
\echo
SELECT v.bdc_side,
       EXISTS (SELECT 1 FROM bdc_carrier_tbl b
               WHERE carrier_name_compact(b.brand_name)
                   = carrier_name_compact(v.bdc_side)) AS brand_exists,
       (SELECT min(b.provider_id) FROM bdc_carrier_tbl b
        WHERE carrier_name_compact(b.brand_name)
            = carrier_name_compact(v.bdc_side)) AS provider_id
FROM (VALUES ('Hotwire Communications'), ('Blue Stream'),
             ('Visionary Broadband'), ('GigabitNow')) AS v(bdc_side)
ORDER BY v.bdc_side;


\echo
\echo ===========================================================
\echo STATEMENT 7 of 7. ALL THREE GATES. EXPECT UNDER THIRTY SECONDS.
\echo Any FAIL prints in full and then ROLLS BACK every change above, because
\echo this whole file runs in one transaction.
\echo
\echo THE COMPLETION SIGNAL is the word COMMIT followed by your shell prompt.
\echo ===========================================================
\echo
SELECT must, count(*) AS cases,
       count(*) FILTER (WHERE carrier_name_tier(ipapi_side, bdc_side) = 1) AS complete_match,
       count(*) FILTER (WHERE carrier_name_tier(ipapi_side, bdc_side) = 2) AS your_pairing,
       count(*) FILTER (WHERE carrier_name_tier(ipapi_side, bdc_side) = 3) AS partial_not_a_match,
       count(*) FILTER (WHERE carrier_name_tier(ipapi_side, bdc_side) = 0) AS nothing
FROM carrier_name_regression_tbl
GROUP BY must ORDER BY must;

\echo
\echo Every regression case that FAILS. Must be empty.
\echo
SELECT must, ipapi_side, bdc_side,
       carrier_name_tier(ipapi_side, bdc_side) AS tier,
       carrier_family_of(ipapi_side) AS family_a,
       carrier_family_of(bdc_side) AS family_b,
       source
FROM carrier_name_regression_tbl
WHERE NOT ((must = 'accept_complete' AND carrier_name_tier(ipapi_side, bdc_side) = 1)
        OR (must = 'accept_recorded' AND carrier_name_tier(ipapi_side, bdc_side) = 2)
        OR (must = 'reject'          AND carrier_name_tier(ipapi_side, bdc_side) NOT IN (1,2))
        OR (must = 'needs_pairing'   AND carrier_name_tier(ipapi_side, bdc_side) NOT IN (1,2)))
ORDER BY must, ipapi_side;

DO $gate$
DECLARE r integer; f integer; e integer;
BEGIN
    SELECT count(*) INTO r FROM carrier_name_regression_tbl
    WHERE NOT ((must = 'accept_complete' AND carrier_name_tier(ipapi_side, bdc_side) = 1)
            OR (must = 'accept_recorded' AND carrier_name_tier(ipapi_side, bdc_side) = 2)
            OR (must = 'reject'          AND carrier_name_tier(ipapi_side, bdc_side) NOT IN (1,2))
            OR (must = 'needs_pairing'   AND carrier_name_tier(ipapi_side, bdc_side) NOT IN (1,2)));

    SELECT count(*) INTO f FROM carrier_family_gate_tbl g
    WHERE NOT ((g.must = 'same'   AND carrier_same_family(g.name_a, g.name_b))
            OR (g.must = 'differ' AND NOT carrier_same_family(g.name_a, g.name_b)));

    SELECT count(*) INTO e FROM carrier_exclusion_gate_tbl g
    WHERE carrier_family_of(g.name) IS DISTINCT FROM g.want_family;

    IF r > 0 OR f > 0 OR e > 0 THEN
        RAISE EXCEPTION
          'GATES FAILED: % name regression cases, % family cases, % exclusion cases. The failing regression rows are listed above. Everything in this file is being rolled back.',
          r, f, e;
    END IF;
    RAISE NOTICE 'all three gates pass: name regression, family, exclusion';
END
$gate$;

COMMIT;

-- ---------------------------------------------------------------------------
-- RUN 1 FAILED, 2026-11-28, and the failure was correct behaviour.
--
--   ERROR: duplicate key value violates unique constraint
--          "carrier_universe_tbl_pkey"
--   DETAIL: Key (name_key, source)=(cimarrontelephone, bdc.brand_name)
--           already exists.
--
-- The whole file is one transaction, so nothing was changed. The cause is
-- that the fix MERGES keys that used to be distinct: 'Cimarron Telephone
-- Company, L.L.C.' now compacts to cimarrontelephone, which already exists
-- under that source from the undotted spelling. That is the fix working, but
-- carrier_universe_tbl is keyed on (name_key, source) and carrier_alias_tbl
-- on (ipapi_key, bdc_key), so a merge needs the surplus rows removed first.
--
-- Superseded by compact_and_family_fix2.sql, which resolves collisions
-- before updating, reports every collapsing group, prefers a confirmed alias
-- row over an llm or proposed one when two collapse, and drops any row whose
-- new key would be NULL because a name made entirely of legal suffixes
-- identifies nothing.
--
-- MEASURED COLLATERAL, run 1: 50 keys change. 47 are legal suffix removals.
-- Three are not, and they are the case I said I would narrow if it appeared:
-- 'Tel.Co.' glues to telco rather than splitting into tel and co, and since
-- co is an excluded suffix the OLD key was the more faithful one. Checked
-- against BDC, which spells these out as Telephone Company, so neither the
-- old nor the new key matches anything and the regression is inert.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- RUN 2 HUNG, 2026-11-28, and the cause was my own cross product.
--
-- Statement 5's DELETE was a correlated subquery with carrier_name_compact on
-- BOTH sides:
--   WHERE u.ctid <> (SELECT min(v.ctid) FROM carrier_universe_tbl v
--                    WHERE v.source = u.source
--                      AND carrier_name_compact(v.name)
--                        = carrier_name_compact(u.name))
-- The inner scan runs once per outer row, so 9,795 x 9,795 is about 96
-- million calls to a function that does regexp_replace, unnest and
-- string_agg. Tens of minutes.
--
-- This repeats a lesson already in these notes: the registrant scoring was
-- rewritten to use key JOINS rather than carrier_name_tier across a cross
-- product, 3,432 function calls instead of 2.27 million. The rule is to
-- materialise the computed key ONCE PER ROW and then join on it.
--
-- Superseded by compact_and_family_fix3.sql, which precomputes the new key
-- into a temp table keyed on the existing primary key and deletes with a
-- row_number window: 9,795 calls instead of 96 million. It also stops using
-- ctid as a row identity, since ctid is only stable while nothing updates
-- the row, and uses the real primary keys instead.
--
-- MEASURED, run 2: exactly one collision in carrier_universe_tbl,
-- cimarrontelephone under bdc.brand_name, from 'Cimarron Telephone Company'
-- and 'Cimarron Telephone Company, L.L.C.'. The only unique indexes on the
-- four key tables are carrier_universe_tbl_pkey (name_key, source) and
-- carrier_alias_tbl_pkey (ipapi_key, bdc_key), so registrant_key_tbl and
-- brand_key_tbl need no dedupe. No name compacts to NULL under the new rule.
-- ---------------------------------------------------------------------------

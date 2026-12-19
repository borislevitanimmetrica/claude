\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- BRAND FAMILIES. Boris, 2026-11-27:
--   "Resolve either Comcast* or Xfinity* to either Comcast* or Xfinity*. Do
--    the same to the other residential carriers that use a different brand
--    name from the company name: Charter* or Spectrum* to either of those,
--    Cablevision Systems Corp.* or Optimum* or Suddenlink* or Altice* to any
--    of those, RCN* or Astound* to either of those. This is important.
--    Otherwise the entire ITDK-BDC subsystem will fail with each update."
--
-- WHY THIS MATCHES RAW NAMES AND NOT COMPACT KEYS. carrier_name_compact has a
-- defect: it drops a legal suffix only when the suffix is ONE WORD, so
-- 'L.L.C.' survives into the key as llc and two spellings of one company
-- produce two keys. Every family test here runs through carrier_name_padded
-- on the raw name, so the family answer is IMMUNE to that defect and
-- "Comcast must always be reliably resolved" holds whether or not the key
-- function is ever fixed. The key fix is still owed; it is not a prerequisite.
--
-- WHY PREFIX AND NOT PRESENCE, FOR THE NEW FAMILIES. The * in his notation is
-- load-bearing and his own regression table proves it. Lines 435 and 436 of
-- carrier_asn_match.sql:
--     ('Spectrum','Red Spectrum Communications LLC','reject','boris: unrelated')
--     ('Spectrum','Sonic Spectrum Inc','reject','boris: unrelated')
-- Both are caught by a presence test and neither by a prefix test. So the
-- new marks are prefix mode, and statement 2 GATES on those two names still
-- resolving to no family. Comcast, Uniti, Buckeye and C Spire stay in
-- presence mode, which is what he ruled earlier that same day.
--
-- WHAT THIS REPLACES. registrant_carrier_fix.sql decided carrier status and
-- carrier_trademark.sql then patched the result with an UPDATE. A patch does
-- not survive a rebuild, which is his objection. The scoring here READS the
-- family and mark tables, so the decision is part of the rule.
--
-- HOW THE RECONSTRUCTION IS PROVED. I do not have his
-- registrant_carrier_fix.sql source, only its run output, so statements 4a
-- and 4b rebuild the scoring from the eight column names and five basis
-- labels that output showed, then DIFF the result against the pre-trademark
-- backup. Any registrant whose decision changed for a reason OTHER than the
-- family or mark arm is printed and then BLOCKS the swap. If the gate passes,
-- the reconstruction reproduces his scoring exactly on 894 rows.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('registrant_carrier_tbl'),
                 ('registrant_carrier_before_trademark_tbl'),
                 ('registrant_key_tbl'), ('brand_key_tbl'),
                 ('node_registrant_tbl'), ('node_asn_wide_tbl'),
                 ('carrier_alias_tbl'), ('carrier_trademark_tbl'),
                 ('carrier_registrant_ruling_tbl'),
                 ('asn_bdc_brand_map_tbl'), ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these tables are missing: %. Run carrier_trademark.sql first. Nothing was built.',
          missing;
    END IF;

    SELECT string_agg(f, ', ') INTO missing
    FROM (VALUES ('carrier_name_padded(text)'),
                 ('carrier_name_compact(text)'),
                 ('carrier_name_in_universe(text)')) AS v(f)
    WHERE to_regprocedure(v.f) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these functions are missing: %. Nothing was built.', missing;
    END IF;

    SELECT string_agg(v.tbl || '.' || v.col, ', ') INTO missing
    FROM (VALUES ('registrant_key_tbl','reg_key'),
                 ('brand_key_tbl','brand_key'),
                 ('brand_key_tbl','brand_name'),
                 ('registrant_carrier_before_trademark_tbl','basis'),
                 ('registrant_carrier_before_trademark_tbl','is_carrier'),
                 ('asn_bdc_brand_map_tbl','bdc_brand_name'),
                 ('node_asn_wide_tbl','origin_asn')) AS v(tbl, col)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns c
                      WHERE c.table_schema = 'public'
                        AND c.table_name = v.tbl AND c.column_name = v.col);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Nothing was built.', missing;
    END IF;

    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 8. The family tables. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS carrier_family_tbl (
    family   text PRIMARY KEY,
    note     text NOT NULL,
    ruled_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE IF NOT EXISTS carrier_family_name_tbl (
    family     text NOT NULL REFERENCES carrier_family_tbl (family),
    mark       text NOT NULL,
    match_mode text NOT NULL CHECK (match_mode IN ('prefix', 'presence')),
    note       text NOT NULL,
    PRIMARY KEY (family, mark));

COMMENT ON TABLE carrier_family_name_tbl IS
'Names that mean the same company. prefix mode matches only at the start of the name, which is what keeps Red Spectrum Communications and Sonic Spectrum out of the Charter family. presence mode matches anywhere and is reserved for marks Boris called dispositive on presence.';

INSERT INTO carrier_family_tbl (family, note)
SELECT v.family, v.note FROM (VALUES
 ('Comcast', 'boris 2026-11-27: Comcast and Xfinity resolve to each other'),
 ('Charter', 'boris 2026-11-27: Charter and Spectrum resolve to each other'),
 ('Altice',  'boris 2026-11-27: Cablevision Systems Corp, Optimum, Suddenlink and Altice all resolve to each other'),
 ('Astound', 'boris 2026-11-27: RCN and Astound resolve to each other')
) AS v(family, note)
WHERE NOT EXISTS (SELECT 1 FROM carrier_family_tbl k WHERE k.family = v.family);

INSERT INTO carrier_family_name_tbl (family, mark, match_mode, note)
SELECT v.family, v.mark, v.mode, v.note FROM (VALUES
 ('Comcast', 'Comcast',   'presence', 'boris 2026-11-27: presence is dispositive'),
 ('Comcast', 'Xfinity',   'presence', 'the consumer brand, same company'),
 ('Charter', 'Charter',   'prefix',   'prefix only'),
 ('Charter', 'Spectrum',  'prefix',   'prefix ONLY. His regression table rejects Red Spectrum Communications LLC and Sonic Spectrum Inc, which presence mode would wrongly catch'),
 ('Altice',  'Altice',    'prefix',   'prefix only'),
 ('Altice',  'Optimum',   'prefix',   'prefix only. Optimum is an ordinary word'),
 ('Altice',  'Suddenlink','prefix',   'prefix only'),
 ('Altice',  'Cablevision Systems', 'prefix', 'prefix only. Written without the legal suffix so Corp and Corp. both match'),
 ('Astound', 'Astound',   'prefix',   'prefix only'),
 ('Astound', 'RCN',       'prefix',   'prefix only')
) AS v(family, mark, mode, note)
WHERE NOT EXISTS (SELECT 1 FROM carrier_family_name_tbl k
                  WHERE k.family = v.family AND k.mark = v.mark);

-- The family of a name, or NULL. The longest mark wins so that
-- 'Cablevision Systems' beats a shorter competing mark deterministically.
CREATE OR REPLACE FUNCTION carrier_family_of(raw text)
RETURNS text AS $fn$
SELECT f.family
FROM carrier_family_name_tbl f
WHERE CASE WHEN f.match_mode = 'prefix'
      THEN strpos(carrier_name_padded(raw), carrier_name_padded(f.mark)) = 1
      ELSE strpos(carrier_name_padded(raw), carrier_name_padded(f.mark)) > 0
      END
ORDER BY length(f.mark) DESC, f.family
LIMIT 1;
$fn$ LANGUAGE sql STABLE;

-- THE PREDICATE THE ITDK-BDC SUBSYSTEM NEEDS. Two names are the same company
-- when they land in the same family. NULL is not a family, so two unknown
-- names never agree through this route.
CREATE OR REPLACE FUNCTION carrier_same_family(a text, b text)
RETURNS boolean AS $fn$
SELECT carrier_family_of(a) IS NOT NULL
   AND carrier_family_of(a) = carrier_family_of(b);
$fn$ LANGUAGE sql STABLE;

-- Boris 2026-11-27: "A match on only Buckeye will probably work." Buckeye
-- Cablevision has no BDC brand under that name, and the brand in the data is
-- almost certainly Buckeye Broadband, which the two-word mark cannot reach.
-- Statement 3 prints every name the bare mark catches.
DELETE FROM carrier_trademark_tbl WHERE mark = 'Buckeye Cablevision';

INSERT INTO carrier_trademark_tbl (mark, bdc_brand_name, note)
SELECT 'Buckeye', NULL,
       'boris 2026-11-27: a match on only Buckeye will probably work. Replaced the two-word mark, which could not reach the BDC brand.'
WHERE NOT EXISTS (SELECT 1 FROM carrier_trademark_tbl k WHERE k.mark = 'Buckeye');

SELECT f.family, f.mark, f.match_mode
FROM carrier_family_name_tbl f ORDER BY f.family, f.mark;

\echo
\echo The single-company marks, which stay in presence mode as you ruled.
\echo
SELECT mark, bdc_brand_name FROM carrier_trademark_tbl ORDER BY mark;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 8. THE FAMILY GATE. Each case is a name pair or a name
\echo whose family is asserted. A FAIL row prints and then BLOCKS the swap
\echo further down. EXPECT UNDER ONE SECOND.
\echo
\echo The two Red Spectrum and Sonic Spectrum cases are copied from his own
\echo reject rulings at carrier_asn_match.sql lines 435 and 436. They are the
\echo reason the new marks are prefix mode, so they are asserted rather than
\echo described.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS carrier_family_gate_tbl;
CREATE TABLE carrier_family_gate_tbl (
    name_a text, name_b text, must text, why text);

INSERT INTO carrier_family_gate_tbl VALUES
 ('Comcast IP Services, L.L.C.',  'Xfinity',            'same',   'the 50-node name he asked about, and the defective key must not matter'),
 ('Comcast Cable Communications Holdings, Inc', 'Xfinity', 'same', 'the 39-node name'),
 ('Comcast Cable Communications, IP Services',  'Xfinity', 'same', 'the 6-node name'),
 ('Comcast Cable Communications, LLC', 'Comcast IP Services, L.L.C.', 'same', 'two spellings of one company agree with each other'),
 ('Charter Communications LLC',   'Spectrum',           'same',   'his confirmed pairing, now by family'),
 ('Cablevision Systems Corp.',    'Optimum',            'same',   'as he listed it, with the dotted legal suffix'),
 ('Cablevision Systems Corp',     'Suddenlink',         'same',   'and without it'),
 ('Altice USA',                   'Optimum',            'same',   'as he listed it'),
 ('RCN',                          'Astound Broadband',  'same',   'as he listed it'),
 ('Red Spectrum Communications LLC', 'Spectrum',         'differ', 'HIS REJECT, carrier_asn_match.sql line 435. Presence mode would wrongly join these'),
 ('Sonic Spectrum Inc',           'Spectrum',           'differ', 'HIS REJECT, carrier_asn_match.sql line 436'),
 ('Comcast Cable Communications, LLC', 'Spectrum',       'differ', 'two real but DIFFERENT carriers must not share a family'),
 ('RCN',                          'Optimum',            'differ', 'different families'),
 ('Cogent Communications, LLC',   'Xfinity',            'differ', 'a name in no family never agrees');

SELECT g.must, g.name_a, g.name_b,
       carrier_family_of(g.name_a) AS family_a,
       carrier_family_of(g.name_b) AS family_b,
       CASE WHEN g.must = 'same'
                 AND carrier_same_family(g.name_a, g.name_b)       THEN 'pass'
            WHEN g.must = 'differ'
                 AND NOT carrier_same_family(g.name_a, g.name_b)   THEN 'pass'
            ELSE 'FAIL' END AS result,
       g.why
FROM carrier_family_gate_tbl g
ORDER BY result, g.must, g.name_a;

DO $gate$
DECLARE bad integer;
BEGIN
    SELECT count(*) INTO bad FROM carrier_family_gate_tbl g
    WHERE NOT ((g.must = 'same'   AND carrier_same_family(g.name_a, g.name_b))
            OR (g.must = 'differ' AND NOT carrier_same_family(g.name_a, g.name_b)));
    IF bad > 0 THEN
        RAISE EXCEPTION
          '% family gate cases FAIL, listed above. Nothing was changed.', bad;
    END IF;
    RAISE NOTICE 'family gate passed, all cases';
END
$gate$;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 8. EVERY NAME THE FAMILIES CATCH, in your registrant
\echo data and in your BDC brands. EXPECT UNDER FIVE SECONDS. Read this. An
\echo over-catch here is a wrong family and I remove the mark.
\echo ===========================================================
\echo
SELECT carrier_family_of(r.registrant) AS family, 'registrant' AS side,
       r.registrant AS name, count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE carrier_family_of(r.registrant) IS NOT NULL
GROUP BY 1, 3
UNION ALL
SELECT carrier_family_of(b.brand_name), 'bdc brand',
       b.brand_name, count(DISTINCT b.provider_id)
FROM bdc_carrier_tbl b
WHERE carrier_family_of(b.brand_name) IS NOT NULL
GROUP BY 1, 3
ORDER BY family, side, nodes DESC, name;

\echo
\echo And every name the single-company marks catch, which is where the
\echo widened Buckeye shows its effect. A BDC brand row here means the mark
\echo now reaches plant, which the two-word version did not.
\echo
SELECT t.mark, 'registrant' AS side, r.registrant AS name,
       count(DISTINCT n.node_ip) AS nodes
FROM carrier_trademark_tbl t
JOIN registrant_carrier_tbl r
  ON strpos(carrier_name_padded(r.registrant),
            carrier_name_padded(t.mark)) > 0
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
GROUP BY t.mark, r.registrant
UNION ALL
SELECT t.mark, 'bdc brand', b.brand_name, count(DISTINCT b.provider_id)
FROM carrier_trademark_tbl t
JOIN bdc_carrier_tbl b
  ON strpos(carrier_name_padded(b.brand_name),
            carrier_name_padded(t.mark)) > 0
GROUP BY t.mark, b.brand_name
ORDER BY mark, side, nodes DESC, name;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 8. ITEM 3, THE MISSING ELEMENTS FOR THE LARGE
\echo RESIDENTIAL CARRIERS. For each family: the BDC brands it owns, the
\echo nodes whose registrant is in the family, and how many of those nodes
\echo reach a brand through their ASN. EXPECT UNDER THIRTY SECONDS.
\echo
\echo nodes_no_asn_decision is the gap that matters. Those nodes are kept and
\echo still cannot site.
\echo ===========================================================
\echo
WITH fam_node AS (
  SELECT DISTINCT carrier_family_of(r.registrant) AS family, n.node_ip
  FROM registrant_carrier_tbl r
  JOIN node_registrant_tbl n ON n.registrant = r.registrant
  WHERE carrier_family_of(r.registrant) IS NOT NULL),
fam_brand AS (
  SELECT carrier_family_of(b.brand_name) AS family,
         count(DISTINCT b.brand_name) AS bdc_brands,
         count(DISTINCT b.provider_id) AS bdc_provider_ids
  FROM bdc_carrier_tbl b
  WHERE carrier_family_of(b.brand_name) IS NOT NULL
  GROUP BY 1),
fam_asn AS (
  SELECT v.family,
         count(DISTINCT v.node_ip) AS nodes,
         count(DISTINCT v.node_ip) FILTER (WHERE m.decision = 'brand')
           AS nodes_reaching_a_brand,
         count(DISTINCT v.node_ip) FILTER (WHERE m.asn IS NULL)
           AS nodes_no_asn_decision,
         count(DISTINCT w.origin_asn) AS distinct_asns
  FROM fam_node v
  LEFT JOIN node_asn_wide_tbl w ON w.node_ip = v.node_ip
  LEFT JOIN asn_bdc_brand_map_tbl m ON m.asn = w.origin_asn
  GROUP BY 1)
SELECT coalesce(a.family, b.family) AS family,
       coalesce(b.bdc_brands, 0) AS bdc_brands,
       coalesce(b.bdc_provider_ids, 0) AS bdc_provider_ids,
       coalesce(a.nodes, 0) AS nodes,
       coalesce(a.distinct_asns, 0) AS distinct_asns,
       coalesce(a.nodes_reaching_a_brand, 0) AS nodes_reaching_a_brand,
       coalesce(a.nodes_no_asn_decision, 0) AS nodes_no_asn_decision
FROM fam_asn a
FULL JOIN fam_brand b ON b.family = a.family
ORDER BY nodes DESC;

\echo
\echo The ASNs behind those family nodes that have NO brand decision. This is
\echo the queue that would place them.
\echo
SELECT carrier_family_of(r.registrant) AS family,
       w.origin_asn,
       count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
JOIN node_registrant_tbl n ON n.registrant = r.registrant
JOIN node_asn_wide_tbl w ON w.node_ip = n.node_ip
LEFT JOIN asn_bdc_brand_map_tbl m ON m.asn = w.origin_asn
WHERE carrier_family_of(r.registrant) IS NOT NULL
  AND m.asn IS NULL
  AND w.origin_asn IS NOT NULL
GROUP BY 1, 2
ORDER BY nodes DESC, family
LIMIT 40;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 8. ITEM 1, PERMANENCE. Rebuild the scoring from the
\echo rules, with the family and mark arms INSIDE the query rather than
\echo applied afterwards. Built under a new name, not swapped yet.
\echo EXPECT UNDER TEN SECONDS.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS registrant_carrier_v2_tbl;
CREATE TABLE registrant_carrier_v2_tbl AS
WITH base AS (
  SELECT k.registrant, k.reg_key,
         (SELECT min(b.brand_name) FROM brand_key_tbl b
          WHERE b.brand_key = k.reg_key) AS a_brand,
         EXISTS (SELECT 1 FROM brand_key_tbl b
                 WHERE b.brand_key = k.reg_key) AS complete_match,
         EXISTS (SELECT 1 FROM carrier_alias_tbl x
                 WHERE x.status IN ('confirmed', 'llm')
                   AND ((x.ipapi_key = k.reg_key
                         AND EXISTS (SELECT 1 FROM brand_key_tbl b
                                     WHERE b.brand_key = x.bdc_key))
                     OR (x.bdc_key = k.reg_key
                         AND EXISTS (SELECT 1 FROM brand_key_tbl b
                                     WHERE b.brand_key = x.ipapi_key))))
           AS your_pairing,
         carrier_name_in_universe(k.registrant) AS in_universe,
         (SELECT g.in_scope FROM carrier_registrant_ruling_tbl g
          WHERE g.registrant = k.registrant) AS your_ruling,
         carrier_family_of(k.registrant) AS family,
         EXISTS (SELECT 1 FROM carrier_trademark_tbl t
                 WHERE strpos(carrier_name_padded(k.registrant),
                              carrier_name_padded(t.mark)) > 0) AS your_mark
  FROM registrant_key_tbl k)
SELECT registrant, a_brand, complete_match, your_pairing, in_universe,
       your_ruling, family, your_mark,
       CASE WHEN your_ruling IS NOT NULL      THEN your_ruling
            WHEN family IS NOT NULL           THEN true
            WHEN your_mark                    THEN true
            WHEN complete_match               THEN true
            WHEN your_pairing                 THEN true
            WHEN in_universe                  THEN true
            ELSE false END AS is_carrier,
       CASE WHEN your_ruling IS NOT NULL      THEN 'a. your explicit ruling'
            WHEN family IS NOT NULL           THEN 'a2. your trademark'
            WHEN your_mark                    THEN 'a2. your trademark'
            WHEN complete_match               THEN 'b. complete name match to a BDC brand'
            WHEN your_pairing                 THEN 'c. a pairing you recorded'
            WHEN in_universe                  THEN 'd. in the carrier universe'
            ELSE 'e. no evidence it is a carrier' END AS basis
FROM base;

CREATE INDEX rc_v2_registrant_ix ON registrant_carrier_v2_tbl (registrant);
ANALYZE registrant_carrier_v2_tbl;

SELECT basis, is_carrier, count(*) AS registrants
FROM registrant_carrier_v2_tbl
GROUP BY basis, is_carrier ORDER BY basis, is_carrier;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 8. PROVE THE RECONSTRUCTION. Every registrant whose
\echo decision differs from the pre-trademark backup for a reason OTHER than
\echo the family or mark arm. EXPECT UNDER ONE SECOND.
\echo
\echo This list MUST be empty. If it is not, my reconstruction of your
\echo scoring is wrong somewhere and the swap below BLOCKS.
\echo ===========================================================
\echo
-- The three arm columns are printed on purpose. If my reconstruction is
-- wrong it is almost certainly the your_pairing arm, where I required the
-- far side of the alias to be a BDC brand key and your original may not
-- have. Seeing which arm disagrees makes that a one-turn fix.
SELECT o.registrant,
       o.basis AS basis_before, v.basis AS basis_now,
       o.is_carrier AS carrier_before, v.is_carrier AS carrier_now,
       o.complete_match AS cm_before, v.complete_match AS cm_now,
       o.your_pairing   AS pair_before, v.your_pairing   AS pair_now,
       o.in_universe    AS univ_before, v.in_universe    AS univ_now
FROM registrant_carrier_before_trademark_tbl o
JOIN registrant_carrier_v2_tbl v ON v.registrant = o.registrant
WHERE (o.basis, o.is_carrier) IS DISTINCT FROM (v.basis, v.is_carrier)
  AND v.basis <> 'a2. your trademark'
ORDER BY o.registrant;

\echo
\echo Registrants present in one table and not the other. Also MUST be empty.
\echo
SELECT 'only in the backup' AS where_found, o.registrant
FROM registrant_carrier_before_trademark_tbl o
WHERE NOT EXISTS (SELECT 1 FROM registrant_carrier_v2_tbl v
                  WHERE v.registrant = o.registrant)
UNION ALL
SELECT 'only in v2', v.registrant
FROM registrant_carrier_v2_tbl v
WHERE NOT EXISTS (SELECT 1 FROM registrant_carrier_before_trademark_tbl o
                  WHERE o.registrant = v.registrant)
ORDER BY where_found, registrant;

DO $equiv$
DECLARE unexplained integer; missing integer;
BEGIN
    SELECT count(*) INTO unexplained
    FROM registrant_carrier_before_trademark_tbl o
    JOIN registrant_carrier_v2_tbl v ON v.registrant = o.registrant
    WHERE (o.basis, o.is_carrier) IS DISTINCT FROM (v.basis, v.is_carrier)
      AND v.basis <> 'a2. your trademark';

    -- The parentheses are REQUIRED. EXCEPT and UNION ALL have equal
    -- precedence in Postgres and associate left to right, so without them
    -- this reads as ((a EXCEPT b) UNION ALL c) EXCEPT d, which is a
    -- different and wrong question. Found by reading my own draft.
    SELECT count(*) INTO missing
    FROM ((SELECT registrant FROM registrant_carrier_before_trademark_tbl
           EXCEPT
           SELECT registrant FROM registrant_carrier_v2_tbl)
          UNION ALL
          (SELECT registrant FROM registrant_carrier_v2_tbl
           EXCEPT
           SELECT registrant FROM registrant_carrier_before_trademark_tbl)) q;

    IF unexplained > 0 OR missing > 0 THEN
        RAISE EXCEPTION
          'reconstruction does not reproduce your scoring: % changed decisions not explained by a family or mark, % registrants present in only one table. Both lists are printed above. registrant_carrier_tbl was NOT touched.',
          unexplained, missing;
    END IF;
    RAISE NOTICE 'reconstruction reproduces your scoring on every registrant';
END
$equiv$;


\echo
\echo ===========================================================
\echo STATEMENT 7 of 8. Swap v2 in and rebuild the out of scope node set.
\echo EXPECT UNDER FIVE SECONDS.
\echo
\echo What this changes: registrant_carrier_tbl is renamed aside to
\echo registrant_carrier_patched_tbl, which is the UPDATE-patched version,
\echo and v2 takes its name. node_out_of_scope_tbl is rebuilt from it. The
\echo pre-trademark backup from the previous run is untouched, so both
\echo earlier states remain recoverable and nothing is deleted.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS registrant_carrier_patched_tbl;
ALTER TABLE registrant_carrier_tbl RENAME TO registrant_carrier_patched_tbl;
ALTER TABLE registrant_carrier_v2_tbl RENAME TO registrant_carrier_tbl;

-- Renaming a table does NOT rename its indexes. This bit us earlier in the
-- week, when carrier_resolved_v2_domain_ix was left sitting on
-- carrier_resolved_tbl after a swap. Carry the index name across too.
ALTER INDEX rc_v2_registrant_ix RENAME TO registrant_carrier_registrant_ix;

DROP TABLE IF EXISTS node_out_of_scope_tbl;
CREATE TABLE node_out_of_scope_tbl AS
SELECT DISTINCT n.node_ip, n.registrant
FROM node_registrant_tbl n
JOIN registrant_carrier_tbl r ON r.registrant = n.registrant
WHERE r.is_carrier IS NOT TRUE;

CREATE INDEX node_oos_ip_ix ON node_out_of_scope_tbl (node_ip);
ANALYZE node_out_of_scope_tbl;

SELECT (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_before_trademark_tbl)
         AS dropped_before_any_of_this,
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl)
         AS dropped_now,
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_before_trademark_tbl)
       - (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl)
         AS nodes_recovered;


\echo
\echo ===========================================================
\echo STATEMENT 8 of 8. ITEM 4, THE DOWNSIDE REPORT for rebuilding
\echo provider_tech_site_tbl and step 4. EXPECT UNDER TEN SECONDS.
\echo
\echo THE COMPLETION SIGNAL for this file is the undecided list followed by
\echo your shell prompt.
\echo ===========================================================
\echo
SELECT 'nodes newly admitted' AS measure,
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_before_trademark_tbl)
       - (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl) AS value,
       'these enter the site build for the first time' AS meaning
UNION ALL
SELECT 'of those, reaching a brand by ASN',
       (SELECT count(DISTINCT n.node_ip)
        FROM node_out_of_scope_before_trademark_tbl o
        JOIN node_registrant_tbl n ON n.node_ip = o.node_ip
        JOIN node_asn_wide_tbl w ON w.node_ip = n.node_ip
        JOIN asn_bdc_brand_map_tbl m ON m.asn = w.origin_asn
                                    AND m.decision = 'brand'
        WHERE NOT EXISTS (SELECT 1 FROM node_out_of_scope_tbl c
                          WHERE c.node_ip = o.node_ip)),
       'only these can actually change a site or a distance'
UNION ALL
SELECT 'nodes newly dropped',
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl)
       - (SELECT count(DISTINCT o.node_ip)
          FROM node_out_of_scope_tbl o
          WHERE EXISTS (SELECT 1 FROM node_out_of_scope_before_trademark_tbl c
                        WHERE c.node_ip = o.node_ip)),
       'THE DOWNSIDE. Any value above zero removes a site that step 4 currently uses';

\echo
\echo Still no evidence either way, biggest first. The step 3 queue.
\echo
SELECT r.registrant, count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE r.is_carrier IS NOT TRUE
GROUP BY r.registrant
ORDER BY nodes DESC, r.registrant
LIMIT 30;

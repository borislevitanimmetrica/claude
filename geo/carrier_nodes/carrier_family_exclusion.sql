\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- LIGHTPATH IS NOT ALTICE, AND MY PREFIX MARK SAID IT WAS.
--
-- carrier_family.sql statement 3 caught 'Optimum Lightpath', 5 nodes, into
-- the Altice family. That contradicts a decision already in the repository.
-- carrier_asn_match.sql line 543, the altice entity seed:
--   "Cablevision and Suddenlink both became Optimum. Lightpath is
--    deliberately NOT included: it was separated from Altice and I have not
--    verified its current footprint ownership."
-- The Optimum prefix is correct for Optimum Online and Optimum WiFi and
-- wrong for Optimum Lightpath, so the family rule needs a way to say "this
-- name, despite the mark".
--
-- Lightpath is entered in PRESENCE mode because it is itself a distinctive
-- mark, which also covers 'Cablevision Lightpath LLC', a name that appears in
-- asn_match_fixture.sql line 258.
--
-- SECOND CHANGE, AND IT IS THE STRUCTURAL ONE. carrier_family.sql wrote the
-- scoring CASE directly into a CREATE TABLE AS. Re-deriving it after a rule
-- change therefore meant copying that CASE into a second file, which is two
-- copies of one rule. The scoring now lives in a VIEW, registrant_carrier_v,
-- and registrant_carrier_tbl is a materialisation of it. Any future rule
-- change is one edit followed by a re-materialise.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('carrier_family_tbl'), ('carrier_family_name_tbl'),
                 ('carrier_trademark_tbl'), ('registrant_key_tbl'),
                 ('brand_key_tbl'), ('carrier_alias_tbl'),
                 ('carrier_registrant_ruling_tbl'), ('node_registrant_tbl'),
                 ('node_asn_wide_tbl'), ('asn_bdc_brand_map_tbl'),
                 ('registrant_carrier_tbl'),
                 ('registrant_carrier_before_trademark_tbl'),
                 ('node_out_of_scope_before_trademark_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these tables are missing: %. Run carrier_family.sql first. Nothing was built.',
          missing;
    END IF;
    SELECT string_agg(f, ', ') INTO missing
    FROM (VALUES ('carrier_name_padded(text)'),
                 ('carrier_family_of(text)'),
                 ('carrier_same_family(text,text)'),
                 ('carrier_name_in_universe(text)')) AS v(f)
    WHERE to_regprocedure(v.f) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these functions are missing: %. Nothing was built.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. The exclusion table, and carrier_family_of rebuilt to
\echo consult it. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS carrier_family_exclusion_tbl (
    mark       text PRIMARY KEY,
    match_mode text NOT NULL CHECK (match_mode IN ('prefix', 'presence')),
    reason     text NOT NULL,
    ruled_at   timestamptz NOT NULL DEFAULT now());

COMMENT ON TABLE carrier_family_exclusion_tbl IS
'Names that must NOT resolve to a family even though a family mark matches them. An exclusion BEATS a mark. Seeded from the altice entity seed note at carrier_asn_match.sql line 543.';

INSERT INTO carrier_family_exclusion_tbl (mark, match_mode, reason)
SELECT 'Lightpath', 'presence',
       'carrier_asn_match.sql line 543: Lightpath is deliberately NOT included, it was separated from Altice and its current footprint ownership is unverified. The Optimum prefix was wrongly catching Optimum Lightpath.'
WHERE NOT EXISTS (SELECT 1 FROM carrier_family_exclusion_tbl k
                  WHERE k.mark = 'Lightpath');

-- An exclusion beats a mark. The guard is a NOT EXISTS over the whole
-- exclusion table rather than a per-family one, because a name that is
-- disputed for one family should not be quietly claimed by another.
CREATE OR REPLACE FUNCTION carrier_family_of(raw text)
RETURNS text AS $fn$
SELECT f.family
FROM carrier_family_name_tbl f
WHERE CASE WHEN f.match_mode = 'prefix'
      THEN strpos(carrier_name_padded(raw), carrier_name_padded(f.mark)) = 1
      ELSE strpos(carrier_name_padded(raw), carrier_name_padded(f.mark)) > 0
      END
  AND NOT EXISTS (
      SELECT 1 FROM carrier_family_exclusion_tbl x
      WHERE CASE WHEN x.match_mode = 'prefix'
            THEN strpos(carrier_name_padded(raw), carrier_name_padded(x.mark)) = 1
            ELSE strpos(carrier_name_padded(raw), carrier_name_padded(x.mark)) > 0
            END)
ORDER BY length(f.mark) DESC, f.family
LIMIT 1;
$fn$ LANGUAGE sql STABLE;

SELECT mark, match_mode, reason FROM carrier_family_exclusion_tbl ORDER BY mark;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. THE EXCLUSION GATE. The Optimum prefix must still
\echo work for the real Optimum names and must now fail for Lightpath.
\echo A FAIL prints and then BLOCKS. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS carrier_exclusion_gate_tbl;
CREATE TABLE carrier_exclusion_gate_tbl (
    name text, want_family text, why text);

INSERT INTO carrier_exclusion_gate_tbl VALUES
 ('Optimum Lightpath',          NULL,      'YOUR DECISION, carrier_asn_match.sql line 543. This is the 5-node name my prefix wrongly claimed'),
 ('Cablevision Lightpath LLC',  NULL,      'the other Lightpath spelling, asn_match_fixture.sql line 258'),
 ('Lightpath',                  NULL,      'the bare name'),
 ('Optimum Online',             'Altice',  'MUST STILL WORK, 62 nodes'),
 ('Optimum',                    'Altice',  'MUST STILL WORK, 24 nodes'),
 ('Optimum WiFi',               'Altice',  'MUST STILL WORK, 1 node'),
 ('Cablevision Systems Corp.',  'Altice',  'MUST STILL WORK, 7 nodes'),
 ('Suddenlink Communications',  'Altice',  'MUST STILL WORK'),
 ('Comcast IP Services, L.L.C.','Comcast', 'the exclusion must not disturb another family'),
 ('Charter Communications Inc', 'Charter', 'nor this one, 1,954 nodes');

SELECT g.name, g.want_family AS want,
       carrier_family_of(g.name) AS got,
       CASE WHEN carrier_family_of(g.name) IS NOT DISTINCT FROM g.want_family
            THEN 'pass' ELSE 'FAIL' END AS result,
       g.why
FROM carrier_exclusion_gate_tbl g
ORDER BY result, g.name;

DO $gate$
DECLARE bad integer;
BEGIN
    SELECT count(*) INTO bad FROM carrier_exclusion_gate_tbl g
    WHERE carrier_family_of(g.name) IS DISTINCT FROM g.want_family;
    IF bad > 0 THEN
        RAISE EXCEPTION
          '% exclusion gate cases FAIL, listed above. Nothing was changed.', bad;
    END IF;
    RAISE NOTICE 'exclusion gate passed, all cases';
END
$gate$;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. THE SCORING BECOMES A VIEW, so the rule has one home.
\echo EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
CREATE OR REPLACE VIEW registrant_carrier_v AS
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

COMMENT ON VIEW registrant_carrier_v IS
'THE one definition of whether a registrant is an access carrier. registrant_carrier_tbl is a materialisation of this view. Change the rule here, then re-materialise.';


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. Re-materialise, and prove it AGAIN against the
\echo pre-trademark backup. EXPECT UNDER TEN SECONDS. Both lists MUST be
\echo empty, exactly as before, and the swap BLOCKS if they are not.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS registrant_carrier_next_tbl;
CREATE TABLE registrant_carrier_next_tbl AS
SELECT * FROM registrant_carrier_v;

CREATE INDEX rc_next_registrant_ix ON registrant_carrier_next_tbl (registrant);
ANALYZE registrant_carrier_next_tbl;

SELECT o.registrant,
       o.basis AS basis_before, v.basis AS basis_now,
       o.is_carrier AS carrier_before, v.is_carrier AS carrier_now
FROM registrant_carrier_before_trademark_tbl o
JOIN registrant_carrier_next_tbl v ON v.registrant = o.registrant
WHERE (o.basis, o.is_carrier) IS DISTINCT FROM (v.basis, v.is_carrier)
  AND v.basis <> 'a2. your trademark'
ORDER BY o.registrant;

DO $equiv$
DECLARE unexplained integer; missing integer;
BEGIN
    SELECT count(*) INTO unexplained
    FROM registrant_carrier_before_trademark_tbl o
    JOIN registrant_carrier_next_tbl v ON v.registrant = o.registrant
    WHERE (o.basis, o.is_carrier) IS DISTINCT FROM (v.basis, v.is_carrier)
      AND v.basis <> 'a2. your trademark';

    SELECT count(*) INTO missing
    FROM ((SELECT registrant FROM registrant_carrier_before_trademark_tbl
           EXCEPT
           SELECT registrant FROM registrant_carrier_next_tbl)
          UNION ALL
          (SELECT registrant FROM registrant_carrier_next_tbl
           EXCEPT
           SELECT registrant FROM registrant_carrier_before_trademark_tbl)) q;

    IF unexplained > 0 OR missing > 0 THEN
        RAISE EXCEPTION
          'the exclusion broke something: % unexplained decisions, % registrants in only one table. registrant_carrier_tbl was NOT touched.',
          unexplained, missing;
    END IF;
    RAISE NOTICE 'still reproduces your scoring on every registrant';
END
$equiv$;

DROP TABLE IF EXISTS registrant_carrier_prev_tbl;
ALTER TABLE registrant_carrier_tbl RENAME TO registrant_carrier_prev_tbl;
ALTER TABLE registrant_carrier_next_tbl RENAME TO registrant_carrier_tbl;
ALTER INDEX rc_next_registrant_ix RENAME TO registrant_carrier_reg_ix;

DROP TABLE IF EXISTS node_out_of_scope_tbl;
CREATE TABLE node_out_of_scope_tbl AS
SELECT DISTINCT n.node_ip, n.registrant
FROM node_registrant_tbl n
JOIN registrant_carrier_tbl r ON r.registrant = n.registrant
WHERE r.is_carrier IS NOT TRUE;

CREATE INDEX node_oos_ip_ix ON node_out_of_scope_tbl (node_ip);
ANALYZE node_out_of_scope_tbl;

SELECT basis, is_carrier, count(*) AS registrants
FROM registrant_carrier_tbl
GROUP BY basis, is_carrier ORDER BY basis, is_carrier;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. Confirm Lightpath is out and the rest of Altice is
\echo in, and restate the step 4 downside. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
SELECT carrier_family_of(r.registrant) AS family, r.registrant,
       r.basis, count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE strpos(carrier_name_padded(r.registrant), ' optimum ') = 1
   OR strpos(carrier_name_padded(r.registrant), ' cablevision ') = 1
   OR strpos(carrier_name_padded(r.registrant), ' lightpath ') > 0
   OR strpos(carrier_name_padded(r.registrant), ' suddenlink ') = 1
   OR strpos(carrier_name_padded(r.registrant), ' altice ') = 1
GROUP BY 1, 2, 3
ORDER BY nodes DESC, r.registrant;

\echo
\echo The step 4 downside, restated after the exclusion.
\echo
SELECT 'nodes newly admitted' AS measure,
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_before_trademark_tbl)
       - (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl) AS value
UNION ALL
SELECT 'nodes newly dropped',
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl)
       - (SELECT count(DISTINCT o.node_ip)
          FROM node_out_of_scope_tbl o
          WHERE EXISTS (SELECT 1 FROM node_out_of_scope_before_trademark_tbl c
                        WHERE c.node_ip = o.node_ip));


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. THE CHARTER ANOMALY. Statement 4 of the last run said
\echo Charter has 357 nodes with no ASN decision, but the ASN queue listed
\echo only 4 Charter nodes. The difference must be nodes whose origin_asn is
\echo NULL, which contradicts my note that ASN coverage was complete.
\echo Measuring it rather than assuming. EXPECT UNDER TEN SECONDS.
\echo
\echo THE COMPLETION SIGNAL for this file is this table followed by your
\echo shell prompt.
\echo ===========================================================
\echo
SELECT coalesce(carrier_family_of(r.registrant), 'no family') AS family,
       count(DISTINCT n.node_ip) AS nodes,
       count(DISTINCT n.node_ip) FILTER (WHERE w.node_ip IS NULL)
         AS not_in_node_asn_wide,
       count(DISTINCT n.node_ip) FILTER (WHERE w.node_ip IS NOT NULL
                                           AND w.origin_asn IS NULL)
         AS in_table_but_asn_null,
       count(DISTINCT n.node_ip) FILTER (WHERE w.origin_asn IS NOT NULL)
         AS has_an_asn
FROM registrant_carrier_tbl r
JOIN node_registrant_tbl n ON n.registrant = r.registrant
LEFT JOIN node_asn_wide_tbl w ON w.node_ip = n.node_ip
WHERE r.is_carrier IS TRUE
GROUP BY 1
ORDER BY nodes DESC;

\timing on
\pset pager off

-- ---------------------------------------------------------------------------
-- WHY THIS FILE EXISTS. 2026-11-27.
--
-- registrant_carrier_fix.sql left 612 registrants with "no evidence either
-- way", and Boris asked why subsidiary names are still not matched. Reading
-- carrier_asn_match.sql rather than recalling it turned up a candidate cause
-- that is a BUG rather than a policy question:
--
-- carrier_name_compact drops a legal suffix only when the suffix is ONE
-- WORD. Its exclusion list is
--   inc llc lllp llp lp ltd limited corp corporation co company plc pllc
--   incorporated
-- and carrier_name_words splits on every non-alphanumeric run. So the
-- spelling "L.L.C." becomes the three words l, l, c, none of which is in the
-- list, and they are then concatenated back into the key as llc.
--
-- PREDICTED, NOT YET MEASURED:
--   carrier_name_compact('Comcast IP Services, LLC')     = comcastipservices
--   carrier_name_compact('Comcast IP Services, L.L.C.')  = comcastipservicesllc
-- Two spellings of one company, two different keys. Tier 1 is key equality
-- and the alias table is keyed the same way, so a dotted name can miss both
-- its complete match and its recorded pairing.
--
-- This file MEASURES that prediction and does not change anything. It writes
-- no table and alters no function.
--
-- WHAT THIS FILE IS NOT. It is not the containment rule I floated in the
-- previous turn and then withdrew. Boris 2026-11-23: "Insist on complete
-- matches when the exact pairing is not in your table." carrier_name_tier
-- scores a shared token as tier 3 and explicitly does NOT offer it, which is
-- what keeps 1-800-Flowers off Comcast plant. Normalising a dotted suffix
-- does not loosen that rule; it makes the key mean what its own comment
-- already says it means.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('node_registrant_tbl'), ('registrant_carrier_tbl'),
                 ('carrier_universe_tbl'), ('carrier_alias_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these tables are missing: %. Run registrant_carrier_fix.sql first. Nothing was reported.',
          missing;
    END IF;

    SELECT string_agg(f, ', ') INTO missing
    FROM (VALUES ('carrier_name_compact(text)'),
                 ('carrier_name_in_universe(text)'),
                 ('carrier_name_tier(text,text)')) AS v(f)
    WHERE to_regprocedure(v.f) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these functions are missing: %. Run carrier_asn_match.sql first. Nothing was reported.',
          missing;
    END IF;

    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 5. Six real registrant names, three carrying a dotted
\echo legal suffix. MEASURED: well under one second, it is six function
\echo calls. Read keys_agree: f means the dotted suffix survived into the
\echo key and the two spellings of one company do not agree.
\echo ===========================================================
\echo
SELECT v.registrant,
       carrier_name_compact(v.registrant) AS dotted_key,
       carrier_name_compact(translate(v.registrant, '.', ' ')) AS undotted_key,
       carrier_name_compact(v.registrant)
         = carrier_name_compact(translate(v.registrant, '.', ' ')) AS keys_agree
FROM (VALUES
 ('Comcast IP Services, L.L.C.'),
 ('XMission, L.C.'),
 ('Cablevision Systems Corp.'),
 ('Comcast Cable Communications, LLC'),
 ('Buckeye Cablevision, Inc.'),
 ('Uniti Fiber Holdings Inc.')
) AS v(registrant);


\echo
\echo ===========================================================
\echo STATEMENT 2 of 5. How many of the 894 registrants over our nodes are
\echo affected, and how many nodes sit behind them. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
WITH scored AS (
  SELECT r.registrant,
         carrier_name_compact(r.registrant) AS dotted_key,
         carrier_name_compact(translate(r.registrant, '.', ' ')) AS undotted_key
  FROM registrant_carrier_tbl r)
SELECT count(*) AS registrants_total,
       count(*) FILTER (WHERE dotted_key IS DISTINCT FROM undotted_key)
         AS registrants_with_surviving_suffix,
       (SELECT count(DISTINCT n.node_ip)
        FROM node_registrant_tbl n
        JOIN scored s ON s.registrant = n.registrant
        WHERE s.dotted_key IS DISTINCT FROM s.undotted_key)
         AS nodes_behind_them
FROM scored;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 5. The affected names themselves, worst first, with the
\echo decision each one currently receives. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
SELECT r.registrant,
       r.is_carrier,
       r.basis,
       carrier_name_compact(r.registrant) AS key_now,
       carrier_name_compact(translate(r.registrant, '.', ' ')) AS key_normalised,
       count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE carrier_name_compact(r.registrant)
      IS DISTINCT FROM carrier_name_compact(translate(r.registrant, '.', ' '))
GROUP BY r.registrant, r.is_carrier, r.basis
ORDER BY nodes DESC, r.registrant
LIMIT 40;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 5. THE PAYOFF, AND IT MAY WELL BE ZERO. Of the
\echo registrants now judged out of scope, which ones would enter the
\echo carrier universe if the dotted suffix were normalised. This CHANGES
\echo NOTHING; it only calls the existing membership test on the normalised
\echo spelling. EXPECT A FEW SECONDS, it is roughly 617 index probes.
\echo
\echo If this comes back empty, the dotted bug is real but is NOT the reason
\echo the subsidiary names fail, and the alias table is the only route left.
\echo ===========================================================
\echo
SELECT r.registrant,
       r.basis,
       carrier_name_compact(translate(r.registrant, '.', ' ')) AS key_normalised,
       count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE r.is_carrier IS NOT TRUE
  AND NOT carrier_name_in_universe(r.registrant)
  AND carrier_name_in_universe(translate(r.registrant, '.', ' '))
GROUP BY r.registrant, r.basis
ORDER BY nodes DESC, r.registrant;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 5. Columns and row counts of the node fate and drop
\echo tables, so the 5,783 against 4,467 comparison can be written against
\echo real column names instead of my recollection. EXPECT UNDER ONE SECOND.
\echo
\echo THE COMPLETION SIGNAL for this file is this table list followed by
\echo your shell prompt.
\echo ===========================================================
\echo
SELECT c.relname AS table_name,
       c.reltuples::bigint AS est_rows,
       string_agg(a.attname, ', ' ORDER BY a.attnum) AS columns
FROM pg_class c
JOIN pg_namespace ns ON ns.oid = c.relnamespace
JOIN pg_attribute a
  ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
WHERE ns.nspname = 'public'
  AND c.relkind = 'r'
  AND c.relname IN ('node_fate_tbl', 'node_out_of_scope_tbl',
                    'node_registrant_tbl', 'registrant_carrier_tbl',
                    'registrant_key_tbl', 'brand_key_tbl',
                    'node_asn_wide_tbl', 'carrier_registrant_ruling_tbl')
GROUP BY c.relname, c.reltuples
ORDER BY c.relname;

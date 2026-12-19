\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- RE-MATERIALISE THE REGISTRANT SCORING AFTER THE STEP 3 PAIRINGS, AND
-- MEASURE WHAT THEY BOUGHT IN NODES RATHER THAN IN PAIRS. 2026-11-28.
--
-- load_llm_pairings.sql recorded 64 new pairings as status llm and 774
-- rejections. registrant_carrier_v reads carrier_alias_tbl through its
-- 'c. a pairing you recorded' arm, so none of that changes any decision until
-- the table is rebuilt from the view.
--
-- THE NUMBER THAT MATTERS IS NODES, NOT PAIRS. 64 pairings could be 60
-- registrants with three nodes each, which is nothing, or a handful with
-- hundreds, which is real. Statement 4 answers that directly.
--
-- Boris 2026-11-28, on seeing 64 of 838: "Surprisingly few resolutions." The
-- candidate generator is the likely culprit rather than the adjudicator. It
-- excluded tokens appearing in more than 40 brands, which caught valley,
-- rural and association, but let through words like works, so the queue
-- contained pairs such as 'ACCELERATED DATA WORKS, INC.' against 'Great
-- Works Internet'. Much of the 774 is the model correctly rejecting junk I
-- handed it. Statement 5 measures how much of the queue was junk by that
-- test, so the next generator rule is chosen on evidence.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('registrant_carrier_v'), ('registrant_carrier_tbl'),
                 ('registrant_carrier_before_trademark_tbl'),
                 ('node_registrant_tbl'), ('carrier_alias_tbl'),
                 ('carrier_unrelated_tbl'), ('node_out_of_scope_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was changed.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 5. Back up the current scoring, then re-materialise from
\echo the view. EXPECT UNDER TEN SECONDS. Nothing is dropped without a copy.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS registrant_carrier_before_llm_tbl;
CREATE TABLE registrant_carrier_before_llm_tbl AS
SELECT * FROM registrant_carrier_tbl;

DROP TABLE IF EXISTS registrant_carrier_next_tbl;
CREATE TABLE registrant_carrier_next_tbl AS
SELECT * FROM registrant_carrier_v;

CREATE INDEX rc_next_reg_ix ON registrant_carrier_next_tbl (registrant);
ANALYZE registrant_carrier_next_tbl;

SELECT (SELECT count(*) FROM registrant_carrier_before_llm_tbl) AS before_rows,
       (SELECT count(*) FROM registrant_carrier_next_tbl) AS after_rows;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 5. The decision mix, before against after. EXPECT UNDER
\echo FIVE SECONDS.
\echo ===========================================================
\echo
SELECT coalesce(b.basis, a.basis) AS basis,
       coalesce(b.n, 0) AS before_count,
       coalesce(a.n, 0) AS after_count,
       coalesce(a.n, 0) - coalesce(b.n, 0) AS change
FROM (SELECT basis, count(*) AS n FROM registrant_carrier_before_llm_tbl
      GROUP BY basis) b
FULL JOIN (SELECT basis, count(*) AS n FROM registrant_carrier_next_tbl
           GROUP BY basis) a ON a.basis = b.basis
ORDER BY basis;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 5. Every registrant whose decision CHANGED, with its
\echo nodes. EXPECT UNDER TEN SECONDS.
\echo ===========================================================
\echo
SELECT b.registrant,
       b.basis AS basis_before, a.basis AS basis_after,
       b.is_carrier AS carrier_before, a.is_carrier AS carrier_after,
       a.a_brand,
       (SELECT count(DISTINCT n.node_ip) FROM node_registrant_tbl n
        WHERE n.registrant = b.registrant) AS nodes
FROM registrant_carrier_before_llm_tbl b
JOIN registrant_carrier_next_tbl a ON a.registrant = b.registrant
WHERE (b.basis, b.is_carrier) IS DISTINCT FROM (a.basis, a.is_carrier)
ORDER BY nodes DESC, b.registrant;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 5. THE ANSWER: how many NODES this bought, and the swap.
\echo EXPECT UNDER THIRTY SECONDS.
\echo ===========================================================
\echo
SELECT count(DISTINCT n.node_ip) AS nodes_recovered
FROM registrant_carrier_before_llm_tbl b
JOIN registrant_carrier_next_tbl a ON a.registrant = b.registrant
JOIN node_registrant_tbl n ON n.registrant = b.registrant
WHERE b.is_carrier IS NOT TRUE AND a.is_carrier IS TRUE;

DROP TABLE IF EXISTS registrant_carrier_prev_llm_tbl;
ALTER TABLE registrant_carrier_tbl RENAME TO registrant_carrier_prev_llm_tbl;
ALTER TABLE registrant_carrier_next_tbl RENAME TO registrant_carrier_tbl;
ALTER INDEX rc_next_reg_ix RENAME TO registrant_carrier_reg_llm_ix;

DROP TABLE IF EXISTS node_out_of_scope_tbl;
CREATE TABLE node_out_of_scope_tbl AS
SELECT DISTINCT n.node_ip, n.registrant
FROM node_registrant_tbl n
JOIN registrant_carrier_tbl r ON r.registrant = n.registrant
WHERE r.is_carrier IS NOT TRUE;

CREATE INDEX node_oos_ip_ix ON node_out_of_scope_tbl (node_ip);
ANALYZE node_out_of_scope_tbl;

SELECT count(DISTINCT node_ip) AS nodes_still_dropped,
       count(DISTINCT registrant) AS registrants_still_out
FROM node_out_of_scope_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 5. WAS THE QUEUE JUNK. For every pair the model
\echo rejected, how many informative tokens the two names shared. If almost
\echo all rejections shared exactly one token, then requiring two is the
\echo next generator rule and it is cheap. EXPECT UNDER THIRTY SECONDS.
\echo
\echo THE COMPLETION SIGNAL is this table followed by your shell prompt.
\echo ===========================================================
\echo
WITH shared AS (
  SELECT x.ipapi_side, x.bdc_side,
         cardinality(ARRAY(
           SELECT unnest(carrier_name_tokens_strict(x.ipapi_side))
           INTERSECT
           SELECT unnest(carrier_name_tokens_strict(x.bdc_side)))) AS tokens,
         'rejected' AS outcome
  FROM carrier_unrelated_tbl x
  WHERE x.note LIKE 'llm step 3%'
  UNION ALL
  SELECT x.ipapi_side, x.bdc_side,
         cardinality(ARRAY(
           SELECT unnest(carrier_name_tokens_strict(x.ipapi_side))
           INTERSECT
           SELECT unnest(carrier_name_tokens_strict(x.bdc_side)))),
         'accepted'
  FROM carrier_alias_tbl x
  WHERE x.status = 'llm')
SELECT tokens AS shared_tokens,
       count(*) FILTER (WHERE outcome = 'accepted') AS accepted,
       count(*) FILTER (WHERE outcome = 'rejected') AS rejected,
       round(100.0 * count(*) FILTER (WHERE outcome = 'accepted')
             / nullif(count(*), 0), 1) AS pct_accepted
FROM shared
GROUP BY tokens
ORDER BY tokens;

\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- TRADEMARK TOKENS. Boris, 2026-11-27:
--   "Comcast is a trademark, so its presence in a name is dispositive. So
--    are Uniti, Buckeye Cablevision and C Spire."
--
-- WHY THIS IS NOT THE CONTAINMENT RULE I WITHDREW. The prefix rule I floated
-- was MECHANICAL: it would have admitted any name sharing a leading key with
-- any carrier, which is how 1-800-Flowers came to hold Comcast plant. This is
-- an ENUMERATION Boris rules on, mark by mark. "Insist on complete matches
-- when the exact pairing is not in your table" is satisfied because the
-- trademark table IS the table. carrier_name_tier is untouched and tier 3
-- stays unoffered.
--
-- WHY PHRASE MATCHING RATHER THAN TOKENS. Measured in carrier_asn_match.sql
-- line 129: cablevision is a STOPWORD, on Boris's own 2026-11-20 ruling that
-- it produced a wrong match. So carrier_name_tokens_strict('Buckeye
-- Cablevision, Inc.') keeps only {buckeye}, and the second word of his
-- two-word mark is destroyed before any comparison happens. A token route
-- therefore cannot express the mark he gave. This file matches the mark as a
-- space-delimited PHRASE against the normalised raw name instead, which also
-- sidesteps the dotted-suffix defect: ' comcast ' is found in
-- ' comcast ip services l l c ' no matter what the suffix does to the key.
--
-- DISPOSITIVE OF IDENTITY, NOT OF SCOPE. A mark settles WHICH COMPANY a name
-- belongs to. Whether that company is in scope is the separate residential
-- access question, and statement 4 reports the evidence for it rather than
-- assuming it.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('registrant_carrier_tbl'), ('node_registrant_tbl'),
                 ('node_out_of_scope_tbl'), ('carrier_registrant_ruling_tbl'),
                 ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these tables are missing: %. Run registrant_carrier_fix.sql first. Nothing was built.',
          missing;
    END IF;

    SELECT string_agg(col, ', ') INTO missing
    FROM (VALUES ('registrant_carrier_tbl', 'is_carrier'),
                 ('registrant_carrier_tbl', 'basis'),
                 ('registrant_carrier_tbl', 'registrant'),
                 ('node_registrant_tbl', 'node_ip'),
                 ('node_registrant_tbl', 'registrant'),
                 ('carrier_registrant_ruling_tbl', 'in_scope'),
                 ('bdc_carrier_tbl', 'brand_name'),
                 ('bdc_carrier_tbl', 'provider_id')) AS v(tbl, col)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns c
                      WHERE c.table_schema = 'public'
                        AND c.table_name = v.tbl
                        AND c.column_name = v.col);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these columns are missing: %. Nothing was built.', missing;
    END IF;

    RAISE NOTICE 'precheck passed';
END
$precheck$;


-- The word-boundary-safe normalised form. Padding with a space at each end
-- means strpos of a padded mark can only land on whole words, so the mark
-- uniti cannot be found inside the name Unitio.
CREATE OR REPLACE FUNCTION carrier_name_padded(raw text)
RETURNS text AS $fn$
SELECT ' ' || btrim(regexp_replace(lower(coalesce(raw, '')),
                                  '[^a-z0-9]+', ' ', 'g')) || ' ';
$fn$ LANGUAGE sql IMMUTABLE;


CREATE TABLE IF NOT EXISTS carrier_trademark_tbl (
    mark          text PRIMARY KEY,
    bdc_brand_name text,
    note          text NOT NULL,
    ruled_at      timestamptz NOT NULL DEFAULT now());

COMMENT ON TABLE carrier_trademark_tbl IS
'Marks whose presence in a name is dispositive of identity, per Boris. Only he adds rows. Matched as a space-delimited phrase by carrier_name_padded, never through carrier_name_tokens_strict, because stopwords such as cablevision would destroy part of a multi-word mark.';

INSERT INTO carrier_trademark_tbl (mark, bdc_brand_name, note)
SELECT v.mark, v.bdc_brand_name, v.note
FROM (VALUES
 ('Comcast',            'Xfinity', 'boris 2026-11-27: Comcast is a trademark, its presence is dispositive'),
 ('Uniti',              NULL,      'boris 2026-11-27: dispositive. Brand left unset, statement 4 reports what BDC has'),
 ('Buckeye Cablevision', NULL,     'boris 2026-11-27: dispositive. Two-word mark, cablevision is a stopword so this cannot go through tokens'),
 ('C Spire',            NULL,      'boris 2026-11-27: dispositive. Brand left unset, statement 4 reports what BDC has')
) AS v(mark, bdc_brand_name, note)
WHERE NOT EXISTS (SELECT 1 FROM carrier_trademark_tbl k WHERE k.mark = v.mark);


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. WHERE THE 5,783 CAME FROM. Nodes currently dropped,
\echo grouped by why their registrant was judged not a carrier. EXPECT UNDER
\echo ONE SECOND.
\echo
\echo node_fate_tbl is NOT in the database, so the old 4,467 cannot be
\echo compared node by node. This is the comparison that is actually
\echo available: if the explicit rulings account for the roughly 1,300 node
\echo increase then the rise is the rulings working, not a regression.
\echo ===========================================================
\echo
SELECT coalesce(r.basis, 'registrant not scored at all') AS basis,
       count(DISTINCT o.node_ip) AS nodes,
       count(DISTINCT o.registrant) AS registrants
-- forward-ref-ok: reads the table as it stands, built by carrier_asn_match.sql,
-- to report the BEFORE state. The rebuild later in this file is the point.
FROM node_out_of_scope_tbl o
LEFT JOIN registrant_carrier_tbl r ON r.registrant = o.registrant
GROUP BY 1
ORDER BY nodes DESC;

\echo
\echo The individually ruled-out registrants, with the nodes each removes.
\echo
SELECT k.registrant, k.note, count(DISTINCT o.node_ip) AS nodes
FROM carrier_registrant_ruling_tbl k
-- forward-ref-ok: same BEFORE state as above.
LEFT JOIN node_out_of_scope_tbl o ON o.registrant = k.registrant
WHERE k.in_scope IS FALSE
GROUP BY k.registrant, k.note
ORDER BY nodes DESC;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. EVERY NAME THE FOUR MARKS CATCH, so an over-catch is
\echo on the screen BEFORE anything is changed. EXPECT UNDER ONE SECOND.
\echo Read this list. If a mark catches a company that is not the carrier,
\echo say so and I will remove the mark.
\echo ===========================================================
\echo
SELECT t.mark,
       r.registrant,
       r.is_carrier AS carrier_now,
       r.basis AS basis_now,
       count(DISTINCT n.node_ip) AS nodes
FROM carrier_trademark_tbl t
JOIN registrant_carrier_tbl r
  ON strpos(carrier_name_padded(r.registrant),
            carrier_name_padded(t.mark)) > 0
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
GROUP BY t.mark, r.registrant, r.is_carrier, r.basis
ORDER BY t.mark, nodes DESC, r.registrant;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. What the marks would RECOVER: names dropped now that
\echo a mark says are carriers. EXPECT UNDER ONE SECOND.
\echo ===========================================================
\echo
SELECT t.mark, r.registrant, r.basis AS basis_now,
       count(DISTINCT n.node_ip) AS nodes_recovered
FROM carrier_trademark_tbl t
JOIN registrant_carrier_tbl r
  ON strpos(carrier_name_padded(r.registrant),
            carrier_name_padded(t.mark)) > 0
LEFT JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE r.is_carrier IS NOT TRUE
GROUP BY t.mark, r.registrant, r.basis
ORDER BY nodes_recovered DESC, t.mark;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. IDENTITY IS NOT SCOPE. Which BDC brands carry each
\echo mark, with the provider ids, so the residential access question can be
\echo answered from your data rather than from my opinion about whether
\echo Uniti is wholesale. EXPECT UNDER FIVE SECONDS.
\echo ===========================================================
\echo
SELECT t.mark,
       b.brand_name,
       count(DISTINCT b.provider_id) AS provider_ids,
       min(b.provider_id) AS a_provider_id
FROM carrier_trademark_tbl t
JOIN bdc_carrier_tbl b
  ON strpos(carrier_name_padded(b.brand_name),
            carrier_name_padded(t.mark)) > 0
GROUP BY t.mark, b.brand_name
ORDER BY t.mark, b.brand_name;

\echo
\echo Marks with NO BDC brand at all. These are carriers by your word but
\echo have no plant in the BDC data under that name, so a node of theirs can
\echo be kept yet still never place.
\echo
SELECT t.mark
FROM carrier_trademark_tbl t
WHERE NOT EXISTS (SELECT 1 FROM bdc_carrier_tbl b
                  WHERE strpos(carrier_name_padded(b.brand_name),
                               carrier_name_padded(t.mark)) > 0)
ORDER BY t.mark;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. Apply the marks. BACKS UP BOTH TABLES FIRST. EXPECT
\echo UNDER ONE SECOND.
\echo
\echo What this destroys if not backed up: the is_carrier and basis values
\echo in registrant_carrier_tbl, 894 rows, and node_out_of_scope_tbl, 5,965
\echo rows. Both are copied to _before_trademark_tbl in the same statement
\echo before either is touched, and both are derived tables that
\echo registrant_carrier_fix.sql can rebuild from scratch in about 30
\echo seconds. An explicit out-of-scope ruling still BEATS a mark.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS registrant_carrier_before_trademark_tbl;
CREATE TABLE registrant_carrier_before_trademark_tbl AS
SELECT * FROM registrant_carrier_tbl;

DROP TABLE IF EXISTS node_out_of_scope_before_trademark_tbl;
CREATE TABLE node_out_of_scope_before_trademark_tbl AS
-- forward-ref-ok: this IS the before snapshot. It must read the table as it
-- stands, built by carrier_asn_match.sql, before this file rebuilds it below.
SELECT * FROM node_out_of_scope_tbl;

UPDATE registrant_carrier_tbl r
SET is_carrier = true,
    basis = 'a2. your trademark'
WHERE r.is_carrier IS NOT TRUE
  AND EXISTS (SELECT 1 FROM carrier_trademark_tbl t
              WHERE strpos(carrier_name_padded(r.registrant),
                           carrier_name_padded(t.mark)) > 0)
  AND NOT EXISTS (SELECT 1 FROM carrier_registrant_ruling_tbl k
                  WHERE k.registrant = r.registrant
                    AND k.in_scope IS FALSE);

DROP TABLE IF EXISTS node_out_of_scope_tbl;
CREATE TABLE node_out_of_scope_tbl AS
SELECT DISTINCT n.node_ip, n.registrant
FROM node_registrant_tbl n
JOIN registrant_carrier_tbl r ON r.registrant = n.registrant
WHERE r.is_carrier IS NOT TRUE;

CREATE INDEX node_oos_ip_ix ON node_out_of_scope_tbl (node_ip);
ANALYZE node_out_of_scope_tbl;

SELECT (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_before_trademark_tbl)
         AS nodes_dropped_before,
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl)
         AS nodes_dropped_now,
       (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_before_trademark_tbl)
       - (SELECT count(DISTINCT node_ip) FROM node_out_of_scope_tbl)
         AS nodes_recovered;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. The decision mix now, and the biggest names still
\echo undecided. EXPECT UNDER ONE SECOND.
\echo
\echo THE COMPLETION SIGNAL for this file is the undecided list followed by
\echo your shell prompt.
\echo ===========================================================
\echo
SELECT basis, is_carrier, count(*) AS registrants
FROM registrant_carrier_tbl
GROUP BY basis, is_carrier
ORDER BY basis, is_carrier;

\echo
\echo Still no evidence either way, biggest first. These need either another
\echo trademark from you or a trip through step 3.
\echo
SELECT r.registrant, count(DISTINCT n.node_ip) AS nodes
FROM registrant_carrier_tbl r
JOIN node_registrant_tbl n ON n.registrant = r.registrant
WHERE r.is_carrier IS NOT TRUE
GROUP BY r.registrant
ORDER BY nodes DESC, r.registrant
LIMIT 30;

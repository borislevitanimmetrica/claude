\timing on
\pset pager off
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- THE LEGACY BELL PAIRINGS, AND OSM BUILDINGS AS HOLE FILLERS ONLY.
-- 2026-11-28.
--
-- BORIS CONFIRMED, 2026-11-28, the operator strings in the unmatched list:
--   Verizon Virginia LLC              to Verizon
--   AT&T Florida                      to AT&T
--   Southwestern Bell Telephone       to AT&T
--   BellSouth Telecommunications, LLC to AT&T
--   South Central Bell                to AT&T
--   Pacific Bell                      to AT&T
--   Lumen Technologies, Lumen         to CenturyLink
--   Qwest Corporation                 to CenturyLink
-- He also said: "Qwest, a division of Lumen, sold its fiber business to
-- CenturyLink (Lumen) which Lumen then sold to AT&T." That bears on whether
-- a Lumen or Qwest building should supply AT&T fibre as well, and is asked
-- rather than assumed. Nothing here attributes a Lumen building to AT&T.
--
-- Altafiber and Altifibre are NOT recorded. He confirmed they are Cincinnati
-- Bell, but the BDC side has to be a brand string that exists, and the only
-- altafiber brands seen so far are compound names such as altafiber Extended
-- Territory. Statement 1 reports the real candidates so the pairing can be
-- written against a brand that is actually there, rather than one I inferred.
--
-- EVERY KEY PAIR IS CHECKED BEFORE THE INSERT, not after Postgres rejects it.
-- Two earlier runs of compact_and_family_fix failed because my own VALUES
-- list contained a self-identical key pair and a duplicate. Computed here:
--   verizonvirginia to verizon, attflorida to att,
--   southwesternbelltelephone to att, bellsouthtelecommunications to att,
--   southcentralbell to att, pacificbell to att,
--   lumentechnologies to centurylink, lumen to centurylink,
--   qwest to centurylink
-- Nine distinct pairs, none self-identical. Statement 1 prints the action
-- taken for each so a skip is visible.
--
-- WHY THERE IS NO GEOGRAPHIC FILTER FOR CANADA. The extract contains Bell
-- Canada, Bell Aliant and Island Telephone Company. They matched nothing, and
-- I said that was luck rather than design. On reflection the attribution
-- requirement IS the filter and it is a sound one: a building is admitted only
-- if its operator or name resolves to a brand that files with the FCC, and BDC
-- is a US dataset. Inventing a bounding box would be worse, since that is the
-- mistake that once put Alaska in Chennai. Statement 4 reports the coordinate
-- extremes of admitted buildings so an out-of-country point is visible rather
-- than assumed absent.
--
-- FILL HOLES RATHER THAN FAN OUT. Boris: FIOS runs through a subset of
-- Verizon COs, and Verizon now files no DSL at all because it has no new
-- sales and so no filing obligation. Admitting all 545 Verizon COs as fibre
-- sites would offer a FIOS tract a CO that has no FIOS. Admitting them for
-- DSL only would discard every one of them, and would also reduce AT&T's
-- 1,296 buildings to copper when AT&T fibre is the largest single gap at
-- 7,544 unplaced pairs. So an OSM building is used ONLY where no node-derived
-- site of that carrier and technology lies within the 100 mile bound.
-- ---------------------------------------------------------------------------

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('osm_exchange_stage_tbl'), ('osm_name_key_tbl'),
                 ('brand_family_key_tbl'), ('osm_site_config_tbl'),
                 ('carrier_alias_tbl'), ('brand_tech_tbl'),
                 ('provider_tech_site_tbl'), ('carrier_tract_tbl'),
                 ('census_tract_tbl'), ('bdc_carrier_tbl'),
                 ('carrier_brand_scope_tbl'),
                 ('provider_brand_tract_tech_tbl'),
                 ('step4_tech_tbl'),
                 ('carrier_tract_ext_tbl'),
                 ('carrier_trademark_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run osm_exchange_ingest.sql, then carrier_footprint_extension.sql which builds carrier_tract_ext_tbl. Nothing was built.',
          missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


-- ---------------------------------------------------------------------------
-- DEDUPLICATE THE EXTRACT FIRST. Every closed-way exchange building is in it
-- TWICE.
--
-- VERIFIED, not supposed. The 25 km report in statement 4 of the previous run
-- listed five locations, each appearing twice with one id prefixed w and one
-- prefixed a, at identical coordinates. In every one of the five the area id
-- is exactly the way id doubled:
--     a2907988650 = 2 x w1453994325      a2181310010 = 2 x w1090655005
--     a2334577810 = 2 x w1167288905      a2276206304 = 2 x w1138103152
--     a1248584732 = 2 x w624292366
-- That is osmium's area id convention: an area built from a closed way takes
-- the way id doubled, and one built from a relation takes the relation id
-- doubled plus one. So the extract carries each closed-way building as both a
-- way feature and a derived area feature, and osm_exchange_csv.py faithfully
-- writes one CSV row per feature.
--
-- WHY IT MATTERS, AND WHERE IT DOES NOT. It barely moves placement, because a
-- duplicate sits at the same point as its original and so does not change the
-- nearest distance. It wrecks the SECOND nearest site: the second site found
-- for an OSM-placed pair is the duplicate of the first, at the same place.
-- Step 5 is defined as taking the nearest site unless another one under twice
-- the distance has uninterrupted coverage, so a phantom second site at zero
-- extra distance would satisfy that test everywhere and corrupt the rule
-- before it is even written.
--
-- WHAT IS DROPPED. Only an area whose own way or relation is present in the
-- same extract, which is provably the same feature, plus any remaining
-- feature sharing a point to five decimal places AND the same operator and
-- name as a lower id. The second rule catches a POI node mapped inside an
-- already-tagged building. Nothing is dropped for being merely close by.
-- ---------------------------------------------------------------------------
DROP TABLE IF EXISTS osm_feature_keep_tbl;
CREATE TABLE osm_feature_keep_tbl AS
WITH feat AS (
    SELECT DISTINCT s.osm_id, s.lat, s.lon,
           btrim(coalesce(s.operator, '')) AS operator,
           btrim(coalesce(s.name, ''))     AS name
    FROM osm_exchange_stage_tbl s
    WHERE btrim(coalesce(s.telecom, '')) = 'exchange'
      AND s.lat IS NOT NULL AND s.lon IS NOT NULL
), parsed AS (
    SELECT f.osm_id, f.lat, f.lon, f.operator, f.name,
           left(f.osm_id, 1) AS kind,
           CASE WHEN f.osm_id ~ '^[a-z][0-9]+$'
                THEN substr(f.osm_id, 2)::bigint END AS num
    FROM feat f
), area_dup AS (
    SELECT p.osm_id
    FROM parsed p
    WHERE p.kind = 'a' AND p.num IS NOT NULL
      AND (   (p.num % 2 = 0
               AND EXISTS (SELECT 1 FROM parsed q
                           WHERE q.kind = 'w' AND q.num = p.num / 2))
           OR (p.num % 2 = 1
               AND EXISTS (SELECT 1 FROM parsed q
                           WHERE q.kind = 'r' AND q.num = (p.num - 1) / 2)))
), survivor AS (
    SELECT p.*
    FROM parsed p
    WHERE NOT EXISTS (SELECT 1 FROM area_dup d WHERE d.osm_id = p.osm_id)
), coord AS (
    SELECT s.osm_id,
           row_number() OVER (PARTITION BY round(s.lat::numeric, 5),
                                           round(s.lon::numeric, 5),
                                           s.operator, s.name
                              ORDER BY s.osm_id) AS rn
    FROM survivor s
)
SELECT c.osm_id,
       (c.rn = 1) AS is_kept,
       CASE WHEN c.rn = 1 THEN 'a. kept'
            ELSE 'c. dropped, same point and same tags as a lower id'
       END AS reason
FROM coord c
UNION ALL
SELECT d.osm_id, false,
       'b. dropped, osmium area duplicate of its own way or relation'
FROM area_dup d;

CREATE INDEX ofk_osm_ix ON osm_feature_keep_tbl (osm_id) INCLUDE (is_kept);
ANALYZE osm_feature_keep_tbl;

\echo
\echo THE DUPLICATE EXTRACT, AND WHAT IS LEFT AFTER REMOVING IT. Expect the
\echo building counts below to fall by roughly half against the last run. That
\echo is duplicate removal, not lost data.
\echo
SELECT reason, count(*) AS features
FROM osm_feature_keep_tbl GROUP BY reason ORDER BY reason;



\echo
\echo ===========================================================
\echo STATEMENT 1 of 7. Record the pairings you confirmed. EXPECT UNDER FIVE
\echo SECONDS. The action column says what happened to each.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS bell_pairs_tbl;
CREATE TABLE bell_pairs_tbl AS
SELECT v.ipapi_side, v.bdc_side,
       carrier_name_compact(v.ipapi_side) AS ik,
       carrier_name_compact(v.bdc_side) AS bk,
       v.note
FROM (VALUES
 ('Verizon Virginia LLC', 'Verizon',
  'boris 2026-11-28 confirmed: legacy Verizon operating company'),
 ('AT&T Florida', 'AT&T',
  'boris 2026-11-28 confirmed: legacy AT&T operating company'),
 ('Southwestern Bell Telephone', 'AT&T',
  'boris 2026-11-28 confirmed: legacy Bell operating company, now AT&T'),
 ('BellSouth Telecommunications, LLC', 'AT&T',
  'boris 2026-11-28 confirmed: legacy Bell operating company, now AT&T'),
 ('South Central Bell', 'AT&T',
  'boris 2026-11-28 confirmed: legacy Bell operating company, now AT&T'),
 ('Pacific Bell', 'AT&T',
  'boris 2026-11-28 confirmed: legacy Bell operating company, now AT&T'),
 ('Lumen Technologies', 'CenturyLink',
  'boris 2026-11-28 confirmed: Lumen is the current name of CenturyLink'),
 ('Lumen', 'CenturyLink',
  'boris 2026-11-28 confirmed: Lumen is the current name of CenturyLink'),
 ('Qwest Corporation', 'CenturyLink',
  'boris 2026-11-28 confirmed: Qwest is a division of Lumen, which is CenturyLink')
) AS v(ipapi_side, bdc_side, note);

SELECT q.ipapi_side, q.bdc_side, q.ik, q.bk,
       CASE WHEN q.ik IS NULL OR q.bk IS NULL THEN 'skip, a side compacts to nothing'
            WHEN q.ik = q.bk THEN 'skip, already a complete match at tier 1'
            WHEN q.rn > 1 THEN 'skip, duplicate key pair in this list'
            WHEN EXISTS (SELECT 1 FROM carrier_alias_tbl x
                         WHERE x.ipapi_key = q.ik AND x.bdc_key = q.bk)
                 THEN 'skip, already recorded'
            WHEN NOT EXISTS (SELECT 1 FROM bdc_carrier_tbl b
                             WHERE carrier_name_compact(b.brand_name) = q.bk)
                 THEN 'SKIP, the BDC side is not a real brand'
            ELSE 'INSERT' END AS action
FROM (SELECT *, row_number() OVER (PARTITION BY ik, bk ORDER BY ipapi_side) AS rn
      FROM bell_pairs_tbl) q
ORDER BY q.bdc_side, q.ipapi_side;

INSERT INTO carrier_alias_tbl
       (ipapi_side, bdc_side, ipapi_key, bdc_key, status, note)
SELECT q.ipapi_side, q.bdc_side, q.ik, q.bk, 'confirmed', q.note
FROM (SELECT *, row_number() OVER (PARTITION BY ik, bk ORDER BY ipapi_side) AS rn
      FROM bell_pairs_tbl) q
WHERE q.ik IS NOT NULL AND q.bk IS NOT NULL
  AND q.ik <> q.bk
  AND q.rn = 1
  AND EXISTS (SELECT 1 FROM bdc_carrier_tbl b
              WHERE carrier_name_compact(b.brand_name) = q.bk)
  AND NOT EXISTS (SELECT 1 FROM carrier_alias_tbl x
                  WHERE x.ipapi_key = q.ik AND x.bdc_key = q.bk);

\echo
\echo The altafiber brands that actually exist.
\echo
SELECT b.provider_id, b.brand_name,
       carrier_name_compact(b.brand_name) AS brand_key
FROM bdc_carrier_tbl b
WHERE strpos(carrier_name_padded(b.brand_name), ' altafiber ') > 0
   OR strpos(carrier_name_padded(b.brand_name), ' cincinnati ') > 0
ORDER BY b.brand_name;

-- Boris 2026-11-28: "Cincinnati Bell has rebranded as Altafiber."
--
-- The BDC side is NOT named by me. Every brand whose name contains altafiber
-- as a whole word is paired, whatever those strings turn out to be, so the
-- pairing cannot point at a brand I invented. The OSM strings are Altafiber
-- and Altifibre, the latter almost certainly a contributor misspelling, and
-- Cincinnati Bell is included because it is the same company under its former
-- name and may appear in other sources.
INSERT INTO carrier_alias_tbl
       (ipapi_side, bdc_side, ipapi_key, bdc_key, status, note)
SELECT DISTINCT ON (carrier_name_compact(v.ipapi_side),
                    carrier_name_compact(b.brand_name))
       v.ipapi_side, b.brand_name,
       carrier_name_compact(v.ipapi_side), carrier_name_compact(b.brand_name),
       'confirmed',
       'boris 2026-11-28: Cincinnati Bell has rebranded as Altafiber.'
FROM (VALUES ('Altafiber'), ('Altifibre'), ('Cincinnati Bell'))
       AS v(ipapi_side)
CROSS JOIN bdc_carrier_tbl b
WHERE strpos(carrier_name_padded(b.brand_name), ' altafiber ') > 0
  AND carrier_name_compact(v.ipapi_side) IS NOT NULL
  AND carrier_name_compact(b.brand_name) IS NOT NULL
  AND carrier_name_compact(v.ipapi_side)
      <> carrier_name_compact(b.brand_name)
  AND NOT EXISTS (SELECT 1 FROM carrier_alias_tbl x
                  WHERE x.ipapi_key = carrier_name_compact(v.ipapi_side)
                    AND x.bdc_key = carrier_name_compact(b.brand_name));

\echo
\echo The altafiber pairings now recorded.
\echo
SELECT ipapi_side, bdc_side, ipapi_key, bdc_key
FROM carrier_alias_tbl
WHERE note LIKE '%rebranded as Altafiber%'
ORDER BY ipapi_side, bdc_side;

-- ---------------------------------------------------------------------------
-- QWEST AND LUMEN: A LIMITATION RECORDED RATHER THAN FIXED.
--
-- Boris 2026-11-28, on whether a Qwest or Lumen building should supply AT&T
-- fibre after Lumen sold that business: "the normal tendency is that the old
-- operator or acquired company's name is retained on the sections of its
-- network used by the acquirer indefinitely or a very long time. The name is
-- NOT switched shortly after its corporate ownership is switched."
--
-- So an OSM label names the HISTORICAL operator and is weak evidence of
-- current ownership. A building tagged Qwest Corporation may now carry AT&T
-- fibre while Lumen keeps the copper, which would mean technology 10 belongs
-- to CenturyLink and technology 50 to AT&T in the same building.
--
-- THIS IS NOT IMPLEMENTED, DELIBERATELY. The OSM path attributes a building
-- to one (provider, brand) and then fans it across the allowed technologies;
-- splitting attribution per technology is a model change. The whole stake is
-- 18 buildings, 14 tagged Lumen Technologies or Lumen and 4 Qwest
-- Corporation, against the 1,295 AT&T buildings already admitted and 279 for
-- CenturyLink. Rebuilding the model for 18 buildings is not proportionate,
-- so they stay attributed to CenturyLink as Boris confirmed, and the gap is
-- written down here rather than left as something I quietly decided.
--
-- The broader consequence of his point IS worth acting on and is not done
-- either: every unmatched legacy name in the list below may be an acquired
-- network whose current filer differs, which is the same shape as the Bell
-- names he just confirmed. The last report in this statement is that queue.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- TWO MARKS I AM PROPOSING, NOT RULING. Boris asked whether AT&T is
-- dispositive in a name the way Comcast is. He answered "Run 3", so these are
-- added with the evidence for each printed below and a one-row revert, rather
-- than left waiting for a word.
--
-- WHAT THEY FIX. Thirty OSM exchange buildings carry an operator or name with
-- a place appended: AT&T Ohio, AT&T Reno, AT&T Mitchell Central Office, AT&T
-- Ann Arbor Main central office, and Lumen Technologies (thru Qwest
-- Corporation). The compact key of the whole string is attohio or
-- lumentechnologiesthruqwestcorporation, so none of them can match a brand
-- key, and all were being discarded.
--
-- WHY THEY ARE SAFE, as far as I can show. The match is a space delimited
-- phrase, so the mark for AT&T reduces to ' at t ' WITH boundary spaces, and
-- a name like Statt Telecom or Data Transfer cannot match because neither has
-- a space before the a. Both marks also name their BDC brand explicitly, so
-- the arm resolves to a real filer rather than guessing.
--
-- THE BLAST RADIUS IS WIDER THAN OSM, and that is the part to check.
-- carrier_trademark_tbl is also read by the registrant scoring in
-- carrier_asn_match.sql, where a mark makes a registrant a carrier. Adding
-- these means any registrant containing AT&T or Lumen becomes in scope the
-- next time that file runs. Statement 1 prints how many registrants that
-- would newly affect, so the consequence is visible before it happens.
--
-- TO REVERT: delete the two rows from carrier_trademark_tbl and re-run.
-- ---------------------------------------------------------------------------
INSERT INTO carrier_trademark_tbl (mark, bdc_brand_name, note)
SELECT v.mark, v.brand, v.note
FROM (VALUES
 ('AT&T', 'AT&T',
  'claude 2026-11-29, PROPOSED not ruled: boris was asked whether AT&T is dispositive the way Comcast is and said Run 3. Recovers exchange names with a place appended, such as AT&T Ohio and AT&T Mitchell Central Office.'),
 ('Lumen', 'CenturyLink',
  'claude 2026-11-29, PROPOSED not ruled: Lumen resolves to the CenturyLink filer, which is already the recorded pairing for the bare name. Recovers Lumen Technologies (thru Qwest Corporation).'),
 ('American Telephone', 'AT&T',
  'boris 2026-11-29, "Fix AT&T": recovers American Telephone & Telegraph Co., which is AT&T own former name. The padded form of that string is american telephone telegraph co and contains no at t, so the AT&T mark cannot reach it and a separate mark is needed. Two words rather than one, because American alone would match a great many unrelated companies.'),
 ('Bell Telephone of Pennsylvania', 'Verizon',
  'boris 2026-11-29: "Bell Telephone of Pennsylvania is in Verizon now." The full phrase is used as the mark rather than Bell, which appears in Bell Canada, Bell Aliant and Bell Quebec, all Canadian and correctly unmatched, and would also catch any number of unrelated companies.')
) AS v(mark, brand, note)
WHERE NOT EXISTS (SELECT 1 FROM carrier_trademark_tbl k WHERE k.mark = v.mark)
  AND EXISTS (SELECT 1 FROM bdc_carrier_tbl b WHERE b.brand_name = v.brand);

\echo
\echo THE MARKS NOW IN FORCE, and how many exchange features each one reaches.
\echo
\echo A WIDER CONSEQUENCE NOT COUNTED HERE. carrier_trademark_tbl is also read
\echo by the registrant scoring in carrier_asn_match.sql, where a mark makes a
\echo registrant a carrier. So adding AT&T and Lumen will bring any registrant
\echo containing either name into scope the next time that file runs. This
\echo file deliberately does NOT count that: registrant_carrier_tbl belongs to
\echo carrier_asn_match.sql, which has its own 54 case gate over exactly this
\echo question, and reaching into it from here would couple two files that
\echo should stay separate. Re-run that file to see the effect.
\echo
SELECT t.mark, t.bdc_brand_name,
       (SELECT count(DISTINCT k.osm_id) FROM osm_name_key_tbl k
        WHERE strpos(carrier_name_padded(k.raw_text),
                     carrier_name_padded(t.mark)) > 0) AS features_containing_mark
FROM carrier_trademark_tbl t
ORDER BY t.mark;

\echo
\echo READ THAT COLUMN CAREFULLY, BECAUSE I MISREAD IT. It counts every
\echo feature whose text CONTAINS the mark, including the ones a plain key
\echo match already resolved. It is not what the mark recovered. I predicted
\echo the AT&T mark would reach about 30 and the column said 1,321, because
\echo 1,311 of those were already matched on the bare name.
\echo
\echo WHAT THE MARK ACTUALLY RECOVERED is the basis d row in statement 2,
\echo which counts buildings that NOTHING else matched. On 2026-11-29 that
\echo was 10 buildings.

-- A PAIRING FOR COX. The OSM operator tag reads simply Cox, whose compact key
-- is cox, while the BDC brand is Cox Communications, compact key
-- coxcommunications. Four buildings were lost to that.
--
-- The BDC side is NOT named by me: every brand carrying cox as a WHOLE WORD
-- is paired, so the pairing cannot point at a brand I invented, and the run
-- prints what it matched.
INSERT INTO carrier_alias_tbl
       (ipapi_side, bdc_side, ipapi_key, bdc_key, status, note)
SELECT DISTINCT ON (carrier_name_compact(b.brand_name))
       'Cox', b.brand_name, 'cox', carrier_name_compact(b.brand_name),
       'confirmed',
       'claude 2026-11-29: the OSM operator tag reads Cox, the BDC brand is Cox Communications. Matched on cox as a whole word.'
FROM bdc_carrier_tbl b
WHERE strpos(carrier_name_padded(b.brand_name), ' cox ') > 0
  AND carrier_name_compact(b.brand_name) IS NOT NULL
  AND carrier_name_compact(b.brand_name) <> 'cox'
  AND NOT EXISTS (SELECT 1 FROM carrier_alias_tbl x
                  WHERE x.ipapi_key = 'cox'
                    AND x.bdc_key = carrier_name_compact(b.brand_name));

\echo
\echo The Cox pairings now recorded, so you can see which brands were matched.
\echo
SELECT ipapi_side, bdc_side, ipapi_key, bdc_key
FROM carrier_alias_tbl WHERE ipapi_key = 'cox'
ORDER BY bdc_key;



\echo
\echo ===========================================================
\echo STATEMENT 2 of 7. Re-attribute the buildings with the new pairings.
\echo EXPECT UNDER THIRTY SECONDS.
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
    UNION
    -- d. A MARK WHOSE PRESENCE IS DISPOSITIVE. This arm reuses
    -- carrier_trademark_tbl, which already holds boris's rulings for the
    -- registrant side, rather than inventing a second mark table.
    --
    -- WHY IT IS NEEDED. An exchange named "AT&T Ohio" or "AT&T Mitchell
    -- Central Office" cannot match on a compact key, because the compact key
    -- of the whole string is attohio, not att. Thirty buildings were being
    -- discarded for carrying a place name after the operator.
    --
    -- The mark is matched as a SPACE DELIMITED PHRASE against the raw text,
    -- never against the compact key, for the same reason the registrant side
    -- does it that way. The leading and trailing spaces matter: the mark for
    -- AT&T reduces to ' at t ', and without the boundary spaces that would
    -- match inside unrelated words.
    --
    -- It sorts last, so a complete key match, a recorded pairing and a family
    -- match all beat it.
    --
    -- Only marks carrying an explicit bdc_brand_name are used here. Comcast
    -- names Xfinity, so it resolves. Uniti and C Spire are deliberately left
    -- unset by boris, so they cannot resolve a building to a brand and are
    -- skipped rather than guessed at.
    SELECT k.osm_id, k.side, k.raw_text, b.provider_id, b.brand_name,
           'd. a mark you ruled dispositive'
    FROM osm_name_key_tbl k
    JOIN carrier_trademark_tbl t
      ON strpos(carrier_name_padded(k.raw_text),
                carrier_name_padded(t.mark)) > 0
    JOIN brand_family_key_tbl b ON b.brand_name = t.bdc_brand_name
    WHERE t.bdc_brand_name IS NOT NULL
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
                    AND sc.in_scope IS FALSE)
  AND EXISTS (SELECT 1 FROM osm_feature_keep_tbl k
              WHERE k.osm_id = ranked.osm_id AND k.is_kept);

CREATE INDEX oct_osm_ix ON osm_carrier_tbl (osm_id);
CREATE INDEX oct_provider_ix ON osm_carrier_tbl (provider_id, brand_name);
ANALYZE osm_carrier_tbl;

\echo
\echo THE NEXT RULING QUEUE. Exchange names that resolved to NOTHING.
\echo
\echo THIS MOVED, AND THE PREVIOUS VERSION WAS WRONG. It used to run before
\echo attribution and re-derive the matching itself, checking only the alias
\echo and family routes. So it went on listing AT&T Ohio and Lumen
\echo Technologies (thru Qwest Corporation) after the mark arm had already
\echo matched them. It now runs AFTER osm_carrier_tbl is built and simply
\echo asks which kept features are absent from it, so every present arm and
\echo any arm added later is accounted for without this query knowing about
\echo them.
\echo
\echo Counts are per building. Every count before 2026-11-29 was about
\echo double, because the extract carries each closed way twice.
\echo
\echo Each remaining name is likely an acquired network whose current filer
\echo has a different name, so each needs one word from you.
\echo
SELECT k.raw_text, k.side, count(DISTINCT k.osm_id) AS buildings
FROM osm_name_key_tbl k
WHERE EXISTS (SELECT 1 FROM osm_feature_keep_tbl kp
              WHERE kp.osm_id = k.osm_id AND kp.is_kept)
  AND NOT EXISTS (SELECT 1 FROM osm_carrier_tbl c
                  WHERE c.osm_id = k.osm_id)
GROUP BY k.raw_text, k.side
ORDER BY buildings DESC
LIMIT 30;

SELECT basis, count(*) AS rows, count(DISTINCT osm_id) AS buildings
FROM osm_carrier_tbl GROUP BY basis ORDER BY basis;

\echo
\echo The carriers that gained buildings from the new pairings.
\echo
SELECT c.brand_name, count(DISTINCT c.osm_id) AS osm_buildings
FROM osm_carrier_tbl c
WHERE c.brand_name IN ('AT&T', 'Verizon', 'CenturyLink')
GROUP BY c.brand_name ORDER BY osm_buildings DESC;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 7. Set the rule to fill_holes and rebuild the combined
\echo inventory. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
UPDATE osm_site_config_tbl
SET value = 'fill_holes',
    note = 'An OSM building is used only where no node-derived site of that carrier and technology is within the 100 mile bound. Chosen 2026-11-28: fan_out would offer a FIOS tract a Verizon CO with no FIOS, since FIOS runs through a subset of COs; dsl_only would discard all 545 Verizon buildings, because Verizon now files no DSL, and would reduce AT&T 1,296 buildings to copper when AT&T fibre is the largest gap.'
WHERE setting = 'technology_rule';

-- WHICH TECHNOLOGIES AN OSM EXCHANGE BUILDING MAY SERVE.
--
-- Boris ruled on this twice. The second ruling supersedes the first. Both are
-- recorded, because the first one is why this file ever had a gate at all and
-- deleting it would hide the reversal.
--
-- FIRST RULING, boris 2026-11-28:
--   "DSL and fiber, at most. Some will carry only DSL, some only fiber (in
--    cases like Verizon's, where the DSL network has been sold off or shut
--    down)."
-- qualified by:
--   "IIRC, OSM is COs only, not headends or cable-specific plant. If so,
--    cable may be at OSM exchanges only at small local service providers that
--    are telcos historically but added cable for lack of any other
--    contenders. REA companies are a case in point."
-- On that basis I set the allowed set to 10 and 50, excluded 40 outright, and
-- called my first build wrong for having admitted Xfinity 64 cable sites,
-- Spectrum 13 and Lightpath 22.
--
-- SECOND AND CURRENT RULING, boris 2026-11-28:
--   "Much of the coax cable in the USA is now hybrid. I wouldn't focus on the
--    40 vs. 50 distinction. Your original decision to admit cable to OSM
--    sites was correct despite the ostensible limitation of OSM to telephony
--    only, because the large cable MSOs provide telephony as VOiP and
--    contracted wireless."
--
-- That carries two independent reasons, and each would be sufficient alone.
-- The plant reason: US coax is largely hybrid fibre-coax, so 40 and 50 do not
-- denote different buildings and filtering on the difference sorts nothing.
-- The tagging reason: a large MSO IS a telephony operator, by VoIP and by
-- contracted wireless, so a mapper who tags an MSO facility telecom=exchange
-- is not making an error for us to filter out. My "a telephone exchange does
-- not house DOCSIS plant" objection assumed the tag implies an ILEC central
-- office. It does not.
--
-- Technology 40 is therefore admitted, and my first build is reinstated.
-- The allowed set now covers every wireline technology carrier_tract_tbl
-- carries, so this gate removes nothing: what a building is admitted for is
-- decided entirely by what its own brand files with the FCC. The table is
-- kept rather than dropped so that a future reversal is one row, not a
-- rewrite of this file.
CREATE TABLE IF NOT EXISTS osm_tech_allowed_tbl (
    technology smallint PRIMARY KEY,
    note       text NOT NULL);

INSERT INTO osm_tech_allowed_tbl (technology, note)
SELECT v.technology, v.note
FROM (VALUES
 (10, 'boris 2026-11-28: a telephone exchange can carry DSL'),
 (40, 'boris 2026-11-28, second ruling: admitted. US coax is largely hybrid, so 40 and 50 are not different buildings, and the large MSOs are themselves telephony operators by VoIP and contracted wireless, so an MSO facility tagged telecom=exchange is not a tagging error to filter out.'),
 (50, 'boris 2026-11-28: a telephone exchange can carry fibre')
) AS v(technology, note)
WHERE NOT EXISTS (SELECT 1 FROM osm_tech_allowed_tbl k
                  WHERE k.technology = v.technology);

-- Boris 2026-11-28, qualifying the exclusion of cable:
--   "IIRC, OSM is COs only, not headends or cable-specific plant. If so,
--    cable may be at OSM exchanges only at small local service providers that
--    are telcos historically but added cable for lack of any other
--    contenders. REA companies are a case in point, although non-REA
--    companies can behave identically."
--
-- So the blanket exclusion of 40 is right for a cable operator and wrong for
-- a rural telephone company that added cable. The obvious discriminator,
-- whether the brand also files technology 10, does NOT separate them cleanly:
-- Cox files some 10 and is plainly not a rural telco. So this is an
-- EXCEPTION TABLE he rules on, seeded empty, rather than a rule I inferred.
--
-- SUPERSEDED, and now doing nothing. This table existed to let 40 back in for
-- named carriers while 40 was excluded in general. The second ruling admits
-- 40 for everyone, so there is nothing for an exception to grant and the
-- table is inert. It is kept, empty, because it is the mechanism that would
-- be needed again if 40 were ever narrowed, and because dropping a table
-- Boris asked for is not my call. The code that reads it is left in place so
-- that narrowing 40 again requires no new code.
--
-- The REA case it was built for is real and he confirmed it is typical, with
-- examples: RTI in ID, NV, WA and OR; West Carolina Rural Telephone
-- Cooperative in SC; Pioneer Telephone Cooperative in OK; Webster-Calhoun
-- Cooperative Telephone Association in IA; Ben Lomand Connect in TN; and
-- Brooke Telecom Co-operative in Ontario. Those carriers are now served by
-- the general admission of 40 instead of by an exception row.
CREATE TABLE IF NOT EXISTS osm_tech_exception_tbl (
    provider_id integer NOT NULL,
    brand_name  text NOT NULL,
    technology  smallint NOT NULL,
    note        text NOT NULL,
    PRIMARY KEY (provider_id, brand_name, technology));

COMMENT ON TABLE osm_tech_exception_tbl IS
'Providers whose OSM exchange buildings may serve a technology outside osm_tech_allowed_tbl. The case it exists for, per boris: a historically telephone company that added cable because nobody else would serve the area, where the cable plant genuinely sits in the exchange building. Only boris adds rows.';

-- ---------------------------------------------------------------------------
-- WHERE A SECOND CARRIER NOW OPERATES ONE TECHNOLOGY OUT OF A BUILDING.
--
-- boris: "CenturyLink no longer operates retail fiber; it (Lumen) sold this
-- to AT&T. The operator is AT&T. But the operator's name may remain
-- CenturyLink for a long time." Asked whether to MOVE the fibre buildings to
-- AT&T or to attribute them to BOTH carriers, he ruled: "Attributing them to
-- both is the correct solution."
--
-- WHY BOTH IS RIGHT, in the measurements from the run of 2026-11-28. Moving
-- them would have gained 1,910 AT&T fibre tracts and lost the 341
-- CenturyLink fibre tracts whose only site is one of these buildings. Adding
-- gains the 1,910 and loses none. It is also the physically truthful
-- statement: the fibre leaving that building is the same fibre whoever is
-- retailing the service over it, and BDC still shows CenturyLink filing
-- fibre in 2,281 tracts, so stripping CenturyLink of its sites would
-- contradict the footprint we are trying to place.
--
-- THIS TABLE ONLY ADDS. There is deliberately no mode column and no way to
-- express a move, because a move is a different operation with a different
-- risk, and inventing an unused switch for it would be a trap. If a move is
-- ever wanted it needs its own table and its own test.
--
-- The receiving carrier is found through brand_family_key_tbl by compact key,
-- so no provider_id is written down here by me, and the technology must be
-- one the receiving brand actually files, so this cannot invent a footprint.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS osm_tech_also_serves_tbl (
    from_brand_key text     NOT NULL,
    to_brand_key   text     NOT NULL,
    technology     smallint NOT NULL,
    note           text     NOT NULL,
    PRIMARY KEY (from_brand_key, to_brand_key, technology));

INSERT INTO osm_tech_also_serves_tbl
       (from_brand_key, to_brand_key, technology, note)
SELECT v.f, v.t, v.tech, v.note
FROM (VALUES
 ('centurylink', 'att', 50::smallint,
  'boris 2026-11-28: Lumen sold retail fibre to AT&T, so AT&T is the fibre operator even where the building is still labelled CenturyLink, Lumen or Qwest. Ruled as ADD, not move, so CenturyLink keeps its sites. The Lumen and Qwest spellings arrive here already resolved to CenturyLink by the recorded pairings, so they are covered without naming them.')
) AS v(f, t, tech, note)
WHERE NOT EXISTS (SELECT 1 FROM osm_tech_also_serves_tbl k
                  WHERE k.from_brand_key = v.f
                    AND k.to_brand_key = v.t
                    AND k.technology = v.tech);

SELECT setting, value FROM osm_site_config_tbl ORDER BY setting;
SELECT technology, note FROM osm_tech_allowed_tbl ORDER BY technology;
SELECT count(*) AS exceptions_recorded FROM osm_tech_exception_tbl;

SELECT from_brand_key, to_brand_key, technology
FROM osm_tech_also_serves_tbl
ORDER BY from_brand_key, to_brand_key, technology;

\echo
\echo ===========================================================
\echo WHICH BRANDS THE CABLE RULING ADMITS. Every brand with OSM buildings
\echo that files technology 40. These were excluded by the first ruling and
\echo are admitted again by the second, so this is the inventory your reversal
\echo puts back, not a question for you.
\echo
\echo The tracts_10 column is left in only as context on what kind of carrier
\echo each one is. It no longer gates anything, and on your instruction the
\echo 40 against 50 comparison is not computed at all.
\echo ===========================================================
\echo
SELECT c.provider_id, c.brand_name,
       count(DISTINCT c.osm_id) AS osm_buildings,
       (SELECT count(DISTINCT f.tract_geoid) FROM provider_brand_tract_tech_tbl f
        WHERE f.provider_id = c.provider_id AND f.brand_name = c.brand_name
          AND f.technology = 10) AS tracts_10,
       (SELECT count(DISTINCT f.tract_geoid) FROM provider_brand_tract_tech_tbl f
        WHERE f.provider_id = c.provider_id AND f.brand_name = c.brand_name
          AND f.technology = 40) AS tracts_40,
       (SELECT count(DISTINCT f.tract_geoid) FROM provider_brand_tract_tech_tbl f
        WHERE f.provider_id = c.provider_id AND f.brand_name = c.brand_name
          AND f.technology = 50) AS tracts_50
FROM osm_carrier_tbl c
WHERE EXISTS (SELECT 1 FROM brand_tech_tbl bt
              WHERE bt.provider_id = c.provider_id
                AND bt.brand_name = c.brand_name
                AND bt.technology = 40)
GROUP BY c.provider_id, c.brand_name
ORDER BY osm_buildings DESC
LIMIT 25;

\echo
\echo HOW telecom=exchange IS ACTUALLY USED. Buildings attributed to a brand
\echo that files 40 but no 10, so cannot be a telephone company in the old
\echo sense. Under the first ruling this was a leakage test and a long list
\echo would have been bad news. Under the second it is the evidence FOR your
\echo position: mappers do tag MSO facilities as exchanges, which is
\echo consistent with those MSOs being telephony operators by VoIP, and these
\echo buildings are now admitted rather than discarded.
\echo
SELECT c.brand_name, c.raw_text AS osm_said, count(DISTINCT c.osm_id) AS buildings
FROM osm_carrier_tbl c
WHERE EXISTS (SELECT 1 FROM brand_tech_tbl bt
              WHERE bt.provider_id = c.provider_id
                AND bt.brand_name = c.brand_name AND bt.technology = 40)
  AND NOT EXISTS (SELECT 1 FROM brand_tech_tbl bt
                  WHERE bt.provider_id = c.provider_id
                    AND bt.brand_name = c.brand_name AND bt.technology = 10)
GROUP BY c.brand_name, c.raw_text
ORDER BY buildings DESC
LIMIT 20;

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
    WHERE EXISTS (SELECT 1 FROM osm_tech_allowed_tbl a
                  WHERE a.technology = bt.technology)
       OR EXISTS (SELECT 1 FROM osm_tech_exception_tbl e
                  WHERE e.provider_id = c.provider_id
                    AND e.brand_name = c.brand_name
                    AND e.technology = bt.technology)
), also_site AS (
    -- THE SECOND OPERATOR AT A BUILDING. See osm_tech_also_serves_tbl above.
    -- The building keeps its original carrier and ALSO becomes a site for the
    -- carrier that now operates that technology out of it. Boris chose adding
    -- over moving, so nothing is taken away from the labelled carrier.
    SELECT DISTINCT t.provider_id, t.brand_name, tr.technology,
           s.lat, s.lon, c.osm_id,
           coalesce(nullif(btrim(s.name), ''), c.raw_text) AS label
    FROM osm_carrier_tbl c
    JOIN osm_exchange_stage_tbl s ON s.osm_id = c.osm_id
    JOIN osm_tech_also_serves_tbl tr
      ON tr.from_brand_key = carrier_name_compact(c.brand_name)
    JOIN brand_family_key_tbl t
      ON t.brand_key = tr.to_brand_key
    JOIN brand_tech_tbl bt
      ON bt.provider_id = t.provider_id AND bt.brand_name = t.brand_name
     AND bt.technology = tr.technology
    WHERE EXISTS (SELECT 1 FROM osm_tech_allowed_tbl a
                  WHERE a.technology = tr.technology)
      -- do not add a second copy where the building already belongs to the
      -- receiving carrier by its own name
      AND NOT EXISTS (SELECT 1 FROM osm_carrier_tbl x
                      WHERE x.osm_id = c.osm_id
                        AND x.provider_id = t.provider_id
                        AND x.brand_name = t.brand_name)
)
SELECT row_number() OVER (ORDER BY provider_id, technology, source, city,
                                   osm_id) AS site_key,
       provider_id, brand_name, technology, tech_basis, source, osm_id,
       city, region, lat, lon, nodes_aggregated
FROM (
    SELECT provider_id, brand_name, technology, tech_basis,
           city, region, lat, lon, nodes_aggregated,
           'itdk_node' AS source, NULL::text AS osm_id
    FROM provider_tech_site_tbl
    UNION ALL
    SELECT provider_id, brand_name, technology, 'osm_building',
           label, NULL, lat, lon, 1, 'osm_exchange', osm_id
    FROM osm_site
    UNION ALL
    SELECT provider_id, brand_name, technology, 'osm_building_also_serves',
           label, NULL, lat, lon, 1, 'osm_exchange', osm_id
    FROM also_site) q;

CREATE INDEX ptso_pts_ix
  ON provider_tech_site_osm_tbl (provider_id, technology, source);
ANALYZE provider_tech_site_osm_tbl;

SELECT source, count(*) AS sites,
       count(DISTINCT (provider_id, technology)) AS provider_tech_combos
FROM provider_tech_site_osm_tbl GROUP BY source ORDER BY sites DESC;

\echo
\echo WHAT THE ALSO SERVES RULING REACHED. buildings_matched carry the
\echo departing name; sites_added became sites for the receiving carrier,
\echo after checking that the receiving brand really files that technology.
\echo The departing carrier keeps its own sites, which is the point of
\echo adding rather than moving, and kept_for_departing proves it.
\echo
SELECT tr.from_brand_key, tr.to_brand_key, tr.technology,
       (SELECT count(DISTINCT c.osm_id) FROM osm_carrier_tbl c
        WHERE carrier_name_compact(c.brand_name) = tr.from_brand_key)
         AS buildings_matched,
       (SELECT count(*) FROM provider_tech_site_osm_tbl s
        WHERE s.tech_basis = 'osm_building_also_serves'
          AND s.technology = tr.technology
          AND carrier_name_compact(s.brand_name) = tr.to_brand_key)
         AS sites_added,
       (SELECT count(*) FROM provider_tech_site_osm_tbl s
        WHERE s.tech_basis = 'osm_building'
          AND s.technology = tr.technology
          AND carrier_name_compact(s.brand_name) = tr.from_brand_key)
         AS kept_for_departing
FROM osm_tech_also_serves_tbl tr
ORDER BY tr.from_brand_key, tr.to_brand_key, tr.technology;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 7. Coordinate extremes of admitted buildings, so a point
\echo outside the country is visible rather than assumed absent. EXPECT UNDER
\echo FIVE SECONDS.
\echo
\echo There is no bounding box filter here on purpose. The attribution rule is
\echo the filter: a building is admitted only if its name resolves to a brand
\echo that files with the FCC, and BDC is a US dataset. Inventing a box is the
\echo mistake that once put Alaska in Chennai.
\echo ===========================================================
\echo
SELECT round(min(lat)::numeric, 3) AS min_lat,
       round(max(lat)::numeric, 3) AS max_lat,
       round(min(lon)::numeric, 3) AS min_lon,
       round(max(lon)::numeric, 3) AS max_lon,
       count(*) AS osm_sites
FROM provider_tech_site_osm_tbl WHERE source = 'osm_exchange';

\echo
\echo Any admitted building north of the forty-ninth parallel.
\echo
\echo HONEST LIMIT OF THIS TEST. It catches western and central Canada only.
\echo Southern Ontario and Quebec sit BELOW 49 degrees, so Toronto, Windsor
\echo and Chatham would pass it. It is therefore not a Canada detector on its
\echo own. The distance test that follows is the one that generalises.
\echo
SELECT DISTINCT o.brand_name, o.osm_id,
       round(o.lat::numeric, 3) AS lat, round(o.lon::numeric, 3) AS lon
FROM provider_tech_site_osm_tbl o
WHERE o.source = 'osm_exchange' AND o.lat > 49.0 AND o.lon > -130.0
ORDER BY 3 DESC
LIMIT 15;

\echo
\echo HOW FAR EACH ADMITTED BUILDING SITS FROM THE NEAREST US CENSUS TRACT
\echo CENTROID. EXPECT UP TO A MINUTE. A building inside the country sits a
\echo few km from one. A building in another country, or at a broken
\echo coordinate, sits far from any. This uses only data we already hold, so
\echo it is evidence, not an invented bounding box.
\echo
CREATE INDEX IF NOT EXISTS census_tract_lat_ix ON census_tract_tbl (lat);
ANALYZE census_tract_tbl;

DROP TABLE IF EXISTS osm_offshore_tbl;
CREATE TABLE osm_offshore_tbl AS
WITH bldg AS (
    SELECT DISTINCT o.osm_id, o.brand_name, o.lat, o.lon
    FROM provider_tech_site_osm_tbl o
    WHERE o.source = 'osm_exchange')
SELECT b.osm_id, b.brand_name, b.lat, b.lon, n.km AS nearest_us_tract_km
FROM bldg b
LEFT JOIN LATERAL (
    SELECT min(6371 * sqrt(pow(radians(t.lat - b.lat), 2) +
             pow(radians(((t.lon - b.lon + 540) -
               floor((t.lon - b.lon + 540) / 360) * 360) - 180)
             * cos(radians(b.lat)), 2))) AS km
    FROM census_tract_tbl t
    WHERE t.lat BETWEEN b.lat - 2.0 AND b.lat + 2.0
      AND t.lon BETWEEN b.lon - 2.5 AND b.lon + 2.5) n ON true;

SELECT CASE WHEN nearest_us_tract_km IS NULL
                 THEN 'z. no US tract within the search window at all'
            WHEN nearest_us_tract_km < 5   THEN 'a. under 5 km'
            WHEN nearest_us_tract_km < 25  THEN 'b. 5 to 25 km'
            WHEN nearest_us_tract_km < 100 THEN 'c. 25 to 100 km'
            ELSE 'd. over 100 km' END AS distance_to_us,
       count(*) AS buildings
FROM osm_offshore_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo Every admitted building 25 km or more from US ground, named, so a
\echo foreign or broken one is visible rather than buried in a count.
\echo
SELECT brand_name, osm_id, round(lat::numeric, 3) AS lat,
       round(lon::numeric, 3) AS lon,
       round(nearest_us_tract_km::numeric, 1) AS km_to_us
FROM osm_offshore_tbl
WHERE nearest_us_tract_km IS NULL OR nearest_us_tract_km >= 25
ORDER BY nearest_us_tract_km DESC NULLS FIRST, brand_name
LIMIT 25;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 7. Step 4 with the fill_holes rule. EXPECT TWO TO FOUR
\echo MINUTES. A pair takes its nearest NODE site when one is in range, and
\echo falls back to the nearest OSM building only when none is.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step4_osm_tbl;
CREATE TABLE step4_osm_tbl AS
SELECT ct.provider_id, ct.technology, ct.tract_geoid, t.state_usps,
       ct.footprint_source,
       coalesce(nd.site_key, om.site_key) AS site_key,
       CASE WHEN nd.site_key IS NOT NULL THEN 'itdk_node'
            WHEN om.site_key IS NOT NULL THEN 'osm_exchange' END AS site_source,
       coalesce(nd.km, om.km) AS nearest_km,
       CASE WHEN nd.site_key IS NOT NULL THEN nd2.site_key
            ELSE om2.site_key END AS second_site_key,
       CASE WHEN nd.site_key IS NOT NULL THEN nd2.km ELSE om2.km END AS second_km
FROM carrier_tract_ext_tbl ct
JOIN census_tract_tbl t ON t.tract_geoid = ct.tract_geoid
LEFT JOIN LATERAL (
    SELECT q.site_key, q.km FROM (
        SELECT s.site_key,
               6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
                 pow(radians(((s.lon - t.lon + 540) -
                   floor((s.lon - t.lon + 540) / 360) * 360) - 180)
                 * cos(radians(t.lat)), 2)) AS km
        FROM provider_tech_site_osm_tbl s
        WHERE s.provider_id = ct.provider_id AND s.technology = ct.technology
          AND s.source = 'itdk_node'
          AND s.lat BETWEEN t.lat - 1.4474 AND t.lat + 1.4474) q
    WHERE q.km <= 160.9344 ORDER BY q.km LIMIT 1) nd ON true
LEFT JOIN LATERAL (
    SELECT q.site_key, q.km FROM (
        SELECT s.site_key,
               6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
                 pow(radians(((s.lon - t.lon + 540) -
                   floor((s.lon - t.lon + 540) / 360) * 360) - 180)
                 * cos(radians(t.lat)), 2)) AS km
        FROM provider_tech_site_osm_tbl s
        WHERE s.provider_id = ct.provider_id AND s.technology = ct.technology
          AND s.source = 'itdk_node' AND s.site_key <> nd.site_key
          AND s.lat BETWEEN t.lat - 1.4474 AND t.lat + 1.4474) q
    WHERE q.km <= 160.9344 ORDER BY q.km LIMIT 1) nd2 ON true
LEFT JOIN LATERAL (
    SELECT q.site_key, q.km FROM (
        SELECT s.site_key,
               6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
                 pow(radians(((s.lon - t.lon + 540) -
                   floor((s.lon - t.lon + 540) / 360) * 360) - 180)
                 * cos(radians(t.lat)), 2)) AS km
        FROM provider_tech_site_osm_tbl s
        WHERE s.provider_id = ct.provider_id AND s.technology = ct.technology
          AND s.source = 'osm_exchange'
          AND s.lat BETWEEN t.lat - 1.4474 AND t.lat + 1.4474) q
    WHERE q.km <= 160.9344 ORDER BY q.km LIMIT 1) om ON true
LEFT JOIN LATERAL (
    SELECT q.site_key, q.km FROM (
        SELECT s.site_key,
               6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
                 pow(radians(((s.lon - t.lon + 540) -
                   floor((s.lon - t.lon + 540) / 360) * 360) - 180)
                 * cos(radians(t.lat)), 2)) AS km
        FROM provider_tech_site_osm_tbl s
        WHERE s.provider_id = ct.provider_id AND s.technology = ct.technology
          AND s.source = 'osm_exchange' AND s.site_key <> om.site_key
          AND s.lat BETWEEN t.lat - 1.4474 AND t.lat + 1.4474) q
    WHERE q.km <= 160.9344 ORDER BY q.km LIMIT 1) om2 ON true
WHERE t.lat IS NOT NULL AND t.lon IS NOT NULL;

SELECT count(*) AS pairs_built FROM step4_osm_tbl;

CREATE INDEX s4o_provider_tech_ix ON step4_osm_tbl (provider_id, technology);
CREATE INDEX s4o_tract_ix ON step4_osm_tbl (tract_geoid);
ANALYZE step4_osm_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 7. THE HEADLINE. EXPECT UNDER A MINUTE.
\echo
\echo The per-carrier table is the last thing statement 6 prints. One more
\echo statement follows it, so this is NOT the end of the run.
\echo ===========================================================
\echo
-- The OSM row is restricted to the NATIVE footprint so that it is comparable
-- with the node baseline, which was built before any footprint was appended.
-- The appended tracts are reported on their own line below, because counting
-- them in the headline would make the pipeline look like it had improved when
-- what actually happened is that it took on more work.
SELECT 'a. node sites only, native' AS build, count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       count(*) FILTER (WHERE nearest_km > 50) AS over_50km,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_tech_tbl
UNION ALL
SELECT 'b. with OSM, native only', count(*),
       count(*) FILTER (WHERE nearest_km IS NULL),
       count(*) FILTER (WHERE nearest_km > 50),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
FROM step4_osm_tbl WHERE footprint_source = 'native'
UNION ALL
SELECT 'c. the appended extension', count(*),
       count(*) FILTER (WHERE nearest_km IS NULL),
       count(*) FILTER (WHERE nearest_km > 50),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
FROM step4_osm_tbl WHERE footprint_source = 'extension'
UNION ALL
SELECT 'd. everything', count(*),
       count(*) FILTER (WHERE nearest_km IS NULL),
       count(*) FILTER (WHERE nearest_km > 50),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
FROM step4_osm_tbl
ORDER BY 1;

\echo
\echo THE APPENDED FOOTPRINT, and whether the buildings that came with it
\echo actually serve it. An extension tract placed by an OSM building is the
\echo case the ruling was made for: the building sits in the territory it
\echo serves. An extension tract that is unplaced means we took on the tract
\echo without gaining a site for it.
\echo
SELECT footprint_source,
       coalesce(site_source, 'z. unplaced') AS site_source,
       count(*) AS pairs,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl
GROUP BY footprint_source, 2
ORDER BY footprint_source, 2;

\echo
\echo Which source placed each pair.
\echo
SELECT coalesce(site_source, 'z. unplaced') AS site_source,
       count(*) AS pairs,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1) AS pct,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl GROUP BY 1 ORDER BY 1;

\echo
\echo WHAT THE CABLE RULING BOUGHT. Pairs placed by an OSM building, split by
\echo technology. The 40 row is the placement that exists only because you
\echo reversed the cable exclusion; it was zero under the first ruling.
\echo
SELECT technology,
       count(*) FILTER (WHERE site_source = 'osm_exchange') AS placed_by_osm,
       count(*) FILTER (WHERE site_source = 'itdk_node')    AS placed_by_node,
       count(*) FILTER (WHERE site_source IS NULL)          AS unplaced
FROM step4_osm_tbl
GROUP BY technology
ORDER BY technology;

\echo
\echo The OSM sites now held, split by technology and source, so the size of
\echo the cable admission is visible next to the rest.
\echo
SELECT technology, source, count(*) AS sites
FROM provider_tech_site_osm_tbl
GROUP BY technology, source
ORDER BY technology, source;

\echo
\echo THE PHANTOM SECOND SITE, WHICH IS WHY THE DEDUPE HAD TO HAPPEN BEFORE
\echo STEP 5. For every pair placed by an OSM building, how far the SECOND
\echo nearest site sits beyond the first. Before the dedupe a large share of
\echo these were a hair above zero, because the second site found was the
\echo osmium area copy of the very same building. Step 5 takes the nearest
\echo site unless another under TWICE the distance has uninterrupted
\echo coverage, so a second site at zero extra distance would have satisfied
\echo that test everywhere. The under 100 m row should now be empty or close
\echo to it.
\echo
SELECT CASE WHEN second_km IS NULL THEN 'z. no second site in range'
            WHEN second_km - nearest_km < 0.1  THEN 'a. under 100 m further'
            WHEN second_km - nearest_km < 1.0  THEN 'b. under 1 km further'
            WHEN second_km - nearest_km < 10.0 THEN 'c. under 10 km further'
            ELSE 'd. 10 km or more further' END AS second_site_gap,
       count(*) AS pairs
FROM step4_osm_tbl
WHERE site_source = 'osm_exchange'
GROUP BY 1 ORDER BY 1;

\echo
\echo The same gap for pairs placed by a node site, as the control. These
\echo were never affected by the OSM duplication, so this distribution
\echo should look the same as it did before the dedupe.
\echo
SELECT CASE WHEN second_km IS NULL THEN 'z. no second site in range'
            WHEN second_km - nearest_km < 0.1  THEN 'a. under 100 m further'
            WHEN second_km - nearest_km < 1.0  THEN 'b. under 1 km further'
            WHEN second_km - nearest_km < 10.0 THEN 'c. under 10 km further'
            ELSE 'd. 10 km or more further' END AS second_site_gap,
       count(*) AS pairs
FROM step4_osm_tbl
WHERE site_source = 'itdk_node'
GROUP BY 1 ORDER BY 1;

\echo
\echo The carriers OSM helped most, and whether any got worse.
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS pairs,
       count(*) FILTER (WHERE n.nearest_km IS NULL) AS unplaced_before,
       count(*) FILTER (WHERE o.nearest_km IS NULL) AS unplaced_after,
       count(*) FILTER (WHERE o.site_source = 'osm_exchange') AS placed_by_osm
FROM step4_osm_tbl o
JOIN step4_tech_tbl n
  ON n.provider_id = o.provider_id AND n.technology = o.technology
 AND n.tract_geoid = o.tract_geoid
GROUP BY o.provider_id, o.technology
HAVING count(*) FILTER (WHERE n.nearest_km IS NULL)
     > count(*) FILTER (WHERE o.nearest_km IS NULL)
ORDER BY (count(*) FILTER (WHERE n.nearest_km IS NULL)
        - count(*) FILTER (WHERE o.nearest_km IS NULL)) DESC
LIMIT 25;


-- ---------------------------------------------------------------------------
-- STATEMENT 7. THE CENTURYLINK RETAIL FIBRE QUESTION.
--
-- boris 2026-11-28: "CenturyLink no longer operates retail fiber; it (Lumen)
-- sold this to AT&T. The operator is AT&T. But the operator's name may remain
-- CenturyLink for a long time."
--
-- This is consistent with his earlier point that an acquired network keeps the
-- old name on the ground indefinitely, which is exactly why the OSM operator
-- tag still reads CenturyLink or Qwest.
--
-- WHY THIS STATEMENT ONLY MEASURES AND CHANGES NOTHING. Step 4 pairs a
-- (provider_id, technology, tract) taken from BDC with a site held for that
-- same provider and technology. Moving the fibre buildings from CenturyLink to
-- AT&T helps ONLY if the BDC snapshot already shows AT&T filing fibre in that
-- territory. If the snapshot predates the sale and still shows CenturyLink
-- filing it, the same move strips CenturyLink fibre tracts of their only site
-- and hands AT&T buildings in tracts AT&T does not file, which places FEWER
-- pairs, not more. Which of those is true is a fact in the data, so it is
-- measured here rather than assumed, and the reattribution waits for the
-- numbers.
--
-- Nothing below is hardcoded to a provider_id. The two carriers are found by
-- their compact name key, so the query cannot point at an id I invented.
-- ---------------------------------------------------------------------------

\echo
\echo ===========================================================
\echo STATEMENT 7 of 7. THE CENTURYLINK RETAIL FIBRE QUESTION. EXPECT UNDER
\echo A MINUTE. READ ONLY. This statement reattributes nothing.
\echo
\echo Your ruling is that the fibre operator is AT&T even where the building
\echo is still labelled CenturyLink or Qwest. Whether acting on it ADDS
\echo placement depends on which side of the sale our BDC snapshot sits, and
\echo that is a fact, so it is measured before anything is moved.
\echo ===========================================================
\echo
\echo What the two carriers actually file, by technology.
\echo
SELECT carrier_name_compact(b.brand_name) AS brand_key, b.provider_id,
       min(b.brand_name) AS a_brand,
       count(DISTINCT f.tract_geoid) FILTER (WHERE f.technology = 10)
         AS tracts_10,
       count(DISTINCT f.tract_geoid) FILTER (WHERE f.technology = 50)
         AS tracts_50
FROM bdc_carrier_tbl b
JOIN provider_brand_tract_tech_tbl f
  ON f.provider_id = b.provider_id AND f.brand_name = b.brand_name
WHERE carrier_name_compact(b.brand_name) IN ('centurylink', 'att')
GROUP BY 1, 2
ORDER BY 1, 2;

\echo
\echo The CenturyLink buildings at issue, by technology.
\echo
SELECT o.brand_name, o.technology, count(DISTINCT o.osm_id) AS buildings
FROM provider_tech_site_osm_tbl o
WHERE o.source = 'osm_exchange'
  AND carrier_name_compact(o.brand_name) = 'centurylink'
GROUP BY 1, 2
ORDER BY 1, 2;

\echo
\echo THE UPSIDE. AT and T fibre tracts that no site reaches today, and how
\echo many of them have a CenturyLink labelled building within 100 miles.
\echo The second number is what your ruling would actually buy.
\echo
WITH att AS (
    SELECT DISTINCT b.provider_id
    FROM bdc_carrier_tbl b
    WHERE carrier_name_compact(b.brand_name) = 'att'
      AND b.provider_id IS NOT NULL),
cl_site AS (
    SELECT o.lat, o.lon
    FROM provider_tech_site_osm_tbl o
    WHERE o.source = 'osm_exchange' AND o.technology = 50
      AND carrier_name_compact(o.brand_name) = 'centurylink'),
unplaced AS (
    SELECT s.tract_geoid, t.lat, t.lon
    FROM step4_osm_tbl s
    JOIN census_tract_tbl t ON t.tract_geoid = s.tract_geoid
    WHERE s.technology = 50
      AND s.nearest_km IS NULL
      AND s.provider_id IN (SELECT provider_id FROM att))
SELECT count(*) AS att_fibre_tracts_unplaced,
       count(g.near) AS would_gain_from_your_ruling
FROM unplaced u
LEFT JOIN LATERAL (
    SELECT true AS near
    FROM cl_site c
    WHERE 6371 * sqrt(pow(radians(c.lat - u.lat), 2) +
            pow(radians(((c.lon - u.lon + 540) -
              floor((c.lon - u.lon + 540) / 360) * 360) - 180)
            * cos(radians(u.lat)), 2)) <= 160.9344
    LIMIT 1) g ON true;

\echo
\echo THE DOWNSIDE. CenturyLink fibre tracts whose ONLY site today is one of
\echo those same buildings. Moving the buildings to AT and T would unplace
\echo exactly these.
\echo
SELECT count(*) AS centurylink_fibre_pairs_placed_only_by_osm
FROM step4_osm_tbl s
WHERE s.technology = 50
  AND s.site_source = 'osm_exchange'
  AND s.provider_id IN (SELECT DISTINCT b.provider_id FROM bdc_carrier_tbl b
                        WHERE carrier_name_compact(b.brand_name) = 'centurylink'
                          AND b.provider_id IS NOT NULL);


-- ---------------------------------------------------------------------------
-- TWO POINTS FROM BORIS RECORDED HERE SO THEY SURVIVE THE SESSION.
--
-- 1. COMCAST IS A CLEC AND A MAJOR VOIP PROVIDER, and sells mobile under
--    contract, so it may carry filing obligations that are not those of a
--    cable operator. Taken as a caution against reading any technology 10
--    filing as proof of a telephone exchange. The cable decision table above
--    survives the caution on its own evidence rather than by my assurance:
--    Xfinity shows tracts_10 = 0 against tracts_40 = 34,572, and Cox shows
--    tracts_10 = 1 against 6,400. So the discriminator in use is a
--    SUBSTANTIAL technology 10 footprint, not the mere presence of one.
--    NOT VERIFIED BY ME, and not relied on anywhere: whether BDC voice or
--    mobile filings would ever surface as a fixed technology 10 row. The
--    observed zero for Comcast is consistent with them not doing so, which is
--    evidence but not proof.
--
-- 2. SMALL TELCOS THAT ADDED CABLE ARE TYPICAL, not exceptional. His examples,
--    all of which he states have since overbuilt their cable with fibre:
--      RTI, Rural Telecom Inc, in ID, NV, WA and OR
--      West Carolina Rural Telephone Cooperative, WCTEL, in SC
--      Pioneer Telephone Cooperative, OK
--      Webster-Calhoun Cooperative Telephone Association, IA
--      Ben Lomand Connect, TN
--      Brooke Telecom Co-operative, Ontario, Canada
--    The fibre overbuild is why the tracts_40_not_50 column was added above.
--    Where a carrier has overbuilt, its fibre filing already admits the
--    building and a cable exception buys nothing. Brooke Telecom is Canadian
--    and so has no BDC filing; it cannot be admitted by this pipeline at all,
--    which is the attribution rule working as intended.
-- ---------------------------------------------------------------------------

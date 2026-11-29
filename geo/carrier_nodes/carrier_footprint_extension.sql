-- ---------------------------------------------------------------------------
-- APPEND AN ACQUIRED FOOTPRINT TO THE ACQUIRER AS AN EXTENSION.
--
-- boris: "The CenturyLink residential fiber business of course kept its
-- naming, which will change slowly if at all, and should be appended to
-- AT&T's native footprint as an extension."
--
-- This settles the question the previous two evidence files could not. The
-- acquired mass market fibre is still FILED under the CenturyLink name, so it
-- is sitting in CenturyLink's provider id in our snapshot, and the low
-- overlap between the two fibre footprints is explained: the acquired
-- territory never moved to AT&T's id and will not for some time. The
-- treatment is therefore not to wait for the data to catch up but to append
-- CenturyLink's fibre footprint to AT&T's, marked as an extension.
--
-- WHY THIS IS A FOOTPRINT CHANGE AND NOT JUST A SITE CHANGE. The earlier
-- also-serves rule gave AT&T the CenturyLink BUILDINGS. On its own that was
-- the wrong shape: those buildings would have been matched against AT&T's
-- distant NATIVE tracts, up to 100 miles away across a territory boundary,
-- which is what the 1,910 figure really was. Appending the TRACTS as well
-- makes the pair coherent, because the building then serves the territory it
-- is actually in. The two rules only make sense together.
--
-- TECHNOLOGY 50 ONLY. AT&T bought the fibre, not the copper, so CenturyLink
-- keeps its technology 10 footprint entirely.
--
-- NOTHING IS TAKEN AWAY, AND HERE IS THE REAL REASON. boris: "CenturyLink
-- retained all the infrastructure needed to serve business, enterprise,
-- wholesale, backbones and metro rings."
--
-- So the fibre plant in those tracts is still CenturyLink's. What transferred
-- was the residential retail business, not the glass. That is a stronger
-- justification for append over move than the one I originally gave, which
-- was merely that moving lost 341 placed pairs. Even if moving had cost
-- nothing, it would still have been wrong, because it would have claimed
-- CenturyLink has no presence in a tract where it owns the fibre and sells
-- business, wholesale and transit over it.
--
-- A tract can therefore belong to both carriers, and that is not a fudge: one
-- owns the infrastructure and serves business and wholesale from it, the
-- other retails residential service over it.
--
-- ON THE WORD RESIDENTIAL. Boris says the residential fibre business. We
-- CANNOT split residential from business in this data: every fibre row for
-- both carriers carries business_residential_code = X, meaning both, with no
-- other value present in 150,716 CenturyLink rows or 20,807,180 AT&T rows.
-- So the extension takes CenturyLink's whole fibre footprint. That is the
-- right answer if X genuinely means every one of those tracts has
-- residential service, which is what the code asserts. It would be WRONG if
-- our loader flattened the column and some of those tracts are enterprise
-- only. That is NOT YET ESTABLISHED, it is recorded as a known risk in
-- centurylink_fibre_territory.sql, and if the column turns out to have been
-- flattened this extension needs narrowing.
--
-- No provider_id appears anywhere below. Both sides are resolved through
-- brand_family_key_tbl by compact name key.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
        ct_unplaceable integer;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('carrier_tract_tbl'), ('brand_family_key_tbl'),
                 ('brand_tech_tbl'), ('bdc_carrier_tbl'),
                 ('census_tract_tbl'), ('bdc_availability_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Nothing was built.', missing;
    END IF;
    -- CONNECTICUT MUST BE IN THE FOOTPRINT FORM BEFORE ANYTHING IS BUILT.
    --
    -- census_tract_tbl is loaded from the Census 2024 gazetteer, which carries
    -- Connecticut under the 2022 PLANNING REGION county codes 09110 to 09190,
    -- while the BDC footprint carries the older COUNTY codes 09001 to 09015.
    -- connecticut_fix.sql rewrites the 876 tracts into the footprint form on a
    -- verified one to one crosswalk.
    --
    -- coverage_holes.py TRUNCATES and reloads census_tract_tbl, which puts the
    -- planning region codes back. Without this guard that reload would silently
    -- drop 2,273 footprint pairs across 7 providers and nothing in the output
    -- would say so, which is precisely how the problem went unnoticed for days.
    -- The test is whether a Connecticut tract the footprint USES can be
    -- placed, not whether a planning region code exists anywhere. A gazetteer
    -- tract with no footprint counterpart keeps its planning region code
    -- legitimately and costs nothing.
    SELECT count(DISTINCT f.tract_geoid) INTO ct_unplaceable
    FROM provider_brand_tract_tech_tbl f
    WHERE left(f.tract_geoid, 2) = '09'
      AND NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                      WHERE t.tract_geoid = f.tract_geoid);
    IF ct_unplaceable > 0 THEN
        RAISE EXCEPTION
          'the BDC footprint names % Connecticut tracts that census_tract_tbl cannot place. census_tract_tbl is loaded from the Census 2024 gazetteer, which carries Connecticut under the 2022 planning region county codes while BDC carries the older county codes. Run geo/carrier_nodes/connecticut_fix.sql first, or 2,273 footprint pairs are dropped silently. Nothing was built.',
          ct_unplaceable;
    END IF;

    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 3. Record the extension rulings. EXPECT UNDER FIVE
\echo SECONDS.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS carrier_tract_extension_tbl (
    from_brand_key text     NOT NULL,
    to_brand_key   text     NOT NULL,
    technology     smallint NOT NULL,
    note           text     NOT NULL,
    PRIMARY KEY (from_brand_key, to_brand_key, technology));

COMMENT ON TABLE carrier_tract_extension_tbl IS
'Footprint appended from one carrier to another because the second now operates the network the first is still named on. Adds only; the departing carrier keeps everything it files. Only boris adds rows.';

INSERT INTO carrier_tract_extension_tbl
       (from_brand_key, to_brand_key, technology, note)
SELECT v.f, v.t, v.tech, v.note
FROM (VALUES
 ('centurylink', 'att', 50::smallint,
  'boris 2026-11-28: the CenturyLink residential fibre business kept its naming, which will change slowly if at all, and should be appended to AT&T native footprint as an extension. Technology 50 only, because AT&T bought the fibre and not the copper. He later added that CenturyLink no longer operates ANY residential fibre.'),
 ('centurylink', 'brightspeed', 50::smallint,
  'boris 2026-11-28: Virginia fibre is now operated by Brightspeed, not AT&T. Bounded to Virginia by the state scope, because Virginia is the only Brightspeed state he has ruled on.')
) AS v(f, t, tech, note)
WHERE NOT EXISTS (SELECT 1 FROM carrier_tract_extension_tbl k
                  WHERE k.from_brand_key = v.f
                    AND k.to_brand_key = v.t
                    AND k.technology = v.tech);

SELECT from_brand_key, to_brand_key, technology
FROM carrier_tract_extension_tbl
ORDER BY from_brand_key, to_brand_key, technology;

-- ---------------------------------------------------------------------------
-- WHERE THE RECEIVING CARRIER ACTUALLY SELLS THE TECHNOLOGY.
--
-- boris: "AT&T currently offers retail fiber internet across 32 states.
-- (Before acquisitions, 21 states.)" followed by the list below.
--
-- THIS IS A CORRECTION TO THE EXTENSION AS I FIRST WROTE IT. Without a state
-- scope the append was national: CenturyLink is the incumbent in Montana,
-- Wyoming, North and South Dakota and Virginia, none of which are on his
-- list, so AT&T would have been handed fibre tracts in states where it sells
-- no fibre at all. The 21 against 32 split is also the measurement that
-- settles the earlier question, because the 11 state difference IS the
-- acquired territory, and the extension should fill that and nothing else.
--
-- A SCOPE IS MANDATORY, not optional. An extension rule with no scope rows
-- raises below rather than defaulting to the whole country, because a silent
-- national default is how the error above would come back.
--
-- The state codes are transcribed from his message, so two checks guard the
-- transcription: the count must be exactly 32, and every code must appear in
-- census_tract_tbl. A typo would otherwise drop a state silently.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS carrier_tech_state_scope_tbl (
    brand_key  text     NOT NULL,
    technology smallint NOT NULL,
    state_usps text     NOT NULL,
    note       text     NOT NULL,
    PRIMARY KEY (brand_key, technology, state_usps));

COMMENT ON TABLE carrier_tech_state_scope_tbl IS
'States where a carrier actually sells a technology at retail, used to bound an appended footprint. Only boris adds rows.';

-- THE LIST WAS CORRECTED ONCE. boris first gave 32 states, then, when I
-- named the CenturyLink incumbent states that were absent from it, said:
--   "Montana, Wyoming, North Dakota, and South Dakota: AT&T Fiber. The list
--    of states didn't include these."
-- So AT&T fibre is 36 states, the 32 he listed plus those four. The four are
-- marked with their own note so the correction is visible in the data and not
-- just in this comment.
INSERT INTO carrier_tech_state_scope_tbl (brand_key, technology, state_usps, note)
SELECT 'att', 50::smallint, v.st, n.note
FROM (VALUES
 ('AL', 1), ('AZ', 1), ('AR', 1), ('CA', 1), ('CO', 1), ('FL', 1),
 ('GA', 1), ('ID', 1), ('IL', 1), ('IN', 1), ('IA', 1), ('KS', 1),
 ('KY', 1), ('LA', 1), ('MI', 1), ('MN', 1), ('MS', 1), ('MO', 1),
 ('NE', 1), ('NV', 1), ('NM', 1), ('NC', 1), ('OH', 1), ('OK', 1),
 ('OR', 1), ('PA', 1), ('SC', 1), ('TN', 1), ('TX', 1), ('UT', 1),
 ('WA', 1), ('WI', 1),
 ('MT', 2), ('WY', 2), ('ND', 2), ('SD', 2)
) AS v(st, src)
CROSS JOIN LATERAL (SELECT CASE WHEN v.src = 1
  THEN 'boris 2026-11-28: AT&T offers retail fibre across these states, 21 before acquisitions.'
  ELSE 'boris 2026-11-28, correcting the list: Montana, Wyoming, North Dakota and South Dakota are AT&T Fiber and were missing from it. CenturyLink still operates DSL in all four, so this applies to technology 50 only.'
  END AS note) n
WHERE NOT EXISTS (SELECT 1 FROM carrier_tech_state_scope_tbl k
                  WHERE k.brand_key = 'att' AND k.technology = 50
                    AND k.state_usps = v.st);

-- boris: "Viriginia: now operated by Brightspeed." So Virginia's fibre is not
-- AT&T's. It gets its own rule rather than being lumped in, because the
-- operator is a different company.
--
-- ONLY VIRGINIA IS CLAIMED HERE. Brightspeed took over CenturyLink lines in
-- more states than Virginia, but Virginia is the only one boris has ruled on,
-- and the remaining CenturyLink fibre states are listed in the ruling queue
-- at the end of this file rather than guessed at.
INSERT INTO carrier_tech_state_scope_tbl (brand_key, technology, state_usps, note)
SELECT 'brightspeed', 50::smallint, 'VA',
       'boris 2026-11-28: Virginia fibre is now operated by Brightspeed, not AT&T.'
WHERE NOT EXISTS (SELECT 1 FROM carrier_tech_state_scope_tbl k
                  WHERE k.brand_key = 'brightspeed' AND k.technology = 50
                    AND k.state_usps = 'VA');

DO $scope_check$
DECLARE n integer; bad text;
BEGIN
    SELECT count(*) INTO n FROM carrier_tech_state_scope_tbl
    WHERE brand_key = 'att' AND technology = 50;
    IF n <> 36 THEN
        RAISE EXCEPTION
          'the AT&T fibre scope holds % states, expected 36, being the 32 boris listed plus the Montana, Wyoming, North Dakota and South Dakota he added when correcting it. A transcription slip. Nothing was built.', n;
    END IF;

    SELECT count(*) INTO n FROM carrier_tech_state_scope_tbl
    WHERE brand_key = 'brightspeed' AND technology = 50;
    IF n <> 1 THEN
        RAISE EXCEPTION
          'the Brightspeed fibre scope holds % states, expected 1, Virginia being the only one boris has ruled on. Nothing was built.', n;
    END IF;

    SELECT string_agg(s.state_usps, ', ') INTO bad
    FROM carrier_tech_state_scope_tbl s
    WHERE NOT EXISTS (SELECT 1 FROM census_tract_tbl t
                      WHERE t.state_usps = s.state_usps);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION
          'these scope states do not appear in census_tract_tbl, so they are typos or the wrong code system: %. Nothing was built.',
          bad;
    END IF;

    SELECT string_agg(ex.to_brand_key || ' technology ' || ex.technology, ', ')
      INTO bad
    FROM carrier_tract_extension_tbl ex
    WHERE NOT EXISTS (SELECT 1 FROM carrier_tech_state_scope_tbl s
                      WHERE s.brand_key = ex.to_brand_key
                        AND s.technology = ex.technology);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION
          'these extension rules have no state scope, and a scope is mandatory so that an append cannot go national by default: %. Nothing was built.',
          bad;
    END IF;
    RAISE NOTICE 'state scope checks passed, 36 AT&T states and 1 Brightspeed state';
END
$scope_check$;

\echo
\echo WHAT OUR BDC SNAPSHOT THINKS, AGAINST YOUR 32 STATES. in_bdc_not_yours
\echo would mean AT&T files fibre somewhere you did not list, which is a data
\echo problem. in_yours_not_bdc is the acquired territory the snapshot has
\echo not caught up with, and it is what the extension exists to fill.
\echo
WITH att_bdc AS (
    SELECT DISTINCT t.state_usps
    FROM provider_brand_tract_tech_tbl f
    JOIN bdc_carrier_tbl b
      ON b.provider_id = f.provider_id AND b.brand_name = f.brand_name
    JOIN census_tract_tbl t ON t.tract_geoid = f.tract_geoid
    WHERE carrier_name_compact(b.brand_name) = 'att' AND f.technology = 50
), yours AS (
    SELECT state_usps FROM carrier_tech_state_scope_tbl
    WHERE brand_key = 'att' AND technology = 50
)
SELECT (SELECT count(*) FROM att_bdc) AS states_in_bdc,
       (SELECT count(*) FROM yours)   AS states_you_listed,
       (SELECT string_agg(state_usps, ', ' ORDER BY state_usps)
        FROM att_bdc WHERE state_usps NOT IN (SELECT state_usps FROM yours))
         AS in_bdc_not_yours,
       (SELECT string_agg(state_usps, ', ' ORDER BY state_usps)
        FROM yours WHERE state_usps NOT IN (SELECT state_usps FROM att_bdc))
         AS in_yours_not_bdc;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 3. Build the extended footprint. EXPECT UNDER A MINUTE.
\echo
\echo carrier_tract_ext_tbl is carrier_tract_tbl plus the appended tracts,
\echo with a footprint_source column saying which is which, so nothing
\echo downstream has to guess and the native result stays separable.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS carrier_tract_ext_tbl;
CREATE TABLE carrier_tract_ext_tbl AS
SELECT ct.provider_id, ct.technology, ct.tract_geoid,
       'native'::text AS footprint_source
FROM carrier_tract_tbl ct
UNION ALL
SELECT DISTINCT dst.provider_id, ex.technology, src.tract_geoid,
       'extension'::text
FROM carrier_tract_extension_tbl ex
JOIN brand_family_key_tbl bsrc ON bsrc.brand_key = ex.from_brand_key
JOIN carrier_tract_tbl src
  ON src.provider_id = bsrc.provider_id AND src.technology = ex.technology
JOIN brand_family_key_tbl bdst ON bdst.brand_key = ex.to_brand_key
JOIN LATERAL (SELECT bdst.provider_id) dst ON true
-- the appended tract must lie in a state where the receiving carrier actually
-- sells this technology at retail, per carrier_tech_state_scope_tbl
JOIN census_tract_tbl ctr ON ctr.tract_geoid = src.tract_geoid
JOIN carrier_tech_state_scope_tbl sc
  ON sc.brand_key = ex.to_brand_key
 AND sc.technology = ex.technology
 AND sc.state_usps = ctr.state_usps
-- the receiving carrier must really file this technology somewhere, so an
-- extension cannot invent a line of business for it
WHERE EXISTS (SELECT 1 FROM brand_tech_tbl bt
              WHERE bt.provider_id = bdst.provider_id
                AND bt.brand_name = bdst.brand_name
                AND bt.technology = ex.technology)
-- and a tract the receiving carrier already files stays native, so the two
-- sources never describe the same pair twice
  AND NOT EXISTS (SELECT 1 FROM carrier_tract_tbl n
                  WHERE n.provider_id = bdst.provider_id
                    AND n.technology = ex.technology
                    AND n.tract_geoid = src.tract_geoid);

CREATE INDEX cte_provider_tech_ix
  ON carrier_tract_ext_tbl (provider_id, technology);
CREATE INDEX cte_tract_ix ON carrier_tract_ext_tbl (tract_geoid);
ANALYZE carrier_tract_ext_tbl;

SELECT footprint_source, count(*) AS pairs,
       count(DISTINCT provider_id) AS providers
FROM carrier_tract_ext_tbl
GROUP BY footprint_source ORDER BY footprint_source;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 3. What each ruling appended, and the safety checks.
\echo EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT ex.from_brand_key, ex.to_brand_key, ex.technology,
       (SELECT count(*) FROM carrier_tract_ext_tbl e
        JOIN brand_family_key_tbl b
          ON b.provider_id = e.provider_id
        WHERE e.footprint_source = 'extension'
          AND e.technology = ex.technology
          AND b.brand_key = ex.to_brand_key) AS tracts_appended
FROM carrier_tract_extension_tbl ex
ORDER BY ex.from_brand_key, ex.to_brand_key;

\echo
\echo WHAT THE STATE SCOPE KEPT OUT. These are CenturyLink fibre tracts that
\echo would have been appended to AT&T without your 32 state list, in states
\echo where AT&T sells no fibre. Every row here is an error your list caught.
\echo
-- GROUPED BY RULE, which the first version of this report was not. Each rule
-- has its own scope, so the Virginia rule legitimately excludes every state
-- except Virginia. Reporting the union made that look like a national
-- exclusion by the AT&T rule, which it is not.
SELECT ex.to_brand_key AS rule_target, ctr.state_usps,
       count(DISTINCT src.tract_geoid) AS tracts_excluded
FROM carrier_tract_extension_tbl ex
JOIN brand_family_key_tbl bsrc ON bsrc.brand_key = ex.from_brand_key
JOIN carrier_tract_tbl src
  ON src.provider_id = bsrc.provider_id AND src.technology = ex.technology
JOIN census_tract_tbl ctr ON ctr.tract_geoid = src.tract_geoid
WHERE NOT EXISTS (SELECT 1 FROM carrier_tech_state_scope_tbl sc
                  WHERE sc.brand_key = ex.to_brand_key
                    AND sc.technology = ex.technology
                    AND sc.state_usps = ctr.state_usps)
GROUP BY ex.to_brand_key, ctr.state_usps
ORDER BY ex.to_brand_key, tracts_excluded DESC;

\echo
\echo SAFETY CHECK ZERO. No appended tract may sit outside the state scope.
\echo Any row here is a bug.
\echo
-- THIS CHECK WAS WRONG AND REPORTED 2,141 FALSE FAILURES on 2026-11-28.
-- It joined brand_family_key_tbl on provider_id alone. Provider 130077 files
-- under both AT&T and Quantum Fiber, so every appended tract produced a
-- second row keyed quantumfiber, which has no scope, which then failed the
-- NOT EXISTS. The built data was correct throughout; only the check was
-- broken. It now tests against the scope of the rule that did the appending,
-- found through carrier_tract_extension_tbl, rather than against any brand
-- the receiving provider happens to use.
SELECT ctr.state_usps, count(*) AS appended_out_of_scope
FROM carrier_tract_ext_tbl e
JOIN census_tract_tbl ctr ON ctr.tract_geoid = e.tract_geoid
WHERE e.footprint_source = 'extension'
  AND NOT EXISTS (
        SELECT 1
        FROM carrier_tract_extension_tbl ex
        JOIN brand_family_key_tbl bdst
          ON bdst.brand_key = ex.to_brand_key
         AND bdst.provider_id = e.provider_id
        JOIN carrier_tech_state_scope_tbl sc
          ON sc.brand_key = ex.to_brand_key
         AND sc.technology = ex.technology
         AND sc.state_usps = ctr.state_usps
        WHERE ex.technology = e.technology)
GROUP BY ctr.state_usps;

\echo
\echo SAFETY CHECK ONE. The departing carrier must have lost nothing. Any row
\echo here is a bug.
\echo
SELECT ex.from_brand_key, ex.technology, count(*) AS tracts_missing
FROM carrier_tract_extension_tbl ex
JOIN brand_family_key_tbl b ON b.brand_key = ex.from_brand_key
JOIN carrier_tract_tbl src
  ON src.provider_id = b.provider_id AND src.technology = ex.technology
WHERE NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl e
                  WHERE e.provider_id = src.provider_id
                    AND e.technology = src.technology
                    AND e.tract_geoid = src.tract_geoid)
GROUP BY ex.from_brand_key, ex.technology;

\echo
\echo SAFETY CHECK TWO. No pair may appear twice. Any row here is a bug.
\echo
SELECT provider_id, technology, tract_geoid, count(*) AS times
FROM carrier_tract_ext_tbl
GROUP BY provider_id, technology, tract_geoid
HAVING count(*) > 1
LIMIT 10;

\echo
\echo SAFETY CHECK THREE. The native rows must still match carrier_tract_tbl
\echo exactly. The two counts must be equal.
\echo
SELECT (SELECT count(*) FROM carrier_tract_tbl) AS carrier_tract_tbl_rows,
       (SELECT count(*) FROM carrier_tract_ext_tbl WHERE footprint_source = 'native')
         AS native_rows;

\echo
\echo ===========================================================
\echo THE RULING QUEUE. CenturyLink fibre tracts in states that NO rule
\echo covers, so we do not know who operates the fibre.
\echo
\echo You said CenturyLink no longer operates ANY residential fibre. If that
\echo is so then every row here has an operator we have not named, and each
\echo state needs one word from you: AT&T, Brightspeed, or someone else.
\echo Until then these tracts stay with CenturyLink alone.
\echo ===========================================================
\echo
SELECT ctr.state_usps,
       count(DISTINCT src.tract_geoid) AS centurylink_fibre_tracts
FROM carrier_tract_tbl src
JOIN brand_family_key_tbl b
  ON b.provider_id = src.provider_id AND b.brand_key = 'centurylink'
JOIN census_tract_tbl ctr ON ctr.tract_geoid = src.tract_geoid
WHERE src.technology = 50
  AND NOT EXISTS (SELECT 1
                  FROM carrier_tract_extension_tbl ex
                  JOIN carrier_tech_state_scope_tbl sc
                    ON sc.brand_key = ex.to_brand_key
                   AND sc.technology = ex.technology
                  WHERE ex.from_brand_key = 'centurylink'
                    AND ex.technology = src.technology
                    AND sc.state_usps = ctr.state_usps)
GROUP BY ctr.state_usps
ORDER BY centurylink_fibre_tracts DESC;

-- ---------------------------------------------------------------------------
-- WHETHER A RETAINED FOOTPRINT SERVES HOUSEHOLDS OR ONLY BUSINESSES.
--
-- boris: "CenturyLink no longer operates any residential fiber" and
-- "CenturyLink retained all the infrastructure needed to serve business,
-- enterprise, wholesale, backbones and metro rings."
--
-- WHY THIS MATTERS TO THE DELIVERABLE. The purpose of this subsystem is
-- geotargeting by ZIP code, which is aimed at households. A CenturyLink fibre
-- tract is a real tract with real CenturyLink fibre in it, so it belongs in
-- the footprint, but the customers on that fibre are businesses, wholesale
-- buyers and transit. Targeting households on it would reach offices.
--
-- SO IT IS MARKED, NOT DELETED. The footprint stays, and this table records
-- that its residential character is false, which lets the ZIP deliverable
-- exclude it with a join rather than needing the tracts removed. Deleting
-- would also destroy CenturyLink business coverage, which is genuine.
--
-- THIS CONTRADICTS WHAT BDC SAYS, and the contradiction is reported below
-- rather than reconciled quietly. Every one of CenturyLink's 150,716 fibre
-- rows carries business_residential_code = X, meaning business AND
-- residential. The column is not broken, since a sample of the whole table
-- returned X 4,361,197, R 516,793 and B 122,010. So BDC asserts residential
-- availability on this fibre and boris says there is none. The likely
-- explanation is that the filing describes the plant rather than who retails
-- over it, but that is a HYPOTHESIS. What is certain is that the two
-- disagree, and this table takes boris as authoritative.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS carrier_tech_service_tbl (
    brand_key          text     NOT NULL,
    technology         smallint NOT NULL,
    serves_residential boolean  NOT NULL,
    note               text     NOT NULL,
    PRIMARY KEY (brand_key, technology));

COMMENT ON TABLE carrier_tech_service_tbl IS
'Whether a carrier technology reaches households or only businesses and wholesale buyers. Used by the ZIP deliverable to exclude footprint that is real but not residential. Only boris adds rows.';

INSERT INTO carrier_tech_service_tbl
       (brand_key, technology, serves_residential, note)
SELECT 'centurylink', 50::smallint, false,
       'boris 2026-11-28: CenturyLink no longer operates any residential fibre, and retained all the infrastructure needed to serve business, enterprise, wholesale, backbones and metro rings. The fibre and the tracts are real; the customers on it are not households.'
WHERE NOT EXISTS (SELECT 1 FROM carrier_tech_service_tbl k
                  WHERE k.brand_key = 'centurylink' AND k.technology = 50);

\echo
\echo ===========================================================
\echo FOOTPRINT THAT IS REAL BUT NOT RESIDENTIAL. These tracts keep their
\echo carrier, because the fibre and the business customers on it are real,
\echo but they should be excluded from household targeting.
\echo
\echo pairs_affected is what a residential ZIP deliverable would wrongly
\echo include today. Excluding it is a join against carrier_tech_service_tbl,
\echo not a deletion, so CenturyLink business coverage survives.
\echo ===========================================================
\echo
SELECT sv.brand_key, sv.technology, sv.serves_residential,
       (SELECT count(*) FROM carrier_tract_ext_tbl e
        JOIN brand_family_key_tbl b ON b.provider_id = e.provider_id
        WHERE b.brand_key = sv.brand_key
          AND e.technology = sv.technology) AS pairs_affected
FROM carrier_tech_service_tbl sv
WHERE sv.serves_residential IS FALSE
ORDER BY sv.brand_key, sv.technology;

\echo
\echo THE DISAGREEMENT WITH BDC, stated rather than hidden. BDC asserts
\echo residential availability on this same fibre. boris says there is none.
\echo This table takes boris as authoritative; the row below is what BDC
\echo claims, so the conflict is on the record.
\echo
SELECT sv.brand_key, sv.technology,
       a.business_residential_code,
       count(*) AS bdc_rows
FROM carrier_tech_service_tbl sv
JOIN brand_family_key_tbl b ON b.brand_key = sv.brand_key
JOIN bdc_carrier_tbl c
  ON c.provider_id = b.provider_id AND c.brand_name = b.brand_name
JOIN bdc_availability_tbl a
  ON a.carrier_key = c.carrier_key AND a.technology = sv.technology
WHERE sv.serves_residential IS FALSE
GROUP BY sv.brand_key, sv.technology, a.business_residential_code
ORDER BY bdc_rows DESC;

\echo
\echo ===========================================================
\echo WHICH PROVIDER IDS AND BRAND NAMES THIS RULE ACTUALLY TOUCHES.
\echo
\echo Read this carefully. The rules are written against compact brand keys,
\echo but carrier_tract_tbl is keyed on PROVIDER id, and one provider can
\echo file under several brand names. So a rule naming the key att reaches
\echo that provider entire fibre footprint, including tracts it files under
\echo other brand names. That is almost certainly what you want, but it is
\echo not what the rule literally says, so it is printed rather than assumed.
\echo ===========================================================
\echo
SELECT ex.from_brand_key, ex.to_brand_key, ex.technology,
       b.provider_id, b.brand_name,
       carrier_name_compact(b.brand_name) AS brand_key
FROM carrier_tract_extension_tbl ex
JOIN brand_family_key_tbl bk ON bk.brand_key = ex.to_brand_key
JOIN bdc_carrier_tbl b ON b.provider_id = bk.provider_id
WHERE b.brand_name IS NOT NULL
GROUP BY ex.from_brand_key, ex.to_brand_key, ex.technology,
         b.provider_id, b.brand_name
ORDER BY ex.to_brand_key, b.provider_id, b.brand_name;

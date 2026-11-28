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
-- NOTHING IS TAKEN AWAY. CenturyLink keeps every tract it files, consistent
-- with the earlier ruling to add rather than move. A tract can belong to both
-- carriers, which is the truthful description of a network one of them owns
-- and the other still bills for.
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
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('carrier_tract_tbl'), ('brand_family_key_tbl'),
                 ('brand_tech_tbl'), ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Nothing was built.', missing;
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
  'boris 2026-11-28: the CenturyLink residential fibre business kept its naming, which will change slowly if at all, and should be appended to AT&T native footprint as an extension. Technology 50 only, because AT&T bought the fibre and not the copper.')
) AS v(f, t, tech, note)
WHERE NOT EXISTS (SELECT 1 FROM carrier_tract_extension_tbl k
                  WHERE k.from_brand_key = v.f
                    AND k.to_brand_key = v.t
                    AND k.technology = v.tech);

SELECT from_brand_key, to_brand_key, technology
FROM carrier_tract_extension_tbl
ORDER BY from_brand_key, to_brand_key, technology;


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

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
                 ('census_tract_tbl'), ('bdc_carrier_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run osm_exchange_ingest.sql first. Nothing was built.',
          missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 6. Record the pairings you confirmed. EXPECT UNDER FIVE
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

\echo
\echo THE NEXT RULING QUEUE. Exchange names that still match nothing, after
\echo the Bell and altafiber pairings. Per your point about retained names,
\echo each is likely an acquired network whose current filer has a different
\echo name, so each needs one word from you rather than a guess from me.
\echo
SELECT k.raw_text, k.side, count(DISTINCT k.osm_id) AS buildings
FROM osm_name_key_tbl k
WHERE NOT EXISTS (SELECT 1 FROM carrier_alias_tbl x
                  WHERE x.ipapi_key = k.name_key
                    AND x.status IN ('confirmed', 'llm'))
  AND NOT EXISTS (SELECT 1 FROM brand_family_key_tbl b
                  WHERE b.brand_key = k.name_key)
  AND k.family IS NULL
GROUP BY k.raw_text, k.side
ORDER BY buildings DESC
LIMIT 30;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 6. Re-attribute the buildings with the new pairings.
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
                    AND sc.in_scope IS FALSE);

CREATE INDEX oct_osm_ix ON osm_carrier_tbl (osm_id);
CREATE INDEX oct_provider_ix ON osm_carrier_tbl (provider_id, brand_name);
ANALYZE osm_carrier_tbl;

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
\echo STATEMENT 3 of 6. Set the rule to fill_holes and rebuild the combined
\echo inventory. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
UPDATE osm_site_config_tbl
SET value = 'fill_holes',
    note = 'An OSM building is used only where no node-derived site of that carrier and technology is within the 100 mile bound. Chosen 2026-11-28: fan_out would offer a FIOS tract a Verizon CO with no FIOS, since FIOS runs through a subset of COs; dsl_only would discard all 545 Verizon buildings, because Verizon now files no DSL, and would reduce AT&T 1,296 buildings to copper when AT&T fibre is the largest gap.'
WHERE setting = 'technology_rule';

-- Boris 2026-11-28, answering which technologies an OSM exchange may serve:
--   "DSL and fiber, at most. Some will carry only DSL, some only fiber (in
--    cases like Verizon's, where the DSL network has been sold off or shut
--    down)."
--
-- So the ceiling is 10 and 50, and 40 is excluded outright: a telephone
-- exchange does not house DOCSIS cable plant. My first build admitted these
-- buildings for every technology their brand files, which gave Xfinity 64
-- cable sites, Spectrum 13 and Lightpath 22 from telecom=exchange buildings.
-- That was wrong.
--
-- Which of 10 and 50 a particular building carries is NOT knowable from OSM,
-- and Boris says it varies. So both are admitted where the brand files both,
-- and the intersection with what the brand files does the rest by itself:
-- Verizon files only 50, so its COs are admitted only as fibre, which is
-- right now that its DSL is withdrawn.
CREATE TABLE IF NOT EXISTS osm_tech_allowed_tbl (
    technology smallint PRIMARY KEY,
    note       text NOT NULL);

INSERT INTO osm_tech_allowed_tbl (technology, note)
SELECT v.technology, v.note
FROM (VALUES
 (10, 'boris 2026-11-28: a telephone exchange can carry DSL'),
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
-- Default behaviour is unchanged until a row is added.
CREATE TABLE IF NOT EXISTS osm_tech_exception_tbl (
    provider_id integer NOT NULL,
    brand_name  text NOT NULL,
    technology  smallint NOT NULL,
    note        text NOT NULL,
    PRIMARY KEY (provider_id, brand_name, technology));

COMMENT ON TABLE osm_tech_exception_tbl IS
'Providers whose OSM exchange buildings may serve a technology outside osm_tech_allowed_tbl. The case it exists for, per boris: a historically telephone company that added cable because nobody else would serve the area, where the cable plant genuinely sits in the exchange building. Only boris adds rows.';

SELECT setting, value FROM osm_site_config_tbl ORDER BY setting;
SELECT technology, note FROM osm_tech_allowed_tbl ORDER BY technology;
SELECT count(*) AS exceptions_recorded FROM osm_tech_exception_tbl;

\echo
\echo ===========================================================
\echo THE CABLE DECISION TABLE. Every brand with OSM buildings that files
\echo technology 40, with the evidence for telling a rural telco that added
\echo cable from a cable operator.
\echo
\echo A historic telephone company shows a SUBSTANTIAL tracts_10 beside its
\echo tracts_40. A cable operator shows little or none. Where you want the
\echo buildings admitted as cable, the ruling is one INSERT into
\echo osm_tech_exception_tbl.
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
\echo TESTING YOUR RECOLLECTION THAT OSM IS COS ONLY. Buildings attributed to
\echo a brand that files 40 but NO 10, which cannot be a telephone company.
\echo If this list is long, telecom=exchange is being used for headends too.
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
    FROM osm_site) q;

CREATE INDEX ptso_pts_ix
  ON provider_tech_site_osm_tbl (provider_id, technology, source);
ANALYZE provider_tech_site_osm_tbl;

SELECT source, count(*) AS sites,
       count(DISTINCT (provider_id, technology)) AS provider_tech_combos
FROM provider_tech_site_osm_tbl GROUP BY source ORDER BY sites DESC;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. Coordinate extremes of admitted buildings, so a point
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
\echo Any admitted building north of the forty-ninth parallel, which outside
\echo Alaska and a few border towns would be Canada.
\echo
SELECT DISTINCT o.brand_name, o.osm_id,
       round(o.lat::numeric, 3) AS lat, round(o.lon::numeric, 3) AS lon
FROM provider_tech_site_osm_tbl o
WHERE o.source = 'osm_exchange' AND o.lat > 49.0 AND o.lon > -130.0
ORDER BY o.lat DESC
LIMIT 15;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. Step 4 with the fill_holes rule. EXPECT TWO TO FOUR
\echo MINUTES. A pair takes its nearest NODE site when one is in range, and
\echo falls back to the nearest OSM building only when none is.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step4_osm_tbl;
CREATE TABLE step4_osm_tbl AS
SELECT ct.provider_id, ct.technology, ct.tract_geoid, t.state_usps,
       coalesce(nd.site_key, om.site_key) AS site_key,
       CASE WHEN nd.site_key IS NOT NULL THEN 'itdk_node'
            WHEN om.site_key IS NOT NULL THEN 'osm_exchange' END AS site_source,
       coalesce(nd.km, om.km) AS nearest_km,
       CASE WHEN nd.site_key IS NOT NULL THEN nd2.site_key
            ELSE om2.site_key END AS second_site_key,
       CASE WHEN nd.site_key IS NOT NULL THEN nd2.km ELSE om2.km END AS second_km
FROM carrier_tract_tbl ct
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
\echo STATEMENT 6 of 6. THE HEADLINE. EXPECT UNDER A MINUTE.
\echo
\echo THE COMPLETION SIGNAL is the per-carrier table followed by your prompt.
\echo ===========================================================
\echo
SELECT 'node sites only' AS build, count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       count(*) FILTER (WHERE nearest_km > 50) AS over_50km,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_tech_tbl
UNION ALL
SELECT 'with OSM filling holes', count(*),
       count(*) FILTER (WHERE nearest_km IS NULL),
       count(*) FILTER (WHERE nearest_km > 50),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
FROM step4_osm_tbl;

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

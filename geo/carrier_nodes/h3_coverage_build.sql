-- ---------------------------------------------------------------------------
-- H3 COVERAGE BUILD. Which resolution 8 hexagons each carrier serves, per
-- technology, plus which hexagons hold any BDC location at all.
--
-- WHY. The hexagon version of step 5 tests whether the path from a tract to
-- a site crosses territory the carrier does not serve. In hexagons that needs
-- two sets:
--
--   carrier_hex_tbl   the hexagons a carrier serves with a technology. A
--                     hexagon on the path that is NOT in this set, but does
--                     hold locations, is a gap.
--   bdc_hex_any_tbl   every hexagon holding at least one BDC location under
--                     any technology, wireless included. A hexagon on the
--                     path that is in NEITHER set holds no locations at all,
--                     such as water, park or empty land, and is UNKNOWN, not
--                     a gap. That mirrors the tract rule, where a sample off
--                     the tract grid is unknown rather than unserved. It is
--                     my translation of the one tract rule into hexagons and
--                     is stated here so it can be ruled on.
--
-- THE FOOTPRINT IS THE ONE ALREADY DECIDED, not a new one. A native hexagon
-- is admitted only where its tract is in carrier_tract_ext_tbl for that
-- provider and technology, so the hexagon set agrees with the tract set step
-- 4 and step 5 used. Extension hexagons follow the same rulings as the tract
-- extension: a hexagon CenturyLink files fibre in is added to AT&T only where
-- the tract lies in one of the states in carrier_tech_state_scope_tbl, with
-- the state taken from census_tract_tbl rather than the availability row.
--
-- COST, MEASURED NOT ESTIMATED. h3_probe.sql read one typical source file of
-- 1,568,940 rows in 6.8 s, which scales to about 37 minutes for all 519
-- million rows. This file does more per row than that probe did, so it will
-- be slower by an amount I have not measured. Each file prints its own time
-- and a projection from the files already done, weighted by row count.
--
-- PRE-MORTEM, and what each finding changed.
--
-- 1. A cancel must not forfeit the work. Each of the 333 source files is
--    processed and COMMITted separately by a procedure, and re-running resumes
--    at the first file not recorded in h3_coverage_done_tbl.
--
-- 2. Stale inputs must not be mixed with fresh ones. The build depends on
--    carrier_tract_ext_tbl, the extension rules, the state scope and the BDC
--    files themselves. Each has its own fingerprint, and if any has changed
--    the run STOPS, names it, and asks for rebuild=yes. Tested by removing
--    one extension tract.
--
-- 3. One hexagon can appear in several files, at a state border or under
--    several technologies. Every insert is ON CONFLICT against a primary key,
--    and a native row wins over an extension row for the same hexagon.
--
-- 4. Without an index on source_file_id, reading one file would scan all 519
--    million rows 333 times. The precheck BLOCKS if that index is absent.
--
-- 5. A source file the loader recorded with no row count is still marked
--    done rather than retried forever.
--
-- 6. After the build, two completeness checks BLOCK nothing but are printed
--    prominently: every provider and technology in carrier_tract_ext_tbl must
--    have at least one hexagon, and every carrier hexagon must also be in
--    bdc_hex_any_tbl.
--
-- 7. FILE 1 OF THE FIRST REAL RUN TOOK OVER 17 MINUTES, and the ten row
--    fixture could not have shown a plan problem. See the comment on the
--    procedure, which also records that my diagnosis of it was wrong.
--
-- 8. COMPLETED WORK IS NEVER DISCARDED WITHOUT CONSENT. See the fingerprint
--    block in statement 1.
--
-- NOT CHECKED HERE: whether the h3_res8_id values are valid H3 cells. The
-- probe found all 1,568,940 sampled values in resolution 8 form; the Python
-- walk will reject any value h3 itself cannot parse.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_availability_tbl'), ('bdc_source_file_tbl'),
                 ('bdc_carrier_tbl'), ('carrier_tract_ext_tbl'),
                 ('carrier_tract_extension_tbl'),
                 ('carrier_tech_state_scope_tbl'), ('brand_family_key_tbl'),
                 ('census_tract_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run carrier_footprint_extension.sql first. Nothing was built.',
          missing;
    END IF;

    IF current_setting('server_version_num')::int < 110000 THEN
        RAISE EXCEPTION
          'this file needs PostgreSQL 11 or later, because it COMMITs between files from inside a procedure. Nothing was built.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_indexes
                   WHERE tablename = 'bdc_availability_tbl'
                     AND indexdef ILIKE '%(source_file_id%') THEN
        RAISE EXCEPTION
          'no index leads with source_file_id on bdc_availability_tbl, so each of the 333 files would scan all rows. Nothing was built.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM carrier_tract_ext_tbl) THEN
        RAISE EXCEPTION
          'carrier_tract_ext_tbl is empty. Run carrier_footprint_extension.sql. Nothing was built.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 4. The tables, the extension rules in provider terms,
\echo and the input fingerprint. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS carrier_hex_tbl (
    provider_id      integer  NOT NULL,
    technology       smallint NOT NULL,
    h3_res8_id       text     NOT NULL,
    footprint_source text     NOT NULL,
    PRIMARY KEY (provider_id, technology, h3_res8_id));

COMMENT ON TABLE carrier_hex_tbl IS
'Resolution 8 H3 hexagons in which a provider offers a wireline technology, consistent with carrier_tract_ext_tbl. footprint_source is native, or extension where a ruled acquisition appends another filer. Built by h3_coverage_build.sql.';

CREATE TABLE IF NOT EXISTS bdc_hex_any_tbl (
    h3_res8_id text PRIMARY KEY);

COMMENT ON TABLE bdc_hex_any_tbl IS
'Every resolution 8 H3 hexagon holding at least one BDC location under any technology. A hexagon absent from here holds no locations, so on a step 5 path it is unknown rather than a gap.';

CREATE TABLE IF NOT EXISTS h3_coverage_done_tbl (
    source_file_id smallint PRIMARY KEY,
    rows_in_file   bigint      NOT NULL,
    seconds        numeric     NOT NULL,
    done_at        timestamptz NOT NULL DEFAULT now());

CREATE TABLE IF NOT EXISTS h3_coverage_meta_tbl (
    fingerprint text        NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now());

-- The extension rules restated in provider ids, because the availability rows
-- carry a carrier_key that resolves to a provider id, not a brand key.
DROP TABLE IF EXISTS h3_extension_rule_tbl;
CREATE TABLE h3_extension_rule_tbl AS
SELECT DISTINCT bsrc.provider_id AS source_provider_id,
       bdst.provider_id AS target_provider_id,
       ex.technology, ex.to_brand_key
FROM carrier_tract_extension_tbl ex
JOIN brand_family_key_tbl bsrc ON bsrc.brand_key = ex.from_brand_key
JOIN brand_family_key_tbl bdst ON bdst.brand_key = ex.to_brand_key;

-- ANALYSED, because not doing so caused the first failure on the real data.
-- Unanalysed, this one row table was planned as 1,160 rows, which led the
-- planner to drive a nested loop through the tract index of the 519 million
-- row table for every source file.
ANALYZE h3_extension_rule_tbl;
ANALYZE carrier_tech_state_scope_tbl;
ANALYZE carrier_tract_ext_tbl;

SELECT source_provider_id, target_provider_id, technology, to_brand_key
FROM h3_extension_rule_tbl
ORDER BY 1, 2, 3;

-- NOTHING ALREADY BUILT IS DISCARDED WITHOUT CONSENT.
--
-- The first two versions of this file TRUNCATED all output automatically
-- whenever the stored fingerprint differed from the current one. That is a
-- destructive action taken without asking, and it had two ways to fire on
-- valid, finished work:
--
--   a. Version 2 added a build version string to the fingerprint, so running
--      it after a COMPLETED version 1 build would have thrown away 23.5
--      minutes of correct output, although the two versions compute the same
--      result. Nobody would have been asked.
--
--   b. Two of the four parts of the fingerprint used string_agg(... ORDER BY
--      1). Inside an aggregate, ORDER BY 1 sorts by the constant 1, NOT by the
--      first column, so the rows were concatenated in whatever order the scan
--      returned them. h3_extension_rule_tbl is dropped and recreated on every
--      run, so its row order, and therefore the fingerprint, could change with
--      no input changing at all.
--
-- NOW: each input has its own fingerprint, every aggregate is ordered by every
-- column, and a mismatch STOPS the run, names the input that changed, and
-- says how to rebuild. The only things that rebuild without asking are a
-- first run with nothing in the tables, and an explicit rebuild=yes.
--
-- A FINGERPRINT FROM AN EARLIER VERSION cannot be checked, because of (b).
-- If the build it describes is COMPLETE, its output is KEPT and the current
-- fingerprints are recorded against it. That rests on an ASSUMPTION, stated
-- in the notice: that the inputs have not changed since that build ran. If
-- the earlier build is INCOMPLETE, the run stops and asks for rebuild=yes,
-- because a partial result of unknown provenance should not be resumed.
--
-- To rebuild:  psql -X -v rebuild=yes -f /home/boris/geo/src/claude/geo/carrier_nodes/h3_coverage_build.sql
\if :{?rebuild}
SELECT set_config('h3.rebuild', :'rebuild', false) AS rebuild_setting;
\else
SELECT set_config('h3.rebuild', 'no', false) AS rebuild_setting;
\endif

DO $fingerprint$
DECLARE
    v_ext     text;
    v_rule    text;
    v_scope   text;
    v_files   text;
    v_fp      text;
    v_old     text;
    v_rebuild boolean := coalesce(current_setting('h3.rebuild', true), 'no') = 'yes';
    n_done    integer;
    n_total   integer;
    changed   text;
BEGIN
    SELECT md5(coalesce(string_agg(provider_id || ':' || technology || ':'
                                   || tract_geoid || ':' || footprint_source,
                                   ',' ORDER BY provider_id, technology,
                                   tract_geoid, footprint_source), ''))
      INTO v_ext FROM carrier_tract_ext_tbl;
    SELECT md5(coalesce(string_agg(source_provider_id || ':'
                                   || target_provider_id || ':' || technology
                                   || ':' || to_brand_key, ','
                                   ORDER BY source_provider_id,
                                   target_provider_id, technology,
                                   to_brand_key), ''))
      INTO v_rule FROM h3_extension_rule_tbl;
    SELECT md5(coalesce(string_agg(brand_key || ':' || technology || ':'
                                   || state_usps, ','
                                   ORDER BY brand_key, technology,
                                   state_usps), ''))
      INTO v_scope FROM carrier_tech_state_scope_tbl;
    SELECT md5(coalesce(string_agg(source_file_id || ':'
                                   || coalesce(row_count, -1), ','
                                   ORDER BY source_file_id), ''))
      INTO v_files FROM bdc_source_file_tbl;

    v_fp := 'v3:' || v_ext || ':' || v_rule || ':' || v_scope || ':' || v_files;

    SELECT fingerprint INTO v_old FROM h3_coverage_meta_tbl
    ORDER BY created_at DESC LIMIT 1;
    SELECT count(*) INTO n_done FROM h3_coverage_done_tbl;
    SELECT count(*) INTO n_total FROM bdc_source_file_tbl;

    IF v_rebuild THEN
        TRUNCATE carrier_hex_tbl, bdc_hex_any_tbl, h3_coverage_done_tbl;
        DELETE FROM h3_coverage_meta_tbl;
        INSERT INTO h3_coverage_meta_tbl (fingerprint) VALUES (v_fp);
        RAISE NOTICE 'rebuild=yes: all previous output was discarded as requested, and the build starts from empty';

    ELSIF v_old IS NULL AND n_done = 0 THEN
        TRUNCATE carrier_hex_tbl, bdc_hex_any_tbl, h3_coverage_done_tbl;
        INSERT INTO h3_coverage_meta_tbl (fingerprint) VALUES (v_fp);
        RAISE NOTICE 'first run, starting from empty';

    ELSIF v_old = v_fp THEN
        RAISE NOTICE 'inputs unchanged, resuming: % of % files already done',
            n_done, n_total;

    ELSIF v_old IS NULL OR v_old NOT LIKE 'v3:%' THEN
        IF n_done = n_total THEN
            DELETE FROM h3_coverage_meta_tbl;
            INSERT INTO h3_coverage_meta_tbl (fingerprint) VALUES (v_fp);
            RAISE NOTICE 'KEPT a COMPLETE build of all % files made by an earlier version of this file. Its fingerprint cannot be verified, because that version ordered it unreliably, so this ASSUMES the inputs have not changed since that build. If they have, rerun with rebuild=yes.',
                n_total;
        ELSE
            RAISE EXCEPTION
              'an INCOMPLETE build of % of % files exists, made by an earlier version of this file whose fingerprint cannot be verified. It was not resumed and NOTHING WAS DISCARDED. To discard it and rebuild, run: psql -X -v rebuild=yes -f /home/boris/geo/src/claude/geo/carrier_nodes/h3_coverage_build.sql',
              n_done, n_total;
        END IF;

    ELSE
        changed := concat_ws(', ',
            CASE WHEN split_part(v_old, ':', 2) <> v_ext
                 THEN 'the tract footprint carrier_tract_ext_tbl' END,
            CASE WHEN split_part(v_old, ':', 3) <> v_rule
                 THEN 'the extension rules' END,
            CASE WHEN split_part(v_old, ':', 4) <> v_scope
                 THEN 'the state scope carrier_tech_state_scope_tbl' END,
            CASE WHEN split_part(v_old, ':', 5) <> v_files
                 THEN 'the BDC source files' END);
        RAISE EXCEPTION
          'inputs changed since the existing coverage was built: %. % of % files are built under the old inputs. NOTHING WAS DISCARDED. To discard it and rebuild, run: psql -X -v rebuild=yes -f /home/boris/geo/src/claude/geo/carrier_nodes/h3_coverage_build.sql',
          changed, n_done, n_total;
    END IF;
END
$fingerprint$;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. Read every source file once. NO ESTIMATE FROM ME:
\echo each file prints its own time and a projection for the remainder,
\echo computed from the files already done and weighted by row count.
\echo
\echo A CANCEL COSTS AT MOST ONE FILE. Re-running this file resumes.
\echo ===========================================================
\echo
-- THE PER FILE WORK, REWRITTEN after the first real run stalled on file 1.
--
-- Version 1 ran three statements per file, each reading bdc_availability_tbl
-- again. On Boris's machine file 1 had not finished after 17 minutes, and an
-- EXPLAIN of the extension statement, run from another session with a
-- literal file number, showed a nested loop driving through the TRACT index.
-- I concluded that every file would cost the same and the build would never
-- finish. THAT WAS WRONG: the run completed all 333 files in 23.5 minutes and
-- passed every completeness check. So the plan the procedure actually
-- executed was not the one that EXPLAIN showed, and which plan ran is not
-- known. The 17 minutes may have been file 1 alone or contention with
-- check_range_splits, which was running at the time; the per file seconds in
-- h3_coverage_done_tbl would say which.
--
-- Version 2 is kept because it is MEASURED faster in the sandbox, reading the
-- big table once per file instead of three times, and because it cannot
-- choose that plan. It is PROVEN to give identical output to version 1. The
-- staging join is a LEFT JOIN so that a location whose carrier_key has no
-- bdc_carrier_tbl row still counts in bdc_hex_any_tbl, as it did in version
-- 1; on Boris's database a foreign key should make that impossible, but the
-- equivalence should not depend on it.
-- Each file is read ONCE, through the source_file_id index, into a temporary
-- table with NO index, which is then analysed. The three statements read only
-- that table, so there is no index on it for a nested loop to probe, and the
-- big table is touched once per file instead of three times. The statements
-- run through EXECUTE so each is planned against the current file statistics
-- rather than reusing a plan cached for an earlier file.
CREATE OR REPLACE PROCEDURE h3_coverage_build_files()
LANGUAGE plpgsql AS $proc$
DECLARE
    f          record;
    t0         timestamptz;
    secs       numeric;
    n_total    integer;
    n_done     integer;
    rows_total numeric;
    rows_done  numeric;
    secs_done  numeric;
    staged     bigint;
BEGIN
    SELECT count(*), coalesce(sum(coalesce(row_count, 0)), 0)
      INTO n_total, rows_total
    FROM bdc_source_file_tbl;

    CREATE TEMP TABLE IF NOT EXISTS h3_file_rows_tmp (
        provider_id integer,
        technology  smallint,
        tract_geoid text,
        h3_res8_id  text);

    FOR f IN
        SELECT s.source_file_id, s.source_file,
               coalesce(s.row_count, 0) AS row_count
        FROM bdc_source_file_tbl s
        WHERE NOT EXISTS (SELECT 1 FROM h3_coverage_done_tbl d
                          WHERE d.source_file_id = s.source_file_id)
        ORDER BY s.source_file_id
    LOOP
        t0 := clock_timestamp();

        TRUNCATE h3_file_rows_tmp;
        EXECUTE
          'INSERT INTO h3_file_rows_tmp (provider_id, technology, tract_geoid, h3_res8_id)
           SELECT c.provider_id, a.technology, a.tract_geoid, a.h3_res8_id
           FROM bdc_availability_tbl a
           LEFT JOIN bdc_carrier_tbl c ON c.carrier_key = a.carrier_key
           WHERE a.source_file_id = $1
             AND a.h3_res8_id IS NOT NULL'
          USING f.source_file_id;
        GET DIAGNOSTICS staged = ROW_COUNT;
        ANALYZE h3_file_rows_tmp;

        EXECUTE
          'INSERT INTO bdc_hex_any_tbl (h3_res8_id)
           SELECT DISTINCT h3_res8_id FROM h3_file_rows_tmp
           ON CONFLICT (h3_res8_id) DO NOTHING';

        EXECUTE
          'INSERT INTO carrier_hex_tbl
                  (provider_id, technology, h3_res8_id, footprint_source)
           SELECT DISTINCT r.provider_id, r.technology, r.h3_res8_id, ''native''
           FROM h3_file_rows_tmp r
           JOIN carrier_tract_ext_tbl e
             ON e.provider_id = r.provider_id
            AND e.technology = r.technology
            AND e.tract_geoid = r.tract_geoid
            AND e.footprint_source = ''native''
           WHERE r.technology IN (10, 40, 50)
           ON CONFLICT (provider_id, technology, h3_res8_id)
           DO UPDATE SET footprint_source = ''native''
           WHERE carrier_hex_tbl.footprint_source <> ''native''';

        EXECUTE
          'INSERT INTO carrier_hex_tbl
                  (provider_id, technology, h3_res8_id, footprint_source)
           SELECT DISTINCT x.target_provider_id, r.technology, r.h3_res8_id,
                  ''extension''
           FROM h3_file_rows_tmp r
           JOIN h3_extension_rule_tbl x
             ON x.source_provider_id = r.provider_id
            AND x.technology = r.technology
           JOIN census_tract_tbl t ON t.tract_geoid = r.tract_geoid
           JOIN carrier_tech_state_scope_tbl sc
             ON sc.brand_key = x.to_brand_key
            AND sc.technology = x.technology
            AND sc.state_usps = t.state_usps
           WHERE EXISTS (SELECT 1 FROM carrier_tract_ext_tbl e
                         WHERE e.provider_id = x.target_provider_id
                           AND e.technology = r.technology
                           AND e.tract_geoid = r.tract_geoid)
           ON CONFLICT (provider_id, technology, h3_res8_id) DO NOTHING';

        secs := round(extract(epoch FROM clock_timestamp() - t0)::numeric, 1);
        INSERT INTO h3_coverage_done_tbl (source_file_id, rows_in_file, seconds)
        VALUES (f.source_file_id, f.row_count, secs);
        COMMIT;

        SELECT count(*), coalesce(sum(d.rows_in_file), 0),
               coalesce(sum(d.seconds), 0)
          INTO n_done, rows_done, secs_done
        FROM h3_coverage_done_tbl d;

        RAISE NOTICE 'file % of %: % s for % rows, %. About % min left',
            n_done, n_total, secs, staged, f.source_file,
            CASE WHEN rows_done > 0
                 THEN round(secs_done / rows_done
                            * (rows_total - rows_done) / 60.0, 1)
            END;
    END LOOP;
END
$proc$;

CALL h3_coverage_build_files();

CREATE INDEX IF NOT EXISTS carrier_hex_hex_ix ON carrier_hex_tbl (h3_res8_id);
ANALYZE carrier_hex_tbl;
ANALYZE bdc_hex_any_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. What was built. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT technology, footprint_source,
       count(DISTINCT provider_id) AS providers,
       count(*) AS provider_hexagons
FROM carrier_hex_tbl
GROUP BY technology, footprint_source
ORDER BY technology, footprint_source;

SELECT (SELECT count(*) FROM bdc_hex_any_tbl) AS hexagons_with_any_location,
       (SELECT count(DISTINCT h3_res8_id) FROM carrier_hex_tbl)
         AS hexagons_with_wireline_footprint,
       (SELECT count(*) FROM h3_coverage_done_tbl) AS files_done,
       (SELECT count(*) FROM bdc_source_file_tbl) AS files_total,
       (SELECT round(sum(seconds) / 60.0, 1) FROM h3_coverage_done_tbl)
         AS minutes_reading;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. COMPLETENESS. Read these before using the tables.
\echo EXPECT UNDER A MINUTE.
\echo
\echo Every provider and technology pair that step 4 and step 5 place must
\echo have at least one hexagon. A missing pair means rows were not read or
\echo did not match, and the hexagon walk would call every path for that
\echo carrier unserved. The two counts below should be equal, and the list
\echo after them should be empty.
\echo ===========================================================
\echo
WITH pairs AS (
    SELECT DISTINCT provider_id, technology FROM carrier_tract_ext_tbl
)
SELECT count(*) AS provider_technology_pairs,
       count(*) FILTER (WHERE EXISTS (
           SELECT 1 FROM carrier_hex_tbl h
           WHERE h.provider_id = p.provider_id
             AND h.technology = p.technology)) AS pairs_with_hexagons
FROM pairs p;

WITH pairs AS (
    SELECT DISTINCT provider_id, technology FROM carrier_tract_ext_tbl
)
SELECT p.provider_id, p.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = p.provider_id) AS a_brand
FROM pairs p
WHERE NOT EXISTS (SELECT 1 FROM carrier_hex_tbl h
                  WHERE h.provider_id = p.provider_id
                    AND h.technology = p.technology)
ORDER BY p.provider_id, p.technology
LIMIT 20;

\echo
\echo Every carrier hexagon must also be a hexagon with a location. Any count
\echo above zero here is a bug in this file.
\echo
SELECT count(*) AS carrier_hexagons_missing_from_any
FROM (SELECT DISTINCT h3_res8_id FROM carrier_hex_tbl) h
WHERE NOT EXISTS (SELECT 1 FROM bdc_hex_any_tbl a
                  WHERE a.h3_res8_id = h.h3_res8_id);

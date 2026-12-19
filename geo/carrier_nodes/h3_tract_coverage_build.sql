-- ---------------------------------------------------------------------------
-- H3 COVERAGE BY TRACT. Which resolution 8 hexagons each carrier serves in
-- each census tract, per technology, and how many locations it serves there.
--
-- WHY, boris 2026-11-30: a tract counts as reachable from a site when ANY of
-- its served hexagons connects to the site through continuous coverage. The
-- tract centroid is only a place to measure distance from. That needs the
-- tract of every served hexagon, which carrier_hex_tbl does not record. A
-- hexagon can hold locations of several tracts, so the key is the hexagon
-- AND the tract.
--
-- THIS ADDS A TABLE AND REPLACES NOTHING. carrier_hex_tbl, bdc_hex_any_tbl
-- and everything built from them are untouched. The footprint rules are the
-- ones h3_coverage_build.sql applies, copied statement for statement, and the
-- last statement here CHECKS that the two builds produce the same set of
-- hexagons. step5_hex_area.py refuses to run if they do not.
--
-- locations IS count(DISTINCT location_id) within one source file. A
-- location CenturyLink files that is extended to AT&T, and that AT&T also
-- files itself, counts once, because both are in the same per state fibre
-- file. Across files the counts are ADDED, which would count a location
-- twice if it appeared in two files. n_files records how many files fed each
-- row, and statement 4 prints how many rows came from more than one.
--
-- COST: NOT MEASURED. It reads every source file once, as h3_coverage_build.sql
-- did in 23.5 minutes on boris's machine, but stages only technologies 10, 40
-- and 50 and does more per row. Each file prints its own time and a
-- projection for the rest.
--
-- PRE-MORTEM, the same as h3_coverage_build.sql:
--   A cancel costs at most one file; each file COMMITs with its done marker,
--   and a rerun resumes.
--   Changed inputs STOP the run and name what changed; nothing is discarded
--   without -v rebuild=yes.
--   Without the source_file_id index each file would scan the whole table;
--   the precheck BLOCKS.
--   location_id is checked in information_schema, not assumed.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    missing text;
    n_files bigint;
    n_done  bigint;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_availability_tbl'), ('bdc_source_file_tbl'),
                 ('bdc_carrier_tbl'), ('carrier_tract_ext_tbl'),
                 ('carrier_tract_extension_tbl'),
                 ('carrier_tech_state_scope_tbl'), ('brand_family_key_tbl'),
                 ('census_tract_tbl'), ('carrier_hex_tbl'),
                 ('h3_coverage_done_tbl'), ('h3_extension_rule_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run h3_coverage_build.sql first. Nothing was built.',
          missing;
    END IF;

    SELECT string_agg(c, ', ') INTO missing
    FROM (VALUES ('location_id'), ('h3_res8_id'), ('tract_geoid'),
                 ('technology'), ('carrier_key'), ('source_file_id')) AS v(c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = 'bdc_availability_tbl'
                        AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'bdc_availability_tbl has no column %. Nothing was built.', missing;
    END IF;

    SELECT count(*) INTO n_done FROM h3_coverage_done_tbl;
    SELECT count(*) INTO n_files FROM bdc_source_file_tbl;
    IF n_done <> n_files THEN
        RAISE EXCEPTION
          'h3_coverage_build.sql is incomplete, % of % files. This build is checked against it, so finish it first. Nothing was built.',
          n_done, n_files;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_indexes
                   WHERE tablename = 'bdc_availability_tbl'
                     AND indexdef ILIKE '%(source_file_id%') THEN
        RAISE EXCEPTION
          'no index leads with source_file_id on bdc_availability_tbl, so each file would scan all rows. Nothing was built.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 4. The tables and the input fingerprint.
\echo EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS carrier_hex_tract_tbl (
    provider_id      integer  NOT NULL,
    technology       smallint NOT NULL,
    h3_res8_id       text     NOT NULL,
    tract_geoid      text     NOT NULL,
    locations        integer  NOT NULL,
    n_files          smallint NOT NULL,
    footprint_source text     NOT NULL,
    PRIMARY KEY (provider_id, technology, h3_res8_id, tract_geoid));

COMMENT ON TABLE carrier_hex_tract_tbl IS
'Resolution 8 H3 hexagons a provider serves with a wireline technology, split by census tract, with the number of distinct locations served. The same footprint rules as carrier_hex_tbl; footprint_source is native if any location in the row is native. Built by h3_tract_coverage_build.sql.';

CREATE TABLE IF NOT EXISTS h3_tract_done_tbl (
    source_file_id smallint PRIMARY KEY,
    rows_in_file   bigint      NOT NULL,
    seconds        numeric     NOT NULL,
    done_at        timestamptz NOT NULL DEFAULT now());

CREATE TABLE IF NOT EXISTS h3_tract_meta_tbl (
    fingerprint text        NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now());

\if :{?rebuild}
SELECT set_config('h3t.rebuild', :'rebuild', false) AS rebuild_setting;
\else
SELECT set_config('h3t.rebuild', 'no', false) AS rebuild_setting;
\endif

-- The inputs are those of h3_coverage_build.sql, so its fingerprint is
-- reused rather than recomputed: it covers the tract footprint, the
-- extension rules, the state scope and the source files.
DO $fingerprint$
DECLARE
    v_fp      text;
    v_old     text;
    v_rule    text := 'distinct location_id per file, summed across files, native wins, technologies 10 40 50';
    v_rebuild boolean := coalesce(current_setting('h3t.rebuild', true), 'no') = 'yes';
    n_done    integer;
    n_total   integer;
BEGIN
    SELECT 't1:' || md5(coalesce((SELECT fingerprint FROM h3_coverage_meta_tbl
                                  ORDER BY created_at DESC LIMIT 1), ''))
           || ':' || md5(v_rule)
      INTO v_fp;
    SELECT fingerprint INTO v_old FROM h3_tract_meta_tbl
    ORDER BY created_at DESC LIMIT 1;
    SELECT count(*) INTO n_done FROM h3_tract_done_tbl;
    SELECT count(*) INTO n_total FROM bdc_source_file_tbl;

    IF v_rebuild THEN
        TRUNCATE carrier_hex_tract_tbl, h3_tract_done_tbl;
        DELETE FROM h3_tract_meta_tbl;
        INSERT INTO h3_tract_meta_tbl (fingerprint) VALUES (v_fp);
        RAISE NOTICE 'rebuild=yes: the previous tract coverage was discarded as requested';
    ELSIF v_old IS NULL AND n_done = 0 THEN
        TRUNCATE carrier_hex_tract_tbl;
        INSERT INTO h3_tract_meta_tbl (fingerprint) VALUES (v_fp);
        RAISE NOTICE 'first run, starting from empty';
    ELSIF v_old = v_fp THEN
        RAISE NOTICE 'inputs unchanged, resuming: % of % files already done',
            n_done, n_total;
    ELSE
        RAISE EXCEPTION
          'the inputs changed since the existing tract coverage was built: % of % files are built under the old ones. %. NOTHING WAS DISCARDED. To discard it and rebuild, run: psql -X -v rebuild=yes -f /home/boris/geo/src/claude/geo/carrier_nodes/h3_tract_coverage_build.sql',
          n_done, n_total,
          CASE WHEN v_old IS NULL
               THEN 'no fingerprint is recorded for the files already built'
               WHEN split_part(v_old, ':', 2) <> split_part(v_fp, ':', 2)
               THEN 'h3_coverage_build.sql was rebuilt on different inputs'
               ELSE 'this file counts differently' END;
    END IF;
END
$fingerprint$;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 4. Read every source file once. Each file prints its
\echo time and a projection for the rest. A CANCEL COSTS AT MOST ONE FILE;
\echo rerunning this file resumes.
\echo ===========================================================
\echo
CREATE OR REPLACE PROCEDURE h3_tract_coverage_build_files()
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

    CREATE TEMP TABLE IF NOT EXISTS h3_tract_rows_tmp (
        provider_id integer,
        technology  smallint,
        tract_geoid text,
        h3_res8_id  text,
        location_id bigint);

    FOR f IN
        SELECT s.source_file_id, s.source_file,
               coalesce(s.row_count, 0) AS row_count
        FROM bdc_source_file_tbl s
        WHERE NOT EXISTS (SELECT 1 FROM h3_tract_done_tbl d
                          WHERE d.source_file_id = s.source_file_id)
        ORDER BY s.source_file_id
    LOOP
        t0 := clock_timestamp();

        TRUNCATE h3_tract_rows_tmp;
        EXECUTE
          'INSERT INTO h3_tract_rows_tmp
                  (provider_id, technology, tract_geoid, h3_res8_id, location_id)
           SELECT c.provider_id, a.technology, a.tract_geoid, a.h3_res8_id,
                  a.location_id
           FROM bdc_availability_tbl a
           JOIN bdc_carrier_tbl c ON c.carrier_key = a.carrier_key
           WHERE a.source_file_id = $1
             AND a.h3_res8_id IS NOT NULL
             AND a.technology IN (10, 40, 50)'
          USING f.source_file_id;
        GET DIAGNOSTICS staged = ROW_COUNT;
        ANALYZE h3_tract_rows_tmp;

        -- Native rows and extension rows are gathered under the provider they
        -- count for, then grouped together, so one location filed by both
        -- counts once. The two branches are the two statements of
        -- h3_coverage_build.sql with the tract and location carried along.
        EXECUTE
          'INSERT INTO carrier_hex_tract_tbl
                  (provider_id, technology, h3_res8_id, tract_geoid,
                   locations, n_files, footprint_source)
           SELECT provider_id, technology, h3_res8_id, tract_geoid,
                  count(DISTINCT location_id), 1,
                  CASE WHEN bool_or(is_native) THEN ''native''
                       ELSE ''extension'' END
           FROM (
               SELECT r.provider_id, r.technology, r.h3_res8_id,
                      r.tract_geoid, r.location_id, true AS is_native
               FROM h3_tract_rows_tmp r
               JOIN carrier_tract_ext_tbl e
                 ON e.provider_id = r.provider_id
                AND e.technology = r.technology
                AND e.tract_geoid = r.tract_geoid
                AND e.footprint_source = ''native''
               UNION ALL
               SELECT x.target_provider_id, r.technology, r.h3_res8_id,
                      r.tract_geoid, r.location_id, false
               FROM h3_tract_rows_tmp r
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
           ) u
           GROUP BY provider_id, technology, h3_res8_id, tract_geoid
           ON CONFLICT (provider_id, technology, h3_res8_id, tract_geoid)
           DO UPDATE SET
               locations = carrier_hex_tract_tbl.locations + EXCLUDED.locations,
               n_files = carrier_hex_tract_tbl.n_files + 1,
               footprint_source = CASE
                   WHEN carrier_hex_tract_tbl.footprint_source = ''native''
                     OR EXCLUDED.footprint_source = ''native''
                   THEN ''native'' ELSE ''extension'' END';

        secs := round(extract(epoch FROM clock_timestamp() - t0)::numeric, 1);
        INSERT INTO h3_tract_done_tbl (source_file_id, rows_in_file, seconds)
        VALUES (f.source_file_id, f.row_count, secs);
        COMMIT;

        SELECT count(*), coalesce(sum(d.rows_in_file), 0),
               coalesce(sum(d.seconds), 0)
          INTO n_done, rows_done, secs_done
        FROM h3_tract_done_tbl d;

        RAISE NOTICE 'file % of %: % s, % wireline rows staged, %. About % min left',
            n_done, n_total, secs, staged, f.source_file,
            CASE WHEN rows_done > 0
                 THEN round(secs_done / rows_done
                            * (rows_total - rows_done) / 60.0, 1)
            END;
    END LOOP;
END
$proc$;

CALL h3_tract_coverage_build_files();

CREATE INDEX IF NOT EXISTS carrier_hex_tract_tract_ix
    ON carrier_hex_tract_tbl (provider_id, technology, tract_geoid);
ANALYZE carrier_hex_tract_tbl;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 4. What was built. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT technology, footprint_source,
       count(DISTINCT provider_id) AS providers,
       count(*) AS hexagon_tract_rows,
       sum(locations) AS locations
FROM carrier_hex_tract_tbl
GROUP BY technology, footprint_source
ORDER BY technology, footprint_source;

SELECT (SELECT count(*) FROM h3_tract_done_tbl) AS files_done,
       (SELECT count(*) FROM bdc_source_file_tbl) AS files_total,
       (SELECT round(sum(seconds) / 60.0, 1) FROM h3_tract_done_tbl)
         AS minutes_reading;


\echo
\echo ===========================================================
\echo STATEMENT 4 of 4. CHECKS. EXPECT UNDER A MINUTE OR TWO.
\echo
\echo only_in_carrier_hex and only_in_tract_build must BOTH be 0: the two
\echo builds apply the same rules, so they must find the same hexagons.
\echo step5_hex_area.py refuses to run otherwise.
\echo ===========================================================
\echo
SELECT (SELECT count(*) FROM (
            SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl
            EXCEPT
            SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tract_tbl) x)
         AS only_in_carrier_hex,
       (SELECT count(*) FROM (
            SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tract_tbl
            EXCEPT
            SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl) x)
         AS only_in_tract_build;

\echo
\echo rows_from_several_files is the number of rows whose location count was
\echo added across files and may count a location twice. rows_with_no_location
\echo is the rows whose every record had no location_id.
\echo
SELECT count(*) AS rows,
       count(*) FILTER (WHERE n_files > 1) AS rows_from_several_files,
       count(*) FILTER (WHERE locations = 0) AS rows_with_no_location,
       count(DISTINCT (provider_id, technology, tract_geoid)) AS carrier_tracts
FROM carrier_hex_tract_tbl;

\echo
\echo carrier tracts in the footprint with no served hexagon at all. Such a
\echo tract can never connect to a site and falls back to its nearest node.
\echo
SELECT count(*) AS footprint_tracts_without_a_hexagon
FROM carrier_tract_ext_tbl e
WHERE NOT EXISTS (SELECT 1 FROM carrier_hex_tract_tbl h
                  WHERE h.provider_id = e.provider_id
                    AND h.technology = e.technology
                    AND h.tract_geoid = e.tract_geoid);

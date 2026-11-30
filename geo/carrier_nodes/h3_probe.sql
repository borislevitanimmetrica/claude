-- ---------------------------------------------------------------------------
-- H3 PROBE. Read only. Establishes the facts the H3 build depends on, on
-- Boris's machine, before anything is built.
--
-- WHY A PROBE AND NOT THE BUILD. The design forks on three facts I cannot see
-- from the sandbox, and guessing any of them would be the failure the
-- standing orders forbid:
--
--   1. Whether the h3 PostgreSQL extension is installable. If it is, a sample
--      point converts to its cell inside SQL and step 5 can test hexagons
--      with the same chunked walk. If it is not, the point to cell step has
--      to happen in Python with the h3 library, which is a different build.
--
--   2. Whether bdc_availability_tbl.h3_res8_id is actually populated, and in
--      what form. The column is in schema_v2.sql, but a column in a DDL file
--      is not evidence that the loader filled it.
--
--   3. What a scan of the 519 million row table costs, because the per
--      carrier per hexagon coverage table has to be aggregated from it. That
--      cost is MEASURED here on one source file and scaled by row count,
--      rather than estimated by me.
--
-- NOTHING IS CREATED. The one timed query reads a single source file through
-- the source_file_id index, and is skipped entirely if that index is absent,
-- because without it the query would scan all 519 million rows.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('bdc_availability_tbl'), ('bdc_source_file_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Nothing was read.', missing;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_name = 'bdc_availability_tbl'
                     AND column_name = 'h3_res8_id') THEN
        RAISE EXCEPTION
          'bdc_availability_tbl has no h3_res8_id column on this database, although schema_v2.sql defines one. The H3 design needs it. Nothing was read.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_name = 'bdc_availability_tbl'
                     AND column_name = 'source_file_id') THEN
        RAISE EXCEPTION
          'bdc_availability_tbl has no source_file_id column on this database. Nothing was read.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 1 of 3. Is an h3 extension available to this server.
\echo EXPECT UNDER A SECOND.
\echo
\echo No rows means it is not installed at the operating system level, and
\echo the point to cell conversion must be done in Python.
\echo ===========================================================
\echo
SELECT name, default_version, installed_version
FROM pg_available_extensions
WHERE name ILIKE 'h3%'
ORDER BY name;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 3. Which indexes exist on bdc_availability_tbl. EXPECT
\echo UNDER A SECOND.
\echo
\echo Statement 3 reads one source file and needs an index on source_file_id
\echo to do it without scanning the whole table.
\echo ===========================================================
\echo
SELECT indexname, indexdef
FROM pg_indexes
WHERE tablename = 'bdc_availability_tbl'
ORDER BY indexname;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 3. One source file, read and timed. EXPECT UNDER A
\echo MINUTE if the index exists. SKIPPED if it does not.
\echo
\echo The file chosen is the one whose row count is nearest the average, so
\echo it is typical rather than extreme. The full table projection scales its
\echo time by row count. That assumes cost is proportional to rows, which is
\echo plausible for an index range read and is NOT tested, so read it as an
\echo order of magnitude.
\echo
\echo A res 8 H3 cell is written as 15 hexadecimal characters beginning 88.
\echo looks_like_res8 counts the sampled values in that form, so a filled but
\echo differently encoded column is visible rather than assumed.
\echo ===========================================================
\echo
DO $probe$
DECLARE
    v_id     smallint;
    v_file   text;
    v_rows   bigint;
    v_total  bigint;
    v_count  bigint;
    v_filled bigint;
    v_dist   bigint;
    v_res8   bigint;
    t0       timestamptz;
    secs     numeric;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_indexes
                   WHERE tablename = 'bdc_availability_tbl'
                     AND indexdef ILIKE '%(source_file_id%') THEN
        RAISE NOTICE 'SKIPPED: no index leads with source_file_id, so reading one file would scan all rows. Nothing was timed.';
        RETURN;
    END IF;

    SELECT sum(row_count) INTO v_total
    FROM bdc_source_file_tbl WHERE row_count > 0;

    SELECT source_file_id, source_file, row_count
      INTO v_id, v_file, v_rows
    FROM bdc_source_file_tbl
    WHERE row_count > 0
    ORDER BY abs(row_count - v_total::numeric
                 / (SELECT count(*) FROM bdc_source_file_tbl
                    WHERE row_count > 0))
    LIMIT 1;

    t0 := clock_timestamp();
    SELECT count(*), count(h3_res8_id), count(DISTINCT h3_res8_id),
           count(*) FILTER (WHERE h3_res8_id ~ '^88[0-9a-f]{13}$')
      INTO v_count, v_filled, v_dist, v_res8
    FROM bdc_availability_tbl
    WHERE source_file_id = v_id;
    secs := extract(epoch FROM clock_timestamp() - t0);

    RAISE NOTICE 'file %: % rows, h3 filled %, distinct cells %, looks_like_res8 %',
                 v_file, v_count, v_filled, v_dist, v_res8;
    RAISE NOTICE 'read in % s. Scaled by row count, a full read of % rows would take about % min. One file, so an order of magnitude only.',
                 round(secs, 1), v_total,
                 round(secs * v_total / nullif(v_count, 0) / 60.0, 1);
END
$probe$;

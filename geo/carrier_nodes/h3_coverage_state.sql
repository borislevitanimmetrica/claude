-- ---------------------------------------------------------------------------
-- WHAT STATE IS THE H3 COVERAGE BUILD IN. Read only. Safe to run at any time,
-- including before the build has ever run.
--
-- Written because Boris cancelled a run whose output also shows the CALL
-- completing, and which of the two happened, or whether a later run on a
-- newer version started and was cancelled, is visible in the tables rather
-- than something to work out from the terminal.
--
-- It also answers the open question about the first run: whether the 17
-- minutes before the first progress line were spent on file 1 alone. The
-- per file seconds are in h3_coverage_done_tbl.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $state$
DECLARE
    v_fp      text;
    v_created timestamptz;
    n_done    bigint;
    n_total   bigint;
    n_hex     bigint;
    n_any     bigint;
    first_at  timestamptz;
    last_at   timestamptz;
    r         record;
BEGIN
    IF to_regclass('h3_coverage_done_tbl') IS NULL THEN
        RAISE NOTICE 'STATE: never run. h3_coverage_done_tbl does not exist.';
        RETURN;
    END IF;

    EXECUTE 'SELECT count(*), min(done_at), max(done_at) FROM h3_coverage_done_tbl'
      INTO n_done, first_at, last_at;
    SELECT count(*) INTO n_total FROM bdc_source_file_tbl;
    EXECUTE 'SELECT count(*) FROM carrier_hex_tbl' INTO n_hex;
    EXECUTE 'SELECT count(*) FROM bdc_hex_any_tbl' INTO n_any;

    IF to_regclass('h3_coverage_meta_tbl') IS NOT NULL THEN
        EXECUTE 'SELECT fingerprint, created_at FROM h3_coverage_meta_tbl ORDER BY created_at DESC LIMIT 1'
          INTO v_fp, v_created;
    END IF;

    RAISE NOTICE 'files done: % of %', n_done, n_total;
    RAISE NOTICE 'carrier hexagon rows: %, hexagons with any location: %', n_hex, n_any;
    RAISE NOTICE 'first file finished: %, last file finished: %', first_at, last_at;
    RAISE NOTICE 'fingerprint written by: %, at %',
        CASE WHEN v_fp IS NULL THEN 'nothing, no fingerprint stored'
             WHEN v_fp LIKE 'v3:%' THEN 'the current version'
             ELSE 'an earlier version' END,
        v_created;

    RAISE NOTICE 'STATE: %',
        CASE WHEN n_done = n_total AND n_done > 0
             THEN 'COMPLETE. The current version will keep this output and process nothing.'
             WHEN n_done = 0
             THEN 'EMPTY. The current version will build from the start.'
             WHEN v_fp LIKE 'v3:%'
             THEN 'PARTIAL, by the current version. Rerunning resumes.'
             ELSE 'PARTIAL, by an earlier version. The current version will stop and ask for rebuild=yes, and discard nothing until then.'
        END;

    IF n_done > 0 THEN
        RAISE NOTICE 'the five slowest files:';
        FOR r IN EXECUTE
            'SELECT d.source_file_id, s.source_file, d.rows_in_file, d.seconds
             FROM h3_coverage_done_tbl d
             JOIN bdc_source_file_tbl s USING (source_file_id)
             ORDER BY d.seconds DESC LIMIT 5'
        LOOP
            RAISE NOTICE '  file id %: % s for % rows, %',
                r.source_file_id, r.seconds, r.rows_in_file, r.source_file;
        END LOOP;
    END IF;
END
$state$;

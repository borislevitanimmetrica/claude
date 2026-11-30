-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT, OPTION B, THE ROUTE TEST. PREPARATION. Run by
-- step5_hex_reach.py, not by hand. Prechecks, tables and the input
-- fingerprint. It discards nothing: a previous result is replaced only by
-- step5_hex_reach.py, in one transaction, after the new result is complete.
--
-- THE RULE, boris 2026-11-03: if a path from the headend or central office
-- to the hexagon is available through continuous coverage, with minor
-- exceptions such as buildings without access agreements, there is
-- continuous coverage.
--
-- AS IMPLEMENTED, on the H3 resolution 8 grid:
--   A cell is SERVED when the carrier serves at least one location in it with
--   that technology, per carrier_hex_tbl. That is the minor exception: the
--   unserved buildings in a served cell do not block it.
--   The site and tract endpoints are the cells of the site point and of the
--   tract centroid, as in the straight line walk.
--   A path is CONTINUOUS when the two endpoint cells are the same or
--   adjacent, or when some chain of adjacent served cells runs from a
--   neighbour of the site cell to a neighbour of the tract cell. The two
--   endpoint cells need not be served themselves, for the reason the straight
--   line walk excludes them: a central office sits in whatever cell its
--   building is in, and the centroid cell need not hold that carrier.
--   Every other cell, located or empty, blocks the route.
--
-- NO DETOUR LIMIT AND NO SAMPLE. Every candidate path is tested, and a route
-- of any length counts, because the ruling sets no limit. The report shows
-- the size of the served area each route ran through, so a route through a
-- small island and one through a whole metropolitan network can be told
-- apart.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

\if :{?rebuild}
SELECT set_config('step5reach.rebuild', :'rebuild', false) AS rebuild_setting \gset
\else
SELECT set_config('step5reach.rebuild', 'no', false) AS rebuild_setting \gset
\endif

DO $precheck$
DECLARE
    missing text;
    v_bad   bigint;
    v_cands bigint;
    n_files bigint;
    n_done  bigint;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step5_candidate_tbl'), ('census_tract_tbl'),
                 ('provider_tech_site_osm_tbl'), ('carrier_hex_tbl'),
                 ('h3_coverage_done_tbl'), ('h3_coverage_meta_tbl'),
                 ('bdc_source_file_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run step5_coverage_choice.sql, step5_walk.sql and h3_coverage_build.sql first. Nothing was built.',
          missing;
    END IF;

    SELECT count(*) INTO n_done FROM h3_coverage_done_tbl;
    SELECT count(*) INTO n_files FROM bdc_source_file_tbl;
    IF n_done <> n_files THEN
        RAISE EXCEPTION
          'the H3 coverage build is incomplete, % of % files. Routes through partial coverage would be missing cells that are only unread files. Nothing was built.',
          n_done, n_files;
    END IF;

    SELECT count(*) INTO v_cands FROM step5_candidate_tbl;
    IF v_cands = 0 THEN
        RAISE EXCEPTION 'step5_candidate_tbl is empty. Nothing was built.';
    END IF;

    -- The same site_key staleness check as the straight line walk.
    SELECT count(*) INTO v_bad
    FROM step5_candidate_tbl c
    JOIN census_tract_tbl t ON t.tract_geoid = c.tract_geoid
    LEFT JOIN provider_tech_site_osm_tbl s ON s.site_key = c.site_key
    WHERE s.site_key IS NULL
       OR abs(6371 * sqrt(pow(radians(s.lat - t.lat), 2) +
              pow(radians(((s.lon - t.lon + 540) -
                floor((s.lon - t.lon + 540) / 360) * 360) - 180)
              * cos(radians(t.lat)), 2)) - c.nearest_km) > 0.5;
    IF v_bad > 0 THEN
        RAISE EXCEPTION
          'of % candidates, % have a site_key that no longer points at the site their stored distance was measured to. Rerun step5_coverage_choice.sql and step5_walk.sql. Nothing was built.',
          v_cands, v_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % candidates', v_cands;
END
$precheck$;

CREATE TABLE IF NOT EXISTS step5_hex_reach_tbl (
    provider_id     integer  NOT NULL,
    technology      smallint NOT NULL,
    tract_geoid     text     NOT NULL,
    which           text     NOT NULL,
    reachable       boolean  NOT NULL,
    how             text     NOT NULL,
    site_cell       text     NOT NULL,
    tract_cell      text     NOT NULL,
    component_cells bigint,
    PRIMARY KEY (provider_id, technology, tract_geoid, which),
    CHECK (how IN ('adjacent', 'served route', 'no route')),
    CHECK (reachable = (how <> 'no route')));

COMMENT ON TABLE step5_hex_reach_tbl IS
'Option B of step 5 on the H3 grid: one row per candidate path, reachable when the site and tract cells are the same or adjacent, or joined by a chain of adjacent cells the carrier serves. component_cells is the size of the served area the route ran through. Built by step5_hex_reach.py.';

CREATE TABLE IF NOT EXISTS step5_hex_reach_meta_tbl (
    fingerprint text        NOT NULL,
    seconds     numeric     NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now());

DO $fingerprint$
DECLARE
    v_cand    text;
    v_cov     text;
    v_rule    text := 'route through adjacent served cells, endpoints need not be served, same or adjacent endpoints are continuous, no detour limit';
    v_fp      text;
    v_old     text;
    v_rebuild boolean := coalesce(current_setting('step5reach.rebuild', true), 'no') = 'yes';
    n_rows    bigint;
    n_cands   bigint;
    v_status  text;
    changed   text;
BEGIN
    SELECT md5(coalesce(string_agg(provider_id || ':' || technology || ':'
                                   || tract_geoid || ':' || site_key || ':'
                                   || second_site_key, ','
                                   ORDER BY provider_id, technology,
                                   tract_geoid), ''))
      INTO v_cand FROM step5_candidate_tbl;
    SELECT md5(coalesce((SELECT fingerprint FROM h3_coverage_meta_tbl
                         ORDER BY created_at DESC LIMIT 1), '') || ':'
               || (SELECT count(*) FROM h3_coverage_done_tbl))
      INTO v_cov;
    v_fp := 'r1:' || v_cand || ':' || v_cov || ':' || md5(v_rule);

    SELECT fingerprint INTO v_old FROM step5_hex_reach_meta_tbl
    ORDER BY created_at DESC LIMIT 1;
    SELECT count(*) INTO n_rows FROM step5_hex_reach_tbl;
    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;

    IF n_rows = 0 THEN
        v_status := 'compute';
        RAISE NOTICE 'no previous route test, computing';
    ELSIF v_rebuild THEN
        v_status := 'compute';
        RAISE NOTICE 'rebuild requested. The previous % rows stay until the new result is complete, then are replaced in one transaction.', n_rows;
    ELSIF v_old = v_fp AND n_rows = 2 * n_cands THEN
        v_status := 'up_to_date';
        RAISE NOTICE 'the route test is already complete for these inputs, % paths. Reporting only.', n_rows;
    ELSE
        changed := concat_ws(', ',
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 2) <> v_cand
                 THEN 'the step 5 candidates' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 3) <> v_cov
                 THEN 'the H3 coverage build' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 4) <> md5(v_rule)
                 THEN 'the route rule' END,
            CASE WHEN n_rows <> 2 * n_cands
                 THEN 'the row count, ' || n_rows || ' of ' || 2 * n_cands END);
        RAISE EXCEPTION
          'the existing route test of % paths does not match the current inputs: %. NOTHING WAS DISCARDED. To replace it, run: python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_reach.py --rebuild',
          n_rows, changed;
    END IF;
    PERFORM set_config('step5reach.status', v_status || '|' || v_fp, false);
END
$fingerprint$;

SELECT current_setting('step5reach.status') AS status;

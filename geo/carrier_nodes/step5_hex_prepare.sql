-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT, PREPARATION. Run by step5_hex_walk.py, not by
-- hand. Prechecks, tables, and the input fingerprint.
--
-- THE HEXAGON RULE, boris 2026-11-03: a gap is one hexagon that has no
-- locations served by the carrier. A hexagon with no locations at all is a
-- gap too, because it likely represents a physical obstacle.
--   For each candidate, the cells on the H3 grid path from the tract
--   centroid cell to each site cell are taken, EXCLUDING the two endpoint
--   cells. Each interior cell is
--     served   if the carrier serves at least one location in it with that
--              technology, per carrier_hex_tbl. Unserved locations in the
--              same cell, such as buildings without an access agreement, do
--              not make it a gap.
--     gap      otherwise. The walk still counts two kinds separately so the
--              report can show them: gap_cells holds BDC locations, per
--              bdc_hex_any_tbl, and unknown_cells holds none, such as water
--              or empty land. BOTH interrupt.
--   A path is UNINTERRUPTED when every interior cell is served. A path with
--   no interior cells, because its endpoints are the same or adjacent cells,
--   is uninterrupted, because there is nothing between them to interrupt.
--
-- THIS IS THE STRAIGHT LINE TEST, option A. It ignores detours. The detour
-- test, option B, where a route through served cells around an obstacle
-- counts as continuous, is step5_hex_reach.py. boris asked for both, to be
-- compared decision by decision.
--
-- The rule before 2026-11-03 let a cell with no locations through. Its
-- verdicts can still be recomputed from the stored cell counts, which are
-- the same under both rules: step5_hex_empty_rule.sql does that.
--
-- WHY THE ENDPOINTS ARE EXCLUDED, my choice and not a ruling. The tract is in
-- the footprint by construction, but the one cell its centroid falls in need
-- not hold that carrier's locations; and a central office sits in whatever
-- cell its building is in. Counting either as a gap would interrupt paths for
-- reasons that have nothing to do with the territory in between.
--
-- NO SAMPLING STEP. The grid path is contiguous, measured: in 2,000 test
-- paths every consecutive pair of cells was adjacent. So step_pctile does not
-- apply to this variant and no cell can be stepped over.
--
-- THE CANDIDATES ARE THE TRACT WALK'S, unchanged, so the two variants can be
-- compared decision by decision. This file deliberately writes NOTHING to
-- step5_config_tbl: the tract files take the newest row there as the active
-- rule, and a hexagon row would silently change what they do.
--
-- NOTHING ALREADY WALKED IS DISCARDED WITHOUT CONSENT. If the inputs have
-- changed since a previous partial or complete walk, this stops, names the
-- input, and asks for --rebuild.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

\if :{?rebuild}
SELECT set_config('step5hex.rebuild', :'rebuild', false) AS rebuild_setting;
\else
SELECT set_config('step5hex.rebuild', 'no', false) AS rebuild_setting;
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
    FROM (VALUES ('step5_candidate_tbl'), ('step5_choice_tbl'),
                 ('step5_path_tbl'),
                 ('provider_tech_site_osm_tbl'), ('census_tract_tbl'),
                 ('carrier_hex_tbl'), ('bdc_hex_any_tbl'),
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
          'the H3 coverage build is incomplete, % of % files. A walk against partial coverage would report gaps that are only unread files. Finish h3_coverage_build.sql first. Nothing was built.',
          n_done, n_files;
    END IF;

    SELECT count(*) INTO v_cands FROM step5_candidate_tbl;
    IF v_cands = 0 THEN
        RAISE EXCEPTION 'step5_candidate_tbl is empty. Nothing was built.';
    END IF;

    -- site_key comes from row_number() in osm_fill_holes.sql and is renumbered
    -- whenever that file runs. A candidate whose stored key no longer points
    -- at the site its stored distance was measured to would be walked to the
    -- wrong building.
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
          'of % candidates, % have a site_key that no longer points at the site their stored distance was measured to, because osm_fill_holes.sql has renumbered the sites since. Rerun step5_coverage_choice.sql and step5_walk.sql. Nothing was built.',
          v_cands, v_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % candidates', v_cands;
END
$precheck$;

CREATE UNLOGGED TABLE IF NOT EXISTS step5_hex_stage_tbl (
    chunk       integer  NOT NULL,
    provider_id integer  NOT NULL,
    technology  smallint NOT NULL,
    tract_geoid text     NOT NULL,
    which       text     NOT NULL,
    path_ok     boolean  NOT NULL,
    n_interior  integer  NOT NULL,
    cells       text[]   NOT NULL);

COMMENT ON TABLE step5_hex_stage_tbl IS
'Scratch for step5_hex_walk.py: the interior H3 cells of one chunk of paths, replaced chunk by chunk. UNLOGGED because it holds nothing that cannot be regenerated in seconds.';

CREATE TABLE IF NOT EXISTS step5_hex_path_tbl (
    provider_id    integer  NOT NULL,
    technology     smallint NOT NULL,
    tract_geoid    text     NOT NULL,
    which          text     NOT NULL,
    path_ok        boolean  NOT NULL,
    interior_cells integer  NOT NULL,
    served_cells   integer  NOT NULL,
    gap_cells      integer  NOT NULL,
    unknown_cells  integer  NOT NULL,
    uninterrupted  boolean  NOT NULL,
    PRIMARY KEY (provider_id, technology, tract_geoid, which));

COMMENT ON TABLE step5_hex_path_tbl IS
'One row per step 5 candidate path, classified cell by cell on the H3 resolution 8 grid path, endpoints excluded. A path is uninterrupted only when every interior cell is served. gap_cells counts unserved cells with BDC locations and unknown_cells counts cells with none; both interrupt. Built by step5_hex_walk.py.';

CREATE TABLE IF NOT EXISTS step5_hex_chunk_done_tbl (
    chunk   integer PRIMARY KEY,
    paths   bigint      NOT NULL,
    cells   bigint      NOT NULL,
    seconds numeric     NOT NULL,
    done_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE IF NOT EXISTS step5_hex_meta_tbl (
    fingerprint text        NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now());

-- Inputs: the candidate set, the coverage build, and this rule. The coverage
-- build is identified by its own fingerprint and file count rather than by
-- hashing 3.5 million rows. Every aggregate is ordered on explicit columns,
-- because ORDER BY 1 inside an aggregate sorts by the constant 1.
DO $fingerprint$
DECLARE
    v_cand    text;
    v_cov     text;
    v_rule    text := 'interior cells, continuous only if every interior cell is served, a cell with no locations is a gap, empty interior is continuous';
    v_fp      text;
    v_old     text;
    v_rebuild boolean := coalesce(current_setting('step5hex.rebuild', true), 'no') = 'yes';
    n_done    bigint;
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
    v_fp := 'h1:' || v_cand || ':' || v_cov || ':' || md5(v_rule);

    SELECT fingerprint INTO v_old FROM step5_hex_meta_tbl
    ORDER BY created_at DESC LIMIT 1;
    SELECT count(*) INTO n_done FROM step5_hex_chunk_done_tbl;

    IF v_rebuild THEN
        TRUNCATE step5_hex_path_tbl, step5_hex_chunk_done_tbl, step5_hex_stage_tbl;
        DELETE FROM step5_hex_meta_tbl;
        INSERT INTO step5_hex_meta_tbl (fingerprint) VALUES (v_fp);
        RAISE NOTICE 'rebuild requested: previous hexagon walk discarded, starting from empty';
    ELSIF v_old IS NULL AND n_done = 0 THEN
        TRUNCATE step5_hex_path_tbl, step5_hex_stage_tbl;
        INSERT INTO step5_hex_meta_tbl (fingerprint) VALUES (v_fp);
        RAISE NOTICE 'first run, starting from empty';
    ELSIF v_old = v_fp THEN
        RAISE NOTICE 'inputs unchanged, resuming: % of 50 chunks already done', n_done;
    ELSE
        changed := concat_ws(', ',
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 2) <> v_cand
                 THEN 'the step 5 candidates' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 3) <> v_cov
                 THEN 'the H3 coverage build' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 4) <> md5(v_rule)
                 THEN 'the hexagon rule' END);
        RAISE EXCEPTION
          'inputs changed since the existing hexagon walk of % chunks: %. NOTHING WAS DISCARDED. To discard it and walk again, run: python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_walk.py --rebuild',
          n_done, changed;
    END IF;
END
$fingerprint$;

SELECT count(*) AS chunks_already_done FROM step5_hex_chunk_done_tbl;

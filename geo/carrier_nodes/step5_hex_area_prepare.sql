-- ---------------------------------------------------------------------------
-- STEP 5, HEXAGON VARIANT, OPTION C, THE TRACT AREA TEST. PREPARATION. Run
-- by step5_hex_area.py, not by hand. It discards nothing: a previous result
-- is replaced only by step5_hex_area.py, in one transaction, after the new
-- result is complete.
--
-- THE RULES, boris 2026-11-30:
--   A tract counts as reachable from a site when ANY of its served hexagons
--   connects to the site through continuous coverage. A hexagon is an area;
--   the tract centroid is only a convenient place to measure distance from.
--   If a served hexagon has no continuous service to any carrier node, it is
--   assigned to the nearest node.
--
-- AS IMPLEMENTED, on the H3 resolution 8 grid:
--   The tract's served hexagons are its rows in carrier_hex_tract_tbl for
--   that provider and technology.
--   Continuous coverage is a chain of adjacent hexagons the carrier serves,
--   from carrier_hex_tbl, and a site connects to the chain when its own cell
--   or a neighbour is in it, as in option B.
--   THE TWO CANDIDATE CHOICE, comparable with A, B and the tract walk: the
--   second site when the tract connects to it and not to the nearest site,
--   otherwise the nearest site.
--   THE ANY NODE CHOICE, the ruling as worded: the nearest node, by distance
--   from the tract centroid, among the carrier's nodes for that technology
--   that the tract connects to; if it connects to none, the nearest node.
--   The nodes are the ones step 4 could have chosen for the pair: from the
--   same source as the step 4 nearest, ITDK nodes or, only where step 4
--   found none, OSM exchange buildings, the fill_holes ruling, and within
--   step 4's range of 160.9344 km. It is computed and reported, and does not replace the two
--   candidate choice until boris rules.
--
-- MEASURED, NOT RULED ON: the share of the tract's locations in hexagons that
-- connect to the site, and for a tract that does not connect, the width in
-- hexagons of the widest obstacle on the best route, counted 1, 2, 3, 4 to 5,
-- 6 to 10, or more than 10. The cut at 10 bounds this measurement only and
-- changes no verdict and no choice.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

\if :{?rebuild}
SELECT set_config('step5area.rebuild', :'rebuild', false) AS rebuild_setting \gset
\else
SELECT set_config('step5area.rebuild', 'no', false) AS rebuild_setting \gset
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
                 ('carrier_hex_tract_tbl'), ('h3_coverage_done_tbl'),
                 ('h3_tract_done_tbl'), ('h3_tract_meta_tbl'),
                 ('bdc_source_file_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run h3_tract_coverage_build.sql first. Nothing was built.',
          missing;
    END IF;

    SELECT count(*) INTO n_files FROM bdc_source_file_tbl;
    SELECT count(*) INTO n_done FROM h3_coverage_done_tbl;
    IF n_done <> n_files THEN
        RAISE EXCEPTION 'h3_coverage_build.sql is incomplete, % of % files. Nothing was built.',
          n_done, n_files;
    END IF;
    SELECT count(*) INTO n_done FROM h3_tract_done_tbl;
    IF n_done <> n_files THEN
        RAISE EXCEPTION 'h3_tract_coverage_build.sql is incomplete, % of % files. Rerun it; it resumes. Nothing was built.',
          n_done, n_files;
    END IF;

    -- The pieces come from carrier_hex_tbl and the tract hexagons from
    -- carrier_hex_tract_tbl. If the two disagree, a tract hexagon could be
    -- missing from the pieces and never connect.
    SELECT count(*) INTO v_bad FROM (
        (SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl
         EXCEPT
         SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tract_tbl)
        UNION ALL
        (SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tract_tbl
         EXCEPT
         SELECT provider_id, technology, h3_res8_id FROM carrier_hex_tbl)) x;
    IF v_bad > 0 THEN
        RAISE EXCEPTION
          'carrier_hex_tbl and carrier_hex_tract_tbl disagree on % hexagons, so the two builds were made from different inputs. Rebuild the tract coverage with: psql -X -v rebuild=yes -f /home/boris/geo/src/claude/geo/carrier_nodes/h3_tract_coverage_build.sql. Nothing was built.',
          v_bad;
    END IF;

    SELECT count(*) INTO v_cands FROM step5_candidate_tbl;
    IF v_cands = 0 THEN
        RAISE EXCEPTION 'step5_candidate_tbl is empty. Nothing was built.';
    END IF;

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

    SELECT count(*) INTO v_bad
    FROM provider_tech_site_osm_tbl s
    WHERE (s.provider_id, s.technology) IN
          (SELECT provider_id, technology FROM step5_candidate_tbl)
      AND (s.lat IS NULL OR s.lon IS NULL OR s.site_key IS NULL);
    IF v_bad > 0 THEN
        RAISE EXCEPTION '% sites of the candidate carriers have no key or no coordinates. Nothing was built.', v_bad;
    END IF;
    RAISE NOTICE 'precheck passed: % candidates, the two coverage builds agree', v_cands;
END
$precheck$;

CREATE TABLE IF NOT EXISTS step5_hex_area_tbl (
    provider_id         integer  NOT NULL,
    technology          smallint NOT NULL,
    tract_geoid         text     NOT NULL,
    which               text     NOT NULL,
    reachable           boolean  NOT NULL,
    tract_hexes         integer  NOT NULL,
    tract_locations     integer  NOT NULL,
    connected_hexes     integer  NOT NULL,
    connected_locations integer  NOT NULL,
    obstacle_band       text     NOT NULL,
    PRIMARY KEY (provider_id, technology, tract_geoid, which),
    CHECK (which IN ('nearest', 'second')),
    CHECK (connected_hexes BETWEEN 0 AND tract_hexes),
    CHECK (connected_locations BETWEEN 0 AND tract_locations),
    CHECK (reachable = (connected_hexes > 0)),
    CHECK (reachable = (obstacle_band = 'connected')),
    CHECK ((tract_hexes = 0) = (obstacle_band = 'no served hexagon')),
    CHECK (obstacle_band IN ('connected', '1', '2', '3', '4 to 5', '6 to 10',
                             'more than 10', 'no served hexagon')));

COMMENT ON TABLE step5_hex_area_tbl IS
'Option C of step 5: one row per candidate path. reachable when any of the tract''s served hexagons connects to the site through adjacent served hexagons. obstacle_band is the width of the widest obstacle on the best route when it does not. Built by step5_hex_area.py.';

CREATE TABLE IF NOT EXISTS step5_hex_area_all_tbl (
    provider_id     integer  NOT NULL,
    technology      smallint NOT NULL,
    tract_geoid     text     NOT NULL,
    site_key        bigint   NOT NULL,
    km              double precision NOT NULL,
    basis           text     NOT NULL,
    connected_nodes integer  NOT NULL,
    PRIMARY KEY (provider_id, technology, tract_geoid),
    CHECK (basis IN ('nearest connected node', 'nearest node, none connected')),
    CHECK ((connected_nodes = 0) = (basis = 'nearest node, none connected')));

COMMENT ON TABLE step5_hex_area_all_tbl IS
'Option C, the any node choice: the nearest of all the carrier''s nodes that the tract connects to, by distance from the tract centroid, or the nearest node when it connects to none. Built by step5_hex_area.py.';

CREATE TABLE IF NOT EXISTS step5_hex_area_meta_tbl (
    fingerprint text        NOT NULL,
    seconds     numeric     NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now());

DO $fingerprint$
DECLARE
    v_cand    text;
    v_cov     text;
    v_site    text;
    v_rule    text := 'any served tract hexagon connects, site touches by own cell or neighbour, two candidate and any node choices, any node from the step 4 source within 160.9344 km, obstacle bands 1 2 3 5 10';
    v_fp      text;
    v_old     text;
    v_rebuild boolean := coalesce(current_setting('step5area.rebuild', true), 'no') = 'yes';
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
    SELECT md5(coalesce((SELECT fingerprint FROM h3_tract_meta_tbl
                         ORDER BY created_at DESC LIMIT 1), '') || ':'
               || (SELECT count(*) FROM h3_tract_done_tbl))
      INTO v_cov;
    SELECT md5(coalesce(string_agg(site_key || ':' || provider_id || ':'
                                   || technology || ':' || lat || ':' || lon
                                   || ':' || coalesce(source, ''),
                                   ',' ORDER BY site_key, provider_id,
                                   technology), ''))
      INTO v_site
    FROM provider_tech_site_osm_tbl
    WHERE (provider_id, technology) IN
          (SELECT provider_id, technology FROM step5_candidate_tbl);
    v_fp := 'c1:' || v_cand || ':' || v_cov || ':' || v_site || ':' || md5(v_rule);

    SELECT fingerprint INTO v_old FROM step5_hex_area_meta_tbl
    ORDER BY created_at DESC LIMIT 1;
    SELECT count(*) INTO n_rows FROM step5_hex_area_tbl;
    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;

    IF n_rows = 0 THEN
        v_status := 'compute';
        RAISE NOTICE 'no previous area test, computing';
    ELSIF v_rebuild THEN
        v_status := 'compute';
        RAISE NOTICE 'rebuild requested. The previous % rows stay until the new result is complete, then are replaced in one transaction.', n_rows;
    ELSIF v_old = v_fp AND n_rows = 2 * n_cands THEN
        v_status := 'up_to_date';
        RAISE NOTICE 'the area test is already complete for these inputs, % paths. Reporting only.', n_rows;
    ELSE
        changed := concat_ws(', ',
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 2) <> v_cand
                 THEN 'the step 5 candidates' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 3) <> v_cov
                 THEN 'the tract coverage build' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 4) <> v_site
                 THEN 'the carrier nodes' END,
            CASE WHEN v_old IS NULL OR split_part(v_old, ':', 5) <> md5(v_rule)
                 THEN 'the area rule' END,
            CASE WHEN n_rows <> 2 * n_cands
                 THEN 'the row count, ' || n_rows || ' of ' || 2 * n_cands END);
        RAISE EXCEPTION
          'the existing area test of % paths does not match the current inputs: %. NOTHING WAS DISCARDED. To replace it, run: python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_area.py --rebuild',
          n_rows, changed;
    END IF;
    PERFORM set_config('step5area.status', v_status || '|' || v_fp, false);
END
$fingerprint$;

SELECT current_setting('step5area.status') AS status;

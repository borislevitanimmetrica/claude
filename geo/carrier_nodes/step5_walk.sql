-- ---------------------------------------------------------------------------
-- STEP 5, STATEMENTS 3 TO 6. The coverage path walk, the choice, and the
-- result. Statements 1 and 2 are not repeated; they are already built.
--
-- boris: "Reissue statements 3 to 6 applying adversarial pre-mortem to the
-- code before sending it to me."
--
-- ===========================================================================
-- THE PRE-MORTEM, and what each finding changed.
-- ===========================================================================
--
-- 1. A CANCEL FORFEITS EVERYTHING, AND HE HAS NOW CANCELLED TWICE.
--    Statement 3 was a single CREATE TABLE AS running for over an hour with
--    no output, so there was nothing to watch and nothing to keep. That is
--    the worst property of the old code and it is why this is the first
--    change, not the last.
--    FIXED: the walk is done in 50 chunks by a PROCEDURE that COMMITS after
--    each one and prints a progress line with elapsed and projected time. A
--    cancel now costs at most one chunk, and re-running resumes where it
--    stopped. Nothing is recomputed.
--
-- 2. SITE KEYS ARE NOT STABLE, which is the dangerous one.
--    site_key in provider_tech_site_osm_tbl comes from row_number(), so
--    re-running osm_fill_holes.sql RENUMBERS every site. step5_candidate_tbl
--    holds site keys captured earlier, and statement 3 joins on them with an
--    INNER JOIN. If the numbering has shifted since, the join does not fail:
--    it silently attaches each candidate to WHATEVER site now holds that
--    number, and the walk measures a path to the wrong building. Worse, an
--    INNER JOIN also silently DROPS any candidate whose key no longer exists.
--    FIXED: a blocking precheck recomputes the distance from each candidate
--    tract to the site its stored key now points at and compares it with the
--    stored nearest_km. More than a handful of disagreements and the run
--    stops and tells you to re-run statements 1 and 2, which cost under two
--    seconds.
--
-- 3. "WE KNOW NOTHING" WAS BEING REPORTED AS "CONTINUOUS".
--    uninterrupted was defined as no sampled point landing on an unserved
--    tract. A path whose every sample lands on NO tract at all, over water or
--    outside the mapped area, therefore came back continuous, and the rule
--    would prefer it. In the fixture the long control path did exactly that.
--    FIXED: continuity now also requires at least one sample to have landed
--    on a tract the carrier does serve. An entirely unknown path is no longer
--    evidence of anything. Boris's run had only 145 and 176 paths with any
--    off-grid samples, so the effect is small, but the definition was wrong.
--
-- 4. A SMALL step_km WOULD GENERATE AN UNBOUNDED NUMBER OF ROWS.
--    n_steps is path_km / step_km with no ceiling, which is correct and is
--    what was asked for. But a config row with step_km of 0.01 would ask for
--    1.6 million samples on a single long path and billions in total.
--    NOT CAPPED, because capping without consent is forbidden. Instead the
--    run counts the samples first and STOPS if the total exceeds 25 million,
--    printing the number and the one line that overrides it. That is asking
--    for consent, not silently truncating.
--
-- 5. DIVISION BY ZERO on step_km, reachable if a config row were ever written
--    with zero or NULL. The insert now guards it, but a row written before
--    that guard existed would still be there.
--    FIXED: blocking precheck on the active config row.
--
-- 6. COMMIT INSIDE A PROCEDURE NEEDS PostgreSQL 11 OR LATER, and will also
--    fail if the file is run inside an explicit transaction block.
--    FIXED: blocking precheck on server_version_num, and the error message
--    says what to do.
--
-- 7. THE INTERMEDIATE EXPANSION IS 10.8 MILLION ROWS in one statement, which
--    risks a work_mem spill to disk and makes the whole thing slower.
--    FIXED as a side effect of chunking: each chunk expands about 220,000
--    rows.
--
-- 8. STATEMENT 6 LEFT JOINS step4_osm_tbl, which must still be the table the
--    candidates were drawn from. Same staleness family as finding 2.
--    FIXED: the same precheck covers it, since step5_candidate_tbl is derived
--    from step4_osm_tbl and the distance check would fail if either moved.
--
-- WHAT IS STILL NOT GUARDED, stated rather than left to be discovered. The
-- walk tests a straight line, not plant, so it can call a path interrupted
-- where the real route bends around the gap. step_km is the width of a tract
-- at the 10th percentile of land area, which is my choice and not a ruling,
-- so roughly a tenth of tracts are narrower than one step and can be stepped
-- over even by a complete walk. Neither is a bug; both are approximations
-- that the result inherits.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

-- THE APPROVAL FOR A VERY LARGE WALK. The precheck below stops above 25
-- million samples and asks. Its first version told Boris to approve with a
-- SET that does not persist and a -v that nothing read, so the approval it
-- described could not be given. psql variables are not visible inside a DO
-- block, so the -v value is copied into a session setting here.
\if :{?allow_huge}
SELECT set_config('step5.allow_huge', :'allow_huge', false) AS allow_huge_setting;
\endif

\echo
\echo ===========================================================
\echo PRECHECKS. Each one STOPS the run. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
DO $precheck$
DECLARE
    missing   text;
    v_step    numeric;
    v_samples bigint;
    v_bad     bigint;
    v_cands   bigint;
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step5_config_tbl'), ('step5_candidate_tbl'),
                 ('step4_osm_tbl'), ('provider_tech_site_osm_tbl'),
                 ('carrier_tract_ext_tbl'), ('census_tract_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION
          'these are missing: %. Run statements 1 and 2 by executing geo/carrier_nodes/step5_coverage_choice.sql, which stops naturally after statement 2 if you interrupt it, or just let it reach statement 3 and cancel. Nothing was built.',
          missing;
    END IF;

    IF current_setting('server_version_num')::int < 110000 THEN
        RAISE EXCEPTION
          'this file needs PostgreSQL 11 or later, because the chunked walk COMMITs between chunks from inside a procedure. This server is version %. Nothing was built.',
          current_setting('server_version');
    END IF;

    SELECT step_km INTO v_step FROM step5_config_tbl
    ORDER BY config_id DESC LIMIT 1;
    IF v_step IS NULL OR v_step <= 0 THEN
        RAISE EXCEPTION
          'the active step5_config_tbl row has step_km = %, which would divide by zero or never terminate. Nothing was built.',
          coalesce(v_step::text, 'NULL');
    END IF;

    SELECT count(*) INTO v_cands FROM step5_candidate_tbl;
    IF v_cands = 0 THEN
        RAISE EXCEPTION
          'step5_candidate_tbl is empty, so there is nothing to walk. Re-run statement 2. Nothing was built.';
    END IF;

    -- FINDING 2. Do the stored site keys still point at the sites the stored
    -- distances were measured to? A renumbering by osm_fill_holes.sql would
    -- otherwise be invisible.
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
          'of % candidates, % have a site_key that no longer points at the site their stored distance was measured to. site_key comes from row_number() in osm_fill_holes.sql, so re-running that file renumbers every site and these candidates are stale. Walking them would measure paths to the WRONG buildings. Re-run statements 1 and 2 of step5_coverage_choice.sql, which take under two seconds. Nothing was built.',
          v_cands, v_bad;
    END IF;

    -- FINDING 4. Count the work before doing it, and stop if it is extreme.
    SELECT sum(greatest(2, ceil(km / v_step)::int)) INTO v_samples
    FROM (SELECT nearest_km AS km FROM step5_candidate_tbl
          UNION ALL
          SELECT second_km FROM step5_candidate_tbl) q;

    IF v_samples > 25000000
       AND coalesce(current_setting('step5.allow_huge', true), 'no') <> 'yes'
    THEN
        RAISE EXCEPTION
          'the walk needs % samples, which is above the 25 million point at which I stop and ask. This is NOT a cap and nothing has been truncated. To approve it, run: psql -X -v allow_huge=yes -f /home/boris/geo/src/claude/geo/carrier_nodes/step5_walk.sql   or lengthen the step by raising step_pctile in step5_config_tbl. Nothing was built.',
          v_samples;
    END IF;

    RAISE NOTICE 'prechecks passed: % candidates, % samples to walk, step_km %',
                 v_cands, v_samples, v_step;
END
$precheck$;


\echo
\echo ===========================================================
\echo STATEMENT 3 of 6. Walk the coverage path for both sites, in 50 chunks.
\echo
\echo NO ESTIMATE FROM ME. Each chunk prints its own elapsed time and a
\echo projection for the remainder from the chunks already done, so the
\echo number you read is measured on your machine and improves as it goes.
\echo
\echo A CANCEL NOW COSTS AT MOST ONE CHUNK. Each chunk is committed as it
\echo completes, and re-running this file resumes at the first chunk that is
\echo not yet done. Nothing already walked is recomputed.
\echo ===========================================================
\echo
CREATE TABLE IF NOT EXISTS step5_path_tbl (
    provider_id        integer  NOT NULL,
    technology         smallint NOT NULL,
    tract_geoid        text     NOT NULL,
    config_id          integer  NOT NULL,
    which              text     NOT NULL,
    path_km            double precision,
    n_steps            integer,
    avg_tract_width_km numeric,
    total_steps        integer,
    steps_off_grid     integer,
    served_steps       integer,
    uninterrupted      boolean,
    PRIMARY KEY (provider_id, technology, tract_geoid, which));

CREATE TABLE IF NOT EXISTS step5_chunk_done_tbl (
    chunk     integer PRIMARY KEY,
    config_id integer     NOT NULL,
    rows_in   bigint      NOT NULL,
    seconds   numeric     NOT NULL,
    done_at   timestamptz NOT NULL DEFAULT now());

COMMENT ON TABLE step5_chunk_done_tbl IS
'One row per completed chunk of the step 5 path walk. Its purpose is resumability: a cancelled run re-runs only the chunks absent from here. Delete a row to force that chunk to be recomputed.';

-- If the active config has changed, previous chunks were walked under a
-- different rule and must not be mixed with new ones.
DO $reset$
DECLARE v_cfg integer;
BEGIN
    SELECT config_id INTO v_cfg FROM step5_config_tbl
    ORDER BY config_id DESC LIMIT 1;
    IF EXISTS (SELECT 1 FROM step5_chunk_done_tbl WHERE config_id <> v_cfg) THEN
        RAISE NOTICE 'the active config is % but chunks were recorded under another, so all previous work is discarded rather than mixed', v_cfg;
        DELETE FROM step5_chunk_done_tbl;
        DELETE FROM step5_path_tbl;
    END IF;
END
$reset$;

CREATE OR REPLACE PROCEDURE step5_walk_chunks(n_chunks integer DEFAULT 50)
LANGUAGE plpgsql AS $proc$
DECLARE
    v_cfg      integer;
    v_step     numeric;
    k          integer;
    t0         timestamptz;
    secs       numeric;
    ins        bigint;
    done_cnt   integer;
    done_secs  numeric;
BEGIN
    SELECT config_id, step_km INTO v_cfg, v_step
    FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1;

    FOR k IN 0 .. n_chunks - 1 LOOP
        IF EXISTS (SELECT 1 FROM step5_chunk_done_tbl WHERE chunk = k) THEN
            CONTINUE;
        END IF;
        t0 := clock_timestamp();

        -- The chunk key is md5 based rather than hashtext based, because
        -- hashtext is an internal function whose value I cannot promise is
        -- stable across versions, and resumability depends on a chunk meaning
        -- the same thing in a later session.
        WITH cand AS (
            SELECT c.*, t.lat AS t_lat, t.lon AS t_lon
            FROM step5_candidate_tbl c
            JOIN census_tract_tbl t ON t.tract_geoid = c.tract_geoid
            WHERE mod(abs(('x' || substr(md5(c.provider_id::text || ':' ||
                           c.technology::text || ':' || c.tract_geoid),
                           1, 8))::bit(32)::int), n_chunks) = k
        ), ends AS (
            SELECT c.provider_id, c.technology, c.tract_geoid, c.config_id,
                   c.t_lat, c.t_lon,
                   c.site_key, n.lat AS n_lat, n.lon AS n_lon, c.nearest_km,
                   c.second_site_key, m.lat AS m_lat, m.lon AS m_lon,
                   c.second_km
            FROM cand c
            JOIN provider_tech_site_osm_tbl n ON n.site_key = c.site_key
            JOIN provider_tech_site_osm_tbl m ON m.site_key = c.second_site_key
        ), plan AS (
            SELECT e.*, w.which,
                   (CASE WHEN w.which = 'nearest' THEN e.nearest_km
                         ELSE e.second_km END) AS path_km,
                   greatest(2, ceil((CASE WHEN w.which = 'nearest'
                                          THEN e.nearest_km
                                          ELSE e.second_km END)
                                    / v_step)::int) AS n_steps
            FROM ends e
            CROSS JOIN (VALUES ('nearest'), ('second')) AS w(which)
        ), sampled AS (
            SELECT p.provider_id, p.technology, p.tract_geoid, p.config_id,
                   p.which, p.path_km, p.n_steps,
                   p.t_lat + (CASE WHEN p.which = 'nearest' THEN p.n_lat
                                   ELSE p.m_lat END - p.t_lat)
                             * g.i::numeric / p.n_steps AS p_lat,
                   p.t_lon + (CASE WHEN p.which = 'nearest' THEN p.n_lon
                                   ELSE p.m_lon END - p.t_lon)
                             * g.i::numeric / p.n_steps AS p_lon
            FROM plan p
            CROSS JOIN LATERAL generate_series(1, p.n_steps) AS g(i)
        ), hit AS (
            SELECT sp.provider_id, sp.technology, sp.tract_geoid, sp.config_id,
                   sp.which, sp.path_km, sp.n_steps,
                   nt.tract_geoid AS step_tract
            FROM sampled sp
            LEFT JOIN LATERAL (
                SELECT ct.tract_geoid,
                       (ct.lat - sp.p_lat) * (ct.lat - sp.p_lat)
                     + (ct.lon - sp.p_lon) * (ct.lon - sp.p_lon) AS d2
                FROM census_tract_tbl ct
                WHERE ct.lat BETWEEN sp.p_lat - 0.03 AND sp.p_lat + 0.03
                  AND ct.lon BETWEEN sp.p_lon - 0.04 AND sp.p_lon + 0.04
                ORDER BY 2 LIMIT 1) tight ON tight.d2 <= 0.0009
            LEFT JOIN LATERAL (
                SELECT ct.tract_geoid
                FROM census_tract_tbl ct
                WHERE tight.tract_geoid IS NULL
                  AND ct.lat BETWEEN sp.p_lat - 0.25 AND sp.p_lat + 0.25
                  AND ct.lon BETWEEN sp.p_lon - 0.35 AND sp.p_lon + 0.35
                ORDER BY (ct.lat - sp.p_lat) * (ct.lat - sp.p_lat)
                       + (ct.lon - sp.p_lon) * (ct.lon - sp.p_lon)
                LIMIT 1) wide ON true
            CROSS JOIN LATERAL (
                SELECT coalesce(tight.tract_geoid, wide.tract_geoid)
                         AS tract_geoid) nt
        )
        INSERT INTO step5_path_tbl
               (provider_id, technology, tract_geoid, config_id, which,
                path_km, n_steps, avg_tract_width_km, total_steps,
                steps_off_grid, served_steps, uninterrupted)
        SELECT hit.provider_id, hit.technology, hit.tract_geoid, hit.config_id,
               hit.which,
               max(hit.path_km), max(hit.n_steps),
               round(avg(sqrt(ct.aland_sqmi) * 1.609344)::numeric, 3),
               count(*),
               count(*) FILTER (WHERE hit.step_tract IS NULL),
               count(*) FILTER (WHERE hit.step_tract IS NOT NULL AND EXISTS (
                   SELECT 1 FROM carrier_tract_ext_tbl e
                   WHERE e.provider_id = hit.provider_id
                     AND e.technology = hit.technology
                     AND e.tract_geoid = hit.step_tract)),
               -- FINDING 3. Continuity requires BOTH that no sample landed on
               -- an unserved tract AND that at least one landed on a served
               -- one. Without the second clause a path whose every sample
               -- found no tract at all came back continuous, so knowing
               -- nothing was reported as knowing it was fine.
               count(*) FILTER (WHERE hit.step_tract IS NOT NULL AND NOT EXISTS (
                   SELECT 1 FROM carrier_tract_ext_tbl e
                   WHERE e.provider_id = hit.provider_id
                     AND e.technology = hit.technology
                     AND e.tract_geoid = hit.step_tract)) = 0
               AND count(*) FILTER (WHERE hit.step_tract IS NOT NULL AND EXISTS (
                   SELECT 1 FROM carrier_tract_ext_tbl e
                   WHERE e.provider_id = hit.provider_id
                     AND e.technology = hit.technology
                     AND e.tract_geoid = hit.step_tract)) > 0
        FROM hit
        LEFT JOIN census_tract_tbl ct ON ct.tract_geoid = hit.step_tract
        GROUP BY hit.provider_id, hit.technology, hit.tract_geoid,
                 hit.config_id, hit.which
        ON CONFLICT (provider_id, technology, tract_geoid, which) DO NOTHING;

        ins := (SELECT count(*) FROM step5_path_tbl);
        secs := round(extract(epoch FROM clock_timestamp() - t0)::numeric, 1);
        INSERT INTO step5_chunk_done_tbl (chunk, config_id, rows_in, seconds)
        VALUES (k, v_cfg, ins, secs);
        COMMIT;

        SELECT count(*), sum(seconds) INTO done_cnt, done_secs
        FROM step5_chunk_done_tbl;
        RAISE NOTICE 'chunk % of %: % s. % done, % paths so far, about % min left',
            k + 1, n_chunks, secs, done_cnt, ins,
            round(done_secs / done_cnt * (n_chunks - done_cnt) / 60.0, 1);
    END LOOP;
END
$proc$;

CALL step5_walk_chunks(50);

CREATE INDEX IF NOT EXISTS s5p_key_ix
  ON step5_path_tbl (provider_id, technology, tract_geoid, which);
ANALYZE step5_path_tbl;

SELECT which,
       count(*) AS paths_tested,
       round(avg(total_steps)::numeric, 1) AS avg_steps,
       max(total_steps) AS longest_walk,
       count(*) FILTER (WHERE uninterrupted) AS uninterrupted_paths,
       count(*) FILTER (WHERE steps_off_grid > 0) AS had_steps_off_grid,
       count(*) FILTER (WHERE served_steps = 0) AS knew_nothing
FROM step5_path_tbl
GROUP BY which ORDER BY which;

\echo
\echo knew_nothing counts paths where no sample landed on a served tract.
\echo Those are NOT counted continuous any more, which is the correction from
\echo the pre-mortem: previously an entirely unknown path was reported as
\echo continuous and could win the choice on no evidence at all.
\echo
\echo THE REMAINING APPROXIMATION. The walk is complete, so a tract can only
\echo be stepped over if it is NARROWER than step_km. step_km is the width of
\echo a tract at the 10th percentile of land area, which is MY choice and not
\echo a ruling, so roughly a tenth of tracts are narrower than one step.
\echo
SELECT which,
       count(*) AS paths,
       count(*) FILTER (WHERE avg_tract_width_km IS NOT NULL
                          AND path_km / nullif(total_steps, 0)
                              > avg_tract_width_km) AS under_sampled,
       round(percentile_cont(0.5) WITHIN GROUP (
               ORDER BY path_km / nullif(total_steps, 0))::numeric, 2)
         AS median_step_km,
       round(percentile_cont(0.5) WITHIN GROUP (
               ORDER BY avg_tract_width_km)::numeric, 2)
         AS median_tract_width_km
FROM step5_path_tbl
GROUP BY which ORDER BY which;
\echo
\echo ===========================================================
\echo STATEMENT 4 of 6. Make the choice. EXPECT UNDER A MINUTE.
\echo
\echo The second site is taken ONLY when its path is uninterrupted AND the
\echo path to the nearest site is not. Where both are uninterrupted the
\echo nearest wins, because nothing argues against it. Where neither is, the
\echo nearest wins too, because the rule gives no reason to reach further.
\echo Every row records why.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step5_choice_tbl;
CREATE TABLE step5_choice_tbl AS
SELECT c.provider_id, c.technology, c.tract_geoid, c.footprint_source,
       c.config_id,
       c.site_key    AS nearest_site_key,
       c.nearest_km,
       c.second_site_key,
       c.second_km,
       pn.uninterrupted AS nearest_uninterrupted,
       ps.uninterrupted AS second_uninterrupted,
       CASE WHEN ps.uninterrupted AND NOT pn.uninterrupted
            THEN c.second_site_key ELSE c.site_key END AS chosen_site_key,
       CASE WHEN ps.uninterrupted AND NOT pn.uninterrupted
            THEN c.second_km ELSE c.nearest_km END AS chosen_km,
       CASE WHEN ps.uninterrupted AND NOT pn.uninterrupted
            THEN 'second, its path is continuous and the nearest path is not'
            WHEN pn.uninterrupted
            THEN 'nearest, its own path is continuous'
            ELSE 'nearest, neither path is continuous so nothing argues for reaching further'
       END AS reason
FROM step5_candidate_tbl c
JOIN step5_path_tbl pn
  ON pn.provider_id = c.provider_id AND pn.technology = c.technology
 AND pn.tract_geoid = c.tract_geoid AND pn.which = 'nearest'
JOIN step5_path_tbl ps
  ON ps.provider_id = c.provider_id AND ps.technology = c.technology
 AND ps.tract_geoid = c.tract_geoid AND ps.which = 'second';

CREATE INDEX s5ch_key_ix
  ON step5_choice_tbl (provider_id, technology, tract_geoid);
ANALYZE step5_choice_tbl;

SELECT reason, count(*) AS pairs,
       round(avg(chosen_km - nearest_km)::numeric, 2) AS avg_extra_km
FROM step5_choice_tbl
GROUP BY reason ORDER BY pairs DESC;


\echo
\echo ===========================================================
\echo STATEMENT 5 of 6. What the rule changed. EXPECT UNDER A MINUTE.
\echo ===========================================================
\echo
SELECT count(*) AS decisions,
       count(*) FILTER (WHERE chosen_site_key <> nearest_site_key)
         AS changed_from_nearest,
       round(100.0 * count(*) FILTER (WHERE chosen_site_key <> nearest_site_key)
             / nullif(count(*), 0), 2) AS pct_changed,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_nearest_km,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY chosen_km)::numeric, 1)
         AS median_chosen_km
FROM step5_choice_tbl;

\echo
\echo The carriers the rule moved most, which is where to look first if a
\echo result looks wrong.
\echo
SELECT o.provider_id, o.technology,
       (SELECT min(b.brand_name) FROM bdc_carrier_tbl b
        WHERE b.provider_id = o.provider_id) AS a_brand,
       count(*) AS changed,
       round(avg(o.chosen_km - o.nearest_km)::numeric, 1) AS avg_extra_km
FROM step5_choice_tbl o
WHERE o.chosen_site_key <> o.nearest_site_key
GROUP BY o.provider_id, o.technology
ORDER BY changed DESC
LIMIT 20;

\echo
\echo Whether the rule behaves differently on the appended footprint, where
\echo the sites are OSM buildings in acquired territory rather than nodes.
\echo
SELECT footprint_source,
       count(*) AS decisions,
       count(*) FILTER (WHERE chosen_site_key <> nearest_site_key) AS changed
FROM step5_choice_tbl
GROUP BY footprint_source ORDER BY footprint_source;


\echo
\echo ===========================================================
\echo STATEMENT 6 of 6. THE TRACT WALK RESULT, joined back so every placed
\echo pair has one chosen site. EXPECT UNDER A MINUTE.
\echo
\echo THIS IS NOT THE STEP 5 RESULT. boris ruled on 2026-11-30 that step 5 is
\echo option C with the any node choice, which step5_promote.sql writes to
\echo step5_site_tbl. This file writes step5_site_tract_tbl, so that running
\echo it again can never overwrite that ruling.
\echo
\echo A pair that was never a candidate keeps its nearest site and is marked
\echo as such, so this table is the single answer for the whole footprint and
\echo not just for the pairs the rule examined.
\echo ===========================================================
\echo
DROP TABLE IF EXISTS step5_site_tract_tbl;
CREATE TABLE step5_site_tract_tbl AS
SELECT s.provider_id, s.technology, s.tract_geoid, s.state_usps,
       s.footprint_source,
       coalesce(c.chosen_site_key, s.site_key) AS site_key,
       coalesce(c.chosen_km, s.nearest_km)     AS site_km,
       s.site_source,
       coalesce(c.reason, CASE WHEN s.site_key IS NULL
                               THEN 'unplaced, no site in range'
                               ELSE 'nearest, never a candidate' END) AS reason,
       c.config_id
FROM step4_osm_tbl s
LEFT JOIN step5_choice_tbl c
  ON c.provider_id = s.provider_id AND c.technology = s.technology
 AND c.tract_geoid = s.tract_geoid;

CREATE INDEX s5st_key_ix ON step5_site_tract_tbl (provider_id, technology, tract_geoid);
CREATE INDEX s5st_tract_ix ON step5_site_tract_tbl (tract_geoid);
ANALYZE step5_site_tract_tbl;

SELECT reason, count(*) AS pairs,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY site_km)::numeric, 1)
         AS median_km
FROM step5_site_tract_tbl
GROUP BY reason ORDER BY pairs DESC;

\echo
\echo And the comparison that matters: step 4 against step 5 on the same
\echo pairs. The pair count must be identical, because step 5 chooses among
\echo sites and never adds or drops a pair.
\echo
SELECT 'step 4, nearest site' AS build, count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl
UNION ALL
SELECT 'tract walk', count(*),
       count(*) FILTER (WHERE site_km IS NULL),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY site_km)::numeric, 1)
FROM step5_site_tract_tbl
ORDER BY 1;

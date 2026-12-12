-- ---------------------------------------------------------------------------
-- STEP 5 RESULT. boris 2026-11-30: step 5 is option C, with the any node
-- choice. This file writes that result to step5_site_tbl, one row per step 4
-- pair, which is the table steps 6 and 7 are to read.
--
-- WHAT EACH PAIR GETS:
--   a step 5 candidate   the any node choice of step5_hex_area.py: the
--                        nearest node the tract connects to through served
--                        hexagons, from the nodes step 4 could have chosen,
--                        or the nearest node when it connects to none
--   placed, not a        its step 4 nearest node, UNCHANGED. These pairs were
--   candidate            never tested for connection. step5_hex_area_noncand.py
--                        measures what the any node choice would do to them,
--                        and nothing here changes until boris rules on it.
--   unplaced             no site, as in step 4
--
-- NOTHING IS DISCARDED.
--   The tract walk result is not lost. If step5_site_tbl still holds it, it
--   is RENAMED to step5_site_tract_tbl, the table step5_walk.sql now writes.
--   If both already exist, this stops and asks, rather than choose which
--   tract result to keep.
--   A step5_site_tbl written by an earlier run of THIS file is derived, and
--   is rebuilt from the same tables.
--   Every change is in ONE transaction, so a failure leaves both as they
--   were.
--
-- STALENESS. The option C result is checked against the current candidates,
-- tract coverage and nodes, the same fingerprint step5_hex_area.py records,
-- and this stops if they differ.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE
    missing text;
    n_cands bigint;
    n_bad   bigint;
    v_cand  text;
    v_cov   text;
    v_site  text;
    v_rule  text := 'any served tract hexagon connects, site touches by own cell or neighbour, two candidate and any node choices, any node from the step 4 source within 160.9344 km, obstacle bands 1 2 3 5 10';
BEGIN
    SELECT string_agg(n, ', ') INTO missing
    FROM (VALUES ('step4_osm_tbl'), ('step5_candidate_tbl'),
                 ('step5_hex_area_tbl'), ('step5_hex_area_all_tbl'),
                 ('step5_hex_area_choice_tbl'), ('step5_hex_area_meta_tbl'),
                 ('h3_tract_meta_tbl'), ('h3_tract_done_tbl'),
                 ('provider_tech_site_osm_tbl')) AS v(n)
    WHERE to_regclass(v.n) IS NULL;
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing: %. Run step5_hex_area.py first. Nothing was changed.', missing;
    END IF;

    SELECT count(*) INTO n_cands FROM step5_candidate_tbl;
    IF (SELECT count(*) FROM step5_hex_area_all_tbl) <> n_cands
       OR (SELECT count(*) FROM step5_hex_area_choice_tbl) <> n_cands THEN
        RAISE EXCEPTION 'the option C tables do not hold one row per candidate (% candidates). Run step5_hex_area.py. Nothing was changed.', n_cands;
    END IF;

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
    IF (SELECT fingerprint FROM step5_hex_area_meta_tbl
        ORDER BY created_at DESC LIMIT 1) IS DISTINCT FROM
       'c1:' || v_cand || ':' || v_cov || ':' || v_site || ':' || md5(v_rule) THEN
        RAISE EXCEPTION 'the option C result was computed on different inputs than the current ones. Run python3 /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_area.py, which says which changed. Nothing was changed.';
    END IF;

    -- The choice table is rebuilt by the report after the area test. If the
    -- report failed after a rebuild, the two could differ.
    SELECT count(*) INTO n_bad
    FROM step5_hex_area_all_tbl a
    LEFT JOIN step5_hex_area_choice_tbl c
      ON c.provider_id = a.provider_id AND c.technology = a.technology
     AND c.tract_geoid = a.tract_geoid
    WHERE c.any_node_site_key IS DISTINCT FROM a.site_key;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% candidates have a different any node choice in step5_hex_area_choice_tbl than in step5_hex_area_all_tbl. Rerun psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/step5_hex_area_report.sql. Nothing was changed.', n_bad;
    END IF;

    SELECT count(*) INTO n_bad
    FROM step5_candidate_tbl c
    WHERE NOT EXISTS (SELECT 1 FROM step4_osm_tbl s
                      WHERE s.provider_id = c.provider_id
                        AND s.technology = c.technology
                        AND s.tract_geoid = c.tract_geoid);
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% candidates have no step 4 pair, so step 4 was rebuilt after step 5. Nothing was changed.', n_bad;
    END IF;
    -- The tract walk result must exist in one of its two places, both to be
    -- kept and for the comparison at the end.
    IF to_regclass('step5_site_tract_tbl') IS NULL
       AND (to_regclass('step5_site_tbl') IS NULL
            OR EXISTS (SELECT 1 FROM information_schema.columns
                       WHERE table_schema = current_schema()
                         AND table_name = 'step5_site_tbl'
                         AND column_name = 'step5_rule')) THEN
        RAISE EXCEPTION 'there is no tract walk result to keep, in step5_site_tract_tbl or step5_site_tbl. Run psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/step5_walk.sql, which resumes. Nothing was changed.';
    END IF;
    RAISE NOTICE 'precheck passed: % candidates, the option C result is current', n_cands;
END
$precheck$;

BEGIN;

DO $keep_tract$
DECLARE
    has_site  boolean := to_regclass('step5_site_tbl') IS NOT NULL;
    has_tract boolean := to_regclass('step5_site_tract_tbl') IS NOT NULL;
    is_c      boolean;
BEGIN
    IF NOT has_site THEN
        RAISE NOTICE 'no step5_site_tbl yet';
        RETURN;
    END IF;
    SELECT EXISTS (SELECT 1 FROM information_schema.columns
                   WHERE table_schema = current_schema()
                     AND table_name = 'step5_site_tbl'
                     AND column_name = 'step5_rule')
      INTO is_c;
    IF is_c THEN
        DROP TABLE step5_site_tbl;
        RAISE NOTICE 'step5_site_tbl was written by an earlier run of this file and is rebuilt';
    ELSIF NOT has_tract THEN
        ALTER TABLE step5_site_tbl RENAME TO step5_site_tract_tbl;
        ALTER INDEX IF EXISTS s5s_key_ix RENAME TO s5st_key_ix;
        ALTER INDEX IF EXISTS s5s_tract_ix RENAME TO s5st_tract_ix;
        RAISE NOTICE 'the tract walk result in step5_site_tbl was KEPT, renamed to step5_site_tract_tbl';
    ELSE
        RAISE EXCEPTION 'step5_site_tbl holds a tract walk result and step5_site_tract_tbl also exists, so there are two tract results and I will not choose which to keep. NOTHING WAS CHANGED. Compare them, drop the one you do not want, and rerun this file.';
    END IF;
END
$keep_tract$;

CREATE TABLE step5_site_tbl AS
SELECT s.provider_id, s.technology, s.tract_geoid, s.state_usps,
       s.footprint_source,
       CASE WHEN a.tract_geoid IS NOT NULL THEN a.site_key ELSE s.site_key END
         AS site_key,
       CASE WHEN a.tract_geoid IS NOT NULL THEN a.km ELSE s.nearest_km END
         AS site_km,
       s.site_source,
       CASE WHEN s.site_key IS NULL THEN 'unplaced, no site in range'
            WHEN a.tract_geoid IS NULL THEN 'nearest, never a candidate'
            WHEN a.basis = 'nearest node, none connected'
            THEN 'nearest, the tract connects to no node'
            WHEN a.site_key = s.site_key
            THEN 'nearest, the tract connects to it'
            WHEN a.site_key = s.second_site_key
            THEN 'the step 4 second site, the nearest node it connects to'
            ELSE 'a further node, the nearest node it connects to'
       END AS reason,
       c.config_id,
       'option C, any node choice, boris 2026-11-30'::text AS step5_rule,
       a.connected_nodes
FROM step4_osm_tbl s
LEFT JOIN step5_hex_area_all_tbl a
  ON a.provider_id = s.provider_id AND a.technology = s.technology
 AND a.tract_geoid = s.tract_geoid
LEFT JOIN step5_candidate_tbl c
  ON c.provider_id = s.provider_id AND c.technology = s.technology
 AND c.tract_geoid = s.tract_geoid;

DO $check$
DECLARE n_bad bigint;
BEGIN
    IF (SELECT count(*) FROM step5_site_tbl) <> (SELECT count(*) FROM step4_osm_tbl) THEN
        RAISE EXCEPTION 'step5_site_tbl has % rows against % step 4 pairs. Step 5 chooses among sites and never changes the pair count. Rolled back, nothing was changed.',
          (SELECT count(*) FROM step5_site_tbl), (SELECT count(*) FROM step4_osm_tbl);
    END IF;
    SELECT count(*) INTO n_bad FROM step5_site_tbl
    WHERE (site_key IS NULL) <> (reason = 'unplaced, no site in range');
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs gained or lost a site in step 5. Rolled back, nothing was changed.', n_bad;
    END IF;
    SELECT count(*) INTO n_bad
    FROM (SELECT provider_id, technology, tract_geoid FROM step5_site_tbl
          GROUP BY 1, 2, 3 HAVING count(*) > 1) d;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs appear more than once. Rolled back, nothing was changed.', n_bad;
    END IF;
END
$check$;

CREATE INDEX s5s_key_ix ON step5_site_tbl (provider_id, technology, tract_geoid);
CREATE INDEX s5s_tract_ix ON step5_site_tbl (tract_geoid);

COMMENT ON TABLE step5_site_tbl IS
'THE STEP 5 RESULT, boris 2026-11-30: option C with the any node choice for the step 5 candidates, the step 4 nearest node for every other placed pair. One row per step 4 pair. Built by step5_promote.sql. The tract walk result is in step5_site_tract_tbl.';

COMMIT;

ANALYZE step5_site_tbl;

\echo
\echo ===========================================================
\echo THE STEP 5 RESULT, now in step5_site_tbl.
\echo ===========================================================
\echo
SELECT reason, count(*) AS pairs,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY site_km)::numeric, 1)
         AS median_km
FROM step5_site_tbl
GROUP BY reason ORDER BY pairs DESC;

\echo
\echo Step 4, the tract walk and the step 5 result on the same pairs. The
\echo pair and unplaced counts must be identical on every row.
\echo
SELECT 'a. step 4, nearest site' AS build, count(*) AS pairs,
       count(*) FILTER (WHERE nearest_km IS NULL) AS unplaced,
       count(*) FILTER (WHERE nearest_km IS NOT NULL) AS placed,
       NULL::bigint AS not_the_nearest,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY nearest_km)::numeric, 1)
         AS median_km
FROM step4_osm_tbl
UNION ALL
SELECT 'b. tract walk, step5_site_tract_tbl', count(*),
       count(*) FILTER (WHERE t.site_km IS NULL),
       count(*) FILTER (WHERE t.site_km IS NOT NULL),
       count(*) FILTER (WHERE t.site_key IS DISTINCT FROM s.site_key),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY t.site_km)::numeric, 1)
FROM step5_site_tract_tbl t
JOIN step4_osm_tbl s
  ON s.provider_id = t.provider_id AND s.technology = t.technology
 AND s.tract_geoid = t.tract_geoid
UNION ALL
SELECT 'c. step 5 result, step5_site_tbl', count(*),
       count(*) FILTER (WHERE r.site_km IS NULL),
       count(*) FILTER (WHERE r.site_km IS NOT NULL),
       count(*) FILTER (WHERE r.site_key IS DISTINCT FROM s.site_key),
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY r.site_km)::numeric, 1)
FROM step5_site_tbl r
JOIN step4_osm_tbl s
  ON s.provider_id = r.provider_id AND s.technology = r.technology
 AND s.tract_geoid = r.tract_geoid
ORDER BY 1;

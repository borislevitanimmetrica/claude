-- ---------------------------------------------------------------------------
-- CHECKS on step 5 over the nodes. Run by step5_node_assign.py INSIDE the
-- transaction that saves it, so a failure replaces nothing. RAISES.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql

DO $check$
DECLARE n_bad bigint;
BEGIN
    -- One row per step 4 pair, and unplaced exactly where step 4 is.
    IF (SELECT count(*) FROM step5_node_site_tbl) <> (SELECT count(*) FROM step4_node_tbl) THEN
        RAISE EXCEPTION 'step5_node_site_tbl has % rows against % in step4_node_tbl.',
          (SELECT count(*) FROM step5_node_site_tbl), (SELECT count(*) FROM step4_node_tbl);
    END IF;
    SELECT count(*) INTO n_bad
    FROM step5_node_site_tbl s JOIN step4_node_tbl p
      ON p.provider_id = s.provider_id AND p.technology = s.technology AND p.tract_geoid = s.tract_geoid
    WHERE (p.node_id IS NULL) <> (s.node_id IS NULL)
       OR s.nearest_node_id IS DISTINCT FROM p.node_id;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs gained or lost a node, or changed their nearest node, in step 5.', n_bad;
    END IF;

    -- The chosen node is the carrier's, in the pair's merge group, no nearer
    -- than the nearest, and within the limit.
    SELECT count(*) INTO n_bad
    FROM step5_node_site_tbl s JOIN headend_node_tbl n ON n.node_id = s.node_id
    WHERE n.provider_id <> s.provider_id
       OR n.merge_group <> CASE WHEN s.technology = 10 THEN 'dsl' ELSE 'broadband' END
       OR s.km < s.nearest_km - 0.5
       OR s.km > node_assign_max_multiple() * s.nearest_km + 0.5;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs have a node of another carrier or group, nearer than the nearest, or beyond % times it. This is a bug.', n_bad, node_assign_max_multiple();
    END IF;
    RAISE NOTICE 'all step 5 node checks pass';
END
$check$;

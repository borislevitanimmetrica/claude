-- ---------------------------------------------------------------------------
-- CHECKS on the node merge. Run by carrier_node_merge.py INSIDE the
-- transaction that saves the merge, so a failure replaces nothing. RAISES
-- on failure.
--
-- Distances use the cosine of the MEAN latitude, as carrier_node_merge.py
-- does, so a pair is close or not whichever end is taken first. The 0.5 m
-- allowance covers the rounding of stored coordinates to 7 decimals, about
-- 1 cm; it is far below any distance that matters.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on
\ir carrier_node_limits.sql

DO $check$
DECLARE
    n_bad bigint;
    sep   double precision;
BEGIN
    IF to_regclass('headend_node_tbl') IS NULL OR to_regclass('headend_node_member_tbl') IS NULL
       OR to_regclass('headend_node_close_pair_tbl') IS NULL THEN
        RAISE EXCEPTION 'the merge tables are missing. Run carrier_node_merge.py. Nothing was reported.';
    END IF;
    SELECT min_separation_km INTO sep FROM step5_config_tbl ORDER BY config_id DESC LIMIT 1;

    -- 1. Separation: no two nodes of one carrier and group within the
    -- minimum separation, except the pairs recorded as kept apart.
    SELECT count(*) INTO n_bad
    FROM headend_node_tbl a
    JOIN headend_node_tbl b
      ON b.provider_id = a.provider_id AND b.merge_group = a.merge_group
     AND b.node_id > a.node_id
     AND b.lat BETWEEN a.lat - sep / 110.0 AND a.lat + sep / 110.0
    WHERE 6371 * sqrt(pow(radians(b.lat - a.lat), 2) +
            pow(radians(((b.lon - a.lon + 540) - floor((b.lon - a.lon + 540) / 360) * 360) - 180)
                * cos(radians((a.lat + b.lat) / 2)), 2)) < sep - 0.0005
      AND NOT EXISTS (SELECT 1 FROM headend_node_close_pair_tbl c
                      WHERE c.node_a = a.node_id AND c.node_b = b.node_id);
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs of nodes are within the minimum separation and not recorded as kept apart. This is a bug; report this line.', n_bad;
    END IF;

    -- 2. No node holds two buildings further apart than the minimum
    -- separation: separate COs in one city are never conflated.
    SELECT count(*) INTO n_bad
    FROM headend_node_member_tbl x
    JOIN headend_node_member_tbl y
      ON y.node_id = x.node_id AND y.member_kind = 'building' AND y.member_id > x.member_id
    WHERE x.member_kind = 'building'
      AND 6371 * sqrt(pow(radians(y.lat - x.lat), 2) +
            pow(radians(((y.lon - x.lon + 540) - floor((y.lon - x.lon + 540) / 360) * 360) - 180)
                * cos(radians((x.lat + y.lat) / 2)), 2)) >= sep + 0.0005;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% pairs of buildings in one node are further apart than the minimum separation. This is a bug; report this line.', n_bad;
    END IF;

    -- 3. Groups: a dsl node holds only technology 10, a broadband node only
    -- 40 and 50; one carrier per node.
    SELECT count(*) INTO n_bad FROM headend_node_tbl
    WHERE (merge_group = 'dsl' AND technologies <> '{10}')
       OR (merge_group = 'broadband' AND (10 = ANY (technologies) OR NOT technologies <@ '{40,50}'));
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% nodes mix DSL with cable or fibre. This is a bug; report this line.', n_bad;
    END IF;
    SELECT count(*) INTO n_bad
    FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id
    WHERE m.provider_id <> n.provider_id OR m.merge_group <> n.merge_group;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% members belong to another carrier or group than their node. This is a bug; report this line.', n_bad;
    END IF;

    -- 4. A device joined to a building lies within building_max_km().
    SELECT count(*) INTO n_bad FROM headend_node_member_tbl
    WHERE member_kind = 'device' AND how <> 'device cluster'
      AND km_to_node > building_max_km() + 0.0005;
    IF n_bad > 0 THEN
        RAISE EXCEPTION '% devices joined a building further than building_max_km(), city centroid devices included. This is a bug; report this line.', n_bad;
    END IF;
    RAISE NOTICE 'all 4 merge checks pass';
END
$check$;

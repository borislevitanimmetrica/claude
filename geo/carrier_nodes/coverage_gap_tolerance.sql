-- ---------------------------------------------------------------------------
-- WHAT A GAP TOLERANCE WOULD KEEP. boris 2026-12-20, option 2 of answer 2:
-- a tract is served by a node only when the carrier's BDC coverage joins
-- them, allowing gaps of up to N unserved H3 resolution 8 cells. Answer 2
-- itself is NOT applied (boris 2026-12-20: leave the current rule); this
-- measures what each N would keep, read only.
--
-- A pair of step5_node_site_tbl is served
--   now          when step 5 placed it (node_id not null)
--   under N = 0  when its basis is 'nearest connected node' or 'nearest
--                node, connected only beyond the limit', as in
--                coverage_connected_measure.sql
--   under N > 0  also when step5_connect_cause_tbl gives it cause c with
--                gap_cells of N or fewer
-- A carrier ZCTA (carrier, merge group, ZCTA with land in a tract of the
-- pair) is served when any of its pairs is; a ZCTA when any carrier ZCTA is.
-- Run by step5_connect_diagnose.py after it writes step5_connect_cause_tbl.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/coverage_gap_tolerance.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('step5_node_site_tbl', 'step5_node_assign.py'), ('step5_connect_cause_tbl', 'step5_connect_diagnose.py'),
                 ('tract_zcta_tbl', 'step7_tract_zcta.sql')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was measured.', bad;
    END IF;
    IF EXISTS (SELECT 1 FROM step5_node_site_tbl s
               LEFT JOIN step5_connect_cause_tbl c USING (provider_id, technology, tract_geoid)
               WHERE s.basis = 'nearest node, none connected' AND c.tract_geoid IS NULL)
       OR EXISTS (SELECT 1 FROM step5_connect_cause_tbl c
                  LEFT JOIN step5_node_site_tbl s USING (provider_id, technology, tract_geoid)
                  WHERE s.basis IS DISTINCT FROM 'nearest node, none connected') THEN
        RAISE EXCEPTION 'step5_connect_cause_tbl is not from the current step5_node_site_tbl. Run step5_connect_diagnose.py again. Nothing was measured.';
    END IF;
END
$precheck$;

CREATE TEMP TABLE gt_pair_tmp AS
SELECT s.provider_id, s.merge_group, s.tract_geoid,
       s.node_id IS NOT NULL AS served_now,
       CASE WHEN s.basis IN ('nearest connected node', 'nearest node, connected only beyond the limit') THEN 0
            WHEN c.cause LIKE 'c.%' THEN c.gap_cells END AS needs_gap
FROM step5_node_site_tbl s
LEFT JOIN step5_connect_cause_tbl c USING (provider_id, technology, tract_geoid)
WHERE s.merge_group IS NOT NULL;

CREATE TEMP TABLE gt_cz_tmp AS
SELECT p.provider_id, p.merge_group, z.zcta, bool_or(p.served_now) AS served_now, min(p.needs_gap) AS needs_gap
FROM gt_pair_tmp p
JOIN tract_zcta_tbl z ON z.tract_geoid = p.tract_geoid AND z.arealand_part > 0
GROUP BY 1, 2, 3;

\echo
\echo ===========================================================
\echo GAP TOLERANCE: what answer 2 would keep if gaps of up to N cells were
\echo allowed. N = 0 is answer 2 as first stated. Read only.
\echo ===========================================================
\echo
SELECT n.gap_cells AS allowed_gap_cells,
       count(*) FILTER (WHERE c.served_now) AS carrier_zctas_now,
       count(*) FILTER (WHERE c.served_now AND c.needs_gap <= n.gap_cells) AS carrier_zctas_kept,
       count(*) FILTER (WHERE c.served_now AND NOT coalesce(c.needs_gap <= n.gap_cells, false)) AS carrier_zctas_lost,
       (SELECT count(DISTINCT zcta) FROM gt_cz_tmp WHERE served_now) AS zctas_now,
       (SELECT count(*) FROM (SELECT zcta FROM gt_cz_tmp WHERE served_now GROUP BY zcta
                              HAVING bool_or(needs_gap <= n.gap_cells)) k) AS zctas_kept
FROM (VALUES (0), (1), (2), (3), (5), (10)) AS n(gap_cells)
CROSS JOIN gt_cz_tmp c
GROUP BY n.gap_cells ORDER BY n.gap_cells;

\echo
\echo GAP TOLERANCE MEASURE DONE

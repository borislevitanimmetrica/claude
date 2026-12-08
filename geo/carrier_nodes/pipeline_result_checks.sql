-- ---------------------------------------------------------------------------
-- PASS OR FAIL CHECKS on the result of rerun_from_operator.sh, on the real
-- data, so a run can be judged without reading its whole output.
--
--   C1  no carrier ZCTA of the first pass is lost in the second, after the
--       infrastructure and city centroid nodes are excluded from steps 4
--       and 5 (node_pass1_carrier_zcta_tbl against node_zcta_tbl)
--   C2  the Bent Street buildings, Cambridge MA: w29869997 and w1138416245
--       (185 Bent Street) in nodes of Astound, Xfinity and Verizon only,
--       w29719593 (250 Bent Street) in nodes of AT&T only, as boris's runs
--       of 2026-12-04 and 2026-12-05 showed. SKIP where none of the three is
--       in the merge
--   C3  every range step 6 placed is in ip_zip_tbl, unless its node serves
--       no tract and sits in no ZCTA; and every range of ip_zip_tbl was
--       placed
--   C4  every range in scope has one outcome, and a range is placed exactly
--       when ip_node_tbl holds it
--   C5  no range is placed at a city centroid node (boris 2026-12-05)
--   C6  ip_zip_tbl is from the current step 7: every ZIP it gives through a
--       node's ZIP set is still in that set
-- Prints one line per check, then RESULT CHECKS: n PASS, n FAIL, n SKIP, and
-- stops with an error when any check fails. READ ONLY.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/pipeline_result_checks.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('node_pass1_carrier_zcta_tbl', 'node_infra_decision.sql'), ('node_zcta_tbl', 'step7_node_zcta.sql'),
                 ('node_zip_tbl', 'step7_node_zcta.sql'), ('ip_node_range_tbl', 'step6_ip_node.sql'),
                 ('ip_node_tbl', 'step6_ip_node.sql'), ('ip_zip_tbl', 'step8_ip_zip.py'),
                 ('headend_node_tbl', 'carrier_node_merge.py'), ('headend_node_member_tbl', 'carrier_node_merge.py')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was checked.', bad;
    END IF;
END
$precheck$;

CREATE TEMP TABLE rc_tmp (id text PRIMARY KEY, status text NOT NULL, detail text NOT NULL);

INSERT INTO rc_tmp
SELECT 'C1', CASE WHEN lost = 0 THEN 'PASS' ELSE 'FAIL' END,
       format('%s carrier ZCTAs in the first pass, %s in the second, %s lost', p1, p2, lost)
FROM (SELECT (SELECT count(*) FROM node_pass1_carrier_zcta_tbl) AS p1,
             (SELECT count(*) FROM (SELECT DISTINCT provider_id, merge_group, zcta FROM node_zcta_tbl) q) AS p2,
             (SELECT count(*) FROM node_pass1_carrier_zcta_tbl a
              LEFT JOIN (SELECT DISTINCT provider_id, merge_group, zcta FROM node_zcta_tbl) b
                     ON b.provider_id = a.provider_id AND b.merge_group = a.merge_group AND b.zcta = a.zcta
              WHERE b.zcta IS NULL) AS lost) x;

INSERT INTO rc_tmp
SELECT 'C2',
       CASE WHEN got185 IS NULL AND got250 IS NULL THEN 'SKIP'
            WHEN got185 IS NOT DISTINCT FROM '130079,130317,131425' AND got250 IS NOT DISTINCT FROM '130077' THEN 'PASS'
            ELSE 'FAIL' END,
       format('185 Bent Street in nodes of %s, 250 Bent Street in nodes of %s', coalesce(got185, 'none'), coalesce(got250, 'none'))
FROM (SELECT (SELECT string_agg(DISTINCT n.provider_id::text, ',' ORDER BY n.provider_id::text)
              FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id
              WHERE m.member_kind = 'building' AND m.member_id IN ('w29869997', 'w1138416245')) AS got185,
             (SELECT string_agg(DISTINCT n.provider_id::text, ',' ORDER BY n.provider_id::text)
              FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id
              WHERE m.member_kind = 'building' AND m.member_id = 'w29719593') AS got250) x;

CREATE TEMP TABLE rc_placed_tmp AS
SELECT i.network, bool_or(z.node_id IS NOT NULL) AS node_has_zips
FROM ip_node_tbl i LEFT JOIN (SELECT DISTINCT node_id FROM node_zip_tbl) z ON z.node_id = i.node_id
GROUP BY i.network;
ALTER TABLE rc_placed_tmp ADD PRIMARY KEY (network);

INSERT INTO rc_tmp
SELECT 'C3', CASE WHEN missing = 0 AND extra = 0 THEN 'PASS' ELSE 'FAIL' END,
       format('%s placed ranges, %s in ip_zip_tbl, %s with no ZIP because their nodes serve no tract and sit in no ZCTA; %s missing, %s not placed',
              placed, with_zip, placed - with_zip, missing, extra)
FROM (SELECT (SELECT count(*) FROM rc_placed_tmp) AS placed,
             (SELECT count(DISTINCT network) FROM ip_zip_tbl) AS with_zip,
             (SELECT count(*) FROM rc_placed_tmp p
              LEFT JOIN (SELECT DISTINCT network FROM ip_zip_tbl) z ON z.network = p.network
              WHERE p.node_has_zips AND z.network IS NULL) AS missing,
             (SELECT count(*) FROM (SELECT DISTINCT network FROM ip_zip_tbl) z
              LEFT JOIN rc_placed_tmp p ON p.network = z.network WHERE p.network IS NULL) AS extra) x;

INSERT INTO rc_tmp
SELECT 'C4', CASE WHEN no_outcome = 0 AND placed_without = 0 AND held_not_placed = 0 THEN 'PASS' ELSE 'FAIL' END,
       format('%s ranges in scope; %s with no outcome, %s placed but not in ip_node_tbl, %s in ip_node_tbl but not placed',
              ranges, no_outcome, placed_without, held_not_placed)
FROM (SELECT (SELECT count(*) FROM ip_node_range_tbl) AS ranges,
             (SELECT count(*) FROM ip_node_range_tbl WHERE outcome IS NULL) AS no_outcome,
             (SELECT count(*) FROM ip_node_range_tbl r LEFT JOIN rc_placed_tmp p ON p.network = r.network
              WHERE r.outcome = 'placed' AND p.network IS NULL) AS placed_without,
             (SELECT count(*) FROM rc_placed_tmp p LEFT JOIN ip_node_range_tbl r ON r.network = p.network
              WHERE r.outcome IS DISTINCT FROM 'placed') AS held_not_placed) x;

INSERT INTO rc_tmp
SELECT 'C5', CASE WHEN n = 0 THEN 'PASS' ELSE 'FAIL' END,
       format('%s ranges placed at a city centroid node', n)
FROM (SELECT count(DISTINCT i.network) AS n FROM ip_node_tbl i
      JOIN headend_node_tbl h ON h.node_id = i.node_id WHERE h.basis = 'city centroid') x;

INSERT INTO rc_tmp
SELECT 'C6', CASE WHEN n = 0 THEN 'PASS' ELSE 'FAIL' END,
       format('%s rows of ip_zip_tbl give a ZIP no longer in the ZIP set of their node', n)
FROM (SELECT count(*) AS n FROM ip_zip_tbl z
      LEFT JOIN node_zip_tbl s ON s.node_id = z.node_id AND s.zip = z.zip
      WHERE z.zip_kind <> 'ZCTA the node sits in' AND s.node_id IS NULL) x;

\echo
\echo ===========================================================
\echo RESULT CHECKS on this database.
\echo ===========================================================
\echo
\set QUIET on
\pset tuples_only on
\pset format unaligned
SELECT status || '  ' || id || '  ' || detail FROM rc_tmp ORDER BY id;
SELECT 'RESULT CHECKS: ' || count(*) FILTER (WHERE status = 'PASS') || ' PASS, '
       || count(*) FILTER (WHERE status = 'FAIL') || ' FAIL, '
       || count(*) FILTER (WHERE status = 'SKIP') || ' SKIP' FROM rc_tmp;
\pset tuples_only off
\pset format aligned
\set QUIET off

DO $verdict$
BEGIN
    IF EXISTS (SELECT 1 FROM rc_tmp WHERE status = 'FAIL') THEN
        RAISE EXCEPTION 'RESULT CHECKS FAILED: %', (SELECT string_agg(id, ', ' ORDER BY id) FROM rc_tmp WHERE status = 'FAIL');
    END IF;
END
$verdict$;

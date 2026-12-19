-- ---------------------------------------------------------------------------
-- WHY IS h3_coverage_build.sql SLOW. Read only, safe to run from a SECOND
-- terminal while the build is still running. It executes nothing heavy:
-- every plan below is EXPLAIN WITHOUT ANALYZE, which plans a statement and
-- does not run it.
--
-- Boris reported no progress line within five minutes of the CALL starting,
-- on a first file of 1,893,607 rows, where the probe read a file of similar
-- size in 6.8 s. Two causes fit, and this file tells them apart instead of
-- my guessing:
--
--   A. Files ARE finishing and the progress lines are not reaching the
--      screen. Then h3_coverage_done_tbl already holds rows.
--   B. The first file really is slow. Then h3_coverage_done_tbl is empty,
--      and the plans in statement 3 show why. The suspect is a nested loop
--      over carrier_tract_ext_tbl chosen because the planner believes one
--      source file holds far fewer rows than it does, which statement 2
--      checks by showing when each table was last analysed.
-- ---------------------------------------------------------------------------

\timing on
\set ON_ERROR_STOP on

\echo
\echo ===========================================================
\echo STATEMENT 1 of 3. Is anything finishing, and is the build waiting.
\echo ===========================================================
\echo
SELECT (SELECT count(*) FROM h3_coverage_done_tbl) AS files_done,
       coalesce(pg_size_pretty(pg_total_relation_size(to_regclass('bdc_hex_any_tbl'))), 'absent')
         AS any_hex_size,
       coalesce(pg_size_pretty(pg_total_relation_size(to_regclass('carrier_hex_tbl'))), 'absent')
         AS carrier_hex_size;

\echo
\echo The build session itself. A wait_event_type of Lock means it is blocked
\echo by another session, which is named in blocked_by.
\echo
SELECT pid, state, wait_event_type, wait_event,
       date_trunc('second', now() - query_start) AS running_for,
       pg_blocking_pids(pid) AS blocked_by,
       left(regexp_replace(query, '[[:space:]]+', ' ', 'g'), 60) AS query_head
FROM pg_stat_activity
WHERE state <> 'idle' AND pid <> pg_backend_pid()
ORDER BY query_start;


\echo
\echo ===========================================================
\echo STATEMENT 2 of 3. Does the planner know how big the tables are.
\echo
\echo estimated_rows is what the planner believes; live_rows is what the
\echo statistics collector counted. A large gap, or a NULL last analysed
\echo date on bdc_availability_tbl, means plans are built on wrong sizes.
\echo ===========================================================
\echo
SELECT c.relname AS table_name,
       c.reltuples::bigint AS estimated_rows,
       s.n_live_tup AS live_rows,
       greatest(s.last_analyze, s.last_autoanalyze) AS last_analysed
FROM pg_class c
JOIN pg_stat_user_tables s ON s.relid = c.oid
WHERE c.relname IN ('bdc_availability_tbl', 'carrier_tract_ext_tbl',
                    'bdc_carrier_tbl', 'census_tract_tbl', 'carrier_hex_tbl',
                    'bdc_hex_any_tbl')
ORDER BY c.relname;

\echo
\echo What the planner expects to read for the first file, against the
\echo 1,893,607 rows it really holds.
\echo
EXPLAIN
SELECT count(*) FROM bdc_availability_tbl
WHERE source_file_id = (SELECT min(source_file_id) FROM bdc_source_file_tbl);


\echo
\echo ===========================================================
\echo STATEMENT 3 of 3. The plans for the three statements the build runs
\echo per file, for the first file. PLANNED ONLY, NOT RUN.
\echo
\echo Look for Nested Loop with carrier_tract_ext_tbl or census_tract_tbl on
\echo its inner side. With a million or more outer rows that is the cause.
\echo Hash Join on those tables is the healthy shape.
\echo ===========================================================
\echo
\echo The set of hexagons with any location.
\echo
EXPLAIN
INSERT INTO bdc_hex_any_tbl (h3_res8_id)
SELECT DISTINCT a.h3_res8_id
FROM bdc_availability_tbl a
WHERE a.source_file_id = 1
  AND a.h3_res8_id IS NOT NULL
ON CONFLICT (h3_res8_id) DO NOTHING;

\echo
\echo Native carrier hexagons.
\echo
EXPLAIN
INSERT INTO carrier_hex_tbl
       (provider_id, technology, h3_res8_id, footprint_source)
SELECT DISTINCT c.provider_id, a.technology, a.h3_res8_id, 'native'
FROM bdc_availability_tbl a
JOIN bdc_carrier_tbl c ON c.carrier_key = a.carrier_key
JOIN carrier_tract_ext_tbl e
  ON e.provider_id = c.provider_id
 AND e.technology = a.technology
 AND e.tract_geoid = a.tract_geoid
 AND e.footprint_source = 'native'
WHERE a.source_file_id = 1
  AND a.technology IN (10, 40, 50)
  AND a.h3_res8_id IS NOT NULL
ON CONFLICT (provider_id, technology, h3_res8_id)
DO UPDATE SET footprint_source = 'native'
WHERE carrier_hex_tbl.footprint_source <> 'native';

\echo
\echo Extension carrier hexagons.
\echo
EXPLAIN
INSERT INTO carrier_hex_tbl
       (provider_id, technology, h3_res8_id, footprint_source)
SELECT DISTINCT r.target_provider_id, a.technology, a.h3_res8_id,
       'extension'
FROM bdc_availability_tbl a
JOIN bdc_carrier_tbl c ON c.carrier_key = a.carrier_key
JOIN h3_extension_rule_tbl r
  ON r.source_provider_id = c.provider_id
 AND r.technology = a.technology
JOIN census_tract_tbl t ON t.tract_geoid = a.tract_geoid
JOIN carrier_tech_state_scope_tbl sc
  ON sc.brand_key = r.to_brand_key
 AND sc.technology = r.technology
 AND sc.state_usps = t.state_usps
WHERE a.source_file_id = 1
  AND a.h3_res8_id IS NOT NULL
  AND EXISTS (SELECT 1 FROM carrier_tract_ext_tbl e
              WHERE e.provider_id = r.target_provider_id
                AND e.technology = a.technology
                AND e.tract_geoid = a.tract_geoid)
ON CONFLICT (provider_id, technology, h3_res8_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- REMOVE the two tables the first node merge run left under old names,
-- carrier_node_device_tbl and carrier_node_building_tbl. Each is dropped
-- ONLY if it carries the comment carrier_node_inputs.sql wrote, which proves
-- it is that copy of the merge inputs and nothing else. Nothing reads them.
-- carrier_node_tbl, the ITDK hostname table, is never touched.
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $cleanup$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['carrier_node_device_tbl', 'carrier_node_building_tbl'] LOOP
        IF to_regclass(t) IS NULL THEN
            RAISE NOTICE '% is not there, nothing to do', t;
        ELSIF coalesce(obj_description(to_regclass(t), 'pg_class'), '') LIKE '%Built by carrier_node_inputs.sql.%' THEN
            EXECUTE format('DROP TABLE %I', t);
            RAISE NOTICE '% dropped: it was the leftover copy of the merge inputs', t;
        ELSE
            RAISE NOTICE '% KEPT: it does not carry the merge inputs comment, so it is something else', t;
        END IF;
    END LOOP;
END
$cleanup$;

-- ---------------------------------------------------------------------------
-- WHICH NODES ARE INFRASTRUCTURE, NOT CUSTOMER PROXIMATE, measured. READ
-- ONLY: temporary tables only.
--
-- boris 2026-12-03: "ZIP 02238 is a P.O.Box ZIP. The node in your list
-- contains it, other distant COs in the greater Boston area, and points in
-- other DMAs. It is a routing node, not customer-proximate. Can you identify
-- facilities in which all ZIP codes are distant or P.O.Boxes as
-- infrastructure rather than customer-proximate?"
--
-- THE EVIDENCE of a node, all already stored, nothing asked of ip-api:
--   ranges    the fixed ranges step 6 placed at it, ip_node_tbl, with the
--             ZIP ip-api gave each, ip_node_range_tbl.zip
--   devices   its device addresses, with the ZIP and point ip-api gave each,
--             node_ipapi_tbl
-- Each ZIP is one of:
--   P.O. box  a ZIP with no ZCTA. The Census builds ZCTAs from the blocks
--             where addresses are, so P.O. box and unique ZIPs have none.
--             VERIFIED on the 2020 file for 02238 and 02112, both Boston
--             area P.O. box ZIPs. A ZCTA list is tract_zcta_tbl.
--   distant   a device whose ip-api point is more than 50 km from the node.
--             Ranges cannot be distant: step 6 placed each within
--             building_max_km() of its ip-api point.
--   local     any other ZIP
-- The 50 km is for this report only, my choice, about the size of a DMA's
-- core; nothing is decided by it.
--
-- A node is reported by the share of its evidence that is P.O. box or
-- distant. boris's wording, ALL of it, is band f. Whether a lower share
-- should also count, and what then happens to the tracts and ranges such a
-- node holds, is for a ruling; this decides nothing.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/node_role_measure.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE bad text;
BEGIN
    SELECT string_agg(v.t || ' (' || v.b || ')', ', ') INTO bad
    FROM (VALUES ('headend_node_tbl', 'carrier_node_merge.py'), ('headend_node_member_tbl', 'carrier_node_merge.py'),
                 ('ip_node_tbl', 'step6_ip_node.sql'), ('ip_node_range_tbl', 'step6_ip_node.sql'),
                 ('tract_zcta_tbl', 'step7_tract_zcta.sql'), ('node_zcta_tbl', 'step7_node_zcta.sql'),
                 ('step5_node_site_tbl', 'step5_node_assign.py')) AS v(t, b)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by ' || v.b || '.%';
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'these are missing or were not built by the file named: %. Nothing was measured.', bad;
    END IF;
    SELECT string_agg(c, ', ') INTO bad
    FROM (VALUES ('node_ip'), ('status'), ('zip'), ('lat'), ('lon')) AS v(c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i WHERE i.table_schema = current_schema()
                      AND i.table_name = 'node_ipapi_tbl' AND i.column_name = v.c);
    IF bad IS NOT NULL THEN
        RAISE EXCEPTION 'node_ipapi_tbl is missing these columns: %. Nothing was measured.', bad;
    END IF;
    IF EXISTS (SELECT 1 FROM ip_node_tbl i WHERE NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = i.node_id))
       OR EXISTS (SELECT 1 FROM step5_node_site_tbl s WHERE s.node_id IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM headend_node_tbl n WHERE n.node_id = s.node_id)) THEN
        RAISE EXCEPTION 'ip_node_tbl or step5_node_site_tbl names nodes headend_node_tbl does not hold, so they are from an older merge. Rerun steps 4, 5, 7 and 6. Nothing was measured.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE nr_zcta_tmp AS SELECT DISTINCT zcta FROM tract_zcta_tbl;
ALTER TABLE nr_zcta_tmp ADD PRIMARY KEY (zcta);

CREATE TEMP TABLE nr_ev_tmp AS
SELECT i.node_id, 'range'::text AS kind,
       CASE WHEN coalesce(left(btrim(r.zip), 5), '') = '' THEN 'no ZIP'
            WHEN NOT EXISTS (SELECT 1 FROM nr_zcta_tmp z WHERE z.zcta = left(btrim(r.zip), 5)) THEN 'P.O. box'
            ELSE 'local' END AS class,
       left(btrim(r.zip), 5) AS zip
FROM (SELECT DISTINCT network, node_id FROM ip_node_tbl) i
JOIN ip_node_range_tbl r ON r.network = i.network
UNION ALL
SELECT m.node_id, 'device',
       CASE WHEN q.status IS DISTINCT FROM 'success' OR q.lat IS NULL THEN 'no ZIP'
            WHEN 6371 * sqrt(pow(radians(q.lat - n.lat), 2) +
                   pow(radians(((q.lon - n.lon + 540) - floor((q.lon - n.lon + 540) / 360) * 360) - 180)
                       * cos(radians((q.lat + n.lat) / 2)), 2)) > 50 THEN 'distant'
            WHEN coalesce(left(btrim(q.zip), 5), '') = '' THEN 'no ZIP'
            WHEN NOT EXISTS (SELECT 1 FROM nr_zcta_tmp z WHERE z.zcta = left(btrim(q.zip), 5)) THEN 'P.O. box'
            ELSE 'local' END,
       left(btrim(q.zip), 5)
FROM headend_node_member_tbl m
JOIN headend_node_tbl n ON n.node_id = m.node_id
JOIN node_ipapi_tbl q ON q.node_ip = CASE WHEN m.member_kind = 'device' THEN m.member_id::inet END
WHERE m.member_kind = 'device';

CREATE TEMP TABLE nr_node_tmp AS
SELECT n.node_id, n.provider_id, n.merge_group, n.basis, n.lat, n.lon,
       coalesce(nullif(concat_ws(', ', nullif(n.street_line, ''), nullif(n.locality, ''), nullif(n.state, '')), ''),
                'no street address') AS place,
       count(*) FILTER (WHERE e.kind = 'range' AND e.class <> 'no ZIP') AS ranges,
       count(*) FILTER (WHERE e.kind = 'range' AND e.class = 'P.O. box') AS ranges_po_box,
       count(*) FILTER (WHERE e.kind = 'device' AND e.class <> 'no ZIP') AS devices,
       count(*) FILTER (WHERE e.kind = 'device' AND e.class = 'P.O. box') AS devices_po_box,
       count(*) FILTER (WHERE e.kind = 'device' AND e.class = 'distant') AS devices_distant,
       count(*) FILTER (WHERE e.class IN ('P.O. box', 'distant')) AS po_or_distant,
       count(*) FILTER (WHERE e.class <> 'no ZIP') AS evidence,
       (SELECT count(*) FROM node_zcta_tbl z WHERE z.node_id = n.node_id) AS zctas_served,
       (SELECT count(*) FROM step5_node_site_tbl s WHERE s.node_id = n.node_id) AS pairs_served
FROM headend_node_tbl n
LEFT JOIN nr_ev_tmp e ON e.node_id = n.node_id
GROUP BY n.node_id;

CREATE TEMP TABLE nr_band_tmp AS
SELECT *, CASE WHEN evidence = 0 THEN 'a. no evidence'
               WHEN po_or_distant = 0 THEN 'b. none P.O. box or distant'
               WHEN po_or_distant < 0.5 * evidence THEN 'c. under half'
               WHEN po_or_distant < 0.9 * evidence THEN 'd. half to 90 pct'
               WHEN po_or_distant < evidence THEN 'e. 90 pct to all but one'
               ELSE 'f. all P.O. box or distant' END AS band
FROM nr_node_tmp;

\echo
\echo ===========================================================
\echo THE EVIDENCE, ranges placed at a node and its device addresses, by
\echo the class of the ZIP ip-api gave.
\echo ===========================================================
\echo
SELECT kind, class, count(*) AS items, count(DISTINCT node_id) AS nodes
FROM nr_ev_tmp GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The 15 commonest P.O. box ZIPs among the placed ranges.
\echo
SELECT zip, count(*) AS ranges, count(DISTINCT node_id) AS nodes
FROM nr_ev_tmp WHERE kind = 'range' AND class = 'P.O. box'
GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 15;

\echo
\echo ===========================================================
\echo NODES BY THE SHARE OF THEIR EVIDENCE THAT IS P.O. BOX OR DISTANT, with
\echo what they serve. Band f is all of it, the test boris named.
\echo ===========================================================
\echo
SELECT band, merge_group, count(*) AS nodes,
       count(*) FILTER (WHERE basis = 'building') AS building_nodes,
       sum(ranges) AS ranges, sum(pairs_served) AS tract_pairs, sum(zctas_served) AS node_zctas
FROM nr_band_tmp GROUP BY 1, 2 ORDER BY 1, 2;

\echo
\echo The Boston nodes tested by ip-api on 2026-12-02, to check the bands
\echo against what that test showed.
\echo
SELECT node_id, band, ranges, ranges_po_box, devices, devices_po_box, devices_distant,
       zctas_served, pairs_served, place
FROM nr_band_tmp WHERE node_id IN (9634, 9636, 9637) ORDER BY node_id;

\echo
\echo The 25 band f nodes serving the most tract pairs.
\echo
SELECT b.node_id, b.provider_id,
       (SELECT min(x) FROM headend_node_tbl h, unnest(h.brands) x WHERE h.node_id = b.node_id) AS a_brand,
       b.merge_group, b.basis, round(b.lat::numeric, 5) AS lat, round(b.lon::numeric, 5) AS lon,
       b.ranges, b.devices, b.devices_distant, b.zctas_served, b.pairs_served, b.place
FROM nr_band_tmp b WHERE b.band LIKE 'f.%'
ORDER BY b.pairs_served DESC, b.node_id LIMIT 25;

\echo
\echo NODE ROLE MEASURE DONE

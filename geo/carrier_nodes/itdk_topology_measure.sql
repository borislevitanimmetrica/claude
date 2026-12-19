-- ---------------------------------------------------------------------------
-- WHERE EACH DEVICE SITS IN ITS CARRIER'S NETWORK, from the ITDK router
-- links. boris ruling (b), 2026-12-01. READ ONLY: it creates temporary
-- tables and changes nothing else.
--
-- It sets the two kinds of device side by side:
--   last hop      the last carrier hop of a reached traceroute, the devices
--                 the default merge rule keeps (headend_node_device_tbl
--                 .last_hop)
--   not last hop  every other device
-- and measures, for each, what the ITDK topology says about its node:
--   links             IP links the node is on
--   neighbours        other nodes on those links; known_neighbours only
--                     those the file gives an address for, since a member
--                     with none can be an anonymous node standing for a
--                     router that did not answer
--   bdrmapIT          the heuristic the ITDK used for the node AS; lasthop
--                     means it came from the destinations traced through
--                     the node, which is ITDK's own sign of an edge router
--   other AS          a known neighbour whose AS is not the device's origin
--                     AS
--   beside a last hop a neighbour is the node of a last hop device of the
--                     same carrier, so the device is one link above the
--                     edge the traces saw
-- Nothing here decides a rule. Which of these, if any, should keep or drop
-- a device is for boris to rule on.
--
-- Usage:
--   psql -X -P pager=off -f /home/boris/geo/src/claude/geo/carrier_nodes/itdk_topology_measure.sql
-- ---------------------------------------------------------------------------

\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(v.t || '.' || v.c, ', ') INTO missing
    FROM (VALUES ('headend_node_device_tbl', 'node_ip'), ('headend_node_device_tbl', 'provider_id'),
                 ('headend_node_device_tbl', 'last_hop'),
                 ('headend_node_device_tbl', 'technology'),
                 ('node_asn_wide_tbl', 'node_ip'), ('node_asn_wide_tbl', 'origin_asn'),
                 ('itdk_iface_tbl', 'address'), ('itdk_iface_tbl', 'node_id'),
                 ('itdk_link_member_tbl', 'link_id'), ('itdk_link_member_tbl', 'node_id'),
                 ('itdk_link_member_tbl', 'address'),
                 ('itdk_node_as_tbl', 'node_id'), ('itdk_node_as_tbl', 'asn'),
                 ('itdk_node_as_tbl', 'heuristic')) AS v(t, c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = v.t AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'these columns are missing: %. Run carrier_node_merge.py for the devices, itdk_topology_load.py load for the topology. Nothing was measured.', missing;
    END IF;
    SELECT string_agg(t, ', ') INTO missing
    FROM (VALUES ('itdk_link_member_tbl'), ('itdk_node_as_tbl')) AS v(t)
    WHERE coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') NOT LIKE '%Built by itdk_topology_load.py.%'
       OR coalesce(obj_description(to_regclass(v.t), 'pg_class'), '') LIKE '%INCOMPLETE%';
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION '% did not come from a finished itdk_topology_load.py load. Run its load again. Nothing was measured.', missing;
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TEMP TABLE topo_dev_tmp AS
SELECT d.provider_id, d.node_ip, bool_or(d.last_hop) AS last_hop,
       min(w.origin_asn) AS origin_asn, min(i.node_id) AS node_id
FROM headend_node_device_tbl d
LEFT JOIN node_asn_wide_tbl w ON w.node_ip = d.node_ip
LEFT JOIN itdk_iface_tbl i ON i.address = d.node_ip
GROUP BY d.provider_id, d.node_ip;
ANALYZE topo_dev_tmp;

CREATE TEMP TABLE topo_nbr_tmp AS
SELECT DISTINCT a.node_id, b.node_id AS nbr, (b.address IS NOT NULL) AS known
FROM (SELECT DISTINCT node_id FROM topo_dev_tmp WHERE node_id IS NOT NULL) n
JOIN itdk_link_member_tbl a ON a.node_id = n.node_id
JOIN itdk_link_member_tbl b ON b.link_id = a.link_id AND b.node_id <> a.node_id;
CREATE INDEX ON topo_nbr_tmp (node_id);
ANALYZE topo_nbr_tmp;

-- One grouped pass per fact, joined by node: the first version computed
-- each in the select list, once per device, and searched topo_dev_tmp,
-- which has no index, for every device.
CREATE TEMP TABLE topo_links_tmp AS
SELECT node_id, count(DISTINCT link_id) AS links FROM itdk_link_member_tbl
WHERE node_id IN (SELECT node_id FROM topo_dev_tmp WHERE node_id IS NOT NULL) GROUP BY 1;
CREATE TEMP TABLE topo_nbrc_tmp AS
SELECT node_id, count(DISTINCT nbr) AS neighbours, count(DISTINCT nbr) FILTER (WHERE known) AS known_neighbours
FROM topo_nbr_tmp GROUP BY 1;
CREATE TEMP TABLE topo_lastnode_tmp AS
SELECT DISTINCT provider_id, node_id FROM topo_dev_tmp WHERE last_hop AND node_id IS NOT NULL;
CREATE TEMP TABLE topo_other_tmp AS
SELECT DISTINCT d.provider_id, d.node_ip
FROM topo_dev_tmp d JOIN topo_nbr_tmp x ON x.node_id = d.node_id AND x.known
JOIN itdk_node_as_tbl t ON t.node_id = x.nbr
WHERE t.asn IS DISTINCT FROM d.origin_asn;
CREATE TEMP TABLE topo_beside_tmp AS
SELECT DISTINCT d.provider_id, d.node_ip
FROM topo_dev_tmp d JOIN topo_nbr_tmp x ON x.node_id = d.node_id
JOIN topo_lastnode_tmp e ON e.node_id = x.nbr AND e.provider_id = d.provider_id;
CREATE TEMP TABLE topo_feat_tmp AS
SELECT d.provider_id, d.node_ip, d.last_hop, d.node_id, d.origin_asn,
       s.asn AS node_asn, s.heuristic,
       coalesce(l.links, 0) AS links,
       coalesce(c.neighbours, 0) AS neighbours,
       coalesce(c.known_neighbours, 0) AS known_neighbours,
       (o.node_ip IS NOT NULL) AS other_as,
       (b.node_ip IS NOT NULL) AS beside_last_hop
FROM topo_dev_tmp d
LEFT JOIN itdk_node_as_tbl s ON s.node_id = d.node_id
LEFT JOIN topo_links_tmp l ON l.node_id = d.node_id
LEFT JOIN topo_nbrc_tmp c ON c.node_id = d.node_id
LEFT JOIN topo_other_tmp o ON o.provider_id = d.provider_id AND o.node_ip = d.node_ip
LEFT JOIN topo_beside_tmp b ON b.provider_id = d.provider_id AND b.node_ip = d.node_ip;

\echo
\echo ===========================================================
\echo ITDK TOPOLOGY OF THE DEVICES, one row per carrier and device.
\echo ===========================================================
\echo
SELECT CASE WHEN last_hop THEN 'a. last hop' ELSE 'b. not last hop' END AS device,
       count(*) AS devices,
       count(node_id) AS with_itdk_node,
       count(*) FILTER (WHERE links > 0) AS on_links,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY links) FILTER (WHERE links > 0) AS median_links,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY neighbours) FILTER (WHERE links > 0) AS median_neighbours,
       percentile_disc(0.5) WITHIN GROUP (ORDER BY known_neighbours) FILTER (WHERE links > 0) AS median_known,
       round(100.0 * count(*) FILTER (WHERE heuristic = 'lasthop') / nullif(count(heuristic), 0), 1) AS pct_bdrmapit_lasthop,
       round(100.0 * count(*) FILTER (WHERE node_asn = origin_asn) / nullif(count(node_asn), 0), 1) AS pct_node_as_is_origin,
       round(100.0 * count(*) FILTER (WHERE other_as) / nullif(count(*) FILTER (WHERE links > 0), 0), 1) AS pct_other_as_neighbour,
       round(100.0 * count(*) FILTER (WHERE beside_last_hop) / nullif(count(*) FILTER (WHERE links > 0), 0), 1) AS pct_beside_last_hop
FROM topo_feat_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo The bdrmapIT heuristic of the device node, by kind of device.
\echo
SELECT coalesce(heuristic, '(no ITDK node or AS)') AS heuristic,
       count(*) FILTER (WHERE last_hop) AS last_hop,
       count(*) FILTER (WHERE NOT last_hop) AS not_last_hop
FROM topo_feat_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo Known neighbours, by kind of device.
\echo
SELECT CASE WHEN node_id IS NULL THEN 'a. no ITDK node'
            WHEN links = 0 THEN 'b. on no link'
            WHEN known_neighbours = 0 THEN 'c. 0'
            WHEN known_neighbours = 1 THEN 'd. 1'
            WHEN known_neighbours <= 3 THEN 'e. 2 to 3'
            WHEN known_neighbours <= 10 THEN 'f. 4 to 10'
            WHEN known_neighbours <= 100 THEN 'g. 11 to 100'
            ELSE 'h. over 100' END AS known_neighbours,
       count(*) FILTER (WHERE last_hop) AS last_hop,
       count(*) FILTER (WHERE NOT last_hop) AS not_last_hop
FROM topo_feat_tmp GROUP BY 1 ORDER BY 1;

\echo
\echo The devices that are not last hops: one link above a last hop of the
\echo same carrier, or not, against the bdrmapIT heuristic.
\echo
SELECT CASE WHEN node_id IS NULL OR links = 0 THEN 'c. no topology'
            WHEN beside_last_hop THEN 'a. beside a last hop'
            ELSE 'b. not beside one' END AS position,
       count(*) AS devices,
       count(*) FILTER (WHERE heuristic = 'lasthop') AS bdrmapit_lasthop
FROM topo_feat_tmp WHERE NOT last_hop GROUP BY 1 ORDER BY 1;

\echo
\echo The 15 carriers with the most devices, by kind.
\echo
SELECT f.provider_id,
       (SELECT min(b.brand_name) FROM headend_node_device_tbl b WHERE b.provider_id = f.provider_id) AS a_brand,
       count(*) FILTER (WHERE last_hop) AS last_hop,
       count(*) FILTER (WHERE NOT last_hop) AS not_last_hop,
       count(*) FILTER (WHERE NOT last_hop AND heuristic = 'lasthop') AS not_last_hop_bdrmapit_lasthop,
       count(*) FILTER (WHERE NOT last_hop AND beside_last_hop) AS not_last_hop_beside_one
FROM topo_feat_tmp f GROUP BY f.provider_id ORDER BY count(*) DESC, 1 LIMIT 15;

\echo
\echo ===========================================================
\echo d. THE DSL AND BROADBAND SPLIT, boris option d, 2026-12-04: check.
\echo The merge keeps a carrier DSL devices apart from its cable and fibre
\echo devices. A direct ITDK link between a DSL-only and a broadband-only
\echo device of one carrier is a sign the two networks meet there.
\echo ===========================================================
\echo
CREATE TEMP TABLE topo_grp_tmp AS
SELECT d.provider_id, d.node_ip,
       CASE WHEN bool_and(d.technology = 10) THEN 'dsl only'
            WHEN bool_or(d.technology = 10) THEN 'both'
            ELSE 'broadband only' END AS grp
FROM headend_node_device_tbl d GROUP BY 1, 2;
SELECT g.grp, count(*) AS devices, count(t.node_id) AS with_itdk_node
FROM topo_grp_tmp g LEFT JOIN topo_dev_tmp t ON t.provider_id = g.provider_id AND t.node_ip = g.node_ip
GROUP BY 1 ORDER BY 1;

\echo
\echo Directly linked device pairs of one carrier, by the groups of the two.
\echo
WITH dev AS (
    SELECT t.provider_id, t.node_ip, t.node_id, g.grp
    FROM topo_dev_tmp t JOIN topo_grp_tmp g ON g.provider_id = t.provider_id AND g.node_ip = t.node_ip
    WHERE t.node_id IS NOT NULL),
pairs AS (
    SELECT DISTINCT least(a.node_ip, b.node_ip) AS ip1, greatest(a.node_ip, b.node_ip) AS ip2, a.provider_id,
           CASE WHEN a.grp <= b.grp THEN a.grp || ' with ' || b.grp ELSE b.grp || ' with ' || a.grp END AS kind
    FROM dev a
    JOIN topo_nbr_tmp x ON x.node_id = a.node_id
    JOIN dev b ON b.node_id = x.nbr AND b.provider_id = a.provider_id AND b.node_ip <> a.node_ip)
SELECT kind, count(*) AS pairs, count(DISTINCT provider_id) AS carriers
FROM pairs GROUP BY 1 ORDER BY 1;

\echo
\echo ITDK TOPOLOGY MEASURE DONE

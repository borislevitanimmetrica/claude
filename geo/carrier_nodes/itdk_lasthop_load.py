"""Load the ITDK routers that traceroutes ENDED at, in carrier ASes, whatever
their address or name: the candidates for customer-facing routers. boris
2026-12-01: take the ITDK topology, treat the router next to customer
destinations as customer facing regardless of its IP address, and take its
location from nodes.geo.

WHY NOT ADJACENCY TO DESTINATIONS. Measured on the whole 2025-08 ifaces
file: 73,414,904 addresses were traceroute destinations only (flag D, not
T), and 64,960 of them, 0.09 per cent, are on any link. In 73.0.0.0/8 it is
2 of 2,156,849. The ITDK links do not join customers to the router before
them, so "adjacent to customer destinations" cannot be read from the links.

WHAT IS USED INSTEAD. nodes.as tags each node with the heuristic bdrmapIT used
to find its owner. 'lasthop' is used for routers where traceroutes ended, and
takes the AS from the destinations traced through them (the README, and the
bdrmapIT slides, Phase 1: Last Hop Routers). That is ITDK's own mark of the
last router before the destinations, and it does not depend on a name. It is
NOT proof the router is customer facing: a trace also ends at an
aggregation router when everything after it is silent. And many lasthop
nodes are not routers at all: on boris's data, the 18 Verizon lasthop nodes
nodes.geo puts in Cambridge, MA were all customer addresses by their PTR
(myvzw.com and pool-*.bstnma.east.verizon.net), and 17 had only the ifaces
flag D, a traceroute destination. So the T, D and link flags of the ifaces
file are kept: a node with a T address appeared mid-path, as a router does. Only routers that
answered are in it, since a node that never answered has no address for
MaxMind or Hoiho to locate.

KEPT, all derived from three files already on disk:
  itdk_lasthop_node_tbl   one row per lasthop node whose AS is in
                          asn_bdc_brand_map_tbl as a brand: AS and nodes.geo
                          location (NULL where nodes.geo has none)
  itdk_lasthop_iface_tbl  their interface addresses, from the mapping file
                          itdk_geo_load.py fetched (nodes or ifaces)
Both carry INCOMPLETE in their comment until a load finishes. A table of
either name this program did not build is never touched.

USAGE
  python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/itdk_lasthop_load.py load
Ends in one line beginning ITDK LASTHOP LOAD DONE or ... NOT DONE.
"""

import bz2
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import itdk_geo_load as geo
import itdk_topology_load as topo

OWN = "Built by itdk_lasthop_load.py."
INCOMPLETE = "INCOMPLETE: a load did not finish."
TABLES = ("itdk_lasthop_node_tbl", "itdk_lasthop_iface_tbl")


def not_done(reason, remedy=None):
    print("ITDK LASTHOP LOAD NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def node_num(s):
    if s and s[0] == "N" and s[1:].isdigit():
        return int(s[1:])
    return None


def stream(path, what, t0, every):
    total = os.path.getsize(path)
    n = 0
    with open(path, "rb") as raw, bz2.open(raw, "rt", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            n += 1
            if n % every == 0:
                topo.progress(raw, total, t0, what, "%d lines" % n)
            yield line


def main():
    args = sys.argv[1:]
    d = topo.DEFAULT_DIR
    if args[:1] != ["load"] or len(args) not in (1, 3) or (len(args) == 3 and args[1] != "--dir"):
        not_done("usage: itdk_lasthop_load.py load [--dir DIRECTORY]")
    if len(args) == 3:
        d = args[2]
    as_path = os.path.join(d, topo.AS_FILE)
    geo_path = os.path.join(d, geo.GEO_FILE)
    if not os.path.exists(as_path):
        not_done("missing " + as_path,
                 "python3 -u " + geo.script("itdk_topology_load.py") + " fetch")
    if not os.path.exists(geo_path):
        not_done("missing " + geo_path,
                 "python3 -u " + geo.script("itdk_geo_load.py") + " fetch --dir " + d)
    map_name = None
    for f in geo.MAPPING_FILES:
        if os.path.exists(os.path.join(d, f)):
            map_name = f
            break
    if map_name is None:
        not_done("no complete address-to-node file in " + d,
                 "python3 -u " + geo.script("itdk_geo_load.py") + " fetch --dir " + d)
    map_path = os.path.join(d, map_name)

    clash = geo.psql_q(
        "SELECT coalesce(string_agg(c.relname, ', '), '') FROM pg_class c "
        "JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = current_schema() "
        "WHERE c.relname IN ('itdk_lasthop_node_tbl', 'itdk_lasthop_iface_tbl') "
        "AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE " + geo.lit("%" + OWN + "%"))
    if clash:
        not_done("these tables exist and were not built by this program: " + clash
                 + ". NOTHING WAS DROPPED", "tell me what they are before anything replaces them")
    if geo.psql_q("SELECT to_regclass('asn_bdc_brand_map_tbl') IS NOT NULL") != "t":
        not_done("asn_bdc_brand_map_tbl does not exist, so there is no list of carrier ASes")
    asns = set()
    for line in geo.psql("-qtA", "-c", "SELECT DISTINCT asn FROM asn_bdc_brand_map_tbl "
                         "WHERE decision = 'brand' AND bdc_provider_id IS NOT NULL").splitlines():
        if line.strip().isdigit():
            asns.add(int(line.strip()))
    if not asns:
        not_done("asn_bdc_brand_map_tbl holds no approved carrier AS")
    if not geo.take_itdk_lock():
        not_done("another ITDK load holds the lock; nothing was changed",
                 "wait for it to finish, then run the same command again")
    print("%d carrier ASes from asn_bdc_brand_map_tbl; mapping file %s" % (len(asns), map_name),
          flush=True)

    marked = "'ITDK lasthop routers in carrier ASes. " + OWN + " " + INCOMPLETE + "'"
    geo.psql("-qc", """
DROP TABLE IF EXISTS itdk_lasthop_iface_tbl;
DROP TABLE IF EXISTS itdk_lasthop_node_tbl;
CREATE TABLE itdk_lasthop_node_tbl (
    node_id text PRIMARY KEY, asn bigint NOT NULL, continent text, country text,
    region text, city text, lat double precision, lon double precision, method text);
CREATE TABLE itdk_lasthop_iface_tbl (address inet NOT NULL, node_id text NOT NULL,
    transit boolean, destination boolean, on_link boolean);
COMMENT ON TABLE itdk_lasthop_node_tbl IS """ + marked + """;
COMMENT ON TABLE itdk_lasthop_iface_tbl IS """ + marked + ";")

    print("pass 1 of 3: node to AS, keeping lasthop nodes in carrier ASes", flush=True)
    t0 = time.monotonic()
    nodes = {}
    heur = {}
    for line in stream(as_path, "node to AS", t0, 20000000):
        r = topo.parse_as(line)
        if r is None:
            continue
        heur[r[2]] = heur.get(r[2], 0) + 1
        if r[2] == "lasthop" and r[1] in asns:
            nodes[r[0]] = [r[1], None]
    print("  heuristics in the file: " + ", ".join("%s %d" % kv for kv in sorted(heur.items())),
          flush=True)
    print("  %d lasthop nodes in carrier ASes, %.1f min" % (len(nodes), (time.monotonic() - t0) / 60),
          flush=True)
    if not nodes:
        not_done("no lasthop node is in a carrier AS. The tables are marked incomplete",
                 "check that the node to AS file is the 2025-08 ITDK")

    print("pass 2 of 3: nodes.geo, the location of those nodes", flush=True)
    t1 = time.monotonic()
    located = 0
    for line in stream(geo_path, "nodes.geo", t1, 20000000):
        r = geo.parse_geo(line)
        if r is None:
            continue
        k = node_num(r[0])
        if k in nodes:
            nodes[k][1] = r
            located += 1
    print("  %d of them located, %.1f min" % (located, (time.monotonic() - t1) / 60), flush=True)

    def node_rows():
        for k in sorted(nodes):
            asn, g = nodes[k]
            if g is None:
                yield "N%d\t%d\t\\N\t\\N\t\\N\t\\N\t\\N\t\\N\t\\N\n" % (k, asn)
            else:
                cells = [c.replace("\t", " ").replace("\\", "") for c in g[1:5]]
                yield "N%d\t%d\t%s\t%s\t%s\t%s\t%r\t%r\t%s\n" % (
                    k, asn, cells[0], cells[1], cells[2], cells[3], g[5], g[6], g[7])

    geo.psql_copy("\\copy itdk_lasthop_node_tbl (node_id, asn, continent, country, region, city, "
                  "lat, lon, method) FROM STDIN", node_rows())

    print("pass 3 of 3: %s, the interface addresses of those nodes" % map_name, flush=True)
    t2 = time.monotonic()
    inverted = (map_name == geo.NODES_FILE)
    kept = {"n": 0}

    def iface_rows():
        for line in stream(map_path, map_name, t2, 10000000):
            flags = "\\N\t\\N\t\\N"
            if inverted:
                pairs = geo.parse_nodes(line)
            else:
                pairs = [geo.parse_iface(line)]
                f = line.split()[1:]
                flags = "%s\t%s\t%s" % ("t" if "T" in f else "f", "t" if "D" in f else "f",
                                         "t" if any(x[:1] == "L" for x in f) else "f")
            for p in pairs:
                if p is None:
                    continue
                k = node_num(p[1])
                if k not in nodes:
                    continue
                first = p[0].split(".", 1)[0]
                if not first.isdigit() or int(first) >= 224:
                    continue
                kept["n"] += 1
                yield "%s\t%s\t%s\n" % (p[0], p[1], flags)

    geo.psql_copy("\\copy itdk_lasthop_iface_tbl (address, node_id, transit, destination, "
                  "on_link) FROM STDIN", iface_rows())
    print("  %d addresses, %.1f min" % (kept["n"], (time.monotonic() - t2) / 60), flush=True)

    geo.psql("-qc", """
CREATE INDEX itdk_lasthop_iface_node_ix ON itdk_lasthop_iface_tbl (node_id);
CREATE INDEX itdk_lasthop_iface_addr_ix ON itdk_lasthop_iface_tbl (address);
ANALYZE itdk_lasthop_node_tbl;
ANALYZE itdk_lasthop_iface_tbl;
COMMENT ON TABLE itdk_lasthop_node_tbl IS 'ITDK 2025-08 nodes that bdrmapIT tagged lasthop, a router where traceroutes ended, whose AS is an approved carrier AS in asn_bdc_brand_map_tbl, with the nodes.geo location. Candidates for customer-facing routers, not proof of it. """ + OWN + """';
COMMENT ON TABLE itdk_lasthop_iface_tbl IS 'The interface addresses of the nodes in itdk_lasthop_node_tbl, from the ITDK address-to-node file. transit, destination and on_link are the T, D and link fields of the ifaces file; NULL when the nodes file was used, which has none. """ + OWN + """';""")
    print("ITDK LASTHOP LOAD DONE: %d lasthop nodes in carrier ASes, %d located, %d addresses. Next: "
          "psql -X -P pager=off -f %s" % (len(nodes), located, kept["n"],
                                          geo.script("itdk_lasthop_measure.sql")))
    return 0


if __name__ == "__main__":
    try:
        main()
    except SystemExit as exc:
        if isinstance(exc.code, str):
            print(exc.code)
            not_done("a database step failed, see the line above. The tables are marked "
                     "incomplete", "fix what it names and rerun")
        raise
    except KeyboardInterrupt:
        print()
        not_done("cancelled; the tables are marked incomplete", "run the same command again")

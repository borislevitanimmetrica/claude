"""Load the ITDK router topology around our devices: the links file and the
node to AS file. boris ruling (b), 2026-12-01: load them and measure where
each device sits in its carrier's network, so customer proximate routers can
be told from aggregation and backbone routers.

WHAT THE FILES ARE, from the 2025-08 README, verified against the first
lines of each file:

  midar-iff-snmp-tnt.links.bz2     1,511,456,503 bytes, 205,115,279 links
      link L104:  N242484:211.79.48.158 N1847:211.79.48.157 N5849773
      An IP layer link and the nodes sharing it. More than two nodes share
      one when they sit on one layer 2 switch. A node given with an address
      is a KNOWN interface, seen in a traceroute; a node with none is an
      inferred interface, or an anonymous node standing for a router that
      did not answer. The file header counts 121,314,044 anonymous ones.
      Links carry no direction and no role.

  midar-iff-snmp-tnt.nodes.as.bz2    178,876,387 bytes
      node.AS N39 17645 refinement
      The AS bdrmapIT infers owns each node, and the heuristic it used:
      origins, lasthop, refinement, as-hints or unknown. lasthop means the
      AS came from the destinations traced through the node.

WHAT IS KEPT. Both files are streamed and filtered; nothing like 205 million
links reaches the database. Our nodes are the ITDK nodes of the addresses in
itdk_iface_tbl, which itdk_geo_load.py load built from carrier_node_tbl.

  itdk_link_member_tbl  every member of every link that has at least one of
                        our nodes on it: link_id, node_id, address (NULL when
                        the file gives none)
  itdk_node_as_tbl      the AS of our nodes and of every node sharing a link
                        with one

Both are derived in full from the downloaded files and are replaced on each
load. A table of either name that this program did not build is never
touched. Until a load finishes, both carry INCOMPLETE in their comment and
itdk_topology_measure.sql refuses them.

It shares itdk_geo_load.py's lock, because that program truncates
itdk_iface_tbl, which this one reads.

USAGE
  python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/itdk_topology_load.py fetch
  python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/itdk_topology_load.py load
  python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/itdk_topology_load.py selftest
Each ends in one line beginning ITDK TOPOLOGY ... DONE or ... NOT DONE.
"""

import argparse
import bz2
import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import itdk_geo_load as geo

LINKS_FILE = "midar-iff-snmp-tnt.links.bz2"
AS_FILE = "midar-iff-snmp-tnt.nodes.as.bz2"
DEFAULT_DIR = "/home/boris/geo/caida"
NODE_RE = re.compile(r"N(\d+)")
OWN = "Built by itdk_topology_load.py."
INCOMPLETE = "INCOMPLETE: a load did not finish."


def not_done(what, reason, remedy=None):
    print("ITDK TOPOLOGY %s NOT DONE: %s" % (what, reason))
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def parse_link(line):
    """(link_id, [(node_number, address or None), ...]) or None."""
    if not line.startswith("link "):
        return None
    head, sep, rest = line.partition(":")
    if not sep:
        return None
    link_id = head[5:].strip()
    if not (link_id.startswith("L") and link_id[1:].isdigit()):
        return None
    members = []
    for tok in rest.split():
        node, _, addr = tok.partition(":")
        if not (node.startswith("N") and node[1:].isdigit()):
            return None
        members.append((int(node[1:]), addr or None))
    return link_id, members


def parse_as(line):
    """(node_number, asn, heuristic) or None. Fields are tab separated in the
    file; any whitespace is accepted."""
    if not line.startswith("node.AS"):
        return None
    f = line.split()
    if len(f) != 4 or not (f[1].startswith("N") and f[1][1:].isdigit()):
        return None
    try:
        asn = int(f[2])
    except ValueError:
        return None
    return int(f[1][1:]), asn, f[3]


def progress(raw, total, t0, what, extra):
    done = raw.tell()
    el = time.monotonic() - t0
    eta = ""
    if done and total:
        eta = ", about %.0f min left" % ((total - done) * el / done / 60.0)
    print("    %s: %.1f per cent of the file, %s, %.1f min%s"
          % (what, 100.0 * done / total if total else 0, extra, el / 60.0, eta), flush=True)


def cmd_fetch(args):
    os.makedirs(args.dir, exist_ok=True)
    need = 0
    for f in (LINKS_FILE, AS_FILE):
        have = 0
        for cand in (os.path.join(args.dir, f), os.path.join(args.dir, f + ".part")):
            if os.path.exists(cand):
                have = max(have, os.path.getsize(cand))
        n = geo.content_length(geo.BASE + "/" + f)
        if n is None:
            not_done("FETCH", "the server did not report the size of " + f,
                     "check the network and run the same command again")
        need += max(n - have, 0)
    free = geo.free_bytes(args.dir)
    if free is not None:
        print("%.0f MB still to download, %.1f GB free on %s"
              % (need / 1048576.0, free / 1073741824.0, args.dir), flush=True)
        if free < need + (2 << 30):
            not_done("FETCH", "less than the download plus a 2 GB margin is free on " + args.dir
                     + ". Nothing was downloaded",
                     "free some space, or pass --dir with another filesystem")
    ok = True
    for f in (AS_FILE, LINKS_FILE):
        ok = geo.fetch_resumable(geo.BASE + "/" + f, os.path.join(args.dir, f)) and ok
    if not ok:
        not_done("FETCH", "a download is incomplete; the partial file is kept",
                 "run the same command again, it resumes")
    print("ITDK TOPOLOGY FETCH DONE: both files are complete in " + args.dir)
    return 0


def owned_check():
    clash = geo.psql_q(
        "SELECT coalesce(string_agg(c.relname, ', '), '') FROM pg_class c "
        "JOIN pg_namespace n ON n.oid = c.relnamespace AND n.nspname = current_schema() "
        "WHERE c.relname IN ('itdk_link_member_tbl', 'itdk_node_as_tbl') "
        "AND coalesce(obj_description(c.oid, 'pg_class'), '') NOT LIKE "
        + geo.lit("%" + OWN + "%"))
    if clash:
        not_done("LOAD", "these tables exist and were not built by this program: " + clash
                 + ". NOTHING WAS DROPPED", "tell me what they are before anything replaces them")


def cmd_load(args):
    paths = {}
    for f in (LINKS_FILE, AS_FILE):
        p = os.path.join(args.dir, f)
        if not os.path.exists(p):
            not_done("LOAD", "missing " + p,
                     "python3 -u " + geo.script("itdk_topology_load.py") + " fetch")
        paths[f] = p
    if geo.psql_q("SELECT to_regclass('itdk_iface_tbl') IS NOT NULL") != "t":
        not_done("LOAD", "itdk_iface_tbl does not exist, so our devices have no ITDK node",
                 "python3 -u " + geo.script("itdk_geo_load.py") + " load")
    owned_check()
    if not geo.take_itdk_lock():
        not_done("LOAD", "another ITDK load holds the lock; nothing was changed",
                 "wait for it to finish, then run the same command again")

    ours = set()
    for line in geo.psql("-qtA", "-c", "SELECT DISTINCT node_id FROM itdk_iface_tbl").splitlines():
        s = line.strip()
        if s.startswith("N") and s[1:].isdigit():
            ours.add(int(s[1:]))
    if not ours:
        not_done("LOAD", "itdk_iface_tbl holds no node ids",
                 "python3 -u " + geo.script("itdk_geo_load.py") + " load")
    print("%d ITDK nodes of our addresses, from itdk_iface_tbl" % len(ours), flush=True)

    comment_incomplete = "'ITDK links touching our nodes. " + OWN + " " + INCOMPLETE + "'"
    geo.psql("-qc", """
DROP TABLE IF EXISTS itdk_link_member_tbl;
DROP TABLE IF EXISTS itdk_node_as_tbl;
CREATE TABLE itdk_link_member_tbl (link_id text NOT NULL, node_id text NOT NULL, address inet);
CREATE TABLE itdk_node_as_tbl (node_id text PRIMARY KEY, asn bigint NOT NULL, heuristic text NOT NULL);
COMMENT ON TABLE itdk_link_member_tbl IS """ + comment_incomplete + """;
COMMENT ON TABLE itdk_node_as_tbl IS """ + comment_incomplete + ";")

    print("pass 1 of 2: the links, keeping every link one of our nodes is on", flush=True)
    t0 = time.monotonic()
    total = os.path.getsize(paths[LINKS_FILE])
    neighbours = set()
    stats = {"lines": 0, "links": 0, "rows": 0, "bad": 0}

    def link_rows():
        with open(paths[LINKS_FILE], "rb") as raw, \
                bz2.open(raw, "rt", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                stats["lines"] += 1
                if stats["lines"] % 10000000 == 0:
                    progress(raw, total, t0, "links", "%d of our links" % stats["links"])
                if not line.startswith("link "):
                    continue
                hit = False
                for m in NODE_RE.finditer(line, line.find(":") + 1):
                    if int(m.group(1)) in ours:
                        hit = True
                        break
                if not hit:
                    continue
                r = parse_link(line)
                if r is None:
                    stats["bad"] += 1
                    continue
                link_id, members = r
                stats["links"] += 1
                for node, addr in members:
                    neighbours.add(node)
                    stats["rows"] += 1
                    yield "%s\tN%d\t%s\n" % (link_id, node, addr if addr else "\\N")

    geo.psql_copy("\\copy itdk_link_member_tbl (link_id, node_id, address) FROM STDIN", link_rows())
    if stats["bad"]:
        not_done("LOAD", "%d link lines naming our nodes could not be parsed, so the file "
                 "is not in the format the README gives. The tables are marked incomplete"
                 % stats["bad"], "report this line")
    print("  %d lines read, %d links with our nodes, %d member rows, %d distinct nodes on "
          "them, %.1f min" % (stats["lines"], stats["links"], stats["rows"], len(neighbours),
                               (time.monotonic() - t0) / 60.0), flush=True)
    if not stats["links"]:
        not_done("LOAD", "none of our nodes is on any link in " + LINKS_FILE
                 + ". The tables are marked incomplete",
                 "check that itdk_iface_tbl comes from the same ITDK release, 2025-08")

    print("pass 2 of 2: the node to AS file, for those nodes", flush=True)
    t1 = time.monotonic()
    total = os.path.getsize(paths[AS_FILE])
    keep = neighbours | ours
    astats = {"lines": 0, "kept": 0}

    def as_rows():
        with open(paths[AS_FILE], "rb") as raw, \
                bz2.open(raw, "rt", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                astats["lines"] += 1
                if astats["lines"] % 20000000 == 0:
                    progress(raw, total, t1, "node to AS", "%d kept" % astats["kept"])
                r = parse_as(line)
                if r is None or r[0] not in keep:
                    continue
                astats["kept"] += 1
                yield "N%d\t%d\t%s\n" % r

    geo.psql_copy("\\copy itdk_node_as_tbl (node_id, asn, heuristic) FROM STDIN", as_rows())
    print("  %d lines read, %d nodes kept, %.1f min"
          % (astats["lines"], astats["kept"], (time.monotonic() - t1) / 60.0), flush=True)

    geo.psql("-qc", """
CREATE INDEX itdk_link_member_node_ix ON itdk_link_member_tbl (node_id);
CREATE INDEX itdk_link_member_link_ix ON itdk_link_member_tbl (link_id);
ANALYZE itdk_link_member_tbl;
ANALYZE itdk_node_as_tbl;
COMMENT ON TABLE itdk_link_member_tbl IS 'Every member of every ITDK 2025-08 link that has at least one node of our addresses on it, from midar-iff-snmp-tnt.links. address is NULL where the file gives none: an inferred interface or an anonymous node. """ + OWN + """';
COMMENT ON TABLE itdk_node_as_tbl IS 'The bdrmapIT AS and heuristic of our ITDK nodes and of every node sharing a link with one, from midar-iff-snmp-tnt.nodes.as. """ + OWN + """';""")
    print("ITDK TOPOLOGY LOAD DONE: %d member rows of %d links, %d nodes with an AS. Next: "
          "psql -X -P pager=off -f %s" % (stats["rows"], stats["links"], astats["kept"],
                                          geo.script("itdk_topology_measure.sql")))
    return 0


def cmd_selftest(args):
    bad = 0
    cases = [
        ("link L104:  N242484:211.79.48.158 N1847:211.79.48.157 N5849773",
         ("L104", [(242484, "211.79.48.158"), (1847, "211.79.48.157"), (5849773, None)])),
        ("link L2:  N91997322:1.0.0.2 N134735 N134736 N134737 N134738 \n",
         ("L2", [(91997322, "1.0.0.2"), (134735, None), (134736, None), (134737, None),
                 (134738, None)])),
        ("# found 205115279 links, containing 430665620 interfaces", None),
        ("link L5:  X12:1.2.3.4", None),
    ]
    for line, want in cases:
        got = parse_link(line)
        if got != want:
            bad += 1
            print("  FAIL links %r gave %r" % (line, got))
    as_cases = [
        ("node.AS\tN1\t27831\trefinement\n", (1, 27831, "refinement")),
        ("node.AS N39 17645 refinement", (39, 17645, "refinement")),
        ("node.AS\tN9\t47377\tlasthop", (9, 47377, "lasthop")),
        ("node.AS\tN9\tAS1\tlasthop", None),
        ("# comment", None),
    ]
    for line, want in as_cases:
        got = parse_as(line)
        if got != want:
            bad += 1
            print("  FAIL node.AS %r gave %r" % (line, got))
    if bad:
        not_done("SELFTEST", "%d parse cases failed" % bad, "report these lines")
    print("ITDK TOPOLOGY SELFTEST DONE: %d link and %d node to AS lines parsed as expected"
          % (len(cases), len(as_cases)))
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split(chr(10))[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name, fn in (("fetch", cmd_fetch), ("load", cmd_load), ("selftest", cmd_selftest)):
        p = sub.add_parser(name)
        p.add_argument("--dir", default=DEFAULT_DIR)
        p.set_defaults(func=fn)
    args = ap.parse_args()
    sys.exit(args.func(args) or 0)


if __name__ == "__main__":
    try:
        main()
    except SystemExit as exc:
        if isinstance(exc.code, str):
            print(exc.code)
            not_done("", "a database or download step failed, see the lines above. A load "
                     "leaves both tables marked incomplete", "fix what they name and rerun")
        raise
    except KeyboardInterrupt:
        print()
        not_done("", "cancelled. Downloads keep their partial file; a load leaves both "
                 "tables marked incomplete", "run the same command again")

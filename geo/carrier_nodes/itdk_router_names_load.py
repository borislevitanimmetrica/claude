"""The DNS names of the ITDK lasthop routers, and the CLLI codes in them.

boris 2026-12-08, ruling 1 (a): ITDK lasthop routers become hops only where
the router is placed at a site, by hoiho or by a CLLI code in its DNS name;
MaxMind positions are not used (2026-12-19: MaxMind puts every router of a
carrier in a city at one point, 11,016 of Comcast's in Houston).

WHAT ITDK HOLDS. nodes.geo places a router by hoiho only from the iata,
place and locode hints of CAIDA's ruleset, all city or metro granularity
(hoiho_apply.py, measured 2026-11-17). The ruleset's 4,508 CLLI hints carry
no coordinates, so nodes.geo never places a router by its CLLI code. The
CLLI code is in the router's DNS name, and the names are in the ITDK file
midar-iff-snmp-tnt.routers.bz2 (README of the 2025-08 release: every router
interface with its lowercased DNS name, routers separated by a blank line
and prefaced by "# node2id:" and "# node2as:"). That file is read here.

WHAT IS KEPT. Every interface address of itdk_lasthop_iface_tbl that the
routers file names, with the name decoded by hoiho_apply.decode against the
CAIDA ruleset: the hint type (clli, iata, place, locode), the code, and the
place and state when the ruleset gives them. node2id is checked against the
node of itdk_lasthop_iface_tbl (N plus the number); mismatches are counted.

WRITES itdk_lasthop_name_tbl only, marked INCOMPLETE until the load finishes.
A table of that name this program did not build is never touched.

USAGE
  python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/itdk_router_names_load.py fetch
  python3 -u /home/boris/geo/src/claude/geo/carrier_nodes/itdk_router_names_load.py load
Both take --dir DIRECTORY, default /home/boris/geo/caida. Ends in one line
beginning ITDK ROUTER NAMES DONE or ITDK ROUTER NAMES NOT DONE.
"""

import argparse
import bz2
import os
import sys
import time
import types

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import itdk_geo_load as geo
import hoiho_apply as hoiho

ROUTERS_FILE = "midar-iff-snmp-tnt.routers.bz2"
OWN = "Built by itdk_router_names_load.py."
INCOMPLETE = "INCOMPLETE: a load did not finish."
DEFAULT_DIR = "/home/boris/geo/caida"


def not_done(reason, remedy=None):
    print("ITDK ROUTER NAMES NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def me(cmd):
    return "python3 -u " + os.path.join(HERE, "itdk_router_names_load.py") + " " + cmd


def clean(s):
    return (s or "").replace("\\", "").replace("\t", " ").replace("\n", " ")


def cmd_fetch(a):
    os.makedirs(a.dir, exist_ok=True)
    path = os.path.join(a.dir, ROUTERS_FILE)
    if not geo.fetch_resumable(geo.BASE + "/" + ROUTERS_FILE, path):
        not_done("the download of " + ROUTERS_FILE + " did not finish; the part already fetched is kept",
                 me("fetch") + " again; it resumes")
    print("ITDK ROUTER NAMES DONE: fetched " + path + ". Next: " + me("load"))


def routers(path):
    """Yield (node2id, address, name or '') for every interface line."""
    nid = None
    with open(path, "rb") as raw, bz2.open(raw, "rt", encoding="utf-8", errors="replace") as fh:
        for line in fh:
            s = line.strip()
            if not s:
                nid = None
                continue
            if s.startswith("# node2id:"):
                nid = s.split(":", 1)[1].strip()
                continue
            if s.startswith("#"):
                continue
            f = s.split(None, 1)
            yield nid, f[0], (f[1].strip() if len(f) > 1 else "")


def cmd_load(a):
    path = os.path.join(a.dir, ROUTERS_FILE)
    if not os.path.exists(path):
        not_done("missing " + path, me("fetch"))
    rules = hoiho.ruleset_path(a.dir)
    if not os.path.exists(rules):
        not_done("missing " + rules, "python3 -u " + os.path.join(HERE, "hoiho_apply.py") + " fetch")
    if geo.psql_q("SELECT coalesce(obj_description(to_regclass('itdk_lasthop_iface_tbl'), 'pg_class'), '') "
                  "LIKE '%Built by itdk_lasthop_load.py.%' AND coalesce(obj_description("
                  "to_regclass('itdk_lasthop_iface_tbl'), 'pg_class'), '') NOT LIKE '%INCOMPLETE%'") != "t":
        not_done("itdk_lasthop_iface_tbl is missing, incomplete or not built by itdk_lasthop_load.py",
                 "python3 -u " + os.path.join(HERE, "itdk_lasthop_load.py") + " load")
    clash = geo.psql_q("SELECT to_regclass('itdk_lasthop_name_tbl') IS NOT NULL AND coalesce(obj_description("
                       "to_regclass('itdk_lasthop_name_tbl'), 'pg_class'), '') NOT LIKE " + geo.lit("%" + OWN + "%"))
    if clash == "t":
        not_done("itdk_lasthop_name_tbl exists and was not built by this program. NOTHING WAS DROPPED",
                 "tell me what it is before anything replaces it")
    recs = hoiho.read_ruleset(types.SimpleNamespace(dir=a.dir))
    compiled, rejected = hoiho.compile_rules(recs)
    hints = hoiho.hint_index(recs)
    wanted = {}
    for line in geo.psql("-qtA", "-F", "\t", "-c",
                         "SELECT host(address), node_id FROM itdk_lasthop_iface_tbl").splitlines():
        p = line.split("\t")
        if len(p) == 2:
            wanted[p[0]] = p[1]
    if not wanted:
        not_done("itdk_lasthop_iface_tbl holds no address")
    if not geo.take_itdk_lock():
        not_done("another ITDK load holds the lock; nothing was changed",
                 "wait for it to finish, then run the same command again")
    print("%d lasthop router addresses to look for; %d ruleset domains, %d regexes Python rejects"
          % (len(wanted), len(compiled), len(rejected)), flush=True)
    geo.psql("-qc", "DROP TABLE IF EXISTS itdk_lasthop_name_tbl; "
             "CREATE TABLE itdk_lasthop_name_tbl (address inet PRIMARY KEY, node_id text NOT NULL, "
             "hostname text NOT NULL, hint_type text, code text, place text, st text, status text NOT NULL); "
             "COMMENT ON TABLE itdk_lasthop_name_tbl IS " + geo.lit(OWN + " " + INCOMPLETE))
    n = {"lines": 0, "kept": 0, "mismatch": 0}
    t0 = time.monotonic()
    last = [t0]

    def rows():
        seen = set()
        for nid, addr, name in routers(path):
            n["lines"] += 1
            if time.monotonic() - last[0] >= 20:
                print("  %d lines read, %d kept, %.1f min" % (n["lines"], n["kept"], (time.monotonic() - t0) / 60),
                      flush=True)
                last[0] = time.monotonic()
            node = wanted.get(addr)
            if node is None or not name or addr in seen:
                continue
            seen.add(addr)
            if nid is None or "N" + nid != node:
                n["mismatch"] += 1
            d = hoiho.decode(name, compiled, hints)
            n["kept"] += 1
            yield "\t".join([addr, node, clean(name), clean(d.get("hint_type")) or "\\N",
                             clean(d.get("code")) or "\\N", clean(d.get("place")) or "\\N",
                             clean(d.get("st")) or "\\N", clean(d.get("status"))]) + "\n"

    geo.psql_copy("\\copy itdk_lasthop_name_tbl (address, node_id, hostname, hint_type, code, place, st, status) "
                  "FROM STDIN", rows())
    geo.psql("-qc", "CREATE INDEX itdk_lasthop_name_node_ix ON itdk_lasthop_name_tbl (node_id); "
             "ANALYZE itdk_lasthop_name_tbl; COMMENT ON TABLE itdk_lasthop_name_tbl IS "
             + geo.lit("The DNS names of the interfaces of itdk_lasthop_iface_tbl, from the ITDK 2025-08 "
                       "routers file, decoded by the CAIDA hoiho ruleset (hint_type, code, place, st). " + OWN))
    print(geo.psql("-P", "pager=off", "-c",
                   "SELECT coalesce(hint_type, '(none)') AS hint_type, status, count(*) AS addresses, "
                   "count(DISTINCT node_id) AS routers, count(DISTINCT code) AS codes "
                   "FROM itdk_lasthop_name_tbl GROUP BY 1, 2 ORDER BY 3 DESC, 1, 2"), end="")
    print("ITDK ROUTER NAMES DONE: %d lines read, %d named lasthop router addresses kept, %d whose node2id "
          "differs from itdk_lasthop_iface_tbl, %.1f min"
          % (n["lines"], n["kept"], n["mismatch"], (time.monotonic() - t0) / 60))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=("fetch", "load"))
    ap.add_argument("--dir", default=DEFAULT_DIR)
    a = ap.parse_args()
    if a.cmd == "fetch":
        cmd_fetch(a)
    else:
        cmd_load(a)


if __name__ == "__main__":
    try:
        main()
    except SystemExit as exc:
        if isinstance(exc.code, str):
            print(exc.code)
            not_done("a step failed, see the line above; the table is marked incomplete",
                     "fix what it names and rerun")
        raise
    except KeyboardInterrupt:
        print()
        not_done("cancelled; the table is marked incomplete", "run the same command again")

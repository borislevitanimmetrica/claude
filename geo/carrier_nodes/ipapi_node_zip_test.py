"""Ask ip-api.com about addresses housed at given headend or CO nodes, and
compare the ZIP codes it gives with the ZIP codes each node serves.

boris 2026-12-02: "For the three Cambridge nodes, please run ip-api.com on
several IP addresses housed there and examine the ZIP codes to which they
resolve."

THE ADDRESSES of each node, in two groups, reported apart:
  router     the node's devices, then the other interfaces ITDK puts on the
             same routers (itdk_link_member_tbl), when loaded; up to
             --per-node of them
  customer   addresses inside the fixed ranges step 6 placed at the node
             (ip_node_tbl): --ranges-per-node ranges, a fixed sample in
             network-hash order, and --per-range addresses in each, spread
             evenly through the range and never its first or last address
Nothing is written to the database. ip-api is asked in batches of 100, which
the free service allows 15 times a minute.

THE REPORT, per address: the ZIP ip-api gives now, and, for a customer
address, the ZIP stored for its range by the probe; whether the ZIP is in
the node's own ZCTA set (node_zcta_tbl, step 7), in the set of another node
tested, or in neither; and the distance from the node. Per node and group:
how many land in each, and the commonest ZIP codes. A ZCTA approximates a
ZIP, so this compares the two; it does not prove either.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/ipapi_node_zip_test.py --nodes 9634,9636,9637
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/ipapi_node_zip_test.py --nodes 9634,9636,9637 --ranges-per-node 15 --per-range 3 --per-node 10
Ends in one line beginning NODE ZIP TEST DONE or NODE ZIP TEST NOT DONE.
"""

import argparse
import ipaddress
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import ipapi_router_test as rt


def not_done(reason, remedy=None):
    print("NODE ZIP TEST NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


rt.not_done = not_done


def spread(network, m):
    """m addresses spread evenly through a range, never its first or last
    address unless the range holds two or fewer."""
    try:
        net = ipaddress.ip_network(network, strict=False)
    except ValueError:
        return []
    n = net.num_addresses
    if n <= 2:
        return [str(a) for a in net][:m]
    out = []
    for k in range(1, m + 1):
        off = min(max(n * k // (m + 1), 1), n - 2)
        a = str(net.network_address + off)
        if a not in out:
            out.append(a)
    return out


def main():
    ap = argparse.ArgumentParser(description="ip-api.com ZIP codes of addresses housed at nodes")
    ap.add_argument("--nodes", required=True, help="node ids of headend_node_tbl, comma separated")
    ap.add_argument("--ranges-per-node", type=int, default=15)
    ap.add_argument("--per-range", type=int, default=3)
    ap.add_argument("--per-node", type=int, default=10)
    a = ap.parse_args()
    try:
        ids = sorted({int(x) for x in a.nodes.split(",") if x.strip()})
    except ValueError:
        not_done("--nodes must be node ids separated by commas, such as 9634,9636,9637")
    if not ids or len(ids) > 20:
        not_done("give between 1 and 20 node ids")
    for v, lo, hi, name in ((a.ranges_per_node, 0, 100, "--ranges-per-node"),
                            (a.per_range, 1, 20, "--per-range"), (a.per_node, 0, 100, "--per-node")):
        if not lo <= v <= hi:
            not_done("%s must be between %d and %d" % (name, lo, hi))
    for rel, own in (("headend_node_tbl", "carrier_node_merge.py"),
                     ("headend_node_member_tbl", "carrier_node_merge.py"),
                     ("node_zcta_tbl", "step7_node_zcta.sql"),
                     ("ip_node_tbl", "step6_ip_node.sql"),
                     ("ip_node_range_tbl", "step6_ip_node.sql")):
        if not rt.exists(rel, own):
            not_done(rel + " is missing or was not built by " + own,
                     "run the merge and steps 4, 5, 7 and 6 first")
    idl = ",".join(str(i) for i in ids)
    dev_ip = "CASE WHEN m.member_kind = 'device' THEN m.member_id::inet END"

    nodes = {}
    for r in rt.psql_rows(
            "SELECT n.node_id, n.provider_id, n.merge_group, n.basis, n.lat, n.lon, n.devices, "
            "coalesce(nullif(concat_ws(', ', nullif(n.street_line, ''), nullif(n.locality, ''), "
            "nullif(n.state, '')), ''), 'no street address') FROM headend_node_tbl n "
            "WHERE n.node_id IN (%s) ORDER BY n.node_id" % idl, "reading the nodes"):
        nodes[int(r[0])] = {"label": "provider %s, %s %s, %s devices, %s" % (r[1], r[2], r[3], r[6], r[7]),
                            "lat": float(r[4]), "lon": float(r[5]), "zips": set(),
                            "router": [], "customer": []}
    missing = [i for i in ids if i not in nodes]
    if missing:
        not_done("these node ids are not in headend_node_tbl: %s. Node ids change when the merge "
                 "is rerun" % ", ".join(str(i) for i in missing), "check the ids against the merge just run")
    for r in rt.psql_rows("SELECT node_id, zcta FROM node_zcta_tbl WHERE node_id IN (%s)" % idl,
                          "reading the ZCTA sets"):
        nodes[int(r[0])]["zips"].add(r[1])

    if a.per_node:
        sib = ""
        if rt.exists("itdk_iface_tbl") and rt.exists("itdk_link_member_tbl"):
            sib = (" UNION SELECT m.node_id, host(l.address), 2 FROM headend_node_member_tbl m "
                   "JOIN itdk_iface_tbl i ON i.address = %s "
                   "JOIN itdk_link_member_tbl l ON l.node_id = i.node_id AND l.address IS NOT NULL "
                   "WHERE m.node_id IN (%s)" % (dev_ip, idl))
        for r in rt.psql_rows("SELECT m.node_id, host(%s), 1 FROM headend_node_member_tbl m "
                              "WHERE m.node_id IN (%s) AND m.member_kind = 'device'%s ORDER BY 1, 3, 2"
                              % (dev_ip, idl, sib), "reading the router addresses"):
            s = nodes[int(r[0])]["router"]
            if r[1] not in [x[0] for x in s] and len(s) < a.per_node:
                s.append((r[1], None, None))
    if a.ranges_per_node:
        for r in rt.psql_rows(
                "SELECT node_id, network, zip FROM (SELECT i.node_id, i.network::text AS network, "
                "coalesce(x.zip, '') AS zip, row_number() OVER (PARTITION BY i.node_id "
                "ORDER BY md5(i.network::text)) AS k FROM ip_node_tbl i "
                "JOIN ip_node_range_tbl x ON x.network = i.network WHERE i.node_id IN (%s)) t "
                "WHERE k <= %d ORDER BY 1, 2" % (idl, a.ranges_per_node), "reading the placed ranges"):
            for addr in spread(r[1], a.per_range):
                nodes[int(r[0])]["customer"].append((addr, r[1], r[2]))

    addrs = sorted({x[0] for n in nodes.values() for g in ("router", "customer") for x in n[g]})
    print("%d nodes, %d addresses to ask ip-api.com about" % (len(nodes), len(addrs)), flush=True)
    for i in ids:
        n = nodes[i]
        print("  node %-6d %.5f %.5f  %s" % (i, n["lat"], n["lon"], n["label"]))
        print("             serves %d ZCTAs: %s" % (len(n["zips"]), " ".join(sorted(n["zips"])) or "none"))
        print("             %d router addresses, %d customer addresses in %d ranges"
              % (len(n["router"]), len(n["customer"]), len({x[1] for x in n["customer"]})))
    if not addrs:
        not_done("none of these nodes has a device or a placed range to test")
    geo = rt.ipapi(addrs)

    def where(i, z):
        if not z:
            return "no ZIP"
        if z in nodes[i]["zips"]:
            return "own set"
        others = [str(j) for j in ids if j != i and z in nodes[j]["zips"]]
        if others:
            return "node " + "/".join(others)
        return "neither"

    for i in ids:
        n = nodes[i]
        for grp in ("router", "customer"):
            rows = n[grp]
            print()
            print("NODE %d, %s ADDRESSES" % (i, grp.upper()))
            if not rows:
                print("  none")
                continue
            print("  %-40s %-19s %-7s %-7s %-24s %8s  %-12s %s" % (
                "address", "range", "stored", "ip-api", "ip-api city", "km", "ZIP is in", "ip-api as"))
            tally, zips, agree, located = {}, {}, 0, 0
            for addr, net, stored in rows:
                g = geo.get(addr) or {}
                if g.get("status") != "success":
                    print("  %-40s %-19s %-7s ip-api: %s" % (addr, net or "", stored or "",
                                                              g.get("message") or g.get("status")))
                    continue
                located += 1
                z = (g.get("zip") or "")[:5]
                w = where(i, z)
                tally[w] = tally.get(w, 0) + 1
                if z:
                    zips[z] = zips.get(z, 0) + 1
                if net and stored and z == stored[:5]:
                    agree += 1
                d = rt.km(n["lat"], n["lon"], g["lat"], g["lon"]) if g.get("lat") is not None else float("nan")
                print("  %-40s %-19s %-7s %-7s %-24s %8.1f  %-12s %s" % (
                    addr, net or "", (stored or "")[:7], z, ("%s, %s" % (g.get("city"), g.get("region")))[:24],
                    d, w, (g.get("as") or "")[:34]))
            top = sorted(zips.items(), key=lambda kv: (-kv[1], kv[0]))[:8]
            print("  %d located: own set %d, another tested node %d, neither %d, no ZIP %d; %d distinct ZIPs; "
                  "commonest %s" % (located, tally.get("own set", 0),
                                    sum(v for k, v in tally.items() if k.startswith("node ")),
                                    tally.get("neither", 0), tally.get("no ZIP", 0), len(zips),
                                    ", ".join("%s x%d" % kv for kv in top) or "none"))
            if grp == "customer":
                print("  the ZIP ip-api gives now equals the ZIP stored for the range on %d of %d" % (agree, located))
    print()
    print("NODE ZIP TEST DONE: %d nodes, %d addresses" % (len(nodes), len(addrs)))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled; nothing was written anywhere")

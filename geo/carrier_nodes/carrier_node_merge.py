"""Merge carrier devices and exchange buildings into headend and central
office nodes. boris's rulings, recorded in .kiro/steering/geo-pipeline.md:

  - Devices, the IP addresses of customer proximate equipment, are
    congregated to the carrier's headend, central office or cabinet by the
    ADDRESS of that building. ITDK device locations and OSM exchange
    buildings are merged, not kept as separate sources.
  - Merge devices, never city averages.
  - Within one carrier, cable (40), hybrid and fibre (50) merge with each
    other. DSL (10) merges only with DSL. So each carrier has two merge
    groups, broadband and dsl, and nothing merges across groups or carriers.
  - The minimum separation, step5_config_tbl.min_separation_km, applies to
    the merge: afterwards no two nodes of one group at different locations
    are within it. This program CHECKS that, and stops if it does not hold.
  - The maximum distance from a building is building_max_km(), 2 km.
  - A device placed only at a city centroid joins a node only where its
    carrier, in that group, has a single building in that city. Where the
    carrier has NO building in that city, the device forms a node at the
    city centroid (boris ruling 2, b, 2026-12-01).
  - A carrier has several headends and COs in any medium or large city, and
    they must not be conflated (boris 2026-11-30). So two buildings end up in
    one node only when EVERY pair of buildings in it is within the minimum
    separation. Joining is never by city, and never chains: buildings 0.6 km
    and 0.7 km apart in a line do not become one node whose ends are 1.3 km
    apart. Where that rule refuses a join, the two nodes stay apart although
    they are closer than the minimum separation; each such pair is recorded
    in headend_node_close_pair_tbl and shown in the report for a ruling.

THE DEVICE RULE:
  --devices edge       the default, boris ruling a, 2026-12-04: every device
                       except those carrier_node_inputs.sql places "above
                       the edge" in the ITDK topology, two or more links
                       above an ITDK lasthop router of the carrier. They are
                       left out with the reason "two or more links above the
                       ITDK lasthop routers". A device with no topology is
                       kept. Without the topology loaded this equals all.
  --devices all        every device, to undo ruling a.
  --devices last-hop   only devices that were the last NAMED carrier hop of
                       a reached traceroute, headend_node_device_tbl
                       .last_hop; the others are left out with the reason
                       "not the last carrier hop of any traceroute". boris
                       ruled this in on 2026-12-01 and out the same day:
                       the customer-facing router often has no PTR name, so
                       the last named hop is often an aggregation router.
                       On his data it placed half as many ranges. Kept only
                       so the comparison can be repeated.
  The rule in force is written into the headend_node_tbl comment and the
  last line. Buildings are not affected: an OSM exchange is a CO.

THE STEPS, in each merge group:
  1. Buildings. Each building is a node. Nodes closer than the minimum
     separation are joined, closest pair first. A joined node sits at its
     primary building: the one with the best address source (OSM tags, then
     Nominatim, then a verified LLM answer, then none), then the lower OSM id.
  2. Devices with a measured location, grades operator_named, site_subcity
     and site_subcity_unmeasured. Each joins the nearest building node within
     building_max_km().
  3. The devices left. Devices at one point start as one node. Then all nodes
     of the group, buildings and devices, are joined closest pair first while
     any pair is closer than the minimum separation. A node holding a
     building sits at its primary building; a node of devices only sits at
     the device weighted mean of its devices, recomputed after every join,
     which stops a line of devices from chaining into one long node.
  4. Devices at a city centroid, grades city_fallback and city_unchecked.
     Each joins the building node of its group whose building is in that
     city, when there is exactly one AND it lies within building_max_km()
     of the device; else it is left out with the reason. A building is in
     the city when its address locality equals the device city, ignoring
     case and a leading City of, Town of, Village of, Township of or Borough
     of, AND its state equals the device state (boris 2026-12-08: a step d
     site in Springfield IL had taken the Springfield MA devices). Both
     states are read as USPS codes through census_state_codes.txt, the
     Census Bureau list (www2.census.gov/geo/docs/reference/state.txt), so
     Massachusetts and MA agree. The building state is its address state,
     else the state Nominatim gave for its point (match_state). A building
     with a city and no known state matches no device, and a centroid
     device with no known state is left out with the reason; both are
     counted. That strictness is my choice. A building with a city and no
     state takes its state from the Census geocoder by its point (boris
     2026-12-20), cached in /home/boris/geo/building_state.csv. The first version allowed 50 km, my choice, which broke the 2 km
     limit and on boris's data sent New York centroid devices to a Queens
     building 12 km away, conflating COs in large cities.
     Where the carrier, in that group, has NO building node in that city,
     the device goes to a city centroid node instead (boris ruling 2, b).
     Points are taken in order. A point within the minimum separation of a
     node of the group already made, of any basis, joins the nearest such
     node and does not move it; otherwise it starts a city centroid node at
     the point. So no two nodes of a group end closer than the minimum
     separation, and a measured location is never pulled toward a centroid.
     A centroid device whose city is unknown, a city with two or more
     buildings, or a sole building over building_max_km() away is still
     left out with the reason: ruling 2 covers only a city with none.
  5. Devices of any other grade carry no building information and are left
     out with the reason.

WHAT IT WRITES, replaced in one transaction, all derived:
  headend_node_tbl           one row per merged node
  headend_node_member_tbl    one row per building or device in a node
  headend_node_excluded_tbl  one row per device left out, with the reason
It does NOT change provider_tech_site_osm_tbl, step 4 or anything after it.
The checks in carrier_node_merge_check.sql run INSIDE the same transaction,
so if any fails nothing is replaced. Then it runs carrier_node_merge_report.sql.

Ends in one line beginning NODE MERGE DONE or NODE MERGE NOT DONE.

Usage:
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/carrier_node_merge.py
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/carrier_node_merge.py --devices all
    python3 /home/boris/geo/src/claude/geo/carrier_nodes/carrier_node_merge.py --devices edge
"""

import csv
import heapq
import io
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import json
import urllib.error
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
INPUTS = os.path.join(HERE, "carrier_node_inputs.sql")
REPORT = os.path.join(HERE, "carrier_node_merge_report.sql")
CHECK = os.path.join(HERE, "carrier_node_merge_check.sql")
PSQL = ["psql", "-X", "-q", "-v", "ON_ERROR_STOP=1"]
NL = chr(10)
PRECISE = {"operator_named", "site_subcity", "site_subcity_unmeasured"}
CENTROID = {"city_fallback", "city_unchecked"}
ADDR_RANK = {"a. osm tags": 0, "b. nominatim": 1, "c. llm, verified": 2}
PREFIX = re.compile(r"^(city|town|village|township|borough) of\s+")
CITY_IN_LINE = re.compile(r",\s*([^,]+?)\s*,\s*([A-Za-z]{2})\b[^,]*$")


def read_states():
    """{upper-case USPS code or lower-case name: USPS code} from the Census list."""
    path = os.path.join(HERE, "census_state_codes.txt")
    out = {}
    with open(path, encoding="utf-8") as fh:
        rd = csv.reader(fh, delimiter="|")
        if next(rd, None) != ["STATE", "STUSAB", "STATE_NAME", "STATENS"]:
            raise SystemExit("NODE MERGE NOT DONE: " + path + " does not start with the Census header")
        for r in rd:
            if len(r) == 4:
                out[r[1].upper()] = r[1].upper()
                out[" ".join(r[2].lower().split())] = r[1].upper()
    return out


STATES = read_states()
GEOCODER = os.environ.get("CENSUS_GEOCODER_URL", "https://geocoding.geo.census.gov")
STATE_CACHE = os.environ.get("BUILDING_STATE_CSV", "/home/boris/geo/building_state.csv")


def census_state(lat, lon):
    """The USPS code of the state the point is in, by the Census geocoder's
    point-in-polygon test; '' for a point in no state, None when the
    geocoder could not be asked (not cached, asked again next run)."""
    q = urllib.parse.urlencode({"x": "%.6f" % lon, "y": "%.6f" % lat, "benchmark": "Public_AR_Current",
                                "vintage": "Current_Current", "layers": "States", "format": "json"})
    for attempt in range(2):
        try:
            with urllib.request.urlopen(GEOCODER.rstrip("/") + "/geocoder/geographies/coordinates?" + q,
                                        timeout=30) as r:
                geo = json.loads(r.read().decode())["result"]["geographies"]
            sts = sorted({g.get("STUSAB", "") for g in geo.get("States", []) if g.get("STUSAB")})
            return sts[0] if sts else ""
        except (urllib.error.URLError, OSError, ValueError, KeyError, TypeError):
            if attempt == 0:
                time.sleep(1)
    return None


def fill_building_states(buildings, counts):
    """boris 2026-12-20: a building whose city is known and state is not
    (247 on his run of 2026-12-19) takes its state from the Census
    geocoder, by its point, so it can take centroid devices. Answers are
    kept in STATE_CACHE; a failed lookup leaves the state unknown and is
    counted."""
    need = [b for b in buildings if building_city(b)[0] and not building_city(b)[1]]
    if not need:
        return
    cache = {}
    if os.path.exists(STATE_CACHE):
        with open(STATE_CACHE, newline="") as fh:
            for r in csv.reader(fh):
                if len(r) >= 3 and r[0] != "lat":
                    cache[(r[0], r[1])] = r[2]
    new = not os.path.exists(STATE_CACHE)
    os.makedirs(os.path.dirname(os.path.abspath(STATE_CACHE)), exist_ok=True)
    with open(STATE_CACHE, "a", newline="") as fh:
        w = csv.writer(fh, lineterminator=NL)
        if new:
            w.writerow(["lat", "lon", "state", "fetched_at"])
        for b in need:
            key = ("%.5f" % b["lat"], "%.5f" % b["lon"])
            if key not in cache:
                st = census_state(b["lat"], b["lon"])
                if st is None:
                    counts["building state lookups that failed, asked again next run"] += 1
                    continue
                cache[key] = st
                w.writerow([key[0], key[1], st, time.strftime("%Y-%m-%dT%H:%M:%S%z")])
                fh.flush()
            if cache[key]:
                b["match_state"] = cache[key]
                counts["building states found by the Census geocoder"] += 1


def norm_state(s):
    """The USPS code of a state code or name, '' when it is neither."""
    t = " ".join((s or "").split())
    return STATES.get(t.upper()) or STATES.get(t.lower()) or ""

DDL = """
DROP TABLE IF EXISTS headend_node_tbl, headend_node_member_tbl, headend_node_excluded_tbl,
                     headend_node_close_pair_tbl;
CREATE TABLE headend_node_tbl (
    node_id      integer PRIMARY KEY,
    provider_id  integer  NOT NULL,
    merge_group  text     NOT NULL,
    lat          double precision NOT NULL,
    lon          double precision NOT NULL,
    basis        text     NOT NULL,
    osm_id       text,
    addr_source  text,
    street_line  text,
    locality     text,
    state        text,
    postcode     text,
    buildings    integer  NOT NULL,
    devices      integer  NOT NULL,
    technologies smallint[] NOT NULL,
    brands       text[]   NOT NULL,
    spread_km    double precision NOT NULL,
    CHECK (merge_group IN ('broadband', 'dsl')),
    CHECK (basis IN ('building', 'devices', 'city centroid')),
    CHECK ((basis = 'building') = (osm_id IS NOT NULL)),
    CHECK (buildings + devices > 0));
CREATE TABLE headend_node_member_tbl (
    node_id      integer  NOT NULL,
    provider_id  integer  NOT NULL,
    merge_group  text     NOT NULL,
    member_kind  text     NOT NULL,
    member_id    text     NOT NULL,
    lat          double precision NOT NULL,
    lon          double precision NOT NULL,
    km_to_node   double precision NOT NULL,
    how          text     NOT NULL,
    grade        text,
    technologies smallint[] NOT NULL,
    PRIMARY KEY (provider_id, merge_group, member_kind, member_id),
    CHECK (member_kind IN ('building', 'device')));
CREATE TABLE headend_node_excluded_tbl (
    provider_id  integer  NOT NULL,
    merge_group  text     NOT NULL,
    node_ip      text     NOT NULL,
    lat          double precision NOT NULL,
    lon          double precision NOT NULL,
    city         text,
    grade        text,
    reason       text     NOT NULL,
    technologies smallint[] NOT NULL,
    PRIMARY KEY (provider_id, merge_group, node_ip));
CREATE TABLE headend_node_close_pair_tbl (
    provider_id      integer NOT NULL,
    merge_group      text    NOT NULL,
    node_a           integer NOT NULL,
    node_b           integer NOT NULL,
    km               double precision NOT NULL,
    building_span_km double precision NOT NULL,
    PRIMARY KEY (node_a, node_b),
    CHECK (node_a < node_b));
"""

COMMENTS = """
COMMENT ON TABLE headend_node_tbl IS 'Headend and central office nodes: carrier devices and OSM exchange buildings merged, per carrier and merge group, broadband (40, 50) or dsl (10). No two nodes of one group are within the minimum separation. Device rule: DEVICE_RULE. Built by carrier_node_merge.py.';
COMMENT ON TABLE headend_node_member_tbl IS 'The buildings and devices in each node of headend_node_tbl, with how each joined. Built by carrier_node_merge.py.';
COMMENT ON TABLE headend_node_excluded_tbl IS 'Devices left out of the merge, with the reason. Built by carrier_node_merge.py.';
COMMENT ON TABLE headend_node_close_pair_tbl IS 'Pairs of nodes closer than the minimum separation, kept apart because joining them would put buildings more than the minimum separation apart in one node. building_span_km is that largest distance. For a ruling. Built by carrier_node_merge.py.';
"""


def not_done(reason, remedy=None):
    print("NODE MERGE NOT DONE: " + reason)
    if remedy:
        print("  remedy: " + remedy)
    sys.exit(1)


def psql(args, what, notices=False, remedy="fix what they name and rerun; nothing was replaced"):
    try:
        p = subprocess.run(PSQL + args, capture_output=True, text=True)
    except FileNotFoundError:
        not_done("psql was not found on the PATH",
                 "run this from the same shell where psql works")
    if p.returncode != 0:
        tail = [ln for ln in (p.stderr or "").splitlines() if ln.strip()][-6:]
        print("  psql said:")
        for ln in tail:
            print("    " + ln)
        not_done(what + " failed, see the lines above", remedy)
    if notices:
        for ln in (p.stderr or "").splitlines():
            if "NOTICE:" in ln and "does not exist, skipping" not in ln:
                print(ln[ln.index("NOTICE:"):], flush=True)
    return p.stdout


def psql_stream(args, what):
    """psql with its NOTICE lines printed as they arrive, so a long input
    build shows progress. boris 2026-12-04: the merge ran over 15 minutes
    with no output. Returns the rest of the output."""
    try:
        p = subprocess.Popen(PSQL + args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, bufsize=1)
    except FileNotFoundError:
        not_done("psql was not found on the PATH", "run this from the same shell where psql works")
    t0 = time.time()
    rest, errors = [], []
    for ln in p.stdout:
        if "NOTICE:" in ln:
            if "does not exist, skipping" not in ln:
                print("  %4.0fs  %s" % (time.time() - t0, ln[ln.index("NOTICE:"):].rstrip()), flush=True)
        else:
            rest.append(ln)
            if "ERROR:" in ln or "FATAL:" in ln:
                errors.append(ln.rstrip())
    p.wait()
    if p.returncode != 0:
        print("  psql said:")
        for ln in (errors or [x.rstrip() for x in rest if x.strip()][-6:])[-6:]:
            print("    " + ln)
        not_done(what + " failed, see the lines above", "fix what they name and rerun; nothing was replaced")
    return "".join(rest)


def rows_of(query, what):
    out = psql(["-c", "\\copy (" + query + ") TO STDOUT WITH (FORMAT csv)"], what)
    return [r for r in csv.reader(io.StringIO(out)) if r]


def km(lat1, lon1, lat2, lon2):
    """Distance in km, wrapping the longitude difference. The east-west
    term uses the cosine of the MEAN latitude, so km(a, b) equals km(b, a).
    The first version used the first point's latitude, which made a pair at
    the minimum separation close one way and not the other."""
    d = ((lon2 - lon1 + 540) % 360) - 180
    return 6371 * math.sqrt(math.radians(lat2 - lat1) ** 2 +
                            (math.radians(d) * math.cos(math.radians((lat1 + lat2) / 2))) ** 2)


def norm_city(s):
    s = " ".join((s or "").lower().split())
    return PREFIX.sub("", s)


def building_city(b):
    """(city, USPS state) of the address locality, else the Nominatim
    locality of the building's point, else the city inside an LLM address
    line. The state is match_state, else the one in that line; '' when
    unknown."""
    m = CITY_IN_LINE.search(b["street_line"] or "")
    st = norm_state(b["match_state"]) or (norm_state(m.group(2)) if m else "")
    if b["match_city"]:
        return norm_city(b["match_city"]), st
    return (norm_city(m.group(1)), st) if m else ("", st)


class Grid:
    """Points bucketed in cells, for finding every point within cell_km.

    Cells are fixed in DEGREES, the same for every point, so two close
    points always land in the same or adjacent cells. The first version
    scaled each point's longitude by the cosine of its own latitude, which
    shifted points at different latitudes by up to a cell, and missed 5,444
    of 137,806 close pairs in a sandbox test; that is why two pairs within
    the minimum separation survived on boris's data. The east-west cell is
    sized for latitude 72, north of every US point, so it is never too
    narrow. US longitudes east of 180, in the Aleutians, are shifted by 360
    so the island chain is continuous."""

    COS_MIN = math.cos(math.radians(72.0))

    def __init__(self, cell_km):
        self.dlat = cell_km / 111.195
        self.dlon = cell_km / (111.195 * self.COS_MIN)
        self.cells = {}

    def key(self, lat, lon):
        if lon > 0:
            lon -= 360.0
        return (int(math.floor(lon / self.dlon)), int(math.floor(lat / self.dlat)))

    def add(self, item, lat, lon):
        k = self.key(lat, lon)
        self.cells.setdefault(k, set()).add(item)
        return k

    def remove(self, item, k):
        c = self.cells.get(k)
        if c:
            c.discard(item)

    def near(self, lat, lon):
        kx, ky = self.key(lat, lon)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for item in self.cells.get((kx + dx, ky + dy), ()):
                    yield item


class Node:
    __slots__ = ("lat", "lon", "primary", "devices", "dev_sum", "pos_n", "buildings",
                 "members", "alive", "key", "version", "centroid", "city", "region")

    def __init__(self):
        self.primary = None
        self.devices = 0
        self.dev_sum = [0.0, 0.0]
        self.pos_n = 0
        self.centroid = False
        self.city = ""
        self.region = ""
        self.buildings = []
        self.members = []
        self.alive = True
        self.key = None
        self.version = 0


def rank(b):
    return (ADDR_RANK.get(b["addr_source"], 3), b["osm_id"])


def place(n):
    if n.primary is not None:
        n.lat, n.lon = n.primary["lat"], n.primary["lon"]
    else:
        n.lat = n.dev_sum[0] / n.pos_n
        n.lon = n.dev_sum[1] / n.pos_n


def join(a, b):
    """b into a; a survives."""
    if b.primary is not None and (a.primary is None or rank(b.primary) < rank(a.primary)):
        a.primary = b.primary
    a.devices += b.devices
    a.pos_n += b.pos_n
    a.dev_sum[0] += b.dev_sum[0]
    a.dev_sum[1] += b.dev_sum[1]
    a.buildings.extend(b.buildings)
    a.members.extend(b.members)
    b.alive = False
    place(a)


def building_span(a, b):
    """The largest distance between a building of a and a building of b."""
    return max(km(x["lat"], x["lon"], y["lat"], y["lon"])
               for x in a.buildings for y in b.buildings)


def agglomerate(nodes, sep, refused):
    """Join the closest pair of nodes while any pair is closer than sep,
    except two nodes holding buildings whose buildings would then not all be
    within sep of each other. Those pairs are added to refused."""
    grid = Grid(sep)
    for i, n in enumerate(nodes):
        if n.alive:
            n.key = grid.add(i, n.lat, n.lon)
    heap = []

    def push_pairs(i):
        n = nodes[i]
        for j in grid.near(n.lat, n.lon):
            if j == i or not nodes[j].alive:
                continue
            d = km(n.lat, n.lon, nodes[j].lat, nodes[j].lon)
            if d < sep:
                a, b = (i, j) if i < j else (j, i)
                heapq.heappush(heap, (d, a, b, nodes[a].version, nodes[b].version))

    for i, n in enumerate(nodes):
        if n.alive:
            push_pairs(i)
    while heap:
        d, a, b, va, vb = heapq.heappop(heap)
        na, nb = nodes[a], nodes[b]
        if not (na.alive and nb.alive) or na.version != va or nb.version != vb:
            continue
        if na.buildings and nb.buildings and building_span(na, nb) >= sep:
            refused[(a, b)] = d
            continue
        grid.remove(a, na.key)
        grid.remove(b, nb.key)
        join(na, nb)
        na.version += 1
        na.key = grid.add(a, na.lat, na.lon)
        push_pairs(a)


def check_separation(nodes, sep):
    """Pairs of live nodes closer than sep: those the building rule kept
    apart, and any other, which would be a bug."""
    grid = Grid(sep)
    live = [n for n in nodes if n.alive]
    for i, n in enumerate(live):
        grid.add(i, n.lat, n.lon)
    kept, bad = [], 0
    for i, n in enumerate(live):
        for j in grid.near(n.lat, n.lon):
            if j <= i:
                continue
            d = km(n.lat, n.lon, live[j].lat, live[j].lon)
            if d >= sep:
                continue
            m = live[j]
            if n.buildings and m.buildings and building_span(n, m) >= sep:
                kept.append((n, m, d))
            else:
                bad += 1
    return kept, bad


RULES = {"edge": "all devices except those above the edge", "last-hop": "last carrier hop only",
         "all": "all devices"}


def main():
    args = sys.argv[1:]
    mode = "edge"
    if args:
        if len(args) == 2 and args[0] == "--devices" and args[1] in RULES:
            mode = args[1]
        else:
            not_done("the only argument is --devices edge, --devices last-hop or --devices all",
                     "run it with no argument for the default, ruling a")
    print("device rule: " + RULES[mode], flush=True)
    t0 = time.time()
    print("building the inputs, carrier_node_inputs.sql; its notices follow as they come", flush=True)
    sys.stdout.write(psql_stream(["-P", "pager=off", "-f", INPUTS],
                                 "building the inputs, carrier_node_inputs.sql"))
    sep = float(psql(["-At", "-c", "SELECT min_separation_km FROM step5_config_tbl "
                      "ORDER BY config_id DESC LIMIT 1"], "reading the minimum separation").strip())
    max_km = float(psql(["-At", "-c", "SELECT building_max_km()"],
                        "reading the building distance limit").strip())
    if not 0 < sep < max_km:
        not_done("the minimum separation %.3f km is not between 0 and the building "
                 "limit %.3f km" % (sep, max_km), "report this line")

    groups = {}

    def group_of(tech):
        return "dsl" if tech == 10 else "broadband"

    for r in rows_of("SELECT provider_id, technology, osm_id, lat, lon, brand_name, "
                     "addr_source, street_line, locality, state, postcode, match_city, match_state "
                     "FROM headend_node_building_tbl ORDER BY provider_id, osm_id",
                     "reading the buildings"):
        g = groups.setdefault((int(r[0]), group_of(int(r[1]))), {"b": {}, "d": {}})
        b = g["b"].setdefault(r[2], {"osm_id": r[2], "lat": float(r[3]), "lon": float(r[4]),
                                      "brands": set(), "techs": set(),
                                      "addr_source": r[6] or "", "street_line": r[7] or "",
                                      "locality": r[8] or "", "state": r[9] or "",
                                      "postcode": r[10] or "", "match_city": r[11] or "",
                                      "match_state": r[12] or ""})
        b["brands"].add(r[5])
        b["techs"].add(int(r[1]))
    for r in rows_of("SELECT provider_id, technology, node_ip, lat, lon, brand_name, "
                     "city, grade, region_eff, last_hop, edge FROM headend_node_device_tbl "
                     "ORDER BY provider_id, node_ip",
                     "reading the devices"):
        g = groups.setdefault((int(r[0]), group_of(int(r[1]))), {"b": {}, "d": {}})
        d = g["d"].setdefault(r[2], {"ip": r[2], "lat": float(r[3]), "lon": float(r[4]),
                                      "brands": set(), "techs": set(), "city": r[6],
                                      "grade": r[7], "region": r[8], "last_hop": False,
                                      "edge": r[10]})
        d["brands"].add(r[5])
        d["techs"].add(int(r[1]))
        if r[9] == "t":
            d["last_hop"] = True
    n_dev = sum(len(g["d"]) for g in groups.values())
    n_bld = sum(len(g["b"]) for g in groups.values())
    print("read %d buildings and %d devices in %d carrier merge groups; minimum "
          "separation %.3f km, building limit %.3f km"
          % (n_bld, n_dev, len(groups), sep, max_km), flush=True)

    node_rows, member_rows, excluded_rows = [], [], []
    counts = {"building cities of a node with no known state, so matching no centroid device": 0,
              "centroid devices with a city and no known state": 0,
              "building states found by the Census geocoder": 0,
              "building state lookups that failed, asked again next run": 0}
    fill_building_states([b for g in groups.values() for b in g["b"].values()], counts)
    bad_total = 0
    kept_pairs = []
    for (pid, grp) in sorted(groups):
        g = groups[(pid, grp)]
        nodes = []
        for b in sorted(g["b"].values(), key=lambda x: x["osm_id"]):
            n = Node()
            n.primary = b
            n.buildings.append(b)
            n.members.append(("building", b["osm_id"], b["lat"], b["lon"],
                              "building", None, b["techs"]))
            place(n)
            nodes.append(n)
        agglomerate(nodes, sep, {})

        bgrid = Grid(max_km)
        bnodes = [n for n in nodes if n.alive]
        for i, n in enumerate(bnodes):
            bgrid.add(i, n.lat, n.lon)
        leftover = []
        centroid = []
        for d in sorted(g["d"].values(), key=lambda x: x["ip"]):
            if mode == "edge" and d["edge"] == "above the edge":
                excluded_rows.append([pid, grp, d["ip"], d["lat"], d["lon"], d["city"] or "",
                                      d["grade"] or "",
                                      "two or more links above the ITDK lasthop routers", d["techs"]])
                continue
            if mode == "last-hop" and not d["last_hop"]:
                excluded_rows.append([pid, grp, d["ip"], d["lat"], d["lon"], d["city"] or "",
                                      d["grade"] or "",
                                      "not the last carrier hop of any traceroute", d["techs"]])
                continue
            if d["grade"] in PRECISE:
                best = None
                for i in bgrid.near(d["lat"], d["lon"]):
                    dist = km(d["lat"], d["lon"], bnodes[i].lat, bnodes[i].lon)
                    if dist <= max_km and (best is None or (dist, i) < best):
                        best = (dist, i)
                if best is not None:
                    n = bnodes[best[1]]
                    n.devices += 1
                    n.pos_n += 1
                    n.dev_sum[0] += d["lat"]
                    n.dev_sum[1] += d["lon"]
                    n.members.append(("device", d["ip"], d["lat"], d["lon"],
                                      "device to building", d["grade"], d["techs"]))
                else:
                    leftover.append(d)
            elif d["grade"] in CENTROID:
                centroid.append(d)
            else:
                excluded_rows.append([pid, grp, d["ip"], d["lat"], d["lon"], d["city"] or "",
                                      d["grade"] or "",
                                      "location grade %s carries no building information"
                                      % (d["grade"] or "none"), d["techs"]])

        at_point = {}
        for d in leftover:
            at_point.setdefault((round(d["lat"], 6), round(d["lon"], 6)), []).append(d)
        for pt in sorted(at_point):
            n = Node()
            for d in at_point[pt]:
                n.devices += 1
                n.pos_n += 1
                n.dev_sum[0] += d["lat"]
                n.dev_sum[1] += d["lon"]
                n.members.append(("device", d["ip"], d["lat"], d["lon"],
                                  "device cluster", d["grade"], d["techs"]))
            place(n)
            nodes.append(n)
        agglomerate(nodes, sep, {})

        live = [n for n in nodes if n.alive]
        bycity = {}
        for n in live:
            if n.primary is None:
                continue
            for c, st in {building_city(b) for b in n.buildings}:
                if c and st:
                    bycity.setdefault((c, st), []).append(n)
                elif c:
                    counts["building cities of a node with no known state, so matching no centroid device"] += 1
        no_building = []
        for d in centroid:
            c = norm_city(d["city"])
            st = norm_state(d["region"])
            if c and not st:
                counts["centroid devices with a city and no known state"] += 1
                excluded_rows.append([pid, grp, d["ip"], d["lat"], d["lon"], d["city"] or "",
                                      d["grade"] or "", "city centroid, the device has no known state",
                                      d["techs"]])
                continue
            cands = list({id(n): n for n in bycity.get((c, st), [])}.values()) if c else []
            far = (len(cands) == 1 and
                   km(d["lat"], d["lon"], cands[0].lat, cands[0].lon) > max_km)
            if len(cands) == 1 and not far:
                n = cands[0]
                n.devices += 1
                n.members.append(("device", d["ip"], d["lat"], d["lon"],
                                  "city centroid to the sole building in the city",
                                  d["grade"], d["techs"]))
            elif c and not cands:
                no_building.append(d)
            else:
                if not c:
                    why = "city centroid, the device has no city"
                elif far:
                    why = ("city centroid, the sole building of this carrier in that "
                           "city is over %.1f km away" % max_km)
                else:
                    why = "city centroid, %d buildings of this carrier in that city" % len(cands)
                excluded_rows.append([pid, grp, d["ip"], d["lat"], d["lon"], d["city"] or "",
                                      d["grade"] or "", why, d["techs"]])

        # boris ruling 2, b: no building of this carrier in the city, so the
        # device forms a node at the city centroid. Taken in point order.
        cgrid = Grid(sep)
        for i, n in enumerate(live):
            cgrid.add(i, n.lat, n.lon)
        for d in sorted(no_building, key=lambda x: (round(x["lat"], 6), round(x["lon"], 6), x["ip"])):
            best = None
            for i in cgrid.near(d["lat"], d["lon"]):
                dist = km(d["lat"], d["lon"], live[i].lat, live[i].lon)
                if dist < sep and (best is None or (dist, i) < best):
                    best = (dist, i)
            if best is not None:
                n = live[best[1]]
                n.devices += 1
                n.members.append(("device", d["ip"], d["lat"], d["lon"],
                                  "city centroid node" if n.centroid else
                                  "city centroid within the minimum separation of a node",
                                  d["grade"], d["techs"]))
                continue
            n = Node()
            n.centroid = True
            n.city = d["city"] or ""
            n.region = d["region"] or ""
            n.devices = 1
            n.pos_n = 1
            n.dev_sum = [d["lat"], d["lon"]]
            n.members.append(("device", d["ip"], d["lat"], d["lon"], "city centroid node",
                              d["grade"], d["techs"]))
            place(n)
            nodes.append(n)
            live.append(n)
            cgrid.add(len(live) - 1, n.lat, n.lon)

        kept, bad = check_separation(nodes, sep)
        bad_total += bad
        kept_pairs.extend((pid, grp, a, b, d) for (a, b, d) in kept)

        for n in live:
            techs, brands = set(), set()
            for b in n.buildings:
                techs |= b["techs"]
                brands |= b["brands"]
            for m in n.members:
                techs |= m[6]
            for d_ip in [m[1] for m in n.members if m[0] == "device"]:
                brands |= g["d"][d_ip]["brands"]
            spread = max(km(n.lat, n.lon, m[2], m[3]) for m in n.members)
            node_rows.append([pid, grp, n, techs, brands, spread])

    if bad_total:
        not_done("%d pairs of nodes in one group are still closer than the minimum "
                 "separation after the merge; this is a bug" % bad_total,
                 "report this line; nothing was written")

    node_rows.sort(key=lambda x: (x[0], x[1], round(x[2].lat, 7), round(x[2].lon, 7)))
    out_nodes, out_members = [], []
    for nid, (pid, grp, n, techs, brands, spread) in enumerate(node_rows, 1):
        p = n.primary
        out_nodes.append([nid, pid, grp, round(n.lat, 7), round(n.lon, 7),
                          "building" if p else ("city centroid" if n.centroid else "devices"),
                          p["osm_id"] if p else "", p["addr_source"] if p else "",
                          p["street_line"] if p else "",
                          p["locality"] if p else (n.city if n.centroid else ""),
                          p["state"] if p else (n.region if n.centroid else ""),
                          p["postcode"] if p else "",
                          len(n.buildings), n.devices,
                          "{" + ",".join(str(t) for t in sorted(techs)) + "}",
                          "{" + ",".join('"' + x.replace('"', '') + '"' for x in sorted(brands)) + "}",
                          round(spread, 4)])
        for (kind, mid, la, lo, how, grade, mtechs) in sorted(n.members, key=lambda m: (m[0], m[1])):
            if kind == "building" and p is not None:
                how = "primary building" if mid == p["osm_id"] else "building joined"
            out_members.append([nid, pid, grp, kind, mid, la, lo,
                                round(km(n.lat, n.lon, la, lo), 4), how, grade or "",
                                "{" + ",".join(str(t) for t in sorted(mtechs)) + "}"])
    out_excl = [r[:8] + ["{" + ",".join(str(t) for t in sorted(r[8])) + "}"] for r in excluded_rows]
    nid_of = {id(x[2]): nid for nid, x in enumerate(node_rows, 1)}
    out_close = []
    for (pid, grp, a, b, d) in kept_pairs:
        ia, ib = sorted((nid_of[id(a)], nid_of[id(b)]))
        out_close.append([pid, grp, ia, ib, round(d, 4), round(building_span(a, b), 4)])
    out_close.sort()

    # NEVER REPLACE A TABLE THIS PROGRAM DID NOT BUILD. The first version
    # wrote to carrier_node_tbl, which already existed on boris's database as
    # the ITDK hostname table with two views on it, and tried to drop it.
    clash = psql(["-At", "-c",
        "SELECT string_agg(c.relname, ', ') FROM pg_class c JOIN pg_namespace n "
        "ON n.oid = c.relnamespace AND n.nspname = current_schema() "
        "WHERE c.relname IN ('headend_node_tbl', 'headend_node_member_tbl', "
        "'headend_node_excluded_tbl', 'headend_node_close_pair_tbl') "
        "AND coalesce(obj_description(c.oid, 'pg_class'), '') "
        "NOT LIKE '%Built by carrier_node_merge.py.%'"],
        "checking the output tables").strip()
    if clash:
        not_done("these tables already exist and were not built by this program: "
                 + clash + ". NOTHING WAS DROPPED",
                 "tell me what they are before anything replaces them")

    tmp = tempfile.mkdtemp(prefix="node_merge_")
    try:
        paths = {}
        for name, data in (("nodes", out_nodes), ("members", out_members),
                           ("excluded", out_excl), ("close", out_close)):
            paths[name] = os.path.join(tmp, name + ".csv")
            with open(paths[name], "w", newline="", encoding="utf-8") as fh:
                csv.writer(fh, lineterminator=NL).writerows(data)
        psql(["-1", "-c", DDL,
              "-c", "\\copy headend_node_tbl (node_id, provider_id, merge_group, lat, lon, "
                    "basis, osm_id, addr_source, street_line, locality, state, postcode, "
                    "buildings, devices, technologies, brands, spread_km) FROM '"
                    + paths["nodes"] + "' WITH (FORMAT csv, NULL '')",
              "-c", "\\copy headend_node_member_tbl (node_id, provider_id, merge_group, "
                    "member_kind, member_id, lat, lon, km_to_node, how, grade, technologies) "
                    "FROM '" + paths["members"] + "' WITH (FORMAT csv, NULL '')",
              "-c", "\\copy headend_node_excluded_tbl (provider_id, merge_group, node_ip, lat, "
                    "lon, city, grade, reason, technologies) FROM '" + paths["excluded"]
                    + "' WITH (FORMAT csv, NULL '')",
              "-c", "\\copy headend_node_close_pair_tbl (provider_id, merge_group, node_a, "
                    "node_b, km, building_span_km) FROM '" + paths["close"]
                    + "' WITH (FORMAT csv, NULL '')",
              "-c", COMMENTS.replace("DEVICE_RULE", RULES[mode]),
              "-f", CHECK], "saving and checking the merge", notices=True)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    saved = ("THE MERGE WAS SAVED and passed its checks; only this step failed. "
             "Steps 4 to 7 may run on it. Fix what the lines name, then run "
             "carrier_node_merge_report.sql by itself")
    psql(["-c", "ANALYZE headend_node_tbl", "-c", "ANALYZE headend_node_member_tbl"],
         "analysing the merge", remedy=saved)
    print("merged into %d nodes, %d devices left out, %.1f min"
          % (len(out_nodes), len(out_excl), (time.time() - t0) / 60.0), flush=True)
    print("city and state matching of centroid devices: " + "; ".join(
        "%s %d" % (k, counts[k]) for k in ("building states found by the Census geocoder",
                                           "building state lookups that failed, asked again next run",
                                           "building cities of a node with no known state, so matching no centroid device",
                                           "centroid devices with a city and no known state")), flush=True)
    sys.stdout.write(psql(["-P", "pager=off", "-f", REPORT],
                          "the report, carrier_node_merge_report.sql", remedy=saved))
    print("NODE MERGE DONE: %d nodes in headend_node_tbl, device rule %s; step 4 "
          "and the sites it uses are unchanged" % (len(out_nodes), RULES[mode]))


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        not_done("cancelled", "nothing was replaced; rerun the same command")

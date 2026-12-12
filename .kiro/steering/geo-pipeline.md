# Geolocation pipeline rules

Durable decisions for the `geo/` tooling. Verified facts are marked; everything
else is a decision, not an inference.

## Probe design

- **One probe per /24. Never more.** Measured 2026-09-01: 21 probes inside three
  separate /24s (`66.166.1.0/24`, `73.45.96.0/24`, `73.45.32.0/24`) returned
  byte-identical city/ZIP within each /24. Additional probes in the same /24
  yield zero new information.
- For ranges wider than /24, probe the /24 subnets **aligned to the start of the
  range** — i.e. all /24s in it, `network + i*256`. CIDR alignment makes this
  unambiguous.
- Probe count for a range = `2 ^ (24 - masklen)`, and exactly 1 for /24 or
  narrower.
- Rate limit: 45 probes/min on the free tier = 64,800/day. This is the scarce
  resource; optimise for probe count, not CPU.

## db-ip resolution is FINER than ip-api

- Measured 2026-09-01 on live data: db-ip holds **603,354** IPv4 ranges narrower
  than /24, **all labelled with a city** (zero unlabelled). Of the 102,537 /24
  blocks containing such rows, **84,986 (83%) contain sub-/24 rows that disagree
  on city.**
- Therefore: **never collapse sub-/24 db-ip rows into a /24, and never overwrite
  a sub-/24 db-ip row with a /24-level ip-api probe result.** Doing so destroys
  real, fully-labelled geographic detail.
- The two facts coexist: ip-api cannot resolve below /24, *and* db-ip can. Do
  not generalise a measurement of one source onto the other.

## DoD / government exclusions

- **Match DoD on prefix or origin ASN ONLY. Never on ZIP or city.** Columbus OH
  43218 and Sierra Vista AZ 85613 are the whois *registrant* addresses for DoD
  space, but they are also real metros with legitimate commercial ranges.
  Excluding by ZIP would discard valid data. Hard rule.
- Prefer `org`/`isp` text signatures over any location field when
  auto-detecting.
- Rules live in the `geo_exclusions` table (`prefix` XOR `origin_asn`).
- The 12 IANA-designated DoD /8s: 6, 11, 21, 22, 26, 28, 29, 30, 33, 55, 214,
  215. Source: IANA IPv4 Address Space Registry.
  `7.0.0.0/8` is IANA-designated to ARIN but originated by AS749 (DoD) in
  RouteViews — treat as a separate, explicit decision.
- Probing DoD space is worthless at **any** subscription tier: ip-api returns the
  registrant address, not subscriber geography. Paid tiers remove rate limits and
  add batching; they do not add data that does not exist.
- On-base housing is very likely served by commercial ISPs, not DoD ranges: US
  military family housing is ~99% privatised and residents pay their own
  utilities. This is an inference from those verified facts, not a verified
  ISP-level claim.

## Hot-path SQL performance

- Read `geo_exclusions` **once at startup** and inline the rules as a literal
  predicate. Do not use a correlated `EXISTS` or a join against the exclusion
  table inside the containment scan.
- Excluding by origin ASN is negligible as a compute optimisation: AS749+AS721
  are only 3,364 of 1,121,547 BGP rows (0.3%). Prefix exclusions matter because
  they cut *probe budget*, not CPU.

## Code delivery

- The user's paste path corrupts backslash escape sequences: `\n` inside a Go
  string literal arrives as a real newline, producing `newline in string` build
  errors. Root cause confirmed 2026-09-01.
- Therefore: **emit source containing no backslashes at all.** Use
  `fmt.Println` / `fmt.Sprintf` instead of `\n` in format strings; avoid psql
  meta-commands (`\echo`) in .sql files.
- Deliver via quoted-delimiter heredoc (`<<'EOF'`). Do **not** use base64 or
  gzip: a single corrupted character destroys the whole payload instead of
  producing a locally fixable error.
- Verify in the sandbox before sending: `grep -c` for backslashes must be 0, and
  the code must build.
- All SQL as double-quoted single-line Go strings; no backtick raw strings.

## Schema: read the database, never the source file

Three times in one session I wrote SQL against a column that does not exist,
and every time the name came from reading Go or Python rather than the
database:

- `rdap_registrant` for `rdap_registrant_tbl`, taken from a filename
- `rdap_registrant_tbl.registrant_zip`, which has never existed. The table
  holds `start_ip, end_ip, registrant, registrant_role, handle, network_name,
  rir, queried_for, http_status, note, fetched_at` and no address at all
- `ip2city_dbiplite_traceroute_tbl.sampled_ip`, taken from the INSERT at
  `geo/main.go` line 1325. The deployed table does not have it

**Before writing SQL against any column, confirm it from
`information_schema.columns`.** A source file states what the current build
would write, not what the deployed table holds, and the two drift. The third
case was the most expensive kind of wrong, because the file errored on its
first statement and wasted a round trip.

The drift is itself diagnostic and worth checking for deliberately: a table
missing a column the current writer inserts proves those rows were written by
an older build, which is how the 72,755 empty demand-side traceroute rows were
explained.

Practical rule for any new analysis file: section 1 dumps
`information_schema.columns` for every table it touches, and every later
section uses only columns already proven to exist by a successful run.

## Carrier nodes: how devices merge into headends and COs (boris rulings)

- Devices, meaning the IP addresses of customer-proximate equipment, are
  congregated to the carrier's headend, central office or wiring cabinet by
  the ADDRESS of that building. The minimum separation (0.867 km,
  `step5_config_tbl.min_separation_km`) applies here, to the merge. After the
  merge, no two nodes of one merge group at different locations may lie
  within the minimum separation.
- Addresses come from OSM first. Where no source has one, identify it with
  an LLM.
- ITDK device locations and OSM exchange buildings are merged with each
  other, not kept as separate sources. Example: the Verizon Newton, MA CO
  serves both FIOS and DSL; the Brookline CO nearby serves only DSL.
- Merge devices, never city averages. Grouping by city name is not useful
  for large cities.
- Devices merge with like devices. Within one carrier, cable (40), hybrid and
  fibre (50) merge with each other. DSL (10) is the only exception: a
  carrier's DSL network can be entirely separate and routed separately, so
  DSL devices merge only with that carrier's DSL devices.
- ITDK devices placed only at a city centroid (grade city_fallback or
  city_unchecked) carry no building information. boris ruling (a): merge such
  a device only where its carrier, in that merge group, has a single
  building in that city; otherwise leave it out of the merge.
- Maximum distance from a carrier building is 2 km throughout (boris
  2026-11-30), defined once as building_max_km() in
  geo/carrier_nodes/carrier_node_limits.sql. It governs accepting a
  Nominatim or LLM address for a building and congregating a device to a
  building. It is not the minimum separation between nodes (0.867 km).
- A carrier has several headends and COs in any medium or large city; they
  must never be conflated (boris 2026-11-30). Merging is never by city name.
  Two buildings share a node only when every pair of buildings in it is
  within the minimum separation, so buildings never chain into one node.
  A device joins only the NEAREST building within building_max_km().
- Before creating or replacing any table, grep the repository and git
  history for the name. carrier_node_tbl is the ITDK hostname table from
  geo/carrier_nodes/schema.sql, with views carrier_node_located and
  itdk_concentration on it. The headend merge writes headend_node_* tables,
  and every file that replaces a table first checks that the existing table
  carries its own "Built by" comment, and stops otherwise.
- The 2 km building limit applies to city-centroid devices too: one joins
  its city's sole carrier building only within building_max_km(). A sole
  building matched by city name in a large city is often just the only one
  OSM records (New York centroid devices went to a Queens building 12 km
  away before this rule).
- An OSM exchange building no name attributes is attributed, for DSL only,
  to the single carrier filing technology 10 in its H3 cell, else in the six
  cells around it (boris 2026-11-30). Several or none: not attributed.
- Every building has a city for city-centroid matching: its address
  locality, else Nominatim's locality for its point (boris 2026-11-30).
- boris ruling 2 (b): a city-centroid device whose carrier, in that merge
  group, has NO building in that city forms a node at the city centroid
  (basis 'city centroid'). A centroid point within the minimum separation
  of an existing node of the group joins it without moving it, so measured
  locations are never pulled toward a centroid. A centroid device with no
  city, two or more buildings in the city, or a sole building over
  building_max_km() away is still left out.

- REVERSED the same day (boris 2026-12-01): the last NAMED hop is worthless
  as a customer-facing test, because the customer-facing router often has no
  PTR name. The merge default is --devices all again; --devices last-hop is
  kept only to repeat the comparison. Do not select devices by hostname.
  The rejected ruling (c), 2026-12-01, REVERSIBLE: only devices that were the last
  carrier hop of a traceroute form nodes. A trace counts when geo/main.go
  classified it 'reached' (named hop nearest the destination after skipping
  the destination, customer equipment and destination-domain hops), from
  ovt_places_usa_ip_trace or, where its columns exist, mtr rows of
  ip2city_dbiplite_traceroute_tbl not ending inside the traced range.
  'reached-unnamed' does not count. carrier_node_merge.py --devices all
  restores every device. Buildings are unaffected.

- boris ruling (b), 2026-12-01: the ITDK links and nodes.as files are loaded
  (itdk_topology_load.py, into itdk_link_member_tbl and itdk_node_as_tbl,
  kept only around our nodes) and itdk_topology_measure.sql measures where
  each device sits. It is a measurement; no topology rule has been ruled.

- VERIFIED 2026-12-01 on the whole 2025-08 ifaces file: of 73,414,904
  destination-only addresses (flag D, not T), 64,960 (0.09 pct) are on any
  link; in 73.0.0.0/8, 2 of 2,156,849. ITDK links do not join customers to
  the router before them. The ITDK-native mark of the last router before
  destinations is nodes.as heuristic 'lasthop' (bdrmapIT: routers where
  traceroutes ended). itdk_lasthop_load.py loads those in carrier ASes with
  their nodes.geo location; they are candidates, not yet devices. boris:
  their lat/lon is never building-precise, so an address of a nearby
  headend, CO or wire closet must be attached.
- boris 2026-12-01, said three times: for the ITDK-BDC integration ANY
  non-carrier registrant removes the range from consideration at the start,
  even if another registrant is a carrier. Do not list, count or ask about
  non-carrier names. step6_ip_node.sql keeps a range only when its AS is an
  approved carrier AS and its ip-api isp and org each share a distinctive
  word with that carrier's names. No name sheets.
- VERIFIED 2026-12-01: the 18 ITDK lasthop nodes of Verizon in Cambridge, MA
  were customer addresses (myvzw.com, pool-*.bstnma.east.verizon.net), 17
  with only the ifaces flag D. An ITDK lasthop node is a router only if an
  address of it has flag T.

## ZIP model and steps 6 and 7 (boris rulings)

- No shares or proportions. A ZIP is served by a carrier from its node, and
  the IP addresses at a node target EVERY ZIP that node serves. Tracts or
  h3 to tract to ZCTA to ZIP are both acceptable units.
- Step 7 (step7_node_zcta.sql, node_zcta_tbl) is a set: a node serves every
  ZCTA in which a tract assigned to it in step 5 has land.
- Step 6 (step6_ip_node.sql, ip_node_tbl): a fixed ip-api range
  (mobile_transit 'f', with a location) goes to the nearest node of its
  carrier within building_max_km() in each merge group. boris ruling 3: a
  range within the limit of both a DSL and a broadband node of its carrier
  targets the ZIPs of BOTH.

## Carrier site sources (boris 2026-12-02)

- OSM must not be the sole source for headend, CO or wire closet locations.
  Xfinity alone has hundreds of headends and thousands of unattended wire
  cabinets; OSM holds at most a subset.
- One building can house several carriers: 250 Bent Street, Cambridge, MA
  02141 has AT&T (Long Lines heritage) and Verizon (the ILEC) in different
  parts. OSM tags it AT&T only. Verizon also has COs at 150 and 210 Bent
  Street, and the legacy XO facility at 89 Fulkerson Street, Cambridge, may
  now route Verizon FiOS as well as the former XO business network.
- Do not propose dropping a node without first counting the ZIP codes only
  it serves. "A router in another network" is not a test: every router
  routes between networks.
- The carrier of an OSM exchange building comes from, in order (boris
  2026-12-02): OSM tags; the BDC (the single carrier filing DSL in or
  around its H3 cell; the BDC lists no COs); Nominatim's current tags; an
  LLM. Each later source only for buildings the earlier ones left
  unattributed, and a carrier named by Nominatim or the LLM is accepted only
  if it files wireline service (10, 40, 50) around the building.
  osm_exchange_operator.py does steps 3 and 4.
- 02238 and 02112 are P.O. box ZIPs (verified). A node whose ranges
  ip-api puts only at ZIPs that are not building ZIPs is a routing node, not customer proximate (boris 2026-12-03);
  node_role_measure.sql measures this. What to do with such nodes awaits a
  ruling.
- boris ruling 2, REVISED 2026-12-04: do NOT use ZCTA presence, it omits
  single buildings. A range is not placed in step 6 only when its ip-api
  ZIP is not a building ZIP. Building ZIP = a 2020 ZCTA, OR a ZIP the
  Census assigns to a street address range in TIGER/Line 2025 ADDR
  (zip_tiger_addr_2025.sql, 37,248 ZIPs, 4,209 of them with no ZCTA), OR
  a row of zip_building_knowledge.sql (Kiro knowledge with ZBP evidence).
  No free USPS ZIP-type list exists (licensed; tools.usps.com blocks
  scripts; uszipinfo's zip_type is a heuristic). ZIP Business Patterns
  cannot tell P.O. box ZIPs: 02238 has 17 establishments, 83701 has 50.
  Measured limit: 9 of 54 P.O. box ZIPs named from memory are on 1 to 16
  TIGER ranges, so such a ZIP can pass. A range with no ZIP is placed.
- Step 7 (boris 2026-12-04, "Build it") writes node_zip_tbl: the node's
  ZCTAs plus the building ZIPs with no ZCTA whose TIGER 2025 address ranges
  lie in a tract assigned to the node (zip_building_tract_2025.sql: 4,209
  ZIPs, 6,039 ZIP and tract pairs, from 88,145 side points placed in
  TIGER 2025 tract polygons, none missed). node_zcta_tbl is unchanged.
  TIGER 2025 tracts for Connecticut use the 2022 planning-region county
  codes; step 7 reports building ZIPs in tracts tract_zcta_tbl lacks.
- Sources beyond OSM and ITDK (boris 2026-12-04, "Start"): the FCC
  incumbent C-band earth station list, DA 25-960 of 2025-11-14, a PDF with
  licensee, site address and coordinates of 10,337 antennas; cable
  headends receive video by satellite. fcc_earth_station_attr.py matches
  licensees to carriers filing 10/40/50 in the site cell or ring and
  carrier_node_inputs.sql adds them as buildings, attribution
  'fcc earth station'. Charter/Spectrum hardly appears in it (4 sites).
- Exchange buildings w1125688456 (224 4th St, Vienna MO) and w1127908634
  (OSM: 201 Main St, Carbondale KS): boris credits both to AT&T and
  Brightspeed. co-buildings.com lists both offices as AT&T/Southwestern
  Bell remotes (VINNMOGARS5, TPKAKSCARS1). boris: there is no 201 Main St
  in Carbondale; 207 Main may be an unattended wire closet (unverified).
  OSM user swimdb tagged 201 in 2023; the node uses the OSM coordinate.
- boris ruling 3, 2026-12-03: a node is infrastructure only when 100 pct of
  the ranges near it (those with a ZIP) are at ZIPs with no ZCTA. Written to
  node_role_tbl by step 6, from ranges alone. Ruling 1, boris: device
  addresses do NOT count toward a node's role. What happens to an
  infrastructure node's tracts: ruled 2026-12-04, see "Infrastructure
  nodes in steps 4 and 5".
- Single-building ZIPs do not all have a ZCTA. Census 2020 gazetteer,
  checked: 10169, 10174 and 10177 have ZCTAs of about 1 ha or less; 10118,
  10123, 10166, 10120 to 10122, 10175, 10176, 10178, 10179, 10270, 10281,
  10285 and 10286 have none. So the ZCTA test cannot tell a P.O. box ZIP
  from a single-building ZIP.
- When every LLM fails (Gemini 503 on all models, no free Anthropic or
  OpenAI tier), osm_exchange_operator.py writes the unanswered buildings to
  /home/boris/geo/osm_exchange_operator_pending_prompt.txt (--prompt-only
  does only that). Kiro answers them from its own knowledge into
  geo/carrier_nodes/osm_exchange_operator_answers.csv, which goes through
  the same BDC filer check. Google Custom Search JSON API is closed to new
  customers and ends 2027-01-01, so it is not a fallback.
- boris 2026-12-04: hosting is out of scope; a non-hosting address is in
  scope unless shown otherwise. AS396982 (Google Cloud): 99 of 100 sampled
  hosting; the one not, 129.77.5.242, is a Salesforce mail server in GCP
  us-central1 (ARIN net HF-GCP-BYOIP, reverse DNS ...uscentral1...salesforce.com).
  Of the 15 other ASNs mapped to Google Fiber by the Google LLC name
  pairing, only AS16591 is Google Fiber (98 of 100 not hosting, isp Google
  Fiber Inc. 100 of 100). The rest are hosting, Google offices, a cloud
  security egress or unannounced, and asn_measured_rulings.sql sets them
  not_a_carrier, backing removed brand rows up to
  asn_measured_ruling_removed_tbl. ip-api's hosting flag is not stored by
  the prober (geo/check_geo_ip-api does not request it), so hosting is
  judged per ASN by sampling.
- boris 2026-12-03: copper is minor; focus on cable, hybrid and fibre.
  Carriers share CO buildings to interconnect (AT&T, Xfinity and Astound at
  Verizon's Bent Street CO). So an untagged exchange building is attributed
  for broadband to EVERY carrier filing 40 or 50 in its H3 cell, else in
  the six cells around it (osm_exchange_bdc_bb_tbl, built by
  osm_exchange_bdc_attr.py). Nominatim and the LLM are asked only about
  buildings no OSM tag or BDC rule attributes.

## ITDK topology rulings (boris 2026-12-04)

- Two different "last hop" ideas exist; do not confuse them.
  last_hop (headend_node_device_tbl): the last NAMED carrier hop of our own
  traceroutes; ruled worthless 2026-12-01. ITDK lasthop router: a node whose
  nodes.as bdrmapIT heuristic is 'lasthop', i.e. ITDK took its AS from the
  destinations traced through it, the router next to the customers. The
  rule that its nodes.geo location is not building-precise and must take
  the address of a nearby headend, CO or wire closet is boris's, 2026-12-01.
- boris: ITDK lasthop routers give clearer stratification on the ITDK side;
  on the BDC side assignment to headends, COs and wire closets is
  essential, since that is how an IP address reaches the ZIPs served by
  the site ip-api localises it to.
- Ruling a, drop: carrier_node_inputs.sql sets edge on every device
  (lasthop router, beside a lasthop router of the same carrier, above the
  edge, no topology); carrier_node_merge.py by default (--devices edge)
  leaves out "above the edge", two or more links above. Only links touching
  our nodes are loaded, so one link is as far as can be seen. --devices all
  undoes it.
- Ruling b, rejected: do not join a devices-only node to a building node by
  a shared upstream router; the devices node may be local service while
  the building serves distant areas without IP routing.
- Ruling c, REVISED 2026-12-04: "all neighbours in another AS" is wrong,
  interconnects also link to the carrier's own nodes elsewhere (Verizon at
  250 Bent Street to Boston, the Boston DMA and other DMAs).
  node_role_tbl.interconnect is true when a device of the node has a known
  ITDK neighbour in an AS mapped to ANOTHER carrier and not to its own
  (headend_node_device_tbl.other_carrier_neighbour); an AS mapped to no
  carrier, such as a business customer's, does not count. Ranges at P.O.
  box ZIPs are discarded by ruling 2. A mark.
- "Mid-path": an address of an ITDK node with the ifaces flag T, seen as
  an intermediate hop of some traceroute, so the node forwards traffic and
  is a router, not only a destination (flag D). boris 2026-12-04: a
  mid-path lasthop router joins the nearest building node of its carrier
  within 2 km as a member, ONCE carrier_point_check.sql on RCN/Astound in
  Brookline 02446 shows no unusual density finer than ip-api. Built as
  itdk_lasthop_member.sql (below).
- carrier_node_inputs.sql edge facts are set-based: the first version used
  correlated EXISTS over unindexed temp tables and the merge ran over 15
  minutes on boris's data (sandbox: 225,000 device rows did not finish in
  5 minutes; set-based, 3.3 s). The merge prints input NOTICEs as they come
  and rerun_from_operator.sh prints a heartbeat every 60 s.
- Ruling d: itdk_topology_measure.sql section d counts direct links between
  DSL-only and broadband-only devices of one carrier. A check.
- The FCC earth station list parser glued page numbers to names (8846
  Buford Satellite Systems); fixed by skipping digit-only lines, and two
  licensees on one callsign and point now get distinct site ids.

## Query cost (2026-12-04)

- Never put a correlated EXISTS, count or bool_or in a SELECT list or a
  FILTER over a large table: it runs once per row. Build a keyed temp table
  in one grouped pass and LEFT JOIN it. Measured: the step 6 ZIP test as
  three EXISTS did not finish in 2 minutes on 1 million ranges (tract_zcta_tbl
  is keyed on (tract_geoid, zcta), so a search by zcta reads it whole); as a
  join, 0.4 s. The merge edge block: over 15 minutes on boris's data, 3.3 s
  set-based in the sandbox at 225,000 device rows.
- Long steps print progress: the merge streams input NOTICEs with seconds,
  rerun_from_operator.sh prints a heartbeat. The gate prints its elapsed
  time per suite (46 s in the sandbox after these fixes; 341 s before, all
  in the runner tests, because the heartbeat's long sleep held output open).

## Building ZIPs and lasthop members (boris run of 2026-12-04)

- A no-ZCTA ZIP on TIGER ranges is a building ZIP only when every range
  point lies within 0.5 km of their centre (my threshold). The run showed
  99999 served by 26 nodes and 11111 by 13: placeholder ZIPs on ranges.
  2,855 of 4,209 no-ZCTA ZIPs pass; 77001 (Houston P.O. box, 0.78 km along
  San Jacinto St) does not.
- ip-api gives single-building ZIPs with city default points: 83,902
  ranges at 10123 averaged 40.7157, -74.0046 (City Hall), 4 km from 450 7th
  Ave; 60666 (O'Hare) at the Loop. boris 2026-12-04: "change the address
  of a building ZIP in ip-api.com output to the street address of the
  building before doing anything else." Step 6 moves every range at a
  single-building ZIP to the building's point (ip_node_range_tbl.location
  'moved to its building ZIP', ipapi_lat/ipapi_lon keep ip-api's point).
  The addresses are zip_building_address_2025.sql, 3,076 ZIPs: the 2,855
  compact no-ZCTA TIGER ZIPs and the 220 ZCTAs under 10 ha (my threshold)
  by the narrowest TIGER 2025 ADDRFEAT house range (10118 350-356 5th Ave,
  10123 400-460 7th Ave, 20500 1600-1698 Pennsylvania Ave NW); 30 of the
  ZCTAs have no range and use the Census internal point; 10179 is 383
  Madison Ave by the Census geocoder. The rule that left ranges unplaced
  when ip-api put them away from the building ('building ZIP, ip-api
  elsewhere') is removed. Knowledge ZIPs without an address are not moved.
- FALLBACK BUILDING ZIPS, boris 2026-12-05: 10123 (450 7th Ave, an office
  tower, not a carrier hotel) held 83,902 ranges of 46 ISPs at 9 ip-api
  points averaging 4.5 km away: ip-api's default for ranges it places only
  to New York. A single-building ZIP is a fallback when more than half of
  its fixed ranges lie over building_max_km() from the building (majority
  test my choice); its ranges keep the ip-api point, count as not a
  building ZIP (ruling 3) and are not placed (outcome 'not placed, its
  building ZIP is an ip-api fallback'). Otherwise every range of the ZIP,
  the far ones too, moves to the building.
- NAMES, boris 2026-12-05. zip_class 'street ZIP' (a ZCTA, a TIGER address
  range, or a known building), 'P.O. box ZIP' (neither: P.O. box, military
  and the few non-US codes; transit nodes, OUT OF SCOPE for ITDK-BDC),
  'fallback ZIP' (a fallback single-building ZIP), 'no ZIP'. Never say
  "building ZIP" for a street ZIP; "single-building ZIP" means one building.
  Fallback ranges count NEITHER way for the 100 pct infrastructure rule
  (boris 2026-12-05). Step 6 decides the ZIP kind before the distance to a
  node, so P.O. box and fallback ranges are never counted as "no node within
  the limit". The two rulings once both called ruling 3 are named by date:
  2026-12-01 both groups; 2026-12-03 the 100 pct infrastructure rule.
- Bent Street after the run: Verizon, Xfinity and Astound nodes hold the
  two 185 Bent Street objects; AT&T holds 250 Bent Street.
- itdk_lasthop_member.sql (boris: mid-path lasthop routers join the
  nearest building node of their carrier within 2 km) writes only
  itdk_lasthop_member_tbl. 426,462 of the routers sit at points shared by
  over 100 routers of a carrier (maxmind city points). boris 2026-12-04:
  avoid city centroids; a city has several COs and wire closets at their
  own addresses, and the centroid can be far from all of them. boris
  2026-12-05: move such a router to a real building rather than leave it
  at the centroid. A router at a point of 4 or more routers of the carrier
  (4 decimals) joins the building node when exactly one is within
  building_max_km(); with several, it joins none (outcome g), since which
  one holds it is unknown.
- Interconnect and local service coexist: on the run 140 broadband nodes
  are both customer proximate and interconnect. The mark never removes a
  node. Devices left out by ruling a (above the edge) are read for the
  mark (node_role_tbl.dropped_devices_read) when their grade is measured
  (operator_named, site_subcity, site_subcity_unmeasured; never centroids):
  each counts for the nearest building or devices node of its carrier and
  group within building_max_km(). They join no node.
- 02446 (boris 2026-12-04): the RCN/Astound point check needs no change;
  local loop connections along the trunk are not IP routing.

## Infrastructure nodes in steps 4 and 5 (boris 2026-12-04)

- "include infrastructure nodes the removal of which would leave carrier
  ZCTAs without a node ... Many devices at a node are invisible or
  otherwise missing from ITDK." rerun_from_operator.sh runs two passes.
  Pass 1: steps 4, 5, 7, 6 with every node. node_infra_decision.sql then
  marks each infrastructure node 'excluded', or 'kept' when it alone serves
  some carrier ZCTA (its tract pairs have no non-infrastructure node of the
  carrier and group within 160.9344 km, the node_role_measure method).
  Pass 2: step4_node.sql -v exclude_infrastructure=1,
  step5_node_assign.py --exclude-infrastructure, step 7. Step 6 is not
  rerun: its placement does not depend on steps 4, 5 and 7. Ranges step 6
  placed at an excluded node then target no ZIP; node_infra_decision.sql
  counts them.
- Guards: an md5 of headend_node_tbl (node_id, provider_id, merge_group,
  lat, lon) in node_infra_decision_tbl stops both steps after a new merge;
  step 5 stops unless step 4 was built the same way (table comments
  'Infrastructure nodes excluded.'); node_infra_decision.sql stops on a
  step 5 built with the exclusion.
- City centroid nodes (ruling 2b), boris 2026-12-05: treated as
  infrastructure nodes are, excluded from steps 4 and 5 unless they alone
  serve a carrier ZCTA (node_infra_decision_tbl.kind), and step 6 searches
  no city centroid node. Points holding many ranges are NOT ip-api city
  defaults: city_point_verify.sql on boris's data, 2026-12-05, found them
  further from GeoNames city points the denser they are, and the placed
  ranges cluster the same way; boris: largely cloud datacentres. So no
  "city only" label; such ranges are "no node within 2 km".
- THE DELIVERABLE, step8_ip_zip.py, ip_zip_tbl (network, provider_id,
  merge_group, node_id, zip, zip_kind): every ZIP the range's node serves;
  a node that serves no tract gives the ZCTA it sits in (boris answer b),
  by the Census geocoder coordinates endpoint, cached in
  /home/boris/geo/node_point_zcta.csv. pipeline_result_checks.sql ends the
  rerun with PASS/FAIL checks C1 to C6. ipapi_hosting_sample.py asks ip-api
  for the hosting flag on a banded sample (hosting is out of scope).
- The gate compares every fixture column type with the type its producer
  gives (snap in run_pipeline_checks.sh), after the inet/text failure.

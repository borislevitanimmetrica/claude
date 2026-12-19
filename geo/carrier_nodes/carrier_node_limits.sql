-- ---------------------------------------------------------------------------
-- DISTANCE LIMITS for carrier buildings, defined ONCE. Included by every file
-- that tests a distance from a building, with \ir, and run by every Python
-- script that does, so the number cannot drift between files.
--
-- building_max_km, boris 2026-11-30: "Increase maximum distance from
-- building to 2km throughout our system." It replaces two limits:
--   0.2 km    a Nominatim address from an object near the building
--   0.867 km  an LLM address, checked by Nominatim's forward search
-- and is the distance within which a device is congregated to a building.
--
-- It is NOT the minimum separation between nodes, which stays in
-- step5_config_tbl.min_separation_km, 0.867 km on boris's database.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION building_max_km() RETURNS numeric
LANGUAGE sql IMMUTABLE AS $f$ SELECT 2.0::numeric $f$;

COMMENT ON FUNCTION building_max_km() IS
'boris 2026-11-30: the maximum distance from a carrier building, in km, for accepting an address for it and for congregating a device to it.';

-- node_assign_max_multiple, boris: "In the example, the connected node
-- should be favoured. Increase the distance limit to 3 times the distance to
-- the nearest node." A pair takes the nearest node its tract connects to only
-- within this many times the distance to its nearest node.
CREATE OR REPLACE FUNCTION node_assign_max_multiple() RETURNS numeric
LANGUAGE sql IMMUTABLE AS $f$ SELECT 3.0::numeric $f$;

COMMENT ON FUNCTION node_assign_max_multiple() IS
'boris: a pair may take a connected node only within this many times the distance to its nearest node.';

-- THE LONGEST PRACTICAL ALL-FIBRE ACCESS LINK, boris 2026-12-08: step d's
-- distance limit "should be maximum practical with all-fiber technology. In
-- rural areas, I suspect it might exceed 25km." Checked 2026-12-08:
--   PON, ITU-T G.984 (G-PON) and G.989 (NG-PON2): basic physical reach
--     20 km, logical reach 60 km, and reach extension gives 60 km of
--     physical reach (ITU-T flyers for G.984 and G.989)
--   point to point Ethernet, the rural active-Ethernet design: 1000BASE-ZX
--     and 10G ZR optics run 70 to 80 km over single-mode fibre (vendor
--     data sheets; ZX and ZR are not IEEE standards)
-- So 80 km. It is compared with the straight-line distance, which is never
-- longer than the fibre route, so the limit errs toward accepting.
CREATE OR REPLACE FUNCTION fibre_reach_max_km() RETURNS numeric
LANGUAGE sql IMMUTABLE AS $f$ SELECT 80.0::numeric $f$;

COMMENT ON FUNCTION fibre_reach_max_km() IS
'boris 2026-12-08: the longest practical all-fibre access link, in km: point to point 1000BASE-ZX or 10G ZR optics, 80 km; PON with reach extension is 60 km (ITU-T G.984, G.989). Step d accepts an LLM site only within this of the centre of the carrier ranges.';

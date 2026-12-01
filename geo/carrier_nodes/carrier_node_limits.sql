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

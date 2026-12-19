-- Assertions for the Connecticut crosswalk. Read only, RAISES on failure.

\echo
\echo The crosswalk that was derived, and the tracts as they now stand.
\echo
SELECT bdc_tract_geoid, gazetteer_tract_geoid FROM tract_geoid_crosswalk_tbl
ORDER BY bdc_tract_geoid;
SELECT tract_geoid, county_geoid, lat, lon FROM census_tract_tbl
ORDER BY tract_geoid;

DO $assert$
DECLARE n integer;
BEGIN
    IF (SELECT count(*) FROM tract_geoid_crosswalk_tbl) <> 1 THEN
        RAISE EXCEPTION
          'expected exactly 1 crosswalk row, got %. Only 09110001234 has a footprint counterpart; the other two must not be paired.',
          (SELECT count(*) FROM tract_geoid_crosswalk_tbl);
    END IF;

    -- the matched tract must now carry the footprint form, with its centroid
    IF NOT EXISTS (SELECT 1 FROM census_tract_tbl
                   WHERE tract_geoid = '09001001234'
                     AND county_geoid = '09001'
                     AND round(lat::numeric,3) = 41.760
                     AND round(lon::numeric,3) = -72.680) THEN
        RAISE EXCEPTION
          'the matched tract was not rewritten to 09001001234 with its centroid and county intact.';
    END IF;

    -- the planning region form must be GONE, not duplicated alongside
    IF EXISTS (SELECT 1 FROM census_tract_tbl WHERE tract_geoid = '09110001234') THEN
        RAISE EXCEPTION
          'the planning region form survives alongside the footprint form. Two tracts at one centroid, one served and one not, is what would invent coverage gaps across Connecticut in step 5.';
    END IF;

    -- a tract with no footprint counterpart must be untouched
    IF NOT EXISTS (SELECT 1 FROM census_tract_tbl WHERE tract_geoid = '09120009999') THEN
        RAISE EXCEPTION
          'the unmatched planning region tract was altered or dropped. Nothing should happen to a tract the footprint does not mention.';
    END IF;

    -- a tract already in the footprint form must be untouched
    IF NOT EXISTS (SELECT 1 FROM census_tract_tbl WHERE tract_geoid = '09003009999') THEN
        RAISE EXCEPTION
          'the tract that was already in the footprint form was altered.';
    END IF;

    SELECT count(*) INTO n FROM census_tract_tbl;
    IF n <> 3 THEN
        RAISE EXCEPTION
          'census_tract_tbl holds % rows, expected 3. The fix must rewrite identifiers, never add or remove tracts.', n;
    END IF;

    IF NOT connecticut_tracts_are_aligned() THEN
        RAISE EXCEPTION
          'the alignment guard still reports Connecticut misaligned after the fix ran.';
    END IF;

    RAISE NOTICE 'all 7 Connecticut assertions pass';
END
$assert$;

-- overlap_assert.sql
--
-- Asserts the readings that overlap_fixture.sql was built to produce. Run it
-- after overlap_fixture.sql and brand_footprint_overlap_direct.sql in the
-- same session, so the temp tables that file leaves behind are still in
-- scope. Every check RAISES on failure; a pass prints one notice.
--
-- These are the findings being pinned down, each of which was a way the
-- measurement could have been silently wrong:
--
--   1. A disjoint pair must read as separate networks, and the fixed wireless
--      rows must not rescue it. Grande and RCN share 30 technology 71 tracts
--      and zero wireline ones.
--   2. A nested pair must NOT read as separate. Suddenlink sits entirely
--      inside Optimum.
--   3. A partly overlapping pair must read as neither.
--   4. A brand absent from BDC must read as not measurable, never as
--      disjoint, because disjoint is a finding and absent is ignorance.
--   5. A brand filed under two carrier_key rows must be one brand with the
--      union of their tracts, not two brands.
--   6. A proposed pairing must be ignored, since only confirmed and llm are
--      recorded decisions.

\timing off
\set ON_ERROR_STOP on

DO $assert$
DECLARE
    got    bigint;
    reading text;
BEGIN
    -- 1. disjoint, and fixed wireless did not leak in
    SELECT count(*) INTO got
    FROM overlap_tract_tmp_tbl a
    JOIN overlap_tract_tmp_tbl b ON b.tract_geoid = a.tract_geoid
                                AND b.brand_name = 'RCN'
    WHERE a.brand_name = 'Grande';
    IF got <> 0 THEN
        RAISE EXCEPTION 'Grande and RCN share % wireline tract(s), expected 0. If this is 30 the technology filter let fixed wireless through.', got;
    END IF;

    -- 2. nested, not disjoint
    SELECT count(*) INTO got
    FROM overlap_tract_tmp_tbl a
    JOIN overlap_tract_tmp_tbl b ON b.tract_geoid = a.tract_geoid
                                AND b.brand_name = 'Suddenlink'
    WHERE a.brand_name = 'Optimum';
    IF got <> 20 THEN
        RAISE EXCEPTION 'Optimum and Suddenlink share % tract(s), expected 20.', got;
    END IF;

    -- 3. partly overlapping
    SELECT count(*) INTO got
    FROM overlap_tract_tmp_tbl a
    JOIN overlap_tract_tmp_tbl b ON b.tract_geoid = a.tract_geoid
                                AND b.brand_name = 'Digital West'
    WHERE a.brand_name = 'Wave';
    IF got <> 10 THEN
        RAISE EXCEPTION 'Wave and Digital West share % tract(s), expected 10.', got;
    END IF;

    -- 4. a brand absent from BDC has no size row, which is what drives the
    -- not-measurable reading. If it had a zero row instead it would read as
    -- disjoint, which would be a false finding.
    SELECT count(*) INTO got
    FROM overlap_size_tmp_tbl WHERE brand_name = 'Comcast';
    IF got <> 0 THEN
        RAISE EXCEPTION 'Comcast has % size row(s), expected 0 so that the pair reads as not measurable rather than disjoint.', got;
    END IF;

    -- 5. two filings, one brand, tracts unioned
    SELECT tracts INTO got
    FROM overlap_size_tmp_tbl WHERE brand_name = 'Astound Broadband';
    IF got IS NULL OR got <> 25 THEN
        RAISE EXCEPTION 'Astound Broadband covers % tract(s), expected 25, the union of two filings of 15 sharing 5. A value of 30 means the filings were double counted and 15 means only one was read.', coalesce(got, -1);
    END IF;

    -- 6. proposed pairings ignored
    SELECT count(*) INTO got
    FROM overlap_pair_tmp_tbl WHERE ipapi_side = 'Ignore Me, Inc.';
    IF got <> 0 THEN
        RAISE EXCEPTION 'a proposed pairing produced % measured pair(s), expected 0. Only confirmed and llm are recorded decisions.', got;
    END IF;

    -- every brand that should have been measured was
    SELECT count(*) INTO got FROM overlap_size_tmp_tbl;
    IF got <> 8 THEN
        RAISE EXCEPTION '% brand(s) were measured, expected 8.', got;
    END IF;

    -- and the pair list is the five the fixture sets up
    SELECT count(*) INTO got FROM overlap_pair_tmp_tbl;
    IF got <> 5 THEN
        RAISE EXCEPTION '% brand pair(s) were measured, expected 5.', got;
    END IF;

    RAISE NOTICE 'all overlap assertions passed';
END
$assert$;

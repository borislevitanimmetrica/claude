-- alias_brand_assert.sql
--
-- Asserts what alias_brand_fixture.sql was built to produce. Run it after
-- alias_brand_fixture.sql and alias_brand_exists.sql in the same session.
-- Every check RAISES on failure; a pass prints one notice.

\timing off
\set ON_ERROR_STOP on

DO $assert$
DECLARE
    got bigint;
BEGIN
    -- the brand list must exclude the NULL brand name rather than carry it
    SELECT count(*) INTO got FROM bdc_any_brand_tmp_tbl;
    IF got <> 3 THEN
        RAISE EXCEPTION '% BDC brand name(s) collected, expected 3. A value of 4 means the NULL brand was counted.', got;
    END IF;

    -- Starry files wireless only, so it must be absent from the wireline list
    SELECT count(*) INTO got
    FROM bdc_wireline_brand_tmp_tbl WHERE brand_name = 'Starry Inc';
    IF got <> 0 THEN
        RAISE EXCEPTION 'Starry Inc appears in the wireline brand list with % row(s), expected 0. The technology filter is admitting fixed wireless.', got;
    END IF;

    -- but it IS a BDC brand, so it must not be reported as absent
    SELECT count(*) INTO got
    FROM bdc_any_brand_tmp_tbl WHERE brand_name = 'Starry Inc';
    IF got <> 1 THEN
        RAISE EXCEPTION 'Starry Inc is missing from the BDC brand list. A brand that files only wireless must read as no-wireline, never as absent, because absent means the string is wrong.';
    END IF;

    -- only confirmed and llm sides are considered
    SELECT count(*) INTO got FROM alias_side_tmp_tbl;
    IF got <> 4 THEN
        RAISE EXCEPTION '% alias side(s) collected, expected 4. A value of 5 means the proposed pairing was included.', got;
    END IF;
    SELECT count(*) INTO got
    FROM alias_side_tmp_tbl WHERE bdc_side = 'Ghost Brand';
    IF got <> 0 THEN
        RAISE EXCEPTION 'the proposed pairing''s brand was collected. Only confirmed and llm are recorded decisions.';
    END IF;

    -- the two absent names
    SELECT count(*) INTO got
    FROM alias_side_tmp_tbl s
    LEFT JOIN bdc_any_brand_tmp_tbl b ON b.brand_name = s.bdc_side
    WHERE b.brand_name IS NULL;
    IF got <> 2 THEN
        RAISE EXCEPTION '% absent brand name(s), expected 2, being Mediacom and Xtream.', got;
    END IF;

    -- Mediacom must find its near miss, which is the whole point of that
    -- column: it turns a dead pairing into a one-string fix
    SELECT count(DISTINCT w.brand_name) INTO got
    FROM bdc_wireline_brand_tmp_tbl w
    WHERE lower(w.brand_name) LIKE '%mediacom%';
    IF got <> 1 THEN
        RAISE EXCEPTION 'the near miss search found % candidate(s) for Mediacom, expected 1, being Mediacom Cable.', got;
    END IF;

    -- Xtream must find none, so a blank is reported rather than a wrong lead
    SELECT count(DISTINCT w.brand_name) INTO got
    FROM bdc_wireline_brand_tmp_tbl w
    WHERE lower(w.brand_name) LIKE '%xtream%';
    IF got <> 0 THEN
        RAISE EXCEPTION 'the near miss search found % candidate(s) for Xtream, expected 0.', got;
    END IF;

    -- Grande is the one healthy case
    SELECT count(*) INTO got
    FROM bdc_wireline_brand_tmp_tbl WHERE brand_name = 'Grande';
    IF got <> 1 THEN
        RAISE EXCEPTION 'Grande is not in the wireline brand list, so the healthy case is not being detected.';
    END IF;

    RAISE NOTICE 'all alias brand assertions passed';
END
$assert$;

-- zip_building_knowledge.sql
--
-- Single-building ZIPs that are on NO TIGER/Line 2025 address range and
-- have NO 2020 ZCTA, so neither Census test in step6_ip_node.sql finds them.
-- boris 2026-12-04: "Use your own knowledge or USPS or Census Bureau
-- information to identify ZIPs for single buildings and include them."
--
-- Each row is KIRO KNOWLEDGE, not a USPS record: no free USPS list of ZIP
-- types exists. A row is listed only when two things agree:
--   1. I know it as a Manhattan unique ZIP of the 101xx and 102xx series,
--      which USPS gives to single office buildings. The other members of
--      the series checked on 2026-12-04, 10118 to 10123, 10166, 10178,
--      10281 and 10285, ARE on TIGER ranges of their buildings, so the
--      series is what the Census finds where it finds it.
--   2. The Census ZIP Code Business Patterns 2023 (zbp23totals) counts
--      establishments at it, the evidence column.
-- I do not give a street address where I am not sure of one. 10270 is in
-- the series but has no ZBP establishments, so it is left out.
--
-- Add a row only with its evidence. Read by step6_ip_node.sql with an
-- include, into a temporary table.

CREATE TEMP TABLE zip_building_knowledge_tmp (
    zip      text PRIMARY KEY CHECK (zip ~ '^[0-9]{5}$'),
    evidence text NOT NULL);

INSERT INTO zip_building_knowledge_tmp VALUES
 ('10151', 'Manhattan unique building ZIP; ZBP 2023: 68 establishments, 857 employees'),
 ('10155', 'Manhattan unique building ZIP; ZBP 2023: 111 establishments, 980 employees'),
 ('10175', 'Manhattan unique building ZIP; ZBP 2023: 87 establishments, 2039 employees'),
 ('10176', 'Manhattan unique building ZIP; ZBP 2023: 80 establishments, 1298 employees'),
 ('10179', 'Manhattan unique building ZIP, 383 Madison Avenue; ZBP 2023: 14 establishments, 4049 employees'),
 ('10286', 'Manhattan unique building ZIP; ZBP 2023: 28 establishments, 5288 employees');

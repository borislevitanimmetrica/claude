-- ===========================================================================
-- asn_measured_rulings.sql
--
-- Per-ASN rulings that Boris made conditional on a measurement, applied
-- once the measurement settled the condition.
--
-- AS396982 -> not_a_carrier.
--   Boris: "Sample several random IPs from it. If located at Google Cloud
--   datacentre, it's Google Cloud, out of scope. If scattered, it's
--   retail-customer-serving Google Fiber, keep."
--   Measured by Kiro in the sandbox. RIPEstat names the holder
--   GOOGLE-CLOUD-PLATFORM - Google LLC and lists 3,573 IPv4 prefixes. One
--   random address from each of 100 randomly chosen prefixes, seed 396982,
--   sent to the ip-api.com batch endpoint: 99 of 100 flagged hosting, org
--   Google Cloud followed by a region for most, 56 in the US, and those at
--   Council Bluffs IA 21, Mountain View CA 9, North Charleston SC 5,
--   The Dalles OR 4, Washington DC 4, and single digits at Tulsa, Santa
--   Clara, Las Vegas, Salt Lake City and others. Council Bluffs, The Dalles
--   and the Charleston area are Google datacentre sites. Not scattered over
--   retail customers, so the condition for out of scope is met. Google
--   Fiber itself is AS16591, GOOGLE-FIBER - Google Fiber Inc. in RIPEstat,
--   and is not touched here.
--   It had reached the brand Google Fiber because ip-api names the holder
--   Google LLC, and the pairing Google LLC to Google Fiber is accepted.
--   THE ONE ADDRESS NOT FLAGGED HOSTING. boris 2026-12-04: "Hosting nodes
--   are out of scope. The one node that isn't hosting is in scope unless
--   you can show otherwise." It was 129.77.5.242, ip-api isp Salesforce,
--   org Salesforce, Inc., San Francisco 94105. Shown otherwise, measured
--   2026-12-04: ARIN RDAP names its net NET-129-77-4-0-1, HF-GCP-BYOIP,
--   registrant Salesforce, Inc., 415 Mission Street, San Francisco 94105,
--   which is the ZIP ip-api gives; its reverse DNS is
--   smtp-19.messaging.gcp-test1-uscentral1.pc-gcp.mta.salesforce.com, a
--   Salesforce mail server in the Google Cloud region us-central1; and
--   RIPEstat shows the /24 announced only by AS396982 since 2026-01-19. It
--   is a hosted server whose ip-api location is its owner's head office.
--
-- THE OTHER ASNs MAPPED TO GOOGLE FIBER, boris 2026-12-04: hosting is out
-- of scope. The run of 2026-12-04 printed 15 more ASNs mapped to Google
-- Fiber, all by the same Google LLC pairing. Each was sampled the same
-- way, one random address from each of up to 100 random announced IPv4
-- prefixes, seeded by the ASN, sent to ip-api.com with the hosting field:
--   AS16591  GOOGLE-FIBER        98 of 100 NOT hosting, isp Google Fiber Inc.
--                                100 of 100, Kansas City, Austin, Salt Lake
--                                City, Raleigh and other Fiber cities. KEPT.
--   hosting, out of scope:
--   AS15169  GOOGLE              91 of 100 hosting; the rest Menlo Security,
--                                Arista and Google Cloud tenants, most abroad
--   AS16550  GOOGLE-PRIVATE-CLOUD 5 of 5 hosting
--   AS19527  GOOGLE-2            64 of 100 hosting; the rest Menlo Security,
--                                Arista and VMware tenants, most abroad
--   AS32381  GOOGLE CLOUD NETWORKING 3 of 3 hosting
--   AS36040  YOUTUBE             58 of 85 hosting; the rest are in Comcast
--                                registered space, org Comcast
--   AS396178 G-CLOUD-AGENT-TRAFFIC 3 of 3 hosting
--   not hosting, and shown not to be Google Fiber retail: ip-api isp is
--   Google LLC, never Google Fiber Inc., and the addresses sit at Google
--   offices, many abroad where Google Fiber sells nothing; an enterprise
--   at its own premises, as in boris's Apple and Microsoft rulings:
--   AS36383  GEN-AS1             21 of 21 not hosting; Mountain View, Dublin,
--                                Sao Paulo, Bengaluru
--   AS36384  GOOGLE-IT           2 of 2; Mountain View, Auckland
--   AS36411  GEN-AS2             31 of 32; Mountain View, Washington, Sydney
--   AS395973 GOOGLE-2            2 of 2; New York, Washington
--   AS36492  GOOGLEWIFI          18 of 24 not hosting, all 24 at one point,
--                                Mountain View 94043
--   AS394089 GCP-ENTERPRISE-USER-TRAFFIC 78 of 100 not hosting, but org
--                                Palo Alto Networks 98 of 100 at cloud
--                                points worldwide: a security vendor's
--                                cloud egress, not a retail carrier
--   no IPv4 announced on 2026-12-04, so nothing to sample, and named for
--   Google internal use: AS33715 GOOGLE-THREAT-INTELLIGENCE, AS36385
--   GOOGLE-IT.
--
-- WHAT IT DELETES
--   The decision = 'brand' rows of the ASNs ruled here, and nothing else.
--   Each is copied first to asn_measured_ruling_removed_tbl, which this
--   file creates once and never drops or empties, so the rows can be put
--   back by hand. Rows of any other ASN are unreachable: every DELETE is
--   restricted to the ASNs in the seed below, and the count of rows of
--   other ASNs is asserted unchanged, rolling back if it moved.
--
-- IT IS SAFE TO RUN AGAIN. A second run finds no brand row to remove and
-- the ruling already present, and changes nothing.
--
-- AFTER IT. The map feeds carrier_node_inputs.sql and step6_ip_node.sql,
-- so rerun the chain from the merge. rerun_from_operator.sh runs this file
-- first and then the chain.
--
-- psql -X -f /home/boris/geo/src/claude/geo/carrier_nodes/asn_measured_rulings.sql
-- ===========================================================================

\set ON_ERROR_STOP on

DO $precheck$
DECLARE missing text;
BEGIN
    SELECT string_agg(v.c, ', ') INTO missing
    FROM (VALUES ('asn'), ('decision'), ('bdc_brand_name'), ('bdc_provider_id'), ('note')) AS v(c)
    WHERE NOT EXISTS (SELECT 1 FROM information_schema.columns i
                      WHERE i.table_schema = current_schema()
                        AND i.table_name = 'asn_bdc_brand_map_tbl' AND i.column_name = v.c);
    IF missing IS NOT NULL THEN
        RAISE EXCEPTION 'asn_bdc_brand_map_tbl is missing or lacks the columns %. Nothing was changed.', missing;
    END IF;
    IF to_regclass('asn_measured_ruling_removed_tbl') IS NOT NULL
       AND coalesce(obj_description(to_regclass('asn_measured_ruling_removed_tbl'), 'pg_class'), '')
           NOT LIKE '%Built by asn_measured_rulings.sql.%' THEN
        RAISE EXCEPTION 'asn_measured_ruling_removed_tbl exists and was not built by asn_measured_rulings.sql. NOTHING WAS CHANGED.';
    END IF;
    RAISE NOTICE 'precheck passed';
END
$precheck$;

CREATE TABLE IF NOT EXISTS asn_measured_ruling_removed_tbl (
    asn             bigint NOT NULL,
    decision        text   NOT NULL,
    bdc_brand_name  text,
    bdc_provider_id integer,
    note            text,
    ruling          text   NOT NULL,
    removed_at      timestamptz NOT NULL DEFAULT now());
COMMENT ON TABLE asn_measured_ruling_removed_tbl IS
'Rows of asn_bdc_brand_map_tbl removed by a measured ruling, kept so they can be restored by hand. Never dropped or emptied. Built by asn_measured_rulings.sql.';

CREATE TEMP TABLE measured_ruling_seed_tmp (
    asn      bigint PRIMARY KEY,
    decision text   NOT NULL CHECK (decision IN ('not_a_carrier', 'out_of_scope')),
    note     text   NOT NULL);
INSERT INTO measured_ruling_seed_tmp VALUES
 (396982, 'not_a_carrier',
  'Boris: out of scope if its addresses sit at Google Cloud datacentres. Measured: 100 random addresses from 100 random prefixes, ip-api 99 hosting, US points at Council Bluffs, The Dalles, North Charleston and Mountain View; the one not hosting is a Salesforce mail server in Google Cloud us-central1 by ARIN and reverse DNS. Google Cloud, not Google Fiber, which is AS16591.'),
 (15169,  'not_a_carrier', 'Boris 2026-12-04: hosting is out of scope. Measured: 91 of 100 sampled addresses ip-api hosting. Not Google Fiber.'),
 (16550,  'not_a_carrier', 'Boris 2026-12-04: hosting is out of scope. Measured: 5 of 5 hosting, GOOGLE-PRIVATE-CLOUD.'),
 (19527,  'not_a_carrier', 'Boris 2026-12-04: hosting is out of scope. Measured: 64 of 100 hosting, the rest cloud tenants, most abroad.'),
 (32381,  'not_a_carrier', 'Boris 2026-12-04: hosting is out of scope. Measured: 3 of 3 hosting, GOOGLE CLOUD NETWORKING.'),
 (36040,  'not_a_carrier', 'Boris 2026-12-04: hosting is out of scope. Measured: 58 of 85 hosting, YOUTUBE; the rest in Comcast space.'),
 (396178, 'not_a_carrier', 'Boris 2026-12-04: hosting is out of scope. Measured: 3 of 3 hosting, G-CLOUD-AGENT-TRAFFIC.'),
 (36383,  'not_a_carrier', 'Not hosting but not Google Fiber: isp Google LLC 21 of 21, Google offices in Mountain View, Dublin, Sao Paulo, Bengaluru. Enterprise at its own premises.'),
 (36384,  'not_a_carrier', 'Not hosting but not Google Fiber: GOOGLE-IT, isp Google LLC, Mountain View and Auckland. Enterprise at its own premises.'),
 (36411,  'not_a_carrier', 'Not hosting but not Google Fiber: GEN-AS2, isp Google LLC 32 of 32, Mountain View, Washington, Sydney. Enterprise at its own premises.'),
 (395973, 'not_a_carrier', 'Not hosting but not Google Fiber: GOOGLE-2, isp Google LLC, New York and Washington. Enterprise at its own premises.'),
 (36492,  'not_a_carrier', 'Not Google Fiber: GOOGLEWIFI, isp Google, LLC, all 24 sampled at one point in Mountain View 94043.'),
 (394089, 'not_a_carrier', 'Not a retail carrier: GCP-ENTERPRISE-USER-TRAFFIC, org Palo Alto Networks 98 of 100, cloud points worldwide.'),
 (33715,  'not_a_carrier', 'No IPv4 announced on 2026-12-04; GOOGLE-THREAT-INTELLIGENCE, Google internal. Not Google Fiber.'),
 (36385,  'not_a_carrier', 'No IPv4 announced on 2026-12-04; GOOGLE-IT, Google internal. Not Google Fiber.');

\echo
\echo The ASNs ruled here, as the map holds them BEFORE this file.
\echo
SELECT m.asn, m.decision, m.bdc_brand_name, m.bdc_provider_id
FROM asn_bdc_brand_map_tbl m
JOIN measured_ruling_seed_tmp s ON s.asn = m.asn
ORDER BY m.asn, m.decision, m.bdc_brand_name;

BEGIN;
CREATE TEMP TABLE measured_other_before_tmp AS
SELECT count(*) AS n FROM asn_bdc_brand_map_tbl
WHERE asn NOT IN (SELECT asn FROM measured_ruling_seed_tmp);

INSERT INTO asn_measured_ruling_removed_tbl (asn, decision, bdc_brand_name, bdc_provider_id, note, ruling)
SELECT m.asn, m.decision, m.bdc_brand_name, m.bdc_provider_id, m.note, s.decision || ': ' || s.note
FROM asn_bdc_brand_map_tbl m
JOIN measured_ruling_seed_tmp s ON s.asn = m.asn
WHERE m.decision = 'brand';

DELETE FROM asn_bdc_brand_map_tbl m
USING measured_ruling_seed_tmp s
WHERE s.asn = m.asn AND m.decision = 'brand';

INSERT INTO asn_bdc_brand_map_tbl (asn, decision, bdc_brand_name, bdc_provider_id, note)
SELECT s.asn, s.decision, NULL, NULL, s.note
FROM measured_ruling_seed_tmp s
WHERE NOT EXISTS (SELECT 1 FROM asn_bdc_brand_map_tbl m
                  WHERE m.asn = s.asn AND m.decision = s.decision);

DO $assert$
DECLARE
    before_n bigint;
    after_n  bigint;
    wrong    text;
BEGIN
    SELECT n INTO before_n FROM measured_other_before_tmp;
    SELECT count(*) INTO after_n FROM asn_bdc_brand_map_tbl
    WHERE asn NOT IN (SELECT asn FROM measured_ruling_seed_tmp);
    IF after_n <> before_n THEN
        RAISE EXCEPTION 'rows of other ASNs moved, % before and % after. Rolled back, nothing was changed.', before_n, after_n;
    END IF;
    SELECT string_agg('AS' || s.asn, ', ') INTO wrong
    FROM measured_ruling_seed_tmp s
    WHERE EXISTS (SELECT 1 FROM asn_bdc_brand_map_tbl m WHERE m.asn = s.asn AND m.decision = 'brand')
       OR NOT EXISTS (SELECT 1 FROM asn_bdc_brand_map_tbl m WHERE m.asn = s.asn AND m.decision = s.decision);
    IF wrong IS NOT NULL THEN
        RAISE EXCEPTION 'the ruling did not take for %. Rolled back, nothing was changed.', wrong;
    END IF;
    RAISE NOTICE 'measured rulings written; % rows of other ASNs untouched', after_n;
END
$assert$;
COMMIT;

\echo
\echo The same ASNs AFTER this file.
\echo
SELECT m.asn, m.decision, m.bdc_brand_name, m.bdc_provider_id
FROM asn_bdc_brand_map_tbl m
JOIN measured_ruling_seed_tmp s ON s.asn = m.asn
ORDER BY m.asn, m.decision, m.bdc_brand_name;

\echo
\echo Every row ever removed by this file, which is where to restore from.
\echo
SELECT asn, decision, bdc_brand_name, bdc_provider_id, ruling IS NOT NULL AS has_ruling, removed_at
FROM asn_measured_ruling_removed_tbl ORDER BY removed_at, asn, bdc_brand_name;

\echo
\echo Every other ASN still mapped to the brand any ruled ASN held, so the
\echo same Google LLC pairing can be checked on them one by one.
\echo
SELECT m.asn, m.bdc_brand_name, m.bdc_provider_id
FROM asn_bdc_brand_map_tbl m
WHERE m.decision = 'brand'
  AND m.bdc_brand_name IN (SELECT bdc_brand_name FROM asn_measured_ruling_removed_tbl WHERE bdc_brand_name IS NOT NULL)
ORDER BY m.asn, m.bdc_brand_name;

\echo
\echo ASN MEASURED RULINGS DONE

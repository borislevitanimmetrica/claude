-- validation_schema.sql
--
-- A MINIMAL FIXTURE, NOT A SCHEMA REPLICA. Creates empty tables carrying only
-- the columns the analysis SQL in this repo actually references, so those
-- files can be EXECUTED before being sent to Boris.
--
-- WHY THIS EXISTS
--
-- On 2026-11-10 I shipped institution_reconciliation.sql with a plain SQL
-- error: a CASE referencing a bare category column while the GROUP BY used the
-- coalesced expression. PostgreSQL rejected the first statement outright,
-- tmp_recon was never created, and every one of the seven later sections then
-- failed on a missing relation. Boris ran it and got nothing but errors.
--
-- Reading carefully is not a sufficient control for that. Executing is. With
-- empty tables a query is still fully parsed, name-resolved and planned, so
-- this catches:
--
--   - GROUP BY and aggregate violations, which is what got through
--   - misspelled or nonexistent columns, the recurring failure the standing
--     orders were written about
--   - misspelled tables, bad casts, type mismatches, invalid psql
--     meta-commands
--
-- It does NOT catch: wrong results, wrong denominators, or slow plans. Row
-- counts are all zero, so EXPLAIN costs here mean nothing about production.
-- The four-hour section 3 of rdap_filler_allocations.sql would NOT have been
-- caught by this.
--
-- WHAT IS AND IS NOT FAITHFUL
--
-- landmarks_usa and rdap_registrant_tbl are created from the REAL DDL in this
-- repo by run_sql_validation.sh, which strips only the TABLESPACE clause. They
-- are faithful.
--
-- The tables below are STUBS. Column names and types are taken from
-- information_schema output Boris has actually run, where I have it:
--
--   zip_adjacency    VERIFIED 2026-11-10: zip_a and zip_b character varying,
--                    distance_km numeric, created_at timestamptz.
--   isp_names        VERIFIED: one column, name.
--   provider_names   VERIFIED: one column, name.
--
-- For these two I have only a column COUNT and the handful of names our SQL
-- touches, so the stub is deliberately incomplete and is NOT evidence about
-- the real table:
--
--   ip2city_dbiplite_tbl   17 columns in production. The 17 below are
--                          apply_splits insertColumns, which matches that
--                          count, but I have NOT seen information_schema for
--                          this table and the match could be coincidence.
--   geo_exclusions         6 columns in production. Only prefix and active are
--                          verified, from the SQL that reads them. The rest
--                          here are invented placeholders so the row is
--                          creatable and MUST NOT be cited as real.
--   rdap_fill_cand_tbl     8 columns in production. Only network,
--                          prefix_width, covered and covered_at are verified.

CREATE TABLE IF NOT EXISTS isp_names (name text NOT NULL);

CREATE TABLE IF NOT EXISTS provider_names (name text NOT NULL);

CREATE TABLE IF NOT EXISTS zip_adjacency (
    zip_a       character varying,
    zip_b       character varying,
    distance_km numeric,
    created_at  timestamptz
);

-- STUB. See the header: column list is apply_splits insertColumns, not
-- information_schema.
CREATE TABLE IF NOT EXISTS ip2city_dbiplite_tbl (
    network              cidr,
    continent_code       text,
    continent_geoname_id bigint,
    continent_names      jsonb,
    country_geoname_id   bigint,
    country_iso_code     text,
    country_is_in_eu     boolean,
    country_names        jsonb,
    city_names           jsonb,
    latitude             float8,
    longitude            float8,
    subdivisions_names   jsonb,
    start_ip             inet,
    end_ip               inet,
    city                 text,
    state                text,
    source               text
);

-- STUB with invented placeholder columns beyond prefix and active.
CREATE TABLE IF NOT EXISTS geo_exclusions (
    id       bigserial PRIMARY KEY,
    prefix   cidr,
    active   boolean NOT NULL DEFAULT true,
    reason   text,
    note     text,
    added_at timestamptz NOT NULL DEFAULT now()
);

-- STUB beyond the four verified columns.
CREATE TABLE IF NOT EXISTS rdap_fill_cand_tbl (
    network      cidr,
    prefix_width int,
    covered      boolean,
    covered_at   timestamptz
);

-- Built by node_fanout.sql as CREATE TABLE AS, so there is no declared DDL to
-- copy. Columns and types here are read off that SELECT list, verified
-- 2026-11-12: ip_address from cl.grp::inet, zips_at_address and
-- clusters_at_address from integer counts, too_wide boolean, places from
-- count(*), registrant from min(registrant_1), verdict from a CASE over text
-- literals.
CREATE TABLE IF NOT EXISTS address_hosting_tbl (
    ip_address          inet,
    zips_at_address     int,
    clusters_at_address int,
    too_wide            boolean,
    places              bigint,
    registrant          text,
    verdict             text
);

-- Referenced by apply_splits loadParents. Stub.
CREATE TABLE IF NOT EXISTS ip2city_dbiplite_probe_tbl (
    network cidr,
    ran_at  timestamptz,
    isp     text,
    org     text
);

-- Referenced by the demand-side forensics files. Stub, columns from the
-- section 1 information_schema dump those files printed.
CREATE TABLE IF NOT EXISTS ip2city_dbiplite_traceroute_tbl (
    network           cidr,
    probe_method      text,
    hop_count         int,
    last_hop_ip       inet,
    last_hop_hostname text,
    last_hop_number   int,
    city              text,
    zip               text,
    isp               text,
    ran_at            timestamptz
);


-- Added 2026-11-17 for geo/carrier_nodes/carrier_crosswalk.sql. The ip-api
-- probe table's isp, org and "as" columns were absent from this fixture, so
-- the crosswalk file failed validation on a fixture gap rather than on a
-- real defect. Names taken from the UPDATE in
-- geo/check_geo_ip-api/cmd/main.go and STILL UNVERIFIED against the
-- deployed table, which is why the crosswalk file checks them at runtime
-- instead of trusting this.
ALTER TABLE ip2city_dbiplite_probe_tbl
    ADD COLUMN IF NOT EXISTS isp  text,
    ADD COLUMN IF NOT EXISTS org  text,
    ADD COLUMN IF NOT EXISTS "as" text;


-- ===========================================================================
-- CARRIER NODES AND BDC. Added 2026-11-29.
--
-- WHY. This file covered only the landmarks work, so every carrier_nodes
-- script failed here on a missing relation, and the consequence was that I
-- stopped running the validator on the work I was actually doing. Boris:
-- "What frustrates me is that you do not review your code for bugs, which
-- are extremely frequent." The validator existed and did not cover the code,
-- which is the same thing as not having one.
--
-- Every column name and type below is taken from this repo's own DDL, not
-- from recollection. Sources: osm_exchange_ingest.sql, carrier_asn_match.sql,
-- carrier_trademark.sql, tech_serves.sql, step4_tract_site.sql,
-- step4_tech.sql, provider_brand_footprint.sql, coverage_holes.py and
-- geo/fcc_bdc/schema_v2.sql.
--
-- Tables are EMPTY. That proves parsing, column resolution, grouping rules
-- and types. It proves nothing about results or speed.
-- ===========================================================================
-- Stub schema for semantically validating osm_fill_holes.sql.
-- Column names and types are taken from the repo's own DDL, not from memory.
-- Tables are empty: parse analysis still checks column existence, DISTINCT
-- and ORDER BY rules, grouping rules and types, which is the bug class here.

CREATE OR REPLACE FUNCTION carrier_name_compact(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT nullif(regexp_replace(lower(coalesce(t, '')), '[^a-z0-9]', '', 'g'), '')
$$;

CREATE OR REPLACE FUNCTION carrier_name_padded(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
  SELECT ' ' || regexp_replace(lower(coalesce(t, '')), '[^a-z0-9]+', ' ', 'g')
         || ' '
$$;

CREATE OR REPLACE FUNCTION carrier_family_of(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT NULL::text $$;

CREATE TABLE osm_exchange_stage_tbl (
    osm_id   text,
    lon      double precision,
    lat      double precision,
    operator text,
    name     text,
    ref      text,
    telecom  text,
    building text);

CREATE TABLE osm_name_key_tbl (
    osm_id   text,
    side     text,
    raw_text text,
    name_key text,
    family   text);

CREATE TABLE brand_family_key_tbl (
    provider_id integer,
    brand_name  text,
    brand_key   text,
    family      text);

CREATE TABLE osm_site_config_tbl (
    setting text PRIMARY KEY,
    value   text NOT NULL,
    note    text NOT NULL);

CREATE TABLE carrier_alias_tbl (
    ipapi_side text NOT NULL,
    bdc_side   text NOT NULL,
    ipapi_key  text NOT NULL,
    bdc_key    text NOT NULL,
    status     text NOT NULL CHECK (status IN ('confirmed', 'proposed', 'llm')),
    note       text,
    ruled_at   timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (ipapi_key, bdc_key));

CREATE TABLE bdc_carrier_tbl (
    carrier_key serial PRIMARY KEY,
    frn         text,
    provider_id integer,
    brand_name  text,
    UNIQUE (frn, provider_id, brand_name));

CREATE TABLE provider_brand_tract_tech_tbl (
    provider_id integer,
    brand_name  text,
    technology  smallint,
    tract_geoid text);

CREATE TABLE brand_tech_tbl (
    provider_id integer,
    brand_name  text,
    technology  smallint);

CREATE TABLE carrier_tract_tbl (
    provider_id integer,
    technology  smallint,
    tract_geoid text);

CREATE TABLE census_tract_tbl (
    tract_geoid  text PRIMARY KEY,
    county_geoid text NOT NULL,
    state_usps   text NOT NULL,
    aland_sqmi   double precision,
    lat          double precision,
    lon          double precision);

CREATE TABLE provider_tech_site_tbl (
    site_key         bigint,
    provider_id      integer,
    brand_name       text,
    technology       smallint,
    tech_basis       text,
    city             text,
    region           text,
    lat              double precision,
    lon              double precision,
    nodes_aggregated integer);

CREATE TABLE step4_tech_tbl (
    provider_id     integer,
    technology      smallint,
    tract_geoid     text,
    state_usps      text,
    site_key        bigint,
    brand_name      text,
    site_city       text,
    site_nodes      integer,
    nearest_km      double precision,
    second_site_key bigint,
    second_km       double precision);

-- Columns taken from the only two referenced in osm_fill_holes.sql:270-272.
CREATE TABLE carrier_brand_scope_tbl (
    brand_name text,
    in_scope   boolean);

CREATE TABLE bdc_source_file_tbl (
    source_file_id smallint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
    source_file    text        NOT NULL UNIQUE,
    loaded_at      timestamptz NOT NULL DEFAULT now(),
    row_count      bigint);

CREATE TABLE bdc_availability_tbl (
    source_file_id smallint,
    carrier_key    integer,
    location_id    bigint,
    technology     smallint,
    max_advertised_download_speed integer,
    max_advertised_upload_speed   integer,
    low_latency                   smallint,
    business_residential_code     text,
    state_usps     text,
    block_geoid    text NOT NULL,
    h3_res8_id     text,
    tract_geoid    text GENERATED ALWAYS AS (left(block_geoid, 11)) STORED);

-- node_ip is inet, as on boris's database: verified 2026-12-01 from the
-- error "operator does not exist: inet = text" on
-- headend_node_device_tbl.node_ip, which carrier_node_inputs.sql copies
-- from this column. It was text here, so the gate could not catch that.
CREATE TABLE node_asn_wide_tbl (
    node_ip        inet,
    lat            double precision,
    lon            double precision,
    city           text,
    region_eff     text,
    grade          text,
    precision_band text,
    origin_asn     bigint);

CREATE TABLE asn_bdc_brand_map_tbl (
    asn              bigint,
    decision         text,
    bdc_provider_id  integer,
    bdc_brand_name   text);

-- BASELINE SEED, not DDL. One census tract per state that any carrier
-- scope ruling names. carrier_footprint_extension.sql BLOCKS when a
-- scope state is absent from census_tract_tbl, which is a guard against
-- my mistyping a state code against the real data. The validator has to
-- satisfy that guard rather than the guard being weakened to suit the
-- validator, so the states live here.
INSERT INTO census_tract_tbl
       (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon)
VALUES ('88001999999', '88001', 'AL', 1.0, 38.0, -98.0),
 ('88002999999', '88002', 'AZ', 1.0, 38.0, -98.0),
 ('88003999999', '88003', 'AR', 1.0, 38.0, -98.0),
 ('88004999999', '88004', 'CA', 1.0, 38.0, -98.0),
 ('88005999999', '88005', 'CO', 1.0, 38.0, -98.0),
 ('88006999999', '88006', 'FL', 1.0, 38.0, -98.0),
 ('88007999999', '88007', 'GA', 1.0, 38.0, -98.0),
 ('88008999999', '88008', 'ID', 1.0, 38.0, -98.0),
 ('88009999999', '88009', 'IL', 1.0, 38.0, -98.0),
 ('88010999999', '88010', 'IN', 1.0, 38.0, -98.0),
 ('88011999999', '88011', 'IA', 1.0, 38.0, -98.0),
 ('88012999999', '88012', 'KS', 1.0, 38.0, -98.0),
 ('88013999999', '88013', 'KY', 1.0, 38.0, -98.0),
 ('88014999999', '88014', 'LA', 1.0, 38.0, -98.0),
 ('88015999999', '88015', 'MI', 1.0, 38.0, -98.0),
 ('88016999999', '88016', 'MN', 1.0, 38.0, -98.0),
 ('88017999999', '88017', 'MS', 1.0, 38.0, -98.0),
 ('88018999999', '88018', 'MO', 1.0, 38.0, -98.0),
 ('88019999999', '88019', 'NE', 1.0, 38.0, -98.0),
 ('88020999999', '88020', 'NV', 1.0, 38.0, -98.0),
 ('88021999999', '88021', 'NM', 1.0, 38.0, -98.0),
 ('88022999999', '88022', 'NC', 1.0, 38.0, -98.0),
 ('88023999999', '88023', 'OH', 1.0, 38.0, -98.0),
 ('88024999999', '88024', 'OK', 1.0, 38.0, -98.0),
 ('88025999999', '88025', 'OR', 1.0, 38.0, -98.0),
 ('88026999999', '88026', 'PA', 1.0, 38.0, -98.0),
 ('88027999999', '88027', 'SC', 1.0, 38.0, -98.0),
 ('88028999999', '88028', 'TN', 1.0, 38.0, -98.0),
 ('88029999999', '88029', 'TX', 1.0, 38.0, -98.0),
 ('88030999999', '88030', 'UT', 1.0, 38.0, -98.0),
 ('88031999999', '88031', 'WA', 1.0, 38.0, -98.0),
 ('88032999999', '88032', 'WI', 1.0, 38.0, -98.0),
 ('88033999999', '88033', 'MT', 1.0, 38.0, -98.0),
 ('88034999999', '88034', 'WY', 1.0, 38.0, -98.0),
 ('88035999999', '88035', 'ND', 1.0, 38.0, -98.0),
 ('88036999999', '88036', 'SD', 1.0, 38.0, -98.0),
 ('88037999999', '88037', 'VA', 1.0, 38.0, -98.0)
ON CONFLICT (tract_geoid) DO NOTHING;

-- From geo/carrier_nodes/carrier_trademark.sql. Read by the trademark arm of
-- osm_carrier_tbl and by the registrant scoring in carrier_asn_match.sql.
CREATE TABLE IF NOT EXISTS carrier_trademark_tbl (
    mark           text PRIMARY KEY,
    bdc_brand_name text,
    note           text NOT NULL,
    ruled_at       timestamptz NOT NULL DEFAULT now());

-- Pipeline OUTPUT tables, added so step 5 can be tested without running the
-- whole upstream pipeline first. Column names and order taken from the
-- CREATE TABLE AS select lists in geo/carrier_nodes/osm_fill_holes.sql.
-- osm_fill_holes.sql drops and recreates both, so these definitions only ever
-- serve a fixture.
CREATE TABLE IF NOT EXISTS provider_tech_site_osm_tbl (
    site_key         bigint,
    provider_id      integer,
    brand_name       text,
    technology       smallint,
    tech_basis       text,
    source           text,
    osm_id           text,
    city             text,
    region           text,
    lat              double precision,
    lon              double precision,
    nodes_aggregated integer);

CREATE TABLE IF NOT EXISTS step4_osm_tbl (
    provider_id      integer,
    technology       smallint,
    tract_geoid      text,
    state_usps       text,
    footprint_source text,
    site_key         bigint,
    site_source      text,
    nearest_km       double precision,
    second_site_key  bigint,
    second_km        double precision);

-- From geo/carrier_nodes/block_zip_load.sql. Needed by connecticut_fix.sql,
-- which reports which tract vintage the ZIP path carries.
CREATE TABLE IF NOT EXISTS block_zip_tbl (
    block_geoid   text,
    tract_geoid   text,
    zip           text,
    block_land_m2 bigint,
    part_land_m2  bigint);

-- brand_tech_tbl and carrier_tract_tbl are already above. Nothing further is
-- needed for the H3 coverage build: its own tables are created by the file,
-- and its index precondition is created by its fixture so the precheck that
-- requires it is exercised rather than bypassed.

-- The FCC earth station tables carrier_node_inputs.sql requires, empty, with
-- the comment fcc_earth_station_attr.py writes, so the merge suites run
-- without them; suite 12 builds them for real.
CREATE TABLE fcc_earth_station_site_tbl (
    site_id text PRIMARY KEY, applicant text NOT NULL, callsigns text NOT NULL, antennas integer NOT NULL,
    lat double precision NOT NULL, lon double precision NOT NULL, state text, zip text, site_text text,
    outcome text NOT NULL, filers_around text);
CREATE TABLE fcc_earth_station_attr_tbl (
    site_id text NOT NULL REFERENCES fcc_earth_station_site_tbl (site_id), provider_id integer NOT NULL,
    technology smallint NOT NULL, ring smallint NOT NULL, evidence text NOT NULL,
    PRIMARY KEY (site_id, provider_id, technology));
COMMENT ON TABLE fcc_earth_station_site_tbl IS 'validation baseline, empty. Built by fcc_earth_station_attr.py.';
COMMENT ON TABLE fcc_earth_station_attr_tbl IS 'validation baseline, empty. Built by fcc_earth_station_attr.py.';

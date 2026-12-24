#!/bin/sh
# run_pipeline_checks.sh - execute the ITDK-BDC pipeline against fixtures and
# assert the rulings still hold, before anything is pushed or Boris runs it.
#
# WHY THIS EXISTS
#
# Boris, 2026-11-29: "What frustrates me is that you do not review your code
# for bugs, which are extremely frequent." He was right, and the cause was not
# a missing tool. geo/sessions/check_sql.sh and geo/sessions/run_sql_validation.sh
# already existed, written by me in earlier sessions for this exact reason. Two
# things had happened:
#
#   1. validation_schema.sql covered only the landmarks tables, so every
#      carrier_nodes file failed the validator on a missing relation, and the
#      consequence was that I stopped running it on the work I was doing. A
#      validator that does not cover the code is the same as no validator.
#
#   2. run_sql_validation.sh runs each file INDEPENDENTLY against an empty
#      schema. That is right for standalone analysis files. It cannot check
#      this work, which is an ordered pipeline where each file builds what the
#      next one reads, and where the interesting failures are rulings being
#      silently reverted rather than SQL being malformed.
#
# In one session that gap let me ship: a DISTINCT with an ORDER BY not in the
# select list, an orphaned WITH that made a file unparseable, a safety check
# that reported 2,141 failures that did not exist, a bare apostrophe in \echo
# that truncated the output mid-sentence, and a sample taken with LIMIT and no
# ORDER BY whose numbers changed between runs. Every one of them is caught
# below in seconds.
#
# WHAT IT PROVES
#   Every file parses, and every column, table and type resolves.
#   The pipeline runs in order with each file seeing what the previous built.
#   Twenty three assertions over Boris's rulings still hold.
#   Each fixture gets a CLEAN database, so no file passes on another's state.
#
# WHAT IT DOES NOT PROVE
#   Nothing about results, row counts or speed on the real data. The fixtures
#   hold a handful of rows chosen to exercise decisions, not to resemble
#   production.
#
# USAGE, from the repository root:
#   PGVAL_HOME=/projects/sandbox/.pgval sh geo/carrier_nodes/run_pipeline_checks.sh
#
# Exit 0 means every suite passed. Non-zero means at least one failed, and the
# failure is printed. Contains no mid-line hash and no backslash escapes in
# emitted text.

set -u

PGVAL_HOME=${PGVAL_HOME:-/projects/sandbox/.pgval}
PGBIN="$PGVAL_HOME/pg/usr/bin"
PGSOCK="$PGVAL_HOME/sock"
PGUSER_V=${PGUSER_V:-pgval}
PGDB=osm_dedupe_test

export LD_LIBRARY_PATH="$PGVAL_HOME/pg/usr/lib64"

if [ ! -x "$PGBIN/psql" ]; then
    echo "No psql at $PGBIN. Set PGVAL_HOME to an extracted PostgreSQL."
    exit 1
fi

if ! "$PGBIN/pg_isready" -h "$PGSOCK" -U "$PGUSER_V" >/dev/null 2>&1; then
    mkdir -p "$PGVAL_HOME/data" "$PGSOCK"
    rm -f "$PGSOCK"/.s.PGSQL.* "$PGVAL_HOME/data/postmaster.pid"
    chown -R 65534:65534 "$PGVAL_HOME/data" "$PGSOCK" 2>/dev/null
    if [ ! -f "$PGVAL_HOME/data/PG_VERSION" ]; then
        setpriv --reuid=65534 --regid=65534 --clear-groups \
            env LD_LIBRARY_PATH="$LD_LIBRARY_PATH" \
            "$PGBIN/initdb" -D "$PGVAL_HOME/data" -U "$PGUSER_V" --auth=trust >/dev/null 2>&1
    fi
    setpriv --reuid=65534 --regid=65534 --clear-groups \
        env LD_LIBRARY_PATH="$LD_LIBRARY_PATH" \
        "$PGBIN/pg_ctl" -D "$PGVAL_HOME/data" -l "$PGVAL_HOME/data/server.log" \
        -o "-k $PGSOCK -h ''" -w start >/dev/null 2>&1
fi

if ! "$PGBIN/pg_isready" -h "$PGSOCK" -U "$PGUSER_V" >/dev/null 2>&1; then
    echo "Could not start the validation server. Last lines of its log:"
    tail -10 "$PGVAL_HOME/data/server.log" 2>/dev/null | sed 's/^/    /'
    exit 1
fi

P() { "$PGBIN/psql" -h "$PGSOCK" -U "$PGUSER_V" -d "$PGDB" -v ON_ERROR_STOP=1 -X "$@"; }
PQ() { "$PGBIN/psql" -h "$PGSOCK" -U "$PGUSER_V" -d postgres -q "$@"; }

status=0
log=$(mktemp)
# No check may reach the real Census geocoder: a port nothing listens on,
# unless a check names its own stand in. carrier_node_merge.py caches the
# states it finds here.
gate_tmp=$(mktemp -d)
export CENSUS_GEOCODER_URL=http://127.0.0.1:9 BUILDING_STATE_CSV="$gate_tmp/building_state.csv"
T0=$(date +%s)
lap() {
    echo "  (gate time so far $(($(date +%s) - T0))s)"
}

# FIXTURE TYPES. boris's run of 2026-12-05 stopped on inet = text because a
# fixture declared headend_node_excluded_tbl.node_ip inet where the merge
# makes it text. snap records the column types of every table now in the
# database, as made by a producer (a table comment naming "Built by" and not
# beginning "fixture") or by a fixture. At the end, a fixture column whose
# type differs from the type its producer gives the same column fails.
typelog=$(mktemp)
snap() {
    P -At -F '|' -c "SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod),
        CASE WHEN coalesce(obj_description(c.oid, 'pg_class'), '') LIKE '%Built by %'
              AND coalesce(obj_description(c.oid, 'pg_class'), '') !~* '^(fixture|synthetic)' THEN 'producer' ELSE 'fixture' END
        FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid
        WHERE c.relkind = 'r' AND c.relnamespace = 'public'::regnamespace AND a.attnum > 0 AND NOT a.attisdropped" >>"$typelog" 2>/dev/null
}

fresh_db() {
    snap
    PQ -c "DROP DATABASE IF EXISTS $PGDB" >/dev/null 2>&1
    PQ -c "CREATE DATABASE $PGDB" >/dev/null 2>&1
    P -q -f geo/sessions/validation_schema.sql >"$log" 2>&1
    if grep -qE '^psql:.*(ERROR|FATAL)' "$log"; then
        echo "FIXTURE FAILED loading validation_schema.sql:"
        grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -5 | sed 's/^/    /'
        return 1
    fi
    return 0
}

step() {
    label="$1"
    file="$2"
    P -f "$file" >"$log" 2>&1
    if grep -qE '^psql:.*(ERROR|FATAL)' "$log"; then
        echo "  FAIL $label"
        grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -5 | sed 's/^/        /'
        status=1
        return 1
    fi
    snap
    pass=$(grep -c 'NOTICE:.*assertions pass\|NOTICE:.*assertion passes' "$log")
    if [ "$pass" -gt 0 ]; then
        echo "  ok   $label"
        grep -oE 'NOTICE:.*assertions? pass(es)?' "$log" | sed 's/^/        /'
    else
        echo "  ok   $label"
    fi
    return 0
}

lap
echo "SUITE 1 of 16: the OSM extract dedupe"
if fresh_db; then
    step "fixture, eleven duplicate cases" geo/carrier_nodes/osm_dedupe_fixture.sql
    P -q -c "CREATE TABLE IF NOT EXISTS carrier_tract_ext_tbl AS SELECT provider_id, technology, tract_geoid, 'native'::text AS footprint_source FROM carrier_tract_tbl" >/dev/null 2>&1
    step "pipeline, osm_fill_holes.sql"  geo/carrier_nodes/osm_fill_holes.sql
    step "assertions, twelve dedupe outcomes" geo/carrier_nodes/osm_dedupe_assert.sql
else
    status=1
fi

echo
lap
echo "SUITE 2 of 16: the also-serves ruling and the appended footprint"
if fresh_db; then
    step "fixture, both carriers and a second brand" geo/carrier_nodes/osm_also_serves_fixture.sql
    step "extension, carrier_footprint_extension.sql" geo/carrier_nodes/carrier_footprint_extension.sql
    step "pipeline, osm_fill_holes.sql" geo/carrier_nodes/osm_fill_holes.sql
    step "pipeline AGAIN, to catch a non-idempotent insert" geo/carrier_nodes/osm_fill_holes.sql
    step "extension AGAIN" geo/carrier_nodes/carrier_footprint_extension.sql
    step "assertions, extension scope and service" geo/carrier_nodes/carrier_extension_assert.sql
    step "assertions, also-serves add not move" geo/carrier_nodes/osm_also_serves_assert.sql
    addrsrc=$(mktemp)
    { P -At -c "SELECT DISTINCT osm_id FROM osm_carrier_tbl ORDER BY 1"
      P -At -c "SELECT osm_id FROM osm_exchange_stage_tbl WHERE osm_id NOT IN (SELECT osm_id FROM osm_carrier_tbl) ORDER BY 1"
    } | "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_addr_fixture.py > "$addrsrc"
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              OSM_EXCHANGE_SRC="$addrsrc" python3 geo/carrier_nodes/osm_exchange_addr.py 2>&1)
        if echo "$out" | grep -q "^OSM ADDRESSES DONE" \
           && echo "$out" | grep -q "^read [0-9]* features, [0-9]* with an id, 1 unparsable lines" \
           && [ "$(echo "$out" | grep -cE '^ a. street address +[|] +1$')" = 1 ] \
           && [ "$(echo "$out" | grep -cE '^ b. street only +[|] +1$')" = 2 ] \
           && echo "$out" | grep -qE '^ a. street address +[|] +2$' \
           && echo "$out" | grep -qE '^ c. locality only +[|] +1$' \
           && echo "$out" | grep -qE '^ d. none +[|] +1$' \
           && echo "$out" | grep -qE '[|] 1 Main Street +[|] +[|] Newton +[|] MA +[|] 02458'; then
            echo "  ok   OSM addresses, $pass run: each address case read as laid out"
        else
            echo "  FAIL OSM addresses, $pass run"
            echo "$out" | tail -30 | sed 's/^/        /'
            status=1
        fi
    done
    rm -f "$addrsrc"
    echo "  read-only evidence files, which must parse and resolve:"
    for f in geo/carrier_nodes/centurylink_fibre_evidence.sql \
             geo/carrier_nodes/centurylink_fibre_territory.sql \
             geo/carrier_nodes/quantum_fibre_evidence.sql \
             geo/carrier_nodes/expansion_presentation.sql \
             geo/carrier_nodes/bdc_vintage_and_split.sql \
             geo/carrier_nodes/h3_probe.sql; do
        step "  $f" "$f"
    done
else
    status=1
fi

echo
lap
echo "SUITE 3 of 16: the step 5 coverage choice"
if fresh_db; then
    step "fixture, a one tract gap and a clean control" geo/carrier_nodes/step5_fixture.sql
    step "step 5 part 1, the rule and the candidates" geo/carrier_nodes/step5_coverage_choice.sql
    step "part 1 AGAIN, which is where the config insert broke" geo/carrier_nodes/step5_coverage_choice.sql
    step "step 5 part 2, the chunked walk and the choice" geo/carrier_nodes/step5_walk.sql
    step "part 2 AGAIN, which must resume and not duplicate" geo/carrier_nodes/step5_walk.sql
    step "assertions, the gap moves and the control does not" geo/carrier_nodes/step5_assert.sql
    step "report, read only" geo/carrier_nodes/step5_report.sql
    step "part 1 again AFTER a walk, which now reads the measured rate" geo/carrier_nodes/step5_coverage_choice.sql
else
    status=1
fi

echo
lap
echo "SUITE 4 of 16: the Connecticut tract crosswalk"
if fresh_db; then
    step "fixture, a planning region and county mismatch" geo/carrier_nodes/connecticut_fixture.sql
    step "diagnosis, connecticut_diagnosis.sql" geo/carrier_nodes/connecticut_diagnosis.sql
    step "fix, connecticut_fix.sql" geo/carrier_nodes/connecticut_fix.sql
    step "fix AGAIN, it rewrites identifiers so must be idempotent" geo/carrier_nodes/connecticut_fix.sql
    step "assertions, rewritten not duplicated" geo/carrier_nodes/connecticut_assert.sql
else
    status=1
fi

echo
lap
echo "SUITE 5 of 16: the H3 coverage build"
if fresh_db; then
    step "fixture, native, extension, out of scope and wireless cases" geo/carrier_nodes/h3_coverage_fixture.sql
    step "extension, carrier_footprint_extension.sql" geo/carrier_nodes/carrier_footprint_extension.sql
    step "build, h3_coverage_build.sql" geo/carrier_nodes/h3_coverage_build.sql
    step "build AGAIN, which must resume and process nothing" geo/carrier_nodes/h3_coverage_build.sql
    step "assertions, scope, add not move, and the empty land set" geo/carrier_nodes/h3_coverage_assert.sql
    step "state check, read only" geo/carrier_nodes/h3_coverage_state.sql
else
    status=1
fi

echo
lap
echo "SUITE 6 of 16: the step 5 hexagon walk"
H3_PY=${H3_PY:-python3}
if ! "$H3_PY" -c "import h3" >/dev/null 2>&1; then
    echo "  SKIPPED, NOT PASSED: $H3_PY has no h3 library. Set H3_PY to a python that has it."
    status=1
elif fresh_db; then
    step "fixture, the tract walk fixture" geo/carrier_nodes/step5_fixture.sql
    step "step 5 part 1" geo/carrier_nodes/step5_coverage_choice.sql
    step "step 5 part 2, the tract walk it is compared with" geo/carrier_nodes/step5_walk.sql
    hexfix=$(mktemp)
    "$H3_PY" geo/carrier_nodes/step5_hex_fixture.py > "$hexfix" 2>/dev/null
    step "fixture, gap, served and unknown hexagons" "$hexfix"
    rm -f "$hexfix"
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "$H3_PY" geo/carrier_nodes/step5_hex_walk.py 2>&1)
        if echo "$out" | grep -q "^STEP 5 HEX DONE"; then
            echo "  ok   hexagon walk, $pass run"
        else
            echo "  FAIL hexagon walk, $pass run"
            echo "$out" | tail -5 | sed 's/^/        /'
            status=1
        fi
    done
    step "assertions, gap and empty cells both interrupt" geo/carrier_nodes/step5_hex_assert.sql
    step "empty hexagon comparison, read only" geo/carrier_nodes/step5_hex_empty_rule.sql
    step "empty hexagon comparison AGAIN" geo/carrier_nodes/step5_hex_empty_rule.sql
    step "assertions, unchanged after the comparison" geo/carrier_nodes/step5_hex_assert.sql
    for pass in first again rebuild; do
        flag=""
        if [ "$pass" = rebuild ]; then
            flag="--rebuild"
        fi
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "$H3_PY" geo/carrier_nodes/step5_hex_reach.py $flag 2>&1)
        if echo "$out" | grep -q "^STEP 5 REACH DONE"; then
            echo "  ok   route test, $pass run"
        else
            echo "  FAIL route test, $pass run"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
        if [ "$pass" = again ] && { ! echo "$out" | grep -q "reporting only" || echo "$out" | grep -q "computed and saved"; }; then
            echo "  FAIL route test, again run recomputed instead of reporting only"
            status=1
        fi
        if [ "$pass" = rebuild ] && ! echo "$out" | grep -q "computed and saved"; then
            echo "  FAIL route test, rebuild run did not recompute"
            status=1
        fi
    done
    step "assertions, the detour passes and the gap band does not" geo/carrier_nodes/step5_hex_reach_assert.sql
    step "report AGAIN by hand, read only" geo/carrier_nodes/step5_hex_reach_report.sql
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          "$H3_PY" geo/carrier_nodes/step5_hex_reach_diagnose.py 2>&1)
    if echo "$out" | grep -q "^STEP 5 REACH DIAGNOSIS DONE" \
       && echo "$out" | grep -q "^every one of 4 stored verdicts reproduced"; then
        echo "  ok   route diagnosis, read only, reproduces every stored verdict"
    else
        echo "  FAIL route diagnosis"
        echo "$out" | tail -8 | sed 's/^/        /'
        status=1
    fi
    step "route assertions AGAIN, unchanged after the diagnosis" geo/carrier_nodes/step5_hex_reach_assert.sql
else
    status=1
fi

echo
lap
echo "SUITE 7 of 16: the H3 coverage build by tract"
if fresh_db; then
    step "fixture, the coverage build fixture" geo/carrier_nodes/h3_coverage_fixture.sql
    step "fixture, location ids, a shared location, a split hexagon" geo/carrier_nodes/h3_tract_coverage_fixture.sql
    step "extension, carrier_footprint_extension.sql" geo/carrier_nodes/carrier_footprint_extension.sql
    step "build, h3_coverage_build.sql, which the tract build is checked against" geo/carrier_nodes/h3_coverage_build.sql
    step "tract build, h3_tract_coverage_build.sql" geo/carrier_nodes/h3_tract_coverage_build.sql
    step "tract build AGAIN, which must resume and add nothing" geo/carrier_nodes/h3_tract_coverage_build.sql
    step "assertions, counted once, split by tract, same hexagons" geo/carrier_nodes/h3_tract_coverage_assert.sql
else
    status=1
fi

echo
lap
echo "SUITE 8 of 16: step 5 option C, the tract area test"
if ! "$H3_PY" -c "import h3" >/dev/null 2>&1; then
    echo "  SKIPPED, NOT PASSED: $H3_PY has no h3 library. Set H3_PY to a python that has it."
    status=1
elif fresh_db; then
    step "fixture, the tract walk fixture" geo/carrier_nodes/step5_fixture.sql
    step "step 5 part 1" geo/carrier_nodes/step5_coverage_choice.sql
    step "step 5 part 2, the tract walk" geo/carrier_nodes/step5_walk.sql
    areafix=$(mktemp)
    if "$H3_PY" geo/carrier_nodes/step5_hex_area_fixture.py > "$areafix"; then
        step "fixture, the area layout" "$areafix"
    else
        echo "  FAIL the area fixture could not build its layout"
        status=1
    fi
    rm -f "$areafix"
    for prog in step5_hex_walk.py step5_hex_reach.py; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "$H3_PY" geo/carrier_nodes/$prog 2>&1)
        if echo "$out" | grep -q "^STEP 5 [A-Z]* DONE"; then
            echo "  ok   $prog on the area layout, compared against"
        else
            echo "  FAIL $prog on the area layout"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    for pass in first again rebuild; do
        flag=""
        if [ "$pass" = rebuild ]; then
            flag="--rebuild"
        fi
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "$H3_PY" geo/carrier_nodes/step5_hex_area.py $flag 2>&1)
        if echo "$out" | grep -q "^STEP 5 AREA DONE"; then
            echo "  ok   area test, $pass run"
        else
            echo "  FAIL area test, $pass run"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
        if [ "$pass" = again ] && { ! echo "$out" | grep -q "reporting only" || echo "$out" | grep -q "computed and saved"; }; then
            echo "  FAIL area test, again run recomputed instead of reporting only"
            status=1
        fi
        if [ "$pass" = rebuild ] && ! echo "$out" | grep -q "computed and saved"; then
            echo "  FAIL area test, rebuild run did not recompute"
            status=1
        fi
    done
    step "assertions, any hexagon, obstacles, any node" geo/carrier_nodes/step5_hex_area_assert.sql
    step "report AGAIN by hand, read only" geo/carrier_nodes/step5_hex_area_report.sql
    step "assertions AGAIN, unchanged after the report" geo/carrier_nodes/step5_hex_area_assert.sql
    P -q -c "ALTER TABLE step5_site_tract_tbl RENAME TO step5_site_tbl" -c "ALTER INDEX s5st_key_ix RENAME TO s5s_key_ix" -c "ALTER INDEX s5st_tract_ix RENAME TO s5s_tract_ix" >/dev/null 2>&1
    step "promote, with the tract result where it is on boris's database" geo/carrier_nodes/step5_promote.sql
    step "promote AGAIN, which rebuilds its own result" geo/carrier_nodes/step5_promote.sql
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "$H3_PY" geo/carrier_nodes/step5_hex_area_noncand.py 2>&1)
        if echo "$out" | grep -q "^STEP 5 NONCANDIDATES DONE"; then
            echo "  ok   noncandidate measurement, $pass run"
        else
            echo "  FAIL noncandidate measurement, $pass run"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    step "assertions, the result, the kept tract result, the measurement" geo/carrier_nodes/step5_promote_assert.sql
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          "$H3_PY" geo/carrier_nodes/step5_hex_split_measure.py 2>&1)
    if echo "$out" | grep -q "^STEP 5 SPLIT MEASURE DONE" \
       && echo "$out" | grep -q "^every one of 5 tract nodes reproduced" \
       && echo "$out" | grep -qE '^ +all [|] +5 [|] +0 [|] +2 [|] +0 [|] +1 [|] +1 [|] +1$' \
       && echo "$out" | grep -qE '^ +does not connect to the tract node [|] +1$'; then
        echo "  ok   split measure, read only: one tract of each kind, as laid out"
    else
        echo "  FAIL split measure"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    step "area assertions AGAIN, unchanged by the promotion" geo/carrier_nodes/step5_hex_area_assert.sql
    step "fixture, the area layout as merged nodes" geo/carrier_nodes/step5_node_fixture.sql
    step "step 4 on the nodes" geo/carrier_nodes/step4_node.sql
    step "step 4 on the nodes AGAIN" geo/carrier_nodes/step4_node.sql
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "$H3_PY" geo/carrier_nodes/step5_node_assign.py 2>&1)
        if echo "$out" | grep -q "^STEP 5 NODES DONE: 8 pairs" \
           && echo "$out" | grep -q "NOTICE:  all step 5 node checks pass"; then
            echo "  ok   step 5 on the nodes, $pass run"
        else
            echo "  FAIL step 5 on the nodes, $pass run"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    step "assertions, moved to a connected node, beyond the limit, none connected, unplaced" geo/carrier_nodes/step5_node_assert.sql
    zf=$(mktemp)
    {
        echo 'OID_ZCTA5_20|GEOID_ZCTA5_20|NAMELSAD_ZCTA5_20|AREALAND_ZCTA5_20|AREAWATER_ZCTA5_20|MTFCC_ZCTA5_20|CLASSFP_ZCTA5_20|FUNCSTAT_ZCTA5_20|OID_TRACT_20|GEOID_TRACT_20|NAMELSAD_TRACT_20|AREALAND_TRACT_20|AREAWATER_TRACT_20|MTFCC_TRACT_20|FUNCSTAT_TRACT_20|AREALAND_PART|AREAWATER_PART'
        echo '1|80001|ZCTA5 80001|1|0|G6350|B5|S|1|08001000000|T|100|0|G5020|S|60|0'
        echo '2|80002|ZCTA5 80002|1|0|G6350|B5|S|1|08001000000|T|100|0|G5020|S|40|0'
        echo '||||||||1|08001000000|T|100|0|G5020|S|0|5'
        echo '3|80003|ZCTA5 80003|1|0|G6350|B5|S|1|08001000000|T|100|0|G5020|S|0|7'
        for t in 08001000001 08001000002 08001000003 08001000004 08001000005 08001000006 08001000007; do
            echo "9|80009|ZCTA5 80009|1|0|G6350|B5|S|1|$t|T|100|0|G5020|S|100|0"
        done
    } > "$zf"
    P -f geo/carrier_nodes/step7_tract_zcta.sql < "$zf" >"$log" 2>&1
    P -f geo/carrier_nodes/step7_tract_zcta.sql < "$zf" >>"$log" 2>&1
    step "step 7, nodes to ZIP codes" geo/carrier_nodes/step7_node_zcta.sql
    step "step 7, nodes to ZIP codes AGAIN" geo/carrier_nodes/step7_node_zcta.sql
    got=$(P -At -c "SELECT string_agg(node_id || ':' || zcta || ':' || tracts || ':' || array_to_string(technologies, '/'), ',' ORDER BY node_id, zcta) FROM node_zcta_tbl")
    cols=$(P -At -c "SELECT string_agg(column_name, ',' ORDER BY ordinal_position) FROM information_schema.columns WHERE table_name = 'node_zcta_tbl'")
    if ! grep -q "ERROR" "$log" && [ "$got" = "1:80009:2:50,2:80001:1:50,2:80002:1:50,2:80009:2:50,3:80009:1:50,4:80009:1:50" ] \
       && [ "$cols" = "node_id,provider_id,merge_group,zcta,technologies,tracts" ]; then
        echo "  ok   step 7: node 2 serves both ZCTAs of tract A, with no shares; the water-only part and the part with no ZCTA add nothing; unplaced tract E adds nothing"
    else
        echo "  FAIL step 7: got $got"
        grep ERROR "$log" | head -3 | sed 's/^/        /'
        status=1
    fi
    zq="SELECT string_agg(node_id || ':' || zip || ':' || zip_kind || ':' || tracts, ',' ORDER BY node_id, zip) FROM node_zip_tbl"
    P -q -c "INSERT INTO step5_node_site_tbl (provider_id, technology, tract_geoid, merge_group, node_id, basis) VALUES (900001, 50, '36061007600', 'broadband', 2, 'nearest connected node'), (900001, 50, '36061010900', 'broadband', 2, 'nearest connected node')" >/dev/null 2>&1
    for pass in first again; do
        P -f geo/carrier_nodes/step7_node_zcta.sql >"$log" 2>&1
        if ! grep -q "ERROR" "$log" \
           && [ "$(P -At -c "$zq")" = "1:80009:ZCTA:2,2:10118:single-building ZIP:1,2:10122:single-building ZIP:1,2:10123:single-building ZIP:1,2:80001:ZCTA:1,2:80002:ZCTA:1,2:80009:ZCTA:2,3:80009:ZCTA:1,4:80009:ZCTA:1" ] \
           && [ "$(P -At -c "SELECT count(*) FROM node_zcta_tbl WHERE zcta IN ('10118', '10122', '10123')")" = 0 ] \
           && grep -qE '^ 10118 +[|] +1 [|] +1 [|] broadband$' "$log"; then
            echo "  ok   step 7, $pass run: a node whose tracts hold the Empire State Building and 450 7th Avenue serves 10118, and 10122 and 10123 which share a tract, as single-building ZIPs; node_zcta_tbl unchanged"
        else
            echo "  FAIL step 7, single-building ZIPs, $pass run: got $(P -At -c "$zq")"
            grep ERROR "$log" | head -3 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DELETE FROM step5_node_site_tbl WHERE tract_geoid IN ('36061007600', '36061010900')" >/dev/null 2>&1
    P -f geo/carrier_nodes/step7_node_zcta.sql >"$log" 2>&1
    echo 'a|b|c' > "$zf"
    echo '1|2|3' >> "$zf"
    P -f geo/carrier_nodes/step7_tract_zcta.sql < "$zf" >"$log" 2>&1
    if grep -q "ERROR" "$log" && [ "$(P -At -c "SELECT count(*) FROM tract_zcta_tbl")" = 10 ]; then
        echo "  ok   step 7: a file in another layout stops, and the loaded table is kept"
    else
        echo "  FAIL step 7: a file in another layout"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    rm -f "$zf"
    step "fixture, one ip-api range per step 6 outcome" geo/carrier_nodes/step6_ip_node_fixture.sql
    step "step 6, ranges to nodes" geo/carrier_nodes/step6_ip_node.sql
    step "step 6, ranges to nodes AGAIN" geo/carrier_nodes/step6_ip_node.sql
    if grep -qE '^ +23 [|] +1 [|] +4 [|] +18$' "$log" \
       && grep -qE '^ a. ip-api ZIP among them +[|] +2$' "$log" \
       && grep -qE '^ b. ip-api ZIP not among them +[|] +1$' "$log" \
       && grep -qE '^ d. its nodes serve no ZCTA +[|] +2$' "$log" \
       && ! grep -q "ip-api puts it away\|ip-api elsewhere" "$log" \
       && grep -qE '^ placed +[|] +6$' "$log" \
       && grep -qE '^ not placed, its ip-api ZIP is a P.O. box ZIP, transit +[|] +4$' "$log" \
       && grep -qE '^ no node of the carrier within building_max_km\(\) +[|] +3$' "$log" "$log" \
       && grep -qE '^ street ZIP +[|] ZCTA +[|] ip-api +[|] +6 [|] +2$' "$log" \
       && grep -qE '^ street ZIP +[|] TIGER address ranges +[|] moved to its single-building ZIP +[|] +2 [|] +1$' "$log" \
       && grep -qE '^ fallback ZIP +[|] ip-api fallback +[|] ip-api, a fallback single-building ZIP +[|] +2 [|] +2$' "$log" \
       && grep -qE '^ not placed, its single-building ZIP is an ip-api fallback +[|] +2$' "$log" \
       && grep -qE '^ 10118 +[|] +1 [|] +1 [|] +39.0000 [|] -103.7971 [|] ip-api fallback$' "$log" \
       && grep -qE '^ fallback +[|] +2 [|] +2 [|] +0$' "$log" \
       && grep -qE '^ moved +[|] +1 [|] +2 [|] +2$' "$log" \
       && grep -qE '^ street ZIP +[|] Kiro knowledge +[|] ip-api +[|] +1 [|] +1$' "$log" \
       && grep -qE '^ P.O. box ZIP +[|] +[|] ip-api +[|] +4 [|] +2$' "$log" \
       && grep -qE '^ 02238 +[|] +4 [|] +4 [|]' "$log" \
       && grep -qE '^ 10118 +[|] 350-356 5th Ave +[|] fallback +[|] +1 [|] +100 [|] +2551.4 [|] +0 [|] +1 [|] Testco Fiber +[|] +1$' "$log" \
       && grep -qE '^ 20500 +[|] 1600-1698 Pennsylvania Ave NW +[|] moved +[|] +2 [|] +50 [|] +1157.1 [|] +2 [|] +1 [|] Testco Fiber +[|] +2$' "$log" \
       && grep -qE '^ broadband +[|] customer proximate +[|] +3 [|] +5 [|] +1 [|] +1 [|] +0 [|] +1 [|] +0 [|] +2 [|] +0$' "$log" \
       && grep -qE '^ broadband +[|] infrastructure +[|] +2 [|] +0 [|] +2 [|] +0 [|] +1 [|] +1 [|] +0 [|] +1 [|] +1$' "$log" \
       && grep -qE '^ broadband +[|] no evidence +[|] +4 [|] +0 [|] +0 [|] +1 [|] +0 [|] +1 [|] +0 [|] +3 [|] +0$' "$log" \
       && grep -qE '^ no node of the carrier within 25 km +[|] +2$' "$log" \
       && grep -qE '^ c. ip-api gave no ZIP +[|] +1$' "$log" \
       && grep -qE '^ b. 1 +[|] +2$' "$log" \
       && grep -qE '^ c. 2 to 3 +[|] +2$' "$log" \
       && grep -qE '^ broadband and dsl +[|] +1$' "$log" \
       && grep -qE '^ Testco Fiber +[|] Testco Holdings +[|] +900001 [|] Testco +[|] +1$' "$log" \
       && ! grep -q "Some University\|Unmapped ISP\|Some Host\|Acme" "$log" \
       && grep -qE '^ success +[|] f +[|] +23 [|] +23$' "$log"; then
        echo "  ok   step 6 report: scope keeps only ranges whose AS, isp and org are carriers; street ZIPs by ZCTA, TIGER range or knowledge; P.O. box ZIPs not placed, the ZIP kind decided before distance; 10118 and 10123, fallbacks, not placed, and node 22 near only the 10123 range has no evidence; 20500 with 1 of 2 ranges far still moved to the White House; a city centroid node not searched; both groups"
    else
        echo "  FAIL step 6 report"
        tail -40 "$log" | sed 's/^/        /'
        status=1
    fi
    step "assertions, every step 6 outcome, both groups, the nearest distance" geo/carrier_nodes/step6_ip_node_assert.sql
    P -f geo/carrier_nodes/city_point_verify.sql >"$log" 2>&1
    if grep -q "ip2city_dbiplite_probe_tbl has no column city, state_code. Nothing was measured." "$log" && ! grep -q "CITY POINT VERIFY DONE" "$log"; then
        echo "  ok   city point verify, the probe table without city and state_code: stops and names them"
    else
        echo "  FAIL city point verify, the probe table without city and state_code"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    cvnets="'10.1.90.0/24', '10.1.91.0/24', '10.1.92.0/24', '10.1.93.0/24', '10.1.94.0/24', '10.1.97.0/24', '10.1.98.0/24', '10.1.99.0/24'"
    P -q -c "ALTER TABLE ip2city_dbiplite_probe_tbl ADD COLUMN city text, ADD COLUMN state_code text" \
         -c "UPDATE ip2city_dbiplite_probe_tbl SET city = 'Limon', state_code = 'CO' WHERE network IN ('10.1.21.0/24', '10.1.22.0/24', '10.1.0.0/24')" \
         -c "UPDATE ip2city_dbiplite_probe_tbl SET city = 'Nowhere', state_code = 'CO' WHERE network = '10.1.2.0/24'" \
         -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, isp, status, mobile_transit, lat, lon, city, state_code) SELECT ('10.1.' || g || '.0/24')::cidr, 'Testco Fiber', 'success', 'f', 39.0, -103.70, 'Hugo', 'co' FROM generate_series(90, 94) g" \
         -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, isp, status, mobile_transit, lat, lon, city, state_code) VALUES ('10.1.97.0/24', 'Testco Fiber', 'success', 'f', 39.1300, -103.4700, 'Hugo', 'MN'), ('10.1.98.0/24', 'Testco Fiber', 'success', 'f', 39.1361, -103.46994, ' Hugo', 'CO'), ('10.1.99.0/24', 'Otherco', 'success', 'f', 39.0, -103.74, 'Limon', 'CO')" \
         -c "INSERT INTO ip_node_range_tbl (network, carriers, outcome, lat, lon) SELECT ('10.1.' || g || '.0/24')::cidr, '{900001}', 'no node of the carrier within building_max_km()', 39.0, -103.70 FROM generate_series(90, 94) g" \
         -c "INSERT INTO ip_node_range_tbl (network, carriers, outcome, lat, lon) VALUES ('10.1.97.0/24', '{900001}', 'no node of the carrier within building_max_km()', 39.1300, -103.4700), ('10.1.98.0/24', '{900001}', 'no node of the carrier within building_max_km()', 39.1361, -103.46994), ('10.1.99.0/24', '{900002}', 'no node of the carrier within building_max_km()', 39.0, -103.74)" >/dev/null 2>&1
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/city_point_verify.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "CITY POINT VERIFY DONE" "$log" \
           && grep -qE '^ a. alone +[|] +4 [|] +4 [|] +25.0 [|] +100.0 [|] +25.0 [|] +25.0 [|] +25.0 [|] +29.63$' "$log" \
           && grep -qE '^ b. 2 to 4 +[|] +2 [|] +1 [|] +100.0 [|] +100.0 [|] +0.0 [|] +0.0 [|] +0.0 [|] +29.63$' "$log" \
           && grep -qE '^ c. 5 to 9 +[|] +5 [|] +1 [|] +0.0 [|] +100.0 [|] +0.0 [|] +0.0 [|] +0.0 [|] +24.97$' "$log" \
           && grep -qE '^ a. alone +[|] +2 [|] +2 [|] +0.0 [|] +50.0 [|] +0.0 [|] +0.0 [|] +50.0 [|] +30.63$' "$log" \
           && grep -qE '^ b. 2 to 4 +[|] +4 [|] +3 [|] +0.0 [|] +0.0 [|] +0.0 [|] +0.0 [|] +100.0 [|] +$' "$log" \
           && grep -qE '^ +5 [|] +5 [|] +6$' "$log" && grep -qE '^ +10 [|] +0 [|] +11$' "$log" && grep -qE '^ +20 [|] +0 [|] +11$' "$log" \
           && grep -qE '^ 39.1300 [|] -103.4700 [|] +1 [|] +1 [|] hugo +[|] MN +[|] +1 [|] +1093.46$' "$log" \
           && grep -qE '^ 39.1361 [|] -103.4699 [|] +1 [|] +1 [|] hugo +[|] CO +[|] +1 [|] +0.00$' "$log" \
           && grep -qE '^ 39.0000 [|] -103.7400 [|] +3 [|] +2 [|] limon +[|] CO +[|] +1 [|] +29.63$' "$log"; then
            echo "  ok   city point verify, $pass run: bands by ranges of the same carriers at a point, another carrier at the point, one city, the GeoNames distance in the same state only, with case and spaces folded, an unlisted city, the placed control, thresholds 5, 10 and 20"
        else
            echo "  FAIL city point verify, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/^1. RANGES/,$p' "$log" | head -45 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DELETE FROM ip_node_range_tbl WHERE network IN ($cvnets)" -c "DELETE FROM ip2city_dbiplite_probe_tbl WHERE network IN ($cvnets)" >/dev/null 2>&1
    python3 geo/carrier_nodes/ipapi_mock.py 18772 &
    hmock=$!
    sleep 1
    hs() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" IPAPI_URL=http://127.0.0.1:18772 \
           python3 geo/carrier_nodes/ipapi_hosting_sample.py "$@" 2>&1; }
    out=$(hs)
    if echo "$out" | grep -q "^HOSTING SAMPLE DONE: 9 ranges sampled, 9 addresses answered$" \
       && echo "$out" | grep -qE '^placed +[|] a. alone +[|] +2 [|] +2 [|] +1 [|] +50.0 [|]' \
       && echo "$out" | grep -qE '^placed +[|] b. 2 to 4 +[|] +4 [|] +4 [|] +3 [|] +75.0 [|]' \
       && echo "$out" | grep -qE '^no node within the limit +[|] a. alone +[|] +1 [|] +1 [|] +0 [|] +0.0 [|]' \
       && echo "$out" | grep -qE '^no node within the limit +[|] all +[|] +3 [|] +3 [|] +1 [|] +33.3 [|]' \
       && ! echo "$out" | grep -q "not placed\|fallback"; then
        echo "  ok   hosting sample: placed and beyond-the-limit ranges by band, the middle address of each asked, hosting counted, the P.O. box and fallback ranges left out"
    else
        echo "  FAIL hosting sample"
        echo "$out" | tail -14 | sed 's/^/        /'
        status=1
    fi
    out=$(hs --per-band 1)
    if echo "$out" | grep -q "^HOSTING SAMPLE DONE: 4 ranges sampled, 4 addresses answered$"; then
        echo "  ok   hosting sample, --per-band 1: one range per group and band"
    else
        echo "  FAIL hosting sample, --per-band 1"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    kill $hmock 2>/dev/null
    zchk=$(P -q -At -f geo/carrier_nodes/zip_tiger_addr_2025.sql -f geo/carrier_nodes/zip_building_tract_2025.sql -c "SELECT string_agg(z || '=' || (z IN (SELECT zip FROM zip_tiger_addr_tmp))::text || '/' || (z IN (SELECT zip FROM zip_building_tract_tmp))::text, ',' ORDER BY z) FROM unnest(ARRAY['10118', '10123', '11111', '77001', '99999']) z" 2>&1)
    if [ "$zchk" = "10118=true/true,10123=true/true,11111=false/false,77001=false/false,99999=false/false" ]; then
        echo "  ok   building ZIP data: 10118 and 10123 kept, the spread-out 99999, 11111 and the Houston P.O. box 77001 left out of both files"
    else
        echo "  FAIL building ZIP data: $zchk"
        status=1
    fi
    achk=$(P -q -At -f geo/carrier_nodes/zip_building_address_2025.sql -c "SELECT string_agg(z || '=' || coalesce((SELECT b.street_address FROM zip_building_address_tmp b WHERE b.zip = z), 'none'), ',' ORDER BY z) FROM unnest(ARRAY['10118', '10123', '10179', '11111', '20500', '77001', '99999']) z" 2>&1)
    if [ "$achk" = "10118=350-356 5th Ave,10123=400-460 7th Ave,10179=383 Madison Ave,11111=none,20500=1600-1698 Pennsylvania Ave NW,77001=none,99999=none" ]; then
        echo "  ok   building ZIP addresses: 10118, 10123, 20500 by their narrowest TIGER house range, 10179 by the Census geocoder, and 99999, 11111, 77001 have none"
    else
        echo "  FAIL building ZIP addresses: $achk"
        status=1
    fi
    s5() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" "$H3_PY" geo/carrier_nodes/step5_node_assign.py "$@"; }
    s4q="SELECT string_agg(right(tract_geoid, 1) || ':' || coalesce(node_id::text, '-') || '/' || coalesce(second_node_id::text, '-'), ',' ORDER BY tract_geoid) FROM step4_node_tbl"
    s5q="SELECT string_agg(right(tract_geoid, 1) || ':' || coalesce(node_id::text, '-'), ',' ORDER BY tract_geoid) FROM step5_node_site_tbl"
    P -q -c "UPDATE tract_zcta_tbl SET zcta = '80006' WHERE tract_geoid = '08001000006'" >/dev/null 2>&1
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/node_infra_decision.sql >"$log" 2>&1
        dq=$(P -At -c "SELECT string_agg(node_id || ':' || decision || ':' || carrier_zctas_it_alone_serves, ',' ORDER BY node_id) FROM node_infra_decision_tbl")
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && [ "$dq" = "3:kept:1,4:excluded:0,23:excluded:0" ] \
           && grep -qE '^ broadband +[|] city centroid +[|] excluded +[|] +1 [|] +0 [|] +0$' "$log" \
           && grep -qE '^ broadband +[|] infrastructure +[|] excluded +[|] +1 [|] +0 [|] +1$' "$log" \
           && grep -qE '^ broadband +[|] infrastructure +[|] kept +[|] +1 [|] +1 [|] +1$' "$log" \
           && grep -q "NODE INFRA DECISION DONE" "$log"; then
            echo "  ok   infrastructure decision, $pass run: node 3, the only node for ZCTA 80006, kept; node 4, whose tract moves to node 2, excluded; city centroid node 23 excluded"
        else
            echo "  FAIL infrastructure decision, $pass run: got $dq"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            status=1
        fi
    done
    for pass in first again; do
        P -v exclude_infrastructure=1 -f geo/carrier_nodes/step4_node.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
           && [ "$(P -At -c "$s4q")" = "0:1/2,1:2/1,2:2/1,3:2/-,4:1/2,5:1/2,6:3/-,7:-/-" ] \
           && grep -q "infrastructure and city centroid nodes excluded: 2, kept: 1" "$log" \
           && [ "$(P -At -c "SELECT obj_description('step4_node_tbl'::regclass) LIKE '%Infrastructure nodes excluded.%'")" = t ]; then
            echo "  ok   step 4 excluding, $pass run: tract 3 goes from excluded node 4 to node 2, tract 6 stays at kept node 3"
        else
            echo "  FAIL step 4 excluding, $pass run: got $(P -At -c "$s4q")"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            status=1
        fi
    done
    out=$(s5 2>&1)
    if echo "$out" | grep -q "^STEP 5 NODES NOT DONE: step 4 was built excluding the infrastructure nodes and this run is with them" \
       && [ "$(P -At -c "$s5q")" = "0:2,1:2,2:2,3:4,4:1,5:1,6:3,7:-" ]; then
        echo "  ok   step 5 without the exclusion on a step 4 built with it: stops, step5_node_site_tbl kept"
    else
        echo "  FAIL step 5 without the exclusion on a step 4 built with it: got $(P -At -c "$s5q")"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    for pass in first again; do
        out=$(s5 --exclude-infrastructure 2>&1)
        if echo "$out" | grep -q "^STEP 5 NODES DONE: 8 pairs" \
           && [ "$(P -At -c "$s5q")" = "0:2,1:2,2:2,3:2,4:1,5:1,6:3,7:-" ] \
           && [ "$(P -At -c "SELECT obj_description('step5_node_site_tbl'::regclass) LIKE '%Infrastructure nodes excluded.%'")" = t ]; then
            echo "  ok   step 5 excluding, $pass run: tract 3 at node 2, no pair at node 4"
        else
            echo "  FAIL step 5 excluding, $pass run: got $(P -At -c "$s5q")"
            echo "$out" | tail -3 | sed 's/^/        /'
            status=1
        fi
    done
    P -f geo/carrier_nodes/node_infra_decision.sql >"$log" 2>&1
    if grep -q "step5_node_site_tbl was built with the infrastructure nodes excluded" "$log" \
       && [ "$(P -At -c "SELECT count(*) FROM node_infra_decision_tbl")" = 3 ]; then
        echo "  ok   infrastructure decision on a step 5 built excluding: stops, the decision kept"
    else
        echo "  FAIL infrastructure decision on a step 5 built excluding"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "UPDATE headend_node_tbl SET lat = 39.5 WHERE node_id = 6" >/dev/null 2>&1
    P -v exclude_infrastructure=1 -f geo/carrier_nodes/step4_node.sql >"$log" 2>&1
    out=$(s5 --exclude-infrastructure 2>&1)
    if grep -q "node_infra_decision_tbl was built on another merge" "$log" \
       && echo "$out" | grep -q "^STEP 5 NODES NOT DONE: node_infra_decision_tbl is missing, not built by node_infra_decision.sql, or from another merge" \
       && [ "$(P -At -c "$s4q")" = "0:1/2,1:2/1,2:2/1,3:2/-,4:1/2,5:1/2,6:3/-,7:-/-" ]; then
        echo "  ok   a node moved after the decision: step 4 and step 5 excluding both stop, step4_node_tbl kept"
    else
        echo "  FAIL a node moved after the decision"
        tail -3 "$log" | sed 's/^/        /'
        echo "$out" | tail -2 | sed 's/^/        /'
        status=1
    fi
    P -q -c "UPDATE headend_node_tbl SET lat = 39 WHERE node_id = 6" -c "UPDATE tract_zcta_tbl SET zcta = '80009' WHERE tract_geoid = '08001000006'" >/dev/null 2>&1
    P -f geo/carrier_nodes/step4_node.sql >"$log" 2>&1
    out=$(s5 2>&1)
    if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && echo "$out" | grep -q "^STEP 5 NODES DONE: 8 pairs" \
       && [ "$(P -At -c "$s5q")" = "0:2,1:2,2:2,3:4,4:1,5:1,6:3,7:-" ]; then
        echo "  ok   first pass again: step 4 and step 5 with every node, tract 3 back at node 4"
    else
        echo "  FAIL first pass again: got $(P -At -c "$s5q")"
        status=1
    fi
    P -q -c "UPDATE node_role_tbl SET role = 'infrastructure' WHERE node_id = 2" >/dev/null 2>&1
    P -f geo/carrier_nodes/node_infra_decision.sql >"$log" 2>&1
    P -v exclude_infrastructure=1 -f geo/carrier_nodes/step4_node.sql >>"$log" 2>&1
    out=$(s5 --exclude-infrastructure 2>&1)
    if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && echo "$out" | grep -q "^STEP 5 NODES DONE: 8 pairs" \
       && [ "$(P -At -c "SELECT string_agg(node_id || ':' || decision, ',' ORDER BY node_id) FROM node_infra_decision_tbl")" = "2:excluded,3:excluded,4:excluded,23:excluded" ] \
       && [ "$(P -At -c "$s5q")" = "0:1,1:1,2:1,3:-,4:1,5:1,6:-,7:-" ]; then
        echo "  ok   step 5 excluding, an excluded node a tract connects to: tract 0 stays at node 1, not moved to node 2 at 17 km"
    else
        echo "  FAIL step 5 excluding, an excluded node a tract connects to: got $(P -At -c "$s5q")"
        grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
        echo "$out" | tail -2 | sed 's/^/        /'
        status=1
    fi
    P -q -c "UPDATE node_role_tbl SET role = 'customer proximate' WHERE node_id = 2" >/dev/null 2>&1
    P -f geo/carrier_nodes/step4_node.sql >"$log" 2>&1
    out=$(s5 2>&1)
    if grep -qE '^psql:.*(ERROR|FATAL)' "$log" || ! echo "$out" | grep -q "^STEP 5 NODES DONE: 8 pairs" \
       || [ "$(P -At -c "$s5q")" != "0:2,1:2,2:2,3:4,4:1,5:1,6:3,7:-" ]; then
        echo "  FAIL restoring the first pass: got $(P -At -c "$s5q")"
        status=1
    fi
    P -q -c "UPDATE tract_zcta_tbl SET zcta = '80012' WHERE tract_geoid = '08001000002'" \
         -c "UPDATE tract_zcta_tbl SET zcta = '80013' WHERE tract_geoid = '08001000003'" \
         -c "UPDATE tract_zcta_tbl SET zcta = '80015' WHERE tract_geoid = '08001000005'" \
         -c "UPDATE census_tract_tbl SET aland_sqmi = 500 WHERE tract_geoid = '08001000003'" \
         -c "INSERT INTO step5_node_site_tbl (provider_id, technology, tract_geoid, state_usps, footprint_source, merge_group, nearest_node_id, nearest_km, node_id, km, basis) VALUES (900002, 50, '08001000002', 'CO', 'native', 'broadband', 6, 3.0, 6, 3.0, 'nearest connected node')" >/dev/null 2>&1
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/coverage_connected_measure.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "COVERAGE CONNECTED MEASURE DONE" "$log" \
           && grep -qE '^ a. connected, the same node either way +[|] +5 [|] +5 [|] +3.0$' "$log" \
           && grep -qE '^ b. connected only beyond the limit: moves to its nearest connected node [|] +1 [|] +1 [|] +2.6$' "$log" \
           && grep -qE '^ c. connects to no node: served now, unserved under connected +[|] +2 [|] +2 [|]' "$log" \
           && grep -qE '^ d. unplaced either way +[|] +1 [|] +1 [|] +$' "$log" \
           && grep -qE '^ d. 100 to 1000 +[|] +1 [|] +1 [|] +100.0$' "$log" \
           && grep -qE '^ carrier ZCTAs +[|] +7 [|] +5 [|] +2$' "$log" \
           && grep -qE '^ ZCTAs, any carrier +[|] +6 [|] +5 [|] +1$' "$log" \
           && grep -qE '^ 80013 +[|] +1 [|] +129.6 [|] +129.6 [|] CO$' "$log" \
           && ! grep -qE '^ 80012 +[|]' "$log" \
           && grep -qE '^ +900001 [|] Testco [|] broadband +[|] +2 [|] +6$' "$log"; then
            echo "  ok   connected-only measure, $pass run: a tract connected beyond the limit keeps a node, unconnected tracts lose theirs; 80015, served only by it, kept; 80012 lost by one carrier but kept by another, 80013 lost outright"
        else
            echo "  FAIL connected-only measure, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/^1. TRACT/,$p' "$log" | head -40 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "ALTER TABLE census_tract_tbl RENAME COLUMN aland_sqmi TO aland_x" >/dev/null 2>&1
    P -f geo/carrier_nodes/coverage_connected_measure.sql >"$log" 2>&1
    if grep -q "census_tract_tbl has no column aland_sqmi. Nothing was measured." "$log"; then
        echo "  ok   connected-only measure, census_tract_tbl without aland_sqmi: stops and names it"
    else
        echo "  FAIL connected-only measure, census_tract_tbl without aland_sqmi"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "ALTER TABLE census_tract_tbl RENAME COLUMN aland_x TO aland_sqmi" >/dev/null 2>&1
    P -q -c "DELETE FROM step5_node_site_tbl WHERE provider_id = 900002" -c "UPDATE tract_zcta_tbl SET zcta = '80009' WHERE tract_geoid IN ('08001000002', '08001000003', '08001000005')" \
         -c "UPDATE census_tract_tbl SET aland_sqmi = 0.284 WHERE tract_geoid = '08001000003'" >/dev/null 2>&1
    cd5() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" "$H3_PY" geo/carrier_nodes/step5_connect_diagnose.py "$@" 2>&1; }
    P -q -c "INSERT INTO headend_node_tbl (node_id, provider_id, merge_group, lat, lon, basis) VALUES (31, 900003, 'broadband', 39.49919, -104.29616, 'devices'), (32, 900004, 'broadband', 39.5016, -104.91317, 'devices'), (33, 900005, 'broadband', 39.69878, -104.94765, 'devices')" \
         -c "INSERT INTO census_tract_tbl (tract_geoid, county_geoid, state_usps, aland_sqmi, lat, lon) VALUES ('08001000031', '08001', 'CO', 1, 39.50112, -104.49045), ('08001000032', '08001', 'CO', 1, 39.50371, -104.98778), ('08001000034', '08001', 'CO', 1, 39.70328, -104.9884)" \
         -c "INSERT INTO carrier_hex_tract_tbl (provider_id, technology, h3_res8_id, tract_geoid, locations, n_files, footprint_source) SELECT 900003, 50, c, '08001000031', 1, 1, 'native' FROM unnest(ARRAY['88268c1215fffff', '88268c1211fffff', '88268c121bfffff', '88268c8d27fffff']) c" \
         -c "INSERT INTO carrier_hex_tract_tbl (provider_id, technology, h3_res8_id, tract_geoid, locations, n_files, footprint_source) SELECT 900004, 50, c, '08001000032', 1, 1, 'native' FROM unnest(ARRAY['88268ccd45fffff', '88268ccd41fffff', '88268ccd4bfffff', '88268ccf37fffff']) c" \
         -c "INSERT INTO carrier_hex_tract_tbl (provider_id, technology, h3_res8_id, tract_geoid, locations, n_files, footprint_source) SELECT 900004, 50, c, '08001000033', 1, 1, 'native' FROM unnest(ARRAY['88268ccc61fffff', '88268ccc6bfffff', '88268ccc47fffff', '88268ccc43fffff', '88268ccc5dfffff']) c" \
         -c "INSERT INTO carrier_hex_tract_tbl (provider_id, technology, h3_res8_id, tract_geoid, locations, n_files, footprint_source) SELECT 900005, 50, c, '08001000034', 1, 1, 'native' FROM unnest(ARRAY['88268cd8ddfffff', '88268cd8d9fffff', '88268cc365fffff', '88268cc361fffff']) c" \
         -c "INSERT INTO step5_node_site_tbl (provider_id, technology, tract_geoid, state_usps, footprint_source, merge_group, nearest_node_id, nearest_km, node_id, km, basis, tract_hexes) VALUES (900003, 50, '08001000031', 'CO', 'native', 'broadband', 31, 16.7, 31, 16.7, 'nearest node, none connected', 4), (900004, 50, '08001000032', 'CO', 'native', 'broadband', 32, 6.4, 32, 6.4, 'nearest node, none connected', 4), (900005, 50, '08001000034', 'CO', 'native', 'broadband', 33, 3.5, 33, 3.5, 'nearest node, none connected', 4)" \
         -c "INSERT INTO tract_zcta_tbl (tract_geoid, zcta, arealand_part, share) VALUES ('08001000031', '80031', 100, 1), ('08001000032', '80032', 100, 1)" >/dev/null 2>&1
    for pass in first again; do
        out=$(cd5 --zctas 80031,80032,80009)
        if echo "$out" | grep -q "^STEP 5 CONNECT DIAGNOSE DONE: 5 pairs" \
           && echo "$out" | grep -qE '^ a. the tract has no served cell of the carrier +[|] +1$' \
           && echo "$out" | grep -qE '^ b. no node in range has a served cell at or next to it [|] +2$' \
           && echo "$out" | grep -qE '^ c. connects with gaps of up to 2 cells +[|] +1$' \
           && echo "$out" | grep -qE '^ d. still separate with gaps of 10 cells +[|] +1$' \
           && echo "$out" | grep -qE '^ devices +[|] 1 +[|] +2$' && echo "$out" | grep -qE '^ devices +[|] over 10 +[|] +1$' && echo "$out" | grep -qE '^ devices +[|] 2 +[|] +1$' \
           && echo "$out" | grep -qE '^ 80031 [|] +900003 [|] +50 [|] 08001000031 [|] +4 [|] +31 [|] devices +[|] 16.7 +[|] over 10 +[|] b. ' \
           && echo "$out" | grep -qE '^ 80032 [|] +900004 [|] +50 [|] 08001000032 [|] +4 [|] +32 [|] devices +[|] 6.4 +[|] 1 +[|] c. connects with gaps of up to 2 cells' \
           && echo "$out" | grep -qE '^ 80009 [|] +900001 [|] +50 [|] 08001000002 [|] +0 [|] +2 [|] devices +[|] 0.0 +[|] 1 +[|] a. ' \
           && echo "$out" | grep -qE '^ 80009 [|] +900001 [|] +50 [|] 08001000003 [|] +7 [|] +4 [|] devices +[|] 129.6 [|] 1 +[|] d. ' \
           && [ "$(P -At -c "SELECT string_agg(provider_id || ':' || tract_geoid || ':' || left(cause, 2) || coalesce(gap_cells::text, '-'), ',' ORDER BY provider_id, tract_geoid) FROM step5_connect_cause_tbl")" = "900001:08001000002:a.-,900001:08001000003:d.-,900003:08001000031:b.-,900004:08001000032:c.2,900005:08001000034:b.-" ] \
           && echo "$out" | grep -qE '^ +0 [|] +5 [|] +3 [|] +2 [|] +5 [|] +3$' && echo "$out" | grep -qE '^ +1 [|] +5 [|] +3 [|] +2 [|] +5 [|] +3$' \
           && echo "$out" | grep -qE '^ +2 [|] +5 [|] +4 [|] +1 [|] +5 [|] +4$' && echo "$out" | grep -qE '^ +10 [|] +5 [|] +4 [|] +1 [|] +5 [|] +4$' \
           && echo "$out" | grep -q "^GAP TOLERANCE MEASURE DONE"; then
            echo "  ok   step 5 connect diagnose, $pass run: no served cell in the tract, a node 16 cells and one 2 cells from coverage, a 2-cell gap, and a tract apart beyond 10 cells each named; the example ZCTAs listed; each cause saved, and the carrier ZCTA a 2-cell gap keeps counted from N = 2"
        else
            echo "  FAIL step 5 connect diagnose, $pass run"
            echo "$out" | tail -25 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DELETE FROM step5_connect_cause_tbl WHERE provider_id = 900004" >/dev/null 2>&1
    P -f geo/carrier_nodes/coverage_gap_tolerance.sql >"$log" 2>&1
    if grep -q "step5_connect_cause_tbl is not from the current step5_node_site_tbl" "$log" && ! grep -q "GAP TOLERANCE MEASURE DONE" "$log"; then
        echo "  ok   gap tolerance, a cause table missing a pair of step 5: stops"
    else
        echo "  FAIL gap tolerance, a cause table missing a pair of step 5"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "COMMENT ON TABLE step5_connect_cause_tbl IS 'someone else'" >/dev/null 2>&1
    out=$(cd5)
    if echo "$out" | grep -q "^STEP 5 CONNECT DIAGNOSE NOT DONE: step5_connect_cause_tbl exists and was not built by this program. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT count(*) FROM step5_connect_cause_tbl")" = 4 ]; then
        echo "  ok   step 5 connect diagnose, a step5_connect_cause_tbl it did not build: stops before measuring, drops nothing"
    else
        echo "  FAIL step 5 connect diagnose, a cause table it did not build"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE step5_connect_cause_tbl" >/dev/null 2>&1
    out=$(cd5 --zctas 6650)
    if echo "$out" | grep -q "^STEP 5 CONNECT DIAGNOSE NOT DONE: --zctas takes five-digit ZCTAs"; then
        echo "  ok   step 5 connect diagnose, a malformed ZCTA: stops"
    else
        echo "  FAIL step 5 connect diagnose, a malformed ZCTA"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    P -q -c "ALTER TABLE carrier_hex_tract_tbl RENAME TO carrier_hex_tract_x" >/dev/null 2>&1
    out=$(cd5)
    P -q -c "ALTER TABLE carrier_hex_tract_x RENAME TO carrier_hex_tract_tbl" >/dev/null 2>&1
    if echo "$out" | grep -q "^STEP 5 CONNECT DIAGNOSE NOT DONE: these are missing: carrier_hex_tract_tbl"; then
        echo "  ok   step 5 connect diagnose, carrier_hex_tract_tbl missing: stops and names it"
    else
        echo "  FAIL step 5 connect diagnose, carrier_hex_tract_tbl missing"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DELETE FROM step5_node_site_tbl WHERE provider_id IN (900003, 900004, 900005)" -c "DELETE FROM carrier_hex_tract_tbl WHERE provider_id IN (900003, 900004, 900005)" \
         -c "DELETE FROM tract_zcta_tbl WHERE tract_geoid IN ('08001000031', '08001000032')" -c "DELETE FROM census_tract_tbl WHERE tract_geoid IN ('08001000031', '08001000032', '08001000034')" \
         -c "DELETE FROM headend_node_tbl WHERE node_id IN (31, 32, 33)" >/dev/null 2>&1
    s8() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" NODE_ZCTA_CACHE="$s8cache" GEOCODER_RETRY_SECONDS=0 "$@" python3 geo/carrier_nodes/step8_ip_zip.py; }
    s8cache=$(mktemp -u)
    s8calls=$(mktemp)
    s8q="SELECT string_agg(network || ':' || node_id || ':' || zip || ':' || zip_kind, ',' ORDER BY network, node_id, zip) FROM ip_zip_tbl"
    s8want="10.1.0.0/24:2:80001:ZCTA,10.1.0.0/24:2:80002:ZCTA,10.1.0.0/24:2:80009:ZCTA,10.1.1.0/24:1:80009:ZCTA,10.1.7.0/24:4:80009:ZCTA,10.1.16.0/24:20:20004:ZCTA the node sits in,10.1.17.0/24:2:80001:ZCTA,10.1.17.0/24:2:80002:ZCTA,10.1.17.0/24:2:80009:ZCTA,10.1.19.0/24:20:20004:ZCTA the node sits in"
    out=$(s8 CENSUS_GEOCODER_URL=http://127.0.0.1:9 2>&1)
    if echo "$out" | grep -q "^STEP 8 NOT DONE: the Census geocoder did not answer for 38.898640, -77.036530" \
       && [ "$(P -At -c "SELECT to_regclass('ip_zip_tbl') IS NULL")" = t ]; then
        echo "  ok   step 8, the geocoder unreachable: stops, builds nothing"
    else
        echo "  FAIL step 8, the geocoder unreachable"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    python3 geo/carrier_nodes/census_geocoder_mock.py 18771 "$s8calls" &
    gmock=$!
    sleep 1
    for pass in first again; do
        out=$(s8 CENSUS_GEOCODER_URL=http://127.0.0.1:18771 2>&1)
        if [ "$pass" = first ]; then asked=2; else asked=0; fi
        if echo "$out" | grep -q "^STEP 8 DONE: 6 placed ranges, 6 with a ZIP, 10 rows in ip_zip_tbl$" \
           && echo "$out" | grep -q "^2 nodes holding placed ranges serve no tract; $((2 - asked)) of their points already answered in .*, $asked to ask$" \
           && echo "$out" | grep -qE '^ a. the ZIPs its nodes serve +[|] +4$' && echo "$out" | grep -qE '^ b. the ZCTA its node sits in +[|] +2$' \
           && [ "$(P -At -c "$s8q")" = "$s8want" ] && [ "$(wc -l < "$s8calls")" = 2 ]; then
            echo "  ok   step 8, $pass run: ranges get the ZIPs of their nodes, both groups; node 20, serving no tract, gives the ZCTA it sits in; node 5 in no ZCTA gives none; answers kept, asked once"
        else
            echo "  FAIL step 8, $pass run: got $(P -At -c "$s8q")"
            echo "$out" | tail -6 | sed 's/^/        /'
            status=1
        fi
    done
    kill $gmock 2>/dev/null
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/pipeline_result_checks.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "^RESULT CHECKS: 5 PASS, 0 FAIL, 1 SKIP$" "$log" \
           && grep -q "^PASS  C1  3 carrier ZCTAs in the first pass, 3 in the second, 0 lost$" "$log" \
           && grep -q "^SKIP  C2  " "$log" && grep -q "^PASS  C3  6 placed ranges, 6 in ip_zip_tbl, 0 with no ZIP" "$log" \
           && grep -q "^PASS  C4  18 ranges in scope; 0 with no outcome" "$log" && grep -q "^PASS  C5  " "$log" && grep -q "^PASS  C6  " "$log" \
           && ! grep -q "Output format" "$log"; then
            echo "  ok   result checks, $pass run: all pass, Bent Street skipped where its buildings are absent"
        else
            echo "  FAIL result checks, $pass run"
            tail -12 "$log" | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "INSERT INTO headend_node_member_tbl VALUES (2, 900001, 'broadband', 'building', 'w29869997')" \
         -c "UPDATE headend_node_tbl SET basis = 'city centroid' WHERE node_id = 20" \
         -c "DELETE FROM node_zcta_tbl WHERE zcta = '80001'" -c "DELETE FROM node_zip_tbl WHERE node_id = 2 AND zip = '80002'" >/dev/null 2>&1
    P -P pager=off -f geo/carrier_nodes/pipeline_result_checks.sql >"$log" 2>&1
    rc=$?
    if [ "$rc" != 0 ] && grep -q "RESULT CHECKS FAILED: C1, C2, C5, C6" "$log" && grep -q "^RESULT CHECKS: 2 PASS, 4 FAIL, 0 SKIP$" "$log" \
       && grep -q "^FAIL  C1  3 carrier ZCTAs in the first pass, 2 in the second, 1 lost$" "$log" \
       && grep -q "^FAIL  C2  185 Bent Street in nodes of 900001, 250 Bent Street in nodes of none$" "$log" \
       && grep -q "^FAIL  C5  2 ranges placed at a city centroid node$" "$log" \
       && grep -q "^FAIL  C6  2 rows of ip_zip_tbl give a ZIP no longer in the ZIP set of their node$" "$log"; then
        echo "  ok   result checks, broken data: a lost carrier ZCTA, a wrong carrier at Bent Street, ranges at a city centroid node and a stale ZIP each fail, and the file stops"
    else
        echo "  FAIL result checks, broken data"
        tail -12 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "DELETE FROM headend_node_member_tbl WHERE member_id = 'w29869997'" -c "UPDATE headend_node_tbl SET basis = 'devices' WHERE node_id = 20" >/dev/null 2>&1
    P -f geo/carrier_nodes/step7_node_zcta.sql >"$log" 2>&1
    printf 'lat,lon,zcta,answered_at\n38.898640,-77.036530,,2026-12-08 00:00:00\n39.000000,-104.090700,,2026-12-08 00:00:00\n' > "$s8cache"
    out=$(s8 CENSUS_GEOCODER_URL=http://127.0.0.1:9 2>&1)
    P -P pager=off -f geo/carrier_nodes/pipeline_result_checks.sql >"$log" 2>&1
    if echo "$out" | grep -q "^STEP 8 DONE: 6 placed ranges, 4 with a ZIP, 8 rows in ip_zip_tbl$" \
       && echo "$out" | grep -qE '^ c. no ZIP: its nodes serve no tract and sit in no ZCTA +[|] +2$' \
       && grep -q "^PASS  C3  6 placed ranges, 4 in ip_zip_tbl, 2 with no ZIP because their nodes serve no tract and sit in no ZCTA; 0 missing, 0 not placed$" "$log"; then
        echo "  ok   step 8, node 20 in no ZCTA by the kept answers, nothing asked: its 2 ranges have no ZIP and are counted, and C3 passes"
    else
        echo "  FAIL step 8, a node in no ZCTA"
        echo "$out" | tail -4 | sed 's/^/        /'
        tail -8 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "CREATE TABLE ip_zip_x (x integer)" -c "DROP TABLE ip_zip_tbl" -c "ALTER TABLE ip_zip_x RENAME TO ip_zip_tbl" >/dev/null 2>&1
    out=$(s8 CENSUS_GEOCODER_URL=http://127.0.0.1:9 2>&1)
    if echo "$out" | grep -q "^STEP 8 NOT DONE: ip_zip_tbl exists and was not built by step8_ip_zip.py. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT count(*) FROM information_schema.columns WHERE table_name = 'ip_zip_tbl' AND column_name = 'x'")" = 1 ]; then
        echo "  ok   step 8, a table of the same name it did not build: stops, drops nothing"
    else
        echo "  FAIL step 8, a table of the same name it did not build"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE ip_zip_tbl" >/dev/null 2>&1
    rm -f "$s8cache" "$s8calls"
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/node_role_measure.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
           && grep -qE '^ broadband +[|] infrastructure +[|] +2 [|] +0 [|] +0 [|] +2 [|] +2 [|] +2$' "$log" \
           && grep -qE '^ broadband +[|] customer proximate +[|] +3 [|] +0 [|] +5 [|] +1 [|]' "$log" \
           && grep -qE '^ broadband +[|] +2 [|] +1 [|] +1 [|] +155.5$' "$log" \
           && grep -qE '^ broadband +[|] +0$' "$log" \
           && grep -qE '^ +3 [|] +900001 [|] Testco +[|] broadband +[|] +1 [|] +1 [|] +1 [|]' "$log" \
           && grep -qE '^ +4 [|] +900001 [|] Testco +[|] broadband +[|] +1 [|] +1 [|] +0 [|]' "$log" \
           && ! grep -q "RULING 1" "$log" \
           && grep -q "NODE ROLE MEASURE DONE" "$log"; then
            echo "  ok   node role measure, $pass run: infrastructure by ranges alone, one tract moving to the next node, one left unplaced"
        else
            echo "  FAIL node role measure, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/NODE ROLES and/,$p' "$log" | head -70 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DELETE FROM ip_node_tbl WHERE node_id IN (20, 21, 22, 23)" -c "DELETE FROM headend_node_tbl WHERE node_id IN (20, 21, 22, 23)" >/dev/null 2>&1
    P -q -c "INSERT INTO headend_node_tbl (node_id, provider_id, merge_group, lat, lon, basis) VALUES (7, 900001, 'broadband', 39.0, -104.0884, 'devices'), (8, 900001, 'broadband', 39.0, -103.7653, 'devices'), (9, 900001, 'broadband', 39.0, -103.70, 'devices'), (10, 900002, 'broadband', 39.0, -99.9826, 'devices')" \
         -c "INSERT INTO node_zcta_tbl (node_id, provider_id, merge_group, zcta, technologies, tracts) VALUES (8, 900001, 'broadband', '80001', '{50}', 1), (9, 900001, 'broadband', '80001', '{50}', 1)" \
         -c "INSERT INTO ip_node_tbl (network, provider_id, merge_group, node_id, km) VALUES ('10.2.0.0/24', 900001, 'broadband', 7, 0.1), ('10.2.1.0/24', 900001, 'broadband', 7, 0.2)" >/dev/null 2>&1
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/node_overlap_measure.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
           && grep -qE '^ broadband +[|] +0 [|] +2 [|] +1 [|] +2 [|] +3$' "$log" \
           && grep -qE '^ broadband +[|] +9 [|] +4 [|] +6$' "$log" \
           && grep -qE '^ dsl +[|] +1 [|] +0 [|] +0$' "$log" \
           && grep -qE '^ broadband +[|] c. 5 to 10 km +[|] +1$' "$log" \
           && grep -qE '^ broadband +[|] e. 25 km or more +[|] +1$' "$log" \
           && grep -qE '^ broadband +[|] a. under 2 km +[|] +1 [|] +2$' "$log" \
           && grep -qE '^ broadband +[|] e. none within 25 km +[|] +2 [|] +0$' "$log" \
           && grep -qE '^ dsl +[|] e. none within 25 km +[|] +1 [|] +1$' "$log" \
           && grep -qE '^ broadband +[|] devices +[|] +9 [|] +3 [|] +2$' "$log" \
           && grep -q "NODE OVERLAP MEASURE DONE" "$log"; then
            echo "  ok   overlap measure, $pass run: pairs by distance, a ZIP shared by three nodes up to 8.6 km apart, a node serving no ZIP 1 km from one that does, holding 2 ranges"
        else
            echo "  FAIL overlap measure, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/1. PAIRS OF NODES/,$p' "$log" | head -60 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DELETE FROM ip_node_tbl WHERE node_id = 7" -c "DELETE FROM node_zcta_tbl WHERE node_id IN (8, 9)" -c "DELETE FROM headend_node_tbl WHERE node_id IN (7, 8, 9, 10)" >/dev/null 2>&1
    P -q -c "DROP TABLE ip_node_tbl" -c "CREATE TABLE ip_node_tbl (x integer)" -c "INSERT INTO ip_node_tbl VALUES (7)" >/dev/null 2>&1
    P -f geo/carrier_nodes/step6_ip_node.sql >"$log" 2>&1
    if grep -q "these tables exist and were not built by step6_ip_node.sql: ip_node_tbl. NOTHING WAS DROPPED" "$log" \
       && [ "$(P -At -c "SELECT x FROM ip_node_tbl")" = 7 ] \
       && [ "$(P -At -c "SELECT count(*) FROM ip_node_range_tbl")" = 18 ]; then
        echo "  ok   step 6, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL step 6, a table of the same name it did not build"
        tail -4 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE ip_node_tbl" -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, isp, status, mobile_transit, lat, lon) VALUES ('10.1.0.0/24', 'Testco Fiber', 'success', 'f', 39.0, -103.0)" >/dev/null 2>&1
    P -f geo/carrier_nodes/step6_ip_node.sql >"$log" 2>&1
    if grep -q "1 networks appear more than once among the fixed ranges with a location" "$log" \
       && [ "$(P -At -c "SELECT to_regclass('ip_node_tbl') IS NULL")" = t ] \
       && [ "$(P -At -c "SELECT count(*) FROM ip_node_range_tbl")" = 18 ]; then
        echo "  ok   step 6, a network twice in the probe table: stops, and builds nothing"
    else
        echo "  FAIL step 6, a network twice in the probe table"
        tail -4 "$log" | sed 's/^/        /'
        status=1
    fi
else
    status=1
fi

echo
lap
echo "SUITE 9 of 16: nodes closer than the minimum separation, read only"
if fresh_db; then
    step "fixture, close and far sites, spread city groups" geo/carrier_nodes/node_proximity_fixture.sql
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/node_proximity_measure.sql >"$log" 2>&1
        if grep -qE '^psql:.*(ERROR|FATAL)' "$log"; then
            echo "  FAIL measure, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            status=1
        elif grep -qE '^ itdk_node and itdk_node +[|] +2 [|] +1 [|] +1 [|]' "$log" \
             && grep -qE '^ itdk_node and osm_exchange +[|] +1 [|] +0 [|] +1 [|]' "$log" \
             && grep -qE '^ +10 [|] +6 [|] +1$' "$log" \
             && grep -qE '^ a. one point +[|] +1 [|] +2 [|]' "$log" \
             && grep -qE '^ b. all within the minimum separation of the mean +[|] +1 [|] +2 [|]' "$log" \
             && grep -qE '^ c. spread up to 5 km from the mean +[|] +1 [|] +3 [|]' "$log"; then
            echo "  ok   measure, $pass run: 3 close pairs, 6 sites, 3 city groups, as laid out"
        else
            echo "  FAIL measure, $pass run: counts differ from the fixture layout"
            sed -n '/PART 1/,$p' "$log" | head -30 | sed 's/^/        /'
            status=1
        fi
    done
else
    status=1
fi

echo
lap
echo "SUITE 10 of 16: OSM addresses from Nominatim, against a local stand in"
if fresh_db; then
    step "fixture, seven attributed buildings and one not" geo/carrier_nodes/osm_exchange_addr_fill_fixture.sql
    fill=$(mktemp -d)
    python3 geo/carrier_nodes/nominatim_mock.py 18765 "$fill/log" &
    mock=$!
    sleep 1
    run_fill() {
        env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
            NOMINATIM_URL=http://127.0.0.1:18765 NOMINATIM_PAUSE=0.05 NOMINATIM_RETRY_SLEEP=0.01 \
            ADDR_FILL_CSV="$fill/fill.csv" python3 geo/carrier_nodes/osm_exchange_addr_fill.py 2>&1
    }
    out=$(run_fill)
    if echo "$out" | grep -q "^7 buildings need an address, 0 already answered" \
       && echo "$out" | grep -qE '^ a. same building +[|] +2 [|] +2 [|] +0 [|] +0$' \
       && echo "$out" | grep -qE '^ b. within 50 m +[|] +1 [|] +1 [|] +0 [|] +0$' \
       && echo "$out" | grep -qE '^ d. 200 m to 2.0 km +[|] +1 [|] +0 [|] +1 [|] +0$' \
       && echo "$out" | grep -qE '^ e. over 2.0 km +[|] +1 [|] +1 [|] +0 [|] +0$' \
       && echo "$out" | grep -qE '^ f. error +[|] +1 [|]' \
       && echo "$out" | grep -qE '^ f. no result +[|] +1 [|]' \
       && echo "$out" | grep -qE '^ Verizon +[|] +8 [|] +1 [|] +3 [|] +4$' \
       && echo "$out" | grep -q "^OSM ADDRESS FILL NOT DONE: 1 of 7 requests failed" \
       && ! grep -qE '^40.0[78] ' "$fill/log" \
       && [ "$(grep -c 'TruGeo-carrier-nodes' "$fill/log")" = "$(wc -l < "$fill/log")" ]; then
        echo "  ok   address fill, first run: every answer kind, the error reported, the addressed and unattributed buildings not asked"
    else
        echo "  FAIL address fill, first run"
        echo "$out" | tail -30 | sed 's/^/        /'
        status=1
    fi
    : > "$fill/log"
    out=$(run_fill)
    if echo "$out" | grep -q "^7 buildings need an address, 6 already answered" \
       && [ "$(grep -c '^40.06 ' "$fill/log")" = "$(wc -l < "$fill/log")" ] \
       && echo "$out" | grep -q "^OSM ADDRESS FILL NOT DONE: 1 of 1 requests failed"; then
        echo "  ok   address fill, again run: resumes and asks only for the failed building"
    else
        echo "  FAIL address fill, again run"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    run_llm() {
        env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
            NOMINATIM_URL=http://127.0.0.1:18765 NOMINATIM_PAUSE=0.05 NOMINATIM_RETRY_SLEEP=0.01 \
            LLM_API_URL=http://127.0.0.1:18765/v1/chat/completions LLM_API_KEY=fixture-key \
            LLM_MODEL=fixture-model ADDR_LLM_CSV="$fill/llm.csv" LLM_RETRY_SLEEP=0.01 \
            GEMINI_API_KEY= GOOGLE_API_KEY= GEMINI_KEY= GOOGLE_GENAI_API_KEY= GOOGLE_AI_API_KEY= GOOGLE_GEMINI_API_KEY= GENAI_API_KEY= GROQ_API_KEY= OPENROUTER_API_KEY= ANTHROPIC_API_KEY= OPENAI_API_KEY= LLM_MODELS= \
            LLM_ENV_FILE="$fill/none.env" "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_addr_llm.py 2>&1
    }
    printf '%s\n' \
        'osm_id,llm_status,llm_address,llm_reason,geocode_status,geo_lat,geo_lon,km_from_building,accepted,model,fetched_at' \
        'w5,address,"12 Accept Street, Ayer, MA 01432",listed,found,40.0508,-71.0,1.2,f,old-model,2026-11-30T00:00:00+0000' \
        'w6,address,"1 Far Street, Boston, MA 02110",a guess,found,41.0,-71.0,106.6,f,old-model,2026-11-30T00:00:00+0000' \
        > "$fill/llm.csv"
    : > "$fill/log"
    out=$(run_llm)
    if echo "$out" | grep -qE "4 buildings need an address, 1 already settled in .*, 3 to ask" \
       && echo "$out" | grep -q "^converted .* the original is kept as .*llm.csv.v1.bak" \
       && [ -f "$fill/llm.csv.v1.bak" ] \
       && echo "$out" | grep -q "^1 answers rejected under an earlier, lower limit are within 2.0 km and are accepted without asking again" \
       && echo "$out" | grep -qE '^ address +[|] found +[|] +2 [|] +1 [|]' \
       && echo "$out" | grep -qE '^ unknown +[|] +[|] +1 [|] +0 [|]' \
       && echo "$out" | grep -qE '^ error +[|] +[|] +1 [|] +0 [|]' \
       && echo "$out" | grep -q "^asking about all 3 buildings in one request" \
       && echo "$out" | grep -q "^  the LLM request failed, openai:fixture-model HTTP 429; waiting" \
       && echo "$out" | grep -q "^the reply answered 2 of 3 buildings" \
       && echo "$out" | grep -qE '^ w6 +[|] 1 Far Street, Boston, MA 02110 [|]' \
       && echo "$out" | grep -qE '^ a. osm tags +[|] +1$' \
       && echo "$out" | grep -qE '^ b. nominatim +[|] +3$' \
       && echo "$out" | grep -qE '^ c. llm, verified +[|] +1$' \
       && echo "$out" | grep -qE '^ d. none +[|] +3$' \
       && echo "$out" | grep -q "^OSM ADDRESS LLM NOT DONE: 1 of 3 buildings failed" \
       && [ "$(grep -c '^llm Bearer fixture-key' "$fill/log")" = 2 ] \
       && [ "$(grep -c '^search TruGeo-carrier-nodes' "$fill/log")" = 1 ]; then
        echo "  ok   LLM addresses, first run: an old file converted, a 1.2 km answer accepted without asking, the 110 km one asked again once, one unknown, one left out"
    else
        echo "  FAIL LLM addresses, first run"
        echo "$out" | tail -40 | sed 's/^/        /'
        status=1
    fi
    : > "$fill/log"
    out=$(run_llm)
    if echo "$out" | grep -qE "4 buildings need an address, 3 already settled in .*, 1 to ask" \
       && echo "$out" | grep -q "^asking about all 1 buildings in one request" \
       && [ "$(grep -c '^llm ' "$fill/log")" = 3 ] \
       && echo "$out" | grep -q "openai:fixture-model failed: openai:fixture-model ValueError: an empty reply; switching model" \
       && ! grep -q '^search ' "$fill/log" \
       && echo "$out" | grep -q "^OSM ADDRESS LLM NOT DONE: 1 of 1 buildings failed"; then
        echo "  ok   LLM addresses, again run: only the one building not yet answered is asked, an empty reply tried 3 times; the far answer is not asked a third time"
    else
        echo "  FAIL LLM addresses, again run"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    nokey() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" NOMINATIM_URL=http://127.0.0.1:18765 NOMINATIM_PAUSE=0.05 \
              ADDR_LLM_CSV="$fill/llm.csv" LLM_RETRY_SLEEP=0.01 LLM_API_URL= LLM_API_KEY= LLM_MODEL= LLM_MODELS= \
              GEMINI_API_KEY= GOOGLE_API_KEY= GEMINI_KEY= GOOGLE_GENAI_API_KEY= GOOGLE_AI_API_KEY= GOOGLE_GEMINI_API_KEY= GENAI_API_KEY= GROQ_API_KEY= OPENROUTER_API_KEY= ANTHROPIC_API_KEY= OPENAI_API_KEY= \
              "$@" "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_addr_llm.py 2>&1; }
    : > "$fill/log"
    rows_before=$(wc -l < "$fill/llm.csv")
    for pass in first again; do
    out=$(nokey LLM_ENV_FILE="$fill/none.env")
    if echo "$out" | grep -q "^OSM ADDRESS LLM NOT DONE: 1 buildings need an LLM answer and no model is configured, in the shell or in $fill/none.env$" \
       && ! grep -q '^llm ' "$fill/log" && [ "$(wc -l < "$fill/llm.csv")" = "$rows_before" ]; then
        echo "  ok   LLM addresses, $pass run, a building left and no model in the shell or the key file: stops, names the file, calls nothing, writes nothing"
    else
        echo "  FAIL LLM addresses, $pass run, a building left and no model"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    done
    printf 'LLM_API_URL=http://127.0.0.1:18765/v1/chat/completions\nLLM_API_KEY=fixture-key\nLLM_MODEL=fixture-model\n' > "$fill/keys.env"
    out=$(nokey LLM_ENV_FILE="$fill/keys.env")
    if echo "$out" | grep -q "LLM: LLM_API_URL, LLM_API_KEY, LLM_MODEL read from $fill/keys.env" \
       && echo "$out" | grep -q "^asking about all 1 buildings in one request" && grep -q '^llm Bearer fixture-key' "$fill/log"; then
        echo "  ok   LLM addresses, the settings only in the key file: read from it and the building asked (boris's rerun of 2026-12-08 stopped here)"
    else
        echo "  FAIL LLM addresses, the settings only in the key file"
        echo "$out" | tail -6 | sed 's/^/        /'
        status=1
    fi
    left_id=$(awk -F, 'NR > 1 { last[$1] = $2 } END { for (k in last) if (last[k] == "error") print k }' "$fill/llm.csv")
    echo "$left_id,unknown,,fixture,,,,,f,fixture,2026-12-08T00:00:00+0000,2.0" >> "$fill/llm.csv"
    : > "$fill/log"
    for pass in first again; do
    out=$(nokey LLM_ENV_FILE="$fill/none.env")
    if [ -n "$left_id" ] && echo "$out" | grep -q "^OSM ADDRESS LLM DONE: 4 buildings in osm_exchange_addr_llm_tbl" \
       && ! grep -q '^llm ' "$fill/log"; then
        echo "  ok   LLM addresses, $pass run, nothing left to ask and no model: runs without one and ends DONE"
    else
        echo "  FAIL LLM addresses, $pass run, nothing left to ask and no model (left $left_id)"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    done
    kill "$mock" 2>/dev/null
    wait "$mock" 2>/dev/null
    rm -rf "$fill"
else
    status=1
fi

echo
lap
echo "SUITE 11 of 16: merging devices and buildings into headend and CO nodes"
if fresh_db; then
    step "fixture, Newton and Brookline COs, a building chain, two carriers" geo/carrier_nodes/carrier_node_merge_fixture.sql
    prev=""
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              python3 geo/carrier_nodes/carrier_node_merge.py --devices last-hop 2>&1)
        sig=$(P -At -c "SELECT md5(string_agg(t::text, ',' ORDER BY node_id)) FROM headend_node_tbl t" \
                    -c "SELECT md5(string_agg(t::text, ',' ORDER BY node_id, member_kind, member_id)) FROM headend_node_member_tbl t" 2>&1)
        if echo "$out" | grep -q "^NODE MERGE DONE: 17 nodes in headend_node_tbl, device rule last carrier hop only" \
           && echo "$out" | grep -q "^device rule: last carrier hop only" \
           && echo "$out" | grep -q "NOTICE:  last carrier hops taken from the landmark traces and the range traces" \
           && echo "$out" | grep -qE '^ operator_named +[|] +10 [|] +4 [|] +3 [|] +1 [|] +1$' \
           && echo "$out" | grep -qE '^ broadband +[|] not the last carrier hop of any traceroute +[|] +6$' \
           && [ "$(P -At -c "SELECT string_agg(node_ip::text, ',' ORDER BY node_ip) FROM headend_node_excluded_tbl WHERE reason = 'not the last carrier hop of any traceroute'")" = "10.0.0.30,10.0.0.31,10.0.0.32,10.0.0.33,10.0.0.35,10.0.0.36" ] \
           && [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl WHERE member_id = '10.0.0.34'")" = 1 ] \
           && [ "$(P -At -c "SELECT obj_description('headend_node_tbl'::regclass, 'pg_class') LIKE '%Device rule: last carrier hop only.%'")" = t ] \
           && echo "$out" | grep -q "NOTICE:  all 4 merge checks pass" \
           && echo "$out" | grep -qE '^ broadband +[|] building +[|] +5 [|] +9 [|] +3 [|]' \
           && echo "$out" | grep -qE '^ broadband +[|] devices +[|] +5 [|] +0 [|] +9 [|]' \
           && echo "$out" | grep -qE '^ broadband +[|] city centroid +[|] +2 [|] +0 [|] +3 [|]' \
           && echo "$out" | grep -qE '^ dsl +[|] building +[|] +5 [|] +5 [|] +3 [|]' \
           && echo "$out" | grep -qE '^ +1 [|] +0.699 [|] +0.699 [|] +1.299$' \
           && echo "$out" | grep -q "city centroid, 2 buildings of this carrier in that city" \
           && echo "$out" | grep -q "city centroid, the device has no city" \
           && ! echo "$out" | grep -q "no building of this carrier in that city" \
           && echo "$out" | grep -q "location grade region carries no building information" \
           && echo "$out" | grep -q "city centroid, the sole building of this carrier in that city is over 2.0 km away" \
           && echo "$out" | grep -q "^merged into 17 nodes, 10 devices left out" \
           && [ "$(P -At -c "SELECT n.basis || ':' || n.locality || ':' || n.lat || ':' || n.lon || ':' || string_agg(m.member_id || '=' || m.how, ',' ORDER BY m.member_id) FROM headend_node_tbl n JOIN headend_node_member_tbl m USING (node_id) WHERE n.node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = '10.0.0.8') GROUP BY n.node_id")" = "city centroid:Springfield:42.1015:-72.5898:10.0.0.18=city centroid node,10.0.0.8=city centroid node" ] \
           && [ "$(P -At -c "SELECT n.basis || ':' || n.locality || ':' || n.lat || ':' || string_agg(m.member_id || '=' || m.how, ',') FROM headend_node_tbl n JOIN headend_node_member_tbl m USING (node_id) WHERE n.node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = '10.0.0.21') GROUP BY n.node_id")" = "city centroid:Lexington:42.4135:10.0.0.21=city centroid node" ] \
           && [ "$(P -At -c "SELECT n.basis || ':' || round(n.lon::numeric, 6) || ':' || string_agg(m.member_id || '=' || m.how, ',' ORDER BY m.member_id) FROM headend_node_tbl n JOIN headend_node_member_tbl m USING (node_id) WHERE n.node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = '10.0.0.19') GROUP BY n.node_id")" = "devices:-71.294727:10.0.0.19=city centroid within the minimum separation of a node,10.0.0.2=device cluster,10.0.0.3=device cluster,10.0.0.4=device cluster" ] \
           && [ "$(P -At -c "SELECT string_agg(member_id, ',' ORDER BY member_id) FROM headend_node_member_tbl WHERE node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = '10.0.0.11' AND merge_group = 'broadband')")" = "10.0.0.1,10.0.0.11,w1,w2,w23" ] \
           && [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl WHERE member_id = 'w1'")" = 2 ] \
           && [ "$(P -At -c "SELECT string_agg(member_id, ',' ORDER BY member_id) FROM headend_node_member_tbl WHERE node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = 'w24')")" = "w24,w5" ] \
           && [ "$(P -At -c "SELECT count(DISTINCT node_id) FROM headend_node_member_tbl WHERE member_id IN ('10.0.0.13', '10.0.0.14')")" = 1 ] \
           && [ "$(P -At -c "SELECT string_agg(member_id || ':' || how, ',' ORDER BY member_id) FROM headend_node_member_tbl WHERE node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = 'w20')")" = "10.0.0.16:city centroid to the sole building in the city,w20:primary building" ] \
           && [ "$(P -At -c "SELECT string_agg(member_id || ':' || how, ',' ORDER BY member_id) FROM headend_node_member_tbl WHERE node_id = (SELECT node_id FROM headend_node_member_tbl WHERE member_id = 'w21')")" = "10.0.0.17:device to building,w21:primary building" ] \
           && [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl WHERE member_id = 'w22'")" = 0 ] \
           && { [ -z "$prev" ] || [ "$prev" = "$sig" ]; }; then
            echo "  ok   node merge, $pass run, --devices last-hop: 17 nodes, only last carrier hops by a landmark or mtr range trace, a city centroid node where the carrier has no building, a centroid within the separation of a node joins it without moving it, one beyond it gets its own node, two Newton COs kept apart, a building attributed by the LLM joined, the chain refused, DSL apart, the pair the first grid missed joined, a city from Nominatim, a BDC-attributed CO, same result each run"
        else
            echo "  FAIL node merge, $pass run"
            echo "$out" | tail -40 | sed 's/^/        /'
            status=1
        fi
        prev="$sig"
    done
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py --devices all 2>&1)
    allsig=$(P -At -c "SELECT md5(string_agg(t::text, ',' ORDER BY node_id)) FROM headend_node_tbl t" \
                   -c "SELECT md5(string_agg(t::text, ',' ORDER BY node_id, member_kind, member_id)) FROM headend_node_member_tbl t" 2>&1)
    if echo "$out" | grep -q "^NODE MERGE DONE: 23 nodes in headend_node_tbl, device rule all devices" \
       && echo "$out" | grep -qE "^ +[0-9]+s  NOTICE:  last carrier hops taken from the landmark traces and the range traces$" \
       && echo "$out" | grep -q "^building the inputs, carrier_node_inputs.sql; its notices follow as they come$" \
       && echo "$out" | grep -q "^merged into 23 nodes, 4 devices left out" \
       && ! echo "$out" | grep -q "not the last carrier hop" \
       && [ "$(P -At -c "SELECT count(DISTINCT node_id) FROM headend_node_member_tbl WHERE member_id LIKE '10.0.0.3_'")" = 7 ]; then
        echo "  ok   node merge, --devices all: every device again, 23 nodes, 4 left out; the input notices shown as they come, with the seconds taken"
    else
        echo "  FAIL node merge, --devices all"
        echo "$out" | tail -20 | sed 's/^/        /'
        status=1
    fi
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py 2>&1)
    sig=$(P -At -c "SELECT md5(string_agg(t::text, ',' ORDER BY node_id)) FROM headend_node_tbl t" \
                -c "SELECT md5(string_agg(t::text, ',' ORDER BY node_id, member_kind, member_id)) FROM headend_node_member_tbl t" 2>&1)
    if echo "$out" | grep -q "^NODE MERGE DONE: 23 nodes in headend_node_tbl, device rule all devices" \
       && echo "$out" | grep -q "^device rule: all devices" && [ "$allsig" = "$sig" ]; then
        echo "  ok   node merge, the default: all devices, identical to --devices all"
    else
        echo "  FAIL node merge, the default"
        echo "$out" | tail -6 | sed 's/^/        /'
        status=1
    fi
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py --devices some 2>&1)
    if echo "$out" | grep -q "^NODE MERGE NOT DONE: the only argument is --devices edge, --devices last-hop or --devices all" \
       && [ "$(P -At -c "SELECT count(*) FROM headend_node_tbl")" = 23 ]; then
        echo "  ok   node merge, an unknown argument: stops, and replaces nothing"
    else
        echo "  FAIL node merge, an unknown argument"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    P -q -c "INSERT INTO fcc_earth_station_site_tbl (site_id, applicant, callsigns, antennas, lat, lon, state, zip, outcome) VALUES ('es:E9@41.0000,-73.0000', 'P1 Cable Inc', 'E9', 2, 41.0, -73.0, 'CT', '06000', 'a. attributed')" \
         -c "INSERT INTO fcc_earth_station_attr_tbl VALUES ('es:E9@41.0000,-73.0000', 1, 50, 0, 'licensee P1 Cable Inc')" >/dev/null 2>&1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py --devices all 2>&1)
    if echo "$out" | grep -q "^NODE MERGE DONE: 24 nodes in headend_node_tbl, device rule all devices" \
       && echo "$out" | grep -qE '^ buildings, fcc earth station +[|] broadband +[|] +1 [|] +1$' \
       && [ "$(P -At -c "SELECT n.basis || ':' || n.osm_id || ':' || n.provider_id || ':' || n.merge_group || ':' || n.lat || ':' || n.lon FROM headend_node_tbl n JOIN headend_node_member_tbl m USING (node_id) WHERE m.member_id = 'es:E9@41.0000,-73.0000'")" = "building:es:E9@41.0000,-73.0000:1:broadband:41:-73" ]; then
        echo "  ok   node merge, an FCC earth station site of a carrier: a building of its own node, 24 nodes"
    else
        echo "  FAIL node merge, an FCC earth station site"
        echo "$out" | grep -iE 'error|buildings,|NODE MERGE' | head -12 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DELETE FROM fcc_earth_station_attr_tbl" -c "DELETE FROM fcc_earth_station_site_tbl" >/dev/null 2>&1
    env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
        python3 geo/carrier_nodes/carrier_node_merge.py --devices all >/dev/null 2>&1
    P -q -c "ALTER TABLE ip2city_dbiplite_traceroute_tbl DROP COLUMN status" >/dev/null 2>&1
    P -f geo/carrier_nodes/carrier_node_inputs.sql >"$log" 2>&1
    if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
       && grep -q "last carrier hops taken from the landmark traces ONLY" "$log" \
       && [ "$(P -At -c "SELECT string_agg(DISTINCT last_hop::text, ',') FROM headend_node_device_tbl WHERE node_ip = '10.0.0.34'")" = false ]; then
        echo "  ok   node inputs, range traces without a status column: landmark traces only, said so"
    else
        echo "  FAIL node inputs, range traces without a status column"
        tail -6 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "ALTER TABLE ovt_places_usa_ip_trace RENAME COLUMN status TO status_x" >/dev/null 2>&1
    P -f geo/carrier_nodes/carrier_node_inputs.sql >"$log" 2>&1
    if grep -q "these columns are missing: ovt_places_usa_ip_trace.status" "$log" \
       && [ "$(P -At -c "SELECT count(*) FROM headend_node_device_tbl WHERE node_ip = '10.0.0.34'")" -ge 1 ]; then
        echo "  ok   node inputs, the landmark traces without status: stops, and replaces nothing"
    else
        echo "  FAIL node inputs, the landmark traces without status"
        tail -6 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "ALTER TABLE ovt_places_usa_ip_trace RENAME COLUMN status_x TO status" >/dev/null 2>&1
    P -q -c "DROP TABLE headend_node_close_pair_tbl" \
         -c "CREATE TABLE headend_node_close_pair_tbl (x integer)" \
         -c "INSERT INTO headend_node_close_pair_tbl VALUES (7)" \
         -c "CREATE VIEW someone_elses_view AS SELECT x FROM headend_node_close_pair_tbl" >/dev/null 2>&1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py 2>&1)
    if echo "$out" | grep -q "^NODE MERGE NOT DONE: these tables already exist and were not built by this program: headend_node_close_pair_tbl. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT x FROM someone_elses_view")" = 7 ] \
       && [ "$(P -At -c "SELECT count(*) FROM headend_node_tbl")" = 23 ]; then
        echo "  ok   node merge, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL node merge, a table of the same name it did not build"
        echo "$out" | tail -6 | sed 's/^/        /'
        status=1
    fi
    P -q -c "CREATE TABLE headend_node_device_tbl_x AS SELECT 1" -c "COMMENT ON TABLE headend_node_device_tbl IS 'someone else'" >/dev/null 2>&1
    P -f geo/carrier_nodes/carrier_node_inputs.sql >"$log" 2>&1
    if grep -q "these tables already exist and were not built by carrier_node_inputs.sql: headend_node_device_tbl. NOTHING WAS DROPPED" "$log" \
       && [ "$(P -At -c "SELECT obj_description('headend_node_device_tbl'::regclass, 'pg_class')")" = "someone else" ]; then
        echo "  ok   node inputs, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL node inputs, a table of the same name it did not build"
        tail -6 "$log" | sed 's/^/        /'
        status=1
    fi
else
    status=1
fi

echo
lap
echo "SUITE 12 of 16: exchange buildings attributed by the BDC DSL filer"
if fresh_db; then
    attrfix=$(mktemp)
    "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_bdc_attr_fixture.py > "$attrfix"
    step "fixture, one building per outcome" "$attrfix"
    rm -f "$attrfix"
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_bdc_attr.py 2>&1)
        got=$(P -At -c "SELECT string_agg(osm_id || ':' || coalesce(provider_id::text, '-') || ':' || left(outcome, 1), ',' ORDER BY osm_id) FROM osm_exchange_bdc_attr_tbl")
        bb=$(P -At -c "SELECT string_agg(osm_id || ':' || provider_id || ':' || array_to_string(technologies, '/') || ':' || ring, ',' ORDER BY osm_id, provider_id) FROM osm_exchange_bdc_bb_tbl")
        if echo "$out" | grep -q "^BDC ATTRIBUTION DONE: 8 buildings" \
           && [ "$got" = "x1:1:a,x10:-:e,x2:2:b,x3:-:c,x4:-:d,x5:-:e,x8:-:e,x9:-:e" ] \
           && [ "$bb" = "x10:7:50:1,x8:4:50:0,x9:5:40:0,x9:6:50:0" ] \
           && echo "$out" | grep -qE '^ cable or fibre +[|] +3 [|] +4 [|] +2 [|] +1$' \
           && echo "$out" | grep -qE '^ +2 [|] P2 Phone +[|] +1$'; then
            echo "  ok   BDC attribution, $pass run: DSL by the one filer in the cell or around it; cable and fibre by every filer in the cell, else around it"
        else
            echo "  FAIL BDC attribution, $pass run: got $got and $bb"
            echo "$out" | tail -12 | sed 's/^/        /'
            status=1
        fi
    done
    P -f geo/carrier_nodes/osm_building_attr.sql >"$log" 2>&1
    got=$(P -At -c "SELECT string_agg(osm_id || ':' || brand_name || ':' || attribution, ',' ORDER BY osm_id, brand_name) FROM osm_building_attr_tbl")
    if [ "$got" = "x1:P1 DSL:bdc dsl filer,x10:P7:bdc broadband filer,x2:P2 Phone:bdc dsl filer,x2:P2 Rural:bdc dsl filer,x6:P1 DSL:osm name,x8:P4:bdc broadband filer,x9:P5:bdc broadband filer,x9:P6:bdc broadband filer" ]; then
        echo "  ok   attributed buildings, by name and by BDC, each DSL brand, each cable and fibre filer"
    else
        echo "  FAIL attributed buildings: got $got"
        status=1
    fi
    opfix=$(mktemp)
    "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_operator_fixture.py > "$opfix"
    step "fixture, exchange buildings for Nominatim and the LLM" "$opfix"
    rm -f "$opfix"
    env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
        "${H3_PY:-python3}" geo/carrier_nodes/osm_exchange_bdc_attr.py >"$log" 2>&1
    opd=$(mktemp -d)
    python3 geo/carrier_nodes/osm_exchange_operator_mock.py 18771 "$opd/log" &
    omock=$!
    sleep 1
    run_op() {
        env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
            NOMINATIM_URL=http://127.0.0.1:18771 NOMINATIM_PAUSE=0.01 NOMINATIM_RETRY_SLEEP=0.01 \
            OPERATOR_NOMINATIM_CSV="$opd/nom.csv" OPERATOR_LLM_CSV="$opd/llm.csv" \
            OPERATOR_ANSWERS_CSV="$opd/answers.csv" OPERATOR_PENDING_PROMPT="$opd/pending.txt" OPERATOR_LLM_REPLIES="$opd/replies.txt" \
            LLM_RETRY_SLEEP=0.01 LLM_CHUNK_PAUSE=0 GEMINI_API_KEY= GOOGLE_API_KEY= GEMINI_KEY= GOOGLE_GENAI_API_KEY= GOOGLE_AI_API_KEY= GOOGLE_GEMINI_API_KEY= GENAI_API_KEY= GROQ_API_KEY= OPENROUTER_API_KEY= ANTHROPIC_API_KEY= OPENAI_API_KEY= LLM_MODELS= LLM_ENV_FILE="$opd/none.env" \
            "$@" python3 geo/carrier_nodes/osm_exchange_operator.py --chunk 3 $OPX 2>&1
    }
    OPX=
    opq="SELECT string_agg(osm_id || ':' || provider_id || ':' || array_to_string(technologies, '/') || ':' || source, ',' ORDER BY osm_id, provider_id) FROM osm_exchange_operator_tbl"
    oc="SELECT string_agg(left(outcome, 1) || '=' || n, ',' ORDER BY outcome) FROM (SELECT outcome, count(*) AS n FROM osm_exchange_operator_outcome_tbl GROUP BY 1) t"
    out=$(run_op LLM_API_URL= LLM_API_KEY= LLM_MODEL=)
    if echo "$out" | grep -q "^OSM OPERATOR NOT DONE: no LLM key is set, in the shell or in $opd/none.env; the Nominatim part is saved" \
       && echo "$out" | grep -q "^9 exchange buildings that neither OSM tags nor the BDC rules attribute; 7 have a carrier" \
       && echo "$out" | grep -q "were not asked" \
       && [ "$(P -At -c "$opq")" = "a211:4:10:nominatim tags,w101:3:10:nominatim tags" ] \
       && [ "$(P -At -c "$oc")" = "a=2,c=1,e=2,f=4" ] \
       && [ "$(grep -c '^lookup 6 1 TruGeo' "$opd/log")" = 1 ]; then
        echo "  ok   operator, Nominatim only: current tags accepted for a filing carrier, a tag for none rejected, one lookup for six ids, the BDC-attributed building not asked"
    else
        echo "  FAIL operator, Nominatim only"
        echo "$out" | tail -30 | sed 's/^/        /'
        P -At -c "$opq" -c "$oc" | sed 's/^/        /'
        status=1
    fi
    if echo "$out" | grep -q "or send the 7 buildings in $opd/pending.txt to Kiro, whose answers go in $opd/answers.csv$" \
       && [ "$(grep -c '^[0-9]*\. OSM id [a-z][0-9]*\. Latitude' "$opd/pending.txt")" = 7 ] \
       && grep -q '^1\. OSM id a204\. Latitude 41.4000000, longitude -95.8200000\. Name: none\. Address: 7 Main Street, Town NE 68000\. Carriers filing around it: P1 DSL/P1 Fiber; P3/P3 Telephone\.$' "$opd/pending.txt" \
       && grep -q "^NUMBER|UNKNOWN|short reason$" "$opd/pending.txt"; then
        echo "  ok   operator, no model: the 7 unanswered buildings written as one prompt with their OSM ids, and the remedy names it"
    else
        echo "  FAIL operator, no model: the pending prompt"
        echo "$out" | tail -3 | sed 's/^/        /'
        sed 's/^/        /' "$opd/pending.txt" 2>/dev/null | tail -9
        status=1
    fi
    before=$(P -At -c "$opq" -c "$oc")
    rm -f "$opd/pending.txt"
    llm_before=$(grep -c '^llm' "$opd/log")
    OPX=--prompt-only
    out=$(run_op LLM_API_URL=http://127.0.0.1:18771/v1/chat/completions LLM_API_KEY=fixture-key LLM_MODEL=fixture-model)
    OPX=
    if echo "$out" | grep -q "^OSM OPERATOR PROMPT WRITTEN: 7 buildings to answer, in $opd/pending.txt; nothing was asked and no table changed$" \
       && echo "$out" | grep -q '^1\. OSM id a204\. Latitude' \
       && [ "$(grep -c '^[0-9]*\. OSM id' "$opd/pending.txt")" = 7 ] \
       && [ "$(grep -c '^llm' "$opd/log")" = "$llm_before" ] \
       && [ "$(P -At -c "$opq" -c "$oc")" = "$before" ]; then
        echo "  ok   operator, --prompt-only: prints and saves the prompt, asks no model even with one configured, changes no table"
    else
        echo "  FAIL operator, --prompt-only"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    for pass in with_llm again; do
        out=$(run_op LLM_API_URL=http://127.0.0.1:18771/v1/chat/completions LLM_API_KEY=fixture-key LLM_MODEL=fixture-model)
        if echo "$out" | grep -q "^OSM OPERATOR DONE: 9 buildings, 3 attributed to 4 building and carrier pairs$" \
           && [ "$(P -At -c "$opq")" = "a204:1:10:llm, bdc filer checked,a204:3:10:llm, bdc filer checked,a211:4:10:nominatim tags,w101:3:10:nominatim tags" ] \
           && [ "$(P -At -c "$oc")" = "a=2,b=1,c=1,d=3,e=2" ] \
           && [ "$(P -At -c "SELECT string_agg(osm_id || ':' || provider_id || ':' || technology || ':' || brand_name || ':' || attribution, ',' ORDER BY osm_id, provider_id, technology) FROM osm_building_attr_tbl WHERE attribution IN ('llm', 'nominatim tags')")" = "a204:1:10:P1 DSL:llm,a204:3:10:P3:llm,a211:4:10:P4:nominatim tags,w101:3:10:P3:nominatim tags" ] \
           && [ "$(grep -c '^lookup' "$opd/log")" = 1 ] && [ "$(grep -c '^llm' "$opd/log")" = 4 ] \
           && { [ "$pass" = again ] || { echo "$out" | grep -q "LLM: no gemini key, so no gemini models are tried" && echo "$out" | grep -q "LLM: no openrouter key, so no openrouter models are tried"; }; }; then
            echo "  ok   operator, $pass: the LLM in requests of 3 after a 429, two carriers sharing one building, names of carriers filing nothing there rejected, a rerun asks nothing"
        else
            echo "  FAIL operator, $pass"
            echo "$out" | tail -30 | sed 's/^/        /'
            P -At -c "$opq" -c "$oc" | sed 's/^/        /'
            cat "$opd/log" | sed 's/^/        /'
            status=1
        fi
    done
    mv "$opd/llm.csv" "$opd/llm_first.csv"
    printf 'export LLM_API_URL=http://127.0.0.1:18771/v1/chat/completions\nLLM_API_KEY="fixture-key"\nLLM_MODEL=gpt-down\nUNRELATED=1\n' > "$opd/keys.env"
    out=$(run_op LLM_API_URL= LLM_API_KEY= LLM_MODEL= LLM_ENV_FILE="$opd/keys.env")
    if echo "$out" | grep -q "^OSM OPERATOR DONE: 9 buildings, 3 attributed to 4 building and carrier pairs$" \
       && echo "$out" | grep -q "^  LLM: LLM_API_URL, LLM_API_KEY, LLM_MODEL read from $opd/keys.env$" \
       && echo "$out" | grep -q "^LLM: 2 models to try in turn, at most 3 attempts each: openai:gpt-down, openai:gpt-backup$" \
       && echo "$out" | grep -q "openai:gpt-down failed: openai:gpt-down HTTP 503; switching model" \
       && echo "$out" | grep -q "answered in this request by openai:gpt-backup" \
       && [ "$(grep -c '^llm [0-9]* gpt-down' "$opd/log")" = 3 ] \
       && [ "$(cut -d, -f5 "$opd/llm.csv" | sort -u | tr '\n' ' ')" = "model openai:gpt-backup " ]; then
        echo "  ok   operator, settings from the key file; a model failing with 503: 3 attempts, then the next model the provider lists, which keeps answering"
    else
        echo "  FAIL operator, a model failing with 503"
        echo "$out" | tail -30 | sed 's/^/        /'
        status=1
    fi
    out=$(run_op OPERATOR_LLM_CSV="$opd/llm_md.csv" LLM_API_URL=http://127.0.0.1:18771/v1/chat/completions LLM_API_KEY=fixture-key LLM_MODEL=fixture-markdown)
    if echo "$out" | grep -q "^OSM OPERATOR DONE: 9 buildings, 3 attributed to 4 building and carrier pairs$" \
       && [ "$(P -At -c "$opq")" = "a204:1:10:llm, bdc filer checked,a204:3:10:llm, bdc filer checked,a211:4:10:nominatim tags,w101:3:10:nominatim tags" ] \
       && [ "$(P -At -c "$oc")" = "a=2,b=1,c=1,d=3,e=2" ] && [ ! -e "$opd/replies.txt" ]; then
        echo "  ok   operator, a reply in a markdown table inside a code fence: every line read, same attributions"
    else
        echo "  FAIL operator, a reply in markdown"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    out=$(run_op OPERATOR_LLM_CSV="$opd/llm_nokw.csv" LLM_API_URL=http://127.0.0.1:18771/v1/chat/completions LLM_API_KEY=fixture-key LLM_MODEL=fixture-nokeyword)
    if echo "$out" | grep -q "^OSM OPERATOR DONE: 9 buildings, 3 attributed to 4 building and carrier pairs$" \
       && [ "$(P -At -c "$opq")" = "a204:1:10:llm, bdc filer checked,a204:3:10:llm, bdc filer checked,a211:4:10:nominatim tags,w101:3:10:nominatim tags" ] \
       && [ "$(P -At -c "$oc")" = "a=2,b=1,c=1,d=3,e=2" ] && [ ! -e "$opd/replies.txt" ]; then
        echo "  ok   operator, a reply without the CARRIERS keyword, NUMBER|names|reason as Gemini gave: read, and names of non-filers still rejected"
    else
        echo "  FAIL operator, a reply without the CARRIERS keyword"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    out=$(run_op OPERATOR_LLM_CSV="$opd/llm_prose.csv" LLM_API_URL=http://127.0.0.1:18771/v1/chat/completions LLM_API_KEY=fixture-key LLM_MODEL=fixture-prose LLM_MODELS=)
    if echo "$out" | grep -q "^OSM OPERATOR NOT DONE: 0 Nominatim lookups and 7 LLM answers failed" \
       && echo "$out" | grep -q "^  LLM: the reply answered 0 of 3 buildings in the expected form; it is saved in $opd/replies.txt. Its first lines:$" \
       && echo "$out" | grep -q "^    | I cannot determine the carriers of these buildings.$" \
       && [ "$(grep -c '^=== .* openai:fixture-prose, 0 of [0-9] buildings parsed$' "$opd/replies.txt")" = 3 ] \
       && [ "$(grep -c '^Please consult the FCC.$' "$opd/replies.txt")" = 3 ]; then
        echo "  ok   operator, a reply in prose: the failure says so, shows its first lines and saves every reply whole"
    else
        echo "  FAIL operator, a reply in prose"
        echo "$out" | tail -12 | sed 's/^/        /'
        status=1
    fi
    printf 'osm_id,status,answer,reason,answered_by\n' > "$opd/answers.csv"
    sed -n 's/^[0-9]*\. OSM id \([a-z0-9]*\)\. Latitude [0-9.]*, longitude \(-[0-9.]*\)\..*/\1 \2/p' "$opd/pending.txt" | while read -r oid lon; do
        case "$lon" in
            -95.8200000) echo "$oid,carriers,P1 DSL; P3,both listed,fixture" ;;
            -95.4600000) echo "$oid,carriers,P1 DSL,a guess,fixture" ;;
            -95.2200000) echo "$oid,carriers,Unrelated Telco,a guess,fixture" ;;
            *) echo "$oid,unknown,,not known,fixture" ;;
        esac
    done >> "$opd/answers.csv"
    llm_before=$(grep -c '^llm' "$opd/log")
    out=$(run_op OPERATOR_LLM_CSV="$opd/llm_none.csv" LLM_API_URL= LLM_API_KEY= LLM_MODEL=)
    if echo "$out" | grep -q "^OSM OPERATOR DONE: 9 buildings, 3 attributed to 4 building and carrier pairs$" \
       && echo "$out" | grep -q "^Answers file: 7 answers in $opd/answers.csv, 7 of them used for buildings no model has answered$" \
       && [ "$(P -At -c "$opq")" = "a204:1:10:llm, bdc filer checked,a204:3:10:llm, bdc filer checked,a211:4:10:nominatim tags,w101:3:10:nominatim tags" ] \
       && [ "$(P -At -c "$oc")" = "a=2,b=1,c=1,d=3,e=2" ] \
       && [ "$(grep -c '^llm' "$opd/log")" = "$llm_before" ] && [ ! -s "$opd/llm_none.csv" ]; then
        echo "  ok   operator, the answers file with no model: same attributions as the LLM run, names of non-filers still rejected, no model asked"
    else
        echo "  FAIL operator, the answers file"
        echo "$out" | tail -20 | sed 's/^/        /'
        P -At -c "$opq" -c "$oc" | sed 's/^/        /'
        status=1
    fi
    before=$(P -At -c "$opq" -c "$oc")
    echo "w103,carriers,,no answer given,fixture" >> "$opd/answers.csv"
    out=$(run_op OPERATOR_LLM_CSV="$opd/llm_none.csv" LLM_API_URL= LLM_API_KEY= LLM_MODEL=)
    if echo "$out" | grep -q "^OSM OPERATOR NOT DONE: $opd/answers.csv line 9 is not osm_id,carriers or unknown,answer,reason,answered_by" \
       && [ "$(P -At -c "$opq" -c "$oc")" = "$before" ]; then
        echo "  ok   operator, a malformed answers line: stops, names the line, changes no table"
    else
        echo "  FAIL operator, a malformed answers line"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    rm -f "$opd/answers.csv"
    printf 'GOOGLE_GENAI_API_KEY=from-file\n' > "$opd/alias.env"
    alias_py='import sys; sys.path.insert(0, "geo/carrier_nodes"); import llm_chain as c
c.LISTERS["gemini"] = lambda u, k: ["gemini-fixture-" + k]
print("|".join(w + ":" + m for w, u, k, m in c.build_chain(log=lambda s: print("LOG" + s))))'
    clear_keys="LLM_API_URL= LLM_API_KEY= LLM_MODEL= LLM_MODELS= GEMINI_API_KEY= GOOGLE_API_KEY= GEMINI_KEY= GOOGLE_GENAI_API_KEY= GOOGLE_AI_API_KEY= GOOGLE_GEMINI_API_KEY= GENAI_API_KEY= GROQ_API_KEY= OPENROUTER_API_KEY= ANTHROPIC_API_KEY= OPENAI_API_KEY="
    out_shell=$(env $clear_keys GOOGLE_API_KEY=from-shell LLM_ENV_FILE="$opd/none.env" python3 -c "$alias_py" 2>&1)
    out_file=$(env $clear_keys LLM_ENV_FILE="$opd/alias.env" python3 -c "$alias_py" 2>&1)
    out_both=$(env $clear_keys GEMINI_API_KEY=real GOOGLE_API_KEY=other LLM_ENV_FILE="$opd/alias.env" python3 -c "$alias_py" 2>&1)
    if [ "$(echo "$out_shell" | tail -1)" = "gemini:gemini-fixture-from-shell" ] \
       && echo "$out_shell" | grep -q "^LOG  LLM: the Gemini key is taken from GOOGLE_API_KEY$" \
       && [ "$(echo "$out_file" | tail -1)" = "gemini:gemini-fixture-from-file" ] \
       && echo "$out_file" | grep -q "^LOG  LLM: GEMINI_API_KEY read from $opd/alias.env$" \
       && [ "$(echo "$out_both" | tail -1)" = "gemini:gemini-fixture-real" ]; then
        echo "  ok   LLM chain, a Gemini key under another name: GOOGLE_API_KEY in the shell and GOOGLE_GENAI_API_KEY in the key file are used, GEMINI_API_KEY wins when set"
    else
        echo "  FAIL LLM chain, a Gemini key under another name"
        printf '%s\n---\n%s\n---\n%s\n' "$out_shell" "$out_file" "$out_both" | sed 's/^/        /'
        status=1
    fi
    {
        echo 'applicant,callsign,file_number,filing_state,station_class,site_text,state,zip,lat,lon'
        echo 'P3 Video Telco,E000001,SESREG2018000000001,Current,FES,1 1 1 1 Main St Town,NE,68000,41.400000,-95.940000'
        echo 'P1 Cable Inc,E000002,SESREG2018000000002,Current,FES,1 1 1 1 Main St Town,NE,68000,41.400010,-95.940010'
        echo 'P1 Cable Inc,E000002,SESREG2018000000002,Current,FES,1 2 1 1 Main St Town,NE,68000,41.400020,-95.940020'
        echo 'Unrelated Cable Co,E000003,SESREG2018000000003,Current,FES,1 1 1 2 Main St Town,NE,68000,41.400000,-95.940000'
        echo 'P3 Radio,E000004,SESREG2018000000004,Current,FES,1 1 1 3 Main St Town,NE,68000,41.400000,-95.940000'
        echo 'P3 Mobile Truck,E000005,SESREG2018000000005,Current,TFE,1 1 1 anywhere,NE,68000,41.400000,-95.940000'
        echo 'P1 Cable Inc,E000006,SESREG2018000000006,Current,FES,1 1 1 far away,LA,70000,30.000000,-90.000000'
        echo 'Other Holder Cable,E000006,SESREG2018000000007,Pending,FES,1 1 1 far away,LA,70000,30.000000,-90.000000'
    } > "$opd/es.csv"
    esq="SELECT string_agg(site_id || ':' || applicant || ':' || antennas || ':' || left(outcome, 1), ',' ORDER BY site_id) FROM fcc_earth_station_site_tbl"
    eaq="SELECT string_agg(site_id || ':' || provider_id || ':' || technology || ':' || ring, ',' ORDER BY site_id, provider_id, technology) FROM fcc_earth_station_attr_tbl"
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" FCC_EARTH_STATION_CSV="$opd/es.csv" \
              "${H3_PY:-python3}" geo/carrier_nodes/fcc_earth_station_attr.py 2>&1)
        if echo "$out" | grep -q "^EARTH STATIONS DONE: 5 sites, 2 attributed to 2 site and carrier pairs$" \
           && echo "$out" | grep -q "^8 antenna rows, 5 sites of licensees that may be carriers; left out: licensee is not a carrier by its name 1, temporary station, TFE 1$" \
           && [ "$(P -At -c "$esq")" = "es:E000001@41.4000,-95.9400:P3 Video Telco:1:a,es:E000002@41.4000,-95.9400:P1 Cable Inc:2:a,es:E000003@41.4000,-95.9400:Unrelated Cable Co:1:b,es:E000006@30.0000,-90.0000:Other Holder Cable:1:c,es:E000006@30.0000,-90.0000/2:P1 Cable Inc:1:c" ] \
           && [ "$(P -At -c "$eaq")" = "es:E000001@41.4000,-95.9400:3:10:0,es:E000002@41.4000,-95.9400:1:10:0" ]; then
            echo "  ok   earth stations, $pass run: licensees matched to the carrier filing at the site, two antennas one site, a name no filer shares, radio and a temporary station left out, a site with no filer, two licensees on one callsign and point kept apart"
        else
            echo "  FAIL earth stations, $pass run"
            echo "$out" | tail -25 | sed 's/^/        /'
            P -At -c "$esq" -c "$eaq" | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "COMMENT ON TABLE fcc_earth_station_attr_tbl IS 'someone else'" >/dev/null 2>&1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" FCC_EARTH_STATION_CSV="$opd/es.csv" \
          "${H3_PY:-python3}" geo/carrier_nodes/fcc_earth_station_attr.py 2>&1)
    if echo "$out" | grep -q "^EARTH STATIONS NOT DONE: these tables exist and were not built by this program: fcc_earth_station_attr_tbl. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT count(*) FROM fcc_earth_station_attr_tbl")" = 2 ]; then
        echo "  ok   earth stations, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL earth stations, a table it did not build"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    kill "$omock" 2>/dev/null
    P -q -c "DROP TABLE osm_exchange_operator_tbl" -c "CREATE TABLE osm_exchange_operator_tbl (x integer)" -c "INSERT INTO osm_exchange_operator_tbl VALUES (7)" >/dev/null 2>&1
    out=$(run_op LLM_API_URL= LLM_API_KEY= LLM_MODEL=)
    if echo "$out" | grep -q "^OSM OPERATOR NOT DONE: these tables exist and were not built by this program: osm_exchange_operator_tbl. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT x FROM osm_exchange_operator_tbl")" = 7 ]; then
        echo "  ok   operator, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL operator, a table of the same name it did not build"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    rm -rf "$opd"
else
    status=1
fi

echo
lap
echo "SUITE 13 of 16: the ITDK router topology around the devices"
if fresh_db; then
    step "fixture, the merge devices" geo/carrier_nodes/carrier_node_merge_fixture.sql
    step "node inputs, with the last hop of each device" geo/carrier_nodes/carrier_node_inputs.sql
    P -q -c "CREATE TABLE itdk_iface_tbl (address inet PRIMARY KEY, node_id text NOT NULL)" \
         -c "INSERT INTO itdk_iface_tbl VALUES ('10.0.0.2', 'N1'), ('10.0.0.30', 'N2'), ('10.0.0.31', 'N3'), ('10.0.0.11', 'N4'), ('10.9.0.1', 'N5')" >/dev/null 2>&1
    tdir=$(mktemp -d)
    {
        echo '# found 4 links, a fixture'
        echo 'link L1:  N1:10.0.0.2 N2:10.0.0.30'
        echo 'link L2:  N1:10.0.0.2 N50:192.0.2.1 N51'
        echo 'link L3:  N3:10.0.0.31 N52:192.0.2.5'
        echo 'link L4:  N60:1.1.1.1 N61:1.1.1.2'
        echo 'link L5:  N3:10.0.0.31 N5:10.9.0.1'
        echo 'link L6:  N2:10.0.0.30 N54'
    } | bzip2 > "$tdir/midar-iff-snmp-tnt.links.bz2"
    printf 'node.AS\tN1\t102\tlasthop\nnode.AS\tN2\t102\trefinement\nnode.AS\tN3\t102\torigins\nnode.AS\tN4\t101\tlasthop\nnode.AS\tN5\t201\tlasthop\nnode.AS\tN50\t7018\torigins\nnode.AS\tN51\t102\trefinement\nnode.AS\tN52\t102\trefinement\nnode.AS\tN54\t7018\torigins\nnode.AS\tN60\t1\torigins\n' \
        | bzip2 > "$tdir/midar-iff-snmp-tnt.nodes.as.bz2"
    out=$(python3 geo/carrier_nodes/itdk_topology_load.py selftest 2>&1)
    if echo "$out" | grep -q "^ITDK TOPOLOGY SELFTEST DONE"; then
        echo "  ok   topology selftest, the README and real first lines parse"
    else
        echo "  FAIL topology selftest"
        echo "$out" | tail -6 | sed 's/^/        /'
        status=1
    fi
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              python3 geo/carrier_nodes/itdk_topology_load.py load --dir "$tdir" 2>&1)
        if echo "$out" | grep -q "^ITDK TOPOLOGY LOAD DONE: 11 member rows of 5 links, 9 nodes with an AS" \
           && [ "$(P -At -c "SELECT string_agg(link_id || '=' || node_id || '=' || coalesce(host(address), '-'), ',' ORDER BY link_id, node_id) FROM itdk_link_member_tbl")" = "L1=N1=10.0.0.2,L1=N2=10.0.0.30,L2=N1=10.0.0.2,L2=N50=192.0.2.1,L2=N51=-,L3=N3=10.0.0.31,L3=N52=192.0.2.5,L5=N3=10.0.0.31,L5=N5=10.9.0.1,L6=N2=10.0.0.30,L6=N54=-" ] \
           && [ "$(P -At -c "SELECT string_agg(node_id || '=' || asn || '=' || heuristic, ',' ORDER BY node_id) FROM itdk_node_as_tbl")" = "N1=102=lasthop,N2=102=refinement,N3=102=origins,N4=101=lasthop,N5=201=lasthop,N50=7018=origins,N51=102=refinement,N52=102=refinement,N54=7018=origins" ]; then
            echo "  ok   topology load, $pass run: only links touching our nodes, an anonymous member kept without an address, the AS of our nodes and their neighbours"
        else
            echo "  FAIL topology load, $pass run"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/itdk_topology_measure.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
           && grep -qE '^ a. last hop +[|] +[0-9]+ [|] +3 [|] +2 [|] +1 [|] +1 [|] +1 [|] +100.0 [|] +100.0 [|] +100.0 [|] +0.0$' "$log" \
           && grep -qE '^ b. not last hop +[|] +[0-9]+ [|] +2 [|] +2 [|] +2 [|] +2 [|] +1 [|] +0.0 [|] +100.0 [|] +50.0 [|] +50.0$' "$log" \
           && grep -qE '^ lasthop +[|] +3 [|] +0$' "$log" \
           && grep -qE '^ refinement +[|] +0 [|] +1$' "$log" \
           && grep -qE '^ origins +[|] +0 [|] +1$' "$log" \
           && grep -qE '^ b. on no link +[|] +1 [|] +0$' "$log" \
           && grep -qE '^ d. 1 +[|] +1 [|] +1$' "$log" \
           && grep -qE '^ e. 2 to 3 +[|] +1 [|] +1$' "$log" \
           && grep -qE '^ a. beside a last hop +[|] +1 [|] +0$' "$log" \
           && grep -qE '^ b. not beside one +[|] +1 [|] +0$' "$log" \
           && grep -q "ITDK TOPOLOGY MEASURE DONE" "$log"; then
            echo "  ok   topology measure, $pass run: links, known neighbours, bdrmapIT heuristic, another AS, one link above a last hop"
        else
            echo "  FAIL topology measure, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/ITDK TOPOLOGY OF THE DEVICES/,$p' "$log" | head -45 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "INSERT INTO itdk_link_member_tbl (link_id, node_id, address) VALUES ('L7', 'N4', '10.0.0.11'), ('L7', 'N60', '1.1.1.1'), ('L8', 'N70', '10.0.0.17'), ('L8', 'N2', '10.0.0.30')" \
         -c "INSERT INTO itdk_iface_tbl VALUES ('10.0.0.17', 'N70')" \
         -c "INSERT INTO itdk_node_as_tbl (node_id, asn, heuristic) VALUES ('N60', 1, 'origins'), ('N70', 103, 'lasthop')" >/dev/null 2>&1
    edq="SELECT string_agg(x, ',' ORDER BY x COLLATE ucs_basic) FROM (SELECT DISTINCT host(node_ip) || ':' || edge || ':' || coalesce(other_carrier_neighbour::text, '-') AS x FROM headend_node_device_tbl WHERE host(node_ip) IN ('10.0.0.2', '10.0.0.11', '10.0.0.30', '10.0.0.31', '10.0.0.1')) t"
    for pass in first again; do
        P -f geo/carrier_nodes/carrier_node_inputs.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "device positions taken from the ITDK topology" "$log" \
           && [ "$(P -At -c "$edq")" = "10.0.0.11:lasthop router:false,10.0.0.1:no topology:-,10.0.0.2:lasthop router:false,10.0.0.30:beside a lasthop router:false,10.0.0.31:above the edge:true" ]; then
            echo "  ok   node inputs with the topology, $pass run: lasthop router, beside one of the same carrier, above the edge when the only lasthop neighbour is another carrier, no topology; a neighbour of another carrier marks a device, one in an AS of no carrier does not"
        else
            echo "  FAIL node inputs with the topology, $pass run: got $(P -At -c "$edq")"
            grep -E '^psql:.*(ERROR|FATAL)|NOTICE' "$log" | head -4 | sed 's/^/        /'
            status=1
        fi
    done
    P -P pager=off -f geo/carrier_nodes/itdk_topology_measure.sql >"$log" 2>&1
    if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
       && grep -qE '^ broadband only with dsl only +[|] +1 [|] +1$' "$log" \
       && grep -qE '^ broadband only with broadband only +[|] +1 [|] +1$' "$log" \
       && grep -qE '^ dsl only +[|] +[0-9]+ [|] +1$' "$log"; then
        echo "  ok   topology measure d: a DSL device linked to a broadband device of its carrier is counted, and the broadband pairs"
    else
        echo "  FAIL topology measure d"
        sed -n '/d. THE DSL AND BROADBAND SPLIT/,$p' "$log" | head -30 | sed 's/^/        /'
        status=1
    fi
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py 2>&1)
    if echo "$out" | grep -q "^device rule: all devices except those above the edge" \
       && [ "$(P -At -c "SELECT string_agg(node_ip::text || '=' || reason, ',') FROM headend_node_excluded_tbl WHERE reason LIKE 'two or more%'")" = "10.0.0.31=two or more links above the ITDK lasthop routers" ] \
       && [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl WHERE member_id IN ('10.0.0.2', '10.0.0.11', '10.0.0.30')")" -ge 3 ] \
       && [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl WHERE member_id = '10.0.0.31'")" = 0 ]; then
        echo "  ok   node merge, the default, ruling a: the device above the edge left out with the reason, the others kept"
    else
        echo "  FAIL node merge, ruling a"
        echo "$out" | grep -E 'NODE MERGE|device rule|ERROR' | head -5 | sed 's/^/        /'
        status=1
    fi
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/carrier_node_merge.py --devices all 2>&1)
    if [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl WHERE member_id = '10.0.0.31'")" = 1 ]; then
        echo "  ok   node merge, --devices all: the device above the edge is back"
    else
        echo "  FAIL node merge, --devices all with the topology"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    P -q -c "COMMENT ON TABLE itdk_node_as_tbl IS 'x. Built by itdk_topology_load.py. INCOMPLETE: a load did not finish.'" >/dev/null 2>&1
    P -f geo/carrier_nodes/itdk_topology_measure.sql >"$log" 2>&1
    if grep -q "itdk_node_as_tbl did not come from a finished itdk_topology_load.py load" "$log"; then
        echo "  ok   topology measure, an unfinished load: stops"
    else
        echo "  FAIL topology measure, an unfinished load"
        tail -4 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE itdk_node_as_tbl" -c "CREATE TABLE itdk_node_as_tbl (x integer)" -c "INSERT INTO itdk_node_as_tbl VALUES (7)" >/dev/null 2>&1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/itdk_topology_load.py load --dir "$tdir" 2>&1)
    if echo "$out" | grep -q "^ITDK TOPOLOGY LOAD NOT DONE: these tables exist and were not built by this program: itdk_node_as_tbl. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT x FROM itdk_node_as_tbl")" = 7 ] \
       && [ "$(P -At -c "SELECT count(*) FROM itdk_link_member_tbl")" = 15 ]; then
        echo "  ok   topology load, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL topology load, a table of the same name it did not build"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE itdk_node_as_tbl" >/dev/null 2>&1
    printf 'link L9:  N1:10.0.0.2 X2:10.0.0.30\n' | bzip2 > "$tdir/midar-iff-snmp-tnt.links.bz2"
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/itdk_topology_load.py load --dir "$tdir" 2>&1)
    if echo "$out" | grep -q "^ITDK TOPOLOGY LOAD NOT DONE: 1 link lines naming our nodes could not be parsed" \
       && [ "$(P -At -c "SELECT obj_description('itdk_link_member_tbl'::regclass, 'pg_class') LIKE '%INCOMPLETE%'")" = t ]; then
        echo "  ok   topology load, a links file in another format: stops, and the tables are marked incomplete"
    else
        echo "  FAIL topology load, a links file in another format"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    rm -rf "$tdir"
else
    status=1
fi

echo
lap
echo "SUITE 14 of 16: ITDK lasthop routers, and the ip-api.com test of a carrier's sites in a city"
if fresh_db; then
    step "fixture, the merge devices" geo/carrier_nodes/carrier_node_merge_fixture.sql
    env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
        python3 geo/carrier_nodes/carrier_node_merge.py >"$log" 2>&1
    if grep -q "^NODE MERGE DONE: 23 nodes" "$log"; then
        echo "  ok   merge, all devices"
    else
        echo "  FAIL merge for suite 14"
        tail -4 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "CREATE TABLE itdk_iface_tbl (address inet PRIMARY KEY, node_id text NOT NULL)" \
         -c "INSERT INTO itdk_iface_tbl VALUES ('10.0.0.1', 'N1')" \
         -c "CREATE TABLE itdk_link_member_tbl (link_id text NOT NULL, node_id text NOT NULL, address inet)" \
         -c "INSERT INTO itdk_link_member_tbl VALUES ('L1', 'N1', '10.0.0.1'), ('L1', 'N9', '192.0.2.99'), ('L2', 'N1', '192.0.2.10'), ('L2', 'N8', NULL)" >/dev/null 2>&1
    ldir=$(mktemp -d)
    printf 'node.AS\tN1\t101\tlasthop\nnode.AS\tN2\t101\trefinement\nnode.AS\tN3\t999\tlasthop\nnode.AS\tN4\t102\tlasthop\nnode.AS\tN5\t101\tlasthop\nnode.AS\tN6\t101\tlasthop\nnode.AS\tN7\t201\tlasthop\n' | bzip2 > "$ldir/midar-iff-snmp-tnt.nodes.as.bz2"
    printf 'node.geo N1:\tNA\tUS\tMA\tNewton\t42.337000\t-71.209200\t\t\thoiho\nnode.geo N2:\tNA\tUS\tMA\tNewton\t42.330000\t-71.200000\t\t\tmaxmind\nnode.geo N3:\tNA\tUS\tMA\tNewton\t42.330000\t-71.200000\t\t\tmaxmind\nnode.geo N4:\tNA\tUS\tMA\tNewton\t42.339000\t-71.230000\t\t\tmaxmind\nnode.geo N5:\tNA\tUS\tMA\tNewton\t42.338000\t-71.200000\t\t\tmaxmind\nnode.geo N6:\tNA\tUS\t\t\t37.751000\t-97.822000\t\t\tmaxmind\nnode.geo N7:\tNA\tUS\tMA\tBrookline\t42.331800\t-71.121200\t\t\tmaxmind\n' | bzip2 > "$ldir/midar-iff-snmp-tnt.nodes.geo.bz2"
    printf 'node N1:  10.0.0.1 192.0.2.10 224.0.0.5\nnode N2:  198.51.100.2\nnode N4:  198.51.100.4\nnode N5:  198.51.100.5\nnode N7:  198.51.100.7\n' | bzip2 > "$ldir/midar-iff-snmp-tnt.nodes.bz2"
    ldir2=$(mktemp -d)
    cp "$ldir/midar-iff-snmp-tnt.nodes.as.bz2" "$ldir/midar-iff-snmp-tnt.nodes.geo.bz2" "$ldir2/"
    printf '10.0.0.1 N1 L1 T\n192.0.2.10 N1 L2 T\n224.0.0.9 N1\n198.51.100.4 N4 T\n198.51.100.5 N5 D\n198.51.100.7 N7 T\n1.2.3.4\n' | bzip2 > "$ldir2/midar-iff-snmp-tnt.ifaces.bz2"
    for pass in first again; do
        out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
              python3 geo/carrier_nodes/itdk_lasthop_load.py load --dir "$ldir" 2>&1)
        if echo "$out" | grep -q "^ITDK LASTHOP LOAD DONE: 5 lasthop nodes in carrier ASes, 5 located, 5 addresses" \
           && echo "$out" | grep -q "heuristics in the file: lasthop 6, refinement 1" \
           && [ "$(P -At -c "SELECT string_agg(node_id || '=' || asn || '=' || coalesce(city, '-') || '=' || coalesce(method, '-'), ',' ORDER BY node_id) FROM itdk_lasthop_node_tbl")" = "N1=101=Newton=hoiho,N4=102=Newton=maxmind,N5=101=Newton=maxmind,N6=101==maxmind,N7=201=Brookline=maxmind" ] \
           && [ "$(P -At -c "SELECT string_agg(node_id || '=' || host(address), ',' ORDER BY node_id, address) FROM itdk_lasthop_iface_tbl")" = "N1=10.0.0.1,N1=192.0.2.10,N4=198.51.100.4,N5=198.51.100.5,N7=198.51.100.7" ]; then
            echo "  ok   lasthop load, $pass run: only lasthop nodes in carrier ASes, their location, their addresses without placeholders"
        else
            echo "  FAIL lasthop load, $pass run"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/itdk_lasthop_load.py load --dir "$ldir2" 2>&1)
    if echo "$out" | grep -q "^ITDK LASTHOP LOAD DONE: 5 lasthop nodes in carrier ASes, 5 located, 5 addresses" \
       && [ "$(P -At -c "SELECT string_agg(node_id || '=' || host(address) || '=' || transit::int || destination::int || on_link::int, ',' ORDER BY node_id, address) FROM itdk_lasthop_iface_tbl")" = "N1=10.0.0.1=101,N1=192.0.2.10=101,N4=198.51.100.4=100,N5=198.51.100.5=010,N7=198.51.100.7=100" ] \
       && [ "$(P -At -c "SELECT count(*) FROM itdk_lasthop_iface_tbl WHERE transit IS NULL")" = 0 ]; then
        echo "  ok   lasthop load, from an ifaces file, with the T, D and link flags: the same addresses, the placeholder dropped"
    else
        echo "  FAIL lasthop load, from an ifaces file"
        echo "$out" | tail -6 | sed 's/^/        /'
        status=1
    fi
    printf '%s\n' '{"domain": "verizon.example", "re": ["^[^.]+\\.([a-z]{6})[0-9][0-9]\\.verizon\\.example$"], "geohints": [{"code": "nwtnma", "type": "clli", "tp": 5}]}' '{"domain": "comcast.example", "re": ["^[^.]+\\.([a-z]+)\\.ma\\.comcast\\.example$"], "geohints": [{"code": "newton", "type": "place", "lat": 42.337, "lng": -71.209, "tp": 3, "location": {"place": "Newton", "st": "MA", "cc": "US"}}]}' > "$ldir2/midar-iff-snmp-tnt.geo-re.jsonl"
    printf '# node2id: 1\n# node2as: 101\n10.0.0.1 ae1.nwtnma01.verizon.example\n192.0.2.10 xe1.newton.ma.comcast.example\n\n# node2id: 4\n# node2as: 102\n198.51.100.4 host.unknown.example\n198.51.100.99 extra.nwtnma01.verizon.example\n\n# node2id: 77\n# node2as: 101\n198.51.100.5 r1.bstnma02.verizon.example\n198.51.100.7\n' | bzip2 > "$ldir2/midar-iff-snmp-tnt.routers.bz2"
    rn() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" python3 geo/carrier_nodes/itdk_router_names_load.py "$@" 2>&1; }
    rnq="SELECT string_agg(host(address) || '=' || node_id || '=' || coalesce(hint_type, '-') || '=' || coalesce(code, '-') || '=' || status, ',' ORDER BY address) FROM itdk_lasthop_name_tbl"
    rnwant="10.0.0.1=N1=clli=nwtnma=clli code, needs clli_resolve,192.0.2.10=N1=place=newton=located,198.51.100.4=N4=-=-=no rule for this domain,198.51.100.5=N5=-=bstnma=regex matched, code not in the ruleset hints"
    for pass in first again; do
        out=$(rn load --dir "$ldir2")
        if echo "$out" | grep -q "^ITDK ROUTER NAMES DONE: 6 lines read, 4 named lasthop router addresses kept, 1 whose node2id differs" \
           && [ "$(P -At -c "$rnq")" = "$rnwant" ] \
           && [ "$(P -At -c "SELECT obj_description('itdk_lasthop_name_tbl'::regclass) LIKE '%INCOMPLETE%'")" = f ]; then
            echo "  ok   router names, $pass run: a CLLI code, a place, a name with no rule and a code not in the ruleset decoded; an address of no lasthop router and an unnamed one left out; a node2id that disagrees counted"
        else
            echo "  FAIL router names, $pass run: got $(P -At -c "$rnq")"
            echo "$out" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    rm -f "$ldir2/midar-iff-snmp-tnt.routers.bz2"
    out=$(rn load --dir "$ldir2")
    if echo "$out" | grep -q "^ITDK ROUTER NAMES NOT DONE: missing $ldir2/midar-iff-snmp-tnt.routers.bz2" \
       && echo "$out" | grep -q "itdk_router_names_load.py fetch" && [ "$(P -At -c "SELECT count(*) FROM itdk_lasthop_name_tbl")" = 4 ]; then
        echo "  ok   router names, no routers file: stops, names the fetch, keeps the table"
    else
        echo "  FAIL router names, no routers file"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE itdk_lasthop_name_tbl" -c "CREATE TABLE itdk_lasthop_name_tbl (x integer)" >/dev/null 2>&1
    printf '# node2id: 1\n10.0.0.1 ae1.nwtnma01.verizon.example\n' | bzip2 > "$ldir2/midar-iff-snmp-tnt.routers.bz2"
    out=$(rn load --dir "$ldir2")
    if echo "$out" | grep -q "^ITDK ROUTER NAMES NOT DONE: itdk_lasthop_name_tbl exists and was not built by this program. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT count(*) FROM information_schema.columns WHERE table_name = 'itdk_lasthop_name_tbl' AND column_name = 'x'")" = 1 ]; then
        echo "  ok   router names, a table of the same name it did not build: stops, drops nothing"
    else
        echo "  FAIL router names, a table of the same name it did not build"
        echo "$out" | tail -3 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE itdk_lasthop_name_tbl" >/dev/null 2>&1
    P -q -c "ALTER TABLE ip2city_dbiplite_probe_tbl ADD COLUMN IF NOT EXISTS lat double precision, ADD COLUMN IF NOT EXISTS lon double precision, ADD COLUMN IF NOT EXISTS mobile_transit varchar(1), ADD COLUMN IF NOT EXISTS status text, ADD COLUMN IF NOT EXISTS zip text, ADD COLUMN IF NOT EXISTS org text" \
         -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, isp, \"as\", status, mobile_transit, lat, lon, zip) VALUES ('10.7.0.0/24', 'P2', 'AS201 P2', 'success', 'f', 42.3435, -71.1222, '02446'), ('10.7.1.0/24', 'P2', 'AS201 P2', 'success', 'f', 42.3435, -71.1222, '02446-1234'), ('10.7.2.0/24', 'P2', 'AS201 P2', 'success', 'f', 42.3480, -71.1300, '02446'), ('10.7.3.0/24', 'P2', 'AS201 P2', 'success', 'f', 42.3255, -71.1350, '02445'), ('10.7.4.0/24', 'P2', 'AS201 P2', 'success', 'm', 42.3435, -71.1222, '02446')" \
         -c "INSERT INTO itdk_lasthop_node_tbl (node_id, asn, country, city, lat, lon, method) VALUES ('N8', 201, 'US', 'Brookline', 42.3440, -71.1200, 'maxmind')" \
         -c "INSERT INTO itdk_lasthop_iface_tbl (address, node_id, transit, destination, on_link) VALUES ('198.51.100.8', 'N8', false, true, false)" >/dev/null 2>&1
    for pass in first again; do
        P -P pager=off -v provider=2 -f geo/carrier_nodes/carrier_point_check.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "CARRIER POINT CHECK DONE" "$log" \
           && grep -qE '^ maxmind +[|] t +[|] +1 [|] +1 [|] Brookline +[|] +1.30$' "$log" \
           && grep -qE '^ maxmind +[|] f +[|] +1 [|] +1 [|] Brookline +[|] +0.19$' "$log" \
           && grep -qE '^ +3 [|] +2 [|] +0.81$' "$log" \
           && grep -qE '^ 02446 +[|] +3 [|] +2 [|]' "$log" \
           && grep -qE '^ 02445 +[|] +1 [|] +1 [|]' "$log" \
           && grep -qE '^ around the point +[|] +[0-9]+ [|] +1 [|] +3$' "$log"; then
            echo "  ok   carrier point check, $pass run: the lasthop router 1.3 km away, mid-path, and an end host apart and not counted around the point; ip-api ranges at the ZIP, its 9-digit form folded, a mobile range left out; counts around the point"
        else
            echo "  FAIL carrier point check, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/3. ITDK LASTHOP/,$p' "$log" | head -50 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DELETE FROM itdk_lasthop_iface_tbl WHERE node_id = 'N8'" -c "DELETE FROM itdk_lasthop_node_tbl WHERE node_id = 'N8'" -c "DELETE FROM ip2city_dbiplite_probe_tbl WHERE network::text LIKE '10.7.%'" >/dev/null 2>&1
    P -q -c "INSERT INTO itdk_lasthop_node_tbl (node_id, asn, country, city, lat, lon, method) VALUES ('N9', 102, 'US', 'Newton', 42.3380, -71.2050, 'maxmind'), ('N10', 102, 'US', 'Newton', 42.3380, -71.2050, 'maxmind'), ('N11', 102, 'US', 'Newton', 42.3380, -71.2050, 'maxmind'), ('N12', 102, 'US', 'Newton', 42.3380, -71.2050, 'maxmind'), ('N13', 999, 'US', 'Newton', 42.3380, -71.2050, 'maxmind'), ('N14', 102, 'US', 'Newton', 42.3395, -71.2295, 'maxmind'), ('N15', 102, 'US', 'Newton', 42.3395, -71.2295, 'maxmind'), ('N16', 102, 'US', 'Newton', 42.3395, -71.2295, 'maxmind'), ('N17', 102, 'US', 'Newton', 42.3395, -71.2295, 'maxmind')" \
         -c "INSERT INTO itdk_lasthop_iface_tbl (address, node_id, transit, destination, on_link) VALUES ('198.51.100.9', 'N9', true, false, true), ('198.51.100.10', 'N10', true, false, true), ('198.51.100.11', 'N11', true, false, true), ('198.51.100.12', 'N12', true, false, true), ('198.51.100.13', 'N13', true, false, true), ('198.51.100.14', 'N14', true, false, true), ('198.51.100.15', 'N15', true, false, true), ('198.51.100.16', 'N16', true, false, true), ('198.51.100.17', 'N17', true, false, true)" >/dev/null 2>&1
    members_before=$(P -At -c "SELECT count(*) FROM headend_node_member_tbl")
    lmq="SELECT string_agg(lasthop_node_id || ':' || provider_id || ':' || merge_group || ':' || coalesce(node_id::text, '-') || ':' || left(outcome, 1), ',' ORDER BY lasthop_node_id COLLATE ucs_basic, provider_id, merge_group) FROM itdk_lasthop_member_tbl"
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/itdk_lasthop_member.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "ITDK LASTHOP MEMBERS DONE" "$log" \
           && [ "$(P -At -c "$lmq")" = "N1:1:broadband:-:c,N10:1:broadband:-:g,N11:1:broadband:-:g,N12:1:broadband:-:g,N14:1:broadband:3:a,N15:1:broadband:3:a,N16:1:broadband:3:a,N17:1:broadband:3:a,N4:1:broadband:3:a,N5:1:broadband:-:d,N6:1:broadband:-:e,N7:2:broadband:-:b,N9:1:broadband:-:g" ] \
           && [ "$(P -At -c "SELECT count(*) FROM headend_node_member_tbl")" = "$members_before" ]; then
            echo "  ok   lasthop members, $pass run: a mid-path router joins the nearest building node; already a device, destination only, no flags, no building within the limit, a shared city point with two buildings near and a non-carrier AS kept out; a shared city point with a single building 1.7 km away joins it (boris 2026-12-05); the merge tables unchanged"
        else
            echo "  FAIL lasthop members, $pass run: got $(P -At -c "$lmq")"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "CREATE TABLE step5_node_site_tbl (provider_id integer, technology smallint, tract_geoid text, node_id integer, km double precision)" \
         -c "COMMENT ON TABLE step5_node_site_tbl IS 'fixture. Built by step5_node_assign.py.'" \
         -c "INSERT INTO step5_node_site_tbl VALUES (1, 50, '25017000001', 7, 3.5), (1, 50, '25017000002', 7, 6.0), (1, 40, '25017000002', 7, 6.0), (1, 50, '25013000001', 1, 4.0), (1, 50, '25017000003', 3, 1.0), (1, 50, '25017000004', NULL, NULL)" \
         -c "CREATE TABLE node_zcta_tbl (node_id integer, provider_id integer, merge_group text, zcta text, technologies smallint[], tracts integer)" \
         -c "COMMENT ON TABLE node_zcta_tbl IS 'fixture. Built by step7_node_zcta.sql.'" \
         -c "INSERT INTO node_zcta_tbl VALUES (7, 1, 'broadband', '01730', '{50}', 1), (7, 1, 'broadband', '01742', '{40,50}', 1), (1, 1, 'broadband', '01103', '{50}', 1)" \
         -c "CREATE TABLE ip_node_range_tbl (network cidr, isp text, zip text, lat double precision, lon double precision, carriers integer[], outcome text, nearest_km double precision)" \
         -c "COMMENT ON TABLE ip_node_range_tbl IS 'fixture. Built by step6_ip_node.sql.'" \
         -c "INSERT INTO ip_node_range_tbl VALUES ('198.51.200.0/24', 'P1 Fiber', '02466', 42.35, -71.24, '{1}', 'no node of the carrier within building_max_km()', 2.9), ('198.51.201.0/24', 'P2 Cable', '02134-0001', 42.30, -71.10, '{2}', 'no node of the carrier within building_max_km()', 9.9), ('198.51.202.0/24', 'P1 Fiber', '02466', 42.35, -71.24, '{1}', 'placed', 0.1), ('198.51.203.0/24', 'P1 P2', '02466', 42.35, -71.24, '{1,2}', 'no node of the carrier within building_max_km()', 2.9)" >/dev/null 2>&1
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/decision_examples.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "DECISION EXAMPLES DONE" "$log" \
           && grep -qE '^ +7 [|] P1 Cable +[|] broadband +[|] 42.41350 [|] -71.29470 [|] +3 [|] +3.5 [|] +6.0 [|] +6.0 [|] +2 [|] 01730 01742$' "$log" \
           && grep -qE '^ +1 [|] P1 Cable, P1 Fiber [|] broadband +[|] 42.10150 [|] -72.58980 [|] +1 [|] +4.0 [|]' "$log" \
           && grep -qE '^ +7 [|] 10.0.0.21 [|] Lexington +[|] MA +[|] city_fallback +[|]' "$log" \
           && grep -qE '^ +7 [|] +5 [|] devices [|] +1.5 [|]' "$log" \
           && grep -qE '^ +1 [|] +16 [|] devices [|] 89.8 [|]' "$log" \
           && grep -qE '^ +1 [|] P1 Cable [|] +1 [|] +2.9 [|] +0$' "$log" \
           && grep -qE '^ +1 [|] 198.51.200.0/24 [|] P1 Fiber [|] 02466 [|] 42.3500 [|] -71.2400 [|] +3 [|] building [|] 2.9 [|] 1 Washington Street [|] +5 [|] +4$' "$log" \
           && grep -qE '^ +2 [|] 198.51.201.0/24 [|] P2 Cable [|] 02134 [|] 42.3000 [|] -71.1000 [|] +23 [|] building [|] 9.9 [|]' "$log" \
           && ! grep -qE '198.51.20[23].0/24' "$log"; then
            echo "  ok   decision examples, $pass run: the two city centroid nodes with most tract pairs, their devices and nearest other node; ranges with no node within the limit, placed and two-carrier ranges left out, with 5 lasthop routers within 2 km, 4 at a shared point"
        else
            echo "  FAIL decision examples, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            tail -30 "$log" | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DROP TABLE step5_node_site_tbl" >/dev/null 2>&1
    P -f geo/carrier_nodes/decision_examples.sql >"$log" 2>&1
    if grep -q "these are missing or were not built by the file named: step5_node_site_tbl (step5_node_assign.py)" "$log" && ! grep -q "DECISION EXAMPLES DONE" "$log"; then
        echo "  ok   decision examples without step5_node_site_tbl: stops and names it"
    else
        echo "  FAIL decision examples without step5_node_site_tbl"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE node_zcta_tbl, ip_node_range_tbl" >/dev/null 2>&1
    P -q -c "DELETE FROM itdk_lasthop_iface_tbl WHERE node_id IN ('N9', 'N10', 'N11', 'N12', 'N13', 'N14', 'N15', 'N16', 'N17')" -c "DELETE FROM itdk_lasthop_node_tbl WHERE node_id IN ('N9', 'N10', 'N11', 'N12', 'N13', 'N14', 'N15', 'N16', 'N17')" >/dev/null 2>&1
    rm -rf "$ldir2"
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/itdk_lasthop_measure.sql >"$log" 2>&1
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" \
           && grep -qE '^ +5 [|] +5 [|] +4 [|] +0 [|] +1 [|] +4$' "$log" \
           && grep -qE '^ hoiho +[|] +1$' "$log" && grep -qE '^ maxmind +[|] +2$' "$log" \
           && grep -qE '^ a. router, an address seen mid-path +[|] +3 [|] +3$' "$log" \
           && grep -qE '^ b. never mid-path, a destination or end host +[|] +1 [|] +1$' "$log" \
           && grep -qE '^ c. flags unknown +[|] +1 [|] +0$' "$log" \
           && grep -qE '^ a. alone +[|] +3 [|] +3$' "$log" \
           && grep -qE '^ a. under 0.5 km +[|] +1$' "$log" \
           && grep -qE '^ b. 0.5 km to the limit +[|] +1$' "$log" \
           && grep -qE '^ d. 5 to 25 km +[|] +1$' "$log" \
           && grep -qE '^ +2 [|] P2 +[|] +1 [|] +1 [|] +0 [|] +0$' "$log" \
           && grep -qE '^ +1 [|] P1 [A-Za-z]+ +[|] +2 [|] +2 [|] +2 [|] +1$' "$log" \
           && grep -q "ITDK LASTHOP MEASURE DONE" "$log"; then
            echo "  ok   lasthop measure, $pass run: located by method, shared points, nearest building, already our devices"
        else
            echo "  FAIL lasthop measure, $pass run"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            sed -n '/a. LASTHOP ROUTERS/,$p' "$log" | head -50 | sed 's/^/        /'
            status=1
        fi
    done
    python3 geo/carrier_nodes/ipapi_mock.py 18766 &
    imock=$!
    sleep 1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" IPAPI_URL=http://127.0.0.1:18766 \
          python3 geo/carrier_nodes/ipapi_router_test.py --provider 1 --lat 42.3370 --lon -71.2092 --radius-km 4 2>&1)
    kill "$imock" 2>/dev/null
    if echo "$out" | grep -q "^IPAPI ROUTER TEST DONE: 4 sites, 3 addresses, 1 more than 50 km from every listed site" \
       && echo "$out" | grep -q "ip-api: rate limited, waiting 2 s" \
       && [ "$(echo "$out" | grep -c '^SITE node ')" = 4 ] \
       && echo "$out" | grep -q "^  4 nodes of provider 1 within 4.0 km\|^4 nodes of provider 1 within 4.0 km of 42.3370, -71.2092, 3 addresses" \
       && echo "$out" | grep -q "^  3 located: median 0.1 km from the site; within 2 km 2, 10 km 2, 50 km 2; nearest this site 2, nearest another listed site 0, over 50 km from every site 1; 2 distinct cities" \
       && echo "$out" | grep -q "^  0 located: median - km" \
       && ! echo "$out" | grep -q "Brookline" \
       && ! echo "$out" | grep -q "192.0.2.99"; then
        echo "  ok   ip-api router test: the carrier nodes within the radius only, a device and its sibling interface, a scattered address counted, the 429 retried"
    else
        echo "  FAIL ip-api router test"
        echo "$out" | tail -40 | sed 's/^/        /'
        status=1
    fi
    P -q -c "CREATE TABLE node_zcta_tbl (node_id integer, provider_id integer, merge_group text, zcta text, technologies smallint[], tracts integer)" \
         -c "COMMENT ON TABLE node_zcta_tbl IS 'fixture. Built by step7_node_zcta.sql.'" \
         -c "INSERT INTO node_zcta_tbl VALUES (3, 1, 'broadband', '02458', '{50}', 1), (4, 1, 'broadband', '02445', '{50}', 1)" \
         -c "CREATE TABLE ip_node_range_tbl (network cidr, zip text)" \
         -c "COMMENT ON TABLE ip_node_range_tbl IS 'fixture. Built by step6_ip_node.sql.'" \
         -c "INSERT INTO ip_node_range_tbl VALUES ('198.18.7.0/24', '02458'), ('198.18.8.0/31', NULL), ('198.18.9.0/31', NULL)" \
         -c "CREATE TABLE ip_node_tbl (network cidr, provider_id integer, merge_group text, node_id integer, km double precision)" \
         -c "COMMENT ON TABLE ip_node_tbl IS 'fixture. Built by step6_ip_node.sql.'" \
         -c "INSERT INTO ip_node_tbl VALUES ('198.18.7.0/24', 1, 'broadband', 3, 0.1), ('198.18.8.0/31', 1, 'broadband', 4, 0.2), ('198.18.9.0/31', 1, 'broadband', 4, 0.3)" >/dev/null 2>&1
    python3 geo/carrier_nodes/ipapi_mock.py 18769 &
    zmock=$!
    sleep 1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" IPAPI_URL=http://127.0.0.1:18769 \
          python3 geo/carrier_nodes/ipapi_node_zip_test.py --nodes 4,3 --ranges-per-node 5 --per-range 2 2>&1)
    kill "$zmock" 2>/dev/null
    blk3c=$(echo "$out" | sed -n '/^NODE 3, CUSTOMER/,/^NODE 4/p')
    if echo "$out" | grep -q "^NODE ZIP TEST DONE: 2 nodes, 9 addresses" \
       && echo "$out" | grep -q "serves 1 ZCTAs: 02458" \
       && echo "$out" | grep -q "^  3 located: own set 1, another tested node 0, neither 2, no ZIP 0; 3 distinct ZIPs" \
       && echo "$blk3c" | grep -q "^  2 located: own set 1, another tested node 1, neither 0, no ZIP 0; 2 distinct ZIPs" \
       && echo "$blk3c" | grep -q "equals the ZIP stored for the range on 1 of 2" \
       && echo "$out" | grep -q "^  2 located: own set 1, another tested node 0, neither 1, no ZIP 0" \
       && echo "$out" | grep -qE "^  198.18.9.1 .*ip-api: reserved range" \
       && ! echo "$out" | grep -q "198.18.7.0 \|198.18.7.255\|192.0.2.99"; then
        echo "  ok   node ZIP test: router and customer addresses per node, own set, another node, neither, spread inside each range"
    else
        echo "  FAIL node ZIP test"
        echo "$out" | tail -40 | sed 's/^/        /'
        status=1
    fi
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" IPAPI_URL=http://127.0.0.1:18769 \
          python3 geo/carrier_nodes/ipapi_node_zip_test.py --nodes 3,99999 2>&1)
    if echo "$out" | grep -q "^NODE ZIP TEST NOT DONE: these node ids are not in headend_node_tbl: 99999"; then
        echo "  ok   node ZIP test, an unknown node id: says so"
    else
        echo "  FAIL node ZIP test, an unknown node id"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" IPAPI_URL=http://127.0.0.1:18766 \
          python3 geo/carrier_nodes/ipapi_router_test.py --provider 1 --lat 38.57 --lon -76.08 --radius-km 6 2>&1)
    if echo "$out" | grep -q "^IPAPI ROUTER TEST NOT DONE: no node of provider 1 is within 6.0 km of 38.5700, -76.0800"; then
        echo "  ok   ip-api router test, a point with no node: says so"
    else
        echo "  FAIL ip-api router test, a point with no node"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    P -q -c "COMMENT ON TABLE itdk_lasthop_node_tbl IS 'x. Built by itdk_lasthop_load.py. INCOMPLETE: a load did not finish.'" >/dev/null 2>&1
    P -f geo/carrier_nodes/itdk_lasthop_measure.sql >"$log" 2>&1
    if grep -q "itdk_lasthop_node_tbl did not come from a finished itdk_lasthop_load.py load" "$log"; then
        echo "  ok   lasthop measure, an unfinished load: stops"
    else
        echo "  FAIL lasthop measure, an unfinished load"
        tail -4 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE itdk_lasthop_iface_tbl" -c "CREATE TABLE itdk_lasthop_iface_tbl (x integer)" -c "INSERT INTO itdk_lasthop_iface_tbl VALUES (7)" >/dev/null 2>&1
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" \
          python3 geo/carrier_nodes/itdk_lasthop_load.py load --dir "$ldir" 2>&1)
    if echo "$out" | grep -q "^ITDK LASTHOP LOAD NOT DONE: these tables exist and were not built by this program: itdk_lasthop_iface_tbl. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT x FROM itdk_lasthop_iface_tbl")" = 7 ]; then
        echo "  ok   lasthop load, a table of the same name it did not build: stops, and drops nothing"
    else
        echo "  FAIL lasthop load, a table of the same name it did not build"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    rm -rf "$ldir"
else
    status=1
fi

echo
lap
echo "SUITE 15 of 16: measured per-ASN rulings"
if fresh_db; then
    mapq="SELECT string_agg(asn || ':' || decision || ':' || coalesce(bdc_brand_name, ''), ',' ORDER BY asn, decision, bdc_brand_name) FROM asn_bdc_brand_map_tbl"
    out=$(P -f geo/carrier_nodes/asn_measured_rulings.sql 2>&1)
    if echo "$out" | grep -q "asn_bdc_brand_map_tbl is missing or lacks the columns note. Nothing was changed." \
       && [ "$(P -At -c "SELECT to_regclass('asn_measured_ruling_removed_tbl') IS NULL")" = t ]; then
        echo "  ok   measured rulings, a map without the note column: stops before creating anything"
    else
        echo "  FAIL measured rulings, a map without the note column"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE asn_bdc_brand_map_tbl" \
         -c "CREATE TABLE asn_bdc_brand_map_tbl (asn bigint NOT NULL, decision text NOT NULL, bdc_brand_name text, bdc_provider_id integer, note text, approved_at timestamptz NOT NULL DEFAULT now())" \
         -c "INSERT INTO asn_bdc_brand_map_tbl (asn, decision, bdc_brand_name, bdc_provider_id, note) VALUES (396982, 'brand', 'Google Fiber', 7, 'name pairing'), (396982, 'brand', 'Webpass', 8, 'name pairing'), (16591, 'brand', 'Google Fiber', 7, 'real'), (15169, 'brand', 'Google Fiber', 7, 'name pairing'), (20190, 'not_a_carrier', NULL, NULL, 'flowers')" >/dev/null
    for pass in first again; do
        out=$(P -f geo/carrier_nodes/asn_measured_rulings.sql 2>&1)
        if echo "$out" | grep -q "^ASN MEASURED RULINGS DONE$" \
           && [ "$(P -At -c "$mapq WHERE asn IN (16591, 20190, 396982, 15169)")" = "15169:not_a_carrier:,16591:brand:Google Fiber,20190:not_a_carrier:,396982:not_a_carrier:" ] \
           && [ "$(P -At -c "SELECT count(*) FILTER (WHERE decision = 'not_a_carrier') || '/' || count(*) FILTER (WHERE decision = 'brand') FROM asn_bdc_brand_map_tbl")" = "16/1" ] \
           && [ "$(P -At -c "SELECT string_agg(asn || ':' || bdc_brand_name || ':' || note, ',' ORDER BY asn, bdc_brand_name) FROM asn_measured_ruling_removed_tbl")" = "15169:Google Fiber:name pairing,396982:Google Fiber:name pairing,396982:Webpass:name pairing" ] \
           && echo "$out" | grep -qE "^ +16591 \| Google Fiber +\| +7$"; then
            echo "  ok   measured rulings, $pass run: the Google ASNs other than AS16591 backed up then replaced by not_a_carrier, Google Fiber AS16591 and other rulings untouched, the rest of the brand listed"
        else
            echo "  FAIL measured rulings, $pass run"
            echo "$out" | tail -25 | sed 's/^/        /'
            P -At -c "$mapq" | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "ALTER TABLE asn_measured_ruling_removed_tbl RENAME TO asn_measured_keep_tbl" \
         -c "CREATE TABLE asn_measured_ruling_removed_tbl (x integer)" \
         -c "INSERT INTO asn_bdc_brand_map_tbl (asn, decision, bdc_brand_name, bdc_provider_id) VALUES (396982, 'brand', 'Google Fiber', 7)" >/dev/null
    out=$(P -f geo/carrier_nodes/asn_measured_rulings.sql 2>&1)
    if echo "$out" | grep -q "asn_measured_ruling_removed_tbl exists and was not built by asn_measured_rulings.sql. NOTHING WAS CHANGED." \
       && [ "$(P -At -c "$mapq WHERE asn IN (16591, 20190, 396982)")" = "16591:brand:Google Fiber,20190:not_a_carrier:,396982:brand:Google Fiber,396982:not_a_carrier:" ]; then
        echo "  ok   measured rulings, a backup table of the same name it did not build: stops, changes nothing"
    else
        echo "  FAIL measured rulings, a backup table it did not build"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
else
    status=1
fi

echo
lap
echo "SUITE 16 of 16: step d, the headends an LLM names near hops with no building"
if fresh_db; then
    step "fixture, the merge devices and buildings" geo/carrier_nodes/carrier_node_merge_fixture.sql
    hd=$(mktemp -d)
    merge16() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" python3 geo/carrier_nodes/carrier_node_merge.py 2>&1; }
    out=$(merge16)
    if echo "$out" | grep -q "^NODE MERGE DONE: 23 nodes" && echo "$out" | grep -q "headend_llm_site_tbl is absent, so no LLM headend sites are added"; then
        echo "  ok   merge before step d: the same 23 nodes, and it says no LLM sites are added"
    else
        echo "  FAIL merge before step d"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    hdfix=$(mktemp)
    "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find_fixture.py > "$hdfix"
    step "fixture, ranges with no node, named lasthop routers, filings" "$hdfix"
    rm -f "$hdfix"
    python3 geo/carrier_nodes/headend_llm_mock.py 18781 "$hd/llm.log" &
    hlmock=$!
    python3 geo/carrier_nodes/census_geocoder_mock.py 18782 "$hd/geo.log" &
    hgmock=$!
    sleep 1
    touch "$hd/llm.log" "$hd/geo.log"
    hlenv="PATH=$PGBIN:$PATH PGHOST=$PGSOCK PGUSER=$PGUSER_V PGDATABASE=$PGDB HEADEND_LLM_CSV=$hd/ask.csv HEADEND_GEOCODE_CSV=$hd/geo.csv HEADEND_ANSWERS_CSV=$hd/answers.csv HEADEND_PENDING_PROMPT=$hd/pending.txt HEADEND_LLM_REPLIES=$hd/replies.txt CENSUS_GEOCODER_URL=http://127.0.0.1:18782 CENSUS_PAUSE=0 GEOCODER_RETRY_SECONDS=0.01 NOMINATIM_URL=http://127.0.0.1:18782 NOMINATIM_PAUSE=0 LLM_API_URL=http://127.0.0.1:18781/v1/chat/completions LLM_API_KEY=fixture LLM_MODEL=fixture-model LLM_WIRE=openai LLM_RETRY_SLEEP=0.01 LLM_CHUNK_PAUSE=0 GEMINI_API_KEY= GOOGLE_API_KEY= GEMINI_KEY= GOOGLE_GENAI_API_KEY= GOOGLE_AI_API_KEY= GOOGLE_GEMINI_API_KEY= GENAI_API_KEY= GROQ_API_KEY= OPENROUTER_API_KEY= ANTHROPIC_API_KEY= OPENAI_API_KEY= LLM_MODELS= LLM_ENV_FILE=$hd/none.env"
    hl() { env $hlenv "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find.py "$@" 2>&1; }
    hlv() { env $hlenv "$@" "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find.py 2>&1; }
    printf '%s\n' 'address,status,lat,lon,matched_address,city,state,zip,fetched_at' '"100 Good St, Springfield, IL 62701",found,39.801,-89.651,"100 GOOD ST, SPRINGFIELD, IL, 62701",SPRINGFIELD,IL,62701,2026-12-08T00:00:00+0000' > "$hd/geo.csv"
    out=$(hl --count)
    if echo "$out" | grep -q "^4 carrier and city congregations: 3 with ranges, 1 of routers alone; 0 answered in $hd/ask.csv, 0 answered in the answers file $hd/answers.csv, 4 to ask in 1 requests of up to 25$" \
       && echo "$out" | grep -q "^ranges with no node of their carrier within building_max_km() or 25 km, by carrier: 8 in 3 carrier and city pairs; 1 with no city or two-letter state from ip-api, not used$" \
       && echo "$out" | grep -q "^CLLI codes of routers with no nodes.geo region placed by their rate centre, clli_site_tbl: 1$" \
       && echo "$out" | grep -q "^lasthop routers of carriers, --routers named: 7 router and carrier pairs, 4 give a city; not used: a CLLI code whose state is not the nodes.geo region 1; no CLLI or located place in its name 1; not in the US by nodes.geo 1$" \
       && echo "$out" | grep -q "^nodes.geo regions of the routers whose CLLI state differs, most common: WI 1$" \
       && echo "$out" | grep -q "^carrier and city pairs of routers alone where the carrier already has a building, not asked: 1$" \
       && echo "$out" | grep -q "^  1|SPRINGFIELD|IL  Springfield, IL: 5 ranges, 2 routers, CLLI spfdil$" \
       && echo "$out" | grep -q "^HEADEND LLM DONE: counted only, nothing asked and no table changed; sources: ranges yes, routers yes (named)$" \
       && [ ! -s "$hd/llm.log" ] && [ ! -s "$hd/geo.log" ] && [ ! -f "$hd/ask.csv" ] \
       && [ "$(P -At -c "SELECT count(*) FROM pg_class WHERE relname LIKE 'headend_llm_%_tbl'")" = 0 ]; then
        echo "  ok   step d --count: ranges by carrier and folded city, a two-carrier range in both, no city left out; named routers by CLLI and place, a CLLI in another state, an unnamed router, a router abroad and a city with a building left out; nothing asked or written"
    else
        echo "  FAIL step d --count"
        echo "$out" | tail -20 | sed 's/^/        /'
        status=1
    fi
    out=$(hl --count --routers all)
    if echo "$out" | grep -q "^6 carrier and city congregations: 3 with ranges, 3 of routers alone" \
       && echo "$out" | grep -q "no usable name hint, used at its nodes.geo city (--routers all) 2" \
       && echo "$out" | grep -q "^  1|DECATUR|IL  Decatur, IL: 0 ranges, 1 routers, CLLI -$" \
       && echo "$out" | grep -q "^  1|MILWAUKEE|WI  Milwaukee, WI: 0 ranges, 1 routers, CLLI -$"; then
        echo "  ok   step d --count --routers all: the unnamed router and the one whose CLLI state differs add their nodes.geo cities"
    else
        echo "  FAIL step d --count --routers all"
        echo "$out" | tail -8 | sed 's/^/        /'
        status=1
    fi
    python3 geo/carrier_nodes/headend_llm_mock.py 18784 "$hd/cap_llm.log" &
    hcmock=$!
    sleep 1
    out=$(env $hlenv HEADEND_LLM_CSV="$hd/cap_ask.csv" HEADEND_GEOCODE_CSV="$hd/cap_geo.csv" HEADEND_PENDING_PROMPT="$hd/cap_pending.txt" \
          LLM_API_URL=http://127.0.0.1:18784/v1/chat/completions "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find.py --chunk 1 --max-requests 2 2>&1)
    kill "$hcmock" 2>/dev/null
    if echo "$out" | grep -q "^--max-requests 2: the 2 largest are asked this run, the 2 after them on later runs$" \
       && echo "$out" | grep -q "^HEADEND LLM DONE, 2 CONGREGATIONS NOT YET ANSWERED: 4 sites accepted of 8 addresses; 0 not answered by a model, 2 beyond --max-requests" \
       && [ "$(cut -d, -f1 "$hd/cap_ask.csv" | sort -u | tr '\n' ' ')" = "1|SPRINGFIELD|IL 2|SAINT LOUIS|MO key " ] \
       && grep -q "^1. Key 2|SPRINGFIELD|IL. " "$hd/cap_pending.txt" && grep -q "^2. Key 2|PEORIA|IL. " "$hd/cap_pending.txt" \
       && [ "$(grep -c '^llm ' "$hd/cap_llm.log")" = 3 ]; then
        echo "  ok   step d --max-requests 2 --chunk 1: the two largest congregations asked, the other two counted and written to the pending prompt"
    else
        echo "  FAIL step d --max-requests"
        echo "        keys: $(cut -d, -f1 "$hd/cap_ask.csv" | sort -u | tr '\n' ' ') llm: $(grep -c '^llm ' "$hd/cap_llm.log")"
        grep "Key" "$hd/cap_pending.txt" | sed 's/^/        /'
        P -At -c "SELECT address || ' => ' || outcome FROM headend_llm_answer_tbl WHERE key LIKE '2|SAINT%'" | sed 's/^/        /'
        grep -c . "$hd/cap_geo.csv" | sed 's/^/        geocode rows /'
        echo "$out" | tail -8 | sed 's/^/        /'
        status=1
    fi
    P -q -c "DROP TABLE headend_llm_site_tbl, headend_llm_answer_tbl, headend_llm_cong_tbl" >/dev/null 2>&1
    python3 geo/carrier_nodes/headend_llm_mock.py 18786 "$hd/safe_llm.log" &
    hsmock=$!
    sleep 1
    hsafe() { env $hlenv HEADEND_LLM_CSV="$hd/safe_ask.csv" HEADEND_GEOCODE_CSV="$hd/safe_geo.csv" HEADEND_PENDING_PROMPT="$hd/safe_pending.txt" \
              LLM_WIRE=gemini LLM_API_URL=http://127.0.0.1:18786/v1beta LLM_MODEL=gemini-fixture \
              "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find.py --chunk 4 2>&1; }
    for pass in first again; do
        out=$(hsafe)
        if echo "$out" | grep -q "^HEADEND LLM DONE, 1 CONGREGATIONS NOT YET ANSWERED: 4 sites accepted of 8 addresses; 0 not answered by a model, 0 beyond --max-requests, 1 withheld for safety, 0 left when --max-minutes ran out;" \
           && [ "$(grep -c '^llm ' "$hd/safe_llm.log")" = 6 ] \
           && [ "$(P -At -c "SELECT string_agg(key || ':' || asked, ',' ORDER BY key) FROM headend_llm_cong_tbl")" = "1|SPRINGFIELD|IL:answered,2|PEORIA|IL:withheld for safety,2|SAINT LOUIS|MO:answered,2|SPRINGFIELD|IL:answered" ] \
           && grep -q "^1. Key 2|PEORIA|IL. " "$hd/safe_pending.txt" \
           && { [ "$pass" = again ] || { echo "$out" | grep -q "^  LLM: 1 models withheld the reply for safety; its 4 congregations are asked in two halves$" \
                && echo "$out" | grep -q "^  LLM: 2|PEORIA|IL withheld for safety by every model; it waits for the answers file$" \
                && ! echo "$out" | grep -q "finishReason SAFETY; waiting"; }; }; then
            echo "  ok   step d, $pass run, a reply Gemini withholds for safety: not retried, the batch split in halves down to the one congregation, which is kept for the answers file and not asked again"
        else
            echo "  FAIL step d, $pass run, a reply withheld for safety; llm requests $(grep -c '^llm ' "$hd/safe_llm.log")"
            echo "        asked: $(P -At -c "SELECT string_agg(key || ':' || asked, ',' ORDER BY key) FROM headend_llm_cong_tbl")"
            grep "Key" "$hd/safe_pending.txt" | sed 's/^/        /'
            echo "$out" | grep -E "LLM|HEADEND" | tail -12 | sed 's/^/        /'
            status=1
        fi
    done
    kill "$hsmock" 2>/dev/null
    python3 geo/carrier_nodes/headend_llm_mock.py 18787 "$hd/over_llm.log" &
    homock=$!
    sleep 1
    for pass in first again; do
        before=$(grep -c '^llm ' "$hd/over_llm.log" 2>/dev/null || echo 0)
        out=$(env $hlenv HEADEND_LLM_CSV="$hd/over_ask.csv" HEADEND_GEOCODE_CSV="$hd/over_geo.csv" HEADEND_PENDING_PROMPT="$hd/over_pending.txt" \
              LLM_WIRE=gemini LLM_API_URL=http://127.0.0.1:18787/v1beta LLM_MODEL=gemini-fixture LLM_MODELS=gemini:gemini-down \
              "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find.py --chunk 4 2>&1)
        posts=$(( $(grep -c '^llm ' "$hd/over_llm.log") - before ))
        want_posts=$([ "$pass" = first ] && echo 5 || echo 4)
        if echo "$out" | grep -q "^HEADEND LLM DONE, 4 CONGREGATIONS NOT YET ANSWERED: 0 sites accepted of 0 addresses; 4 not answered by a model, 0 beyond --max-requests, 0 withheld for safety, 0 left when --max-minutes ran out;" \
           && ! echo "$out" | grep -q "two halves" && [ "$posts" = "$want_posts" ]; then
            echo "  ok   step d, $pass run, one model withholds for safety and the other is overloaded: not split, the batch waits for a later run; $posts requests"
        else
            echo "  FAIL step d, $pass run, safety and overload together; $posts requests, wanted $want_posts"
            echo "$out" | grep -E "LLM|HEADEND" | tail -8 | sed 's/^/        /'
            status=1
        fi
    done
    kill "$homock" 2>/dev/null
    for pass in first again; do
        bport=$([ "$pass" = first ] && echo 18788 || echo 18789)
        python3 geo/carrier_nodes/headend_llm_mock.py $bport "$hd/budget_llm_$pass.log" &
        hbmock=$!
        sleep 1
        bt0=$(date +%s)
        out=$(env $hlenv HEADEND_LLM_CSV="$hd/budget_ask.csv" HEADEND_GEOCODE_CSV="$hd/budget_geo.csv" HEADEND_PENDING_PROMPT="$hd/budget_pending.txt" \
              LLM_API_URL=http://127.0.0.1:$bport/v1/chat/completions LLM_RETRY_SLEEP=6 "${H3_PY:-python3}" geo/carrier_nodes/headend_llm_find.py --chunk 1 --max-minutes 0.0001 2>&1)
        bsecs=$(($(date +%s) - bt0))
        kill "$hbmock" 2>/dev/null
        if echo "$out" | grep -q "^HEADEND LLM DONE, 4 CONGREGATIONS NOT YET ANSWERED: 0 sites accepted of 0 addresses; 0 not answered by a model, 0 beyond --max-requests, 0 withheld for safety, 4 left when --max-minutes ran out;" \
           && echo "$out" | grep -q "^  LLM: --max-minutes 0.0001 reached during a request; the 4 congregations left are not asked this run$" \
           && [ "$(grep -c '^llm ' "$hd/budget_llm_$pass.log")" = 1 ] && [ "$(grep -c 'Key ' "$hd/budget_pending.txt")" = 4 ] \
           && [ "$bsecs" -lt 5 ]; then
            echo "  ok   step d --max-minutes, $pass run: the time runs out after the first request's 429, no 6 s retry wait past it, no further request; the 4 congregations counted and written to the pending prompt"
        else
            echo "  FAIL step d --max-minutes, $pass run; requests $(grep -c '^llm ' "$hd/budget_llm_$pass.log"), $bsecs s"
            echo "$out" | grep -E "LLM|HEADEND" | tail -6 | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "DROP TABLE headend_llm_site_tbl, headend_llm_answer_tbl, headend_llm_cong_tbl" -c "DELETE FROM clli_site_tbl" >/dev/null 2>&1
    cr() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" python3 geo/carrier_nodes/clli_resolve.py resolve --lasthop --dry-run 2>&1; }
    for pass in first again; do
        out=$(cr)
        if [ "$out" = "CLLI RESOLVE DRY RUN: 1 codes to resolve, 1 routers; the first: spfdil" ] \
           && [ "$(P -At -c "SELECT count(*) FROM clli_site_tbl")" = 0 ]; then
            echo "  ok   rate centres, $pass dry run: the one CLLI code of a router with no nodes.geo region and no rate centre yet; the code of a router whose region is set left out; nothing fetched or written"
        else
            echo "  FAIL rate centres, $pass dry run: $out"
            status=1
        fi
    done
    P -q -c "DROP TABLE clli_site_tbl" >/dev/null 2>&1
    out=$(cr)
    if [ "$out" = "CLLI RESOLVE DRY RUN: 1 codes to resolve, 1 routers; the first: spfdil" ] \
       && [ "$(P -At -c "SELECT to_regclass('clli_site_tbl') IS NOT NULL")" = t ]; then
        echo "  ok   rate centres, no clli_site_tbl: created alone, without schema.sql"
    else
        echo "  FAIL rate centres, no clli_site_tbl: $out"
        status=1
    fi
    : > "$hd/geo.log"
    haq="SELECT string_agg(key || '>' || address || '>' || left(outcome, 2) || coalesce(site_id, ''), ',' ORDER BY key, address) FROM headend_llm_answer_tbl"
    hsq="SELECT string_agg(site_id || ':' || technology || ':' || ring || ':' || street_line || ':' || locality, ',' ORDER BY site_id, technology) FROM headend_llm_site_tbl"
    hawant="1|SPRINGFIELD|IL>100 Good St, Springfield, IL 62701>a.llm:1@39.8010,-89.6510,1|SPRINGFIELD|IL>200 Far Rd, Chatham, IL 62629>c.,1|SPRINGFIELD|IL>300 Nowhere Ln, Springfield, IL>b.,1|SPRINGFIELD|IL>400 Remote Rd, Springfield, IL>d.,1|SPRINGFIELD|IL>500 Bare St, Springfield, IL>e.,2|PEORIA|IL>600 Phone Ave, Peoria, IL>a.llm:2@40.6940,-89.5890,2|PEORIA|IL>Main Street, Springfield, IL>b.,2|SAINT LOUIS|MO>1010 Pine St, St. Louis, MO 63101>a.llm:2@38.6282,-90.1955,2|SAINT LOUIS|MO>700 Fiber Way, St. Louis, MO 63101>a.llm:2@38.6310,-90.1930,2|SAINT LOUIS|MO>750 Edge Rd, St. Louis, MO>a.llm:2@39.0300,-90.1930"
    hswant="llm:1@39.8010,-89.6510:40:0:100 GOOD ST:SPRINGFIELD,llm:1@39.8010,-89.6510:50:0:100 GOOD ST:SPRINGFIELD,llm:2@38.6282,-90.1955:40:0:1010 PINE STREET:SAINT LOUIS,llm:2@38.6310,-90.1930:40:0:700 FIBER WAY:SAINT LOUIS,llm:2@39.0300,-90.1930:40:0:750 EDGE RD:SAINT LOUIS,llm:2@40.6940,-89.5890:40:1:600 PHONE AVE:PEORIA"
    for pass in first again; do
        out=$(hl)
        if echo "$out" | grep -q "^HEADEND LLM DONE: 4 congregations, 5 sites accepted of 10 addresses, 0 geocodes to retry; sources: ranges yes, routers yes (named)$" \
           && [ "$(P -At -c "$haq")" = "$hawant" ] && [ "$(P -At -c "$hsq")" = "$hswant" ] \
           && [ "$(grep -c '^llm ' "$hd/llm.log")" = 2 ] && [ "$(grep -c '^address ' "$hd/geo.log")" = 9 ] \
           && [ "$(grep -c '^search ' "$hd/geo.log")" = 2 ] && [ -f "$hd/geo.csv.v1.bak" ] && [ "$(head -1 "$hd/geo.csv")" = "address,status,lat,lon,matched_address,city,state,zip,fetched_at,source" ] \
           && { [ "$pass" = again ] || echo "$out" | grep -q "^converted $hd/geo.csv to the layout that records the geocoder"; } \
           && [ "$(P -At -c "SELECT string_agg(key || ':' || asked, ',' ORDER BY key) FROM headend_llm_cong_tbl")" = "1|SPRINGFIELD|IL:answered,2|PEORIA|IL:answered,2|SAINT LOUIS|MO:answered,2|SPRINGFIELD|IL:answered" ]; then
            echo "  ok   step d, $pass run: one request after a 429, each check failed once, ring 1, a folded Saint Louis from a markdown reply, a repeat and a sixth address dropped, an address the Census geocoder lacks found by Nominatim, a geocode file of the first layout converted with its answer kept; the second run asks and geocodes nothing"
        else
            echo "  FAIL step d, $pass run: got $(P -At -c "$haq")"
            P -At -c "$hsq" | sed 's/^/        sites /'
            echo "        llm requests $(grep -c '^llm ' "$hd/llm.log"), geocodes $(grep -c '^address ' "$hd/geo.log")"
            echo "$out" | tail -20 | sed 's/^/        /'
            status=1
        fi
    done
    out=$(merge16)
    hbq="SELECT string_agg(osm_id || ':' || technology || ':' || brand_name || ':' || addr_source || ':' || street_line || ':' || match_city, ',' ORDER BY osm_id, technology) FROM headend_node_building_tbl WHERE attribution = 'llm headend'"
    sprq="SELECT string_agg(m.member_id || ':' || n.basis, ',' ORDER BY m.member_id COLLATE ucs_basic) FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id WHERE m.member_id IN ('10.0.0.8', '10.0.0.18')"
    if echo "$out" | grep -q "^NODE MERGE DONE: 27 nodes" \
       && [ "$(P -At -c "$sprq")" = "10.0.0.18:city centroid,10.0.0.8:city centroid" ] \
       && echo "$out" | grep -q "^city and state matching of centroid devices: building states found by the Census geocoder 0; building state lookups that failed, asked again next run 0; building cities of a node with no known state, so matching no centroid device 0; centroid devices with a city and no known state 0$" \
       && [ "$(P -At -c "$hbq")" = "llm:1@39.8010,-89.6510:40:P1 Cable:geocoded llm address:100 GOOD ST:SPRINGFIELD,llm:1@39.8010,-89.6510:50:P1 Fiber:geocoded llm address:100 GOOD ST:SPRINGFIELD,llm:2@38.6282,-90.1955:40:P2:geocoded llm address:1010 PINE STREET:SAINT LOUIS,llm:2@38.6310,-90.1930:40:P2:geocoded llm address:700 FIBER WAY:SAINT LOUIS,llm:2@39.0300,-90.1930:40:P2:geocoded llm address:750 EDGE RD:SAINT LOUIS,llm:2@40.6940,-89.5890:40:P2:geocoded llm address:600 PHONE AVE:PEORIA" ]; then
        echo "  ok   merge after step d: the accepted sites are buildings, attribution llm headend, with the brand of each technology and the geocoded address, 4 more nodes; the Springfield MA centroid devices keep their own node, since the new building in Springfield is in IL (city and state matched, boris 2026-12-08)"
    else
        echo "  FAIL merge after step d: got $(P -At -c "$hbq")"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    P -q -c "UPDATE node_asn_wide_tbl SET region_eff = '' WHERE node_ip = '10.0.0.8'" -c "UPDATE osm_exchange_addr_fill_tbl SET state = NULL WHERE osm_id = 'w20'" >/dev/null 2>&1
    for pass in first again; do
    out=$(merge16)
    if echo "$out" | grep -q "^city and state matching of centroid devices: building states found by the Census geocoder 0; building state lookups that failed, asked again next run 1; building cities of a node with no known state, so matching no centroid device 1; centroid devices with a city and no known state 1$" \
       && [ "$(P -At -c "SELECT reason FROM headend_node_excluded_tbl WHERE node_ip = '10.0.0.8'")" = "city centroid, the device has no known state" ] \
       && [ "$(P -At -c "SELECT n.basis FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id WHERE m.member_id = '10.0.0.16'")" != "building" ]; then
        echo "  ok   merge, $pass run, a centroid device with no known state is left out with the reason, and a building with a city and no known state, the Census geocoder unreachable, takes no centroid device; each counted"
    else
        echo "  FAIL merge, $pass run, unknown states"
        echo "$out" | grep "city and state" | sed 's/^/        /'
        P -At -c "SELECT reason FROM headend_node_excluded_tbl WHERE node_ip IN ('10.0.0.8', '10.0.0.16')" | sed 's/^/        /'
        status=1
    fi
    done
    for pass in first again; do
    out=$(env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" CENSUS_GEOCODER_URL=http://127.0.0.1:18782 BUILDING_STATE_CSV="$hd/bs.csv" python3 geo/carrier_nodes/carrier_node_merge.py 2>&1)
    if echo "$out" | grep -q "^city and state matching of centroid devices: building states found by the Census geocoder 1; building state lookups that failed, asked again next run 0; building cities of a node with no known state, so matching no centroid device 0; centroid devices with a city and no known state 1$" \
       && [ "$(P -At -c "SELECT n.basis FROM headend_node_member_tbl m JOIN headend_node_tbl n ON n.node_id = m.node_id WHERE m.member_id = '10.0.0.16'")" = building ] \
       && [ "$(grep -c '^42.633400,-71.316200$' "$hd/geo.log")" = 1 ] && grep -q '^42.63340,-71.31620,MA,' "$hd/bs.csv"; then
        echo "  ok   merge, $pass run, the Census geocoder gives the building with no known state its state: Lowell, MA takes its centroid device; asked once, then from the cache"
    else
        echo "  FAIL merge, $pass run, the state from the Census geocoder"
        echo "$out" | grep "city and state" | sed 's/^/        /'
        status=1
    fi
    done
    P -q -c "UPDATE node_asn_wide_tbl SET region_eff = 'MA' WHERE node_ip = '10.0.0.8'" -c "UPDATE osm_exchange_addr_fill_tbl SET state = 'Massachusetts' WHERE osm_id = 'w20'" >/dev/null 2>&1
    P -q -c "UPDATE ip_node_range_tbl SET outcome = 'placed' WHERE network <<= '10.20.0.0/16'" >/dev/null 2>&1
    out=$(hl)
    if echo "$out" | grep -q "^HEADEND LLM DONE: 1 congregations, 5 sites accepted of 10 addresses" \
       && [ "$(P -At -c "$hsq")" = "$hswant" ] && [ "$(grep -c '^llm ' "$hd/llm.log")" = 2 ]; then
        echo "  ok   step d, the ranges its sites placed and the buildings they became: those congregations end, and their sites are kept"
    else
        echo "  FAIL step d, congregations that ended"
        P -At -c "$hsq" | sed 's/^/        /'
        echo "$out" | tail -8 | sed 's/^/        /'
        status=1
    fi
    P -q -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, mobile_transit, lat, lon, city, state_code) VALUES ('10.22.0.0/24', 'f', 40.110, -88.207, 'Urbana', 'IL')" \
         -c "INSERT INTO ip_node_range_tbl VALUES ('10.22.0.0/24', '{1}', 'no node of the carrier within building_max_km()', 40.110, -88.207)" >/dev/null 2>&1
    out=$(hlv LLM_MODEL=fixture-down)
    rc=$?
    if [ "$rc" = 0 ] && echo "$out" | grep -q "^HEADEND LLM DONE, 1 CONGREGATIONS NOT YET ANSWERED: 5 sites accepted of 10 addresses" \
       && grep -q "^1. Key 1|URBANA|IL. Carrier: P1 Cable / P1 DSL / P1 Fiber. City: Urbana, IL.$" "$hd/pending.txt" \
       && [ "$(P -At -c "SELECT asked FROM headend_llm_cong_tbl WHERE key = '1|URBANA|IL'")" = "not yet answered" ] \
       && [ "$(P -At -c "$hsq")" = "$hswant" ]; then
        echo "  ok   step d, every model failing: ends DONE with the number not answered, writes the pending prompt with keys, keeps the sites"
    else
        echo "  FAIL step d, every model failing, exit $rc"
        echo "$out" | tail -8 | sed 's/^/        /'
        status=1
    fi
    {
        echo 'key,status,address,kind,reason,answered_by'
        echo '1|URBANA|IL,site,"800 Kiro St, Urbana, IL 61801",central office,known,kiro'
        echo '9|NOWHERE|ZZ,unknown,,,not a congregation,kiro'
    } > "$hd/answers.csv"
    out=$(hlv LLM_API_URL= LLM_API_KEY= LLM_MODEL=)
    if echo "$out" | grep -q "^HEADEND LLM DONE: 2 congregations, 6 sites accepted of 11 addresses" \
       && echo "$out" | grep -q "^NOTE: 1 keys of $hd/answers.csv are not congregations still to answer this run and are not used: 9|NOWHERE|ZZ$" \
       && [ "$(P -At -c "SELECT site_id || ':' || technology FROM headend_llm_site_tbl WHERE locality = 'URBANA'")" = "llm:1@40.1110,-88.2070:10" ] \
       && grep -q "answers file, kiro" "$hd/ask.csv"; then
        echo "  ok   step d, the answers file: an answer for a congregation no model answered is judged and accepted, and kept in the answer file; a key that is no congregation is named"
    else
        echo "  FAIL step d, the answers file"
        echo "$out" | tail -8 | sed 's/^/        /'
        status=1
    fi
    echo '1|URBANA|IL,site,,hub,no address,kiro' >> "$hd/answers.csv"
    before=$(P -At -c "SELECT count(*) FROM headend_llm_answer_tbl")
    out=$(hl)
    if echo "$out" | grep -q "^HEADEND LLM NOT DONE: $hd/answers.csv line 4 is not key,site or unknown" \
       && [ "$(P -At -c "SELECT count(*) FROM headend_llm_answer_tbl")" = "$before" ]; then
        echo "  ok   step d, a malformed answers line: stops, names the line, changes nothing"
    else
        echo "  FAIL step d, a malformed answers line"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    zs_s=$(P -At -c "SELECT node_id FROM headend_node_member_tbl WHERE member_id = 'llm:1@39.8010,-89.6510'")
    zs_l=$(P -At -c "SELECT node_id FROM headend_node_member_tbl WHERE member_id = 'llm:2@38.6310,-90.1930'")
    zs_p=$(P -At -c "SELECT node_id FROM headend_node_tbl WHERE provider_id = 2 AND merge_group = 'broadband' AND node_id <> $zs_l ORDER BY 6371 * sqrt(pow(radians(lat - 34.05), 2) + pow(radians(lon + 118.24) * cos(radians(34.05)), 2)) LIMIT 1")
    zs_d=$(P -At -c "SELECT node_id FROM headend_node_tbl WHERE provider_id = 1 AND merge_group = 'dsl' ORDER BY 6371 * sqrt(pow(radians(lat - 34.05), 2) + pow(radians(lon + 118.24) * cos(radians(34.05)), 2)) LIMIT 1")
    P -q -c "INSERT INTO census_tract_tbl (tract_geoid, county_geoid, state_usps, lat, lon) VALUES ('17167000100', '17167', 'IL', 39.80, -89.65), ('29095000100', '29095', 'MO', 39.10, -94.58), ('29510000100', '29510', 'MO', 38.63, -90.19), ('06037000100', '06037', 'CA', 34.05, -118.24) ON CONFLICT DO NOTHING" \
         -c "CREATE TABLE step5_node_site_tbl (provider_id integer NOT NULL, technology smallint NOT NULL, tract_geoid text NOT NULL, merge_group text, node_id integer)" \
         -c "COMMENT ON TABLE step5_node_site_tbl IS 'fixture. Built by step5_node_assign.py.'" \
         -c "INSERT INTO step5_node_site_tbl VALUES (1, 40, '17167000100', 'broadband', $zs_s), (1, 50, '17167000100', 'broadband', $zs_s), (1, 40, '29095000100', 'broadband', NULL), (1, 10, '06037000100', 'dsl', NULL), (2, 40, '29510000100', 'broadband', $zs_l), (2, 40, '06037000100', 'broadband', NULL), (1, 70, '29510000100', NULL, NULL), (3, 50, '06037000100', 'broadband', NULL)" \
         -c "CREATE TABLE tract_zcta_tbl (tract_geoid text, zcta text, arealand_part numeric, land_share double precision)" \
         -c "COMMENT ON TABLE tract_zcta_tbl IS 'fixture. Built by step7_tract_zcta.sql.'" \
         -c "INSERT INTO tract_zcta_tbl VALUES ('17167000100', '62701', 900, 0.9), ('17167000100', '62703', 100, 0.1), ('17167000100', '62702', 0, 0), ('29095000100', '64101', 10, 1), ('29510000100', '63101', 10, 1), ('06037000100', '90012', 10, 1)" \
         -c "CREATE TABLE node_zcta_tbl (node_id integer, provider_id integer, merge_group text, zcta text, technologies smallint[], tracts integer)" \
         -c "COMMENT ON TABLE node_zcta_tbl IS 'fixture. Built by step7_node_zcta.sql.'" \
         -c "INSERT INTO node_zcta_tbl VALUES ($zs_s, 1, 'broadband', '62701', '{40,50}', 1), ($zs_s, 1, 'broadband', '62703', '{40,50}', 1), ($zs_l, 2, 'broadband', '63101', '{40}', 1)" \
         -c "CREATE TABLE node_infra_decision_tbl (node_id integer, provider_id integer, merge_group text, kind text, decision text)" \
         -c "COMMENT ON TABLE node_infra_decision_tbl IS 'fixture. Built by node_infra_decision.sql.'" \
         -c "INSERT INTO node_infra_decision_tbl VALUES ($zs_l, 2, 'broadband', 'infrastructure', 'excluded')" >/dev/null 2>&1
    zsq="SELECT string_agg(provider_id || ':' || zcta || ':' || merge_groups || ':' || served || ':' || coalesce(array_to_string(serving_nodes, ' '), '-') || ':' || coalesce(nearest_node_id::text, '-') || ':' || coalesce(nearest_km::text, '-'), ',' ORDER BY provider_id, zcta) FROM zip_service_tbl"
    for pass in first again; do
        P -P pager=off -f geo/carrier_nodes/zip_service_report.sql >"$log" 2>&1
        got=$(P -At -c "$zsq")
        want="1:62701:broadband:true:$zs_s:-:-,1:62703:broadband:true:$zs_s:-:-,1:64101:broadband:false:-:$zs_s:$(P -At -c "SELECT round((6371 * sqrt(pow(radians(lat - 39.10), 2) + pow(radians(lon + 94.58) * cos(radians(39.10)), 2)))::numeric, 1) FROM headend_node_tbl WHERE node_id = $zs_s"),1:90012:dsl:false:-:$zs_d:$(P -At -c "SELECT round((6371 * sqrt(pow(radians(lat - 34.05), 2) + pow(radians(lon + 118.24) * cos(radians(34.05)), 2)))::numeric, 1) FROM headend_node_tbl WHERE node_id = $zs_d"),2:63101:broadband:true:$zs_l:-:-,2:90012:broadband:false:-:$zs_p:$(P -At -c "SELECT round((6371 * sqrt(pow(radians(lat - 34.05), 2) + pow(radians(lon + 118.24) * cos(radians(34.05)), 2)))::numeric, 1) FROM headend_node_tbl WHERE node_id = $zs_p"),3:90012:broadband:false:-:-:-"
        n_hist=$([ "$pass" = first ] && echo 1 || echo 2)
        if ! grep -qE '^psql:.*(ERROR|FATAL)' "$log" && grep -q "ZIP SERVICE REPORT DONE" "$log" && [ "$got" = "$want" ] \
           && grep -qE '^ +3 [|] +7 [|] +3 [|] +4 [|] +42.9 [|] +5 [|] +3 [|] +2$' "$log" \
           && grep -qE '^ c. 250 to 500 km +[|] +1 [|] +1$' "$log" && grep -qE '^ d. over 500 km +[|] +2 [|] +2$' "$log" \
           && grep -qE '^ e. the carrier has no node in that merge group +[|] +1 [|] +1$' "$log" \
           && [ "$(P -At -c "SELECT count(*) || ':' || min(served) || ':' || min(unserved) || ':' || min(llm_headend_sites) FROM zip_service_history_tbl")" = "$n_hist:3:4:6" ]; then
            echo "  ok   ZIP service report, $pass run: served and unserved carrier ZCTAs, two technologies of one tract once, land-less and non-wireline pairs left out, the nearest node of the right group with no limit, an excluded node not searched, a carrier with no node; one history row per run"
        else
            echo "  FAIL ZIP service report, $pass run: got $got"
            echo "        want $want"
            grep -E '^psql:.*(ERROR|FATAL)' "$log" | head -3 | sed 's/^/        /'
            tail -40 "$log" | sed 's/^/        /'
            status=1
        fi
    done
    P -q -c "COMMENT ON TABLE zip_service_history_tbl IS 'someone else'" >/dev/null 2>&1
    P -f geo/carrier_nodes/zip_service_report.sql >"$log" 2>&1
    if grep -q "these tables exist and were not built by zip_service_report.sql: zip_service_history_tbl. NOTHING WAS DROPPED." "$log" \
       && [ "$(P -At -c "SELECT count(*) FROM zip_service_history_tbl")" = 2 ]; then
        echo "  ok   ZIP service report, a history table it did not build: stops, drops nothing"
    else
        echo "  FAIL ZIP service report, a history table it did not build"
        tail -3 "$log" | sed 's/^/        /'
        status=1
    fi
    P -q -c "ALTER TABLE ip2city_dbiplite_probe_tbl ADD COLUMN IF NOT EXISTS zip text, ADD COLUMN IF NOT EXISTS query text" \
         -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, mobile_transit, zip, ran_at, query) VALUES ('10.30.0.0/24', 'f', '62701', now() - interval '10 days', '10.99.0.1'), ('10.30.1.0/24', 'f', '62703', now() - interval '400 days', '10.30.1.7'), ('10.30.2.0/24', 'f', NULL, NULL, NULL), ('10.30.3.0/24', 'f', '62701-1234', now() - interval '100 days', 'not-an-ip')" \
         -c "INSERT INTO ip2city_dbiplite_probe_tbl (network, mobile_transit, zip, ran_at) VALUES ('10.30.4.0/24', 'f', '62702', now() - interval '5 days'), ('10.30.4.0/24', 'm', '11111', now())" \
         -c "CREATE TABLE ip_zip_tbl (network cidr, provider_id integer, merge_group text, node_id integer, zip text, zip_kind text)" \
         -c "COMMENT ON TABLE ip_zip_tbl IS 'fixture. Built by step8_ip_zip.py.'" \
         -c "INSERT INTO ip_zip_tbl VALUES ('10.30.0.0/24', 1, 'broadband', 1, '62701', 'ZCTA'), ('10.30.1.0/24', 1, 'broadband', 1, '62701', 'ZCTA'), ('10.30.1.0/24', 1, 'dsl', 2, '62703', 'ZCTA'), ('10.30.2.0/24', 1, 'broadband', 1, '62701', 'ZCTA'), ('10.30.4.0/24', 1, 'broadband', 1, '62701', 'ZCTA')" \
         -c "INSERT INTO ip_zip_tbl SELECT '10.30.3.0/24', 1, 'broadband', 1, (62700 + g)::text, 'ZCTA' FROM generate_series(1, 12) g" >/dev/null 2>&1
    python3 geo/carrier_nodes/ipapi_mock.py 18783 &
    zpmock=$!
    sleep 1
    zp() { env PATH="$PGBIN:$PATH" PGHOST="$PGSOCK" PGUSER="$PGUSER_V" PGDATABASE="$PGDB" IPAPI_URL=http://127.0.0.1:18783 python3 geo/carrier_nodes/zip_probe_validate.py "$@" 2>&1; }
    zpq="SELECT string_agg(network || ':' || size_band || ':' || age_band || ':' || zips || ':' || coalesce(stored_zip, '-') || ':' || fresh_status || ':' || coalesce(fresh_zip, '-') || ':' || coalesce(fresh_in_set::text, '-') || ':' || coalesce(stored_in_set::text, '-') || ':' || coalesce(fresh_is_stored::text, '-'), ',' ORDER BY network) FROM zip_probe_validate_tbl"
    zpwant="10.30.0.0/24:a. 1:a. under 30 days:1:62701:ZIP:62701:true:true:true,10.30.1.0/24:b. 2 to 3:d. over 365 days:2:62703:ZIP:62703:true:true:true,10.30.2.0/24:a. 1:e. unknown:1:-:no ZIP:-:-:-:-,10.30.3.0/24:d. 11 to 30:b. 30 to 180 days:12:62701:no answer:-:-:true:-,10.30.4.0/24:a. 1:a. under 30 days:1:62702:ZIP:62701:true:false:false"
    for pass in first again; do
        out=$(zp)
        if echo "$out" | grep -q "^ZIP PROBE DONE: 5 ranges sampled, 3 with a fresh ZIP, 3 of those in their range's ZIP set$" \
           && [ "$(P -At -c "SELECT string_agg(network || '=' || host(address) || '=' || address_source, ',' ORDER BY network) FROM zip_probe_validate_tbl")" = "10.30.0.0/24=10.30.0.128=the middle of the range,10.30.1.0/24=10.30.1.7=the stored probe address,10.30.2.0/24=10.30.2.128=the middle of the range,10.30.3.0/24=10.30.3.128=the middle of the range,10.30.4.0/24=10.30.4.128=the middle of the range" ] \
           && [ "$(P -At -c "$zpq")" = "$zpwant" ] \
           && echo "$out" | grep -qE '^a. 1 +[|] +3 [|] +2 [|] +1 [|] +2 [|] +100.0 [|] +50.0 [|] +50.0$' \
           && echo "$out" | grep -qE '^all +[|] +5 [|] +3 [|] +2 [|] +3 [|] +100.0 [|] +75.0 [|] +66.7$' \
           && echo "$out" | grep -qE '^the stored probe address +[|] +1 [|] +1 [|] +0 [|] +1 [|] +100.0 [|] +100.0 [|] +100.0$'; then
            echo "  ok   ZIP probe, $pass run: by ZIP set size, probe age and address asked, the stored address asked when inside the range, an outside or malformed one ignored, the 9-digit ZIP folded, a mobile row of the same range ignored, no ZIP and no answer apart"
        else
            echo "  FAIL ZIP probe, $pass run: got $(P -At -c "$zpq")"
            echo "$out" | tail -20 | sed 's/^/        /'
            status=1
        fi
    done
    out=$(zp --per-cell 1)
    if echo "$out" | grep -q "^ZIP PROBE DONE: 4 ranges sampled" && [ "$(P -At -c "SELECT count(*) FROM zip_probe_validate_tbl WHERE network <<= '10.30.0.0/23' OR network = '10.30.4.0/24'")" = 2 ]; then
        echo "  ok   ZIP probe --per-cell 1: one range of the cell that holds two"
    else
        echo "  FAIL ZIP probe --per-cell 1"
        echo "$out" | tail -4 | sed 's/^/        /'
        status=1
    fi
    kill "$zpmock" 2>/dev/null
    P -q -c "COMMENT ON TABLE headend_llm_site_tbl IS 'someone else'" >/dev/null 2>&1
    out=$(hl)
    mout=$(merge16)
    if echo "$out" | grep -q "^HEADEND LLM NOT DONE: these tables exist and were not built by this program: headend_llm_site_tbl. NOTHING WAS DROPPED" \
       && [ "$(P -At -c "SELECT count(*) FROM headend_llm_site_tbl")" = 7 ] \
       && echo "$mout" | grep -q "headend_llm_site_tbl exists and was not built by headend_llm_find.py"; then
        echo "  ok   step d and the merge, a headend_llm_site_tbl step d did not build: both stop, nothing dropped"
    else
        echo "  FAIL step d and the merge, a table step d did not build"
        echo "$out" | tail -3 | sed 's/^/        /'
        echo "$mout" | tail -3 | sed 's/^/        /'
        status=1
    fi
    kill "$hlmock" "$hgmock" 2>/dev/null
    rm -rf "$hd"
else
    status=1
fi

rm -f "$log"

echo
echo "rerun_from_operator.sh"
rdir=$(mktemp -d)
printf '#!/bin/sh\necho "ran $*" >> "%s/calls"\ncase "$*" in *"${SLOW_AT:-none}"*) sleep 3 ;; esac\ncase "$*" in *"$FAIL_AT"*) echo "fake NOT DONE ${PEND_LINE-}"; exit 1 ;; esac\ncase "$*" in *"${NOTE_AT:-none}"*) echo "${NOTE_LINE-}" ;; esac\necho "fake DONE"\n' "$rdir" > "$rdir/py"
printf '#!/bin/sh\necho "psql $*" >> "%s/calls"\ncase "$*" in *"$FAIL_AT"*) exit 3 ;; esac\n' "$rdir" > "$rdir/psql"
chmod +x "$rdir/py" "$rdir/psql"
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=osm_exchange_addr_llm.py sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
rc=$?
if [ "$rc" = 1 ] && echo "$out" | grep -q "^RERUN STOPPED at step 4, building addresses the LLM fills, after [0-9]*s, exit 1.$" \
   && [ "$(grep -c "carrier_nodes/" "$rdir/calls")" = 4 ] && ! grep -q carrier_node_merge "$rdir/calls" \
   && grep -q "fake NOT DONE" "$rdir/logs/rerun_4.log" && ! echo "$out" | grep -q "RERUN DONE"; then
    echo "  ok   rerun, a step that fails: stops there with its exit code, later steps not run"
else
    echo "  FAIL rerun, a step that fails"
    echo "$out" | tail -8 | sed 's/^/        /'
    status=1
fi
rm -f "$rdir/calls"
printf '1. OSM id w1. Latitude 42.3650000\n' > "$rdir/x_pending_prompt.txt"
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=osm_exchange_operator.py PEND_LINE="or send the 1 buildings in $rdir/x_pending_prompt.txt to Kiro" sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
if echo "$out" | grep -q "^RERUN STOPPED at step 2, exchange building carriers" \
   && echo "$out" | grep -q "^THE BUILDINGS NO MODEL ANSWERED, from $rdir/x_pending_prompt.txt.$" \
   && echo "$out" | grep -q "^1. OSM id w1. Latitude 42.3650000$"; then
    echo "  ok   rerun, the operator leaving buildings unanswered: stops and prints the pending prompt to paste"
else
    echo "  FAIL rerun, the operator leaving buildings unanswered"
    echo "$out" | tail -8 | sed 's/^/        /'
    status=1
fi
rm -f "$rdir/calls"
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=step7_node_zcta.sql sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
rc=$?
if [ "$rc" = 1 ] && echo "$out" | grep -q "^RERUN STOPPED at step 10, step 7, ZCTAs to nodes, after [0-9]*s, exit 3.$" \
   && ! grep -q step6_ip_node "$rdir/calls"; then
    echo "  ok   rerun, a SQL step that fails: stops there, step 6 not run"
else
    echo "  FAIL rerun, a SQL step that fails"
    echo "$out" | tail -8 | sed 's/^/        /'
    status=1
fi
rm -f "$rdir/calls"
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=nothing-fails sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
rc=$?
order=$(grep 'carrier_nodes/' "$rdir/calls" | sed -e 's/.*carrier_nodes.//' -e 's/ .*//' | tr '\n' ',')
if [ "$rc" = 0 ] && echo "$out" | grep -q "^RERUN DONE: steps 1 to 16 completed.$" \
   && [ "$order" = "asn_measured_rulings.sql,osm_exchange_operator.py,osm_exchange_addr_fill.py,osm_exchange_addr_llm.py,fcc_earth_station_attr.py,headend_llm_find.py,carrier_node_merge.py,step4_node.sql,step5_node_assign.py,step7_node_zcta.sql,step6_ip_node.sql,node_infra_decision.sql,step4_node.sql,step5_node_assign.py,step7_node_zcta.sql,step8_ip_zip.py,itdk_lasthop_member.sql,itdk_topology_measure.sql,itdk_lasthop_measure.sql,node_role_measure.sql,zip_service_report.sql,zip_probe_validate.py,pipeline_result_checks.sql," ] \
   && grep -q "exclude_infrastructure=1 -f .*step4_node.sql" "$rdir/calls" && grep -q "step5_node_assign.py --exclude-infrastructure" "$rdir/calls" \
   && grep -q "osm_exchange_operator.py --chunk 50" "$rdir/calls" && grep -q "carrier_node_merge.py --devices edge" "$rdir/calls" \
   && grep -q "headend_llm_find.py --max-requests 20 --max-minutes 30" "$rdir/calls" \
   && [ "$(grep -c "w29869997" "$rdir/calls")" = 1 ] && grep -q "ranges_po_box_zip" "$rdir/calls"; then
    echo "  ok   rerun, every step succeeding: all 16 in order, step d before the merge, the second pass of steps 4, 5 and 7 without the excluded nodes, step 8, the ZIP report and the probe, the result checks last, with --chunk 50 and --devices edge, then the Bent Street query"
else
    echo "  FAIL rerun, every step succeeding"
    echo "order: $order" | sed 's/^/        /'
    echo "$out" | tail -8 | sed 's/^/        /'
    status=1
fi
rm -f "$rdir/calls"
rt0=$(date +%s)
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" H3PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=nothing-fails SLOW_AT=carrier_node_merge.py HEARTBEAT=1 sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
if echo "$out" | grep -qE "^    [.][.][.] step 7 still running, [0-9]+s, log [0-9]+ lines$" \
   && ! echo "$out" | grep -q "step 8 still running" && echo "$out" | grep -q "^RERUN DONE" \
   && ! grep -q "still running" "$rdir/logs/rerun_7.log" && [ "$(($(date +%s) - rt0))" -lt 20 ]; then
    echo "  ok   rerun, a slow step: says it is still running every heartbeat, not in its log, stops when it ends, and the whole run is not held up"
else
    echo "  FAIL rerun, a slow step"
    echo "$out" | grep -E "still running|STEP 7|STEP 8" | head -6 | sed 's/^/        /'
    status=1
fi
rm -f "$rdir/calls"
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=nothing-fails NOTE_AT=headend_llm_find.py NOTE_LINE="HEADEND LLM DONE, 3 CONGREGATIONS NOT YET ANSWERED: 2 sites" sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
rc=$?
if [ "$rc" = 0 ] && echo "$out" | grep -q "^STEP 6, step d, left carrier and city congregations unanswered:$" \
   && [ "$(echo "$out" | grep -c "^HEADEND LLM DONE, 3 CONGREGATIONS NOT YET ANSWERED: 2 sites$")" = 2 ] \
   && [ "$(echo "$out" | tail -1)" = "RERUN DONE: steps 1 to 16 completed." ]; then
    echo "  ok   rerun, step d leaving congregations unanswered: the rerun goes on and repeats the number before RERUN DONE"
else
    echo "  FAIL rerun, step d leaving congregations unanswered"
    echo "$out" | tail -6 | sed 's/^/        /'
    status=1
fi
rm -f "$rdir/calls"
out=$(env PATH="$rdir:$PATH" PY="$rdir/py" LOGDIR="$rdir/logs" FAIL_AT=itdk_lasthop_measure.sql sh geo/carrier_nodes/rerun_from_operator.sh 2>&1)
rc=$?
if [ "$rc" = 0 ] && echo "$out" | grep -q "^    MEASURE FAILED: itdk_lasthop_measure.sql, see $rdir/logs/rerun_measure_itdk_lasthop_measure.sql.log$" \
   && echo "$out" | grep -q "^MEASURES THAT FAILED: itdk_lasthop_measure.sql$" \
   && grep -q "node_role_measure.sql" "$rdir/calls" && echo "$out" | grep -q "^RERUN DONE"; then
    echo "  ok   rerun, a measure that fails: named at the end, the next measure still runs"
else
    echo "  FAIL rerun, a measure that fails"
    echo "$out" | tail -8 | sed 's/^/        /'
    status=1
fi
rm -rf "$rdir"

echo
echo "FIXTURE TYPES against the types their producers give"
mism=$(awk -F'|' 'NF == 4 { k = $1 "." $2; if ($4 == "producer") p[k] = p[k] "," $3 ","; else f[k] = f[k] "," $3 "," }
    END { for (k in f) if (k in p) { n = split(f[k], t, ","); for (i = 1; i <= n; i++)
        if (t[i] != "" && index(p[k], "," t[i] ",") == 0) print k ": fixture " t[i] ", producer " p[k] } }' "$typelog" | sort -u)
checked=$(awk -F'|' 'NF == 4 { k = $1 "." $2; if ($4 == "producer") p[k] = 1; else f[k] = 1 } END { n = 0; for (k in f) if (k in p) n++; print n }' "$typelog")
if [ -z "$mism" ] && [ "$checked" -gt 0 ]; then
    echo "  ok   fixture types: $checked fixture columns checked against their producers, none differs"
else
    echo "  FAIL fixture types, $checked columns checked:"
    echo "$mism" | sed 's/^/        /'
    status=1
fi
rm -f "$typelog"

lap
echo
if [ "$status" -eq 0 ]; then
    echo "pipeline checks: ALL SUITES PASSED"
else
    echo "pipeline checks: FAILURES ABOVE. Do not push."
fi
exit "$status"

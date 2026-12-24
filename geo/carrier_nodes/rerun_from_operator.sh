#!/bin/sh
# rerun_from_operator.sh - rerun the carrier-node chain from the exchange
# building operator step to the end, as one command.
#
# WHY THIS EXISTS
#
# The chain after osm_exchange_operator.py is eight commands. Pasted as one
# block joined with && lines, Boris's last run executed only the first two.
# Why is not verified. One command removes the question.
#
# THE STEPS, in order. Each must succeed before the next starts.
#
#   1. asn_measured_rulings.sql, the per-ASN rulings settled by measurement,
#      AS396982 Google Cloud out of scope. Safe to repeat.
#   2. osm_exchange_operator.py --chunk 50
#      OSM tags, BDC, Nominatim, then the LLM chain for what is left.
#      It ends NOT DONE, and so does this, when buildings need the LLM and
#      no model is configured.
#   3. osm_exchange_addr_fill.py
#   4. osm_exchange_addr_llm.py
#   5. fcc_earth_station_attr.py, the FCC C-band earth station sites of
#      the carriers, which carrier_node_inputs.sql adds to the buildings
#   6. headend_llm_find.py, step d of the ITDK-BDC description: the
#      headends an LLM names in the cities where a carrier's ranges had no
#      node in the last run, or its named lasthop routers are and it has no
#      building; accepted ones become buildings of the merge. At most 20
#      requests a run, --max-requests 20, the largest congregations first,
#      and no new request after 30 minutes, --max-minutes 30 (boris's rerun
#      of 2026-12-21 spent its whole 2 hours here under Gemini overload);
#      each rerun asks the next. It ends DONE
#      when models fail, with the number not answered, so the rerun goes
#      on; that number is repeated at the end
#   7. carrier_node_merge.py --devices edge, boris ruling a
#   8. step4_node.sql
#   9. step5_node_assign.py
#   10. step7_node_zcta.sql
#   11. step6_ip_node.sql
#   12. node_infra_decision.sql: the infrastructure nodes of step 6 and the
#       city centroid nodes of the merge are excluded from steps 4 and 5,
#       except those that alone serve a carrier ZCTA (boris 2026-12-04,
#       2026-12-05)
#   13. step4_node.sql -v exclude_infrastructure=1
#   14. step5_node_assign.py --exclude-infrastructure
#   15. step7_node_zcta.sql, on the second pass. Step 6 is not run again:
#       its placement of ranges does not depend on steps 4, 5 and 7.
#   16. step8_ip_zip.py, the deliverable ip_zip_tbl: each placed range and
#       the ZIPs it targets; a node serving no tract gives the ZCTA it sits
#       in, asked of the Census geocoder and kept in
#       /home/boris/geo/node_point_zcta.csv
#   then the Bent Street nodes and their roles. Step 6 itself reports the
#   P.O. box and fallback ZIPs, which it does not place (ruling 2).
#   Then itdk_lasthop_member.sql, which writes only itdk_lasthop_member_tbl,
#   a mark that changes no node or ZIP, and three read-only measures,
#   itdk_topology_measure.sql, itdk_lasthop_measure.sql and
#   node_role_measure.sql; then zip_service_report.sql, the served and
#   unserved ZIPs per carrier, which writes zip_service_tbl and appends a
#   row to zip_service_history_tbl, and zip_probe_validate.py, a fresh
#   ip-api sample of up to 3,000 placed ranges against their ZIP sets, which
#   writes zip_probe_validate_tbl (boris 2026-12-08: both run inside the
#   rerun every time); one that fails is named at the end and does not
#   stop the others. Last, pipeline_result_checks.sql prints PASS or FAIL
#   for each check of the result; any FAIL is named at the end.
#
# LLM KEYS are read from the shell or from
# /home/boris/.config/trugeo/llm.env (see llm_chain.py). Only the names of
# the key variables are printed, never their values.
#
# WHAT IT CAN LOSE
#
# asn_measured_rulings.sql deletes the brand rows of the ASNs it rules on,
# after copying them to asn_measured_ruling_removed_tbl, which it never
# drops. Apart from that, nothing hand-entered. Every table these steps
# write is derived and is
# rebuilt by them: the operator tables, osm_building_attr_tbl, the address
# tables, the step d tables headend_llm_cong_tbl, headend_llm_answer_tbl and
# headend_llm_site_tbl, the headend_node tables, step4_node_tbl, the step 5 assignment,
# node_zcta_tbl, ip_node_range_tbl, ip_node_tbl and node_role_tbl. Each
# script keeps its own check that it drops only tables it built. The
# Nominatim and LLM answers are kept in CSV files under /home/boris/geo, so a
# rerun asks only what has not been answered.
#
# USAGE
#
#   sh /home/boris/geo/src/claude/geo/carrier_nodes/rerun_from_operator.sh
#
# Logs go to /home/boris/geo/logs/rerun_N.log, one per step.
#
# Contains no mid-line hash and no backslash escapes in emitted text.

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
LOGDIR=${LOGDIR:-/home/boris/geo/logs}
PY=${PY:-python3}
H3PY=${H3PY:-/home/boris/geo/venv/bin/python3}
if [ ! -x "$H3PY" ]; then
    H3PY=$PY
fi
mkdir -p "$LOGDIR" || exit 1

step=0
# A HEARTBEAT. boris 2026-12-04: the merge ran over 15 minutes with no
# output. Every HEARTBEAT seconds, 60 by default, a step still running says
# so with the time taken and the size of its log. Printed to the terminal,
# not into the log.
HEARTBEAT=${HEARTBEAT:-60}
# It sleeps one second at a time. The first version slept HEARTBEAT seconds
# in one call; killing the loop left that sleep running, holding the output
# open, so every step ended up to a minute late when the output was piped.
beat() {
    next=$(($2 + HEARTBEAT))
    while sleep 1; do
        now=$(date +%s)
        if [ "$now" -ge "$next" ]; then
            echo "    ... step $1 still running, $((now - $2))s, log $(wc -l < "$LOGDIR/rerun_$1.log" | tr -d ' ') lines"
            next=$((now + HEARTBEAT))
        fi
    done
}

run() {
    step=$((step + 1))
    label=$1
    shift
    log="$LOGDIR/rerun_${step}.log"
    rcfile="$LOGDIR/rerun_${step}.rc"
    echo
    echo "=== STEP $step of 16: $label"
    echo "    log: $log"
    t0=$(date +%s)
    beat "$step" "$t0" &
    beatpid=$!
    { "$@" 2>&1; echo $? > "$rcfile"; } | tee "$log"
    kill "$beatpid" 2>/dev/null
    wait "$beatpid" 2>/dev/null
    rc=$(cat "$rcfile" 2>/dev/null)
    rm -f "$rcfile"
    el=$(($(date +%s) - t0))
    if [ "${rc:-1}" = 0 ]; then
        echo "    STEP $step ok in ${el}s"
        return 0
    fi
    echo
    echo "RERUN STOPPED at step $step, $label, after ${el}s, exit ${rc:-unknown}."
    echo "Later steps were not run, so their tables are still the previous ones."
    echo "The whole output of this step is in $log"
    pend=$(grep -o '/[^ ]*pending_prompt.txt' "$log" | head -1)
    if [ -n "$pend" ] && [ -f "$pend" ]; then
        echo
        echo "THE BUILDINGS NO MODEL ANSWERED, from $pend."
        echo "Paste everything from here to the end into the Kiro chat."
        echo "----------------------------------------------------------------"
        cat "$pend"
        echo "----------------------------------------------------------------"
    fi
    exit 1
}

psql_file() {
    psql -X -P pager=off -v ON_ERROR_STOP=1 -f "$1"
}

psql_file_excluding() {
    psql -X -P pager=off -v ON_ERROR_STOP=1 -v exclude_infrastructure=1 -f "$1"
}

echo "Rerun from the exchange operator to step 6. Logs under $LOGDIR"

run "per-ASN rulings settled by measurement" psql_file "$HERE/asn_measured_rulings.sql"
run "exchange building carriers: OSM, BDC, Nominatim, LLM" "$PY" -u "$HERE/osm_exchange_operator.py" --chunk 50
run "building addresses from OSM and Nominatim" "$PY" -u "$HERE/osm_exchange_addr_fill.py"
run "building addresses the LLM fills" "$PY" -u "$HERE/osm_exchange_addr_llm.py"
run "FCC C-band earth stations as headend buildings" "$H3PY" -u "$HERE/fcc_earth_station_attr.py"
run "step d, headends an LLM names near hops with no building" "$H3PY" -u "$HERE/headend_llm_find.py" --max-requests 20 --max-minutes 30
run "merge buildings and devices into nodes" "$PY" -u "$HERE/carrier_node_merge.py" --devices edge
run "step 4, tracts to nodes" psql_file "$HERE/step4_node.sql"
run "step 5, node assignment" "$PY" -u "$HERE/step5_node_assign.py"
run "step 7, ZCTAs to nodes" psql_file "$HERE/step7_node_zcta.sql"
run "step 6, ip-api ranges to nodes" psql_file "$HERE/step6_ip_node.sql"
run "which infrastructure and city centroid nodes steps 4 and 5 may still use" psql_file "$HERE/node_infra_decision.sql"
run "step 4 again, without the excluded nodes" psql_file_excluding "$HERE/step4_node.sql"
run "step 5 again, without the excluded nodes" "$PY" -u "$HERE/step5_node_assign.py" --exclude-infrastructure
run "step 7 again, ZCTAs to the nodes of the second pass" psql_file "$HERE/step7_node_zcta.sql"
run "step 8, the deliverable: ranges to ZIP codes" "$PY" -u "$HERE/step8_ip_zip.py"

echo
echo "=== BENT STREET: the nodes holding w29869997, w1138416245 or w29719593"
echo "    Expected from the BDC filers there: Verizon, Xfinity and Astound."
psql -X -P pager=off -c "
SELECT n.node_id, n.provider_id, array_to_string(n.brands, ' / ') AS brands,
       n.merge_group, n.basis, n.street_line, n.buildings, n.devices,
       r.role, r.ranges_street_zip, r.ranges_po_box_zip,
       string_agg(m.member_id, ' ' ORDER BY m.member_id) AS bent_members
FROM headend_node_member_tbl m
JOIN headend_node_tbl n ON n.node_id = m.node_id
LEFT JOIN node_role_tbl r ON r.node_id = n.node_id
WHERE m.member_kind = 'building'
  AND m.member_id IN ('w29869997', 'w1138416245', 'w29719593')
GROUP BY n.node_id, n.provider_id, n.brands, n.merge_group, n.basis, n.street_line,
         n.buildings, n.devices, r.role, r.ranges_street_zip, r.ranges_po_box_zip
ORDER BY n.provider_id, n.merge_group"

echo
echo "=== THE LASTHOP MARK, THE MEASURES, THE ZIP REPORT AND THE PROBE. One that"
echo "    fails is reported and the others still run. Only the mark, the ZIP report"
echo "    and the probe write tables, each its own."
measure() {
    mlog="$LOGDIR/rerun_measure_$1.log"
    echo
    echo "=== MEASURE: $1"
    echo "    log: $mlog"
    case "$1" in
        *.py) { "$PY" -u "$HERE/$1" 2>&1; echo $? > "$mlog.rc"; } | tee "$mlog" ;;
        *) { psql -X -P pager=off -v ON_ERROR_STOP=1 -f "$HERE/$1" 2>&1; echo $? > "$mlog.rc"; } | tee "$mlog" ;;
    esac
    if [ "$(cat "$mlog.rc" 2>/dev/null)" != 0 ]; then
        echo "    MEASURE FAILED: $1, see $mlog"
        failed_measures="$failed_measures $1"
    fi
    rm -f "$mlog.rc"
}
failed_measures=""
measure itdk_lasthop_member.sql
measure itdk_topology_measure.sql
measure itdk_lasthop_measure.sql
measure node_role_measure.sql
measure zip_service_report.sql
measure zip_probe_validate.py
measure pipeline_result_checks.sql

echo
if [ -n "$failed_measures" ]; then
    echo "MEASURES THAT FAILED:$failed_measures"
fi
if grep -q "CONGREGATIONS NOT YET ANSWERED" "$LOGDIR/rerun_6.log" 2>/dev/null; then
    echo "STEP 6, step d, left carrier and city congregations unanswered:"
    grep "CONGREGATIONS NOT YET ANSWERED" "$LOGDIR/rerun_6.log"
fi
echo "RERUN DONE: steps 1 to 16 completed."

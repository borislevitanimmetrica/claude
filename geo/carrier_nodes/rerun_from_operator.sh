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
#   0. asn_measured_rulings.sql, the per-ASN rulings settled by measurement,
#      AS396982 Google Cloud out of scope. Safe to repeat.
#   1. osm_exchange_operator.py --chunk 50
#      OSM tags, BDC, Nominatim, then the LLM chain for what is left.
#      It ends NOT DONE, and so does this, when buildings need the LLM and
#      no model is configured.
#   2. osm_exchange_addr_fill.py
#   3. osm_exchange_addr_llm.py
#   4. carrier_node_merge.py --devices all
#   5. step4_node.sql
#   6. step5_node_assign.py
#   7. step7_node_zcta.sql
#   8. step6_ip_node.sql
#   then the Bent Street nodes and their roles, and the ZIPs with no ZCTA
#   holding the most ranges, which step 6 does not place (ruling 2).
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
# tables, the headend_node tables, step4_node_tbl, the step 5 assignment,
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
mkdir -p "$LOGDIR" || exit 1

step=0
run() {
    step=$((step + 1))
    label=$1
    shift
    log="$LOGDIR/rerun_${step}.log"
    rcfile="$LOGDIR/rerun_${step}.rc"
    echo
    echo "=== STEP $step of 9: $label"
    echo "    log: $log"
    t0=$(date +%s)
    { "$@" 2>&1; echo $? > "$rcfile"; } | tee "$log"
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
    exit 1
}

psql_file() {
    psql -X -P pager=off -v ON_ERROR_STOP=1 -f "$1"
}

echo "Rerun from the exchange operator to step 6. Logs under $LOGDIR"

run "per-ASN rulings settled by measurement" psql_file "$HERE/asn_measured_rulings.sql"
run "exchange building carriers: OSM, BDC, Nominatim, LLM" "$PY" -u "$HERE/osm_exchange_operator.py" --chunk 50
run "building addresses from OSM and Nominatim" "$PY" -u "$HERE/osm_exchange_addr_fill.py"
run "building addresses the LLM fills" "$PY" -u "$HERE/osm_exchange_addr_llm.py"
run "merge buildings and devices into nodes" "$PY" -u "$HERE/carrier_node_merge.py" --devices all
run "step 4, tracts to nodes" psql_file "$HERE/step4_node.sql"
run "step 5, node assignment" "$PY" -u "$HERE/step5_node_assign.py"
run "step 7, ZCTAs to nodes" psql_file "$HERE/step7_node_zcta.sql"
run "step 6, ip-api ranges to nodes" psql_file "$HERE/step6_ip_node.sql"

echo
echo "=== BENT STREET: the nodes holding w29869997, w1138416245 or w29719593"
echo "    Expected from the BDC filers there: Verizon, Xfinity and Astound."
psql -X -P pager=off -c "
SELECT n.node_id, n.provider_id, array_to_string(n.brands, ' / ') AS brands,
       n.merge_group, n.basis, n.street_line, n.buildings, n.devices,
       r.role, r.ranges_zcta, r.ranges_no_zcta,
       string_agg(m.member_id, ' ' ORDER BY m.member_id) AS bent_members
FROM headend_node_member_tbl m
JOIN headend_node_tbl n ON n.node_id = m.node_id
LEFT JOIN node_role_tbl r ON r.node_id = n.node_id
WHERE m.member_kind = 'building'
  AND m.member_id IN ('w29869997', 'w1138416245', 'w29719593')
GROUP BY n.node_id, n.provider_id, n.brands, n.merge_group, n.basis, n.street_line,
         n.buildings, n.devices, r.role, r.ranges_zcta, r.ranges_no_zcta
ORDER BY n.provider_id, n.merge_group"

echo
echo "=== ZIPS WITH NO ZCTA, by ranges. Step 6 does not place these (ruling 2)."
echo "    One point for many ranges suggests an ip-api default location."
psql -X -P pager=off -c "
SELECT zip, count(*) AS ranges,
       count(DISTINCT (round(lat::numeric, 3), round(lon::numeric, 3))) AS distinct_points,
       round(avg(lat)::numeric, 4) AS lat, round(avg(lon)::numeric, 4) AS lon
FROM ip_node_range_tbl
WHERE zip_class = 'no ZCTA'
GROUP BY zip
ORDER BY count(*) DESC, zip
LIMIT 30" -c "
SELECT zip_class, count(*) AS ranges FROM ip_node_range_tbl GROUP BY zip_class ORDER BY zip_class"

echo
echo "RERUN DONE: steps 1 to 9 completed."

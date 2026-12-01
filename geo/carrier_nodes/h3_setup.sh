#!/bin/sh
# h3_setup.sh - install the h3 Python library for the H3 work, safely.
#
# WHY A VIRTUAL ENVIRONMENT. On this machine a plain pip install fails with
# externally-managed-environment (PEP 668), as recorded in
# geo/foursquare_fetch/fsq_fetch.py and in geo/sessions/notes/part_10.md.
# Installing into a dedicated virtual environment avoids that without the
# break-system-packages override, changes nothing system wide, and is undone
# by deleting one directory.
#
# WHERE. /home/boris/geo/venv by default. Every H3 script will be run with
# /home/boris/geo/venv/bin/python3 named explicitly, so nothing depends on
# which python3 happens to be first on the PATH.
#
# EVERY OUTCOME ENDS IN ONE CLEAR LINE, beginning H3 READY or H3 NOT READY,
# followed by the remedy when there is one. No outcome ends in a traceback.
# The outcomes handled, each tested in the sandbox before issue:
#   already installed            reports READY and changes nothing
#   fresh install                creates the environment, installs, verifies
#   venv module lacks ensurepip  the Debian and Ubuntu case where the
#                                python3-venv package is absent; removes the
#                                pipless directory ONLY if this run created
#                                it, and prints the apt line to fix it
#   broken earlier environment   a directory holding pyvenv.cfg but no pip is
#                                recognised as a venv and rebuilt in place
#   target is not a venv         refuses, and touches nothing in it
#   pip cannot install           network or build failure; prints the last
#                                lines pip wrote and leaves the environment
#                                for a rerun
#
# VERIFIED, NOT ASSUMED. After installing, the script converts latitude 39,
# longitude -104 to a resolution 8 cell and compares the result with
# 88268c34c1fffff, the value h3 4.5.1 returned in the sandbox. H3 cell
# indexing is fixed by the H3 specification, so any 4.x release must agree.
# A mismatch is reported as NOT READY.
#
# Version pinned to the 4.x series, because version 3 used different
# function names and the H3 code will be written against version 4.
#
# Overridable for testing: H3_VENV for the target directory, H3_PYTHON for
# the interpreter used to create it.
#
# Contains no mid-line hash and no backslash escapes, so it survives being
# pasted.

set -u

VENV=${H3_VENV:-/home/boris/geo/venv}
PY=${H3_PYTHON:-python3}
EXPECT=88268c34c1fffff

not_ready() {
    echo "H3 NOT READY: $1"
    if [ -n "${2-}" ]; then
        echo "  remedy: $2"
    fi
    exit 1
}

if ! command -v "$PY" >/dev/null 2>&1; then
    not_ready "no $PY on the PATH" "install Python 3, then rerun this script"
fi

verify() {
    got=$("$VENV/bin/python3" -c "import h3; print(h3.__version__, h3.latlng_to_cell(39.0, -104.0, 8))" 2>/dev/null)
    if [ -z "$got" ]; then
        return 1
    fi
    ver=$(echo "$got" | awk '{print $1}')
    cell=$(echo "$got" | awk '{print $2}')
    if [ "$cell" != "$EXPECT" ]; then
        not_ready "h3 $ver imported but returned $cell for 39, -104 at resolution 8, expected $EXPECT" "do not use this installation; report the two values"
    fi
    echo "H3 READY: $VENV/bin/python3 has h3 $ver, and 39, -104 converts to $cell as expected"
    exit 0
}

created_now=no

if [ -e "$VENV" ]; then
    if [ ! -f "$VENV/pyvenv.cfg" ]; then
        not_ready "$VENV exists but is not a Python virtual environment, so it was left untouched" "set H3_VENV to a different directory, or move $VENV aside yourself"
    fi
    if [ -x "$VENV/bin/python3" ] && "$VENV/bin/python3" -c "import h3" >/dev/null 2>&1; then
        echo "h3 is already installed in $VENV, verifying it"
        verify
        not_ready "h3 is installed in $VENV but could not be run" "rerun this script; if it repeats, report the output"
    fi
    if [ ! -x "$VENV/bin/pip" ]; then
        echo "$VENV is a virtual environment with no pip, from an earlier failed attempt; rebuilding it in place"
        if ! "$PY" -m venv --clear "$VENV" >/dev/null 2>&1 || [ ! -x "$VENV/bin/pip" ]; then
            not_ready "the virtual environment could not be rebuilt with pip, which on Debian, Ubuntu and Mint means the python3-venv package is missing" "run these two lines, then rerun this script: sudo -v   then   sudo apt install python3-venv"
        fi
    fi
else
    echo "creating the virtual environment $VENV"
    if ! "$PY" -m venv "$VENV" >/dev/null 2>&1; then
        if [ -d "$VENV" ]; then
            rm -rf "$VENV"
        fi
        not_ready "$PY could not create a virtual environment, which on Debian, Ubuntu and Mint means the python3-venv package is missing" "run these two lines, then rerun this script: sudo -v   then   sudo apt install python3-venv"
    fi
    created_now=yes
    if [ ! -x "$VENV/bin/pip" ]; then
        if [ "$created_now" = yes ]; then
            rm -rf "$VENV"
        fi
        not_ready "the virtual environment was created without pip, which on Debian, Ubuntu and Mint means the python3-venv package is missing; the partial directory this run created has been removed" "run these two lines, then rerun this script: sudo -v   then   sudo apt install python3-venv"
    fi
fi

log="$VENV/h3_install.log"
echo "installing h3 4.x into $VENV, output in $log"
if ! "$VENV/bin/python3" -m pip install --disable-pip-version-check "h3>=4.0,<5" >"$log" 2>&1; then
    echo "  last lines pip wrote:"
    tail -8 "$log" | sed 's/^/    /'
    not_ready "pip could not install h3, see the lines above and $log" "a network or connection error, or No matching distribution found, both mean pypi.org was not reached; check the connection and rerun. The environment is kept so a rerun resumes"
fi

verify
not_ready "h3 installed but would not import in $VENV" "report the contents of $log"

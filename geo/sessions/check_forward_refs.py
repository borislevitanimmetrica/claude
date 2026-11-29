"""Report a psql script that reads a table it only creates later.

WHY THIS EXISTS

I shipped this bug three times in one session, twice without noticing:

  1. A report of the also-serves rule read provider_tech_site_osm_tbl from
     the config section, which runs before the inventory is rebuilt. Caught
     while writing it.
  2. The next ruling queue read osm_feature_keep_tbl from statement 1, while
     the dedupe that builds it ran in statement 2. Caught while writing it.
  3. Statement 3 of the extension read carrier_tract_ext_tbl in a safety
     check placed above the build. Caught by a failing run.

The failure mode is nastier than a plain error. On a first run the table does
not exist and the statement fails. On every later run it DOES exist, holding
the PREVIOUS run's contents, so the script succeeds and quietly reports
yesterday's numbers as today's. That is how a stale figure gets quoted as a
measurement.

WHAT IT DOES AND DOES NOT CATCH

Catches: a FROM or JOIN naming a table whose CREATE TABLE appears later in
the same file, by line number.

Does not catch: a table built by a different file, which is what prechecks
are for; a reference inside a function body; or dynamic SQL. It is a
line-order check, not a dependency analysis.

Usage:
    python3 geo/sessions/check_forward_refs.py FILE [FILE ...]

Exit 0 means clean, 1 means at least one forward reference was reported.
"""

import re
import sys

CREATE = re.compile(
    r"CREATE\s+(?:TEMP\s+|TEMPORARY\s+)?TABLE\s+"
    r"(?:IF\s+NOT\s+EXISTS\s+)?([a-z_][a-z0-9_]*)", re.I)
READ = re.compile(r"\b(?:FROM|JOIN)\s+([a-z_][a-z0-9_]*)", re.I)
COMMENT = re.compile(r"^\s*--")

# Two false positive classes, both found by running this on the repository and
# both fixed here rather than silenced.
#
# A quoted string is not a reference. geo/fcc_bdc/schema_v2.sql guards a
# destructive reload with EXECUTE 'SELECT count(*) FROM bdc_availability_tbl',
# which is dynamic SQL inside a literal and runs only when to_regclass says
# the table already exists. Stripping single quoted runs removes it.
QUOTED = re.compile(r"'[^']*'")

# A deliberate before and after measurement is not a bug.
# geo/carrier_nodes/carrier_trademark.sql reports the contents of
# node_out_of_scope_tbl as it stands, built by an earlier file, and only then
# rebuilds it. That is the point of the file. An explicit marker on or just
# above the line opts out, so the exemption is visible in the source instead
# of living in this checker as a special case.
OPT_OUT = "forward-ref-ok"


def check(path):
    try:
        lines = open(path, encoding="utf-8").read().splitlines()
    except OSError as exc:
        print("could not read %s: %s" % (path, exc))
        return 1

    # First line on which each table is created. A table created more than
    # once takes its earliest creation, which is the conservative choice:
    # it reports fewer forward references, never more.
    created = {}
    for n, line in enumerate(lines, 1):
        if COMMENT.match(line):
            continue
        m = CREATE.search(line)
        if m:
            created.setdefault(m.group(1).lower(), n)

    bad = []
    for n, line in enumerate(lines, 1):
        if COMMENT.match(line):
            continue
        if OPT_OUT in line:
            continue
        # look back a few lines, so a marker can sit above a multi-line
        # comment explaining itself rather than having to be the last line
        if any(OPT_OUT in lines[k] for k in range(max(0, n - 4), n - 1)):
            continue
        # a table named inside a string literal is not a reference to it
        scrubbed = QUOTED.sub("''", line)
        for m in READ.finditer(scrubbed):
            t = m.group(1).lower()
            if t in created and n < created[t]:
                bad.append((n, t, created[t]))

    if not bad:
        return 0

    print("FORWARD REFERENCE in %s" % path)
    print("    A statement reads a table this same file creates LATER. On a")
    print("    first run that fails. On a later run it silently reads the")
    print("    PREVIOUS run output, which is worse than failing.")
    for n, t, cn in sorted(set(bad)):
        print("    line %d reads %s, created at line %d" % (n, t, cn))
    return 1


def main(argv):
    if not argv:
        print(__doc__)
        return 2
    status = 0
    for path in argv:
        if check(path):
            status = 1
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

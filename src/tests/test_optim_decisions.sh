#!/bin/sh
#
# Which test queries the type check of -optim-checked accepts, compared with
# tests/optim_checked_decisions.txt: a change that makes a plan lose its type
# fails here.  A change that makes a plan gain one fails too: refresh the file.
#
# Usage, from the src/ directory:
#   tests/test_optim_decisions.sh       compare with the expected decisions
#   tests/test_optim_decisions.sh -u    rewrite them
#
# A query is numbered by its position in its file.  A query refused before the
# type check, by the SQL front end, has no decision.

set -u

DBCERT=${DBCERT:-./dbcert}
expected=$(dirname "$0")/optim_checked_decisions.txt
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT

files="
tests/simple/org1.sql
tests/simple/org2.sql
tests/simple/org3.sql
tests/simple/org4.sql
tests/simple/org5.sql
tests/null/queries_null.sql
tests/nested/queries_nested.sql
tests/unit.sql
"

status=0
for sql in $files; do
    "$DBCERT" -optim-checked -output "$work/q.js" "$sql" > /dev/null 2> "$work/err" || {
        echo "FAIL $sql: dbcert failed"; cat "$work/err"; status=1; }
    sed -n -e 's/: type check: accepted, optimized$/: accepted/p' \
        -e 's/: type check: refused, compiled without optimization$/: refused/p' \
        "$work/err" >> "$work/decisions"
done

if [ "${1:-}" = "-u" ]; then
    cp "$work/decisions" "$expected"
    echo "updated $expected"
elif diff -u "$expected" "$work/decisions"; then
    echo "ok   type check decisions of the test queries"
else
    echo "FAIL type check decisions of the test queries"; status=1
fi

exit $status

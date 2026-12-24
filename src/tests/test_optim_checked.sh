#!/bin/sh
#
# The options -optim-checked, -optim-strict and -explain-check of the command
# line.
#
# Usage, from the src/ directory:  tests/test_optim_checked.sh
#
# One query that the type check accepts, with arithmetic and a condition with
# "and" and "or", and one that it refuses: the plan of a unary minus has no
# type (NULL propagation in the translation from SQL).  A change to the
# translation or to the checker may change which queries these are.
#
# The files are written to a new temporary directory, which is left there.

set -u

DBCERT=${DBCERT:-./dbcert}
case $DBCERT in /*) ;; *) DBCERT=$PWD/$DBCERT ;; esac
NODE=${NODE:-node}
runner=$PWD/dbcertRun.js

work=$(mktemp -d) || exit 1

status=0
check() { # check <what> <command...>
    what=$1; shift
    if "$@"; then echo "ok   $what"; else echo "FAIL $what"; status=1; fi
}

printf '%s\n' "create table t (a int, b text);" \
    "select a, a + a as d from t where 2 * a < 4 or (a + 1 > 5 and b = 'y');" \
    > "$work/accepted.sql"
printf '%s\n' "create table t (a int, b text);" \
    "select -a from t;" > "$work/refused.sql"
cat > "$work/db.json" <<'EOF'
{ "t": [ { "a": { "$nat": 1 }, "b": "x" }, { "a": { "$nat": 5 }, "b": "y" },
         { "a": { "$nat": 7 }, "b": "x" }, { "a": null, "b": "y" },
         { "a": { "$nat": 0 }, "b": null } ] }
EOF

# The same names in different directories, so that stdout can be compared.
run() { # run <directory> <query file> <options...>
    dir=$1; sql=$2; shift 2
    mkdir "$work/$dir" || exit 1
    (cd "$work/$dir" && "$DBCERT" "$@" -output q.js "../$sql" > out 2> err)
}

said() { # said <directory> <the whole of stderr>
    [ "$(cat "$work/$1/err")" = "$2" ]
}

# An accepted query.
run plain accepted.sql;                    plain=$?
run checked accepted.sql -optim-checked;   checked=$?
run strict accepted.sql -optim-strict;     strict=$?

check "without option: exit status 0" [ $plain -eq 0 ]
check "without option: nothing on stderr" [ ! -s "$work/plain/err" ]
check "accepted, -optim-checked: exit status 0" [ $checked -eq 0 ]
check "accepted, -optim-checked: said on stderr" said checked \
    "../accepted.sql, query 1: type check: accepted, optimized"
check "accepted, -optim-checked: the JavaScript is produced" [ -s "$work/checked/q.js" ]
check "accepted, -optim-checked: the same stdout" cmp "$work/plain/out" "$work/checked/out"
check "accepted, -optim-strict: exit status 0" [ $strict -eq 0 ]
check "accepted, -optim-strict: the same JavaScript" \
    cmp "$work/checked/q.js" "$work/strict/q.js"

# The optimized query gives the rows of the query without optimization.
run plain-link accepted.sql -link
run checked-link accepted.sql -optim-checked -link
rows() { "$NODE" "$runner" "$work/$1/q.js" "$work/db.json" > "$work/$1/rows"; }
check "accepted: the query without optimization runs" rows plain-link
check "accepted: the optimized query runs" rows checked-link
check "accepted: the same rows" cmp "$work/plain-link/rows" "$work/checked-link/rows"
check "accepted: 3 of the 5 rows are selected" \
    [ "$(grep -o '"d"' "$work/checked-link/rows" | wc -l)" -eq 3 ]

# A refused query.
run plain2 refused.sql;                    plain=$?
run checked2 refused.sql -optim-checked;   checked=$?
run strict2 refused.sql -optim-strict;     strict=$?
run explained refused.sql -optim-checked -explain-check

check "refused, without option: exit status 0" [ $plain -eq 0 ]
check "refused, -optim-checked: exit status 0" [ $checked -eq 0 ]
check "refused, -optim-checked: said on stderr" said checked2 \
    "../refused.sql, query 1: type check: refused, compiled without optimization"
check "refused, -optim-checked: the JavaScript compiled without optimization" \
    cmp "$work/plain2/q.js" "$work/checked2/q.js"
check "refused, -optim-checked: the same stdout" cmp "$work/plain2/out" "$work/checked2/out"
check "refused, -optim-strict: exit status 2" [ $strict -eq 2 ]
check "refused, -optim-strict: said on stderr" said strict2 \
    "../refused.sql, query 1: type check: refused, not compiled"
check "refused, -optim-strict: no JavaScript" [ ! -e "$work/strict2/q.js" ]
check "refused, -explain-check: the operator at fault, on stderr" \
    grep -q "type inference fails at Either" "$work/explained/err"
check "refused, -explain-check: the same stdout" \
    cmp "$work/plain2/out" "$work/explained/out"

exit $status

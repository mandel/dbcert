#!/bin/sh
#
# The options -optim-checked and -optim-strict of the command line.
#
# Usage, from the src/ directory:  tests/test_optim_checked.sh
#
# extraction/annot.ml is a placeholder that gives no annotation, so every
# plan is refused.  Once it finds annotations, this query is accepted, and
# the expected decisions below change.
#
# The files are written to a new temporary directory, which is left there.

set -u

DBCERT=${DBCERT:-./dbcert}
case $DBCERT in /*) ;; *) DBCERT=$PWD/$DBCERT ;; esac

work=$(mktemp -d) || exit 1
mkdir "$work/plain" "$work/checked" "$work/strict" || exit 1

status=0
check() { # check <what> <command...>
    what=$1; shift
    if "$@"; then echo "ok   $what"; else echo "FAIL $what"; status=1; fi
}

printf '%s\n' "create table t (a int, b text);" \
    "select a from t where b = 'x';" > "$work/q.sql"

# The same names in different directories, so that stdout can be compared.
run() { # run <directory> <options...>
    dir=$1; shift
    (cd "$work/$dir" && "$DBCERT" "$@" -output q.js ../q.sql > out 2> err)
}

run plain;                   plain=$?
run checked -optim-checked;  checked=$?
run strict -optim-strict;    strict=$?

check "without option: exit status 0" [ $plain -eq 0 ]
check "without option: nothing on stderr" [ ! -s "$work/plain/err" ]
check "-optim-checked: exit status 0" [ $checked -eq 0 ]
check "-optim-checked: refused, on stderr" [ "$(cat "$work/checked/err")" = \
    "../q.sql, query 1: type check: refused, compiled without optimization" ]
check "-optim-checked: the JavaScript compiled without optimization" \
    cmp "$work/plain/q.js" "$work/checked/q.js"
check "-optim-checked: the same stdout" cmp "$work/plain/out" "$work/checked/out"
check "-optim-strict: exit status 2" [ $strict -eq 2 ]
check "-optim-strict: refused, on stderr" [ "$(cat "$work/strict/err")" = \
    "../q.sql, query 1: type check: refused, not compiled" ]
check "-optim-strict: no JavaScript" [ ! -e "$work/strict/q.js" ]

exit $status

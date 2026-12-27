#!/bin/sh
#
# The option -join-order of the command line.
#
# Usage, from the src/ directory:  tests/test_join_order.sh
#
# A FROM list that names s before the table t that links it to r: the join
# order pass moves t before s.  The rows must be those of the same mode without
# the option, up to their order.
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

printf '%s\n' "create table r (a int, k int);" \
    "create table s (b int, c int);" \
    "create table t (x int, y int);" \
    "select a, c from r, s, t where k = x and y = b;" \
    > "$work/join.sql"
cat > "$work/db.json" <<'EOF'
{ "r": [ { "a": { "$nat": 1 }, "k": { "$nat": 10 } },
         { "a": { "$nat": 2 }, "k": { "$nat": 20 } },
         { "a": { "$nat": 3 }, "k": { "$nat": 10 } } ],
  "s": [ { "b": { "$nat": 7 }, "c": { "$nat": 70 } },
         { "b": { "$nat": 8 }, "c": { "$nat": 80 } } ],
  "t": [ { "x": { "$nat": 10 }, "y": { "$nat": 8 } },
         { "x": { "$nat": 20 }, "y": { "$nat": 7 } },
         { "x": { "$nat": 10 }, "y": { "$nat": 7 } } ] }
EOF

# The same names in different directories.
run() { # run <directory> <options...>
    dir=$1; shift
    mkdir "$work/$dir" || exit 1
    (cd "$work/$dir" && "$DBCERT" "$@" -link -output q.js ../join.sql > out 2> err)
}
# The rows, sorted: one per line.
rows() {
    "$NODE" "$runner" "$work/$1/q.js" "$work/db.json" > "$work/$1/result" &&
    grep -o '{[^{}]*{[^{}]*}[^{}]*{[^{}]*}[^{}]*}' "$work/$1/result" \
        | sort > "$work/$1/rows"
}

for mode in optim optim-checked; do
    run "$mode" "-$mode";                       plain=$?
    run "$mode-join" "-$mode" -join-order;      joined=$?
    check "-$mode: exit status 0" [ $plain -eq 0 ]
    check "-$mode -join-order: exit status 0" [ $joined -eq 0 ]
    check "-$mode: the query runs" rows "$mode"
    check "-$mode -join-order: the query runs" rows "$mode-join"
    check "-$mode: 5 rows" [ "$(wc -l < "$work/$mode/rows")" -eq 5 ]
    check "-$mode -join-order: the same rows" \
        cmp "$work/$mode/rows" "$work/$mode-join/rows"
    check "-$mode -join-order: another JavaScript" \
        sh -c '! cmp -s "$1" "$2"' sh "$work/$mode/q.js" "$work/$mode-join/q.js"
done

run alone -join-order; alone=$?
check "-join-order alone: exit status 2" [ $alone -eq 2 ]
check "-join-order alone: said on stderr" grep -q "join-order needs" "$work/alone/err"
check "-join-order alone: no JavaScript" [ ! -e "$work/alone/q.js" ]

exit $status

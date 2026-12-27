#!/bin/sh
#
# The option -join-order of the command line.
#
# Usage, from the src/ directory:  tests/test_join_order.sh
#
# join.sql: a FROM list that names s before the table t that links it to r: the
# join order pass moves t before s.
# first.sql: a FROM list whose first table r has no filter, while t has one:
# the pass starts with t.
# The rows must be those of the same mode without the option, up to their order.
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
printf '%s\n' "create table r (a int, k int);" \
    "create table t (x int, y int);" \
    "select a, x from r, t where k = x and y = 7;" \
    > "$work/first.sql"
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
sql=join.sql
run() { # run <directory> <options...>: compiles $sql
    dir=$1; shift
    mkdir "$work/$dir" || exit 1
    (cd "$work/$dir" && "$DBCERT" "$@" -link -output q.js "../$sql" > out 2> err)
}
# The rows, sorted: one per line.
rows() {
    "$NODE" "$runner" "$work/$1/q.js" "$work/db.json" > "$work/$1/result" &&
    grep -o '{[^{}]*{[^{}]*}[^{}]*{[^{}]*}[^{}]*}' "$work/$1/result" \
        | sort > "$work/$1/rows"
}

for case in join:5 first:3; do
    name=${case%%:*}; count=${case##*:}; sql=$name.sql
    for mode in optim optim-checked; do
        run "$name-$mode" "-$mode";                       plain=$?
        run "$name-$mode-join" "-$mode" -join-order;      joined=$?
        check "$name -$mode: exit status 0" [ $plain -eq 0 ]
        check "$name -$mode -join-order: exit status 0" [ $joined -eq 0 ]
        check "$name -$mode: the query runs" rows "$name-$mode"
        check "$name -$mode -join-order: the query runs" rows "$name-$mode-join"
        check "$name -$mode: $count rows" \
            [ "$(wc -l < "$work/$name-$mode/rows")" -eq "$count" ]
        check "$name -$mode -join-order: the same rows" \
            cmp "$work/$name-$mode/rows" "$work/$name-$mode-join/rows"
        check "$name -$mode -join-order: another JavaScript" \
            sh -c '! cmp -s "$1" "$2"' sh \
            "$work/$name-$mode/q.js" "$work/$name-$mode-join/q.js"
    done
done

run alone -join-order; alone=$?
check "-join-order alone: exit status 2" [ $alone -eq 2 ]
check "-join-order alone: said on stderr" grep -q "join-order needs" "$work/alone/err"
check "-join-order alone: no JavaScript" [ ! -e "$work/alone/q.js" ]

exit $status

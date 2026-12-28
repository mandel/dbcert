#!/bin/sh
#
# The option -join-order of the command line.
#
# Usage, from the src/ directory:  tests/test_join_order.sh
#
# join.sql: a FROM list that names s before the table t that links it to r: the
# join order pass moves t before s.
# cond.sql: the same join with a third condition, on r and s; cond-w.sql is
# the same query with the conditions of its WHERE clause written in the other
# order: with the option, the JavaScript must be the same.
# long.sql: the join of cond.sql with 16 conditions.  The translation to NRAEnv
# copies each operand of an AND three or four times, so a chain of 16
# conditions nested to the left gives a plan that takes hours to optimize.  The
# pass rebuilds the conjunction as a balanced tree, and the query compiles in
# about a second.  It is only compiled with the option, under a time limit
# (LONG_LIMIT seconds, 120 by default) when the command timeout exists.
# first.sql: a FROM list whose first table r has no filter, while t has one:
# the pass starts with t.
# sizes.sql: the query of join.sql on tables that declare keys, compiled with
# -table-sizes: the order comes from the cost model.  sizes-w.sql is the
# same query with the conditions of its WHERE clause written in the other
# order: with the cost model, the JavaScript must be the same.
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
sed 's/where k = x and y = b/where k = x and y = b and a < c/' "$work/join.sql" \
    > "$work/cond.sql"
sed 's/where k = x and y = b/where a < c and y = b and k = x/' "$work/join.sql" \
    > "$work/cond-w.sql"
sed 's/where k = x and y = b/where k = x and y = b and a < c and a > 0 and a < 100 and c > 0 and c < 1000 and b > 0 and b < 100 and x > 0 and x < 100 and y > 0 and y < 100 and k > 0 and k < 100 and a < 51/' \
    "$work/join.sql" > "$work/long.sql"
printf '%s\n' "create table r (a int, k int);" \
    "create table t (x int, y int);" \
    "select a, x from r, t where k = x and y = 7;" \
    > "$work/first.sql"
printf '%s\n' "create table r (a int, k int);" \
    "create table s (b int primary key, c int);" \
    "create table t (x int primary key, y int, foreign key (y) references s (b));" \
    "select a, c from r, s, t where k = x and y = b;" \
    > "$work/sizes.sql"
sed 's/where k = x and y = b/where y = b and k = x/' "$work/sizes.sql" \
    > "$work/sizes-w.sql"
printf '%s\n' "# rows of each table" "r 3" "s 2" "" "t 3" \
    "# distinct values of a column" "r.k 3" > "$work/sizes.txt"
printf '%s\n' "r three" > "$work/bad-sizes.txt"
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

for mode in optim optim-checked; do
    sql=cond.sql
    run "cond-$mode" "-$mode";                            plain=$?
    run "cond-$mode-join" "-$mode" -join-order;           joined=$?
    sql=cond-w.sql
    run "cond-w-$mode" "-$mode";                          plainw=$?
    run "cond-w-$mode-join" "-$mode" -join-order;         joinedw=$?
    check "cond -$mode: exit status 0" [ $plain -eq 0 ]
    check "cond -$mode -join-order: exit status 0" [ $joined -eq 0 ]
    check "cond, conditions in another order, -$mode: exit status 0" \
        [ $plainw -eq 0 ]
    check "cond, conditions in another order, -$mode -join-order: exit status 0" \
        [ $joinedw -eq 0 ]
    check "cond -$mode: the query runs" rows "cond-$mode"
    check "cond -$mode -join-order: the query runs" rows "cond-$mode-join"
    check "cond -$mode: 5 rows" [ "$(wc -l < "$work/cond-$mode/rows")" -eq 5 ]
    check "cond -$mode -join-order: the same rows" \
        cmp "$work/cond-$mode/rows" "$work/cond-$mode-join/rows"
    check "cond, conditions in another order, -$mode: another JavaScript than as written" \
        sh -c '! cmp -s "$1" "$2"' sh \
        "$work/cond-$mode/q.js" "$work/cond-w-$mode/q.js"
    check "cond, conditions in another order, -$mode -join-order: the same JavaScript" \
        cmp "$work/cond-$mode-join/q.js" "$work/cond-w-$mode-join/q.js"
done

# A long WHERE clause compiles, and in a reasonable time.
if command -v timeout > /dev/null 2>&1; then
    limit="timeout ${LONG_LIMIT:-120}"
else
    limit=
fi
sql=long.sql
for mode in optim optim-checked; do
    mkdir "$work/long-$mode-join" || exit 1
    (cd "$work/long-$mode-join" &&
     $limit "$DBCERT" "-$mode" -join-order -link -output q.js "../$sql" > out 2> err)
    joined=$?
    check "long -$mode -join-order: 16 conditions compile, exit status 0" \
        [ $joined -eq 0 ]
    check "long -$mode -join-order: the query runs" rows "long-$mode-join"
    check "long -$mode -join-order: the rows of cond" \
        cmp "$work/cond-$mode-join/rows" "$work/long-$mode-join/rows"
done

sql=sizes.sql
for mode in optim optim-checked; do
    run "sizes-$mode" "-$mode";                                 plain=$?
    run "sizes-$mode-model" "-$mode" -join-order \
        -table-sizes "$work/sizes.txt";                         model=$?
    check "sizes -$mode: exit status 0" [ $plain -eq 0 ]
    check "sizes -$mode -join-order -table-sizes: exit status 0" [ $model -eq 0 ]
    check "sizes -$mode: the query runs" rows "sizes-$mode"
    check "sizes -$mode -join-order -table-sizes: the query runs" \
        rows "sizes-$mode-model"
    check "sizes -$mode: 5 rows" [ "$(wc -l < "$work/sizes-$mode/rows")" -eq 5 ]
    check "sizes -$mode -join-order -table-sizes: the same rows" \
        cmp "$work/sizes-$mode/rows" "$work/sizes-$mode-model/rows"
    check "sizes -$mode -join-order -table-sizes: another JavaScript" \
        sh -c '! cmp -s "$1" "$2"' sh \
        "$work/sizes-$mode/q.js" "$work/sizes-$mode-model/q.js"
    sql=sizes-w.sql
    run "sizes-w-$mode" "-$mode";                               plain=$?
    run "sizes-w-$mode-model" "-$mode" -join-order \
        -table-sizes "$work/sizes.txt";                         model=$?
    sql=sizes.sql
    check "sizes, conditions swapped, -$mode: exit status 0" [ $plain -eq 0 ]
    check "sizes, conditions swapped, -$mode -join-order -table-sizes: exit status 0" \
        [ $model -eq 0 ]
    check "sizes, conditions swapped, -$mode: another JavaScript than as written" \
        sh -c '! cmp -s "$1" "$2"' sh \
        "$work/sizes-$mode/q.js" "$work/sizes-w-$mode/q.js"
    check "sizes, conditions swapped, -$mode -join-order -table-sizes: the same JavaScript" \
        cmp "$work/sizes-$mode-model/q.js" "$work/sizes-w-$mode-model/q.js"
done

run sizes-alone -optim -table-sizes "$work/sizes.txt"; alone=$?
check "-table-sizes without -join-order: exit status 2" [ $alone -eq 2 ]
check "-table-sizes without -join-order: said on stderr" \
    grep -q "table-sizes needs" "$work/sizes-alone/err"
run sizes-bad -optim -join-order -table-sizes "$work/bad-sizes.txt"; bad=$?
check "-table-sizes with a line that has no number: exit status 2" [ $bad -eq 2 ]
check "-table-sizes with a line that has no number: no JavaScript" \
    [ ! -e "$work/sizes-bad/q.js" ]

sql=join.sql
run alone -join-order; alone=$?
check "-join-order alone: exit status 2" [ $alone -eq 2 ]
check "-join-order alone: said on stderr" grep -q "join-order needs" "$work/alone/err"
check "-join-order alone: no JavaScript" [ ! -e "$work/alone/q.js" ]

exit $status

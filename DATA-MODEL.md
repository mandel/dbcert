# DATA-MODEL

What a database and a result look like on the JavaScript side, and exactly
which SQL dbcert accepts and what it means. Everything here is what dbcert
does today, read from the sources and checked by running it. Each claim in
§2 to §4 is a check in `src/tests/test_data_model.js`, run by
`make -C src test-js`, so this file and the code cannot drift apart
silently.

Where dbcert differs from standard SQL, §4 says so. Most of those
differences come from the verified semantics itself, not from the glue,
and are not bugs to patch around. Where the verified semantics gives an
operator no meaning for its argument types, dbcert rejects the query at
compile time rather than run it (§3, DECISIONS D41).

## 1. Lexical rules

| Item | Rule |
|---|---|
| Keywords | **lowercase only**: `select`, not `SELECT`. `group by` and `order by` are single tokens, written with exactly one space. |
| Identifiers | a letter, then letters, digits and `_`; case-sensitive. A keyword is not an identifier. |
| Integers | an optional `-` and digits: `42`, `-1`. Because the `-` belongs to the literal, `a-1` lexes as `a` `-1` and is a syntax error, whose message says to write `a - 1`. |
| Range of integer literals | up to 2^62−1 in the native build, 2^31−1 in `dbcert.js`, whose OCaml integers have 32 bits (DECISIONS D35). |
| Floats | no float literal and no float column type. |
| Strings | `'...'`, on one line, with the escapes `\'`, `\\`, `\n` and `\t`. SQL's `''` is not an escape. |
| Comments | `--` to the end of the line. |
| Placeholders | `?` is a token of its own outside strings and comments: a parameter (§3). |
| Statements | each ends with `;`. A file holds any number of `create table` statements and queries; `compileSQL` takes exactly one query, after the `create table`s it is typed against. The library's `exec` also runs `insert`, `update` and `delete` (§3, end). |

## 2. Databases and results

This section describes the encoding of `queryExec(query, db)`
(`src/runtime/queryExec.mjs`), which takes and returns plain JSON, and
which the command line runner uses. The `DBCert` library (README, D43)
takes plain JavaScript values instead: an `int` is a number or a bigint
rather than `{ "$nat": n }`, rows are checked against the schema, and
NULLs are passed in the verified encoding; its results are named and
typed as below, with integers as numbers (or bigints).

**A database** is an object with one property per table, named as in
`create table`, each an array of rows; a row is an object with one
property per column:

```
{ "employees": [ { "name": "John", "age": { "$nat": 32 } },
                 { "name": null,   "age": { "$nat": 41 } } ] }
```

**Values.** There are three column types:

| `create table` type | JSON in a database | In the compiled code | JSON in a result |
|---|---|---|---|
| `int`, `integer` | `{ "$nat": n }`, `n` an integer | `BigInt` | `{ "$nat": n }` |
| `text`, `varchar(n)` | a string | a string | a string |
| `bool`, `boolean` | `true` or `false` | a boolean | `true` or `false` |
| NULL, of any type | `null`, or the property left out | `{ $right: ... }` | `null` |

* **Integers must be `{ "$nat": n }`.** Nothing checks the input against
  the schema yet: a plain `7` for an `int` column makes `a = 7` false and
  `a + 1` throw a `TypeError`, and a string makes `+` concatenate. Phase
  4's API is to validate rows against the schema.
* Inside a query, integers are `BigInt`s and do not overflow. A result
  beyond ±(2^53−1), which a JSON number cannot hold exactly, throws a
  `RangeError` rather than being rounded (DECISIONS D27).
* `0`, `""` and `false` are values, not NULL (D27, D32).
* NULL is `{ $right: d }` inside compiled code, where the verified
  encoding puts a default of the column's type in `d` (`""`, `0`,
  `true`). A NULL computed by the query comes back as `null` (D39). An
  input NULL is passed by `queryExec` as `{ $right: null }` instead of
  the typed default, since it does not know the types; every case tried
  gives the same result either way, but the soundness theorem is stated
  for the typed default (D39). The `DBCert` library knows the schema and
  passes the typed default (D43).
* There are no dates, floats, arrays or nested values. Q*cert's runtime
  supports them; this SQL front end does not produce them.
* `varchar(n)` is `text`: the length is not checked. `not null`,
  `primary key`, `references` and `foreign key` are parsed and ignored.

**A result** is an array of rows, in no specified order: queries have bag
semantics. `compile` reports the result's columns, in order, as `{ name,
key, type }` (D42), and `queryExec(query, db, columns)` names each column
as the query does:

| Query | Column |
|---|---|
| `select a from t`, `select x.a from t x` | `a` |
| `select a as x from t` | `x` |
| `select a as my_name from t` | `my_name` |
| `select a + b from t`, `select count(*) from t` | `a + b`, `count(*)`: the expression's text |
| `select * from t`, `table t` | `a`, `b`, …, the table's columns |
| `select a from t union select b from u` | `a`, from the left-hand side |

`key` is the property that holds the column in the rows the compiled code
returns, which the typing pass names itself (`_c0_a`, `_c1`, `_c0.a`).
Called without `columns`, `queryExec` guesses the names from those keys,
as the command line runner does: it keeps what follows the last `_`,
which cuts `my_name` to `name`, and `select *` gives `c0.a`, `c0.b`
(D37).

Two columns can have the same name: `select x.a, y.a from t x, t y`.
`queryExec` then keeps the last one; rename one with `as`.

## 3. The SQL dbcert accepts

### Grammar

Read from SQLToNRACert's `sql_parser.mly`. Terminals in quotes; `[x]` is
optional, `{x}` repeats zero or more times.

```
statement  ::= create | query | insert | update | delete
create     ::= "create" "table" ident "(" col_or_key { "," col_or_key } ")" ";"
col_or_key ::= ident type [ "not" "null" ] [ "primary" "key" ]
                 [ "references" ident [ "(" ident ")" ] ]
             | "primary" "key" "(" idents ")"
             | "foreign" "key" "(" idents ")" "references" ident [ "(" idents ")" ]
type       ::= "int" | "integer" | "text" | "varchar" "(" integer ")"
             | "bool" | "boolean"
idents     ::= ident { "," ident }

query      ::= expr ";"
expr       ::= select from [ where ] [ group_by ]
             | "table" ( ident | "?" )
             | expr setop expr
             | "(" expr ")"
setop      ::= "union" | "intersect" | "except"
select     ::= "select" [ "all" | "distinct" ] ( "*" | item { "," item } )
item       ::= term [ [ "as" ] ident ]
term       ::= "(" term ")" | "-" term | term binop term
             | agg "(" term ")" | agg "(" "*" ")"
             | value | ident | ident "." ident
binop      ::= "+" | "-" | "*" | "/" | "%" | "^"
agg        ::= "count" | "sum" | "avg" | "max" | "min"
value      ::= "null" | integer | string | "true" | "false" | "?"

from       ::= "from" from_item { "," from_item }
from_item  ::= ( ident | "?" ) [ [ "as" ] ident [ "(" idents ")" ] ]
             | "(" expr ")" [ [ "as" ] ident [ "(" idents ")" ] ]
where      ::= "where" formula
group_by   ::= "group by" term { "," term } [ "having" formula ]
               [ "order by" column [ "asc" | "desc" ]
                            { "," column [ "asc" | "desc" ] } ]
column     ::= ident | ident "." ident

formula    ::= formula "and" formula | formula "or" formula
             | "not" formula | "(" formula ")" | atom
atom       ::= "true"
             | term pred term
             | term pred ( "all" | "any" ) "(" expr ")"
             | in_lhs [ "not" ] "in" "(" expr ")"
             | "exists" "(" expr ")"
             | term pred "(" expr ")"
in_lhs     ::= item { "," item } | "(" item { "," item } ")"
pred       ::= "=" | "<>" | "<" | ">" | "<=" | ">=" | "like"
```

Precedence, loosest first: `or`, `and`, `not`, then `+ -`, `* / %`,
`^`; all left-associative except `not`. Between queries, `intersect`
binds more tightly than `union` and `except`, which are left-associative,
as in SQL: `q1 union q2 except q3` is `(q1 union q2) except q3` (D51;
before it, all three were right-associative). Note what the grammar leaves out:
`having` and `order by` exist only after `group by`; there is no `from`-less
`select`, no `case`, no `cast`, no function call other than the five
aggregates, no `join` keyword (join by listing tables in `from`), no
`is null`, no `between`, no `union all`, no bare boolean column as a
condition (`where f` is a syntax error; `not like` too).

A `?` is a placeholder for a parameter: for a value where a `value` may
be, for a table after `from` and `table`. Only the library binds
parameters (D45, D47); the compiler and the command line refuse a query
with a `?`, naming its line and column. `insert`, `update` and `delete`
are at the end of this section.

### Canonical SQL: what then compiles

After parsing, a typing pass (SQLToNRACert's `toCoq.ml`), dbcert's check
of what the verified semantics defines (`src/extraction/sql_check.ml`,
DECISIONS D41) and the verified translation reject more. What compiles
is:

* **`create table`** with `int`, `text` and `bool` columns.
* **Column names**: one name, one type. A name may not stand for columns
  of two types in a table, among the tables and subqueries of one `from`
  (`from t as u, s as u` with `t.a` an `int` and `s.a` a `text`), or in
  a select list (`a as x, b as x`): the compiled code names the fields
  of a row without their types. Different queries, nested or not, may
  reuse a name.
* **Queries**: `select [all] item, ... from from_item, ...` with optional
  `where`, `group by` and `having`; `table t`; and `union`, `intersect`,
  `except` between queries.
* **In `from`**: tables, with an optional alias and column renaming
  (`t x(a1, b1)`), and subqueries, which must be named, and whose columns
  must be named too: `(select a from t) q(a)`, or `(select a as a from
  t) q`.
* **Expressions**, on integers only: `+`, `-`, `*` and unary `-`;
  integer, string, boolean and `null` literals; columns, qualified or not.
* **Aggregates**: `count(*)`, `count(e)`, and `sum(e)`, `avg(e)`, `max(e)`
  on integers. Without `group by`, they aggregate the whole input.
* **Conditions**: `and`, `or`, `not`, `true`; `=` and `<>` on two
  integers or two strings; `<`, `<=`, `>`, `>=` on integers; `in` and
  `not in` against a subquery, for one column or a tuple
  (`(a, b) in (select ...)`), each value of the type of its column
  (booleans included); `exists`; and `pred all (...)`, `pred any (...)`,
  with `pred` as above. A `null` literal fits any of these, and makes the
  comparison UNKNOWN, as in SQL. NULLs follow SQL's three-valued logic.
* **`union`, `intersect`, `except`**: between queries whose columns have
  the same types.
* With `in` and the set operations, the subquery (for `in`) or both sides
  must list their columns: not `table t`, and not `select *` (§3 table
  below).
* **`group by`** on columns, or on the select-list alias of a column;
  not on expressions.

Rejected, with these messages:

| Construct | Message |
|---|---|
| `/`, `%`, `^` | `Unsupported: the operator /. dbcert's arithmetic has +, - and * only.` |
| `min(e)` | `Unsupported: the aggregate min. dbcert has count, sum, avg and max.` |
| `distinct` | `Unsupported: SELECT DISTINCT. dbcert's queries keep duplicate rows.` |
| `order by` after `group by` | `Unsupported: ORDER BY. dbcert returns rows in no particular order.` |
| `a = (select ...)`, a scalar subquery | `Unsupported: comparing with a subquery, as in a = (select ...). Write a = any (select ...), or all, instead.` |
| `(select ...)` in `from` without a name | `A subquery in FROM needs a name: (select ...) as x, or (select ...) as x(a, b) to name its columns too.` |
| `select a from (select a from t) q`: a subquery's column without `as` | `a: the subquery q does not name its column a with AS, so dbcert's front end gives that column a name of its own, and a does not refer to it. Write a as a in the subquery, or name its columns after it: (select ...) as q(a).` |
| the same column twice: `select a, a` | `The result has two columns named a: rename one with AS.` |
| `group by` on an expression, or on the alias of one | `Unsupported: GROUP BY on an expression, a + b. dbcert groups by columns only: compute the expression in a subquery and group by its column, ...` |
| an alias reused by a subquery, `from t s where a in (select a from t s)` | `The alias s is given to an item of FROM in a subquery and to one in an enclosing query; dbcert needs the two to differ: rename one.` |
| `+`, `-`, `*` on text or booleans | `Unsupported: + on text, in a + s. dbcert's arithmetic is on integers only.` |
| `sum`, `max`, `avg` on text or booleans | `Unsupported: sum of text, in sum(s). ...` |
| `<`, `<=`, `>`, `>=` on text or booleans, also with `all`/`any` | `Unsupported: < between text and text, in s < 'B'. dbcert orders integers only; ...` |
| `=`, `<>` on booleans | `Unsupported: = between booleans, in f = true. ...` |
| `=`, `<>` between different types | `Unsupported: = between integer and text, in a = s. ...` |
| `like` | `Unsupported: LIKE, in s like 'J%'. ...` |
| `in` with a value of another type than its column | `Unsupported: (s) IN (...), comparing text with integer. ...` |
| `union`, `intersect`, `except` with different column types | `Unsupported: UNION between a query whose column 1 is integer and one where it is text.` |
| `table t` or `select *` on either side of a set operation | `Unsupported: UNION of queries whose columns are qualified by a table, ...` |
| `in (table t)`, `in (select * ...)` | `Unsupported: (a, b) IN (...) against a subquery whose columns are qualified by a table, ...` |
| `insert`, to the compiler (the library runs it: below) | `Unsupported: INSERT. dbcert compiles CREATE TABLE statements and queries only.` |

The messages that start with `Unsupported:` and name an operator's
argument types come from dbcert's check (D41). Each names the construct
and the fragment of the query it is in. Every query they reject used to
compile, and then returned no row or NULLs where SQL would compare
strings, match a pattern or report a type error; the last two returned no
row whatever the data, because the front end names the columns of the two
sides differently (`t.a` against `t_a`).

The other messages explain a refusal of the typing pass or of one of the
verified compiler's checks, in terms of the query (`sql_explain.ml`,
D44). They used to be the typing pass's own words, an OCaml exception
(`Not_found`), or the refused query printed in SQL algebra
(`SQLAlg query is ill formed (case 1)`, `not translatable`). The algebra
is still in the error for OCaml callers, and `dbcert -verbose` prints it.

The differential tests (D52) found four refusals whose message does not
name the construct yet; each is loud, and none changes a result:

| Construct | Message |
|---|---|
| a table aliased by its own name: `from t t` (`from t` and `from t x` compile) | `dbcert cannot compile this query: the verified compiler's check well_formed_q refused it, ...` |
| `null + e`, `null - e` and `-(null)` in the select list (`e + null` compiles, and all three do in a condition) | `dbcert cannot compile this query: the verified compiler's check is_translatable_q refused it, ...` |
| a bare `null` in the select list, which the front end types as a boolean: `a in (select null ...)`, or a set operation with an integer column on the other side | `Unsupported: (a) IN (...), comparing integer with boolean. ...` |
| the condition `true` right before a `)`: `(a = 7 or true)`, `in (select ... where true)`, `not (true)` (`(true or a = 7)` and a final `where true;` parse) | `Syntax error at line 2, column 37, at ")".`, from a conflict in SQLToNRACert's grammar (D51) |

Mistakes in the query get the same treatment. Examples:

| Query | Message |
|---|---|
| `select a from t` (no `;`) | `The text ends inside the statement that starts at line 1, column 1: a statement ends with ;.` |
| `SELECT a FROM t;` | `Syntax error at line 1, column 1, at "SELECT". Keywords are lower case in dbcert: write select.` |
| `select a from t limit 1;` | `Syntax error at line 1, column 23, at "1". dbcert does not support LIMIT.` |
| `select a from t where s = 'x;` | `Lexing error at line 1, column 27: the string that starts there is not closed before the end of the line. ...` |
| `select a from t where a = ?;`, to the compiler | `Unsupported: the parameter ? at line 1, column 27. dbcert compiles queries without parameters; the JavaScript library binds them.` |
| `select a from u;` | `Unknown table u: no CREATE TABLE declares it.` |
| `select c from t;` | `Unknown column c: no item of the FROM clause has it.` |
| `select t.a from t as s;` | `t.a: table t is named s in the FROM clause, so write s.a.` |
| `select a, count(*) from t;` | `Column a is selected next to an aggregate without GROUP BY: group by a, or use it inside an aggregate, as in max(a).` |
| `select a from t group by b;` | `Column a is selected, but it is neither grouped (GROUP BY b) nor inside an aggregate, as in max(a).` |
| `select a from t union select a, b from t;` | `The two sides of UNION have different numbers of columns: 1 and 2.` |

Lines and columns count from 1, in characters, in the text as given: the
library reports them in the text passed to `exec` or `compile`, not in the
schema it puts in front of it.

### INSERT, UPDATE and DELETE, in the library only

The grammar reads them, dbcert plans them in OCaml, and the `DBCert`
library's `exec` applies the plan in JavaScript: they are not verified
(DECISIONS D46). The compiler and the command line refuse them
(`Unsupported: UPDATE. dbcert compiles CREATE TABLE statements and
queries only.`).

```
insert     ::= "insert" "into" ident [ "(" idents ")" ]
               ( "values" row { "," row } | expr ) ";"
row        ::= "(" value { "," value } ")"
update     ::= "update" ident "set" ident "=" term { "," ident "=" term }
               [ "where" formula ] ";"
delete     ::= "delete" "from" ident [ "where" formula ] ";"
```

* **What is compiled.** The `where` formula, every `set` term that is more
  than a literal or a `?`, and the query of `insert ... select` are
  compiled by the verified compiler, as a query over the table, and so
  accept exactly what a query accepts there (§3 above), with its
  semantics: a row is updated or deleted when the condition is TRUE, not
  UNKNOWN. The library numbers the rows in a column of its own,
  `dbcert_row` (with `_` added while the table has one), which that
  query reads, and which `select *` on the same table inside the
  condition also sees.
* **What is not.** Choosing the rows from that query's result, putting
  the values in them, and the literals and `?` of `values` and `set`,
  which dbcert checks against the column's type. A column `insert` does
  not name is NULL. An integer there, literal or parameter, is held to
  the ±2147483647 of literals in `dbcert.js` (§1), like any other, since
  `dbcert.js` reads it (D35). A value of `values` cannot be an
  expression: use `insert ... select`.
* **Effect.** `tables.t` becomes a new array, with new objects for the
  rows that change; the arrays and objects it replaces are left as they
  were. `exec` returns the number of rows inserted, updated or deleted,
  summed over its statements, unless it also runs a query.
* **All or nothing.** The statements of a text run in order; if one
  fails, the schema and `tables` are put back as they were before `exec`.
* Not supported: `insert ... default values`, `returning`, `update ...
  from`, aliases on the table, and constraints (`primary key`,
  `references` and `not null` are parsed by `create table`, and not
  enforced).

| Statement | Message |
|---|---|
| `insert into t values (a + 1);` | `Syntax error at line 1, column 23, at "a". A value of INSERT ... VALUES is a literal or a ?; to compute values, use INSERT ... SELECT.` |
| `insert into t (a) values ('1');` | `INSERT INTO t: column a is int, not '1'.` |
| `insert into t values (1, 2);`, for 3 columns | `INSERT INTO t: row 1 of VALUES has 2 values, for 3 columns.` |
| `update t set a = s;` | `UPDATE t: SET a = s gives text, but column a is int.` |
| `update t set z = 1;` | `UPDATE t: table t has no column z.` |
| `update t set a = ?;` with `['two']` | `UPDATE t: column a is int, not 'two' (parameter 1).` |
| `delete t;` | `Syntax error at line 1, column 8, at "t". DELETE is followed by FROM and a table: delete from t where ...;` |
| `delete from t where a = ;` | `Syntax error at line 1, column 25, at ";".` |
| `UPDATE t SET a = 1;` | `Syntax error at line 1, column 1, at "UPDATE". Keywords are lower case in dbcert: write update.` |

## 4. Accepted, but not standard SQL

Each row compiles and runs without error, and gives a result standard SQL
would not. The *origin* says where the behaviour comes from; *silent*
means nothing tells the user.

| Query | dbcert | Standard SQL | Origin | Silent |
|---|---|---|---|---|
| `count(a)` with a NULL in `a` | counts the NULL | ignores NULLs | verified translation: `count` is the size of the group (`TnullATN.v`) | yes |
| `avg(a)` | integer division by the size of the group, NULLs included: `avg` of 2, NULL, 5 is 2 | 3.5 | verified translation (`TnullATN.v`) | yes |
| an aggregate without `group by` over no rows: `select count(*) ... where false` | no row | one row: 0 (`count`), NULL (`sum`) | verified semantics | yes |
| `union` | keeps duplicates, like `union all` | removes duplicates | verified semantics | yes |
| `intersect`, `except` | keep duplicates, like `intersect all` and `except all`: a row that is m times on the left and n times on the right is min(m, n) and max(0, m − n) times in the result; a NULL matches a NULL, as in SQL | remove duplicates | verified semantics: Q*cert's bag minimum and difference (`OpBagMin`, `OpBagDiff`) | yes |
| `sum(b)` over a group where `b` is NULL in every row | 0 | NULL | verified translation: `sum` drops the NULLs, then adds what is left (`TnullATN.v`) | yes |
| `(a, b) in (select ...)`, or `not in`, with a NULL in the tuple or in a row of the subquery | UNKNOWN against that row unless the two are identical, even when another column differs: `(1, 'a') not in (select null, 'b' ...)` is UNKNOWN, and drops the row | FALSE when a column differs, so `not in` keeps the row | verified semantics: `Sql_In` in SQLFormalSemantics (`Formula.v`) | yes |
| `max(b)` over a group where `b` is NULL in every row | 0 | NULL | verified translation: `max` drops the NULLs, and the maximum of no integer is 0 (`TnullATN.v`, Q*cert's `bnummax`) | yes |

Every query in this table was also run with its NULLs passed in the
verified encoding (§2) instead of `{ $right: null }`, with the same
results, so none of these is an artefact of the runtime's encoding.
Grouping by a column that holds NULLs puts them in one group, as in SQL.

Every row is what the verified semantics says; changing it would mean
changing that semantics, not the glue. The cases where the semantics
gives no meaning at all (string order, `like`, boolean equality, mixed
types), which used to be in this table, are now rejected at compile time
(§3, D41).

Until DECISIONS D50, the `intersect`/`except` row read "a NULL never
matches a NULL", and `having max(b) = 0` dropped the group whose maximum
was 0. Neither was the semantics: both came from bugs in Q*cert's
JavaScript runtime, which runs the generated code and is trusted, not
verified. The fix is in Q*cert, mandel/qcert#4 (`upstream/README.md`), and
`src/tests/test_runtime.mjs` checks the runtime's operators against
their Coq definitions.

## 5. Practical limits

* **Size of the generated code** grows exponentially with the size of an
  expression: `a + a + … + a` with 10 terms gives 13 MB of JavaScript, and
  five conditions joined by `and` give 6.5 MB (DECISIONS D36). Nesting and
  set operations grow far more slowly.
* **Recursion depth**: about 200 nested subqueries compile in `dbcert.js`
  under Node.js's default stack; beyond that `compileSQL` returns a stack
  overflow error rather than crashing (D35).

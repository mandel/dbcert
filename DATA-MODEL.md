# DATA-MODEL

What a database and a result look like on the JavaScript side, and exactly
which SQL dbcert accepts and what it means. Everything here is what dbcert
does today, read from the sources and checked by running it. Each claim in
§2 to §4 is a check in `src/tests/test_data_model.js`, run by
`make -C src test-js`, so this file and the code cannot drift apart
silently.

Where dbcert differs from standard SQL, §4 says so. Most of those
differences come from the verified semantics itself, not from the glue,
and are not bugs to patch around; some are silent, and Phase 4 is to make
those fail loudly instead.

## 1. Lexical rules

| Item | Rule |
|---|---|
| Keywords | **lowercase only**: `select`, not `SELECT`. `group by` and `order by` are single tokens, written with exactly one space. |
| Identifiers | a letter, then letters, digits and `_`; case-sensitive. A keyword is not an identifier. |
| Integers | an optional `-` and digits: `42`, `-1`. Because the `-` belongs to the literal, `a-1` lexes as `a` `-1` and is a syntax error; write `a - 1`. |
| Range of integer literals | up to 2^62−1 in the native build, 2^31−1 in `dbcert.js`, whose OCaml integers have 32 bits (DECISIONS D35). |
| Floats | no float literal and no float column type. |
| Strings | `'...'`, on one line, with the escapes `\'`, `\\`, `\n` and `\t`. SQL's `''` is not an escape. |
| Comments | `--` to the end of the line. |
| Statements | each ends with `;`. A file holds any number of `create table` statements and queries; `compileSQL` takes exactly one query, after the `create table`s it is typed against. |

## 2. Databases and results

`queryExec(query, db)` (`src/runtime/queryExec.mjs`) takes and returns
plain JSON.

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
  input NULL is passed as `{ $right: null }` instead of the typed default,
  since the runtime does not know the types; every case tried gives the
  same result either way, but the soundness theorem is stated for the
  typed default (D39).
* There are no dates, floats, arrays or nested values. Q*cert's runtime
  supports them; this SQL front end does not produce them.
* `varchar(n)` is `text`: the length is not checked. `not null`,
  `primary key`, `references` and `foreign key` are parsed and ignored.

**A result** is an array of rows, in no specified order: queries have bag
semantics. A result column is named:

| Query | Column |
|---|---|
| `select a from t`, `select x.a from t x` | `a` |
| `select a as x from t` | `x` |
| `select a as my_name from t` | `name`, **wrongly**: the runtime keeps what follows the last `_` (D37) |
| a column named `my_col` | `col`, **wrongly**, for the same reason |
| `select * from t` | `c0.a`, `c0.b`, …: qualified by an alias the front end invents |
| `table t` | `t.a`, `t.b`, … |

The two wrong cases need the compiler to report each result column's
name, which is Phase 4's API work (D37).

## 3. The SQL dbcert accepts

### Grammar

Read from SQLToNRACert's `sql_parser.mly`. Terminals in quotes; `[x]` is
optional, `{x}` repeats zero or more times.

```
statement  ::= create | query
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
             | "table" ident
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
value      ::= "null" | integer | string | "true" | "false"

from       ::= "from" from_item { "," from_item }
from_item  ::= ident [ [ "as" ] ident [ "(" idents ")" ] ]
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
`^`; all left-associative except `not`. Note what the grammar leaves out:
`having` and `order by` exist only after `group by`; there is no `from`-less
`select`, no `case`, no `cast`, no function call other than the five
aggregates, no `join` keyword (join by listing tables in `from`), no
`is null`, no `between`, no `union all`, no bare boolean column as a
condition (`where f` is a syntax error; `not like` too).

### Canonical SQL: what then compiles

After parsing, a typing pass (SQLToNRACert's `toCoq.ml`) and the verified
translation reject more. What compiles is:

* **`create table`** with `int`, `text` and `bool` columns.
* **Queries**: `select [all] item, ... from from_item, ...` with optional
  `where`, `group by` and `having`; `table t`; and `union`, `intersect`,
  `except` between queries.
* **In `from`**: tables, with an optional alias and column renaming
  (`t x(a1, b1)`), and subqueries, which must be named **with their
  columns**: `(select a from t) q(a)`.
* **Expressions**, on integers only: `+`, `-`, `*` and unary `-`;
  integer, string, boolean and `null` literals; columns, qualified or not.
* **Aggregates**: `count(*)`, `count(e)`, and `sum(e)`, `avg(e)`, `max(e)`
  on integers. Without `group by`, they aggregate the whole input.
* **Conditions**: `and`, `or`, `not`, `true`; `=` and `<>` on two
  integers or two strings; `<`, `<=`, `>`, `>=` on integers; `in` and
  `not in` against a subquery, for one column or a tuple
  (`(a, b) in (select ...)`); `exists`; and `pred all (...)`,
  `pred any (...)`. NULLs follow SQL's three-valued logic.
* **`group by`** on columns, not on expressions or select-list aliases.

Rejected, with these messages:

| Construct | Message |
|---|---|
| `/`, `%`, `^` | `Unknown return type of symbol /` (`%`, `^`) |
| `min(e)` | `Unknown return type of aggregate symbol min` |
| `distinct` | `SQLCoq does not handle DISTINCT` |
| `order by` | `SQLCoq does not handle ORDER BY` |
| `a = (select ...)`, a scalar subquery | `SQLCoq does not handle predicates applied to queries` |
| `(select ...)` in `from` without a name | `Nested queries in FROM must be named` |
| `(select ...) q`, named without columns | `SQLAlg query is ill formed (case 1)` |
| the same column twice: `select a, a` | `SQLAlg query is not translatable` |
| `group by` on an expression or an alias | `SQLAlg query is not translatable` |
| `+`, `-`, `*` on text or booleans; `sum`, `max`, `avg` on text | `SQLAlg query is not translatable` |
| a non-aggregated column without `group by`: `select a, count(*)` | `SQLAlg query is ill formed (case 2)` |
| `insert` | `Expecting CREATE or SELECT query` |

The last five messages go on to print the query in SQL algebra, which is
not something a user can act on; naming the construct is Phase 4's job.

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
| `intersect`, `except` with NULLs | a NULL never matches a NULL | NULLs match in set operations | verified semantics | yes |
| `s < 'B'`, and `<=`, `>`, `>=` on strings | always UNKNOWN: no row passes | string order | verified translation: these predicates are defined on integers only (`TnullFN.v`) | yes |
| `s like 'J%'` | always UNKNOWN | pattern match | verified translation: `like` is not defined (`TnullFN.v`) | yes |
| `f = true`, `=` or `<>` on booleans | always UNKNOWN | boolean equality | verified translation (`TnullFN.v`) | yes |
| `a + s`, integer plus text | NULL | a type error | the typing pass takes the type of the first operand | yes |

Every query in this table was also run with its NULLs passed in the
verified encoding (§2) instead of `{ $right: null }`, with the same
results, so none of these is an artefact of the runtime's encoding.
Grouping by a column that holds NULLs puts them in one group, as in SQL.

The silent rows that come from missing definitions (string order, `like`,
boolean equality, mixed types) should be rejected at compile time rather
than return UNKNOWN or NULL; that is a front-end check, for Phase 4. The
others (`count`, `avg`, empty aggregates, set operations) are what the
verified semantics says; changing them would mean changing that
semantics, not the glue.

## 5. Practical limits

* **Size of the generated code** grows exponentially with the size of an
  expression: `a + a + … + a` with 10 terms gives 13 MB of JavaScript, and
  five conditions joined by `and` give 6.5 MB (DECISIONS D36). Nesting and
  set operations grow far more slowly.
* **Recursion depth**: about 200 nested subqueries compile in `dbcert.js`
  under Node.js's default stack; beyond that `compileSQL` returns a stack
  overflow error rather than crashing (D35).

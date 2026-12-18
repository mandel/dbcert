# DBCert

A runtime and a runner for [the Coq certified compiler from SQL to JavaScript](https://framagit.org/formaldata/sqltonracert).


## Requirements

This version builds with Rocq 9.3 and its standard library (rocq-stdlib
9.2), OCaml 4.14 or 5, JsAst 4.0.0 and Node.js 22, against the Rocq 9 ports of
its three dependencies. Until those ports are accepted upstream, they come from these
forks, which `coq-dbcert.opam` pins:

| Dependency | Repository | Branch |
|---|---|---|
| Q*cert | https://github.com/mandel/qcert | `next` |
| SQLFormalSemantics | https://github.com/mandel/SQLFormalSemantics | `next-with-floats` |
| SQLToNRACert | https://github.com/mandel/sqltonracert | `next` |

The version for Coq 8.11.2 and Q*cert v2.1.1 is commit `74641df`.

### Install Node.js

https://nodejs.org/en/download/

### Install Opam

Rocq 9.3 requires OCaml 4.14 or later. dbcert and its dependencies
build and pass the same tests with OCaml 4.14.2 and 5.5.2; continuous
integration uses 5.5.2. Q*cert's WebAssembly backend, which
dbcert does not use, is the separate opam package `coq-qcert-wasm`; its
`wasm` library requires OCaml < 4.13, so it cannot be installed with
Rocq 9.3.

```
sudo curl -sL https://raw.githubusercontent.com/ocaml/opam/master/shell/install.sh > install.sh
echo | sudo sh install.sh
eval $(opam env)
opam switch create 5.5.2 || true
opam switch set 5.5.2
opam update || true
```

### Prepare Rocq dependencies
```
opam repo add coq-released https://coq.inria.fr/opam/released
```

### Compilation

Have OCaml and Rocq executables in your path:

```
opam install -y .
```

### Building from a source checkout

With Q*cert, SQLFormalSemantics and SQLToNRACert installed, `make` builds
the `dbcert` executable and `make -C src test` runs the tests. dbcert
links Q*cert's JavaScript runtime as the findlib library
`coq-qcert.runtime.javascript`. With a Q*cert that does not install that
library, point the build at its source tree instead:
`make -C src QCERT=/path/to/qcert`.

### The compiler in JavaScript

With js_of_ocaml (5.6 or later; 5.6.0 and 6.0.1 are tested) installed, `make -C src js` also builds
`src/dbcert.js`, the same compiler as a JavaScript module, with no native
code and no Rocq library. It exports `compileSQL(sql)`, which compiles SQL
text holding one query and the CREATE TABLE statements it is typed
against, and returns `{ ok: <JavaScript> }` or `{ error: <message> }`;
`compile(sql)`, the same with what is needed to run the code, `{ ok: {
code, columns, tables } }`: the result's columns, as `{ name, key, type
}`, and the schema; and `runtime`, the Q*cert runtime the compiled code
calls into:

```
const { compile } = require('./src/dbcert.js');
compile('create table t (a int, my_b text); select a as x, my_b from t;').ok.columns;
// [ { name: 'x', key: 'x', type: 'int' },
//   { name: 'my_b', key: '_c0_my_b', type: 'text' } ]
```

In a browser, a plain `<script src="dbcert.js">` defines a single global,
`dbcert`, with the same properties (and `declare(sql)`, which only parses).

`make -C src test-js` checks it against the same golden files as the
native build, byte for byte. Under js_of_ocaml OCaml integers have 32
bits, so integer literals above 2147483647 are refused there (DECISIONS
D35).

### Tests, and continuous integration

From `src/`, after `make` and `make js lib` (the library needs
TypeScript's `tsc`):

| Target | What it checks |
|---|---|
| `make test` | the runtime; the compiler, natively, on the corpus, against the golden files; the command line and the Node.js runner |
| `make test-js` | the same golden files with the js_of_ocaml build, `dbcert.js`, the data model, the library, and the corpus through the library |
| `make test-properties` | property tests of the library's marshalling, and of the runtime's bag operations against their Coq definitions (`RUNS=` cases each) |
| `make test-differential` | hand-written and generated queries, on dbcert, SQLite and, where its semantics agrees, alasql (`QUERIES=`, `SEED=`) |
| `make test-browser` | the library in headless Chromium: the same results as under Node.js, a precompiled query under a Content-Security-Policy, and the demo page |
| `make test-package` | the npm package: packed, installed in an empty project, and used from ES modules, CommonJS and TypeScript |

The last three need the development dependencies in
`src/tests/package.json`: `npm ci --prefix tests`, and for
`test-browser`, once, `npx playwright install chromium` from
`src/tests`.

`.github/workflows/ci.yml` runs all of them on every pull request and
every push to `next`, on a clean opam switch built from
`coq-dbcert.opam` (OCaml 5.5.2, Rocq 9.3 and the pinned forks), which
is cached between runs. It also fails if a `.v` file of `src/theories`
contains `Admitted` or `admit`. Two of the forks, mandel/SQLFormalSemantics
and mandel/sqltonracert, are private: the workflow reads them with the
repository secret `FORKS_TOKEN`, a fine-grained token with read-only
access to their contents. DECISIONS D53 has the details.

## Using dbcert as a JavaScript library

`src/lib/index.mts` is an in-memory database queried with SQL, in the
style of alasql: each query goes through the verified compiler and runs
as the JavaScript it produces. `make -C src js lib` builds it (TypeScript
5 or later), as `src/lib/index.mjs` with its types in `index.d.mts`.

It is the npm package `dbcert`, which `package.json` describes: `npm
pack` builds it (with `make -C src js lib`, so from a checkout where
`make` has run) and writes its tarball, which holds `dbcert.js`, the
library, and their TypeScript types, and depends on no other package.

```
import { DBCert } from 'dbcert';

const db = new DBCert();
db.exec('create table emp (name text, age int, boss bool);');
db.tables.emp = [ { name: 'Ann', age: 41, boss: true },
                  { name: 'Bob', age: 32, boss: false },
                  { name: null,  age: 25 } ];

db.exec('select name from emp where age > ?;', [30]);
// [ { name: 'Ann' }, { name: 'Bob' } ]

db.exec('select name, age from ? where age < ?;', [[{ name: 'Cy', age: 19 }], 30]);
// [ { name: 'Cy', age: 19 } ]

const byBoss = db.compile('select boss, count(*) as n from emp group by boss;');
byBoss();
// [ { boss: true, n: 1 }, { boss: false, n: 1 }, { boss: null, n: 1 } ]

db.exec("insert into emp values ('Di', 52, false);\n" +
        'update emp set age = age + 1 where age > ?;', [40]);
// 3: one row inserted, two updated

db.exec("select name from emp where name like 'A%';");
// SQLError: Unsupported: LIKE, in name like 'A%'. The verified semantics
// does not define it: it is always UNKNOWN, so no row would pass.
```

* **`db.exec(sql, params)`** runs SQL text holding `create table`,
  `insert`, `update` and `delete` statements and at most one query, in
  order, with `?` placeholders for `params`. It returns the query's rows;
  else the number of rows inserted, updated and deleted; else the number
  of tables declared. It runs all of the text or none of it: if a
  statement fails, the schema and `db.tables` are as they were.
* **`insert`, `update` and `delete` are not verified** (DECISIONS D46):
  the verified semantics is of queries, and these change tables. The
  grammar reads them, and dbcert turns their `where` conditions, their
  computed `set` values and the query of `insert ... select` into a
  query over the table, which the verified compiler compiles; the
  library then applies the result in JavaScript. They replace `db.tables.t` with a new array, and leave the old
  one and its rows as they were. [DATA-MODEL.md](DATA-MODEL.md) §3
  gives their grammar.
* **A `?` in the place of a table** (`from ?`, `from t, ?`, `table ?`)
  takes an array of rows. Its columns are those of the rows, typed by
  their values; it is not declared and does not go in `db.tables`. An
  empty array, or a column that is NULL in every row, has no type to
  tell: declare such a table with `create table` instead.
* **`db.compile(sql)`** compiles one query and returns a function that
  runs it on the current rows, with its parameters. It takes queries
  only: run `insert`, `update` and `delete` with `exec`.
* **`db.tables`** holds each table's rows as plain objects: `int` columns
  take numbers (or bigints), `text` strings, `bool` booleans, and `null`
  (or a missing property) is NULL. Rows are checked against the schema
  each time a query reads the table, and a wrong value is a `TypeError`
  naming the table, row and column.
* Results come back the same way, named as the query names its columns
  (`a`, `x` for `a as x`, `a + b` for an unnamed expression). Integers
  are numbers, and a `RangeError` beyond ±(2^53 − 1); `new DBCert({
  integers: 'bigint' })` returns bigints instead.
* Text, in the SQL and in parameters, must be well-formed Unicode: a
  string with a lone surrogate has no UTF-8 form for the compiler, and is
  a `TypeError` rather than silently altered (DECISIONS D49).
* SQL dbcert does not accept is an `SQLError` with the compiler's
  explanation, which names the construct, and gives the line and column
  in the text passed to `exec` or `compile` for a syntax error
  ([DATA-MODEL.md](DATA-MODEL.md) §3). Queries mean what the verified semantics says, which differs from
  standard SQL in a few places (§4: `count(e)` counts NULLs, `union`
  keeps duplicates, ...).
* Value parameters become literals in the parsed query, so a query with parameters is
  compiled once per distinct set of values, and a query with a table
  parameter once per distinct set of its columns (compiled queries are
  cached). Integer
  parameters, like integer literals, must be within ±2147483647 (D35),
  those `insert` and `update` store included; integers in the tables
  need not.
* For a page whose Content-Security-Policy forbids `new Function`,
  `db.precompile(sql)` returns an ES module to save ahead of time;
  `db.load(await import('./q.mjs'))` then runs it without compiling.

Under Node.js the library loads `src/dbcert.js` itself. In a browser,
load `dbcert.js` with a `<script>` tag first, or pass the compiler as
`new DBCert({ compiler })`. DECISIONS D43 describes the design.

The package has one implementation, an ES module, for both module
systems: `import { DBCert } from 'dbcert'`, and, from CommonJS,
`require('dbcert')`, which Node.js 22.12 and later load without a flag;
both give the same `DBCert` and `SQLError` classes. `dbcert/compiler` is
`dbcert.js` itself, a CommonJS module, for a bundler that builds the
library for a browser: `import compiler from 'dbcert/compiler'`, then
`new DBCert({ compiler })`. `make -C src test-package` packs the package,
installs it in an empty project, and checks all three, and that a
TypeScript project type-checks against it (DECISIONS D55).

### A demo page

`src/demo/index.html` runs the library in a browser: CREATE TABLE
statements, the tables as JSON and SQL in, the result as a table out,
with examples, and the JavaScript the verified compiler produced for the
query. It loads `../dbcert.js` and `../lib/index.mjs`, so after `make -C
src js lib`, serve `src/` over HTTP, with a server that gives `.mjs`
files a JavaScript type (browsers load ES modules neither from `file:`
URLs nor with another type), and open `demo/`:

```
python3 -m http.server --directory src 8000    # then http://localhost:8000/demo/
```

`make -C src test-browser` checks that the page shows, for each example,
what the page's own `run` function gives under Node.js (DECISIONS D56).

## Examples

To compile SQL to JavaScript:
```
dbcert src/tests/simple/org1.sql
```
To compile SQL to JavaScript and link the runtime:
```
dbcert -link src/tests/simple/org1.sql
```
To run the compiled JavaScript:
```
node src/dbcertRun.js src/tests/simple/org1.js src/tests/simple/db1.json
```

## Running compiled queries

[DATA-MODEL.md](DATA-MODEL.md) describes the JSON encoding of databases
and results, and exactly which SQL dbcert accepts and what it means,
including where that differs from standard SQL.

A compiled query is the text of one function, `query`, which calls the
functions of Q*cert's runtime by name. `src/runtime/` holds two ES modules,
with no globals and no Node.js API, that run it in Node.js or a browser:

* `queryExec.mjs`: `queryExec(query, db, columns)` runs `query` on a
  database of plain JSON rows (`{ table: [ { column: value, ... } ] }`)
  and returns the result rows, with the columns named as `compile`
  reports them. Without `columns` it guesses the names, and cuts those
  containing `_` (DECISIONS D37).
* `loader.mjs`: two ways to turn compiled text into the `query` function.

`loadQuery(code, runtime)` evaluates the code with `new Function`, in a
scope of its own:

```
import dbcert from './src/dbcert.js';    // CommonJS, built by make -C src js
import { loadQuery } from './src/runtime/loader.mjs';
import { queryExec } from './src/runtime/queryExec.mjs';

const { ok } = dbcert.compile('create table t (my_a int); select my_a from t;');
const query = loadQuery(ok.code, dbcert.runtime);
queryExec(query, { t: [ { my_a: { $nat: 1 } }, { my_a: null } ] }, ok.columns);
// [ { my_a: { '$nat': 1 } }, { my_a: null } ]
```

### Precompiled mode, for a Content-Security-Policy

`new Function` evaluates code at run time, which a page whose
Content-Security-Policy lacks `'unsafe-eval'` may not do. For such pages,
compile the queries ahead of time into ES modules and import them like
any other script:

```
dbcert -esm queries.sql                  # writes queries.mjs, queries_1.mjs, ...
```
```
import { query } from './queries.mjs';
import { queryExec } from './src/runtime/queryExec.mjs';
queryExec(query, db);
```

`dbcert -esm` links the runtime into each module and ends it with
`export { query };`. `moduleSource(code, runtime)` in `loader.mjs` writes
the same text from `compileSQL`'s output, for build steps that run in
JavaScript. `node src/dbcertRun.js` accepts both `-link` and `-esm` files.

Neither path checks the code it loads: it must come from dbcert, since it
runs with the page's privileges.

Under such a policy `dbcert.js` itself still works, since js_of_ocaml's
output evaluates no strings: a page can compile SQL, but only run what was
precompiled.

## What is verified, and what is trusted

The verified part of the pipeline is the translation from SQLCoq, the
abstract syntax of SQL in SQLFormalSemantics, to JavaScript:
`sql_query_to_js`, extracted from `src/theories/ToEJson.v` through
SQLToNRACert and Q*cert. Its proofs contain no `Admitted`.

Everything around it is trusted, not proved:

* the Rocq kernel and its extraction to OCaml;
* the extraction realizers in `src/extraction/SQLJSExtraction.v` and
  Q*cert's, which replace some Rocq definitions by OCaml code (DECISIONS
  D2, D26, D34);
* the SQL front end, which lexes, parses and types SQL text into SQLCoq
  (SQLToNRACert's `Sql_frontend`), the binding of `?` parameters in the
  parsed query (`src/extraction/sql_prepare.ml`, DECISIONS D47), and the
  marshalling in `src/extraction/sql_compiler.ml`;
* the OCaml compiler, and js_of_ocaml for `dbcert.js`;
* Q*cert's JavaScript runtime and `src/runtime/queryExec.mjs`, which run the
  generated code, the `DBCert` library (`src/lib/index.mts`), which
  encodes its input and decodes its results, and the JavaScript engine
  itself. `src/tests/test_runtime.mjs` checks the runtime's bag
  operations and aggregates against their Coq definitions; it found
  three bugs, fixed in Q*cert (DECISIONS D50);
* `insert`, `update` and `delete` (DECISIONS D46): their planning in
  `src/extraction/sql_prepare.ml`, which makes the query that picks the
  rows and computes the values and checks the literals and parameters
  they store, and the library's `index.mts`, which applies the plan. The
  rows they change and the values they compute come from a query
  compiled by the verified compiler, but reading that query's result
  back into the table is plain JavaScript.

`src/extraction/sql_check.ml` rejects the queries whose meaning the
verified semantics leaves undefined, such as `<` on strings or `like`,
which would otherwise run and return no row (DECISIONS D41). It is not
part of the trusted base for the results of the queries dbcert runs: it
can only refuse a query, never change one, so a query that compiles
reaches the verified translation exactly as the front end produced it.

`src/extraction/sql_explain.ml` writes the error messages for the
queries the front end or the verified compiler refuses, naming the
construct at fault (DECISIONS D44). It is not part of the trusted base
either: it runs only once a query has been refused, and decides nothing
about which queries compile.

<!-- ## Packaging -->

<!-- To create a `.tgz` with all the source code for distribution: -->
<!-- ``` -->
<!-- make package -->
<!-- ``` -->

<!-- To test a full compilation before packaging: -->
<!-- ``` -->
<!-- TEST=true make package -->
<!-- ``` -->

## License

This code is released under the Apache 2.0 license (see LICENSE for details).


## Companion paper

[Translating Canonical SQL to Imperative Code in
Coq](https://arxiv.org/abs/2203.08941), Véronique Benzaken, Évelyne
Contejean, Mohammed Houssem Hachmaoui, Chantal Keller, Louis Mandel,
Avraham Shinnar and Jérôme Siméon, [Proceedings of the ACM on
Programming Languages, OOPSLA
2022](https://2022.splashcon.org/track/splash-2022-oopsla).
